import AppKit

/// Temporary PNG files handed to other apps by drag and drop.
nonisolated struct DropFiles: Sendable {
    /// Some receivers open the file only when the user sends the message.
    static let lifetime: TimeInterval = 60 * 60

    let root: URL

    init(root: URL? = nil) {
        self.root = root ?? URL.cachesDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "FreezeCut", directoryHint: .isDirectory)
            .appending(path: "Drops", directoryHint: .isDirectory)
    }

    /// Each file gets its own private folder, so the name a receiver keeps stays readable.
    func write(_ png: Data, capturedAt: Date) throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: "Screenshot_\(Self.stamp(capturedAt)).png")
        do {
            try png.write(to: file, options: .withoutOverwriting)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return file
    }

    func removeExpired(now: Date = .now) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            let modified = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, now.timeIntervalSince(modified) >= Self.lifetime {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }
}

/// Offers the file first, plus PNG data for receivers that only accept images.
/// NSURL writes the file reference so that sandboxed receivers get access to it.
nonisolated final class DroppedScreenshot: NSObject, NSPasteboardWriting {
    private let file: NSURL

    init(file: URL) {
        self.file = file as NSURL
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        file.writableTypes(for: pasteboard) + [.png]
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType,
                        pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .png ? .promised : file.writingOptions(forType: type, pasteboard: pasteboard)
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .png ? try? Data(contentsOf: file as URL) : file.pasteboardPropertyList(forType: type)
    }
}
