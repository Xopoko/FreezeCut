import AppKit
import CoreGraphics
import Testing
@testable import FreezeCut

@MainActor
struct EditorTests {
    @Test func marksChangeOnlyTheirPixels() throws {
        let source = try image(96, 72) { x, y in (x + y) % 2 == 0 ? .black : .white }
        let history = MarkupHistory(source)
        #expect(history.add(Markup(tool: .arrow, color: 0xff0000, width: 5, points: [.init(x: 8, y: 10), .init(x: 32, y: 10)])))
        #expect(try pixel(history.image, 18, 10) == Pixel(255, 0, 0))
        #expect(try pixel(history.image, 52, 31) == pixel(source, 52, 31))

        #expect(history.add(Markup(tool: .blur, color: 0, width: 9, points: [.init(x: 40, y: 20), .init(x: 65, y: 46)])))
        let blurred = try pixel(history.image, 52, 31)
        #expect((20..<235).contains(blurred.red) && blurred.red == blurred.blue)
        #expect(try pixel(history.image, 39, 31) == pixel(source, 39, 31))
        #expect(try pixel(history.image, 65, 31) == pixel(source, 65, 31))

        #expect(history.add(Markup(tool: .redact, color: 0x0000ff, width: 5, points: [.init(x: 30.4, y: 61), .init(x: 12, y: 40)])))
        for (x, y) in [(12, 40), (30, 60), (20, 50)] {
            #expect(try pixel(history.image, x, y) == Pixel(0x13, 0x15, 0x22))
        }
        #expect(try pixel(history.image, 31, 50) == pixel(source, 31, 50))
        #expect(try pixel(history.image, 90, 67) == pixel(source, 90, 67))
        #expect(history.redactedAreas == [CGRect(x: 12, y: 40, width: 19, height: 21)])
        #expect(history.image.width == 96 && history.image.height == 72)
    }

    @Test func affectedPixelsCoverTheWholeMark() throws {
        let source = try image(110, 80) { _, _ in .white }
        let marks = [
            Markup(tool: .pen, color: 0xff0000, width: 9, points: [.init(x: 12, y: 56), .init(x: 32, y: 8), .init(x: 45, y: 54)]),
            Markup(tool: .pen, color: 0xff0000, width: 16, points: [.init(x: 50, y: 40)]),
            Markup(tool: .arrow, color: 0x0000ff, width: 16, points: [.init(x: 35, y: 65), .init(x: 80, y: 23)]),
            Markup(tool: .rectangle, color: 0x0000ff, width: 10, points: [.init(x: 80, y: 60), .init(x: 30, y: 20)])
        ]
        for mark in marks {
            let history = MarkupHistory(source)
            #expect(history.add(mark))
            let changed = try pixels(history.image).enumerated().filter { $0.element != .white }.map {
                CGPoint(x: Double($0.offset % 110) + 0.5, y: Double($0.offset / 110) + 0.5)
            }
            #expect(!changed.isEmpty)
            #expect(changed.allSatisfy(mark.affectedPixels.contains))
        }
    }

    @Test(arguments: [64 << 20, 3000, 0]) func undoRestoresEveryStep(patchBudget: Int) throws {
        let source = try image(120, 90) { x, y in Pixel(UInt8(x), UInt8(y), UInt8(x ^ y), 200) }
        let history = MarkupHistory(source, patchBudget: patchBudget)
        var steps = [try pixels(source)]
        for (index, tool) in (MarkupTool.allCases + MarkupTool.allCases).enumerated() {
            let start = CGPoint(x: 5 + index * 6, y: 8 + index * 3)
            #expect(history.add(Markup(tool: tool, color: 0x60d9a2, width: 6,
                                       points: [start, .init(x: start.x + 40, y: start.y + 30)])))
            steps.append(try pixels(history.image))
        }
        for step in steps.indices.dropLast().reversed() {
            #expect(history.undo())
            #expect(try pixels(history.image) == steps[step])
        }
        #expect(history.image === source)
        #expect(!history.undo())
        for step in steps.indices.dropFirst() {
            #expect(history.redo())
            #expect(try pixels(history.image) == steps[step])
        }
        #expect(!history.redo())
    }

    @Test func editsAreComparedWithTheLastSavedStep() throws {
        let history = MarkupHistory(try image(60, 60) { _, _ in .white })
        let mark = Markup(tool: .redact, color: 0, width: 2, points: [.init(x: 5, y: 5), .init(x: 30, y: 30)])
        #expect(!history.hasEdits)
        #expect(!history.add(Markup(tool: .arrow, color: 0, width: 2, points: [.init(x: 5, y: 5)])))
        #expect(!history.hasEdits)
        #expect(history.add(mark))
        #expect(history.hasEdits)
        history.markClean()
        #expect(!history.hasEdits)
        history.undo()
        #expect(history.hasEdits)
        history.redo()
        #expect(!history.hasEdits)
        history.undo()
        // The saved step is gone once a new mark replaces it.
        #expect(history.add(mark))
        #expect(history.hasEdits && !history.canRedo)
    }

    @Test func mouseAndKeyboardEditTheScreenshot() throws {
        let editor = EditorController(onCapture: { _ in }, onLibrary: {}, onSettings: {}, onClose: {})
        let window = try #require(editor.window)
        #expect(editor.renderedImage == nil && !editor.hasEdits)
        let source = try image(200, 100) { _, _ in .white }
        editor.setImage(source)
        window.contentView?.layoutSubtreeIfNeeded()
        let canvas = try #require(canvas(in: window))
        #expect(editor.renderedImage === source)

        #expect(editor.handleKey(try key("x", 7, in: window)))
        #expect(canvas.style.tool == .redact)
        try drag(canvas, from: CGPoint(x: 0.1, y: 0.2), to: CGPoint(x: 0.5, y: 0.6))
        #expect(editor.hasEdits && window.isDocumentEdited)
        let edited = try #require(editor.renderedImage)
        #expect(try pixel(edited, 60, 40) == Pixel(0x13, 0x15, 0x22))
        #expect(try pixel(edited, 60, 80) == .white)

        #expect(window.performKeyEquivalent(with: try key("z", 6, .command, in: window)))
        #expect(editor.renderedImage === source && !editor.hasEdits)
        #expect(!window.performKeyEquivalent(with: try key("z", 6, .command, in: window)))
        #expect(window.tryToPerform(#selector(EditorWindow.redo(_:)), with: nil))
        #expect(try pixels(#require(editor.renderedImage)) == pixels(edited))

        // Escape abandons the current drag.
        #expect(editor.handleKey(try key("p", 35, in: window)))
        try mouse(.leftMouseDown, canvas, CGPoint(x: 0.8, y: 0.8))
        #expect(canvas.draft != nil)
        #expect(editor.handleKey(try key("\u{1b}", 53, in: window)))
        try mouse(.leftMouseUp, canvas, CGPoint(x: 0.9, y: 0.9))
        #expect(try pixels(#require(editor.renderedImage)) == pixels(edited))

        editor.setImage(nil)
        #expect(editor.renderedImage == nil && !editor.hasEdits)
    }

    @Test func zoomFitsAndKeepsThePointerInPlace() throws {
        let view = MarkupScrollView()
        view.setFrameSize(NSSize(width: 500, height: 400))
        view.show(try image(3000, 1200) { _, _ in .white })
        #expect(view.isFit && view.zoom < 1)
        #expect(view.bounds.contains(view.convert(view.canvas.imageRect, from: view.canvas)))

        view.setZoom(2)
        let anchor = NSPoint(x: 130, y: 90)
        let position = { () -> CGPoint in
            let point = view.canvas.convert(anchor, from: view), rect = view.canvas.imageRect
            return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
        }
        let before = position()
        view.setZoom(4, around: anchor)
        #expect(abs(position().x - before.x) < 0.001 && abs(position().y - before.y) < 0.001)

        view.setZoom(100)
        #expect(view.zoom == 8 && !view.isFit)
        view.fit()
        #expect(view.isFit && view.zoom < 1)
    }

    @Test func closingReportsOnce() throws {
        var closed = 0
        let editor = EditorController(onCapture: { _ in }, onLibrary: {}, onSettings: {}, onClose: { closed += 1 })
        let window = try #require(editor.window)
        window.orderOut(nil)
        #expect(closed == 0)
        window.close()
        #expect(closed == 1 && editor.window === window)
    }

    @Test func closingAsksAboutUnsavedMarks() throws {
        var closedWith: CGImage?
        var editor: EditorController!
        editor = EditorController(onCapture: { _ in }, onLibrary: {}, onSettings: {},
                                  onClose: { closedWith = editor.renderedImage })
        var answers = [false, true]
        editor.confirmDiscard = { answers.removeFirst() }
        let window = try #require(editor.window)
        let source = try image(200, 100) { _, _ in .white }
        editor.setImage(source)
        #expect(editor.windowShouldClose(window) && answers.count == 2)

        window.contentView?.layoutSubtreeIfNeeded()
        let canvas = try #require(canvas(in: window))
        try drag(canvas, from: CGPoint(x: 0.1, y: 0.2), to: CGPoint(x: 0.5, y: 0.6))
        let edited = try #require(editor.renderedImage)
        #expect(window.performKeyEquivalent(with: try key("z", 6, .command, in: window)) && !editor.hasEdits)
        #expect(window.performKeyEquivalent(with: try key("z", 6, [.command, .shift], in: window)) && editor.hasEdits)

        #expect(!editor.windowShouldClose(window))
        #expect(editor.hasEdits && closedWith == nil)
        #expect(editor.windowShouldClose(window))
        window.close()
        #expect(try pixels(#require(closedWith)) == pixels(edited))
        #expect(editor.renderedImage === source && !editor.hasEdits)
    }

    @Test func unfinishedMarksBlockExportAndSurviveClosing() throws {
        var closedWith: CGImage?, captures = 0
        var editor: EditorController!
        editor = EditorController(onCapture: { _ in captures += 1 }, onLibrary: {}, onSettings: {},
                                  onClose: { closedWith = editor.renderedImage })
        let window = try #require(editor.window)
        let source = try image(200, 100) { _, _ in .white }
        editor.setImage(source)
        window.contentView?.layoutSubtreeIfNeeded()
        let canvas = try #require(canvas(in: window))
        canvas.style.tool = .redact
        try mouse(.leftMouseDown, canvas, CGPoint(x: 0.1, y: 0.2))
        try mouse(.leftMouseDragged, canvas, CGPoint(x: 0.5, y: 0.6))
        #expect(editor.hasDraft && editor.renderedImage === source)

        for action in [#selector(EditorController.copy(_:)), #selector(EditorController.saveDocument(_:)),
                       #selector(EditorController.scanText(_:)), #selector(EditorController.undo(_:)),
                       #selector(EditorController.captureRegion(_:))] {
            #expect(!editor.canPerform(action))
        }
        editor.captureRegion(nil)
        #expect(captures == 0 && !editor.windowShouldClose(window))
        #expect(!window.performKeyEquivalent(with: try key("s", 1, .command, in: window)))

        // Losing focus or picking another tool keeps the mark as it was started.
        editor.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(editor.handleKey(try key("p", 35, in: window)))
        #expect(editor.hasDraft && canvas.draft?.tool == .redact)

        window.close()
        #expect(!editor.hasDraft)
        #expect(try pixel(#require(closedWith), 60, 40) == Pixel(0x13, 0x15, 0x22))
    }

    @Test(arguments: ["ar", "he", "en"]) func marksAreNotMirrored(language: String) throws {
        let editor = EditorController(onCapture: { _ in }, onLibrary: {}, onSettings: {}, onClose: {}, language: language)
        let window = try #require(editor.window)
        editor.setImage(try image(200, 100) { x, _ in x < 100 ? .black : .white })
        window.contentView?.layoutSubtreeIfNeeded()
        let canvas = try #require(canvas(in: window))
        let scroll = try #require(canvas.enclosingScrollView), content = try #require(window.contentView)
        // The tools sit on the leading side.
        let frame = content.convert(scroll.bounds, from: scroll)
        #expect(language == "en" ? frame.minX > 40 : frame.minX < 1 && frame.maxX < content.bounds.maxX - 40)

        canvas.style.tool = .redact
        try drag(canvas, from: CGPoint(x: 0.6, y: 0.2), to: CGPoint(x: 0.9, y: 0.6))
        let edited = try #require(editor.renderedImage)
        #expect(try pixel(edited, 150, 40) == Pixel(0x13, 0x15, 0x22))
        #expect(try pixel(edited, 50, 40) == .black)
    }

    // MARK: Helpers

    private struct Pixel: Equatable {
        var red, green, blue, alpha: UInt8
        static let white = Pixel(255, 255, 255), black = Pixel(0, 0, 0)

        init(_ red: UInt8, _ green: UInt8, _ blue: UInt8, _ alpha: UInt8 = 255) {
            (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
        }
    }

    private func context(_ width: Int, _ height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func image(_ width: Int, _ height: Int, _ color: (Int, Int) -> Pixel) throws -> CGImage {
        let context = try context(width, height)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let value = color(x, y), offset = (y * width + x) * 4
                bytes[offset] = min(value.red, value.alpha)
                bytes[offset + 1] = min(value.green, value.alpha)
                bytes[offset + 2] = min(value.blue, value.alpha)
                bytes[offset + 3] = value.alpha
            }
        }
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CGImage) throws -> [Pixel] {
        let context = try context(image.width, image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.width * image.height).map {
            Pixel(bytes[$0 * 4], bytes[$0 * 4 + 1], bytes[$0 * 4 + 2], bytes[$0 * 4 + 3])
        }
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> Pixel {
        try pixels(image)[y * image.width + x]
    }

    private func canvas(in window: NSWindow) -> MarkupCanvas? {
        var queue = [window.contentView].compactMap(\.self)
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let canvas = view as? MarkupCanvas { return canvas }
            queue += view.subviews
        }
        return nil
    }

    private func drag(_ canvas: MarkupCanvas, from start: CGPoint, to end: CGPoint) throws {
        try mouse(.leftMouseDown, canvas, start)
        try mouse(.leftMouseDragged, canvas, end)
        try mouse(.leftMouseUp, canvas, end)
    }

    /// Points are fractions of the screenshot.
    private func mouse(_ type: NSEvent.EventType, _ canvas: MarkupCanvas, _ point: CGPoint) throws {
        let rect = canvas.imageRect
        let location = canvas.convert(NSPoint(x: rect.minX + rect.width * point.x, y: rect.minY + rect.height * point.y), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                                    windowNumber: canvas.window?.windowNumber ?? 0, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    private func key(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [],
                     in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: text,
                                      charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }
}
