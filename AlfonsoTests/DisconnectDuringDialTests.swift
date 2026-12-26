import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A teardown that lands while a dial is still running must win over that dial.
///
/// The transport is torn down when the device credential changes, when the network
/// path changes, and when the connection settings are edited. A dial takes seconds,
/// so a teardown can arrive in the middle of one. If the dial then finishes and
/// installs its session, the teardown is silently undone: the device keeps talking
/// over a session built with the previous credential or for the previous network.
struct DisconnectDuringDialTests {

    @Test func aPendingDialCannotReplaceAnIndependentInstallInTheSameGeneration() async throws {
        let stale = try Self.makeSession()
        let replacement = try await SealedDispatchPeer().session()
        let script = DialScript(first: stale, later: replacement)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "test-peer"),
            account: FedSettings(), dialOverride: { try await script.dial() })
        defer { Task { await script.releaseFirstDial(); await manager.disconnect() } }

        let waiter = Task { try await manager.ensureClientForTesting() }
        defer { waiter.cancel() }
        await script.firstDialStarted()
        #expect(await manager.installClientForTesting(replacement))
        await script.releaseFirstDial()

        #expect(try await waiter.value === replacement)
        #expect(await manager.installedClientForTesting === replacement)
        #expect(await manager.installedSessionsForTesting == 1)
    }

    /// A caller already waiting for a session when the teardown happens gets a
    /// session from a NEW dial, and the orphaned one is never installed.
    ///
    /// Ordered explicitly: the first dial signals that it has started, the teardown
    /// runs, and only then is the first dial allowed to finish.
    @Test func aDialFinishingAfterADisconnectIsNotInstalled() async throws {
        let orphaned = try Self.makeSession()
        let fresh = try Self.makeSession()
        let script = DialScript(first: orphaned, later: fresh)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home-mac"), account: FedSettings(),
            dialOverride: { try await script.dial() })

        let waiter = Task { try await manager.ensureClientForTesting() }
        await script.firstDialStarted()
        await manager.disconnect()
        await script.releaseFirstDial()

        let received = try await waiter.value
        #expect(received === fresh, """
            a caller waiting across a disconnect received the session dialled before \
            it, so the teardown was undone
            """)
        #expect(await manager.installedClientForTesting === fresh, """
            the orphaned dial installed its session after the disconnect
            """)
        #expect(await script.dialCount == 2, "the teardown must lead to a fresh dial")
    }

    /// A dial that fails because the teardown cancelled it is not reported to a
    /// waiting caller as a failure: that caller still wants a session for the
    /// current context, so it gets a fresh dial.
    @Test func aDialFailingAfterADisconnectIsRetriedForTheWaiter() async throws {
        let fresh = try Self.makeSession()
        let script = DialScript(first: nil, later: fresh)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home-mac"), account: FedSettings(),
            dialOverride: { try await script.dial() })

        let waiter = Task { try await manager.ensureClientForTesting() }
        await script.firstDialStarted()
        await manager.disconnect()
        await script.releaseFirstDial()

        let received = try await waiter.value
        #expect(received === fresh, "the waiter must get the fresh dial's session")
        #expect(await script.dialCount == 2)
    }

    @Test func aSupersededDialDoesNotCloseTheSessionItFoundInstalled() async throws {
        let replacement = try await SealedDispatchPeer().session()
        // The old dial returns the same client as the new dial, as buildClient
        // does when a session has been installed during address preparation.
        let script = DialScript(first: replacement, later: replacement)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "test-peer"),
            account: FedSettings(), dialOverride: { try await script.dial() })
        defer { Task { await manager.disconnect() } }

        let waiter = Task { try await manager.ensureClientForTesting() }
        await script.firstDialStarted()
        await manager.disconnect()

        let second = await Task { try await manager.ensureClientForTesting() }.result
        #expect(await manager.installedClientForTesting === replacement)
        await script.releaseFirstDial()

        let received = try await waiter.value
        let installed = try second.get()
        #expect(installed === replacement)
        #expect(received === replacement)
        #expect(await manager.installedClientForTesting === replacement)
        #expect(FedManagementClient.isReusable(await replacement.state), "the superseded dial closed the live session")

        let next = try await manager.ensureClientForTesting()
        #expect(next === replacement)
        #expect(await script.dialCount == 2, "the live session should be reused without another dial")
    }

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

/// Stands in for the network dial. The first dial holds until released, then
/// returns its session (or fails when it has none); every later dial returns at once.
private actor DialScript {
    private let first: SubcFedClient?
    private let later: SubcFedClient
    private(set) var dialCount = 0
    private var started: CheckedContinuation<Void, Never>?
    private var hasStarted = false
    private var release: CheckedContinuation<Void, Never>?
    private var released = false

    init(first: SubcFedClient?, later: SubcFedClient) {
        self.first = first
        self.later = later
    }

    struct DialFailed: Error {}

    func dial() async throws -> SubcFedClient {
        dialCount += 1
        guard dialCount == 1 else { return later }
        hasStarted = true
        started?.resume()
        started = nil
        if released == false {
            await withCheckedContinuation { release = $0 }
        }
        guard let first else { throw DialFailed() }
        return first
    }

    func firstDialStarted() async {
        if hasStarted { return }
        await withCheckedContinuation { started = $0 }
    }

    func releaseFirstDial() {
        released = true
        release?.resume()
        release = nil
    }
}
