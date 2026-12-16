#include "../capture.h"

#include <QCoreApplication>
#include <QDeadlineTimer>
#include <QTimer>
#include <qt_windows.h>
#include <dwmapi.h>

#include <chrono>
#include <functional>
#include <future>
#include <iterator>
#include <memory>
#include <string_view>
#include <system_error>
#include <thread>
#include <type_traits>
#include <utility>

namespace {
using namespace std::chrono_literals;

QImage grabBitmap(HDC source, QSize size, auto draw)
{
    const std::unique_ptr<std::remove_pointer_t<HDC>, decltype(&DeleteDC)> destination(
        CreateCompatibleDC(source), DeleteDC);
    if (!destination)
        return {};

    const int width = size.width();
    const int height = size.height();
    BITMAPINFO format{};
    format.bmiHeader.biSize = sizeof(format.bmiHeader);
    format.bmiHeader.biWidth = width;
    format.bmiHeader.biHeight = -height; // QImage and the bitmap both store the top row first.
    format.bmiHeader.biPlanes = 1;
    format.bmiHeader.biBitCount = 32;
    format.bmiHeader.biCompression = BI_RGB;
    void *bits = nullptr;
    std::unique_ptr<std::remove_pointer_t<HBITMAP>, decltype(&DeleteObject)> bitmap(
        CreateDIBSection(source, &format, DIB_RGB_COLORS, &bits, nullptr, 0), DeleteObject);
    if (!bitmap || !bits)
        return {};

    const auto previous = SelectObject(destination.get(), bitmap.get());
    if (!previous || previous == HGDI_ERROR)
        return {};
    const bool copied = draw(destination.get());
    const bool flushed = GdiFlush();
    SelectObject(destination.get(), previous);
    if (!copied || !flushed)
        return {};

    // A GDI BGRX bitmap leaves the top byte unspecified. Qt RGB32 requires opaque pixels.
    auto *pixels = static_cast<QRgb *>(bits);
    const auto count = qsizetype(width) * height;
    for (qsizetype index = 0; index < count; ++index)
        pixels[index] |= 0xff000000u;

    QImage image(static_cast<uchar *>(bits), width, height, qsizetype(width) * sizeof(QRgb),
                 QImage::Format_RGB32, [](void *handle) { DeleteObject(handle); }, bitmap.get());
    if (!image.isNull())
        bitmap.release();
    return image;
}

QRect toQRect(const RECT &rect)
{
    return QRect(rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top);
}

QRect windowRect(HWND window)
{
    RECT rect{};
    return GetWindowRect(window, &rect) ? toQRect(rect) : QRect();
}

// GetWindowRect includes invisible resize borders. DWM reports the visible frame in physical pixels.
QRect visibleFrame(HWND window)
{
    RECT rect{};
    return SUCCEEDED(DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS, &rect, sizeof(rect)))
        ? toQRect(rect) : QRect();
}

DWORD processId(HWND window)
{
    DWORD id = 0;
    GetWindowThreadProcessId(window, &id);
    return id;
}

bool isShellWindow(HWND window)
{
    wchar_t name[64]{};
    GetClassNameW(window, name, int(std::size(name)));
    // UWP apps use ApplicationFrameWindow. A top-level CoreWindow belongs to Start, Search or another flyout.
    for (const std::wstring_view shell : {L"Progman", L"WorkerW", L"Shell_TrayWnd",
                                          L"Shell_SecondaryTrayWnd", L"Windows.UI.Core.CoreWindow"}) {
        if (shell == name)
            return true;
    }
    return window == GetShellWindow();
}

bool isAppWindow(HWND window)
{
    if (!IsWindowVisible(window) || IsIconic(window) || processId(window) == GetCurrentProcessId())
        return false;
    const auto style = GetWindowLongPtrW(window, GWL_EXSTYLE);
    if ((style & WS_EX_TRANSPARENT)
        || ((style & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) && !(style & WS_EX_APPWINDOW)))
        return false;
    // Suspended UWP apps and windows on other virtual desktops are visible but cloaked.
    DWORD cloaked = 0;
    DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
    return !cloaked && !isShellWindow(window);
}

// Runs on its own thread, so the DPI context does not need restoring.
QImage grabWindow(HWND window, DWORD owner)
{
    DWORD affinity = WDA_NONE;
    if (processId(window) != owner || !IsWindowVisible(window) || IsIconic(window) || IsHungAppWindow(window)
        || (GetWindowDisplayAffinity(window, &affinity) && affinity != WDA_NONE))
        return {};

    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const auto physical = windowRect(window);
    const auto frame = visibleFrame(window);
    // DWM upscales windows that are not DPI aware, but PrintWindow draws them at their own size.
    SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(window));
    const auto native = windowRect(window);
    if (physical.isEmpty() || frame.isEmpty() || native.isEmpty())
        return {};

    auto image = grabBitmap(nullptr, native.size(), [window](HDC destination) {
        return PrintWindow(window, destination, PW_RENDERFULLCONTENT);
    });
    if (image.isNull())
        return {};

    const qreal scaleX = qreal(native.width()) / physical.width();
    const qreal scaleY = qreal(native.height()) / physical.height();
    const auto offset = frame.topLeft() - physical.topLeft();
    const auto crop = QRectF(offset.x() * scaleX, offset.y() * scaleY,
                             frame.width() * scaleX, frame.height() * scaleY)
        .toRect().intersected(QRect({}, native.size()));
    if (crop.isEmpty())
        return {};
    if (crop != image.rect())
        image = image.copy(crop);
    if (native.size() != physical.size())
        image = image.scaled(frame.size(), Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    return image;
}

void captureWindow(HWND window, DWORD owner, const std::function<void(QImage)> &callback)
{
    // PrintWindow waits for the target app. A detached thread keeps a stuck app from blocking the UI or exit.
    std::shared_future<QImage> result;
    try {
        std::packaged_task<QImage()> task([window, owner] { return grabWindow(window, owner); });
        auto future = task.get_future();
        std::thread(std::move(task)).detach();
        result = future.share();
    } catch (const std::system_error &) {
        // The timer reports an invalid result as a failed capture.
    }

    // Polling lets the worker avoid Qt objects that may be gone by the time it finishes.
    auto *timer = new QTimer(QCoreApplication::instance());
    QObject::connect(timer, &QTimer::timeout, timer,
                     [timer, result, callback, deadline = QDeadlineTimer(3s)] {
        const bool ready = result.valid() && result.wait_for(0s) == std::future_status::ready;
        if (result.valid() && !ready && !deadline.hasExpired())
            return;
        timer->stop();
        timer->deleteLater();
        callback(ready ? result.get() : QImage());
    });
    timer->start(10ms);
}

BOOL CALLBACK appendWindow(HWND window, LPARAM data)
{
    if (isAppWindow(window)) {
        const auto frame = visibleFrame(window);
        if (!frame.isEmpty()) {
            reinterpret_cast<QList<CaptureWindow> *>(data)->append(
                {QRectF(frame), [window, owner = processId(window)](std::function<void(QImage)> callback) {
                    captureWindow(window, owner, callback);
                }});
        }
    }
    return TRUE;
}
} // namespace

QImage ScreenCapture::grabWindowsScreen(QScreen *screen)
{
    // On Windows Qt retains the monitor's native origin in its logical geometry.
    const auto origin = screen->geometry().topLeft();
    const auto monitor = MonitorFromPoint({origin.x(), origin.y()}, MONITOR_DEFAULTTONULL);
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    if (!monitor || !GetMonitorInfo(monitor, &info)
        || info.rcMonitor.left != origin.x() || info.rcMonitor.top != origin.y())
        return {};

    const auto desktopWindow = GetDesktopWindow();
    const auto desktop = GetDC(desktopWindow);
    if (!desktop)
        return {};
    const auto releaseDesktop = [desktopWindow](HDC dc) { ReleaseDC(desktopWindow, dc); };
    const std::unique_ptr<std::remove_pointer_t<HDC>, decltype(releaseDesktop)> source(
        desktop, releaseDesktop);
    const auto size = toQRect(info.rcMonitor).size();
    return grabBitmap(source.get(), size, [&](HDC destination) {
        return BitBlt(destination, 0, 0, size.width(), size.height(), source.get(),
                      origin.x(), origin.y(), SRCCOPY | CAPTUREBLT);
    });
}

QList<CaptureWindow> ScreenCapture::windowTargets()
{
    QList<CaptureWindow> windows;
    // EnumWindows lists top-level windows from front to back.
    EnumWindows(appendWindow, reinterpret_cast<LPARAM>(&windows));
    return windows;
}
