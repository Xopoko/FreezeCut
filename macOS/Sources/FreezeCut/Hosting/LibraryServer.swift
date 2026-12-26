import Foundation
import Observation
import os

/// Runs the library on this computer: always on loopback, and on the Tailscale address when shared.
@MainActor @Observable
final class LibraryServer {
    private(set) var port: Int?
    private(set) var shareAddress: String?
    /// Why a library with sharing turned on is not reachable from other devices.
    private(set) var shareError: String?

    @ObservationIgnored private var settings = HostedSettings()
    @ObservationIgnored private var host: LibraryHost?
    @ObservationIgnored private var sharing: Task<Void, Never>?

    init() {}

    /// Applies the settings. Changing only `share` keeps local connections open.
    /// Port 0 selects a free port, available from `port`.
    func start(_ settings: HostedSettings) throws {
        var unshared = settings
        unshared.share = self.settings.share
        if host == nil || unshared != self.settings {
            stop()
            guard settings.enabled else { return }
            host = try LibraryHost(settings)
            port = host.map { Int($0.port) }
        }
        self.settings = settings
        sharing?.cancel()
        sharing = nil
        guard settings.share else { return updateSharing(nil) }
        // Tailscale can connect, disconnect or change its address at any time.
        sharing = Task { [weak self] in
            while !Task.isCancelled {
                let address = await Task.detached(priority: .utility) { Tailscale.localAddress() }.value
                guard !Task.isCancelled else { return }
                self?.updateSharing(address)
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Returns after connections are closed and the library folder is released.
    func stop() {
        sharing?.cancel()
        sharing = nil
        host?.stop()
        host = nil
        settings = HostedSettings()
        (port, shareAddress, shareError) = (nil, nil, nil)
    }

    private func updateSharing(_ address: String?) {
        var message: String?
        do { try host?.share(on: address) } catch { message = error.localizedDescription }
        if settings.share && address == nil { message = L("Connect Tailscale on this computer to share the library.") }
        if shareAddress != host?.shareAddress { shareAddress = host?.shareAddress }
        if shareError != message { shareError = message }
    }
}

/// The listeners and connections of one running library.
final class LibraryHost: Sendable {
    private struct State {
        var share: SocketListener?
        var connections: [Int32: Bool] = [:]
        var stopped = false
    }

    private static let maxConnections = 8

    private let store: LibraryStore
    private let token: String
    private let local: SocketListener
    private let state: OSAllocatedUnfairLock<State>
    private let workers = DispatchGroup()

    var port: UInt16 { local.address.port }
    var shareAddress: String? { state.withLock { $0.share?.address.host } }

    init(_ settings: HostedSettings) throws {
        guard LibraryRules.isToken(settings.token) else {
            throw FreezeCutError(L("The library access token is invalid."))
        }
        guard let port = UInt16(exactly: settings.port), let loopback = SocketAddress("127.0.0.1", port: port) else {
            throw FreezeCutError(L("Port must be between 1 and 65535."))
        }
        let store = try LibraryStore(settings.directory)
        let state = OSAllocatedUnfairLock(initialState: State())
        do {
            local = try SocketListener(loopback) { [token = settings.token, workers] fd in
                Self.accept(fd, shared: false, store: store, token: token, state: state, workers: workers)
            }
        } catch {
            throw FreezeCutError(L("Could not start the library. %1", error.localizedDescription))
        }
        (self.store, self.token, self.state) = (store, settings.token, state)
    }

    /// Nil turns sharing off and closes the connections from other devices.
    func share(on address: String?) throws {
        guard address != shareAddress else { return }
        state.withLock { state in
            defer { state.share = nil }
            return state.share
        }?.stop()
        closeConnections(sharedOnly: true)
        guard let address else { return }
        guard Tailscale.isValid(address), TailnetIdentity.cached?.local.contains(address) == true,
              TailnetInterface.index(of: address) != nil,
              let endpoint = SocketAddress(address, port: port) else {
            throw FreezeCutError(L("Connect Tailscale on this computer to share the library."))
        }
        do {
            let listener = try SocketListener(endpoint) { [store, token, state, workers] fd in
                Self.accept(fd, shared: true, store: store, token: token, state: state, workers: workers)
            }
            state.withLock { $0.share = listener }
        } catch {
            throw FreezeCutError(L("Could not share the library on Tailscale. %1", error.localizedDescription))
        }
    }

    /// Returns when no connection can change the library anymore.
    func stop() {
        state.withLock { $0.stopped = true }
        local.stop()
        state.withLock { $0.share }?.stop()
        closeConnections(sharedOnly: false)
        workers.wait()
        store.unlock()
    }

    deinit { stop() }

    private func closeConnections(sharedOnly: Bool) {
        // A worker removes its socket from this list before closing it, so every descriptor here is still open.
        state.withLock { state in
            for (fd, shared) in state.connections where shared || !sharedOnly { shutdown(fd, SHUT_RDWR) }
        }
    }

    private static let queue = DispatchQueue(label: "FreezeCut.library", qos: .userInitiated, attributes: .concurrent)

    private static func accept(_ fd: Int32, shared: Bool, store: LibraryStore, token: String,
                               state: OSAllocatedUnfairLock<State>, workers: DispatchGroup) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let admitted = fcntl(fd, F_SETFL, O_NONBLOCK) == 0 && state.withLock { state in
            guard !state.stopped, state.connections.count < maxConnections else { return false }
            state.connections[fd] = shared
            return true
        }
        guard admitted else {
            close(fd)
            return
        }
        queue.async(group: workers) {
            defer {
                _ = state.withLock { $0.connections.removeValue(forKey: fd) }
                close(fd)
            }
            guard shared ? TailnetInterface.allows(fd)
                         : SocketAddress(of: fd, getpeername)?.host.hasPrefix("127.") == true else { return }
            var connection = HostedConnection(fd, store: store, token: token)
            try? connection.run()
        }
    }
}
