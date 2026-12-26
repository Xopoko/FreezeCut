import CoreGraphics
import Foundation
import Testing
@testable import FreezeCut

struct ProfileTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func importsOnlyLocalPreferencesAndLeavesOlderProfileIntact() throws {
        try Files.privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "settings.json")
        let bytes = Data(#"{"schemaVersion":1,"library":{"unused":true},"autoCopyScreenshot":false,"language":"ru"}"#.utf8)
        try bytes.write(to: url)
        var settings = try Profile.load(at: root)
        #expect(!settings.autoCopyScreenshot && settings.showCaptureNotification)
        #expect(settings.language == "ru")
        settings.useSystemRegionShortcut = true
        try Profile.save(settings, at: root)
        #expect(try Profile.load(at: root) == settings)
        #expect(try Data(contentsOf: url) == bytes)
        let saved = root.appending(path: "preferences.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: saved.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any])
        #expect(Set(fields.keys) == ["schemaVersion", "autoCopyScreenshot", "showCaptureNotification",
                                     "language", "useSystemRegionShortcut"])
        var invalid = settings
        invalid.schemaVersion += 1
        #expect(throws: Error.self) { try Profile.save(invalid, at: root) }
        #expect(try Profile.load(at: root) == settings)
        try Data("invalid".utf8).write(to: saved)
        #expect(throws: Error.self) { try Profile.load(at: root) }
    }

    @Test func commandRulesAndPaths() throws {
        #expect(try Command.parse(["--tray"]) == .open(.tray))
        #expect(try Command.parse(["capture", "region", "--no-preview", "-o", "region 1.PNG"]) ==
                .capture(region: true, output: URL(filePath: "region 1.PNG"), preview: false))
        for args in [["capture", "full", "--no-preview"], ["settings", "--tray"],
                     ["-o", "unused.png"], ["capture", "region", "--output", "shot.jpg"], ["capture", "other"]] {
            #expect(throws: Error.self) { try Command.parse(args) }
        }
    }

    private func image(_ width: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: 180, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.7, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 180))
        return try #require(context.makeImage())
    }

    @Test func newCapturesAndOlderLibrariesShareOneLocalTimeline() async throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let profile = root.appending(path: ".frameline")
        let source = LibrarySource(root: profile)
        let original = try image(720)
        try await source.store(original, data: PNG.data(original), fullScreen: true)
        let first = try await source.list(cursor: nil)
        let item = try #require(first.items.first)
        #expect(first.items.count == 1 && item.kind == "full")
        #expect(try await source.image(id: item.id, thumbnail: false).width == 720)
        #expect(try await source.image(id: item.id, thumbnail: true).width == 360)
        #expect(try fm.contentsOfDirectory(atPath: profile.path) == ["history"])

        let history = profile.appending(path: "history")
        let copy = profile.appending(path: "library")
        try fm.copyItem(at: history, to: copy)
        let previous = root.appending(path: ".screenframe/library")
        try Files.privateDirectory(previous)
        let olderID = UUID().uuidString.lowercased()
        try fm.copyItem(at: history.appending(path: item.id), to: previous.appending(path: olderID))
        let page = try await source.list(cursor: nil)
        #expect(page.items.count == 2 && Set(page.items.map(\.id)) == [olderID, item.id])
        #expect(try await source.image(id: olderID, thumbnail: false).width == 720)
    }

    @Test func paginationWithEqualTimesIgnoresLinksAndPartialEntries() async throws {
        let history = root.appending(path: "history")
        let source = LibrarySource(root: root)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let png = try PNG.data(image(100))
        let metadata = Data(#"{"capturedAt":"2026-01-02T03:04:05.987Z","width":100,"height":180,"device":"Mac","kind":"full"}"#.utf8)
        var ids: [String] = []
        for _ in 0..<51 {
            let id = UUID().uuidString.lowercased()
            let folder = history.appending(path: id)
            try Files.privateDirectory(folder)
            try metadata.write(to: folder.appending(path: "metadata.json"))
            try png.write(to: folder.appending(path: "image.png"))
            ids.append(id)
        }
        let link = UUID().uuidString.lowercased()
        try fm.createSymbolicLink(at: history.appending(path: link), withDestinationURL: history.appending(path: ids[0]))
        try Files.privateDirectory(history.appending(path: UUID().uuidString.lowercased()))
        let first = try await source.list(cursor: nil)
        let cursor = try #require(first.nextCursor)
        // A refresh picks up external changes. Scrolling the current list keeps its ordering.
        try fm.moveItem(at: history, to: root.appending(path: "hidden"))
        let second = try await source.list(cursor: cursor)
        #expect(first.items.count == 50 && second.nextCursor == nil)
        #expect((first.items + second.items).map(\.id) == ids.sorted(by: >))
        #expect(try await source.list(cursor: nil).items.isEmpty)
        await #expect(throws: Error.self) { try await source.list(cursor: -1) }
    }
}
