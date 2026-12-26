import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FreezeCut

private let token = "freezecut-test-token-123456789012"
private let root = "/v1/screenshots"
private let first = "11111111-1111-1111-1111-111111111111"
private let second = "22222222-2222-2222-2222-222222222222"

private func picture(_ red: CGFloat, _ type: UTType = .png, width: Int = 12, height: Int = 8) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: red, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let target = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(target))
    return data as Data
}

private struct Response {
    let status: Int
    let head: String
    let body: Data
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }
    var items: [[String: Any]] { json["items"] as? [[String: Any]] ?? [] }
}

private struct Client: Sendable {
    let port: Int

    func connect() throws -> SocketStream {
        let address = try #require(SocketAddress("127.0.0.1", port: UInt16(port)))
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        try #require(address.withPointer { Darwin.connect(fd, $0, $1) } == 0)
        var stream = SocketStream(fd)
        stream.limit(.seconds(10))
        return stream
    }

    func send(_ head: String, _ body: Data = Data()) throws -> Response {
        let stream = try connect()
        defer { close(stream.fd) }
        try stream.write(Data(head.utf8) + body)
        var bytes = Data()
        while case let chunk = try stream.read(upTo: 65536), !chunk.isEmpty { bytes.append(contentsOf: chunk) }
        let end = try #require(bytes.firstRange(of: Data("\r\n\r\n".utf8)))
        let text = String(decoding: bytes[..<end.lowerBound], as: UTF8.self)
        return Response(status: Int(text.split(separator: " ")[1]) ?? 0, head: text, body: Data(bytes[end.upperBound...]))
    }

    func get(_ path: String, token: String? = token) throws -> Response {
        let authorization = token.map { "Authorization: Bearer \($0)\r\n" } ?? ""
        return try send("GET \(path) HTTP/1.1\r\nHost: localhost\r\n\(authorization)\r\n")
    }

    func put(_ id: String, _ body: Data, thumbnail: Bool = false, type: String = "image/png", length: Int? = nil,
             _ changes: [String: String] = [:]) throws -> Response {
        try send(Self.upload(id, length ?? body.count, thumbnail: thumbnail, type: type, changes), body)
    }

    static func upload(_ id: String, _ length: Int, thumbnail: Bool = false, type: String = "image/png",
                       _ changes: [String: String] = [:]) -> String {
        let headers = ["Authorization": "Bearer \(token)", "Content-Type": type, "Content-Length": "\(length)",
                       "X-ScreenFrame-Captured-At": "2026-11-03T12:45:00+01:00", "X-ScreenFrame-Width": "12",
                       "X-ScreenFrame-Height": "8", "X-ScreenFrame-Device": "Test laptop",
                       "X-ScreenFrame-Kind": "region"].merging(changes) { $1 }
        return "PUT \(root)/\(id)/\(thumbnail ? "thumbnail" : "image") HTTP/1.1\r\n"
            + headers.map { "\($0): \($1)\r\n" }.joined() + "\r\n"
    }
}

@MainActor
final class LibraryServerTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "FreezeCut-\(UUID().uuidString)")
    private let server = LibraryServer()
    private var library: URL { folder.appending(path: "library") }
    private var client: Client { Client(port: server.port ?? 0) }
    private var settings: HostedSettings {
        HostedSettings(enabled: true, directory: library.path, token: token, port: 0)
    }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: library.path)) ?? []).sorted()
    }

    @Test func uploadBrowseAndRestart() throws {
        try server.start(settings)
        let original = try picture(0)
        let thumbnail = try picture(0, .jpeg)
        #expect(try client.get("/healthz", token: nil).status == 200)
        #expect(try client.get(root, token: nil).status == 401)
        #expect(try client.put(first, thumbnail, thumbnail: true, type: "image/jpeg").status == 404)
        #expect(try client.put(first, original).status == 201)
        #expect(try client.put(first, original).status == 204)
        #expect(try client.put(first, picture(1)).status == 409)
        #expect(try client.put(first, original, ["X-ScreenFrame-Kind": "full"]).status == 409)
        #expect(try client.put(first, thumbnail, thumbnail: true, type: "image/jpeg").status == 201)
        #expect(try client.put(first, thumbnail, thumbnail: true, type: "image/jpeg").status == 204)
        #expect(try client.put(first, picture(1), thumbnail: true).status == 409)
        #expect(try client.put(second, original, ["Expect": "100-continue"]).status == 100)

        let page = try client.get(root + "?limit=1")
        #expect(page.items.map { $0["id"] as? String } == [second])
        let cursor = try #require(page.json["nextCursor"] as? String)
        let older = try client.get(root + "?limit=1&cursor=" + cursor)
        #expect(older.json["nextCursor"] is NSNull)
        #expect(String(decoding: older.body, as: UTF8.self) == """
            {"items":[{"capturedAt":"2026-11-03T11:45:00.000Z","device":"Test laptop","hasThumbnail":true,\
            "height":8,"id":"\(first)","kind":"region","width":12}],"nextCursor":null}
            """)

        server.stop()
        #expect(files == [first, second])
        try server.start(settings)
        #expect(try client.get("\(root)/\(first)/image").body == original)
        let saved = try client.get("\(root)/\(first)/thumbnail")
        #expect(saved.body == thumbnail && saved.head.contains("Content-Type: image/jpeg"))
        #expect(try client.put(first, original).status == 204)
        #expect(try client.put(first, thumbnail, thumbnail: true, type: "image/jpeg").status == 204)
        #expect(try client.get(root).items.count == 2)
        server.stop()
    }

    @Test func rejectsInvalidRequestsBeforePublishing() throws {
        try server.start(settings)
        let original = try picture(0)
        let rejected: [(Int, Response)] = try [
            (400, client.put(first, original, ["X-ScreenFrame-Width": "13"])),
            (400, client.put(first, original, ["X-ScreenFrame-Captured-At": "2026-02-30T00:00:00Z"])),
            (400, client.put(first, original, ["X-ScreenFrame-Device": " "])),
            (400, client.put(first, original.dropLast(12))),
            (400, client.put(first, original + original)),
            (400, client.put(first, Data("not an image".utf8))),
            (400, client.put(first, original, length: original.count - 1)),
            (400, client.put(first, picture(0, .jpeg))),
            (415, client.put(first, original, type: "text/html")),
            (413, client.put(first, Data(), length: 64 * 1024 * 1024 + 1)),
            (411, client.put(first, original, ["Content-Length": "-1"])),
            (417, client.put(first, original, ["Expect": "tea"])),
            (400, client.put(first, original, ["Transfer-Encoding": "chunked"])),
            (400, client.put(first.replacingOccurrences(of: "1", with: "A"), original)),
            (401, client.put(first, original, ["Authorization": "Bearer " + token.dropLast() + "3"])),
            (404, client.get("\(root)/\(first)/image")),
            (400, client.get("\(root)/%2e%2e/image")),
            (404, client.get("\(root)/../\(first)/image")),
            (404, client.get("/")),
            (400, client.get("//localhost/healthz")),
            (400, client.get(root + "?cursor=broken")),
            (400, client.get(root + "?limit=1&limit=2")),
            (400, client.get(root + "?limit=101")),
            (400, client.get(root + "?order=asc")),
            (405, client.send("DELETE \(root) HTTP/1.1\r\n\r\n")),
            (400, client.send("GET /healthz HTTP/2\r\n\r\n")),
            (400, client.send("GET /healthz HTTP/1.1\r\nHost: a\r\nhost: b\r\n\r\n")),
            (431, client.send("GET /healthz HTTP/1.1\r\nX: \(String(repeating: "x", count: 20_000))\r\n\r\n"))
        ]
        for (index, (status, response)) in rejected.enumerated() {
            #expect(response.status == status, "request \(index)")
        }
        #expect(try client.get(root).items.isEmpty)
        #expect(files == [".server.lock"])
        server.stop()
    }

    @Test func rejectsEveryWrongTokenOfTheSameLength() throws {
        try server.start(settings)
        // An early mismatch must survive the matching characters after it.
        for index in token.indices {
            var wrong = token
            wrong.replaceSubrange(index...index, with: token[index] == "A" ? "B" : "A")
            #expect(try client.get(root, token: wrong).status == 401, "\(wrong)")
        }
        #expect(try client.get(root, token: String(repeating: "_", count: token.count)).status == 401)
        #expect(try client.get(root).status == 200)
        server.stop()
    }

    @Test func publishesConcurrentRetriesOnce() async throws {
        try server.start(settings)
        let (client, original) = (client, try picture(0, width: 900, height: 700))
        let size = ["X-ScreenFrame-Width": "900", "X-ScreenFrame-Height": "700"]
        let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<4 { group.addTask { try client.put(first, original, size).status } }
            var statuses: [Int] = []
            for try await status in group { statuses.append(status) }
            return statuses
        }
        #expect(statuses.sorted() == [201, 204, 204, 204])
        #expect(files == [".server.lock", first])
        server.stop()
    }

    @Test func stoppingEndsUploadsAndRemovesStaging() throws {
        try server.start(settings)
        let stream = try client.connect()
        defer { close(stream.fd) }
        try stream.write(Data(Client.upload(first, 1000, ["Expect": "100-continue"]).utf8))
        #expect(String(decoding: try stream.read(upTo: 100), as: UTF8.self) == "HTTP/1.1 100 Continue\r\n\r\n")
        #expect(files.contains { $0.hasPrefix(".incoming-") })
        let started = ContinuousClock.now
        server.stop()
        #expect(.now - started < .seconds(2))
        #expect(files.isEmpty)
        #expect(server.port == nil)
    }

    @Test func onlyOneServerPerFolder() throws {
        try server.start(settings)
        let other = LibraryServer()
        #expect(throws: FreezeCutError.self) { try other.start(settings) }
        let port = server.port
        var changed = settings
        changed.share = false
        try server.start(changed)
        #expect(server.port == port)
        server.stop()
        // A lock left by a crashed Qt version names a process but is not held.
        try Data("1\nFreezeCut\nhost\n\n\n".utf8).write(to: library.appending(path: ".server.lock"))
        try other.start(settings)
        #expect(other.port != nil)
        changed.enabled = false
        try other.start(changed)
        #expect(other.port == nil)
        #expect(files.isEmpty)
    }

    @Test func refusesUnsafeFoldersAndTokens() throws {
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        for directory in ["", "/", "library", link.path, link.path + "/"] {
            var unsafe = settings
            unsafe.directory = directory
            #expect(throws: FreezeCutError.self, "\(directory)") { try server.start(unsafe) }
        }
        var weak = settings
        weak.token = "short"
        #expect(throws: FreezeCutError.self) { try server.start(weak) }
        #expect(server.port == nil)
    }

    @Test func loadsQtLibrariesAndSkipsUnsafeEntries() throws {
        let fm = FileManager.default
        let original = try picture(0)
        // SHA-256 is only compared with uploads, so a placeholder is enough here.
        let metadata = Data(#"""
            {"capturedAt":"2026-11-03T11:45:00.120Z","device":"Laptop","height":8,"imageSha256":"\#(String(repeating: "ab", count: 32))","kind":"full","width":12}
            """#.utf8)
        func capture(_ name: String, _ metadata: Data) throws -> URL {
            let url = library.appending(path: name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try original.write(to: url.appending(path: "image.png"))
            try metadata.write(to: url.appending(path: "metadata.json"))
            return url
        }
        let valid = try capture(first, metadata)
        try fm.createSymbolicLink(at: valid.appending(path: "thumbnail.png"), withDestinationURL: valid.appending(path: "image.png"))
        try fm.createSymbolicLink(at: library.appending(path: second), withDestinationURL: valid)
        _ = try capture("33333333-3333-3333-3333-333333333333", Data("{}".utf8))
        _ = try capture(".incoming-aB3dE6", metadata)
        try server.start(settings)
        let items = try client.get(root).items
        #expect(items.map { $0["id"] as? String } == [first])
        #expect(items.first?["hasThumbnail"] as? Bool == false)
        #expect(!files.contains(".incoming-aB3dE6"))
        try fm.removeItem(at: valid.appending(path: "image.png"))
        try fm.createSymbolicLink(at: valid.appending(path: "image.png"), withDestinationURL: folder)
        #expect(try client.get("\(root)/\(first)/image").status == 404)
        server.stop()
    }

    @Test func sharesOnlyOnTailscale() throws {
        let host = try LibraryHost(settings)
        for address in ["0.0.0.0", "127.0.0.1", "::", "192.168.1.2", "100.64.0.1%lo0", "localhost",
                        // In the Tailscale range, but not an address of this computer.
                        "100.64.0.1", "fd7a:115c:a1e0::1"] {
            #expect(throws: FreezeCutError.self) { try host.share(on: address) }
        }
        #expect(host.shareAddress == nil)
        let stream = try Client(port: Int(host.port)).connect()
        defer { close(stream.fd) }
        #expect(!TailnetInterface.allows(stream.fd))
        #expect(TailnetInterface.index(of: "127.0.0.1") == nil)
        host.stop()
    }

    @Test(arguments: [
        ("2026-11-03T12:45:00+01:00", "2026-11-03T11:45:00.000Z"), ("2024-02-29T23:59:59.9996Z", "2024-02-29T23:59:59.999Z"),
        ("2026-01-01T00:30:00.5+01:00", "2025-12-31T23:30:00.500Z"), ("1969-12-31T23:59:59Z", "1969-12-31T23:59:59.000Z"),
        ("2026-02-29T00:00:00Z", nil), ("2026-01-01T24:00:00Z", nil), ("2026-01-01T00:00:00", nil),
        ("2026-01-01T00:00:00+24:00", nil), ("0000-01-01T00:00:00Z", nil), ("2026-01-01 00:00:00Z", nil),
        ("2026-01-01T00:00:00.Z", nil), ("2026-01-01T00:00:00.5", nil), ("2026-01-01T00:00:00+0100", nil),
        ("2026-01-01T00:00:00ZZ", nil), ("２026-01-01T00:00:00Z", nil)
    ] as [(String, String?)])
    func normalizesTime(_ value: String, _ expected: String?) {
        #expect(LibraryRules.normalizedTime(value) == expected)
    }
}
