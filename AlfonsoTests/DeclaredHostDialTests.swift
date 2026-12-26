import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

/// The local-address evidence that keeps relay grants lazy.
///
/// Minting a grant parks the computer at a relay pipe for the grant's lifetime. A
/// learned or discovered address on the current network must therefore keep the
/// relay out of the first attempt, while an unverified off-network address must not
/// add a transport-rung timeout before the relay.
struct LocalAddressSubnetTests {
    private func snapshot(_ network: String, prefixLength: Int) throws
        -> FedObservedNetworkSnapshot
    {
        let address = try #require(IPv4Address(network))
        let subnet = try FedObservedPrivateSubnet(ipv4: address, prefixLength: prefixLength)
        return FedObservedNetworkSnapshot(subnets: [subnet])
    }

    @Test func onlyMeshAddressesQualifyForMeshRouting() {
        #expect(ObservedNetwork.isMeshAddress("100.64.10.20"))
        for host in ["10.1.2.3", "172.16.0.9", "192.168.1.44", "169.254.7.7"] {
            #expect(!ObservedNetwork.isMeshAddress(host), "\(host) qualified as a mesh address")
        }
    }

    @Test func theMeshRangeBoundariesAreExact() {
        #expect(ObservedNetwork.isMeshAddress("100.64.0.0"))
        #expect(ObservedNetwork.isMeshAddress("100.127.255.255"))
        #expect(!ObservedNetwork.isMeshAddress("100.63.255.255"))
        #expect(!ObservedNetwork.isMeshAddress("100.128.0.0"))
    }

    @Test func aMeshPeerRequiresMeshMembership() {
        let onMesh = ObservedNetwork.holdsMeshInterface()
        #expect(ObservedNetwork.isMeshPeer("100.64.10.20") == onMesh)
        #expect(!ObservedNetwork.isMeshPeer("192.168.1.44"))
        #expect(!ObservedNetwork.isMeshPeer("8.8.8.8"))
    }

    /// This is the sixty-second-stall mutation fence.
    ///
    /// If the subnet verdict is changed to false, the learned address disappears,
    /// `localCouldWin` becomes false, and the dial mints a relay grant at home.
    @Test func aLearnedAddressOnTheObservedSubnetKeepsTheRelayLazy() throws {
        let observed = try snapshot("192.168.50.0", prefixLength: 24)

        #expect(FedManagementClient.localCouldWin(
            addresses: [(host: "192.168.50.23", port: 7841)],
            observedNetwork: observed), """
            a learned address on the observed subnet was classified as unable to win, \
            so the happy-path dial would mint a relay grant and park the computer for its \
            full lifetime
            """)
    }

    @Test func anUnverifiedOffSubnetLearnedAddressDoesNotDelayTheRelay() throws {
        let observed = try snapshot("192.168.50.0", prefixLength: 24)

        #expect(!FedManagementClient.localCouldWin(
            addresses: [(host: "10.99.99.99", port: 7841)],
            observedNetwork: observed))
    }

    @Test func observedMeshMembershipMakesASelectedMeshPeerLocal() throws {
        let observed = try snapshot("100.64.0.1", prefixLength: 32)

        #expect(FedManagementClient.localCouldWin(
            addresses: [(host: "100.64.10.20", port: 7841)],
            observedNetwork: observed))
    }

    @Test func aMeshAddressWithoutMembershipDoesNotDelayTheRelay() throws {
        let observed = try snapshot("192.168.50.0", prefixLength: 24)

        #expect(!FedManagementClient.localCouldWin(
            addresses: [(host: "100.64.10.20", port: 7841)],
            observedNetwork: observed))
    }

    @Test func anUnparseableAddressCannotKeepTheRelayLazy() throws {
        let observed = try snapshot("192.168.50.0", prefixLength: 24)

        #expect(!FedManagementClient.localCouldWin(
            addresses: [(host: "not-an-address", port: 7841)],
            observedNetwork: observed))
    }
}

/// Private candidate construction is wired to the tested reachability decisions.
struct LocalAddressWiringTests {
    @Test func learnedThenDiscoveryThenRelayIsTheSourceOrder() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        let learned = try #require(source.range(of: "addressCache.addresses("))
        let discovery = try #require(source.range(of: "LocalPeerBrowser().addresses("))
        let relay = try #require(source.range(of: "let relay = try await mintRelayCandidate("))

        #expect(learned.lowerBound < discovery.lowerBound)
        #expect(discovery.lowerBound < relay.lowerBound)
        #expect(source.contains("let hasLocal = !candidates.isEmpty"))
        #expect(source.contains("if wanAttempt == nil && !hasLocal {"))
    }

    @Test func theTransportSnapshotCarriesTheSelectedMeshPeer() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")

        #expect(source.contains("meshPeers: meshPeers"), """
            candidate selection accepted a mesh peer but the transport snapshot did \
            not carry it, so transport hygiene would reject the same local rung
            """)
        #expect(source.contains("verifiedForPathIdentity: plannedNetworkID"), """
            a routed-private verification was not scoped to the path where it answered
            """)
        #expect(source.contains("$0.provenance == .selfReported"), """
            addresses not claimed by the paired peer could enter the private probe set
            """)
    }

    @Test func theTypedSettingAndRungAreGone() throws {
        let settings = try Self.read("Alfonso/Fed/FedSettings.swift")
        let view = try Self.read("Alfonso/Fed/ConnectionSettingsView.swift")
        let client = try Self.read("Alfonso/Fed/FedManagementClient.swift")

        #expect(!settings.contains("var host:"))
        #expect(!view.contains("LAN host"))
        #expect(!client.contains("settings.host"))
        #expect(!client.contains("lan-dev"))
    }

    @Test func meshMembershipAndTheSnapshotAgree() {
        #expect(ObservedNetwork.holdsMeshInterface()
            == ObservedNetwork.snapshot().holdsCGNATInterface)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}

private actor RoutedProbeRecorder {
    private var recordedHosts: [String] = []
    private var recordedDeadlines: [ContinuousClock.Instant] = []

    func record(
        _ address: (host: String, port: UInt16),
        deadline: ContinuousClock.Instant
    ) {
        recordedHosts.append(address.host)
        recordedDeadlines.append(deadline)
    }

    func snapshot() -> (hosts: [String], deadlines: [ContinuousClock.Instant]) {
        (recordedHosts, recordedDeadlines)
    }
}

@Suite("routed private reachability")
struct RoutedPrivateReachabilityTests {
    private func snapshot(_ network: String, prefixLength: Int) throws
        -> FedObservedNetworkSnapshot
    {
        let address = try #require(IPv4Address(network))
        let subnet = try FedObservedPrivateSubnet(ipv4: address, prefixLength: prefixLength)
        return FedObservedNetworkSnapshot(subnets: [subnet])
    }

    /// Removing the successful probe result must also remove the exact-host transport candidate.
    @Test func anOffSubnetAnswerIsDialledAndAuthorizedAsAnExactHost() async throws {
        let observed = try snapshot("192.168.1.0", prefixLength: 24)
        let recorder = RoutedProbeRecorder()

        let plan = await PeerAddressSelection.dialableVerifyingRoutedPrivate(
            addresses: ["192.168.3.4:7841"],
            observedNetwork: observed,
            probe: { address, deadline in
                await recorder.record(address, deadline: deadline)
                return true
            })

        #expect(plan.addresses.map(\.host) == ["192.168.3.4"], """
            an RFC1918 address that accepted a connection was not offered to the dial
            """)
        let recorded = await recorder.snapshot()
        #expect(recorded.hosts == ["192.168.3.4"])
        #expect(plan.diagnostics.contains("probe 192.168.3.4:7841: answered"))

        let authorized = ObservedNetwork.addingVerifiedPrivatePeers(
            plan.addresses.map(\.host), to: observed)
        #expect(FedManagementClient.localCouldWin(
            addresses: [(host: "192.168.3.4", port: 7841)],
            observedNetwork: authorized))
        #expect(!FedManagementClient.localCouldWin(
            addresses: [(host: "192.168.3.5", port: 7841)],
            observedNetwork: authorized), "the measurement authorized more than its exact /32")
    }

    @Test func unansweredCandidatesShareOneBoundedRoundThenLeaveRelayEligible() async throws {
        let observed = try snapshot("192.168.1.0", prefixLength: 24)
        let recorder = RoutedProbeRecorder()
        let started = ContinuousClock.now

        let plan = await PeerAddressSelection.dialableVerifyingRoutedPrivate(
            addresses: ["192.168.3.4:7841", "10.90.80.70:7841"],
            observedNetwork: observed,
            probe: { address, deadline in
                await recorder.record(address, deadline: deadline)
                try? await ContinuousClock().sleep(until: deadline)
                return false
            })
        let elapsed = ContinuousClock.now - started
        let recorded = await recorder.snapshot()

        #expect(recorded.hosts.count == 2)
        #expect(recorded.deadlines.count == 2)
        #expect(recorded.deadlines.first == recorded.deadlines.last, """
            candidates received separate deadlines, so enough losers could serialize relay delay
            """)
        #expect(elapsed < .milliseconds(750), """
            routed-private verification delayed relay well beyond its 300 ms round
            """)
        #expect(plan.addresses.isEmpty)
        #expect(!FedManagementClient.localCouldWin(
            addresses: plan.addresses, observedNetwork: observed))
        #expect(plan.diagnostics.filter { $0.contains("no answer before shared deadline") }.count == 2)
    }

    @Test func rfc1918BoundariesAreExact() {
        for host in ["10.0.0.0", "10.255.255.255", "172.16.0.0", "172.31.255.255",
                     "192.168.0.0", "192.168.255.255"]
        {
            #expect(ObservedNetwork.isRFC1918(host), "\(host) was excluded from RFC1918")
        }
        for host in ["9.255.255.255", "11.0.0.0", "172.15.255.255", "172.32.0.0",
                     "192.167.255.255", "192.169.0.0", "100.64.0.1", "8.8.8.8"]
        {
            #expect(!ObservedNetwork.isRFC1918(host), "\(host) was admitted as RFC1918")
        }
    }

    @Test func publicCandidatesAreNeverProbedWhateverTheyClaim() async throws {
        let observed = try snapshot("192.168.1.0", prefixLength: 24)
        let recorder = RoutedProbeRecorder()

        let plan = await PeerAddressSelection.dialableVerifyingRoutedPrivate(
            addresses: ["8.8.8.8:7841", "203.0.113.9:7841"],
            observedNetwork: observed,
            probe: { address, deadline in
                await recorder.record(address, deadline: deadline)
                return true
            })
        let recorded = await recorder.snapshot()

        #expect(recorded.hosts.isEmpty, "a non-RFC1918 address reached the probe")
        #expect(plan.addresses.isEmpty)
        #expect(plan.diagnostics.allSatisfy { $0.contains("skipped (not RFC1918)") })
    }

    /// Changing paths must invalidate both the cached verification and authorized /32 route.
    @Test func verificationDoesNotSurviveANetworkPathChange() async throws {
        let endpoint = (host: "192.168.3.4", port: UInt16(7841))
        var cache = NetworkScopedReachabilityCache()
        cache.record([endpoint], on: "home-wifi")

        #expect(cache.verified(among: [endpoint], on: "home-wifi").count == 1)
        #expect(cache.verified(among: [endpoint], on: "cellular").isEmpty, """
            a private address verified at home remained authorized after the path changed
            """)
        #expect(cache.verified(among: [endpoint], on: "home-wifi").isEmpty, """
            returning to a path label resurrected a stale proof instead of measuring again
            """)

        let observed = try snapshot("192.168.1.0", prefixLength: 24)
        let stale = ObservedNetwork.addingVerifiedPrivatePeers(
            [endpoint.host],
            to: observed,
            verifiedForPathIdentity: "home-wifi",
            currentPathIdentity: "cellular")
        #expect(!FedManagementClient.localCouldWin(
            addresses: [endpoint], observedNetwork: stale), """
            transport hygiene retained a routed /32 after the path changed
            """)
    }

    @Test func subnetMatchesAreDialableWithoutAProbe() async throws {
        let observed = try snapshot("192.168.1.0", prefixLength: 24)
        let recorder = RoutedProbeRecorder()

        let plan = await PeerAddressSelection.dialableVerifyingRoutedPrivate(
            addresses: ["192.168.1.23:7841"],
            observedNetwork: observed,
            probe: { address, deadline in
                await recorder.record(address, deadline: deadline)
                return false
            })
        let recorded = await recorder.snapshot()

        #expect(plan.addresses.map(\.host) == ["192.168.1.23"])
        #expect(recorded.hosts.isEmpty, "an observed-subnet address paid for a redundant probe")
        #expect(plan.diagnostics == ["probe 192.168.1.23:7841: skipped (observed subnet)"])
    }
}
