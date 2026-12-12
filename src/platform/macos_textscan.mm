#include "textscan.h"

#include <QImage>
#include <QRegularExpression>

#include <utility>

#import <CoreML/CoreML.h>
#import <Vision/Vision.h>

namespace TextScan {
namespace {

QRectF pixelBounds(CGRect bounds, QSize size)
{
    // Vision measures from the bottom left, while QImage measures from the top left.
    return QRectF(CGRectGetMinX(bounds) * size.width(),
                  (1.0 - CGRectGetMaxY(bounds)) * size.height(),
                  CGRectGetWidth(bounds) * size.width(),
                  CGRectGetHeight(bounds) * size.height());
}

Line recognizeLine(VNRecognizedTextObservation *observation, QSize size)
{
    VNRecognizedText *candidate = [observation topCandidates:1].firstObject;
    if (!candidate)
        return {};

    const auto text = QString::fromNSString(candidate.string);
    static thread_local const QRegularExpression token(
        QStringLiteral("\\S+"), QRegularExpression::UseUnicodePropertiesOption);
    auto matches = token.globalMatch(text);
    Line line;
    while (matches.hasNext()) {
        const auto match = matches.next();
        const auto range = NSMakeRange(NSUInteger(match.capturedStart()),
                                       NSUInteger(match.capturedLength()));
        auto *region = [candidate boundingBoxForRange:range error:nullptr];
        if (!region || CGRectIsEmpty(region.boundingBox)) {
            // Keep the text selectable when Vision only yields a usable box for the line.
            return {{text.trimmed(), pixelBounds(observation.boundingBox, size)}};
        }
        line.append(Word{match.captured(), pixelBounds(region.boundingBox, size)});
    }
    return line;
}

} // namespace

Result recognize(const QImage &image, const QString &)
{
    @autoreleasepool {
        auto input = image.toCGImage();
        if (!input)
            input = image.convertToFormat(QImage::Format_ARGB32_Premultiplied).toCGImage();
        if (!input)
            return {{}, QStringLiteral("Could not prepare the screenshot for text scanning.")};

        auto *request = [VNRecognizeTextRequest new];
        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        request.automaticallyDetectsLanguage = YES;
        // Avoid compiling a Neural Engine model on the first scan.
        auto *devices = [request supportedComputeStageDevicesAndReturnError:nullptr];
        for (id<MLComputeDeviceProtocol> device in devices[VNComputeStageMain]) {
            if ([device isKindOfClass:MLCPUComputeDevice.class]) {
                [request setComputeDevice:device forComputeStage:VNComputeStageMain];
                break;
            }
        }
        auto *handler = [[VNImageRequestHandler alloc] initWithCGImage:input options:@{}];
        const bool succeeded = [handler performRequests:@[request] error:nullptr];
        CGImageRelease(input);
        if (!succeeded)
            return {{}, QStringLiteral("macOS could not scan text in this screenshot.")};

        Result result;
        for (VNRecognizedTextObservation *observation in request.results) {
            auto line = recognizeLine(observation, image.size());
            if (!line.isEmpty())
                result.lines.append(std::move(line));
        }
        return result;
    }
}

} // namespace TextScan
