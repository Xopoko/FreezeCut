import Darwin
import Foundation

enum Tailscale {
    // Connection codes and storage keys use the canonical spelling of an unscoped IP.
    static func isValid(_ address: String) -> Bool {
        guard address.wholeMatch(of: /[0-9a-f:.]{1,45}/) != nil,
              let ip = SocketAddress(address, port: 0), ip.host == address else { return false }
        if ip.family == AF_INET6 { return address.hasPrefix("fd7a:115c:a1e0:") }
        var ipv4 = in_addr()
        return inet_pton(AF_INET, address, &ipv4) == 1
            && ipv4.s_addr.bigEndian & 0xffc0_0000 == 0x6440_0000 // 100.64.0.0/10
    }

    static func localAddress() -> String? {
        guard let status = TailnetIdentity.refresh() else { return nil }
        return status.local.filter { TailnetInterface.index(of: $0) != nil }.min()
    }

    static func bind(_ fd: Int32, toRouteFor peer: SocketAddress) throws {
        // Never let an overlapping route on a different network carry a bearer token.
        guard isValid(peer.host), let local = TailnetInterface.source(for: peer.host), isValid(local),
              TailnetIdentity.refresh()?.allows(local: local, peer: peer.host) == true,
              let source = SocketAddress(local, port: 0), TailnetInterface.pin(fd, to: source),
              source.withPointer({ Darwin.bind(fd, $0, $1) }) == 0 else {
            throw FreezeCutError(L("The library computer is not reachable in Tailscale. Check that both devices are connected to the same Tailscale network."))
        }
    }
}
