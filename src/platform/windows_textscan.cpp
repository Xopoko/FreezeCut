#include "textscan.h"
#include "localization.h"

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <QImage>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <utility>

namespace TextScan {
namespace {

using winrt::Windows::Graphics::Imaging::BitmapPixelFormat;
using winrt::Windows::Graphics::Imaging::SoftwareBitmap;
using winrt::Windows::Media::Ocr::OcrEngine;
using winrt::Windows::Storage::Streams::Buffer;

struct Apartment {
    Apartment() { winrt::init_apartment(winrt::apartment_type::multi_threaded); }
    ~Apartment() { winrt::uninit_apartment(); }
};

OcrEngine preferredEngine(const QString &language)
{
    if (!language.isEmpty()) {
        const winrt::Windows::Globalization::Language selected(language.toStdWString());
        if (auto engine = OcrEngine::TryCreateFromLanguage(selected))
            return engine;
    }
    if (auto engine = OcrEngine::TryCreateFromUserProfileLanguages())
        return engine;

    const auto languages = OcrEngine::AvailableRecognizerLanguages();
    return languages.Size() ? OcrEngine::TryCreateFromLanguage(languages.GetAt(0)) : nullptr;
}

SoftwareBitmap toSoftwareBitmap(const QImage &image)
{
    const auto length = static_cast<std::uint32_t>(qint64(image.width()) * image.height());
    const Buffer buffer(length);
    buffer.Length(length);
    auto *destination = buffer.data();
    for (int y = 0; y < image.height(); ++y) {
        std::memcpy(destination, image.constScanLine(y), image.width());
        destination += image.width();
    }
    return SoftwareBitmap::CreateCopyFromBuffer(buffer, BitmapPixelFormat::Gray8, image.width(), image.height());
}

QVector<Line> recognizeWords(const OcrEngine &engine, const QImage &pixels, QSize original, int padding = 0)
{
    const qreal scaleX = qreal(original.width()) / (pixels.width() - 2 * padding);
    const qreal scaleY = qreal(original.height()) / (pixels.height() - 2 * padding);
    const QRectF imageBounds{QPointF(), QSizeF(original)};
    const auto recognized = engine.RecognizeAsync(toSoftwareBitmap(pixels)).get();
    QVector<Line> lines;
    for (const auto &recognizedLine : recognized.Lines()) {
        Line line;
        for (const auto &word : recognizedLine.Words()) {
            const auto text = word.Text();
            const auto rect = word.BoundingRect();
            const QRectF bounds((rect.X - padding) * scaleX, (rect.Y - padding) * scaleY,
                                rect.Width * scaleX, rect.Height * scaleY);
            const auto clipped = bounds.intersected(imageBounds);
            if (!text.empty() && !clipped.isEmpty())
                line.append({QString::fromWCharArray(text.c_str(), text.size()), clipped});
        }
        if (!line.isEmpty())
            lines.append(std::move(line));
    }
    return lines;
}

QImage padSmallCapture(const QImage &pixels, int maximum, int padding)
{
    const int limit = maximum - 2 * padding;
    QSize size = pixels.size() * 3;
    if (std::max(size.width(), size.height()) > limit)
        size.scale(limit, limit, Qt::KeepAspectRatio);
    size = size.expandedTo({1, 1});
    const QImage enlarged = pixels.scaled(size, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
        .convertToFormat(QImage::Format_Grayscale8);
    return addBorder(enlarged, padding);
}

} // namespace

Result recognize(const QImage &image, const QString &language)
{
    if (image.isNull())
        return {};

    try {
        const Apartment apartment;
        const auto engine = preferredEngine(language);
        if (!engine)
            return {{}, i18n::text("Install an OCR language in Windows Settings to scan text.")};

        const auto maximum = static_cast<int>(OcrEngine::MaxImageDimension());
        QImage pixels = visiblePixels(image);
        if (image.width() > maximum || image.height() > maximum) {
            const auto size = image.size().scaled(maximum, maximum, Qt::KeepAspectRatio).expandedTo({1, 1});
            pixels = pixels.scaled(size, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        }
        pixels.convertTo(QImage::Format_Grayscale8);
        if (pixels.isNull())
            return {{}, i18n::text("Could not prepare the image for text recognition.")};

        Result result;
        result.lines = recognizeWords(engine, pixels, image.size());
        // A tight crop can leave too little room for Windows OCR to detect a line.
        constexpr int cropPadding = 32;
        if (result.lines.isEmpty() && std::min(pixels.width(), pixels.height()) <= 96
            && maximum > 2 * cropPadding) {
            const auto enlarged = padSmallCapture(pixels, maximum, cropPadding);
            if (!enlarged.isNull())
                result.lines = recognizeWords(engine, enlarged, image.size(), cropPadding);
        }
        result.languages << QString::fromWCharArray(engine.RecognizerLanguage().LanguageTag().c_str());
        for (const auto &installed : OcrEngine::AvailableRecognizerLanguages()) {
            const auto tag = QString::fromWCharArray(installed.LanguageTag().c_str());
            if (tag != result.languages.first())
                result.languages.append(tag);
        }
        return result;
    } catch (const winrt::hresult_error &) {
        return {{}, i18n::text("Windows could not scan this image for text.")};
    }
}

} // namespace TextScan
