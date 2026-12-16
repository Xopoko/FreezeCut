#include "capturenotification.h"

#include "controls.h"
#include "localization.h"
#include "theme.h"

#include <QApplication>
#include <QCloseEvent>
#include <QCursor>
#include <QDateTime>
#include <QDir>
#include <QDrag>
#include <QMimeData>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QScreen>
#include <QStandardPaths>
#include <QStyle>
#include <QTemporaryFile>
#include <QUrl>

#include <algorithm>

namespace {
constexpr int shadow = 10;
constexpr int padding = 12;
constexpr int textLeft = shadow + padding + 112 + 14;
const QRect thumbnail(shadow + padding, shadow + padding, 112, 84);

// Some receivers open the file only when the user sends the message.
constexpr int dropLifetimeMs = 60 * 60 * 1000;

QString dropDirectory()
{
    const auto cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    return cache.isEmpty() ? QString() : QDir(cache).filePath(QStringLiteral("drops"));
}

QString writeDropFile(const QImage &image, const QDateTime &capturedAt)
{
    const auto directory = dropDirectory();
    if (directory.isEmpty() || !QDir().mkpath(directory))
        return {};

    const auto stamp = capturedAt.toLocalTime().toString(QStringLiteral("yyyy-MM-dd_HH-mm-ss"));
    QTemporaryFile file(QDir(directory).filePath(QStringLiteral("Screenshot_%1_XXXXXX.png").arg(stamp)));
    if (!file.open() || !image.save(&file, "PNG") || !file.flush())
        return {};

    file.setAutoRemove(false);
    return file.fileName();
}

void removeExpiredDrops()
{
    const auto path = dropDirectory();
    if (path.isEmpty())
        return;
    const auto expired = QDateTime::currentDateTimeUtc().addMSecs(-dropLifetimeMs);
    const auto files = QDir(path).entryInfoList({QStringLiteral("Screenshot_*.png")}, QDir::Files | QDir::NoSymLinks);
    for (const auto &file : files) {
        if (file.lastModified() < expired)
            QFile::remove(file.filePath());
    }
}

QString dimensions(const QSize &size)
{
    return i18n::text("%1 × %2 px  ·  Click to edit").arg(size.width()).arg(size.height());
}
} // namespace

CaptureNotification::CaptureNotification()
{
    removeExpiredDrops();
    setMouseTracking(true);
    setWindowFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint
                   | Qt::WindowDoesNotAcceptFocus | Qt::NoDropShadowWindowHint);
    setAttribute(Qt::WA_ShowWithoutActivating);
    setAttribute(Qt::WA_TranslucentBackground);
    setAttribute(Qt::WA_QuitOnClose, false);
#ifdef Q_OS_MACOS
    setAttribute(Qt::WA_MacAlwaysShowToolWindow);
#endif
    setWindowTitle(i18n::text("FreezeCut — Screenshot"));
    setAccessibleName(i18n::text("Edit screenshot"));
    setCursor(Qt::PointingHandCursor);
    theme::attach(this);

    auto *copy = new Button(Button::Tonal, Icon::Copy, i18n::text("Copy"), this);
    auto *save = new Button(Button::Tonal, Icon::Save, i18n::text("Save…"), this);
    auto *dismiss = new Button(Button::Ghost, Icon::Close, i18n::text("Dismiss"), this);
    dismiss->setCompact(true);
    const QFontMetrics titles(theme::font(14, theme::Weight::Semibold));
    const int titleWidth = std::max({titles.horizontalAdvance(i18n::text("Screenshot copied")),
                                     titles.horizontalAdvance(i18n::text("Screenshot captured")),
                                     titles.horizontalAdvance(i18n::text("Copied to clipboard"))});
    const int contentWidth = std::max({212, copy->sizeHint().width() + 6 + save->sizeHint().width(),
                                       titleWidth + theme::controlHeight,
                                       QFontMetrics(theme::font(12)).horizontalAdvance(dimensions({99999, 99999})) + 2});
    setFixedSize(textLeft + contentWidth + padding + shadow, thumbnail.height() + 2 * (padding + shadow));
    const int buttonsTop = thumbnail.bottom() + 1 - theme::controlHeight;
    const auto place = [this](Button *button, int x, int y) {
        button->setGeometry(QStyle::visualRect(layoutDirection(), rect(), QRect(QPoint(x, y), button->sizeHint())));
    };
    place(copy, textLeft, buttonsTop);
    place(save, textLeft + copy->width() + 6, buttonsTop);
    place(dismiss, width() - shadow - 6 - theme::controlHeight, shadow + 6);

    timeout_.setSingleShot(true);
    timeout_.setInterval(6000);
    connect(&timeout_, &QTimer::timeout, this, &QWidget::close);
    connect(dismiss, &QPushButton::clicked, this, &QWidget::close);
    connect(copy, &QPushButton::clicked, this, &CaptureNotification::copyRequested);
    connect(save, &QPushButton::clicked, this, &CaptureNotification::saveRequested);
}

void CaptureNotification::present(const QImage &image, bool copied)
{
    auto *display = QGuiApplication::screenAt(QCursor::pos());
    if (!display)
        display = QGuiApplication::primaryScreen();
    const QRect bounds = display->availableGeometry();
    move(bounds.right() + 1 - width() - 8, bounds.bottom() + 1 - height() - 8);

    thumbnail_ = image.scaled(thumbnail.size() * display->devicePixelRatio(),
                              Qt::KeepAspectRatio, Qt::SmoothTransformation);
    title_ = copied ? i18n::text("Screenshot copied") : i18n::text("Screenshot captured");
    details_ = dimensions(image.size());
    setAccessibleDescription(title_ + QStringLiteral(". ") + details_);
    show();
    update();
    timeout_.start();
    if (geometry().contains(QCursor::pos()))
        timeout_.stop();
}

void CaptureNotification::setCopied()
{
    title_ = i18n::text("Copied to clipboard");
    setAccessibleDescription(title_ + QStringLiteral(". ") + details_);
    update();
}

void CaptureNotification::mousePressEvent(QMouseEvent *event)
{
    if (event->button() == Qt::LeftButton) {
        const QPoint point = event->position().toPoint();
        const auto preview = QStyle::visualRect(layoutDirection(), rect(), thumbnail);
        dragStart_ = preview.contains(point) ? point : QPoint();
    }
    QAbstractButton::mousePressEvent(event);
}

void CaptureNotification::mouseMoveEvent(QMouseEvent *event)
{
    const QPoint point = event->position().toPoint();
    const auto preview = QStyle::visualRect(layoutDirection(), rect(), thumbnail);
    setCursor(preview.contains(point) ? Qt::OpenHandCursor : Qt::PointingHandCursor);
    if (!dragStart_.isNull() && event->buttons().testFlag(Qt::LeftButton)
        && (point - dragStart_).manhattanLength() >= QApplication::startDragDistance()) {
        dragStart_ = {};
        setDown(false);
        timeout_.stop();
        dragging_ = true;
        emit dragRequested();
        dragging_ = false;
        if (isVisible() && !geometry().contains(QCursor::pos()))
            timeout_.start();
        return;
    }
    QAbstractButton::mouseMoveEvent(event);
}

void CaptureNotification::mouseReleaseEvent(QMouseEvent *event)
{
    if (event->button() == Qt::LeftButton)
        dragStart_ = {};
    QAbstractButton::mouseReleaseEvent(event);
}

void CaptureNotification::dragScreenshot(const QImage &image, const QDateTime &capturedAt)
{
    const auto path = writeDropFile(image, capturedAt);
    auto *data = new QMimeData;
    if (!path.isEmpty())
        data->setUrls({QUrl::fromLocalFile(path)});
    data->setImageData(image);

    auto *drag = new QDrag(this);
    drag->setMimeData(data);
    auto preview = QPixmap::fromImage(thumbnail_);
    preview.setDevicePixelRatio(devicePixelRatioF());
    drag->setPixmap(preview);
    drag->setHotSpot(QRect(QPoint(), preview.deviceIndependentSize().toSize()).center());
    drag->exec(Qt::CopyAction);
    // Some native destinations report IgnoreAction even after accepting a file.
    if (!path.isEmpty())
        QTimer::singleShot(dropLifetimeMs, qApp, [path] { QFile::remove(path); });
}

void CaptureNotification::enterEvent(QEnterEvent *event)
{
    timeout_.stop();
    QAbstractButton::enterEvent(event);
}

void CaptureNotification::leaveEvent(QEvent *event)
{
    if (isVisible() && !dragging_)
        timeout_.start();
    QAbstractButton::leaveEvent(event);
}

void CaptureNotification::hideEvent(QHideEvent *event)
{
    dragStart_ = {};
    timeout_.stop();
    QAbstractButton::hideEvent(event);
}

void CaptureNotification::closeEvent(QCloseEvent *event)
{
    QAbstractButton::closeEvent(event);
    emit dismissed();
}

void CaptureNotification::paintEvent(QPaintEvent *)
{
    const auto &colors = theme::colors();
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    const QRectF card = QRectF(rect()).adjusted(shadow, shadow, -shadow, -shadow);
    theme::paintShadow(painter, card, 14, 8, 2, 0.8);
    painter.setBrush(colors.raised);
    painter.setPen(underMouse() ? colors.accent : colors.borderStrong);
    painter.drawRoundedRect(card, 14, 14);

    painter.save();
    QPainterPath clip;
    const QRect previewArea = QStyle::visualRect(layoutDirection(), rect(), thumbnail);
    clip.addRoundedRect(previewArea, theme::radius, theme::radius);
    painter.setClipPath(clip);
    painter.fillRect(previewArea, colors.stage);
    QRectF preview(QPointF(), QSizeF(thumbnail_.size()).scaled(thumbnail.size(), Qt::KeepAspectRatio));
    preview.moveCenter(QRectF(previewArea).center());
    painter.setRenderHint(QPainter::SmoothPixmapTransform);
    painter.drawImage(preview, thumbnail_);
    painter.restore();

    painter.setPen(colors.text);
    painter.setFont(theme::font(14, theme::Weight::Semibold));
    const int contentWidth = width() - textLeft - padding - shadow;
    const QRect title(textLeft, thumbnail.top(), contentWidth - 28, 21);
    painter.drawText(QStyle::visualRect(layoutDirection(), rect(), title), Qt::AlignLeading | Qt::AlignVCenter, title_);
    painter.setPen(colors.textMuted);
    painter.setFont(theme::font(12));
    const QRect details(textLeft, thumbnail.top() + 22, contentWidth, 18);
    painter.drawText(QStyle::visualRect(layoutDirection(), rect(), details), Qt::AlignLeading | Qt::AlignVCenter, details_);
}
