import Accelerate
import CoreGraphics
import Foundation

/// The marks on one screenshot and the pixels they produce.
///
/// Recent undos restore a small patch. Older ones replay the marks over the untouched original.
@MainActor
final class MarkupHistory {
    let source: CGImage
    private(set) var image: CGImage
    private(set) var count = 0
    private var marks: [Markup] = []
    private var cleanCount: Int? = 0
    private var bitmap: MarkupBitmap?
    private var patches: [Patch] = []
    private let patchBudget: Int

    private struct Patch {
        let index: Int
        let area: CGRect
        let pixels: Data
    }

    init(_ source: CGImage, patchBudget: Int = 64 << 20) {
        self.source = source
        self.patchBudget = patchBudget
        image = source
    }

    var canUndo: Bool { count > 0 }
    var canRedo: Bool { count < marks.count }
    var hasEdits: Bool { count != cleanCount }

    var redactedAreas: [CGRect] { marks[..<count].filter { $0.tool == .redact }.map(\.affectedPixels) }

    func markClean() { cleanCount = count }

    /// Returns false when the mark could not be drawn, so a failed redaction never looks applied.
    func add(_ mark: Markup) -> Bool {
        guard mark.isVisible else { return false }
        let undone = Array(marks[count...])
        marks.replaceSubrange(count..., with: [mark])
        guard redo() else {
            marks.replaceSubrange(count..., with: undone)
            return false
        }
        if let cleanCount, cleanCount >= count { self.cleanCount = nil }
        return true
    }

    @discardableResult
    func redo() -> Bool {
        guard canRedo, let bitmap = bitmap ?? MarkupBitmap(source) else { return false }
        let mark = marks[count]
        let area = mark.affectedPixels.intersection(bitmap.bounds)
        let pixels = area.isEmpty ? Data() : bitmap.pixels(in: area)
        guard bitmap.apply(mark), let result = bitmap.context.makeImage() else {
            if !area.isEmpty { bitmap.replace(area, with: pixels) }
            return false
        }
        // The first undo returns to the original, so it never needs a patch.
        if count > 0, pixels.count <= patchBudget {
            patches.append(Patch(index: count, area: area, pixels: pixels))
            var total = patches.reduce(0) { $0 + $1.pixels.count }
            while total > patchBudget { total -= patches.removeFirst().pixels.count }
        }
        self.bitmap = bitmap
        image = result
        count += 1
        return true
    }

    @discardableResult
    func undo() -> Bool {
        guard canUndo else { return false }
        if count == 1 {
            bitmap = nil
            patches = []
            image = source
        } else if let bitmap, let patch = patches.last, patch.index == count - 1 {
            if !patch.area.isEmpty { bitmap.replace(patch.area, with: patch.pixels) }
            guard let result = bitmap.context.makeImage() else { return false }
            patches.removeLast()
            image = result
        } else {
            guard let replay = MarkupBitmap(source), marks[..<(count - 1)].allSatisfy(replay.apply),
                  let result = replay.context.makeImage() else { return false }
            bitmap = replay
            image = result
        }
        count -= 1
        return true
    }
}

/// An editable 8-bit copy of a screenshot in its own color space.
@MainActor
final class MarkupBitmap {
    let context: CGContext
    let bounds: CGRect
    private let info: UInt32

    init?(_ source: CGImage) {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(source.alphaInfo)
        info = (opaque ? CGImageAlphaInfo.noneSkipFirst : .premultipliedFirst).rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let info = info
        func make(_ space: CGColorSpace?) -> CGContext? {
            guard let space, space.model == .rgb else { return nil }
            return CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                             bytesPerRow: 0, space: space, bitmapInfo: info)
        }
        guard let context = make(source.colorSpace) ?? make(CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        self.context = context
        context.setBlendMode(.copy)
        context.draw(source, in: bounds)
        context.setBlendMode(.normal)
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
    }

    func apply(_ mark: Markup) -> Bool {
        guard mark.tool == .blur else {
            mark.draw(in: context)
            return true
        }
        let area = mark.affectedPixels.intersection(bounds)
        guard !area.isEmpty else { return true }
        guard let blurred = Self.blur(pixels(in: area), width: Int(area.width), height: Int(area.height)) else {
            return false
        }
        return replace(area, with: blurred)
    }

    /// Tightly packed rows from a non-empty rectangle inside the image.
    func pixels(in area: CGRect) -> Data {
        let rowBytes = Int(area.width) * 4
        var result = Data(capacity: rowBytes * Int(area.height))
        guard let base = context.data else { return result }
        for y in Int(area.minY)..<Int(area.maxY) {
            let row = base + y * context.bytesPerRow + Int(area.minX) * 4
            result.append(row.assumingMemoryBound(to: UInt8.self), count: rowBytes)
        }
        return result
    }

    /// Draws instead of writing to memory, because images made from the context share its pixels until it draws.
    @discardableResult
    func replace(_ area: CGRect, with pixels: Data) -> Bool {
        guard let space = context.colorSpace, let provider = CGDataProvider(data: pixels as CFData),
              let patch = CGImage(width: Int(area.width), height: Int(area.height), bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: Int(area.width) * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return false }
        context.saveGState()
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.translateBy(x: area.minX, y: area.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(patch, in: CGRect(origin: .zero, size: area.size))
        context.restoreGState()
        return true
    }

    /// Three box passes approximate a Gaussian. Pixels outside the area never leak into it.
    private static func blur(_ pixels: Data, width: Int, height: Int) -> Data? {
        var input = pixels
        var output = Data(count: pixels.count)
        for _ in 0..<3 {
            let status = input.withUnsafeMutableBytes { from in
                output.withUnsafeMutableBytes { to in
                    var source = vImage_Buffer(data: from.baseAddress, height: vImagePixelCount(height),
                                               width: vImagePixelCount(width), rowBytes: width * 4)
                    var target = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(height),
                                               width: vImagePixelCount(width), rowBytes: width * 4)
                    return vImageBoxConvolve_ARGB8888(&source, &target, nil, 0, 0, 31, 31, nil,
                                                      vImage_Flags(kvImageEdgeExtend))
                }
            }
            guard status == kvImageNoError else { return nil }
            swap(&input, &output)
        }
        return input
    }
}
