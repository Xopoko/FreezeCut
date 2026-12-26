import CoreGraphics
import Foundation
import Testing
@testable import FreezeCut

@MainActor
struct LibraryUITests {
    /// Answers each request only when the test says so.
    @MainActor
    final class Backend {
        var lists: [(shared: Bool, cursor: String?, reply: CheckedContinuation<LibraryPage, any Error>)] = []
        var images: [(id: String, thumbnail: Bool, reply: CheckedContinuation<CGImage, any Error>)] = []

        func model() -> LibraryModel {
            LibraryModel(
                list: { shared, cursor in
                    try await withCheckedThrowingContinuation { self.lists.append((shared, cursor, $0)) }
                },
                image: { _, id, thumbnail in
                    try await withCheckedThrowingContinuation { self.images.append((id, thumbnail, $0)) }
                })
        }

        func list(_ ids: [String], next: String? = nil) async {
            await until { !self.lists.isEmpty }
            lists.removeFirst().reply.resume(returning: LibraryPage(items: ids.map(item), nextCursor: next))
        }
    }

    let backend = Backend()

    @Test func pagesLoadNearTheEndWithoutDuplicates() async {
        let model = backend.model()
        model.refresh()
        await backend.list(["a", "b", "c", "d"], next: "2")
        await until { model.items.count == 4 }
        #expect(model.selection == "a" && !model.listing)
        model.appeared("a")
        #expect(!model.listing)
        model.appeared("d")
        await until { !backend.lists.isEmpty }
        #expect(backend.lists[0].cursor == "2")
        await backend.list(["d", "e"])
        await until { model.items.count == 5 }
        #expect(model.items.map(\.id) == ["a", "b", "c", "d", "e"] && model.nextCursor == nil)
        await drain()
    }

    @Test func viewerKeepsItsOrderDuringRefresh() async {
        let model = backend.model()
        model.refresh()
        await backend.list(["a", "b"])
        await until { model.items.count == 2 }
        model.refresh()
        model.open("a")
        await backend.list(["new", "a", "b"])
        await until { !model.listing }
        #expect(model.items.map(\.id) == ["a", "b"] && !model.canGoBack && model.canGoForward)
        model.step(1)
        #expect(model.opened?.id == "b" && !model.canGoForward)
        model.closeViewer()
        await backend.list(["new", "a", "b"])
        await until { model.items.count == 3 }
        #expect(model.selection == "b")
        await drain()
    }

    @Test func lateAnswersAreDropped() async throws {
        let model = backend.model()
        model.setHasShared(true)
        model.refresh()
        await until { backend.lists.count == 1 }
        model.setShared(true)
        await until { backend.lists.count == 2 }
        #expect(backend.lists[1].shared)
        await backend.list(["local"])
        await backend.list(["a", "b"])
        await until { !model.items.isEmpty }
        #expect(model.items.map(\.id) == ["a", "b"])

        let first = try picture(1), second = try picture(2)
        model.open("a")
        await until { backend.images.count == 1 }
        model.open("b")
        await until { backend.images.count == 2 }
        backend.images[1].reply.resume(returning: second)
        await until { model.image != nil }
        backend.images[0].reply.resume(returning: first)
        for _ in 0..<20 { await Task.yield() }
        #expect(model.image === second)
        model.setHasShared(false)
        #expect(!model.shared && model.opened == nil && model.items.isEmpty)
        backend.images = []
        await drain()
    }

    @Test func changingTheSharedLibraryForgetsThePreviousOne() async throws {
        let model = backend.model()
        model.setHasShared(true)
        model.setShared(true)
        await backend.list(["a", "b", "c"])
        await until { model.items.count == 3 }
        for id in ["a", "b"] { model.appeared(id) }
        await until { backend.images.count == 2 }
        backend.images.removeFirst().reply.resume(returning: try picture(1))
        await until { model.thumbnails["a"] != nil }
        model.open("b")
        await until { backend.images.count == 2 }
        model.refresh()
        var cancelledScans = 0
        model.onCancelScan = { cancelledScans += 1 }

        model.resetShared()
        #expect(model.shared && model.items.isEmpty && model.selection == nil && model.thumbnails.isEmpty)
        #expect(model.opened == nil && model.image == nil && cancelledScans == 1 && model.needsRefresh)
        model.refreshIfNeeded()
        // The new library may hold the same screenshot, whose late answers must not mix with the old ones.
        await backend.list(["b"])
        await until { model.items.count == 1 && backend.images.count == 3 }
        while backend.images.count > 1 { backend.images.removeFirst().reply.resume(returning: try picture(1)) }
        for _ in 0..<20 { await Task.yield() }
        #expect(model.thumbnails.isEmpty && model.image == nil && model.selection == "b")
        let current = try picture(2)
        backend.images.removeFirst().reply.resume(returning: current)
        await until { model.thumbnails["b"] === current }

        model.setShared(false)
        await backend.list(["local"])
        await until { model.items.count == 1 }
        model.open("local")
        model.resetShared()
        #expect(model.opened?.id == "local" && model.items.count == 1)
        await drain()
    }

    @Test func thumbnailsLoadAFewAtATime() async throws {
        let model = backend.model()
        model.refresh()
        await backend.list(["a", "b", "c", "d", "e", "f"])
        await until { model.items.count == 6 }
        for item in model.items { model.appeared(item.id) }
        await until { backend.images.count == 4 }
        model.disappeared("e")
        backend.images.removeFirst().reply.resume(returning: try picture(1))
        await until { backend.images.count == 4 }
        #expect(model.thumbnails["a"] != nil && backend.images.map(\.id) == ["b", "c", "d", "f"])
        backend.images.removeFirst().reply.resume(throwing: CancellationError())
        await until { model.failed == ["b"] }
        await drain()
    }

    @Test func keysMoveThroughTheGridAndViewer() async throws {
        let model = backend.model()
        var copied = 0, scanned = 0
        model.onCopy = { _ in copied += 1 }
        model.onScan = { _ in scanned += 1 }
        model.refresh()
        await backend.list(["a", "b", "c", "d", "e"])
        await until { model.items.count == 5 }
        model.columns = 3
        func press(_ key: LibraryKey) -> String? { model.handle(key) ? model.selection : nil }
        #expect(press(.up) == "a")
        #expect(press(.right) == "b")
        #expect(press(.down) == "e")
        #expect(press(.down) == "e")
        #expect(press(.home) == "a")
        #expect(press(.end) == "e")
        #expect(press(.up) == "b")
        #expect(press(.right) == "c")
        #expect(press(.down) == "e")
        #expect(press(.copy) == nil)
        #expect(press(.open) == "e" && model.opened?.id == "e")
        #expect(!model.handle(.copy) && !model.handle(.actual))
        await until { backend.images.count == 1 }
        backend.images.removeFirst().reply.resume(returning: try picture(1))
        await until { model.image != nil }
        #expect(model.handle(.copy) && model.handle(.scan) && model.handle(.actual))
        #expect(copied == 1 && scanned == 1 && model.zoom == .actual)
        model.rightToLeft = true
        #expect(press(.right) == "d" && model.zoom == .fit)
        #expect(model.handle(.escape) && model.opened == nil)
        await drain()
    }

    @Test func imageFitsAndZooms() throws {
        let view = LibraryScrollView()
        view.setFrameSize(NSSize(width: 264, height: 264))
        let image = try picture(400)
        view.show(image, zoom: .fit)
        #expect(abs(view.magnification - 0.5) < 0.001)
        view.setFrameSize(NSSize(width: 164, height: 264))
        #expect(abs(view.magnification - 0.25) < 0.001)
        view.show(image, zoom: .actual)
        view.setFrameSize(NSSize(width: 264, height: 264))
        #expect(view.magnification == 1)
        view.show(try picture(20), zoom: .fit)
        #expect(view.magnification == 1)
    }

    @Test func datesUseTheInterfaceLanguage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_700_000_000) // 14 November 2023, 22:13
        func time(_ secondsAgo: Double) -> String {
            LibraryItem(id: "a", capturedAt: now - secondsAgo, width: 1, height: 1, device: "", kind: "", hasThumbnail: false)
                .time(now: now, calendar: calendar, locale: Locale(identifier: "de"))
        }
        #expect(time(0).contains("22:13"))
        #expect(time(86_400) != time(0) && time(86_400).contains("22:13"))
        #expect(time(40 * 86_400).contains("Okt") && time(40 * 86_400).contains("22:13"))
        #expect(time(400 * 86_400).contains("2022"))
    }

    /// Finishes outstanding requests, because a continuation must not be abandoned.
    private func drain() async {
        for _ in 0..<50 {
            await Task.yield()
            while let request = backend.lists.popLast() { request.reply.resume(throwing: CancellationError()) }
            while let request = backend.images.popLast() { request.reply.resume(throwing: CancellationError()) }
        }
    }
}

private func item(_ id: String) -> LibraryItem {
    LibraryItem(id: id, capturedAt: Date(timeIntervalSince1970: 0), width: 10, height: 10, device: "Mac",
                kind: "region", hasThumbnail: true)
}

private func picture(_ size: Int) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    return try #require(context.makeImage())
}

@MainActor
private func until(_ condition: () -> Bool) async {
    for _ in 0..<100_000 where !condition() { await Task.yield() }
    #expect(condition())
}
