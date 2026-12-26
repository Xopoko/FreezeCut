import CoreGraphics
import Foundation

/// A snapshot always belongs to the local history, independently of any later edits.
actor LibrarySource {
    private let root: URL
    private var entries: [LibraryItem] = []

    init(root: URL) { self.root = root }

    private nonisolated var directories: [URL] {
        var roots = [root]
        if root.lastPathComponent == ".frameline" {
            roots.append(root.deletingLastPathComponent().appending(path: ".screenframe"))
        }
        return roots.filter(Files.isDirectory).flatMap { directory in
            [directory.appending(path: "history"), directory.appending(path: "library")]
        }
    }

    nonisolated func store(_ image: CGImage, data: Data, fullScreen: Bool) async throws {
        let item = LibraryItem(id: UUID().uuidString.lowercased(), capturedAt: Date(),
                               width: image.width, height: image.height, device: "Mac",
                               kind: fullScreen ? "full" : "region", hasThumbnail: true)
        try await Task.detached(priority: .userInitiated) { [root] in
            try Files.privateDirectory(root)
            try History.writePNG(data, image: image, item: item, to: root.appending(path: "history"))
        }.value
    }

    // Scan once per refresh. Paging through a large library shouldn't reopen every metadata file.
    func list(cursor: Int?) throws -> LibraryPage {
        if cursor == nil { entries = try History.entries(in: directories) }
        let start = cursor ?? 0
        guard (0...entries.count).contains(start) else {
            throw FreezeCutError(L("Invalid screenshot history page."))
        }
        let end = min(start + 50, entries.count)
        return LibraryPage(items: Array(entries[start..<end]), nextCursor: end < entries.count ? end : nil)
    }

    nonisolated func image(id: String, thumbnail: Bool) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) {
            try History.image(in: self.directories, id: id, thumbnail: thumbnail)
        }.value
    }
}
