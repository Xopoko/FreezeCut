import Foundation
import Testing
@testable import FreezeCut

@Test func sharingRequiresCurrentMembershipAndTunnelMode() throws {
    let status = """
        {"BackendState":"Running","TUN":true,"Self":{"TailscaleIPs":["100.70.0.1"]},
         "Peer":{"a":{"InNetworkMap":true,"TailscaleIPs":["100.70.0.2"]},
                 "b":{"InNetworkMap":true,"Expired":true,"TailscaleIPs":["100.70.0.3"]},
                 "c":{"InNetworkMap":false,"TailscaleIPs":["100.70.0.4"]}}}
        """
    let identity = try #require(TailnetIdentity(json: Data(status.utf8)))
    #expect(identity.allows(local: "100.70.0.1", peer: "100.70.0.2"))
    #expect(!identity.allows(local: "100.70.0.5", peer: "100.70.0.2"))
    for peer in ["100.70.0.3", "100.70.0.4", "100.70.0.5"] {
        #expect(!identity.allows(local: "100.70.0.1", peer: peer))
    }
    let stopped = status.replacingOccurrences(of: "Running", with: "Stopped")
    let userspace = status.replacingOccurrences(of: "\"TUN\":true", with: "\"TUN\":false")
    #expect(TailnetIdentity(json: Data(stopped.utf8)) == nil)
    #expect(TailnetIdentity(json: Data(userspace.utf8)) == nil)
}
