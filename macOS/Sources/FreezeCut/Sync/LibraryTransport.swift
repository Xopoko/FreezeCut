import Darwin
import Foundation
import os

/// A single direct HTTP exchange. Socket waits run outside Swift's cooperative pool.
final class LibraryTransport: Sendable {
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        return queue
    }()

    private struct State {
        var socket: Int32 = -1
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let settings: LibrarySettings

    init(_ settings: LibrarySettings) {
        self.settings = settings
    }

    func cancel() {
        state.withLock {
            $0.cancelled = true
            if $0.socket >= 0 { shutdown($0.socket, SHUT_RDWR) }
        }
    }

    func send(_ request: LibraryRequest, beforeSend: @escaping @Sendable () throws -> Void) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.workers.addOperation { [self] in
                    let result = Result { try exchange(request, beforeSend: beforeSend) }
                    if state.withLock({ $0.cancelled }) {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(with: result)
                    }
                }
            }
        } onCancel: { cancel() }
    }

    private func exchange(_ request: LibraryRequest, beforeSend: () throws -> Void) throws -> Data {
        try checkCancellation()
        return try withConnection { fd in
            try beforeSend()
            // Revalidate the connected destination and route immediately before sending credentials.
            if settings.transport == .tailscale {
                guard let peer = SocketAddress(of: fd, getpeername), peer.host == settings.address,
                      Int(peer.port) == settings.port, TailnetInterface.allows(fd) else { throw failure }
            }
            try checkCancellation()
            var stream = SocketStream(fd)
            do {
                stream.limit(.seconds(60))
                try stream.write(request.head(for: settings))
                if let body = request.body { try stream.write(body) }
                let deadline = ContinuousClock.now + .seconds(60)
                return try request.response {
                    stream.limit(min(.seconds(12), deadline - .now))
                    let bytes = try stream.read(upTo: 64 * 1024)
                    guard !bytes.isEmpty else { throw failure }
                    return Data(bytes)
                }
            } catch is SocketStream.Closed {
                if settings.transport == .ssh {
                    throw FreezeCutError(L("The SSH connection to the library timed out."))
                }
                throw failure
            }
        }
    }

    private func checkCancellation() throws {
        if state.withLock({ $0.cancelled }) { throw CancellationError() }
    }

    private var failure: FreezeCutError {
        if settings.transport == .ssh {
            return FreezeCutError(L("Could not connect to the library using the configured SSH host."))
        }
        return FreezeCutError(L("Could not reach the shared library. Check that the library server is running and reachable."))
    }

    private func withConnection(_ exchange: (Int32) throws -> Data) throws -> Data {
        if settings.transport == .ssh {
            #if APP_STORE
            throw FreezeCutError(L("SSH libraries require the direct download of FreezeCut."))
            #else
            return try withTunnel(exchange)
            #endif
        }

        let host = settings.transport == .local ? "127.0.0.1" : settings.address
        guard let port = UInt16(exactly: settings.port), let peer = SocketAddress(host, port: port) else {
            throw failure
        }
        let fd = socket(peer.family, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure }
        defer { close(fd) }
        try prepare(fd)
        defer { state.withLock { $0.socket = -1 } }
        if settings.transport == .tailscale { try Tailscale.bind(fd, toRouteFor: peer) }
        try checkCancellation()
        if peer.withPointer({ connect(fd, $0, $1) }) != 0 {
            guard errno == EINPROGRESS else { throw failure }
            var item = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&item, 1, 8_000) > 0 else { throw failure }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout.size(ofValue: error))
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else { throw failure }
        }
        return try exchange(fd)
    }

    #if !APP_STORE
    // OpenSSH's stdio forwarding needs neither a local listening port nor a remote shell.
    private func withTunnel(_ exchange: (Int32) throws -> Data) throws -> Data {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw failure }
        let fd = pair[0]
        defer { close(fd) }
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        try prepare(fd)
        defer { state.withLock { $0.socket = -1 } }

        let ssh = Process()
        ssh.executableURL = URL(filePath: "/usr/bin/ssh")
        ssh.arguments = [
            "-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oExitOnForwardFailure=yes",
            "-oConnectTimeout=5", "-oServerAliveInterval=15", "-oServerAliveCountMax=2",
            "-oControlPath=none", "-oClearAllForwardings=yes", "-oPermitLocalCommand=no", "-oForkAfterAuthentication=no",
            "-W", "127.0.0.1:\(settings.port)", "--", settings.sshHost
        ]
        ssh.standardInput = child
        ssh.standardOutput = child
        ssh.standardError = FileHandle.nullDevice
        try checkCancellation()
        do { try ssh.run() } catch { throw FreezeCutError(L("Could not start OpenSSH for the library.")) }
        defer {
            if ssh.isRunning { ssh.terminate() }
            ssh.waitUntilExit()
        }
        try child.close()
        return try exchange(fd)
    }
    #endif

    private func prepare(_ fd: Int32) throws {
        var one: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0
        else { throw failure }
        state.withLock { $0.socket = fd }
    }
}
