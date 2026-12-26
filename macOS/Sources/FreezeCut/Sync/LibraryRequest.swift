import Foundation

struct LibraryRequest: Sendable {
    private static let base = "/v1/screenshots"
    private static let headerLimit = 16 * 1024
    private let path: String
    private let limit: Int
    private var headers: [String] = []
    private(set) var body: Data?

    static func list(cursor: String?) throws -> Self {
        var path = base + "?limit=50"
        if let cursor, !cursor.isEmpty {
            let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            guard cursor.utf8.count <= 512,
                  let escaped = cursor.addingPercentEncoding(withAllowedCharacters: safe) else {
                throw FreezeCutError(L("Invalid screenshot history page."))
            }
            path += "&cursor=" + escaped
        }
        return Self(path: path, limit: 256 * 1024)
    }

    static func image(id: String, thumbnail: Bool) throws -> Self {
        guard History.validID(id) else { throw FreezeCutError(L("Invalid screenshot ID.")) }
        let part = thumbnail ? "thumbnail" : "image"
        let limit = thumbnail ? LibraryRules.maxThumbnailBytes : LibraryRules.maxImageBytes
        return Self(path: "\(base)/\(id)/\(part)", limit: limit)
    }

    static func upload(from directory: URL, thumbnail: Bool) throws -> Self {
        var request = try image(id: directory.lastPathComponent, thumbnail: thumbnail)
        if !thumbnail {
            guard let json = try? Files.read(directory.appending(path: "metadata.json"), limit: 4096),
                  let fields = try? JSONDecoder().decode(LibraryStore.Metadata.self, from: json), fields.isValid else {
                throw FreezeCutError(L("A queued screenshot is missing its metadata."))
            }
            // Both the embedded server and the standalone server use the original header names.
            request.headers = [
                "X-ScreenFrame-Captured-At: \(fields.capturedAt)",
                "X-ScreenFrame-Width: \(fields.width)",
                "X-ScreenFrame-Height: \(fields.height)",
                "X-ScreenFrame-Device: \(fields.device)",
                "X-ScreenFrame-Kind: \(fields.kind)"
            ]
        }
        let file = directory.appending(path: thumbnail ? "thumbnail.png" : "image.png")
        guard let data = try? Files.read(file, limit: request.limit) else {
            throw FreezeCutError(L("A queued screenshot file could not be read."))
        }
        request.body = data
        return request
    }

    func head(for settings: LibrarySettings) -> Data {
        let ip = settings.transport == .tailscale ? settings.address : "127.0.0.1"
        let host = ip.contains(":") ? "[\(ip)]" : ip
        let verb = body == nil ? "GET" : "PUT"
        var lines = ["\(verb) \(path) HTTP/1.1", "Host: \(host):\(settings.port)",
                     "Authorization: Bearer \(settings.token)", "Connection: close"]
        if let body {
            lines += ["Content-Type: image/png", "Content-Length: \(body.count)"] + headers
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private static func parseDate(_ text: String) throws -> Date {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
        return try Date(text, strategy: .iso8601)
    }

    static func page(_ data: Data) throws -> LibraryPage {
        struct Page: Decodable {
            let items: [LibraryItem]
            let nextCursor: String?
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { try parseDate($0.singleValueContainer().decode(String.self)) }
        guard let page = try? decoder.decode(Page.self, from: data), page.items.count <= 50,
              (page.nextCursor?.utf8.count ?? 0) <= 512 else {
            throw FreezeCutError(L("The library returned an invalid screenshot list."))
        }
        let items = page.items.filter { History.validID($0.id) && PNG.validSize($0.width, $0.height) }
        return LibraryPage(items: items, nextCursor: page.nextCursor == "" ? nil : page.nextCursor)
    }

    // One HTTP/1.x response per connection. Both servers send fixed-length data.
    // Redirects and authentication challenges are terminal errors.
    func response(read: () throws -> Data) throws -> Data {
        let tooLarge = FreezeCutError(L("The library response exceeded the download limit."))
        var bytes = Data()
        let separator = Data("\r\n\r\n".utf8)
        var end: Range<Int>?
        repeat {
            guard bytes.count < Self.headerLimit else { throw tooLarge }
            let searched = max(0, bytes.count - separator.count + 1)
            let chunk = try read()
            guard !chunk.isEmpty else { throw invalid }
            bytes.append(chunk)
            end = bytes.range(of: separator, in: searched..<bytes.count)
        } while end == nil
        guard let end, end.upperBound <= Self.headerLimit else { throw tooLarge }
        let head = String(decoding: bytes[..<end.lowerBound], as: UTF8.self)
        let length = try responseLength(head)
        guard length <= limit else { throw tooLarge }
        bytes.removeSubrange(..<end.upperBound)
        while bytes.count < length {
            let chunk = try read()
            guard !chunk.isEmpty else { throw invalid }
            bytes.append(chunk)
        }
        guard bytes.count == length else { throw invalid }
        return bytes
    }

    private var invalid: FreezeCutError {
        FreezeCutError(L("Could not reach the shared library. Check that the library server is running and reachable."))
    }

    private func responseLength(_ head: String) throws -> Int {
        let lines = head.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ", maxSplits: 2)
        guard status.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(status[0]),
              status[1].utf8.count == 3, let code = Int(status[1]), (100...599).contains(code) else { throw invalid }
        switch code {
        case 401, 403:
            throw FreezeCutError(L("Library access was denied. Check the device's library configuration."))
        case 404:
            throw FreezeCutError(L("The screenshot is no longer available."))
        case 200...299:
            if body != nil {
                guard code == 201 || code == 204 else {
                    throw FreezeCutError(L("The library did not acknowledge the screenshot upload."))
                }
            } else {
                guard code == 200 else { throw invalid }
            }
        default:
            throw FreezeCutError(L("The library server returned HTTP %1.", String(code)))
        }
        var length: Int?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw invalid }
            let field = line[..<colon].lowercased()
            guard field != "transfer-encoding", !field.contains(where: \.isWhitespace) else { throw invalid }
            if field == "content-length" {
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard length == nil, let count = LibraryRules.digits(value, max: 20) else { throw invalid }
                length = count
            }
        }
        if body != nil { return length ?? 0 }
        guard let length else { throw invalid }
        return length
    }
}
