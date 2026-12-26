import CoreML
import Foundation
import Vision

/// On-device text recognition and the selection rules shared by mouse, keyboard and accessibility.
nonisolated enum TextScan {
    typealias Recognizer = @Sendable (CGImage) async throws -> Page

    nonisolated struct Word: Equatable, Sendable {
        var text: String
        /// Pixels in the source image, origin at the top left.
        var bounds: CGRect
    }

    nonisolated enum Failure: Error {
        case preparation, recognition

        var message: String {
            switch self {
            case .preparation: L("Could not prepare the screenshot for text scanning.")
            case .recognition: L("macOS could not scan text in this screenshot.")
            }
        }
    }

    nonisolated struct Page: Equatable, Sendable {
        /// Words of every line in reading order.
        private(set) var words: [Word] = []
        /// Word indices of each line.
        private(set) var lines: [Range<Int>] = []
        /// Words joined with spaces, lines joined with newlines.
        private(set) var string = ""
        /// UTF-16 position of each word in `string`.
        private(set) var ranges: [NSRange] = []

        init(lines source: [[Word]] = []) {
            for line in source where !line.isEmpty {
                let start = words.count
                for word in line {
                    if !words.isEmpty { string += words.count == start ? "\n" : " " }
                    ranges.append(NSRange(location: string.utf16.count, length: word.text.utf16.count))
                    string += word.text
                    words.append(word)
                }
                lines.append(start..<words.count)
            }
        }

        func range(of selection: ClosedRange<Int>) -> NSRange {
            NSUnionRange(ranges[selection.lowerBound], ranges[selection.upperBound])
        }

        func text(in selection: ClosedRange<Int>) -> String {
            (string as NSString).substring(with: range(of: selection))
        }

        /// The words touched by a UTF-16 range of `string`.
        func words(in range: NSRange) -> ClosedRange<Int>? {
            guard let first = ranges.firstIndex(where: { NSIntersectionRange($0, range).length > 0 }),
                  let last = ranges.lastIndex(where: { NSIntersectionRange($0, range).length > 0 })
            else { return nil }
            return first...last
        }

        func line(of word: Int) -> Int {
            lines.firstIndex { $0.contains(word) } ?? 0
        }

        /// The word under a click, or while dragging the closest word on the closest row.
        /// `scale` is the number of screen points per image pixel.
        func word(near point: CGPoint, scale: CGFloat, dragging: Bool, crossing: CGRect? = nil) -> Int? {
            var best = dragging ? CGFloat.infinity : 64
            var bestRow = CGFloat.infinity
            var result: Int?
            for (index, word) in words.enumerated() {
                let box = word.bounds
                if let crossing, !crossing.intersects(box) { continue }
                let dx = (point.x - min(max(point.x, box.minX), box.maxX)) * scale
                let dy = (point.y - min(max(point.y, box.minY), box.maxY)) * scale
                let distance = dx * dx + 4 * dy * dy
                // Dragging past a short line stays on that line, even when a word
                // on the next one is horizontally closer to the pointer.
                let row = max(0, abs(dy) - 2)
                if dragging ? (row < bestRow || (row == bestRow && distance < best)) : distance < best {
                    (best, bestRow, result) = (distance, row, index)
                }
            }
            return result
        }

        /// The horizontally closest word on the line above or below.
        func word(from index: Int, movingLines offset: Int) -> Int {
            let target = line(of: index) + offset
            guard lines.indices.contains(target) else { return offset < 0 ? 0 : words.count - 1 }
            let x = words[index].bounds.midX
            return lines[target].min { abs(words[$0].bounds.midX - x) < abs(words[$1].bounds.midX - x) } ?? index
        }

        /// Highlight boxes. Nearby words on a line share one box; wide gaps between columns stay clear.
        func highlights(selection: ClosedRange<Int>?) -> [(box: CGRect, selected: Bool)] {
            var result: [(box: CGRect, selected: Bool)] = []
            for line in lines {
                for index in line {
                    let box = words[index].bounds
                    let selected = selection?.contains(index) ?? false
                    if index != line.lowerBound, let last = result.last, last.selected == selected,
                       last.box.insetBy(dx: -box.height, dy: 0).intersects(box) {
                        result[result.count - 1].box = last.box.union(box)
                    } else {
                        result.append((box, selected))
                    }
                }
            }
            return result
        }
    }

    /// Words centred inside `excluded` pixel rectangles (solid redactions, for example) are dropped.
    static func recognize(_ image: CGImage, excluding excluded: [CGRect] = []) async throws -> Page {
        // Cancelling is the one VNRequest call that is safe from another thread.
        nonisolated(unsafe) let request = VNRecognizeTextRequest()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Vision blocks, so keep it off the cooperative thread pool.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try autoreleasepool { try perform(request, on: image, excluding: excluded) }
                    })
                }
            }
        } onCancel: {
            request.cancel()
        }
    }

    private static func perform(_ request: VNRecognizeTextRequest, on image: CGImage,
                                excluding excluded: [CGRect]) throws -> Page {
        // Vision can miss a tightly cropped line if the glyphs touch the image edges.
        let border = image.height < 32 ? 24 : 0
        guard let input = prepared(image, border: border) else { throw Failure.preparation }

        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        // Prefer the CPU for the main stage to reduce initial model setup time.
        if let cpu = try? request.supportedComputeStageDevices[.main]?.first(where: {
            if case .cpu = $0 { true } else { false }
        }) {
            request.setComputeDevice(cpu, for: .main)
        }
        do {
            try VNImageRequestHandler(cgImage: input).perform([request])
        } catch {
            throw Failure.recognition
        }

        let size = CGSize(width: input.width, height: input.height)
        let source = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return Page(lines: (request.results ?? []).map { observation in
            words(in: observation, size: size).compactMap { word in
                var word = word
                word.bounds = word.bounds.offsetBy(dx: -CGFloat(border), dy: -CGFloat(border)).intersection(source)
                let center = CGPoint(x: word.bounds.midX, y: word.bounds.midY)
                return word.bounds.isEmpty || excluded.contains { $0.contains(center) } ? nil : word
            }
        })
    }

    private static func words(in observation: VNRecognizedTextObservation, size: CGSize) -> [Word] {
        // Vision measures from the bottom left.
        func pixels(_ box: CGRect) -> CGRect {
            CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                   width: box.width * size.width, height: box.height * size.height)
        }
        guard let candidate = observation.topCandidates(1).first else { return [] }
        var words: [Word] = []
        for token in candidate.string.split(whereSeparator: \.isWhitespace) {
            guard let box = try? candidate.boundingBox(for: token.startIndex..<token.endIndex)?.boundingBox,
                  !box.isEmpty else {
                // Keep the text selectable when Vision only yields a usable box for the line.
                let line = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return [Word(text: line, bounds: pixels(observation.boundingBox))]
            }
            words.append(Word(text: String(token), bounds: pixels(box)))
        }
        return words
    }

    /// Flattens transparency, so hidden RGB data never reaches Vision, and pads tight crops.
    static func prepared(_ image: CGImage, border: Int) -> CGImage? {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        if opaque && border == 0 { return image }

        let width = image.width + 2 * border, height = image.height + 2 * border
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let content = CGRect(x: border, y: border, width: image.width, height: image.height)
        // Both light and dark glyphs remain visible against a neutral background.
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(content)
        context.draw(image, in: content)

        if border > 0, let data = context.data {
            // A letter can touch a corner of a tight crop. The median edge brightness
            // keeps a single stroke from turning the border into foreground.
            let right = image.width - 1, bottom = image.height - 1
            let corners: [(x: Int, y: Int)] = [(0, 0), (right, 0), (right / 2, 0), (0, bottom), (right, bottom)]
            let colors = corners.map { x, y -> SIMD3<Int> in
                let pixel = data.advanced(by: (y + border) * context.bytesPerRow + (x + border) * 4)
                    .assumingMemoryBound(to: UInt8.self)
                return SIMD3(Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
            }
            let luma = SIMD3(11, 16, 5)
            let edge = colors.sorted { ($0 &* luma).wrappedSum() < ($1 &* luma).wrappedSum() }[2]
            context.setFillColor(CGColor(srgbRed: CGFloat(edge.x) / 255, green: CGFloat(edge.y) / 255,
                                         blue: CGFloat(edge.z) / 255, alpha: 1))
            context.addRect(CGRect(x: 0, y: 0, width: width, height: height))
            context.addRect(content)
            context.fillPath(using: .evenOdd)
        }
        return context.makeImage()
    }
}
