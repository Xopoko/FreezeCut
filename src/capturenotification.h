#pragma once

#include <QAbstractButton>
#include <QImage>
#include <QTimer>

class CaptureNotification final : public QAbstractButton {
    Q_OBJECT

public:
    CaptureNotification();
    void present(const QImage &image, bool copied);
    void setCopied();

signals:
    void copyRequested();
    void saveRequested();
    void dismissed();

protected:
    void paintEvent(QPaintEvent *) override;
    void enterEvent(QEnterEvent *event) override;
    void leaveEvent(QEvent *event) override;
    void hideEvent(QHideEvent *event) override;
    void closeEvent(QCloseEvent *event) override;

private:
    QTimer timeout_;
    QImage thumbnail_;
    QString title_;
    QString details_;
};
