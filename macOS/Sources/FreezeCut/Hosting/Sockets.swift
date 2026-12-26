import Darwin
import Foundation

struct SocketError: LocalizedError {
    let code: Int32
    init(_ code: Int32 = errno) { self.code = code }
    var errorDescription: String? { String(cString: strerror(code)) }
}

/// A numeric IPv4 or IPv6 endpoint.
struct SocketAddress {
    private var storage = sockaddr_storage()
    private var length = socklen_t(MemoryLayout<sockaddr_storage>.size)

    init?(_ host: String, port: UInt16) {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let result else { return nil }
        defer { freeaddrinfo(result) }
        length = result.pointee.ai_addrlen
        withUnsafeMutableBytes(of: &storage) {
            $0.copyMemory(from: UnsafeRawBufferPointer(start: result.pointee.ai_addr, count: Int(length)))
        }
    }

    init?(_ address: UnsafePointer<sockaddr>) {
        length = socklen_t(address.pointee.sa_len)
        guard length > 0, length <= MemoryLayout<sockaddr_storage>.size else { return nil }
        let bytes = UnsafeRawBufferPointer(start: address, count: Int(length))
        withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: bytes) }
    }

    /// Reads an endpoint with `getsockname` or `getpeername`.
    init?(of fd: Int32, _ read: (Int32, UnsafeMutablePointer<sockaddr>?, UnsafeMutablePointer<socklen_t>?) -> Int32) {
        var size = length
        let status = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { read(fd, $0, &size) }
        }
        guard status == 0 else { return nil }
        length = size
    }

    var family: Int32 { Int32(storage.ss_family) }
    var port: UInt16 { UInt16(bigEndian: withUnsafeBytes(of: storage) { $0.load(fromByteOffset: 2, as: UInt16.self) }) }

    var host: String {
        var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withPointer { getnameinfo($0, $1, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) }
        return status == 0 ? text.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : ""
    }

    func withPointer<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
        }
    }
}

/// Keeps shared connections on the Tailscale interface of this computer.
enum TailnetInterface {
    /// The only active tunnel that owns the address. Another adapter may use the same address range.
    static func index(of host: String) -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        let names = Set(sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { entry -> String? in
            guard let entry = entry?.pointee, entry.ifa_flags & UInt32(IFF_UP) != 0, let address = entry.ifa_addr,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)),
                  SocketAddress(address)?.host == host else { return nil }
            return String(cString: entry.ifa_name)
        })
        guard names.count == 1, let name = names.first, name.hasPrefix("utun") else { return nil }
        let index = if_nametoindex(name)
        return index > 0 ? index : nil
    }

    static func pin(_ fd: Int32, to address: SocketAddress) -> Bool {
        guard var index = index(of: address.host) else { return false }
        let v6 = address.family == AF_INET6
        return setsockopt(fd, v6 ? IPPROTO_IPV6 : IPPROTO_IP, v6 ? IPV6_BOUND_IF : IP_BOUND_IF,
                          &index, socklen_t(MemoryLayout<UInt32>.size)) == 0
    }

    /// The local address this computer uses to reach a peer. Connecting a UDP socket sends nothing.
    static func source(for peer: String) -> String? {
        guard let address = SocketAddress(peer, port: 9) else { return nil }
        let fd = socket(address.family, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard address.withPointer({ connect(fd, $0, $1) }) == 0 else { return nil }
        return SocketAddress(of: fd, getsockname)?.host
    }

    static func allows(_ fd: Int32) -> Bool {
        guard let local = SocketAddress(of: fd, getsockname), let peer = SocketAddress(of: fd, getpeername),
              Tailscale.isValid(local.host), Tailscale.isValid(peer.host),
              TailnetIdentity.cached?.allows(local: local.host, peer: peer.host) == true,
              source(for: peer.host) == local.host else { return false }
        return pin(fd, to: local)
    }
}

/// Accepts connections on one address until it is closed.
final class SocketListener: Sendable {
    let address: SocketAddress
    private let source: any DispatchSourceRead
    private let closed = DispatchGroup()

    init(_ requested: SocketAddress, accept handle: @escaping @Sendable (Int32) -> Void) throws {
        let fd = socket(requested.family, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError() }
        var one: Int32 = 1
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              requested.withPointer({ bind(fd, $0, $1) }) == 0, listen(fd, 32) == 0,
              let bound = SocketAddress(of: fd, getsockname) else {
            let error = SocketError()
            close(fd)
            throw error
        }
        address = bound
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "FreezeCut.library.accept"))
        closed.enter()
        source.setEventHandler {
            while true {
                let client = accept(fd, nil, nil)
                if client >= 0 { handle(client); continue }
                if errno == EINTR || errno == ECONNABORTED { continue }
                // Out of file descriptors: the pending connection would wake this handler at once.
                if errno != EAGAIN { usleep(100_000) }
                return
            }
        }
        source.setCancelHandler { [closed] in
            close(fd)
            closed.leave()
        }
        source.activate()
    }

    /// Returns after the port is free.
    func stop() {
        source.cancel()
        closed.wait()
    }
}

/// Blocking reads and writes on a nonblocking socket, limited by a deadline.
struct SocketStream {
    struct Closed: Error {}

    let fd: Int32
    private var deadline = ContinuousClock.now

    init(_ fd: Int32) { self.fd = fd }

    mutating func limit(_ duration: Duration) { deadline = .now + duration }

    private func wait(for events: Int32) throws {
        while true {
            let left = (deadline - .now) / .milliseconds(1)
            guard left > 0 else { throw Closed() }
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            let ready = poll(&item, 1, Int32(left.rounded(.up)))
            if ready > 0 { return }
            if ready < 0 && errno != EINTR { throw Closed() }
        }
    }

    /// Returns no bytes at the end of the stream.
    func read(upTo count: Int) throws -> [UInt8] {
        while true {
            try wait(for: POLLIN)
            var received = 0
            let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, size in
                received = recv(fd, buffer.baseAddress, count, 0)
                size = max(0, received)
            }
            if received >= 0 { return bytes }
            guard errno == EAGAIN || errno == EINTR else { throw Closed() }
        }
    }

    var hasUnreadBytes: Bool {
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK) > 0
    }

    func write(_ bytes: some ContiguousBytes) throws {
        try bytes.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                try wait(for: POLLOUT)
                let count = send(fd, buffer.baseAddress! + sent, buffer.count - sent, 0)
                if count >= 0 { sent += count } else if errno != EAGAIN && errno != EINTR { throw Closed() }
            }
        }
    }
}
