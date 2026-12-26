import AppKit
import ScreenCaptureKit
import Testing
@testable import FreezeCut

@Suite struct CaptureTests {
    /// Each pixel encodes its column in red and its row in green.
    private func image(_ width: Int, _ height: Int, blue: UInt8 = 0) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                data[offset] = UInt8(x)
                data[offset + 1] = UInt8(y)
                data[offset + 2] = blue
                data[offset + 3] = 255
            }
        }
        return context.makeImage()!
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.assumingMemoryBound(to: UInt8.self) + (y * image.width + x) * 4
        return (0..<4).map { data[$0] }
    }

    /// A Retina display with a lower, shorter 1x display to its left.
    private var desktop: FrozenDesktop {
        FrozenDesktop(displays: [
            FrozenDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 100, height: 80), image: image(200, 160)),
            FrozenDisplay(id: 2, bounds: CGRect(x: -50, y: 20, width: 50, height: 40), image: image(50, 40, blue: 200)),
        ])
    }

    @Test func cropsExactRetinaPixels() throws {
        let crop = try #require(desktop.crop(CGRect(x: 10.5, y: 20, width: 30, height: 15.5)))
        #expect(crop.width == 60 && crop.height == 31)
        #expect(pixel(crop, 0, 0) == [21, 40, 0, 255])
        #expect(pixel(crop, 59, 30) == [80, 70, 0, 255])
    }

    @Test func joinsDisplaysAtHighestDensityAndLeavesGapsTransparent() throws {
        let area = CGRect(x: -10, y: 10, width: 20, height: 20)
        let plan = try #require(desktop.cropPlan(for: area))
        let crop = try #require(desktop.crop(area))
        #expect(plan.width == 40 && plan.height == 40)
        #expect(crop.width == 40 && crop.height == 40)
        #expect(pixel(crop, 20, 0) == [0, 20, 0, 255])
        #expect(pixel(crop, 39, 39) == [19, 59, 0, 255])
        #expect(pixel(crop, 0, 0)[3] == 0)
        #expect(pixel(crop, 5, 30)[2] == 200)
    }

    @Test func pointerReachesOuterEdgesOnly() {
        #expect(desktop.selectionPoint(CGPoint(x: 99, y: 79.5)) == CGPoint(x: 100, y: 80))
        #expect(desktop.selectionPoint(CGPoint(x: -1, y: 59)) == CGPoint(x: -1, y: 60))
        #expect(desktop.selectionPoint(CGPoint(x: 500, y: -9)) == CGPoint(x: 100, y: 0))
    }

    @Test func clickPicksFrontWindowOrDisplay() {
        let windows = [CGRect(x: 10, y: 10, width: 20, height: 20), CGRect(x: 0, y: 0, width: 60, height: 60)]
        var state = SelectionState(desktop: desktop, windows: windows)
        state.hover(CGPoint(x: 15, y: 15))
        #expect(state.selection == windows[0])
        state.press(CGPoint(x: 15, y: 15))
        #expect(state.release(at: CGPoint(x: 16, y: 16)) == .window(0))
        state.press(CGPoint(x: 30, y: 15))
        #expect(state.release(at: CGPoint(x: 30, y: 15)) == .window(1))
        state.press(CGPoint(x: -20, y: 30))
        #expect(state.release(at: CGPoint(x: -20, y: 30)) == .display(1))
    }

    @Test func dragSelectsRegionAndNeverBecomesClick() {
        var state = SelectionState(desktop: desktop, windows: [CGRect(x: 0, y: 0, width: 60, height: 60)])
        state.press(CGPoint(x: 40, y: 40))
        state.drag(to: CGPoint(x: 20, y: 30))
        #expect(state.isDragging && state.highlighted == nil)
        #expect(state.release(at: CGPoint(x: 10, y: 20)) == .region(CGRect(x: 10, y: 20, width: 30, height: 20)))

        state = SelectionState(desktop: desktop, windows: [])
        state.press(CGPoint(x: 40, y: 40))
        state.drag(to: CGPoint(x: 20, y: 30))
        #expect(state.release(at: CGPoint(x: 40, y: 40)) == nil)
        #expect(!state.isDragging && !state.isPressed)
    }

    @Test func detectsBlankWindows() throws {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        #expect(FrozenDesktop.isBlank(try #require(context.makeImage())))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 3, y: 0, width: 1, height: 1))
        #expect(!FrozenDesktop.isBlank(try #require(context.makeImage())))
    }

    /// Limit capture to the test process. No screen recording permission or access to other apps is needed.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["FREEZECUT_TEST_WINDOW"] == "1"))
    func capturesOwnWindowAtNativeScale() async throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: CGRect(x: 24, y: 150, width: 312, height: 170),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = NSColor(srgbRed: 0.1, green: 0.7, blue: 0.4, alpha: 1)
        panel.hasShadow = false
        panel.orderBack(nil)
        defer { panel.close() }
        try await Task.sleep(for: .milliseconds(200))
        let content = try await SCShareableContent.currentProcess
        let window = try #require(content.windows.first { Int($0.windowID) == panel.windowNumber })
        let capture = try await ScreenshotRenderer.image(of: window)
        let size = panel.convertToBacking(panel.contentView!.bounds).size
        #expect(capture.width == Int(size.width) && capture.height == Int(size.height))
        let sample = pixel(capture, capture.width / 2, capture.height / 2)
        #expect(sample[1] > sample[2] && sample[2] > sample[0] && sample[3] == 255)
    }

    @MainActor @Test func unavailableDisplayFailsInsteadOfCancelling() async {
        let missing = FrozenDisplay(id: 0, bounds: CGRect(x: 0, y: 0, width: 10, height: 10), image: image(10, 10))
        await #expect(throws: CaptureError.screenUnavailable) {
            try await RegionSelector(desktop: FrozenDesktop(displays: [missing]), windows: []).choose()
        }
    }

    @MainActor @Test func activatingCancelNeverPressesTheWindowBehindIt() throws {
        let frame = CGRect(x: -900, y: 200, width: 900, height: 600)
        let display = FrozenDisplay(id: 1, bounds: frame, image: image(90, 60))
        let selector = RegionSelector(desktop: FrozenDesktop(displays: [display]), windows: [frame])
        let overlay = SelectionOverlay(display: display, topInset: 32, selector: selector)
        overlay.layoutSubtreeIfNeeded()
        let button = overlay.cancelButton.convert(overlay.cancelButton.bounds, to: overlay)
        try #require(!button.isEmpty)
        let cancel = CGPoint(x: frame.minX + button.midX, y: frame.minY + button.midY)

        let window = CGPoint(x: frame.midX, y: frame.midY)
        overlay.activate(at: window)
        #expect(selector.state.cursor == window && selector.state.highlighted == 0)
        overlay.pointerMoved(to: overlay.viewPoint(cancel))
        overlay.activate(at: cancel)
        #expect(selector.state.cursor == window && selector.state.highlighted == nil)
    }

    @MainActor @Test func badgeStaysInsideDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 400, height: 300)
        let size = CGSize(width: 90, height: 26)
        for selection in [CGRect(x: 10, y: 10, width: 100, height: 50), CGRect(x: 300, y: 200, width: 100, height: 100), screen] {
            let frame = SelectionOverlay.badgeFrame(size: size, near: selection, in: screen)
            #expect(frame.map(screen.contains) == true)
        }
        #expect(SelectionOverlay.badgeFrame(size: size, near: screen, in: CGRect(x: 0, y: 0, width: 80, height: 80)) == nil)
    }
}
