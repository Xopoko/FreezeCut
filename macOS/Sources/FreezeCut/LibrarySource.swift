import CoreGraphics
import Foundation

/// Only a capture made while uploads were enabled can be queued for that same destination.
struct CaptureRecord: Sendable {
    let id: String
    let time: Date
    let kind: String
    let destination: String?

    init(fullScreen: Bool, library: LibrarySettings) {
        id = UUID().uuidString.lowercased()
        time = Date()
        kind = fullScreen ? "full" : "region"
        destination = library.autoArchive && library.isConfigured ? library.storageKey : nil
    }

    private func item(_ image: CGImage, device: String) -> LibraryItem {
        LibraryItem(id: id, capturedAt: time, width: image.width, height: image.height, device: device,
                    kind: kind, hasThumbnail: true)
    }

    func store(_ image: CGImage, data: Data, root: URL) throws {
        try Files.privateDirectory(root)
        try History.writePNG(data, image: image, item: item(image, device: Profile.device),
                             to: root.appending(path: "history"))
    }

    func enqueue(_ image: CGImage, root: URL) throws {
        guard let destination else { return }
        let library = try Profile.load(at: root).library
        guard library.autoArchive, library.isConfigured, destination == library.storageKey else { return }
        let data = try PNG.data(image)
        guard data.count <= LibraryRules.maxImageBytes else {
            throw FreezeCutError(L("The encoded screenshot exceeds the library's 64 MiB limit."))
        }
        let queues = root.appending(path: "queues")
        try Files.privateDirectory(queues)
        try History.writePNG(data, image: image, item: item(image, device: library.device),
                             to: queues.appending(path: destination))
    }
}

@MainActor
final class LibrarySource {
    private let root: URL
    private var hostedPath = ""
    private(set) var client: LibraryClient?
    var hasShared: Bool { client != nil }

    init(root: URL) { self.root = root }

    func configure(_ settings: Settings) {
        let previous = client
        hostedPath = settings.hostedLibrary.directory
        client = settings.library.isConfigured ? LibraryClient(settings: settings.library, root: root) : nil
        Task { [client] in
            await previous?.stop()
            await client?.start()
        }
    }

    private var directories: [URL] {
        var result = [root.appending(path: "history"), root.appending(path: "library")]
        if root.lastPathComponent == ".frameline" {
            result.append(root.deletingLastPathComponent().appending(path: ".screenframe/library"))
        }
        if !hostedPath.isEmpty {
            let folder = URL(filePath: hostedPath)
            if !result.contains(folder) { result.append(folder) }
        }
        return result
    }

    func list(shared: Bool, cursor: String?) async throws -> LibraryPage {
        if shared {
            guard let client else { throw FreezeCutError(L("Complete the library connection settings.")) }
            return try await client.list(cursor: cursor)
        }
        return try await Task.detached(priority: .userInitiated) { [directories] in
            try History.list(in: directories, cursor: cursor)
        }.value
    }

    func image(shared: Bool, id: String, thumbnail: Bool) async throws -> CGImage {
        if shared {
            guard let client else { throw FreezeCutError(L("Complete the library connection settings.")) }
            return try await client.image(id: id, thumbnail: thumbnail)
        }
        return try await Task.detached(priority: .userInitiated) { [directories] in
            try History.image(in: directories, id: id, thumbnail: thumbnail)
        }.value
    }
}
