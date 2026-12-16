#include "capture.h"

#include <QCursor>
#include <QGuiApplication>
#include <QPixmap>

#if defined(Q_OS_LINUX)
#include "platform/portal_request.h"
#include <QUrl>
#include <QWidget>
#elif defined(Q_OS_MACOS)
#include "platform/macos_capture.h"
#endif

bool ScreenCapture::usesScreenshotPortal()
{
#if defined(Q_OS_LINUX)
    return Portal::isWayland();
#else
    return false;
#endif
}

void ScreenCapture::capture(bool region, QWidget *portalParent, bool interactivePortal)
{
#if defined(Q_OS_LINUX)
    if (usesScreenshotPortal()) {
        auto *request = new Portal::Request(this);
        const auto message = QStringLiteral("Wayland did not provide a screenshot. Check screen capture permissions in system settings.");
        const auto responseFailure = interactivePortal
            ? QStringLiteral("The system screenshot picker did not return a screenshot.")
            : portalParent
            ? QStringLiteral("Wayland denied screen capture. Allow FreezeCut to capture the screen in system settings and try again.")
            : QStringLiteral("Wayland denied screen capture. On the first run, try again from the active FreezeCut window.");
        connect(request, &Portal::Request::failed, this, [this, message] { emit failed(message); });
        connect(request, &Portal::Request::responded, this,
                [this, responseFailure](uint code, const QVariantMap &results) {
            if (code == 1) {
                emit cancelled();
                return;
            }
            if (code == 2) {
                emit portalPermissionRequired(responseFailure);
                return;
            }
            if (code != 0) {
                emit failed(QStringLiteral("Could not get a screenshot from Wayland."));
                return;
            }
            const QUrl uri(results.value(QStringLiteral("uri")).toString());
            QImage image;
            if (uri.isLocalFile())
                image.load(uri.toLocalFile());
            if (image.isNull()) {
                emit failed(QStringLiteral("Could not open the screenshot from Wayland."));
                return;
            }
            image.setDevicePixelRatio(1);
            emit captured({{image, nullptr}});
        });
        QString windowId;
        if (portalParent && QGuiApplication::platformName() == QStringLiteral("xcb"))
            windowId = QStringLiteral("x11:") + QString::number(portalParent->winId(), 16);
        request->start(QStringLiteral("org.freedesktop.portal.Screenshot"),
                       QStringLiteral("Screenshot"), {windowId},
                       {{QStringLiteral("interactive"), interactivePortal}});
        return;
    }
#else
    Q_UNUSED(portalParent);
    Q_UNUSED(interactivePortal);
#endif

    auto *activeScreen = QGuiApplication::screenAt(QCursor::pos());
    if (!activeScreen)
        activeScreen = QGuiApplication::primaryScreen();
    const auto screens = region ? QGuiApplication::screens() : QList<QScreen *>{activeScreen};

#if defined(Q_OS_MACOS)
    if (QGuiApplication::platformName() == QStringLiteral("cocoa")) {
        captureMacScreens(this, screens, region);
        return;
    }
#endif
    QList<CaptureWindow> windows;
#if defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    if (region)
        windows = windowTargets();
#endif
    QList<CaptureFrame> frames;
    for (auto *screen : screens) {
        if (!screen)
            continue;
        QImage image;
#if defined(Q_OS_WIN)
        image = grabWindowsScreen(screen);
#endif
        if (image.isNull())
            image = screen->grabWindow(0).toImage();
        if (!image.isNull()) {
            image.setDevicePixelRatio(1);
            frames.append({image, screen});
        }
    }
    if (frames.isEmpty())
        emit failed(QStringLiteral("Could not capture the screen."));
    else
        emit captured(frames, windows);
}
