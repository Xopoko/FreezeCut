import CoreGraphics
import Foundation

enum Files {
    static func privateDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        guard directory.isFileURL, directory.standardizedFileURL.path != "/" else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
    }

    static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func isFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size > 0
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (1...limit).contains(Int(info.st_size)),
              let data = try file.read(upToCount: Int(info.st_size)), data.count == info.st_size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }
}

struct LibraryItem: Codable, Identifiable, Sendable {
    let id: String
    let capturedAt: Date
    let width: Int
    let height: Int
    let device: String
    let kind: String
    let hasThumbnail: Bool
}

struct LibraryPage: Sendable {
    let items: [LibraryItem]
    let nextCursor: String?
}

enum History {
    private typealias Metadata = LibraryStore.Metadata

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 36 && UUID(uuidString: id)?.uuidString.lowercased() == id
    }

    private static let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    // ISO8601FormatStyle can truncate a parsed millisecond when formatting it again.
    // The cursor must preserve the exact timestamp to keep equal-time entries on the next page.
    private static let writer: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter
    }()

    static func write(_ image: CGImage, item: LibraryItem, to directory: URL) throws {
        try writePNG(PNG.data(image), image: image, item: item, to: directory)
    }

    static func writePNG(_ data: Data, image: CGImage, item: LibraryItem, to directory: URL) throws {
        guard validID(item.id), item.kind == "full" || item.kind == "region" else {
            throw FreezeCutError(L("Invalid screenshot ID."))
        }
        guard PNG.validSize(image.width, image.height), image.width == item.width, image.height == item.height else {
            throw FreezeCutError(L("The screenshot is too large to save in Library."))
        }
        try Files.privateDirectory(directory)
        let staging = directory.appending(path: ".staging-" + UUID().uuidString)
        try Files.privateDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        let metadata = Metadata(capturedAt: writer.string(from: item.capturedAt), width: item.width,
                                height: item.height, device: item.device, kind: item.kind)
        try Files.write(data, to: staging.appending(path: "image.png"))
        try Files.write(PNG.data(PNG.thumbnail(image)), to: staging.appending(path: "thumbnail.png"))
        try Files.write(JSONEncoder().encode(metadata), to: staging.appending(path: "metadata.json"))
        try FileManager.default.moveItem(at: staging, to: directory.appending(path: item.id))
    }

    private static func thumbnail(in folder: URL) -> URL? {
        ["thumbnail.png", "thumbnail.jpg"].map { folder.appending(path: $0) }.first(where: Files.isFile)
    }

    private static func entry(in folder: URL) -> LibraryItem? {
        guard Files.isDirectory(folder), Files.isFile(folder.appending(path: "image.png")),
              let data = try? Files.read(folder.appending(path: "metadata.json"), limit: 2048),
              let fields = try? JSONDecoder().decode(Metadata.self, from: data),
              fields.kind == "full" || fields.kind == "region",
              PNG.validSize(fields.width, fields.height),
              let date = (try? timestamp.parse(fields.capturedAt)) ?? (try? Date(fields.capturedAt, strategy: .iso8601))
        else { return nil }
        return LibraryItem(id: folder.lastPathComponent, capturedAt: date, width: fields.width, height: fields.height,
                           device: fields.device, kind: fields.kind, hasThumbnail: thumbnail(in: folder) != nil)
    }

    static func list(in directories: [URL], cursor: String?) throws -> LibraryPage {
        var before: (Date, String)?
        if let cursor, !cursor.isEmpty {
            let parts = cursor.components(separatedBy: "/")
            guard parts.count == 2, let date = try? timestamp.parse(parts[0]), validID(parts[1]) else {
                throw FreezeCutError(L("Invalid screenshot history page."))
            }
            before = (date, parts[1])
        }
        var seen = Set<String>()
        var items: [LibraryItem] = []
        for (index, directory) in directories.enumerated() {
            if !FileManager.default.fileExists(atPath: directory.path) { continue }
            guard directory.standardizedFileURL.path != "/", Files.isDirectory(directory),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
                if index == 0 { throw FreezeCutError(L("Could not read the screenshot history folder.")) }
                continue
            }
            for name in names where validID(name) && !seen.contains(name) {
                guard let item = entry(in: directory.appending(path: name)) else { continue }
                seen.insert(name)
                if let before, (item.capturedAt, item.id) >= before { continue }
                items.append(item)
            }
        }
        items.sort { ($0.capturedAt, $0.id) > ($1.capturedAt, $1.id) }
        let page = Array(items.prefix(50))
        let next = items.count > page.count ? page.last.map { writer.string(from: $0.capturedAt) + "/" + $0.id } : nil
        return LibraryPage(items: page, nextCursor: next)
    }

    static func image(in directories: [URL], id: String, thumbnail: Bool) throws -> CGImage {
        guard validID(id) else { throw FreezeCutError(L("Invalid screenshot ID.")) }
        for directory in directories where Files.isDirectory(directory) && directory.standardizedFileURL.path != "/" {
            let folder = directory.appending(path: id)
            guard let item = entry(in: folder) else { continue }
            guard let file = thumbnail ? self.thumbnail(in: folder) : folder.appending(path: "image.png") else {
                throw FreezeCutError(L("The screenshot preview is unavailable."))
            }
            let bytes = try Files.read(file, limit: thumbnail ? 2 * 1024 * 1024 : 512 * 1024 * 1024)
            let image = try PNG.decode(bytes)
            guard thumbnail ? max(image.width, image.height) <= 1024 : (image.width, image.height) == (item.width, item.height)
            else { throw FreezeCutError(L("The screenshot file has invalid dimensions.")) }
            return image
        }
        throw FreezeCutError(L("The screenshot is no longer available."))
    }
}
