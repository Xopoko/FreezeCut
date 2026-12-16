#pragma once

#include <QImage>
#include <QList>
#include <QObject>
#include <QPointer>
#include <QScreen>

#include <functional>

class QWidget;

struct CaptureFrame {
    QImage image;
    QPointer<QScreen> screen;
};

// Front to back, in the same desktop coordinates as the selection overlays.
// Only the chosen window is read. Completion runs on the GUI thread.
struct CaptureWindow {
    QRectF bounds;
    std::function<void(std::function<void(QImage)>)> capture;
};

class ScreenCapture : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    static bool usesScreenshotPortal();
    void capture(bool region, QWidget *portalParent = nullptr, bool interactivePortal = false);

signals:
    void captured(const QList<CaptureFrame> &frames, const QList<CaptureWindow> &windows = {});
    void failed(const QString &message);
    void portalPermissionRequired(const QString &message);
    void cancelled();

private:
#if defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    static QList<CaptureWindow> windowTargets();
#endif
#ifdef Q_OS_WIN
    static QImage grabWindowsScreen(QScreen *screen);
#endif
};
