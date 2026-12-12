#include "textscan.h"

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <QImage>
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

} // namespace

Result recognize(const QImage &image, const QString &language)
{
    if (image.isNull())
        return {};

    try {
        const Apartment apartment;
        const auto engine = preferredEngine(language);
        if (!engine)
            return {{}, QStringLiteral("Install an OCR language in Windows Settings to scan text.")};

        const auto maximum = static_cast<int>(OcrEngine::MaxImageDimension());
        QImage pixels = image;
        if (image.width() > maximum || image.height() > maximum) {
            const auto size = image.size().scaled(maximum, maximum, Qt::KeepAspectRatio).expandedTo({1, 1});
            pixels = image.scaled(size, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        }
        pixels = pixels.convertToFormat(QImage::Format_Grayscale8);
        if (pixels.isNull())
            return {{}, QStringLiteral("Could not prepare the image for text recognition.")};

        // The editor expects coordinates in the original image, including on high-DPI displays.
        const qreal scaleX = qreal(image.width()) / pixels.width();
        const qreal scaleY = qreal(image.height()) / pixels.height();
        const auto recognized = engine.RecognizeAsync(toSoftwareBitmap(pixels)).get();
        Result result;
        result.languages << QString::fromWCharArray(engine.RecognizerLanguage().LanguageTag().c_str());
        for (const auto &installed : OcrEngine::AvailableRecognizerLanguages()) {
            const auto tag = QString::fromWCharArray(installed.LanguageTag().c_str());
            if (tag != result.languages.first())
                result.languages.append(tag);
        }
        for (const auto &recognizedLine : recognized.Lines()) {
            Line line;
            for (const auto &word : recognizedLine.Words()) {
                const auto text = word.Text();
                const auto rect = word.BoundingRect();
                line.append({QString::fromWCharArray(text.c_str(), text.size()),
                             QRectF(rect.X * scaleX, rect.Y * scaleY, rect.Width * scaleX, rect.Height * scaleY)});
            }
            if (!line.isEmpty())
                result.lines.append(std::move(line));
        }
        return result;
    } catch (const winrt::hresult_error &) {
        return {{}, QStringLiteral("Windows could not scan this image for text.")};
    }
}

} // namespace TextScan
