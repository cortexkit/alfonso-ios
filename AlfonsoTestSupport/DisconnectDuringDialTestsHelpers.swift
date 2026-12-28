import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum DisconnectDuringDialTestsHelpers {
    /// A real transport client that is never connected. Construction is local only:
    /// in-memory keys and state, and a candidate nothing dials.
    static func makeSession() throws -> SubcFedClient {
        let profile = try FedPeerProfile(
            peerIdentity: "test-peer",
            responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human,
            isVerified: true,
            candidates: [.lanDirect(try FedLANDirectCandidate(
                candidateID: "lan-test", host: "127.0.0.1", port: 9))])
        return SubcFedClient(
            profile: profile,
            keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(),
            observedNetwork: { FedObservedNetworkSnapshot() })
    }
}
