import CryptoKit
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Rules shared with the other library servers and clients.
enum LibraryRules {
    static let maxImageBytes = 64 * 1024 * 1024
    static let maxThumbnailBytes = 2 * 1024 * 1024

    static func isToken(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9_\-]{32,256}/) != nil
    }

    static func digits(_ value: String?, max count: Int) -> Int? {
        guard let value, (1...count).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(value) ?? .max
    }

    static func isDevice(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy { (32...126).contains($0) }
            && value.utf8.contains { $0 != 32 }
    }

    /// Rewrites an RFC 3339 time as UTC with milliseconds, the form used for storage and sorting.
    static func normalizedTime(_ value: String) -> String? {
        let text = Array(value.utf8)
        func number(_ range: Range<Int>) -> Int32? {
            text[range].reduce(0) { total, digit in
                total.flatMap { (48...57).contains(digit) ? $0 * 10 + Int32(digit - 48) : nil }
            }
        }
        // 2026-11-03T12:45:00, an optional fraction, then Z or an offset such as +01:00.
        guard (20...64).contains(text.count), text[4] == 45, text[7] == 45, text[10] == 84, text[13] == 58, text[16] == 58,
              let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19) else { return nil }
        var zone = 19
        if text[zone] == 46 {
            zone = text[20...].firstIndex { !(48...57).contains($0) } ?? text.count
            guard zone > 20 else { return nil }
        }
        let fraction = Double("0" + String(decoding: text[19..<zone], as: UTF8.self)) ?? 0
        var offset = 0
        if text[zone...] != [90] {
            guard text.count == zone + 6, text[zone] == 43 || text[zone] == 45, text[zone + 3] == 58,
                  let hours = number(zone + 1..<zone + 3), let minutes = number(zone + 4..<zone + 6),
                  hours < 24, minutes < 60 else { return nil }
            offset = Int(hours * 3600 + minutes * 60) * (text[zone] == 45 ? -1 : 1)
        }
        var fields = tm()
        (fields.tm_year, fields.tm_mon, fields.tm_mday) = (year - 1900, month - 1, day)
        (fields.tm_hour, fields.tm_min, fields.tm_sec) = (hour, minute, second)
        var seconds = timegm(&fields)
        // timegm returns -1 for years it cannot represent and rolls invalid fields over, for example February 30 to March 2.
        guard seconds != -1 || year == 1969, (fields.tm_year, fields.tm_mon, fields.tm_mday) == (year - 1900, month - 1, day),
              (fields.tm_hour, fields.tm_min, fields.tm_sec) == (hour, minute, second) else { return nil }
        seconds -= offset
        guard gmtime_r(&seconds, &fields) != nil, (1...9999).contains(fields.tm_year + 1900) else { return nil }
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", fields.tm_year + 1900, fields.tm_mon + 1,
                      fields.tm_mday, fields.tm_hour, fields.tm_min, fields.tm_sec, min(999, Int((fraction * 1000).rounded())))
    }
}

/// Screenshots on disk: `<id>/image.png`, `<id>/metadata.json` and `<id>/thumbnail.png` or `.jpg`.
/// Uploads are completed in a staging folder and renamed into place.
final class LibraryStore: Sendable {
    struct Metadata: Codable, Equatable {
        let capturedAt: String
        let width: Int
        let height: Int
        let device: String
        let kind: String

        var isValid: Bool {
            LibraryRules.normalizedTime(capturedAt) == capturedAt && PNG.validSize(width, height)
                && LibraryRules.isDevice(device) && (kind == "full" || kind == "region")
        }
    }

    enum ImageType: String, CaseIterable {
        case png = "image/png", jpeg = "image/jpeg"
        var thumbnailName: String { self == .png ? "thumbnail.png" : "thumbnail.jpg" }
        fileprivate var identifier: String { self == .png ? UTType.png.identifier : UTType.jpeg.identifier }
    }

    struct Position: Comparable {
        let capturedAt: String
        let id: String

        static func < (left: Self, right: Self) -> Bool { (left.capturedAt, left.id) < (right.capturedAt, right.id) }

        init(capturedAt: String, id: String) { (self.capturedAt, self.id) = (capturedAt, id) }

        init?(cursor: String) {
            guard cursor.utf8.count <= 128, !cursor.contains(where: { "+/=".contains($0) }) else { return nil }
            var base64 = cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
            guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .ascii) else { return nil }
            let parts = text.components(separatedBy: "/")
            guard parts.count == 2, LibraryRules.normalizedTime(parts[0]) == parts[0], History.validID(parts[1]) else {
                return nil
            }
            self.init(capturedAt: parts[0], id: parts[1])
        }

        var cursor: String {
            Data("\(capturedAt)/\(id)".utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
    }

    struct Page: Encodable {
        struct Item: Encodable {
            let id: String
            let metadata: Metadata
            let hasThumbnail: Bool

            enum CodingKeys: CodingKey { case id, hasThumbnail }

            func encode(to encoder: any Encoder) throws {
                try metadata.encode(to: encoder)
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode(id, forKey: .id)
                try fields.encode(hasThumbnail, forKey: .hasThumbnail)
            }
        }

        let items: [Item]
        let nextCursor: String?

        enum CodingKeys: CodingKey { case items, nextCursor }

        func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(items, forKey: .items)
            // Clients expect an explicit null on the last page.
            try fields.encode(nextCursor, forKey: .nextCursor)
        }
    }

    enum Outcome { case created, unchanged, conflict, missing }

    /// The contents of `metadata.json`.
    private struct StoredMetadata: Codable {
        let metadata: Metadata
        let digest: String

        enum CodingKeys: String, CodingKey { case digest = "imageSha256" }

        init(metadata: Metadata, digest: String) { (self.metadata, self.digest) = (metadata, digest) }

        init(from decoder: any Decoder) throws {
            metadata = try Metadata(from: decoder)
            digest = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .digest).lowercased()
        }

        func encode(to encoder: any Encoder) throws {
            try metadata.encode(to: encoder)
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(digest, forKey: .digest)
        }

        var isValid: Bool {
            metadata.isValid && digest.utf8.count == 64
                && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    private struct Record {
        let metadata: Metadata
        let digest: String
        var thumbnail: ImageType?
    }

    private struct Index {
        var records: [String: Record] = [:]
        var order: [Position] = []

        func place(of position: Position) -> Int {
            var range = 0..<order.count
            while !range.isEmpty {
                let middle = range.lowerBound + range.count / 2
                range = order[middle] < position ? middle + 1..<range.upperBound : range.lowerBound..<middle
            }
            return range.lowerBound
        }
    }

    private let directory: URL
    private let lock: FolderLock
    private let index: OSAllocatedUnfairLock<Index>

    init(_ path: String) throws {
        let requested = URL(filePath: path).standardizedFileURL
        guard path.hasPrefix("/"), !path.contains("\0"), requested.path != "/" else {
            throw FreezeCutError(L("Could not create the library folder."))
        }
        try? FileManager.default.createDirectory(at: requested, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard Files.isDirectory(requested) else { throw FreezeCutError(L("Could not create the library folder.")) }
        do { try Files.privateDirectory(requested) } catch {
            throw FreezeCutError(L("Could not protect the library folder."))
        }
        directory = requested
        lock = try FolderLock(requested.appending(path: ".server.lock"))
        index = OSAllocatedUnfairLock(initialState: Self.load(requested))
    }

    private static func load(_ directory: URL) -> Index {
        var index = Index()
        let decoder = JSONDecoder()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let abandoned = name.hasPrefix(".incoming-") && name.wholeMatch(of: /\.incoming-[A-Za-z0-9]{6}/) != nil
            guard abandoned || History.validID(name) else { continue }
            // A directory hint keeps URL from checking the disk for every path.
            let folder = directory.appending(path: name, directoryHint: .notDirectory)
            guard Files.isDirectory(folder) else { continue }
            if abandoned {
                // A previous run stopped during this upload.
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            func file(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }
            guard Files.isFile(file("image.png")), let data = try? Files.read(file("metadata.json"), limit: 2048),
                  let stored = try? decoder.decode(StoredMetadata.self, from: data), stored.isValid else { continue }
            let thumbnail = ImageType.allCases.first { Files.isFile(file($0.thumbnailName)) }
            index.records[name] = Record(metadata: stored.metadata, digest: stored.digest, thumbnail: thumbnail)
            index.order.append(Position(capturedAt: stored.metadata.capturedAt, id: name))
        }
        index.order.sort()
        return index
    }

    /// Lets another server use the folder. Call it when uploads have finished.
    func unlock() { lock.release() }

    func contains(_ id: String) -> Bool { index.withLock { $0.records[id] != nil } }

    func page(before position: Position?, limit: Int) -> Page {
        index.withLock { index in
            let end = position.map(index.place) ?? index.order.count
            let start = max(0, end - limit)
            let items = index.order[start..<end].reversed().compactMap { position in
                index.records[position.id].map {
                    Page.Item(id: position.id, metadata: $0.metadata, hasThumbnail: $0.thumbnail != nil)
                }
            }
            return Page(items: items, nextCursor: start > 0 ? index.order[start].cursor : nil)
        }
    }

    /// Opens a stored image without following links.
    func open(_ id: String, thumbnail: Bool) -> (file: FileHandle, size: Int, type: ImageType)? {
        guard let record = index.withLock({ $0.records[id] }), let type = thumbnail ? record.thumbnail : .png else {
            return nil
        }
        let folder = directory.appending(path: id)
        guard Files.isDirectory(folder) else { return nil }
        let path = folder.appending(path: thumbnail ? type.thumbnailName : "image.png").path
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return (file, Int(info.st_size), type)
    }

    // MARK: Uploads

    /// A private folder for one upload, removed unless it is published.
    final class Upload {
        fileprivate let folder: URL
        fileprivate var image: URL { folder.appending(path: "image.png") }
        fileprivate private(set) var digest = ""
        private let file: FileHandle
        private var hash = SHA256()

        fileprivate init(in directory: URL) throws {
            var template = Array(directory.appending(path: ".incoming-XXXXXX").path.utf8CString)
            guard let path = mkdtemp(&template) else { throw SocketError() }
            folder = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            let fd = Darwin.open(folder.appending(path: "image.png").path,
                                 O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                let error = SocketError()
                rmdir(folder.path)
                throw error
            }
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func write(_ bytes: [UInt8]) throws {
            try file.write(contentsOf: bytes)
            hash.update(data: bytes)
        }

        /// Checks the completed file and returns its size in pixels, or nil if it is not a whole image.
        func finish(as type: ImageType) throws -> (width: Int, height: Int)? {
            digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            try file.synchronize()
            let size = Int(try file.seekToEnd())
            guard type == .png ? try isCompletePNG(size) : try isCompleteJPEG(size),
                  let source = CGImageSourceCreateWithURL(image as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(source) as String? == type.identifier,
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
            return (width, height)
        }

        private func bytes(at offset: Int, count: Int) throws -> [UInt8] {
            try file.seek(toOffset: UInt64(offset))
            return Array(try file.read(upToCount: count) ?? Data())
        }

        private func isCompleteJPEG(_ size: Int) throws -> Bool {
            try size >= 4 && bytes(at: 0, count: 2) == [0xFF, 0xD8] && bytes(at: size - 2, count: 2) == [0xFF, 0xD9]
        }

        /// Follows the chunks to an end marker in the last bytes of the file.
        private func isCompletePNG(_ size: Int) throws -> Bool {
            guard try bytes(at: 0, count: 8) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] else { return false }
            var offset = 8
            var hasPixels = false
            for number in 0..<16384 where size - offset >= 12 {
                let header = try bytes(at: offset, count: 8)
                guard header.count == 8 else { return false }
                let length = header[..<4].reduce(0) { $0 << 8 | Int($1) }
                let type = String(decoding: header[4...], as: UTF8.self)
                if number == 0 && (type != "IHDR" || length != 13) { return false }
                if type == "IEND" {
                    return try hasPixels && length == 0 && size - offset == 12
                        && bytes(at: offset + 8, count: 4) == [0xAE, 0x42, 0x60, 0x82]
                }
                guard length <= size - offset - 12 else { return false }
                if type == "IDAT" && length > 0 { hasPixels = true }
                offset += length + 12
            }
            return false
        }
    }

    func beginUpload() throws -> Upload { try Upload(in: directory) }

    func publish(_ upload: Upload, id: String, metadata: Metadata) throws -> Outcome {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try Files.write(encoder.encode(StoredMetadata(metadata: metadata, digest: upload.digest)),
                        to: upload.folder.appending(path: "metadata.json"))
        let (staged, digest) = (upload.folder.path, upload.digest)
        let destination = directory.appending(path: id).path
        return try index.withLock { index in
            if let record = index.records[id] {
                return record.metadata == metadata && record.digest == digest ? .unchanged : .conflict
            }
            // Renaming a folder never replaces an existing capture.
            guard rename(staged, destination) == 0 else { throw SocketError() }
            index.records[id] = Record(metadata: metadata, digest: digest)
            let position = Position(capturedAt: metadata.capturedAt, id: id)
            index.order.insert(position, at: index.place(of: position))
            return .created
        }
    }

    func publishThumbnail(_ upload: Upload, id: String, type: ImageType) throws -> Outcome {
        let (staged, digest) = (upload.image.path, upload.digest)
        let folder = directory.appending(path: id)
        return try index.withLock { index in
            guard let record = index.records[id], Files.isDirectory(folder) else { return .missing }
            let destination = folder.appending(path: type.thumbnailName)
            if let existing = record.thumbnail {
                guard existing == type,
                      let previous = try? Files.read(destination, limit: LibraryRules.maxThumbnailBytes) else {
                    return .conflict
                }
                return SHA256.hash(data: previous).map { String(format: "%02x", $0) }.joined() == digest
                    ? .unchanged : .conflict
            }
            guard rename(staged, destination.path) == 0 else { throw SocketError() }
            index.records[id]?.thumbnail = type
            return .created
        }
    }
}

/// One server per library folder. The file has the format of the Qt version's lock,
/// so either version sees that the other is running the library.
final class FolderLock: Sendable {
    private let fd: OSAllocatedUnfairLock<Int32?>
    private let path: String

    init(_ url: URL) throws {
        path = url.path
        while true {
            let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw FreezeCutError(L("Could not lock the library folder.")) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                let busy = errno == EWOULDBLOCK
                close(fd)
                throw FreezeCutError(L(busy ? "Another FreezeCut is running this library."
                                            : "Could not lock the library folder."))
            }
            var (held, current) = (stat(), stat())
            // The previous owner may have removed the file before this lock was taken.
            guard fstat(fd, &held) == 0, lstat(path, &current) == 0,
                  held.st_ino == current.st_ino, held.st_dev == current.st_dev else {
                close(fd)
                continue
            }
            var name = [CChar](repeating: 0, count: 256)
            proc_name(getpid(), &name, UInt32(name.count))
            let owner = "\(getpid())\n\(name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })\n\n\n\n"
            guard (held.st_mode & S_IFMT) == S_IFREG, ftruncate(fd, 0) == 0,
                  pwrite(fd, owner, owner.utf8.count, 0) == owner.utf8.count else {
                close(fd)
                throw FreezeCutError(L("Could not lock the library folder."))
            }
            self.fd = OSAllocatedUnfairLock(initialState: fd)
            return
        }
    }

    func release() {
        fd.withLock {
            guard let held = $0 else { return }
            unlink(path)
            close(held)
            $0 = nil
        }
    }

    deinit { release() }
}
