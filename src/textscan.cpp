#include "textscan.h"

#include <QPainter>

#include <algorithm>
#include <array>

QImage TextScan::visiblePixels(const QImage &image)
{
    if (!image.hasAlphaChannel())
        return image;

    QImage opaque(image.size(), QImage::Format_RGB32);
    if (opaque.isNull())
        return {};
    // Both light and dark glyphs remain visible against a neutral background.
    opaque.fill(QColor(128, 128, 128));
    QPainter painter(&opaque);
    painter.drawImage(opaque.rect(), image, image.rect());
    painter.end();
    opaque.setDevicePixelRatio(image.devicePixelRatio());
    return opaque;
}

QImage TextScan::addBorder(const QImage &image, int padding)
{
    if (image.isNull() || padding <= 0)
        return image;
    const auto format = image.format() == QImage::Format_Grayscale8 ? QImage::Format_Grayscale8
                                                                   : QImage::Format_RGB32;
    QImage padded(image.size() + QSize(2 * padding, 2 * padding), format);
    if (padded.isNull())
        return {};
    // A letter can touch a corner of a tight crop. Use the median edge
    // brightness so a single stroke cannot turn the border into foreground.
    const int x = image.width() - 1;
    const int y = image.height() - 1;
    std::array edge{image.pixel(0, 0), image.pixel(x, 0), image.pixel(x / 2, 0),
                    image.pixel(0, y), image.pixel(x, y)};
    std::sort(edge.begin(), edge.end(), [](QRgb a, QRgb b) { return qGray(a) < qGray(b); });
    padded.fill(QColor::fromRgb(edge[edge.size() / 2]));
    QPainter painter(&padded);
    painter.setCompositionMode(QPainter::CompositionMode_Source);
    painter.drawImage(image.rect().translated(padding, padding), image, image.rect());
    painter.end();
    padded.setDevicePixelRatio(image.devicePixelRatio());
    return padded;
}
