#include "capturenotification.h"

#include "controls.h"
#include "theme.h"

#include <QCloseEvent>
#include <QCursor>
#include <QGuiApplication>
#include <QPainter>
#include <QPainterPath>
#include <QScreen>

namespace {
constexpr int shadow = 10;
constexpr int padding = 12;
constexpr int textLeft = shadow + padding + 112 + 14;
const QRect thumbnail(shadow + padding, shadow + padding, 112, 84);
} // namespace

CaptureNotification::CaptureNotification()
{
    setWindowFlags(Qt::Tool | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint
                   | Qt::WindowDoesNotAcceptFocus | Qt::NoDropShadowWindowHint);
    setAttribute(Qt::WA_ShowWithoutActivating);
    setAttribute(Qt::WA_TranslucentBackground);
    setAttribute(Qt::WA_QuitOnClose, false);
#ifdef Q_OS_MACOS
    setAttribute(Qt::WA_MacAlwaysShowToolWindow);
#endif
    setWindowTitle(QStringLiteral("FreezeCut — Screenshot"));
    setAccessibleName(QStringLiteral("Edit screenshot"));
    setCursor(Qt::PointingHandCursor);
    theme::attach(this);

    auto *copy = new Button(Button::Tonal, Icon::Copy, QStringLiteral("Copy"), this);
    auto *save = new Button(Button::Tonal, Icon::Save, QStringLiteral("Save…"), this);
    auto *dismiss = new Button(Button::Ghost, Icon::Close, QStringLiteral("Dismiss"), this);
    dismiss->setCompact(true);
    const int buttonsTop = thumbnail.bottom() + 1 - theme::controlHeight;
    copy->setGeometry(QRect(QPoint(textLeft, buttonsTop), copy->sizeHint()));
    save->setGeometry(QRect(QPoint(copy->geometry().right() + 7, buttonsTop), save->sizeHint()));
    setFixedSize(textLeft + qMax(212, save->geometry().right() + 1 - textLeft) + padding + shadow,
                 thumbnail.height() + 2 * (padding + shadow));
    dismiss->setGeometry(QRect(QPoint(width() - shadow - 6 - theme::controlHeight, shadow + 6), dismiss->sizeHint()));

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
    title_ = copied ? QStringLiteral("Screenshot copied") : QStringLiteral("Screenshot captured");
    details_ = QStringLiteral("%1 × %2 px  ·  Click to edit").arg(image.width()).arg(image.height());
    setAccessibleDescription(title_ + QStringLiteral(". ") + details_);
    show();
    update();
    timeout_.start();
    if (geometry().contains(QCursor::pos()))
        timeout_.stop();
}

void CaptureNotification::setCopied()
{
    title_ = QStringLiteral("Copied to clipboard");
    setAccessibleDescription(title_ + QStringLiteral(". ") + details_);
    update();
}

void CaptureNotification::enterEvent(QEnterEvent *event)
{
    timeout_.stop();
    QAbstractButton::enterEvent(event);
}

void CaptureNotification::leaveEvent(QEvent *event)
{
    if (isVisible())
        timeout_.start();
    QAbstractButton::leaveEvent(event);
}

void CaptureNotification::hideEvent(QHideEvent *event)
{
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
    clip.addRoundedRect(thumbnail, theme::radius, theme::radius);
    painter.setClipPath(clip);
    painter.fillRect(thumbnail, colors.stage);
    QRectF preview(QPointF(), QSizeF(thumbnail_.size()).scaled(thumbnail.size(), Qt::KeepAspectRatio));
    preview.moveCenter(QRectF(thumbnail).center());
    painter.setRenderHint(QPainter::SmoothPixmapTransform);
    painter.drawImage(preview, thumbnail_);
    painter.restore();

    painter.setPen(colors.text);
    painter.setFont(theme::font(14, theme::Weight::Semibold));
    painter.drawText(QRect(textLeft, thumbnail.top(), 184, 21), Qt::AlignVCenter, title_);
    painter.setPen(colors.textMuted);
    painter.setFont(theme::font(12));
    painter.drawText(QRect(textLeft, thumbnail.top() + 22, 212, 18), Qt::AlignVCenter, details_);
}
