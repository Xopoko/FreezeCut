#pragma once

#include "controls.h"
#include "textscan.h"

// Shared by the editor and the full-size Library viewer.
class ImageActions final : public QWidget {
    Q_OBJECT

public:
    explicit ImageActions(QWidget *parent);

    void setCompact(bool compact);
    void scan(QWidget *canvas, const QImage &image, TextScan::Recognizer recognize = TextScan::recognize);
    bool stopScan();
    bool scanning() const { return overlay_ != nullptr; }

signals:
    void scanRequested();
    void scanModeChanged();
    void copyRequested();
    void saveRequested();
    void notice(const QString &message, Icon icon);

private:
    class TextOverlay;
    TextOverlay *overlay_ = nullptr;
    Button *scan_;
    Button *copy_;
    Button *save_;
    Button *done_;
    Button *copyAll_;
    Button *copySelection_;
    Button *language_;
    QLabel *status_;
    QStringList languages_;

    void updateButtons();
    void chooseLanguage();
    void copyText(bool all);
};
