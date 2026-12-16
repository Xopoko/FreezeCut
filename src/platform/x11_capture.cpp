#include "../capture.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QHash>
#include <QPainter>
#include <QRegion>
#include <QSysInfo>

#include <xcb/composite.h>
#include <xcb/shape.h>
#include <xcb/xcb.h>

#include <cstdlib>
#include <memory>
#include <optional>

namespace {
struct FreeReply {
    void operator()(void *reply) const { std::free(reply); }
};

template<typename T>
std::unique_ptr<T, FreeReply> owned(T *reply)
{
    return std::unique_ptr<T, FreeReply>(reply);
}

struct WindowArea {
    xcb_window_t frame; // The root's child that the compositor redirects, usually the WM frame.
    QRect visible;      // Root coordinates, without invisible resize borders and shadows.
    QRect crop;         // The same area in the frame's pixmap.
    int border;
};

// A private connection keeps errors from vanished windows out of Qt's event handling.
class X11Windows {
public:
    X11Windows()
        : connection_(xcb_connect(nullptr, &screen_))
    {
    }

    ~X11Windows() { xcb_disconnect(connection_); }
    Q_DISABLE_COPY_MOVE(X11Windows)

    bool start()
    {
        if (xcb_connection_has_error(connection_))
            return false;
        const auto *setup = xcb_get_setup(connection_);
        auto screen = xcb_setup_roots_iterator(setup);
        for (int index = 0; index < screen_ && screen.rem; ++index)
            xcb_screen_next(&screen);
        const bool hostIsLittle = QSysInfo::ByteOrder == QSysInfo::LittleEndian;
        if (!screen.rem || hostIsLittle != (setup->image_byte_order == XCB_IMAGE_ORDER_LSB_FIRST))
            return false;
        root_ = screen.data->root;

        // A missing extension only closes this connection and yields a null reply.
        const auto composite = owned(xcb_composite_query_version_reply(
            connection_, xcb_composite_query_version(connection_, 0, 4), nullptr));
        const auto shape = owned(xcb_shape_query_version_reply(
            connection_, xcb_shape_query_version(connection_), nullptr));
        return composite && shape && (composite->major_version > 0 || composite->minor_version >= 2);
    }

    QList<xcb_window_t> frontToBack()
    {
        if (property(root_, "_NET_SHOWING_DESKTOP").value(0))
            return {};
        QList<xcb_window_t> result;
        for (const auto window : property(root_, "_NET_CLIENT_LIST_STACKING")) {
            if (isTarget(window))
                result.prepend(window);
        }
        return result;
    }

    std::optional<WindowArea> area(xcb_window_t window)
    {
        const auto attributes = owned(xcb_get_window_attributes_reply(
            connection_, xcb_get_window_attributes(connection_, window), nullptr));
        const auto client = geometry(window);
        const auto origin = owned(xcb_translate_coordinates_reply(
            connection_, xcb_translate_coordinates(connection_, window, root_, 0, 0), nullptr));
        const auto frame = topLevel(window);
        const auto outer = geometry(frame);
        if (!attributes || attributes->map_state != XCB_MAP_STATE_VIEWABLE || !client || !origin
            || !outer || (outer->depth != 24 && outer->depth != 32))
            return {};

        QRect visible(origin->dst_x, origin->dst_y, client->width, client->height);
        const auto shadow = margins(window, "_GTK_FRAME_EXTENTS");
        visible = shadow.isNull() ? visible.marginsAdded(margins(window, "_NET_FRAME_EXTENTS"))
                                  : visible.marginsRemoved(shadow);
        const int border = outer->border_width;
        const QRect pixmap(outer->x, outer->y, outer->width + 2 * border, outer->height + 2 * border);
        visible &= pixmap;
        if (visible.isEmpty())
            return {};
        return WindowArea{frame, visible, visible.translated(-pixmap.topLeft()), border};
    }

    bool isRedirected(xcb_window_t frame)
    {
        const auto pixmap = namePixmap(frame);
        if (pixmap)
            xcb_free_pixmap(connection_, pixmap);
        return pixmap;
    }

    QImage grab(xcb_window_t window)
    {
        const auto target = area(window);
        const auto pixmap = target ? namePixmap(target->frame) : xcb_pixmap_t(XCB_NONE);
        if (!pixmap)
            return {};
        const auto crop = target->crop;
        const auto pixels = owned(xcb_get_image_reply(
            connection_, xcb_get_image(connection_, XCB_IMAGE_FORMAT_Z_PIXMAP, pixmap, crop.x(), crop.y(),
                                       crop.width(), crop.height(), ~0u), nullptr));
        xcb_free_pixmap(connection_, pixmap);
        const auto shape = owned(xcb_shape_get_rectangles_reply(
            connection_, xcb_shape_get_rectangles(connection_, target->frame, XCB_SHAPE_SK_BOUNDING), nullptr));
        const auto stride = qsizetype(crop.width()) * 4;
        if (!pixels || !shape || xcb_get_image_data_length(pixels.get()) < stride * crop.height())
            return {};

        // Outside the window's shape the pixmap may still hold pixels of whatever was behind it.
        QRegion region;
        const auto *rectangles = xcb_shape_get_rectangles_rectangles(shape.get());
        for (int index = 0; index < xcb_shape_get_rectangles_rectangles_length(shape.get()); ++index) {
            const auto &part = rectangles[index];
            region += QRect(part.x, part.y, part.width, part.height);
        }
        region.translate(QPoint(target->border, target->border) - crop.topLeft());

        const QImage source(xcb_get_image_data(pixels.get()), crop.width(), crop.height(), stride,
                            pixels->depth == 32 ? QImage::Format_ARGB32_Premultiplied : QImage::Format_RGB32);
        QImage result(crop.size(), QImage::Format_ARGB32_Premultiplied);
        if (result.isNull())
            return {};
        result.fill(Qt::transparent);
        QPainter painter(&result);
        painter.setClipRegion(region);
        painter.drawImage(0, 0, source);
        return result;
    }

private:
    xcb_atom_t atom(const QByteArray &name)
    {
        auto &value = atoms_[name];
        if (!value) {
            const auto reply = owned(xcb_intern_atom_reply(
                connection_, xcb_intern_atom(connection_, false, name.size(), name.constData()), nullptr));
            value = reply ? reply->atom : xcb_atom_t(XCB_NONE);
        }
        return value;
    }

    QList<quint32> property(xcb_window_t window, const QByteArray &name)
    {
        const auto reply = owned(xcb_get_property_reply(
            connection_, xcb_get_property(connection_, false, window, atom(name), XCB_ATOM_ANY, 0, 4096), nullptr));
        if (!reply || reply->format != 32)
            return {};
        const auto *values = static_cast<const quint32 *>(xcb_get_property_value(reply.get()));
        return QList<quint32>(values, values + reply->value_len);
    }

    QMargins margins(xcb_window_t window, const QByteArray &name)
    {
        const auto sides = property(window, name); // Left, right, top, bottom.
        return sides.size() == 4 ? QMargins(sides[0], sides[2], sides[1], sides[3]) : QMargins();
    }

    bool isTarget(xcb_window_t window)
    {
        const auto types = property(window, "_NET_WM_WINDOW_TYPE");
        if (types.contains(atom("_NET_WM_WINDOW_TYPE_DESKTOP")) || types.contains(atom("_NET_WM_WINDOW_TYPE_DOCK"))
            || property(window, "_NET_WM_STATE").contains(atom("_NET_WM_STATE_HIDDEN"))
            || property(window, "_NET_WM_PID").value(0) == quint32(QCoreApplication::applicationPid()))
            return false;
        // Compositing window managers may keep windows of other workspaces mapped.
        constexpr quint32 everyDesktop = 0xffffffff;
        const auto desktop = property(window, "_NET_WM_DESKTOP").value(0, everyDesktop);
        return desktop == everyDesktop || property(root_, "_NET_CURRENT_DESKTOP").value(0, desktop) == desktop;
    }

    std::unique_ptr<xcb_get_geometry_reply_t, FreeReply> geometry(xcb_window_t window)
    {
        return owned(xcb_get_geometry_reply(connection_, xcb_get_geometry(connection_, window), nullptr));
    }

    xcb_window_t topLevel(xcb_window_t window)
    {
        while (window) {
            const auto tree = owned(xcb_query_tree_reply(
                connection_, xcb_query_tree(connection_, window), nullptr));
            if (!tree)
                return XCB_NONE;
            if (tree->parent == root_)
                break;
            window = tree->parent;
        }
        return window;
    }

    // Fails unless a compositor already redirects the window. Redirecting it here would
    // start from a copy of the screen, including any windows that cover it.
    xcb_pixmap_t namePixmap(xcb_window_t frame)
    {
        const auto pixmap = xcb_generate_id(connection_);
        const auto error = owned(xcb_request_check(
            connection_, xcb_composite_name_window_pixmap_checked(connection_, frame, pixmap)));
        return error || xcb_connection_has_error(connection_) ? xcb_pixmap_t(XCB_NONE) : pixmap;
    }

    int screen_ = 0;
    xcb_connection_t *connection_;
    xcb_window_t root_ = XCB_NONE;
    QHash<QByteArray, xcb_atom_t> atoms_;
};

// Qt keeps each X11 screen's native origin and scales only distances from it.
QRectF logicalBounds(const QRect &native)
{
    QRectF result;
    qint64 largest = 0;
    for (const auto *screen : QGuiApplication::screens()) {
        const auto origin = screen->geometry().topLeft();
        const auto scale = screen->devicePixelRatio();
        const auto overlap = native & QRect(origin, (QSizeF(screen->geometry().size()) * scale).toSize());
        const auto covered = overlap.isEmpty() ? 0 : qint64(overlap.width()) * overlap.height();
        if (covered > largest) {
            largest = covered;
            result = QRectF(origin + QPointF(native.topLeft() - origin) / scale, QSizeF(native.size()) / scale);
        }
    }
    return result;
}
} // namespace

QList<CaptureWindow> ScreenCapture::windowTargets()
{
    if (QGuiApplication::platformName() != QStringLiteral("xcb") || ScreenCapture::usesScreenshotPortal())
        return {};
    const auto windows = std::make_shared<X11Windows>();
    if (!windows->start())
        return {};

    QList<CaptureWindow> targets;
    for (const auto window : windows->frontToBack()) {
        const auto area = windows->area(window);
        const auto bounds = area ? logicalBounds(area->visible) : QRectF();
        if (bounds.isEmpty() || !windows->isRedirected(area->frame))
            continue;
        targets.append({bounds, [windows, window](std::function<void(QImage)> callback) {
            callback(windows->grab(window));
        }});
    }
    return targets;
}
