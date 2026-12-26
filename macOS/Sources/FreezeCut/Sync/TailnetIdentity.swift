import Darwin
import Foundation
import os

/// A VPN can use the same address range as Tailscale. Check the network map as well as the kernel route.
struct TailnetIdentity: Sendable {
    let local: Set<String>
    let peers: Set<String>
    private let expires = ContinuousClock.now + .seconds(15)
    private static let cache = OSAllocatedUnfairLock<TailnetIdentity?>(initialState: nil)
    private static let refreshLock = NSLock()

    init?(json: Data) {
        struct Status: Decodable {
            struct Node: Decodable {
                let TailscaleIPs: [String]?
                let InNetworkMap: Bool?
                let Expired: Bool?
            }
            let BackendState: String
            let TUN: Bool
            let Peer: [String: Node]?
            let localNode: Node
            enum CodingKeys: String, CodingKey { case BackendState, TUN, Peer, localNode = "Self" }
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: json),
              status.BackendState == "Running", status.TUN, status.localNode.Expired != true else { return nil }
        local = Set((status.localNode.TailscaleIPs ?? []).filter(Tailscale.isValid))
        guard !local.isEmpty else { return nil }
        var allowed = Set<String>()
        for (_, peer) in status.Peer ?? [:] where peer.InNetworkMap == true && peer.Expired != true {
            allowed.formUnion((peer.TailscaleIPs ?? []).filter(Tailscale.isValid))
        }
        peers = allowed
    }

    func allows(local address: String, peer: String) -> Bool {
        ContinuousClock.now < expires && local.contains(address) && (peers.contains(peer) || local.contains(peer))
    }

    /// The listener never waits for a new network map while deciding whether to accept a connection.
    static var cached: Self? {
        cache.withLock { value in
            guard let value, ContinuousClock.now < value.expires else { return nil }
            return value
        }
    }

    /// Called off the main actor by the status check or an outgoing connection.
    static func refresh() -> Self? {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        // The listener checks every ten seconds. Keep enough validity for its next check.
        if let status = cached, status.expires > ContinuousClock.now + .seconds(12) { return status }
        let current = readStatus().flatMap(Self.init(json:))
        cache.withLock { $0 = current }
        return current
    }

    private static func readStatus() -> Data? {
        let paths = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
                     "/usr/local/bin/tailscale"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let command = Process()
        command.executableURL = URL(filePath: path)
        command.arguments = ["status", "--json"]
        var environment = ProcessInfo.processInfo.environment
        environment["TAILSCALE_BE_CLI"] = "1"
        command.environment = environment
        let output = Pipe()
        command.standardOutput = output
        command.standardInput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        do { try command.run() } catch { return nil }
        defer {
            if command.isRunning { kill(command.processIdentifier, SIGKILL) }
            command.waitUntilExit()
        }
        let deadline = ContinuousClock.now + .seconds(5)
        let handle = output.fileHandleForReading
        var item = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var data = Data()
        while ContinuousClock.now < deadline {
            let ready = poll(&item, 1, 100)
            if ready == 0 { continue }
            guard ready > 0 else { return nil }
            let chunk = handle.availableData
            if chunk.isEmpty {
                while command.isRunning && ContinuousClock.now < deadline { usleep(10_000) }
                guard !command.isRunning, command.terminationStatus == 0 else { return nil }
                return data
            }
            guard data.count + chunk.count <= 4 * 1024 * 1024 else { return nil }
            data.append(chunk)
        }
        return nil
    }
}
