import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

/// Dialling the computer's public address directly, before the relay.
///
/// Drives the real dial ladder with every network-touching part scripted: the
/// mirror rows, the TCP probe, the grant exchange and the transport connect.
/// What runs for real is every decision in between: which rows are probed, what
/// the transport is handed, whether a grant is minted, and what the handshake
/// budget is charged.
struct WANDirectDialTests {
    static let publicV4 = "93.184.215.14:7841"
    static let publicV4Host = "93.184.215.14"
    static let publicV6 = "[2606:2800:21f::7]:7841"
    static let publicV6Host = "2606:2800:21f::7"

    /// The main rule: a public address that answers its probe is the only
    /// candidate handed to the transport, and no relay grant is minted. A grant
    /// would make the computer wait at the relay for up to a minute for a connection
    /// that never comes.
    @Test func aPublicAddressThatAnswersIsTheOnlyCandidateAndMintsNoGrant() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4), .relayMarker()],
            answering: [Self.publicV4])

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledCandidates == [["wan-direct-0"]])
        #expect(harness.recorder.dialledPublicHosts == [[Self.publicV4Host]],
                "the address did not reach the transport as a public-direct candidate")
        #expect(harness.recorder.mints == 0, "a grant was minted although the public address answered")
        #expect(harness.recorder.races == [[Self.publicV4]])
        #expect(harness.pacer.remaining(macKey: WANDialHarness.macKey) == 11,
                "the WAN handshake should cost exactly one token")
        #expect(await harness.client.connectedVia == .wanDirect)
        #expect(await harness.client.connectedAddress == Self.publicV4)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("public probe \(Self.publicV4): answered in "), "\(report)")
        #expect(report.contains("connected direct over WAN"), "\(report)")
    }

    /// A bracketed IPv6 row is parsed and dialled the same way.
    @Test func aPublicIPv6AddressIsDialledTheSameWay() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV6), .relayMarker()],
            answering: [Self.publicV6])

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledPublicHosts == [[Self.publicV6Host]])
        #expect(harness.recorder.mints == 0)
        #expect(await harness.client.connectedAddress == Self.publicV6)
    }

    /// A dead public address costs one bounded probe and nothing else: the
    /// relay rung is built and dialled exactly as before.
    @Test func aPublicAddressThatDoesNotAnswerLeavesTheRelayPathAsItWas() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4), .relayMarker()],
            answering: [])

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races == [[Self.publicV4]])
        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        #expect(harness.pacer.remaining(macKey: WANDialHarness.macKey) == 12,
                "the relay rung was charged, or the unanswered address was")
        #expect(await harness.client.connectedVia == .relay)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("public probe \(Self.publicV4): no answer within 1000 ms"), "\(report)")
    }

    /// For a computer behind NAT the observed address is the router's WAN side with
    /// no forward to the computer, so it must never cost a probe or a handshake.
    @Test func anObservedPublicRowIsNeverProbedOrDialled() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4, provenance: .observed), .relayMarker()],
            answering: [Self.publicV4])

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races.isEmpty, "an observed row was probed")
        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
    }

    /// A computer behind carrier-grade NAT can self-report its 100.64.0.0/10 carrier
    /// address as public. The transport refuses carrier-grade NAT addresses as
    /// public candidates, so this one is neither probed nor handed over, and the
    /// trace names the transport's reason.
    @Test func aPublicRowTheTransportRefusesIsNeverProbed() async throws {
        let carrierNAT = "100.72.14.9:7841"
        let harness = try WANDialHarness(
            rows: [.publicRow(carrierNAT), .relayMarker()],
            answering: [carrierNAT])

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races.isEmpty, "an address the transport refuses was probed")
        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains(
            "public probe \(carrierNAT): skipped, transport refuses it (addressClassNotAllowed)"), "\(report)")
    }

    /// SubcFed stops trying a public candidate that timed out earlier until the
    /// phone's local-network addresses change. Cellular has no local-network
    /// addresses, so moving between cellular networks never clears it, and the
    /// transport can refuse the dial with nothing tried even though the probe
    /// just answered. The same dial goes on through the relay instead of failing.
    @Test func aRefusedPublicOnlyDialFallsBackToTheRelayInTheSameDial() async throws {
        let suppressed = FedFailure.noEligibleCandidates([CandidateFailure(
            candidateID: "wan-direct-0", stage: .carrierConnect, reason: .timedOut(.carrierConnect))])
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4), .relayMarker()],
            answering: [Self.publicV4],
            wanConnectFailure: suppressed)

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledCandidates
            == [["wan-direct-0"], [WANDialHarness.relayCandidateID]])
        #expect(harness.recorder.mints == 1)
        #expect(await harness.client.connectedVia == .relay)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("falling back to the relay in this dial"), "\(report)")
    }

    /// An open port is not the computer. A failed handshake falls back to the relay
    /// in the same dial, and later dials on the same path skip the address.
    @Test func aFailedWANHandshakeSendsTheNextDialOnThatPathToTheRelay() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4), .relayMarker()],
            answering: [Self.publicV4],
            wanConnectFailure: WANDialHarness.refused)

        _ = try await harness.client.ensureClientForTesting()
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledCandidates == [
            ["wan-direct-0"], [WANDialHarness.relayCandidateID], [WANDialHarness.relayCandidateID],
        ])
        #expect(harness.recorder.races.count == 1, "the failed address was probed again on the same path")
        #expect(harness.recorder.mints == 2)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("its handshake failed on this network"), "\(report)")
    }

    /// The memory belongs to the path: on another network the address is
    /// probed and dialled again.
    @Test func aPathChangeForgetsAFailedWANHandshake() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4), .relayMarker()],
            answering: [Self.publicV4],
            wanConnectFailure: WANDialHarness.refused)

        _ = try await harness.client.ensureClientForTesting()
        harness.path.set("path-B")
        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.dialledCandidates == [
            ["wan-direct-0"], [WANDialHarness.relayCandidateID],
            ["wan-direct-0"], [WANDialHarness.relayCandidateID],
        ])
        #expect(harness.recorder.races.count == 2)
    }

    /// Dialling the public address is a Noise handshake against the computer's own
    /// listener, which allows this device a limited number of handshakes
    /// (`HandshakePacer` tracks them). With none left, the dial falls back to
    /// the relay, whose connection reaches the computer without using that listener.
    @Test func aPacedOutWANRungFallsBackToTheRelay() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.publicV4), .relayMarker()],
            answering: [Self.publicV4])
        for _ in 1...12 { _ = harness.pacer.admit(handshakes: 1, macKey: WANDialHarness.macKey) }

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.races == [[Self.publicV4]], "the free probe should still run")
        #expect(harness.recorder.mints == 1)
        #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        #expect(await harness.client.lastDialPaced == false)
    }

    @Test @MainActor func theTransportBarNamesADirectWANRoute() {
        #expect(AppEnvironment.liveTransportDescription(
            path: .wanDirect, connectedAddress: Self.publicV4, lanPathUnavailable: false)
            == "fed direct over the internet → \(Self.publicV4)")
        #expect(AppEnvironment.liveTransportDescription(
            path: .wanDirect, connectedAddress: nil, lanPathUnavailable: false)
            == "fed direct over the internet")
    }

    /// The route is named from the winning candidate's SubcFed class
    /// (LAN-direct, public-direct or relay), not from its ID.
    @Test func theWANRungIsNamedApartFromLANAndRelay() throws {
        let wan = FedPeerCandidate.publicDirect(try FedPublicDirectCandidate(
            candidateID: "wan-direct-0", host: Self.publicV4Host, port: 7841))
        let lan = FedPeerCandidate.lanDirect(try FedLANDirectCandidate(
            candidateID: "lan-learned-0", host: "192.168.50.23", port: 7841))
        let relay = FedPeerCandidate.relay(try WANDialHarness.relayCandidate())

        #expect(FedManagementClient.connectionPath(winner: "wan-direct-0", candidates: [wan]) == .wanDirect)
        #expect(FedManagementClient.connectionPath(winner: "lan-learned-0", candidates: [lan, relay]) == .lanDirect)
        #expect(FedManagementClient.connectionPath(
            winner: WANDialHarness.relayCandidateID, candidates: [lan, relay]) == .relay)
        #expect(FedManagementClient.connectionPath(winner: nil, candidates: [wan]) == .wanDirect)
        #expect(FedManagementClient.connectionPath(winner: nil, candidates: [lan, wan]) == nil)
        #expect(FedManagementClient.connectionPath(winner: "from-another-dial", candidates: [lan]) == nil)
        #expect(FedManagementClient.isLocalCandidateID("wan-direct-0") == false,
                "a WAN rung counted as local would report a lost LAN path")
    }

    @Test func aReconnectRequiresAFreshCandidateAndKeepsTheWinningRouteOnly() throws {
        let local = FedPeerCandidate.lanDirect(try FedLANDirectCandidate(
            candidateID: "local", host: "192.168.50.23", port: 7841))
        var path = FedManagementClient.ReconnectPath(candidates: [local], addresses: ["local": "192.168.50.23:7841"])
        #expect(path.observe(.ready(sessionID: "already-open")) == nil)
        _ = path.observe(.dialing(attemptID: "one", candidateID: "local", stage: .carrierConnect))
        _ = path.observe(.reconnectWaiting(deadlineNanoseconds: 1, lastFailure: .disconnected))
        #expect(path.observe(.ready(sessionID: "no-winner")) == nil)
        _ = path.observe(.dialing(attemptID: "two", candidateID: "local", stage: .carrierConnect))
        _ = path.observe(.dialing(attemptID: "two", candidateID: "unknown", stage: .carrierConnect))
        #expect(path.observe(.ready(sessionID: "unknown")) == nil)

        _ = path.observe(.dialing(attemptID: "three", candidateID: "local", stage: .carrierConnect))
        path.offerRelay("fallback")
        _ = path.observe(.dialing(attemptID: "three", candidateID: "fallback", stage: .carrierConnect))
        let replacement = path.observe(.ready(sessionID: "replacement"))
        let winner = try #require(replacement)
        #expect(winner.id == "replacement")
        #expect(winner.kind == .relay)
        #expect(winner.address == nil)
        #expect(winner.lostLocal)
        #expect(path.observe(.ready(sessionID: "next")) == nil)
    }

    /// A failed public-address handshake is remembered for a fixed lifetime
    /// only, so after a port forward is repaired the address is tried again.
    @Test func aFailedHandshakeIsForgottenAfterItsLifetime() {
        var failures = NetworkScopedHandshakeFailures()
        let start: UInt64 = 5_000_000_000_000
        failures.record(Self.publicV4, on: "path-A", nowNanos: start)

        let fresh = failures.hasRecentFailure(Self.publicV4, on: "path-A", nowNanos: start + 1)
        let expired = failures.hasRecentFailure(
            Self.publicV4, on: "path-A",
            nowNanos: start + NetworkScopedHandshakeFailures.lifetimeNanos)
        #expect(fresh)
        #expect(expired == false)
    }
}

/// The Bonjour browse for the computer is skipped when none of the phone's network
/// interfaces holds a subnet that could contain another host, since every
/// browse result is then thrown away by the subnet filter.
struct LocalDiscoverySkipTests {
    @Test func withNoLocalSubnetTheBrowseNeverRunsAndTheDialGoesOn() async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(WANDirectDialTests.publicV4), .relayMarker()],
            answering: [WANDirectDialTests.publicV4],
            observed: FedObservedNetworkSnapshot(subnets: []))

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.browses == 0, "the browse ran with no local subnet to keep a result")
        #expect(harness.recorder.races == [[WANDirectDialTests.publicV4]], "the dial did not go on to the WAN probe")
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("local discovery skipped: no local subnet"), "\(report)")
    }

    /// Tailscale-style overlays give their members 100.64.0.0/10 addresses, and
    /// Bonjour's multicast doesn't cross them, so a phone whose only subnet is
    /// such an overlay skips the browse too.
    @Test func withAMeshOnlySubnetTheBrowseNeverRuns() async throws {
        let harness = try WANDialHarness(
            rows: [.relayMarker()],
            answering: [],
            observed: try snapshot("100.64.0.0", prefixLength: 10))

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.browses == 0, "the browse ran on a mesh-only path")
        #expect(harness.recorder.mints == 1, "the dial did not go on to the relay")
    }

    @Test func withALANSubnetTheBrowseStillRuns() async throws {
        let harness = try WANDialHarness(
            rows: [.relayMarker()],
            answering: [],
            observed: try snapshot("192.168.50.0", prefixLength: 24))

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.browses == 1)
    }

    @Test func onlyASubnetThatCanHoldAnotherHostCounts() throws {
        #expect(FedManagementClient.localDiscoveryCouldFindPeer(
            observedNetwork: try snapshot("192.168.50.0", prefixLength: 24)))
        // Cellular reports the phone's own address as a /32, a subnet holding
        // that one address and no other host, so no browse can find a computer there.
        #expect(FedManagementClient.localDiscoveryCouldFindPeer(
            observedNetwork: try snapshot("10.12.34.56", prefixLength: 32)) == false)
        #expect(FedManagementClient.localDiscoveryCouldFindPeer(
            observedNetwork: try snapshot("100.101.102.103", prefixLength: 32)) == false)
        #expect(FedManagementClient.localDiscoveryCouldFindPeer(
            observedNetwork: FedObservedNetworkSnapshot(subnets: [])) == false)
    }

    private func snapshot(_ network: String, prefixLength: Int) throws -> FedObservedNetworkSnapshot {
        FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(
                ipv4: try #require(IPv4Address(network)), prefixLength: prefixLength),
        ])
    }
}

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
    private let state = Mutex<(races: [[String]], reads: Int, mints: Int, browses: Int,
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
    private let value = Mutex("path-A")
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
        let session = try DisconnectDuringDialTests.makeSession()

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

struct CellularDialBlackoutTests {
    @Test(arguments: WANDialHarness.RelayFailure.allCases)
    @MainActor func relayFailurePacesPollingButForegroundRechecksPublicWithoutMinting(
        _ failure: WANDialHarness.RelayFailure
    ) async throws {
        let publicAddress = WANDirectDialTests.publicV4
        let harness = try WANDialHarness(
            rows: [.publicRow(publicAddress)], answering: [], relayFailure: failure)

        await #expect(throws: ManagementCallError.self) { _ = try await harness.client.ensureClientForTesting() }
        let poll = Task { try? await harness.client.ensureClientForTesting() }
        defer { poll.cancel() }
        try #require(await WatchTestSupport.eventually { await harness.client.relayRetryWaiterCountForTesting == 1 })
        #expect(harness.recorder.reads == 1, "polling must not keep rechecking the routes during backoff")
        poll.cancel()
        _ = await poll.value

        for _ in 1...3 {
            await harness.client.foregroundDidReturn()
            await #expect(throws: ManagementCallError.self) { _ = try await harness.client.ensureClientForTesting() }
        }

        #expect(harness.recorder.reads == 4)
        #expect(harness.recorder.races == Array(repeating: [publicAddress], count: 4))
        #expect(harness.recorder.mints == 1)
        let relayDials = failure == .dataPlane ? [[WANDialHarness.relayCandidateID]] : []
        #expect(harness.recorder.dialledCandidates == relayDials)
    }

    @Test func aFailedRelayMintLeavesTheAnswerUnsentButForegroundCanReachPublicDirect() async throws {
        let clock = ManualClock(0)
        let pacer = HandshakePacer(now: { clock.now })
        let script = CellularDialScript()
        let mintStarted = AsyncStream<Bool>.makeStream()
        let releaseMint = AsyncStream<Void>.makeStream()
        defer { releaseMint.continuation.finish() }
        let cachedLAN = "192.168.50.20:7841"
        let publicAddress = WANDirectDialTests.publicV4
        let cellular = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: try #require(IPv4Address("10.12.34.56")), prefixLength: 32),
        ])
        let session = try DisconnectDuringDialTests.makeSession()
        let client = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: WANDialHarness.macKey, name: "home-mac"),
            account: FedSettings(), handshakePacer: pacer,
            dialSeams: FedManagementClient.DialSeams(
                learnedAddresses: { [cachedLAN] },
                observedNetwork: { cellular },
                firstToAnswer: { endpoints in
                    await script.record(.addressRace(endpoints.map(PeerAddressSelection.endpointKey), clock.now))
                    return endpoints.first { PeerAddressSelection.endpointKey($0) == publicAddress }
                },
                connect: { profile, _ in
                    await script.record(.connect(profile.candidates.map(\.candidateID), clock.now))
                    return session
                },
                browseLocalNetwork: { _ in
                    await script.record(.browse)
                    return []
                },
                pathIdentity: { "cellular" },
                mirrorCandidates: { await script.readMirror(publicAddress: publicAddress) },
                mintRelayGrant: {
                    await script.record(.mint(clock.now))
                    mintStarted.continuation.yield(true)
                    var release = releaseMint.stream.makeAsyncIterator()
                    _ = await release.next()
                    throw CellularDialScript.MintFailed()
                },
                routedPrivateProbe: { endpoint, _ in
                    await script.record(.privateProbe(PeerAddressSelection.endpointKey(endpoint)))
                    return false
                },
                handshakeFailureNowNanos: { clock.now }))

        let answer = Task {
            defer { mintStarted.continuation.finish() }
            return try await client.answerElicitation(id: "test-card", choiceID: "approve")
        }
        var started = mintStarted.stream.makeAsyncIterator()
        try #require(await started.next() == true, "the dial bypassed the relay mint")
        let readBack = Task { try await client.elicitation(id: "test-card") }

        let waitDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await client.dialWaitsForTesting < 2, ContinuousClock.now < waitDeadline {
            await Task.yield()
        }
        #expect(await client.dialWaitsForTesting == 2, "the read and answer should share the pending dial")
        let beforeTransport: [CellularDialScript.Event] = [.privateProbe(cachedLAN), .mirror, .mint(0)]
        #expect(await script.events == beforeTransport)

        clock.advance(seconds: 15)
        releaseMint.continuation.yield(())
        do {
            _ = try await answer.value
            Issue.record("the answer succeeded without a session")
        } catch let failure as ManagementTrackedCallError {
            #expect(failure.effect == nil)
            #expect(failure.underlying is UndispatchedCallError)
            #expect(failure.underlying.unwrappingUndispatched.reasonSentence.contains("no dialable candidates"))
        }
        do {
            _ = try await readBack.value
            Issue.record("the read succeeded without a session")
        } catch let failure as UndispatchedCallError {
            #expect(failure.underlying.reasonSentence.contains("no dialable candidates"))
        }
        #expect(clock.now == 15_000_000_000)
        #expect(await script.events == beforeTransport, "the failed mint never reached the computer")

        // The next mirror read self-reports the address. Returning to the
        // foreground lets the app recheck that route without another grant.
        await client.foregroundDidReturn()
        await #expect(throws: Never.self) { _ = try await client.ensureClientForTesting() }
        #expect(await script.events == beforeTransport + [
            .privateProbe(cachedLAN), .mirror,
            .addressRace([publicAddress], 15_000_000_000), .connect(["wan-direct-0"], 15_000_000_000),
        ])
    }
}

private actor CellularDialScript {
    enum Event: Equatable {
        case privateProbe(String)
        case browse
        case mirror
        case mint(UInt64)
        case addressRace([String], UInt64)
        case connect([String], UInt64)
    }

    struct MintFailed: Error {}

    private(set) var events: [Event] = []
    private var mirrorReads = 0

    func record(_ event: Event) { events.append(event) }

    func readMirror(publicAddress: String) -> [RdvCandidate] {
        record(.mirror)
        mirrorReads += 1
        return [.publicRow(publicAddress, provenance: mirrorReads == 1 ? .observed : .selfReported), .relayMarker()]
    }
}

struct RememberedWANDirectTests {
    private static let peer = WANDialHarness.macKey
    private static let otherPeer = String(repeating: "cd", count: 32)
    private static let endpoint = WANDirectDialTests.publicV4
    private static let provedAt = Date(timeIntervalSince1970: 1_800_000_000)

    enum Mirror: CaseIterable {
        case observedOnly, empty, unavailable
    }

    @Test(arguments: Mirror.allCases)
    func aNewClientProbesTheLastProvenAddressWithoutASelfReportedRow(_ mirror: Mirror) async throws {
        try await withPairedComputers {
            try await provePublicAddress()
            let rows: [RdvCandidate] = mirror == .observedOnly
                ? [.publicRow(WANDirectDialTests.publicV6, provenance: .observed)] : []
            let harness = try WANDialHarness(
                rows: rows, answering: [Self.endpoint], controlOpenFails: mirror == .unavailable,
                now: Self.provedAt.addingTimeInterval(60))

            _ = try await harness.client.ensureClientForTesting()
            // A failed control open defers another open even as cached direct succeeds.
            if mirror == .unavailable { _ = try await harness.client.ensureClientForTesting() }

            #expect(harness.recorder.reads == 1)
            #expect(harness.recorder.races == (mirror == .unavailable ? [[Self.endpoint], [Self.endpoint]] : [[Self.endpoint]]))
            #expect(await harness.client.connectedVia == .wanDirect)
            #expect(harness.recorder.mints == 0)
        }
    }

    @Test func aProvenAddressIsNotProbedAtOrAfterTwentyFourHours() async throws {
        try await withPairedComputers {
            try await provePublicAddress()
            let harness = try WANDialHarness(
                rows: [], answering: [Self.endpoint], now: Self.provedAt.addingTimeInterval(86_400))

            _ = try await harness.client.ensureClientForTesting()

            #expect(harness.recorder.races.isEmpty)
            #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        }
    }

    @Test func aFailedHandshakeDropsTheProvenAddressEvenForTheNextClient() async throws {
        try await withPairedComputers {
            try await provePublicAddress()
            let failure = FedFailure.allCandidatesFailed([CandidateFailure(
                candidateID: "wan-direct-0", stage: .noiseHandshake, reason: .timedOut(.noiseHandshake))])
            let harness = try WANDialHarness(
                rows: [], answering: [Self.endpoint], wanConnectFailure: failure, now: Self.provedAt)

            _ = try await harness.client.ensureClientForTesting()

            try #require(harness.recorder.dialledCandidates == [["wan-direct-0"], [WANDialHarness.relayCandidateID]])
            // A fresh client has no recorded handshake failures for this network
            // path to hide the saved address.
            let next = try WANDialHarness(rows: [], answering: [Self.endpoint], now: Self.provedAt)
            _ = try await next.client.ensureClientForTesting()
            #expect(next.recorder.races.isEmpty)
            #expect(next.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        }
    }

    @Test func anotherPairedKeyDoesNotInheritTheProvenAddress() async throws {
        try await withPairedComputers {
            try await provePublicAddress()
            let harness = try WANDialHarness(
                rows: [], answering: [Self.endpoint], computerKey: Self.otherPeer, now: Self.provedAt)

            _ = try await harness.client.ensureClientForTesting()

            #expect(harness.recorder.races.isEmpty)
            #expect(harness.recorder.dialledCandidates == [[WANDialHarness.relayCandidateID]])
        }
    }

    @Test func forgettingOnePeerDropsBothItsLearnedAndProvenAddresses() async throws {
        try await withPairedComputers {
            try await provePublicAddress()
            try await provePublicAddress(computerKey: Self.otherPeer)
            let cache = PeerAddressCache()
            let lan = ["192.168.0.42:7841"]
            cache.store(addresses: lan, peerPublicKeyHex: Self.peer)
            cache.store(addresses: lan, peerPublicKeyHex: Self.otherPeer)

            cache.forget(peerPublicKeyHex: Self.peer)

            #expect(cache.addresses(peerPublicKeyHex: Self.peer).isEmpty)
            #expect(cache.provenPublicAddress(peerPublicKeyHex: Self.peer, now: Self.provedAt) == nil)
            #expect(cache.addresses(peerPublicKeyHex: Self.otherPeer) == lan)
            #expect(cache.provenPublicAddress(peerPublicKeyHex: Self.otherPeer, now: Self.provedAt) == Self.endpoint)
        }
    }

    private func provePublicAddress(computerKey: String = WANDialHarness.macKey) async throws {
        let harness = try WANDialHarness(
            rows: [.publicRow(Self.endpoint)], answering: [Self.endpoint], computerKey: computerKey, now: Self.provedAt)
        _ = try await harness.client.ensureClientForTesting()
        let cache = PeerAddressCache()
        try #require(cache.provenPublicAddress(peerPublicKeyHex: computerKey, now: Self.provedAt) == Self.endpoint)
    }

    private func withPairedComputers(_ run: () async throws -> Void) async throws {
        let suite = "proven-public-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let computers = [Self.peer, Self.otherPeer].map {
            PairedComputer(peerPublicKeyHex: $0, name: "Studio")
        }
        defaults.set(try JSONEncoder().encode(computers), forKey: PairedComputerList.defaultsKey)
        let preferences = SharedPreferences(shared: defaults, legacy: defaults)
        try await SharedPreferences.$injected.withValue(preferences, operation: run)
    }
}
