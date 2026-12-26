import CoreGraphics
import Darwin
import Foundation

actor LibraryClient {
    private enum State { case draft, active, stopped }

    private let settings: LibrarySettings
    private let root: URL
    private let key: String
    private let queue: URL
    private var connections: [ObjectIdentifier: LibraryTransport] = [:]
    private var state = State.draft
    private var worker: Task<Void, Never>?
    private var processing = false
    private var rescan = false
    private var uploadError: String?

    init(settings: LibrarySettings, root: URL) {
        self.settings = settings
        self.root = root
        key = settings.storageKey
        queue = root.appending(path: "queues").appending(path: key)
    }

    deinit { worker?.cancel() }

    // Also called after History publishes a new queue entry, including during an upload.
    func start() {
        state = .active
        guard settings.autoArchive, !key.isEmpty else { return }
        if processing {
            rescan = true
        } else {
            schedule(after: .zero)
        }
    }

    func stop() {
        state = .stopped
        worker?.cancel()
        worker = nil
        for connection in connections.values { connection.cancel() }
    }

    func check() async throws {
        // A draft connection is tested before it is saved. /healthz would not test the token.
        let data = try await send(.list(cursor: nil), testing: true)
        _ = try LibraryRequest.page(data)
    }

    func list(cursor: String?) async throws -> LibraryPage {
        let data = try await send(.list(cursor: cursor))
        return try LibraryRequest.page(data)
    }

    func image(id: String, thumbnail: Bool) async throws -> CGImage {
        let data = try await send(.image(id: id, thumbnail: thumbnail))
        guard let image = try? PNG.decode(data), !thumbnail || max(image.width, image.height) <= 1024 else {
            throw FreezeCutError(L("The library image could not be decoded."))
        }
        return image
    }

    func status() -> (pending: Int, error: String?) {
        do {
            guard try uploadsEnabled() else { return (0, nil) }
            return (try entries().count, uploadError)
        } catch {
            return (0, error.localizedDescription)
        }
    }

    private func uploadsEnabled() throws -> Bool {
        guard settings.autoArchive, !key.isEmpty else { return false }
        let current = try Profile.load(at: root).library
        return current.autoArchive && current.storageKey == key
    }

    private func send(_ request: LibraryRequest, testing: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard state != .stopped else { throw CancellationError() }
        guard !key.isEmpty else { throw FreezeCutError(L("This device has no shared library configuration.")) }
        let connection = LibraryTransport(settings)
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        defer { connections[id] = nil }
        let uploading = request.body != nil
        let requireSaved = uploading || (state == .active && !testing)
        let data = try await connection.send(request) { [settings, root, key] in
            // A different process can change the profile while we wait for a connection.
            guard requireSaved || settings.transport == .local else { return }
            let saved = try Profile.load(at: root)
            if requireSaved && (saved.library.storageKey != key || (uploading && !saved.library.autoArchive)) {
                throw CancellationError()
            }
            let host = saved.hostedLibrary
            if settings.transport == .local && host.token == settings.token {
                guard host.enabled, host.port == settings.port, Self.hostRunning(in: host.directory) else {
                    throw FreezeCutError(L("Open FreezeCut on the computer that hosts the library."))
                }
            }
        }
        try Task.checkCancellation()
        guard state != .stopped else { throw CancellationError() }
        return data
    }

    // An unrelated process may have acquired the loopback port after the local host quit.
    private static func hostRunning(in directory: String) -> Bool {
        let file = URL(filePath: directory).appending(path: ".server.lock")
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    private func schedule(after delay: Duration) {
        worker?.cancel()
        worker = Task(priority: .utility) { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.pump()
        }
    }

    private func entries() throws -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: queue.path) else { return [] }
        guard Files.isDirectory(queue.deletingLastPathComponent()), Files.isDirectory(queue),
              let entries = try? fm.contentsOfDirectory(at: queue, includingPropertiesForKeys: [.contentModificationDateKey],
                                                        options: .skipsHiddenFiles) else {
            throw FreezeCutError(L("Could not read the screenshot history folder."))
        }
        return entries.compactMap { folder -> (URL, Date)? in
            guard History.validID(folder.lastPathComponent), Files.isDirectory(folder) else { return nil }
            let date = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (folder, date ?? .distantPast)
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private func pump() async {
        guard !Task.isCancelled, state == .active else { return }
        processing = true
        rescan = false
        var delay = Duration.seconds(10)
        defer {
            processing = false
            if state == .active { schedule(after: rescan ? .zero : delay) }
        }
        do {
            guard try uploadsEnabled() else { uploadError = nil; return }
            let folders = try entries()
            var fileError: String?
            entries: for folder in folders {
                try Task.checkCancellation()
                let lockFile = queue.appending(path: folder.lastPathComponent + ".lock")
                guard let lock = try? FolderLock(lockFile) else {
                    delay = .seconds(3)
                    continue
                }
                defer { lock.release() }
                // Retry the same ID and bytes after a partial upload. Both PUTs are idempotent.
                for thumbnail in [false, true] {
                    guard try uploadsEnabled() else { throw CancellationError() }
                    guard Files.isDirectory(folder) else { continue entries }
                    let request: LibraryRequest
                    do {
                        request = try .upload(from: folder, thumbnail: thumbnail)
                    } catch {
                        // A damaged local entry should not strand later captures.
                        fileError = error.localizedDescription
                        continue entries
                    }
                    _ = try await send(request)
                }
                try removeSent(folder)
            }
            uploadError = fileError
            if fileError != nil { delay = .seconds(15) }
        } catch is CancellationError {
            uploadError = nil
        } catch {
            uploadError = error.localizedDescription
            delay = .seconds(15)
        }
    }

    private func removeSent(_ folder: URL) throws {
        let sent = queue.appending(path: ".sent-" + folder.lastPathComponent)
        do {
            try FileManager.default.moveItem(at: folder, to: sent)
            try FileManager.default.removeItem(at: sent)
        } catch {
            throw FreezeCutError(L("The screenshot was uploaded, but its local queue entry could not be removed."))
        }
    }
}
