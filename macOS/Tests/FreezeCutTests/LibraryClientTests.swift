import CoreGraphics
import Foundation
import Testing
@testable import FreezeCut

struct LibraryClientTests {
    @Test func onlyCanonicalTailnetAddresses() {
        for ip in ["100.64.0.0", "100.127.255.255", "fd7a:115c:a1e0::3"] {
            #expect(Tailscale.isValid(ip))
        }
        for ip in ["100.63.255.255", "100.128.0.0", "100.65.1.004", "100.65.1.4\0", "100.65.1.4:80",
                   "localhost", "::ffff:100.65.1.4", "fd7a:115c:a1e1::3", "fd7a:115c:a1e0::3%utun0"] {
            #expect(!Tailscale.isValid(ip))
        }
    }

    @Test func boundedResponsesAndEscapedCursor() throws {
        let request = try LibraryRequest.list(cursor: "&extra=1\r\n")
        let head = String(decoding: request.head(for: LibrarySettings()), as: UTF8.self)
        #expect(head.contains("?limit=50&cursor=%26extra%3D1%0D%0A HTTP/1.1"))
        var parts = ["HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r", "\n{", "}"].makeIterator()
        #expect(try request.response { Data((parts.next() ?? "").utf8) } == Data("{}".utf8))
        for response in ["302 Found\r\nLocation: http://localhost/", "200 OK\r\nContent-Length: 262145",
                         "200 OK\r\nContent-Length: 2\r\nContent-Length: 3", "200 OK\r\nTransfer-Encoding: chunked"] {
            #expect(throws: FreezeCutError.self) {
                try request.response { Data("HTTP/1.1 \(response)\r\n\r\n".utf8) }
            }
        }
        #expect(throws: FreezeCutError.self) { try LibraryRequest.image(id: "../image", thumbnail: false) }
    }

    private func settle(_ client: LibraryClient) async throws -> (pending: Int, error: String?) {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let status = await client.status()
            if status.pending == 0 || status.error != nil { return status }
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    private func enqueue(in queue: URL) throws -> LibraryItem {
        let context = try #require(CGContext(data: nil, width: 720, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let item = LibraryItem(id: UUID().uuidString.lowercased(), capturedAt: Date(timeIntervalSince1970: 1234567890),
            width: 720, height: 360, device: "Test Mac", kind: "region", hasThumbnail: true)
        try History.write(try #require(context.makeImage()), item: item, to: queue)
        return item
    }

    @Test func skipsLockedEntriesAndRechecksConsentBeforeThumbnail() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let token = HostedSettings.generateToken()
        let store = try LibraryStore(root.appending(path: "library").path)
        defer { store.unlock() }
        let listener = try SocketListener(try #require(SocketAddress("127.0.0.1", port: 0))) { fd in
            defer { close(fd) }
            // Withdraw permission after the client sends the original but before its acknowledgement.
            var incoming = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            var byte: UInt8 = 0
            guard poll(&incoming, 1, 3000) > 0, recv(fd, &byte, 1, MSG_PEEK) == 1 else { return }
            do {
                var saved = try Profile.load(at: root)
                saved.library.autoArchive = false
                try Profile.save(saved, at: root)
                var connection = HostedConnection(fd, store: store, token: token)
                try connection.run()
            } catch { Issue.record(error) }
        }
        defer { listener.stop() }
        let library = LibrarySettings(port: Int(listener.address.port), token: token, device: "Mac", autoArchive: true)
        try Profile.save(Settings(library: library), at: root)
        let queue = root.appending(path: "queues/" + library.storageKey)
        let first = try enqueue(in: queue)
        let locked = try FolderLock(queue.appending(path: first.id + ".lock"))
        defer { locked.release() }
        let second = try enqueue(in: queue)
        let client = LibraryClient(settings: library, root: root)
        await client.start()
        #expect(try await settle(client).error == nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while fm.fileExists(atPath: queue.appending(path: second.id + ".lock").path) {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
        await client.stop()
        let page = store.page(before: nil, limit: 50)
        #expect(page.items.map(\.id) == [second.id])
        #expect(page.items.first?.hasThumbnail == false)
        #expect(try History.list(in: [queue], cursor: nil).items.count == 2)
    }

    @Test func partialUploadSurvivesRestartAndRetriesBothParts() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let token = HostedSettings.generateToken()
        var host = HostedSettings(enabled: true, directory: root.appending(path: "library").path, token: token, port: 0)
        let server = try LibraryHost(host)
        defer { server.stop() }
        host.port = Int(server.port)
        let library = LibrarySettings(port: host.port, token: token, device: "Test Mac", autoArchive: true)
        let client = LibraryClient(settings: library, root: root)
        try await client.check()
        var wrong = library
        wrong.token = HostedSettings.generateToken()
        await #expect(throws: FreezeCutError.self) { try await LibraryClient(settings: wrong, root: root).check() }

        let saved = Settings(library: library, hostedLibrary: host)
        try Profile.save(saved, at: root)
        let queue = root.appending(path: "queues/" + library.storageKey)
        let item = try enqueue(in: queue)
        let thumb = queue.appending(path: item.id + "/thumbnail.png")
        let preview = try Data(contentsOf: thumb)
        try fm.removeItem(at: thumb)
        await client.start()
        let failure = try await settle(client)
        #expect(failure.pending == 1 && failure.error != nil)
        #expect(try await client.list(cursor: nil).items.first?.hasThumbnail == false)
        await client.stop()

        try preview.write(to: thumb)
        let retry = LibraryClient(settings: library, root: root)
        await retry.start()
        #expect(try await settle(retry).pending == 0)
        #expect(!fm.fileExists(atPath: thumb.path))
        let page = try await retry.list(cursor: nil)
        #expect(page.items.map(\.id) == [item.id])
        #expect(page.items.first?.capturedAt == item.capturedAt && page.items.first?.hasThumbnail == true)
        #expect(try await retry.image(id: item.id, thumbnail: true).width == 360)
        #expect(try await retry.image(id: item.id, thumbnail: false).width == 720)

        // Wake the existing worker twice. The settling deadline is shorter than its idle poll.
        let next = try enqueue(in: queue)
        await retry.start()
        await retry.start()
        #expect(try await settle(retry).pending == 0)
        let ids = try await retry.list(cursor: nil).items.map(\.id)
        #expect(ids.sorted() == [item.id, next.id].sorted())
        await retry.stop()
    }

    #if APP_STORE
    @Test func sshIsUnavailable() async {
        let ssh = LibrarySettings(transport: .ssh, sshHost: "test", token: HostedSettings.generateToken(), device: "Mac")
        let client = LibraryClient(settings: ssh, root: URL.temporaryDirectory.appending(path: UUID().uuidString))
        await #expect(throws: FreezeCutError.self) { try await client.check() }
    }
    #endif
}
