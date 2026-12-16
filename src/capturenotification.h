#pragma once

#include <QAbstractButton>
#include <QImage>
#include <QTimer>

class QDateTime;

class CaptureNotification final : public QAbstractButton {
    Q_OBJECT

public:
    CaptureNotification();
    void present(const QImage &image, bool copied);
    void setCopied();
    void dragScreenshot(const QImage &image, const QDateTime &capturedAt);

signals:
    void copyRequested();
    void saveRequested();
    void dragRequested();
    void dismissed();

protected:
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void enterEvent(QEnterEvent *event) override;
    void leaveEvent(QEvent *event) override;
    void hideEvent(QHideEvent *event) override;
    void closeEvent(QCloseEvent *event) override;

private:
    QTimer timeout_;
    QPoint dragStart_;
    bool dragging_ = false;
    QImage thumbnail_;
    QString title_;
    QString details_;
};
