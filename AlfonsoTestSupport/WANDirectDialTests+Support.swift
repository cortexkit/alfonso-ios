import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

extension RdvCandidate {
    static func publicRow(
        _ address: String,
        provenance: RdvCandidateProvenance = .selfReported
    ) -> RdvCandidate {
        RdvCandidate(
            kind: .publicAddress, provenance: provenance, addr: address,
            generation: "1", observedAtMs: "1700000000000", expiresAtMs: "1700000600000")
    }

    static func relayMarker() -> RdvCandidate {
        RdvCandidate(
            kind: .relay, provenance: .selfReported, addr: nil,
            generation: "1", observedAtMs: "1700000000000", expiresAtMs: "1700000600000")
    }
}

/// Every network action the dial code took, accumulated across all the dials
/// one test makes: probe races, relay grants minted, local-network browses,
/// and the candidates handed to the transport on each dial.
final class WANDialRecorder: Sendable {
    private let state = LockedValue<(races: [[String]], reads: Int, mints: Int, browses: Int,
                              candidates: [[String]], publicHosts: [[String]])>(([], 0, 0, 0, [], []))

    var races: [[String]] { state.withLock { $0.races } }
    var reads: Int { state.withLock { $0.reads } }
    var mints: Int { state.withLock { $0.mints } }
    var browses: Int { state.withLock { $0.browses } }
    var dialledCandidates: [[String]] { state.withLock { $0.candidates } }
    /// The hosts of the public-direct candidates in each dial.
    var dialledPublicHosts: [[String]] { state.withLock { $0.publicHosts } }

    func recordRace(_ addresses: [String]) { state.withLock { $0.races.append(addresses) } }
    func recordRead() { state.withLock { $0.reads += 1 } }
    func recordMint() { state.withLock { $0.mints += 1 } }
    func recordBrowse() { state.withLock { $0.browses += 1 } }

    func recordDial(_ profile: FedPeerProfile) {
        let ids = profile.candidates.map(\.candidateID)
        let hosts = profile.candidates.compactMap { candidate -> String? in
            if case let .publicDirect(direct) = candidate { return direct.host }
            return nil
        }
        state.withLock {
            $0.candidates.append(ids)
            $0.publicHosts.append(hosts)
        }
    }
}

/// The network path identity the harness reports to the dial code, which keys
/// what a dial remembers about a network. Tests change it to simulate moving
/// to another network.
final class PathIdentityBox: Sendable {
    private let value = LockedValue("path-A")
    var current: String { value.withLock { $0 } }
    func set(_ identity: String) { value.withLock { $0 = identity } }
}

/// A client away from home: no learned address, a scripted mirror, probe,
/// grant and transport.
struct WANDialHarness {
    enum RelayFailure: CaseIterable {
        case mint, dataPlane
    }

    struct ScriptedFailure: Error {}

    static let macKey = String(repeating: "ab", count: 32)
    static let pipeID = String(repeating: "p", count: 26)
    static let relayCandidateID = "relay-\(pipeID)"

    /// What the transport reports when the public address refused the
    /// connection: every candidate tried, all failed.
    static let refused = FedFailure.allCandidatesFailed([CandidateFailure(
        candidateID: "wan-direct-0", stage: .carrierConnect, reason: .transport(.connectionRefused))])

    let pacer: HandshakePacer
    let recorder: WANDialRecorder
    let path: PathIdentityBox
    let client: FedManagementClient

    init(
        rows: [RdvCandidate],
        answering: Set<String>,
        wanConnectFailure: (any Error)? = nil,
        observed: FedObservedNetworkSnapshot = FedObservedNetworkSnapshot(subnets: []),
        computerKey: String = WANDialHarness.macKey,
        controlOpenFails: Bool = false,
        relayFailure: RelayFailure? = nil,
        now: Date? = nil
    ) throws {
        let clock = ManualClock()
        let pacer = HandshakePacer(now: { clock.now })
        let recorder = WANDialRecorder()
        let path = PathIdentityBox()
        let relay = try Self.relayCandidate()

        let computer = PairedComputer(peerPublicKeyHex: computerKey, name: "home-mac")
        let session = try DisconnectDuringDialTestsHelpers.makeSession()

        self.pacer = pacer
        self.recorder = recorder
        self.path = path
        self.client = try FedManagementClient(
            computer: computer, account: FedSettings(),
            handshakePacer: pacer,
            dialSeams: FedManagementClient.DialSeams(
                learnedAddresses: { [] },
                observedNetwork: { observed },
                firstToAnswer: { addresses in
                    let keys = addresses.map(PeerAddressSelection.endpointKey)
                    recorder.recordRace(keys)
                    return addresses.first { answering.contains(PeerAddressSelection.endpointKey($0)) }
                },
                connect: { profile, _ in
                    recorder.recordDial(profile)
                    let dialsWAN = profile.candidates.contains {
                        $0.candidateID.hasPrefix(FedManagementClient.wanCandidatePrefix)
                    }
                    if dialsWAN, let wanConnectFailure { throw wanConnectFailure }
                    if relayFailure == .dataPlane && profile.candidates.contains(where: { $0.candidateClass == .relay }) {
                        throw ScriptedFailure()
                    }
                    return session
                },
                browseLocalNetwork: { _ in
                    recorder.recordBrowse()
                    return []
                },
                pathIdentity: { path.current },
                mirrorCandidates: {
                    recorder.recordRead()
                    if controlOpenFails { throw ScriptedFailure() }
                    return rows
                },
                mintRelayGrant: {
                    recorder.recordMint()
                    if relayFailure == .mint { throw ScriptedFailure() }
                    return relay
                },
                provenPublicAddressNow: { now ?? Date() }))
    }

    /// A relay candidate the transport would accept, built locally.
    static func relayCandidate(pipeID: String = WANDialHarness.pipeID) throws -> FedRelayCandidate {
        try FedRelayCandidate(
            candidateID: relayCandidateID,
            relayURL: try #require(URL(string: "wss://relay.example.com")),
            pipeToken: Data(pipeTokenWireText(pipeID: pipeID).utf8),
            accountID: "acct",
            pipeID: pipeID,
            side: .a,
            tokenVersion: 1,
            accountSigningPublicKey: Data(repeating: 0x33, count: 32),
            accountKeyID: "key-1")
    }

    /// The pipe token's wire layout, which the candidate checks on construction.
    private static func pipeTokenWireText(pipeID: String) -> String {
        func bigEndian(_ value: UInt64) -> Data {
            withUnsafeBytes(of: value.bigEndian) { Data($0) }
        }
        var body = Data()
        body.append(0x01)
        body.append(Data(pipeID.utf8))
        body.append(0x00)
        body.append(Data(repeating: 0x44, count: 32))
        body.append(bigEndian(1))
        body.append(bigEndian(1_700_000_060_000))
        body.append(Data(repeating: 0x22, count: 16))
        body.append(Data(repeating: 0x00, count: 32))
        return body.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
