import AppKit
import CoreML
import Testing
import Vision
@testable import FreezeCut

@MainActor
struct TextScanTests {
    /// Two short lines, then a line with a distant second column.
    private let page = TextScan.Page(lines: [
        [word("Hello", 10, 10), word("world", 65, 10)],
        [],
        [word("Привет", 10, 40)],
        [word("left", 10, 70), word("right", 400, 70)],
    ])

    private static func word(_ text: String, _ x: CGFloat, _ y: CGFloat) -> TextScan.Word {
        .init(text: text, bounds: CGRect(x: x, y: y, width: 50, height: 20))
    }

    private static func picture(_ text: String, width: Int, height: Int, size: CGFloat,
                                alpha: Bool = false) throws -> CGImage {
        let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info.rawValue))
        if !alpha {
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(in: CGRect(x: 4, y: 0, width: width, height: height),
                                withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return try #require(context.makeImage())
    }

    @Test func textAndRanges() {
        #expect(page.string == "Hello world\nПривет\nleft right")
        #expect(page.text(in: 1...3) == "world\nПривет\nleft")
        #expect(page.words(in: page.range(of: 1...2)) == 1...2)
        #expect(page.words(in: NSRange(location: 5, length: 1)) == nil)
    }

    @Test func hitTesting() {
        func hit(_ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1, dragging: Bool = false) -> Int? {
            page.word(near: CGPoint(x: x, y: y), scale: scale, dragging: dragging)
        }
        #expect(hit(70, 15) == 1)
        #expect(hit(200, 50) == nil)
        #expect(hit(66, 50) == 2)
        #expect(hit(66, 50, scale: 4) == nil)
        // Past the end of a short line, the drag stays on its row.
        #expect(hit(410, 55, dragging: true) == 2)
        #expect(page.word(from: 1, movingLines: 1) == 2)
        #expect(page.word(from: 4, movingLines: 1) == 4)
    }

    @Test func highlightsJoinWordsButNotColumns() {
        let plain = page.highlights(selection: nil)
        #expect(plain.map(\.box.width) == [105, 50, 50, 50])
        let selected = page.highlights(selection: 1...2)
        #expect(selected.map(\.selected) == [false, true, true, false, false])
    }

    @Test func preparesTransparentTightCropsWithoutLeakingHiddenColors() throws {
        var pixels = Data()
        for y in 0..<6 {
            for x in 0..<10 {
                let glyph = (2..<8).contains(x) && (2..<4).contains(y)
                pixels.append(contentsOf: glyph ? [0, 0, 0, 255] : [255, 0, 0, 0])
            }
        }
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let image = try #require(CGImage(width: 10, height: 6, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 40,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let output = try #require(TextScan.prepared(image, border: 24))
        #expect(output.width == 58 && output.height == 54)
        #expect(output.alphaInfo == .noneSkipLast)
        let data = try #require(output.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        func rgb(_ x: Int, _ y: Int) -> [UInt8] {
            let pixel = bytes + y * output.bytesPerRow + x * 4
            return [pixel[0], pixel[1], pixel[2]]
        }
        #expect(rgb(28, 27) == [0, 0, 0])
        #expect(rgb(24, 24).allSatisfy { (125...130).contains($0) })
        #expect(rgb(0, 0) == rgb(24, 24) && rgb(57, 53) == rgb(24, 24))
    }

    // Some virtual Macs cannot execute even a standalone Vision request. Probe the OS directly
    // so a FreezeCut error or an incorrect recognition result always fails the test.
    private nonisolated static let visionCheck = Task.detached {
        let sample = try await picture("Test", width: 400, height: 120, size: 44)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        if let cpu = try? request.supportedComputeStageDevices[.main]?.first(where: {
            if case .cpu = $0 { true } else { false }
        }) {
            request.setComputeDevice(cpu, for: .main)
        }
        do {
            try VNImageRequestHandler(cgImage: sample).perform([request])
            return true
        } catch {
            print("Standalone Vision request failed: \(error)")
            return false
        }
    }

    @Test(.enabled("Requires a working Vision text recognizer") { try await TextScanTests.visionCheck.value },
          .timeLimit(.minutes(5)))
    func recognizesWordsInPlace() async throws {
        let image = try Self.picture("Hello world\nSecond line", width: 640, height: 160, size: 48, alpha: true)
        let page = try await TextScan.recognize(image)
        #expect(page.string == "Hello world\nSecond line")
        try #require(page.words.count == 4)
        #expect(page.words[0].bounds.maxX <= page.words[1].bounds.minX + 8)
        #expect(page.words[0].bounds.maxY <= page.words[2].bounds.minY + 16)
        let rest = try await TextScan.recognize(image, excluding: [CGRect(x: 0, y: 0, width: 640, height: 64)])
        #expect(rest.string == "Second line")
    }

    @Test(.enabled("Requires a working Vision text recognizer") { try await TextScanTests.visionCheck.value },
          .timeLimit(.minutes(5)))
    func recognizesTightCrop() async throws {
        let image = try Self.picture("Hello world", width: 120, height: 22, size: 18)
        let page = try await TextScan.recognize(image)
        #expect(page.string == "Hello world")
        #expect(page.words.allSatisfy { CGRect(x: 0, y: 0, width: 120, height: 22).contains($0.bounds) })
    }

    @Test func sheetSelectsAndCopies() async throws {
        let image = try Self.picture("", width: 480, height: 120, size: 20)
        let page = page
        let controller = ScanViewController(image: image) { _ in page }
        controller.pasteboard = NSPasteboard(name: .init("FreezeCutTests.\(UUID().uuidString)"))
        defer { controller.pasteboard.releaseGlobally() }
        controller.scan()
        await controller.task?.value

        controller.copyText(all: false)
        #expect(controller.pasteboard.string(forType: .string) == nil)
        controller.textView.setAccessibilitySelectedTextRange(page.range(of: 0...2))
        controller.copyText(all: false)
        #expect(controller.pasteboard.string(forType: .string) == "Hello world\nПривет")
        controller.copyText(all: true)
        #expect(controller.pasteboard.string(forType: .string) == page.string)
        controller.stop()
    }

    @Test func dismissedScanIgnoresItsResult() async throws {
        let page = page
        let controller = ScanViewController(image: try Self.picture("", width: 40, height: 40, size: 20)) { _ in page }
        controller.scan()
        let task = controller.task
        controller.stop()
        await task?.value
        #expect(controller.textView.page.words.isEmpty)
    }
}
