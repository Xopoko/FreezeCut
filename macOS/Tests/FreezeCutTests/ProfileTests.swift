import CoreGraphics
import Foundation
import Testing
@testable import FreezeCut

struct ProfileTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let token = String(repeating: "a", count: 32)

    @Test func legacySettingsAndPrivateRoundTrip() throws {
        try Files.privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "settings.json")
        let bytes = Data(#"{"schemaVersion":1,"library":{"transport":"local"},"autoCopyScreenshot":false}"#.utf8)
        try bytes.write(to: url)
        var settings = try Profile.load(at: root)
        #expect(!settings.autoCopyScreenshot && settings.showCaptureNotification)
        #expect(settings.language == "en")
        #expect(try Data(contentsOf: url) == bytes)
        settings.library = LibrarySettings(transport: .ssh, sshHost: "test-machine", token: token, device: "Laptop")
        try Profile.save(settings, at: root)
        #expect(try Profile.load(at: root) == settings)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        var invalid = settings
        invalid.library.sshHost = "-V"
        #expect(throws: Error.self) { try Profile.save(invalid, at: root) }
        #expect(try Profile.load(at: root) == settings)
        try Data(#"{"schemaVersion":1,"library":{}}"#.utf8).write(to: url)
        #expect(throws: Error.self) { try Profile.load(at: root) }
    }

    #if APP_STORE
    @Test func copiedLibraryUsesExistingContainerCopyOnlyForDefaultPaths() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(path: "account")
        let profile = root.appending(path: "container/.frameline")
        let copy = profile.appending(path: "library")
        let old = home.appending(path: ".screenframe/library").path
        let custom = home.appending(path: "Pictures/library").path
        #expect(Profile.copiedLibrary(old, home: home, profile: profile) == old)
        try Files.privateDirectory(copy)
        #expect(Profile.copiedLibrary(old, home: home, profile: profile) == copy.path)
        #expect(Profile.copiedLibrary(custom, home: home, profile: profile) == custom)
    }
    #endif

    @Test func existingConnectionCodeAndQueueIdentity() throws {
        let code = "SF1-MTAwLjY0LjUuNwoxODc0NgphYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYQ"
        let settings = try LibrarySettings.from(code: code, device: "My Mac")
        #expect(settings.connectionCode == code)
        #expect(settings.token == token && settings.port == 18746 && settings.address == "100.64.5.7")
        #expect(settings.storageKey == "61b406605cb63e533684e57f336c0f2debd31cf08709972bd18fca8ba956ed5d")
        #expect(throws: Error.self) { try LibrarySettings.from(code: code + "=", device: "Mac") }
        var invalid = settings
        invalid.address = "192.168.1.1"
        #expect(!invalid.isConfigured && invalid.connectionCode.isEmpty)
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

    @Test func historyAndUploadKeepSeparateCopiesAndRespectDestinationChanges() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = Settings()
        settings.library = LibrarySettings(token: token, device: "Mac", autoArchive: true)
        try Profile.save(settings, at: root)
        let record = CaptureRecord(fullScreen: false, library: settings.library)
        let original = try image(720)
        try record.store(original, data: PNG.data(original), root: root)
        let history = root.appending(path: "history")
        let queue = root.appending(path: "queues/" + settings.library.storageKey)
        let edited = try image(400)
        try record.enqueue(edited, root: root)
        #expect(try History.image(in: [history], id: record.id, thumbnail: false).width == 720)
        #expect(try History.image(in: [history], id: record.id, thumbnail: true).width == 360)
        #expect(try History.image(in: [queue], id: record.id, thumbnail: false).width == 400)
        let page = try History.list(in: [history, queue], cursor: nil)
        #expect(page.items.map(\.id) == [record.id])
        #expect(page.items.first?.width == 720)
        let pending = CaptureRecord(fullScreen: true, library: settings.library)
        settings.library.port += 1
        try Profile.save(settings, at: root)
        try pending.enqueue(edited, root: root)
        let otherQueue = root.appending(path: "queues/" + settings.library.storageKey)
        #expect(try History.list(in: [queue, otherQueue], cursor: nil).items.map(\.id) == [record.id])
    }

    @Test func paginationWithEqualTimesIgnoresLinksAndPartialEntries() throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let png = try PNG.data(image(100))
        let metadata = Data(#"{"capturedAt":"2026-01-02T03:04:05.987Z","width":100,"height":180,"device":"Mac","kind":"full"}"#.utf8)
        var ids: [String] = []
        for _ in 0..<51 {
            let id = UUID().uuidString.lowercased()
            let folder = root.appending(path: id)
            try Files.privateDirectory(folder)
            try metadata.write(to: folder.appending(path: "metadata.json"))
            try png.write(to: folder.appending(path: "image.png"))
            ids.append(id)
        }
        let link = UUID().uuidString.lowercased()
        try fm.createSymbolicLink(at: root.appending(path: link), withDestinationURL: root.appending(path: ids[0]))
        try Files.privateDirectory(root.appending(path: UUID().uuidString.lowercased()))
        let first = try History.list(in: [root], cursor: nil)
        let cursor = try #require(first.nextCursor)
        let second = try History.list(in: [root], cursor: cursor)
        #expect(first.items.count == 50 && second.nextCursor == nil)
        #expect((first.items + second.items).map(\.id) == ids.sorted(by: >))
        #expect(throws: Error.self) { try History.image(in: [root], id: link, thumbnail: false) }
        #expect(throws: Error.self) { try History.list(in: [root], cursor: "invalid") }
    }
}
