import AppKit
import Testing
@testable import FreezeCut

@MainActor
struct NotificationTests {
    private func image(width: Int = 640, height: Int = 400) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func temporaryDrops() -> DropFiles {
        DropFiles(root: FileManager.default.temporaryDirectory
            .appending(path: "FreezeCutTests-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    @Test func droppedFilesSurviveDelayedReadsThenExpire() throws {
        let drops = temporaryDrops()
        defer { try? FileManager.default.removeItem(at: drops.root) }
        let png = Data("png".utf8)
        let first = try drops.write(png, capturedAt: .now)
        let second = try drops.write(png, capturedAt: .now)
        let unrelated = drops.root.appending(path: "keep")
        try png.write(to: unrelated)

        #expect(first != second)
        #expect(first.lastPathComponent.wholeMatch(
            of: /Screenshot_\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.png/) != nil)
        drops.removeExpired(now: .now + DropFiles.lifetime - 60)
        #expect(try Data(contentsOf: first) == png)
        drops.removeExpired(now: .now + DropFiles.lifetime + 60)
        #expect(!FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func dragOffersFileAndFullResolutionPNG() throws {
        let drops = temporaryDrops()
        defer { try? FileManager.default.removeItem(at: drops.root) }
        let file = try drops.write(PNG.data(image()), capturedAt: .now)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        #expect(pasteboard.writeObjects([DroppedScreenshot(file: file)]))
        #expect(pasteboard.types?.first == .fileURL)
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(urls?.first?.standardizedFileURL == file.standardizedFileURL)
        let decoded = try PNG.decode(#require(pasteboard.data(forType: .png)))
        #expect(decoded.width == 640 && decoded.height == 400)
    }

    @Test func thumbnailFitsWithoutEnlarging() {
        #expect(ThumbnailView.fittedSize(width: 1120, height: 420) == NSSize(width: 112, height: 42))
        #expect(ThumbnailView.fittedSize(width: 20, height: 10) == NSSize(width: 20, height: 10))
        #expect(ThumbnailView.fittedSize(width: 1, height: 10000).width == 1)
    }

    @Test func clickEditsButDraggingThumbnailDoesNot() throws {
        let drops = temporaryDrops()
        let card = NotificationCard(image: try image(), png: Data(), copied: false, drops: drops)
        let panel = NotificationPanel(card: card)
        panel.setContentSize(try #require(panel.contentView).fittingSize)
        panel.layoutIfNeeded()
        var edits = 0
        card.onEdit = { edits += 1 }

        func send(_ type: NSEvent.EventType, _ point: NSPoint) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: card.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: card.mouseDown(with: event)
            case .leftMouseDragged: card.mouseDragged(with: event)
            default: card.mouseUp(with: event)
            }
        }
        let start = NSPoint(x: card.thumbnail.frame.midX, y: card.thumbnail.frame.midY)
        try send(.leftMouseDown, start)
        try send(.leftMouseUp, start)
        #expect(edits == 1)
        try send(.leftMouseDown, start)
        try send(.leftMouseDragged, NSPoint(x: start.x + 20, y: start.y))
        try send(.leftMouseUp, start)
        #expect(edits == 1)
        #expect(card.thumbnail.accessibilityPerformPress())
        #expect(edits == 2)
        #expect(!panel.canBecomeKey && panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.isVisible && !FileManager.default.fileExists(atPath: drops.root.path))
    }

    @Test func buttonsRunTheirOwnActions() throws {
        let card = NotificationCard(image: try image(), png: Data(), copied: true, drops: temporaryDrops())
        var actions: [String] = []
        card.onEdit = { actions.append("edit") }
        card.onCopy = { actions.append("copy") }
        card.onSave = { actions.append("save") }
        card.onDismiss = { actions.append("dismiss") }
        for case let button as NSButton in card.subviews { button.sendAction(button.action, to: button.target) }
        #expect(actions.sorted() == ["copy", "dismiss", "save"])
    }
}
