#include "textscan.h"

#include <QBuffer>
#include <QImage>
#include <QLocale>
#include <QProcess>
#include <QStandardPaths>
#include <QStringList>
#include <algorithm>

namespace TextScan {
namespace {

constexpr int maxSingleLineHeight = 96;
constexpr int scanBorder = 10;

bool runTesseract(QProcess &process, const QString &executable, const QStringList &arguments,
                  int timeout, const QByteArray &input = {})
{
    process.start(executable, arguments);
    if (!process.waitForStarted(2000))
        return false;

    process.write(input);
    process.closeWriteChannel();
    if (!process.waitForFinished(timeout)) {
        process.kill();
        return false;
    }

    return process.exitStatus() == QProcess::NormalExit && process.exitCode() == 0;
}

QString recognitionLanguages(const QByteArray &output)
{
    QStringList installed;
    for (const QByteArray &line : output.split('\n').mid(1)) {
        const QString name = QString::fromUtf8(line).trimmed();
        if (!name.isEmpty() && name != QStringLiteral("osd") && name != QStringLiteral("equ"))
            installed.append(name);
    }

    const QLocale locale = QLocale::system();
    QString preferred = QLocale::languageToCode(locale.language(), QLocale::ISO639Part2T | QLocale::ISO639Part3);
    if (locale.language() == QLocale::Chinese) {
        preferred = locale.script() == QLocale::TraditionalChineseScript
            ? QStringLiteral("chi_tra") : QStringLiteral("chi_sim");
    }

    QStringList languages;
    for (const QString &name : {preferred, QStringLiteral("eng"), QStringLiteral("rus")}) {
        if (installed.contains(name) && !languages.contains(name))
            languages.append(name);
    }
    return languages.isEmpty() ? installed.value(0) : languages.join(u'+');
}

Result readWords(const QByteArray &output, const QRect &imageBounds, int padding)
{
    Result result;
    QList<QByteArray> previousLine;
    for (const QByteArray &row : output.split('\n')) {
        const auto fields = row.split('\t');
        if (fields.size() < 12 || fields[0] != "5")
            continue;

        // Single-line mode can read outlines and other graphics as characters.
        if (padding > 0 && fields[10].toFloat() < 80)
            continue;
        const QString text = QString::fromUtf8(fields[11]).trimmed();
        const QRectF word(fields[6].toInt(), fields[7].toInt(), fields[8].toInt(), fields[9].toInt());
        const QRectF bounds = word.translated(-padding, -padding).intersected(imageBounds);
        if (text.isEmpty() || bounds.isEmpty())
            continue;

        const auto line = fields.mid(1, 4);
        if (line != previousLine) {
            result.lines.append(Line{});
            previousLine = line;
        }
        result.lines.last().append({text, bounds});
    }
    // In sparse-text mode Tesseract may report the whole line as one word's box.
    // Preserve reading order and trim overlaps in visual order for text selection.
    for (Line &line : result.lines) {
        QList<QRectF *> boxes;
        boxes.reserve(line.size());
        for (Word &word : line)
            boxes.append(&word.bounds);
        std::sort(boxes.begin(), boxes.end(), [](const QRectF *a, const QRectF *b) {
            return a->left() < b->left();
        });
        for (qsizetype i = 1; i < boxes.size(); ++i) {
            QRectF &previous = *boxes[i - 1];
            const QRectF &next = *boxes[i];
            if (previous.left() < next.left() && previous.intersects(next))
                previous.setRight(next.left());
        }
    }
    return result;
}

Result scanImage(const QImage &image, const QString &executable, const QString &languages,
                 QProcess &process, const QRect &imageBounds, int padding = 0)
{
    QBuffer png;
    if (!png.open(QIODevice::WriteOnly) || !image.save(&png, "PNG"))
        return {{}, QStringLiteral("Could not prepare the screenshot for text scanning."), {}};

    const QStringList arguments{QStringLiteral("stdin"), QStringLiteral("stdout"),
        QStringLiteral("-l"), languages, QStringLiteral("--psm"), padding ? QStringLiteral("7") : QStringLiteral("11"),
        QStringLiteral("-c"), QStringLiteral("tessedit_create_tsv=1")};
    if (!runTesseract(process, executable, arguments, padding ? 5000 : 30000, png.data())) {
        return {{}, process.error() == QProcess::Timedout ? QStringLiteral("Text scanning timed out.")
                                                          : QStringLiteral("Tesseract could not scan this screenshot."), {}};
    }

    const QByteArray output = process.readAllStandardOutput();
    if (!output.startsWith("level\t"))
        return {{}, QStringLiteral("Tesseract returned an unexpected result."), {}};
    return readWords(output, imageBounds, padding);
}

} // namespace

Result recognize(const QImage &source, const QString &)
{
    const auto image = visiblePixels(source);
    if (image.isNull())
        return {{}, QStringLiteral("Could not prepare the screenshot for text scanning."), {}};

    const QString executable = QStandardPaths::findExecutable(QStringLiteral("tesseract"));
    if (executable.isEmpty())
        return {{}, QStringLiteral("Text scanning requires Tesseract. Install the tesseract-ocr package."), {}};

    QProcess process;
    process.setStandardErrorFile(QProcess::nullDevice());
    if (!runTesseract(process, executable, {QStringLiteral("--list-langs")}, 3000))
        return {{}, QStringLiteral("Could not load the Tesseract languages."), {}};

    const QString languages = recognitionLanguages(process.readAllStandardOutput());
    if (languages.isEmpty())
        return {{}, QStringLiteral("Install a Tesseract language package, such as tesseract-ocr-eng."), {}};

    auto result = scanImage(image, executable, languages, process, image.rect());
    if (!result.error.isEmpty() || !result.lines.isEmpty() || image.height() > maxSingleLineHeight)
        return result;

    // Sparse mode misses some single words in tight crops. Give the line detector a border.
    const auto padded = addBorder(image, scanBorder);
    if (padded.isNull())
        return result;

    auto fallback = scanImage(padded, executable, languages, process, image.rect(), scanBorder);
    if (fallback.error.isEmpty())
        return fallback;
    return result;
}

} // namespace TextScan
