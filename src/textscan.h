#pragma once

#include <QImage>
#include <QRectF>
#include <QString>
#include <QStringList>
#include <QVector>

#include <functional>

namespace TextScan {

struct Word {
    QString text;
    QRectF bounds; // Pixels in the input image, origin at the top left.
};

using Line = QVector<Word>;

struct Result {
    QVector<Line> lines;
    QString error;
    QStringList languages; // For engines with a manual choice. The active language comes first.
};

// Runs on a worker thread. Lines and words are in reading order.
using Recognizer = std::function<Result(const QImage &, const QString &)>;
Result recognize(const QImage &image, const QString &language = {});

} // namespace TextScan
