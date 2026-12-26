import Foundation

/// Answers one HTTP request, then the socket is closed.
struct HostedConnection {
    private struct Failure: Error {
        let status: Int
        let message: String
        init(_ status: Int, _ message: String) { (self.status, self.message) = (status, message) }
    }

    private struct Request {
        let method: String
        let url: URLComponents
        let headers: [String: String]
    }

    private static let root = "/v1/screenshots"
    private static let maxHeaders = 16 * 1024
    private static let chunk = 64 * 1024
    private static let headerTimeout = Duration.seconds(10)
    private static let transferTimeout = Duration.seconds(60)

    private let store: LibraryStore
    private let authorization: String
    private var stream: SocketStream
    private var buffer: [UInt8] = []

    init(_ fd: Int32, store: LibraryStore, token: String) {
        stream = SocketStream(fd)
        self.store = store
        authorization = "Bearer " + token
    }

    /// Throws when the client leaves or takes too long.
    mutating func run() throws {
        stream.limit(Self.headerTimeout)
        do {
            try respond(to: readRequest())
        } catch let failure as Failure {
            try sendJSON(failure.status, ["error": failure.message])
            // Closing with unread input resets the connection, and the client could miss the answer.
            shutdown(stream.fd, SHUT_WR)
            stream.limit(.seconds(2))
            while try !stream.read(upTo: Self.chunk).isEmpty {}
        }
    }

    // MARK: Request

    private mutating func readRequest() throws -> Request {
        let end = Array("\r\n\r\n".utf8)
        var searched = 0
        while true {
            if let range = buffer[searched...].firstRange(of: end) {
                let header = buffer[..<range.lowerBound]
                guard range.upperBound <= Self.maxHeaders else { break }
                defer { buffer.removeSubrange(..<range.upperBound) }
                return try parse(header)
            }
            guard buffer.count <= Self.maxHeaders else { break }
            searched = max(0, buffer.count - 3)
            let bytes = try stream.read(upTo: Self.maxHeaders + 1 - buffer.count)
            guard !bytes.isEmpty else { throw SocketStream.Closed() }
            buffer += bytes
        }
        throw Failure(431, "Request headers exceed the limit.")
    }

    private func parse(_ header: ArraySlice<UInt8>) throws -> Request {
        // Work with bytes: Swift treats CR LF as one character.
        var lines = header.split(separator: 10, omittingEmptySubsequences: false).map {
            String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self)
        }
        let request = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard request.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(request[2]),
              request[1].hasPrefix("/"), !request[1].hasPrefix("//") else {
            throw Failure(400, "Invalid request line.")
        }
        guard let url = URLComponents(string: request[1], encodingInvalidCharacters: false),
              url.scheme == nil, url.host == nil, url.fragment == nil else {
            throw Failure(400, "Invalid request URL.")
        }
        let symbols = Set("!#$%&'*+.^_`|~-".utf8)
        var headers: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts[0].lowercased()
            guard parts.count == 2, !name.isEmpty, headers[name] == nil,
                  name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || symbols.contains($0) }),
                  parts[1].utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else {
                throw Failure(400, "Invalid request header.")
            }
            headers[name] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { throw Failure(400, "Transfer-Encoding is unsupported.") }
        return Request(method: request[0], url: url, headers: headers)
    }

    private func isAuthorized(_ candidate: String?) -> Bool {
        let (candidate, secret) = (Array((candidate ?? "").utf8), Array(authorization.utf8))
        // Compare every byte so the time taken does not reveal a matching prefix.
        return candidate.count == secret.count && zip(candidate, secret).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private mutating func respond(to request: Request) throws {
        let (path, get) = (request.url.percentEncodedPath, request.method == "GET")
        guard get || request.method == "PUT" else { throw Failure(405, "Request method is unsupported.") }
        guard !get || ["0", nil].contains(request.headers["content-length"]) else {
            throw Failure(400, "GET requests cannot have a body.")
        }
        if get && path == "/healthz" { return try sendJSON(200, ["status": "ok"]) }
        guard path == Self.root || path.hasPrefix(Self.root + "/") else {
            throw Failure(404, "Endpoint does not exist.")
        }
        guard isAuthorized(request.headers["authorization"]) else { throw Failure(401, "Authorization required.") }
        if path == Self.root {
            guard get else { throw Failure(405, "Request method is unsupported.") }
            return try sendList(request.url.queryItems ?? [])
        }
        let parts = path.dropFirst(Self.root.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "image" || parts[1] == "thumbnail" else {
            throw Failure(404, "Endpoint does not exist.")
        }
        let (id, thumbnail) = (String(parts[0]), parts[1] == "thumbnail")
        guard History.validID(id) else { throw Failure(400, "Invalid screenshot ID.") }
        if get {
            try sendImage(id, thumbnail: thumbnail)
        } else {
            do {
                try receive(id, thumbnail: thumbnail, headers: request.headers)
            } catch let error where !(error is Failure || error is SocketStream.Closed) {
                throw Failure(500, "Library storage failed.")
            }
        }
    }

    // MARK: Upload

    private mutating func receive(_ id: String, thumbnail: Bool, headers: [String: String]) throws {
        guard let type = LibraryStore.ImageType(rawValue: headers["content-type"] ?? ""), thumbnail || type == .png else {
            throw Failure(415, "Unsupported image type.")
        }
        guard var remaining = LibraryRules.digits(headers["content-length"], max: 20) else {
            throw Failure(411, "Content-Length required.")
        }
        guard remaining > 0, remaining <= (thumbnail ? LibraryRules.maxThumbnailBytes : LibraryRules.maxImageBytes) else {
            throw Failure(413, "Image exceeds allowed size.")
        }
        if thumbnail && !store.contains(id) { throw Failure(404, "Screenshot does not exist.") }
        let metadata = thumbnail ? nil : try metadata(from: headers)
        if let expect = headers["expect"], !expect.isEmpty {
            guard expect.lowercased() == "100-continue" else { throw Failure(417, "Expectation is unsupported.") }
        }

        let upload = try store.beginUpload()
        stream.limit(Self.transferTimeout)
        if headers["expect"]?.isEmpty == false { try stream.write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
        while remaining > 0 {
            var bytes = buffer
            buffer = []
            if bytes.isEmpty { bytes = try stream.read(upTo: min(remaining, Self.chunk)) }
            guard !bytes.isEmpty else { throw SocketStream.Closed() }
            guard bytes.count <= remaining else { throw Failure(400, "Unexpected data after the image.") }
            try upload.write(bytes)
            remaining -= bytes.count
        }
        guard !stream.hasUnreadBytes else { throw Failure(400, "Unexpected data after the image.") }

        guard let size = try upload.finish(as: type), PNG.validSize(size.width, size.height),
              metadata.map({ size == ($0.width, $0.height) }) ?? (max(size.width, size.height) <= 1024) else {
            throw Failure(400, "Invalid image or mismatched dimensions.")
        }
        let outcome = if let metadata { try store.publish(upload, id: id, metadata: metadata) }
                      else { try store.publishThumbnail(upload, id: id, type: type) }
        switch outcome {
        case .created: try sendHeader(201, length: 0)
        case .unchanged: try sendHeader(204, length: 0)
        case .conflict: throw Failure(409, thumbnail ? "Thumbnail already exists." : "Screenshot already exists.")
        case .missing: throw Failure(404, "Screenshot does not exist.")
        }
    }

    /// The header names predate the rename from ScreenFrame, so every client version can upload.
    private func metadata(from headers: [String: String]) throws -> LibraryStore.Metadata {
        guard let time = LibraryRules.normalizedTime(headers["x-screenframe-captured-at"] ?? ""),
              let width = LibraryRules.digits(headers["x-screenframe-width"], max: 5),
              let height = LibraryRules.digits(headers["x-screenframe-height"], max: 5) else {
            throw Failure(400, "Invalid screenshot metadata.")
        }
        let metadata = LibraryStore.Metadata(capturedAt: time, width: width, height: height,
                                             device: headers["x-screenframe-device"] ?? "",
                                             kind: headers["x-screenframe-kind"] ?? "")
        guard metadata.isValid else { throw Failure(400, "Invalid screenshot metadata.") }
        return metadata
    }

    // MARK: Response

    private mutating func sendList(_ query: [URLQueryItem]) throws {
        var limit = 50
        var position: LibraryStore.Position?
        guard Set(query.map(\.name)).count == query.count, query.allSatisfy({ ["limit", "cursor"].contains($0.name) }) else {
            throw Failure(400, "Invalid list parameters.")
        }
        for item in query {
            if item.name == "limit" {
                guard let value = LibraryRules.digits(item.value, max: 3), (1...100).contains(value) else {
                    throw Failure(400, "Limit must be between 1 and 100.")
                }
                limit = value
            } else {
                position = LibraryStore.Position(cursor: item.value ?? "")
                guard position != nil else { throw Failure(400, "Invalid cursor.") }
            }
        }
        try sendJSON(200, store.page(before: position, limit: limit))
    }

    private mutating func sendImage(_ id: String, thumbnail: Bool) throws {
        guard let image = store.open(id, thumbnail: thumbnail) else { throw Failure(404, "Image does not exist.") }
        guard image.size > 0, image.size <= (thumbnail ? LibraryRules.maxThumbnailBytes : LibraryRules.maxImageBytes) else {
            throw Failure(500, "Library storage failed.")
        }
        try sendHeader(200, length: image.size, type: image.type.rawValue)
        var remaining = image.size
        while remaining > 0 {
            guard let bytes = try image.file.read(upToCount: min(remaining, Self.chunk)), !bytes.isEmpty else {
                throw SocketStream.Closed()
            }
            try stream.write(bytes)
            remaining -= bytes.count
        }
    }

    private mutating func sendJSON(_ status: Int, _ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(value)
        try sendHeader(status, length: body.count, type: "application/json")
        try stream.write(body)
    }

    private mutating func sendHeader(_ status: Int, length: Int, type: String? = nil) throws {
        stream.limit(Self.transferTimeout)
        var lines = ["HTTP/1.1 \(status) \(Self.reasons[status] ?? "Internal Server Error")"]
        if status != 204 { lines.append("Content-Length: \(length)") }
        if let type { lines.append("Content-Type: \(type)") }
        if status == 401 { lines.append("WWW-Authenticate: Bearer") }
        lines += ["Connection: close", "Cache-Control: no-store", "X-Content-Type-Options: nosniff", "\r\n"]
        try stream.write(Data(lines.joined(separator: "\r\n").utf8))
    }

    private static let reasons = [
        200: "OK", 201: "Created", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
        405: "Method Not Allowed", 409: "Conflict", 411: "Length Required", 413: "Payload Too Large",
        415: "Unsupported Media Type", 417: "Expectation Failed", 431: "Request Header Fields Too Large"
    ]
}
