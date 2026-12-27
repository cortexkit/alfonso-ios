import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

/// Which states describe a session ready to serve a call. The app also keeps a
/// non-ready client while the connection library reconciles a lost write reply.
struct ClientReuseTests {

    /// Only a ready session serves calls.
    @Test func aReadySessionIsReused() {
        #expect(FedManagementClient.isReusable(.ready(sessionID: "s1")))
    }

    /// An ended session cannot carry new calls.
    @Test func anEndedSessionIsNotReused() {
        #expect(FedManagementClient.isReusable(.disconnected(reason: .responderKeyMismatch)) == false)
        #expect(FedManagementClient.isReusable(.dormant) == false)
        #expect(FedManagementClient.isReusable(.idle) == false)
    }

    /// Planning a reconnect does not mean the replacement is ready for calls.
    @Test func aSessionAwaitingItsOwnReconnectIsNotReused() {
        #expect(FedManagementClient.isReusable(
            .reconnectWaiting(deadlineNanoseconds: 1, lastFailure: .disconnected)) == false)
    }

    /// A session still being established is not yet usable either. It is
    /// reported for display, but a call cannot ride a half-open session.
    @Test func aSessionMidDialIsNotReused() {
        #expect(FedManagementClient.isReusable(
            .dialing(attemptID: "a", candidateID: "c", stage: .carrierConnect)) == false)
        #expect(FedManagementClient.isReusable(
            .authenticating(attemptID: "a", candidateID: "c", kind: .noise)) == false)
        #expect(FedManagementClient.isReusable(
            .negotiating(attemptID: "a", candidateID: "c")) == false)
        #expect(FedManagementClient.isReusable(
            .awaitingPeer(attemptID: "a", candidateID: "c", pipeID: "p", untilEpochMs: 1)) == false)
    }

    /// Exactly one state is reusable across the whole vocabulary.
    ///
    /// Asserted over every case rather than the ones above individually: a new
    /// transport state added upstream must be classified deliberately, and the
    /// dangerous default is the one that keeps a dead session alive.
    /// The reuse rule must have NO default arm.
    ///
    /// The property this protects is a COMPILE ERROR: a case added to
    /// `FedConnectionState` upstream must be classified in `isReusable` deliberately,
    /// because the wrong answer keeps a dead session serving calls. A `default:` arm
    /// converts that compile error into a runtime guess, and no runtime test in this
    /// file would notice: every such test lists states by hand, so none can mention a
    /// case that does not exist yet.
    ///
    /// Scanned rather than asserted, because the property is the ABSENCE of a syntax
    /// form, which a running test cannot observe. It also depends on SubcFed being
    /// compiled from source, which is what gives Swift's exhaustiveness checking
    /// jurisdiction over the switch; a prebuilt binary framework cannot provide it.
    @Test func theReuseRuleHasNoDefaultArm() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing")

        let start = try #require(source.range(of: "static func isReusable"))
        let end = try #require(source.range(of: "private func buildClient"))
        let body = String(source[start.lowerBound..<end.lowerBound])
        try #require(body.contains("switch state"), "isReusable no longer switches on the state")

        #expect(!body.contains("default:"), """
            isReusable has a default arm, so a transport state added upstream compiles \
            silently into a runtime guess instead of forcing a deliberate decision \
            about whether a session may still serve calls
            """)
    }

    @Test func exactlyOneStateIsReusable() {
        let everyState: [FedConnectionState] = [
            .idle,
            .dialing(attemptID: "a", candidateID: "c", stage: .carrierConnect),
            .authenticating(attemptID: "a", candidateID: "c", kind: .noise),
            .negotiating(attemptID: "a", candidateID: "c"),
            .awaitingPeer(attemptID: "a", candidateID: "c", pipeID: "p", untilEpochMs: 1),
            .ready(sessionID: "s"),
            .reconnectWaiting(deadlineNanoseconds: 1, lastFailure: .disconnected),
            .dormant,
            .disconnected(reason: .responderKeyMismatch),
        ]

        let reusable = everyState.filter(FedManagementClient.isReusable)
        #expect(reusable.count == 1, "only a ready session may serve a call")
        #expect(reusable.first == .ready(sessionID: "s"))
    }
}


/// The reuse rule must be ENFORCED where the cached session is handed out.
///
/// `isReusable` above only decides; deciding is worthless if nothing acts on the
/// answer. A cached session handed out with no check at all satisfies every test of
/// the decision, because those call the rule directly.
///
/// Scan the cache path to check that it consults the rule before handing out a
/// client. The upload loopback also exercises this path during write recovery.
struct ClientReuseEnforcementTests {

    /// A non-ready client is dropped unless its write recovery is in progress.
    @Test func theCachedSessionIsCheckedBeforeItIsHandedOut() throws {
        let body = try ensureClientBody()

        #expect(body.contains("isReusable"),
                "handing out a cached session must consult the reuse rule")
        #expect(body.contains("let connection = await client.connection"),
                "read readiness and recovery in the same SDK actor turn")
        #expect(body.contains("connection.recovery != nil || Self.isReusable(connection.state)"),
                "keep a recovering client even if its replacement is not ready")
        #expect(body.contains("client = nil"),
                "a session that fails the rule must be dropped, or nothing rebuilds")
        #expect(body.contains("connectedVia = nil"),
                "a dropped session must also clear the route the transport bar reports")
    }

    /// The scan must actually be reading the method.
    ///
    /// A path that resolved to nothing, or a renamed method, would leave the checks
    /// above searching an empty string — a test that passes because it examined
    /// nothing. The assertions here reject that case explicitly.
    @Test func theScanReachesTheRealMethod() throws {
        let body = try ensureClientBody()

        #expect(body.count > 200, "expected a method body, found \(body.count) characters")
        // Anchors that must be present regardless of how the rule is expressed,
        // so the scan cannot be satisfied by an unrelated fragment.
        #expect(body.contains("connectTask"), "expected the single-flight construction path")
        #expect(body.contains("buildClient"), "expected the rebuild path")
    }

    /// The cache lookup and its reuse and dial helpers, before the state rule.
    private func ensureClientBody() throws -> String {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")

        let text = try String(contentsOf: source, encoding: .utf8)
        guard let start = text.range(of: "private func ensureClient(caller:") else {
            Issue.record("ensureClient not found — renamed? this guard is now blind")
            return ""
        }
        let rest = text[start.upperBound...]
        let end = try #require(rest.range(of: "\n    static func isReusable("))
        return String(rest[..<end.lowerBound])
    }
}

struct CatalogChangedEventTests {
    private actor Events {
        private(set) var count = 0
        func record() { count += 1 }
        func reaches(_ wanted: Int) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(30)
            while count < wanted, ContinuousClock.now < deadline { await Task.yield() }
            return count == wanted
        }
    }

    private func stopped(_ watcher: Task<Void, Never>) async -> Bool {
        let ended = Events()
        let waiter = Task { await watcher.value; await ended.record() }
        let stopped = await ended.reaches(1)
        // A failed cancellation assertion must not leave its waiter running.
        if !stopped { watcher.cancel() }
        await waiter.value
        return stopped
    }

    @Test func replacementStopsFollowingTheOldCatalog() async throws {
        let (old, oldPeer) = try await Self.session()
        let (fresh, freshPeer) = try await Self.session()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "test"),
            account: FedSettings())
        let events = Events()
        let listener = Task { for await _ in manager.catalogsChanged { await events.record() } }
        defer { listener.cancel() }

        #expect(await manager.installClientForTesting(old))
        #expect(await events.reaches(1), "late subscription must receive the already-applied first catalog")
        let oldWatcher = try #require(await manager.catalogWatcherForTesting)
        #expect(await manager.installClientForTesting(fresh))
        #expect(await stopped(oldWatcher), "replacement left the old catalog follower running")
        #expect(await events.reaches(2))

        var oldUpdates = await old.catalogUpdates().makeAsyncIterator()
        _ = await oldUpdates.next()
        try await oldPeer.catalog(generation: 2)
        #expect(await oldUpdates.next()?.generation == 2, "the old client must really apply the late snapshot")
        #expect(await events.count == 2, "the old client's catalog reached the replacement session")
        try await freshPeer.catalog(generation: 2)
        #expect(await events.reaches(3), "the live client's next catalog was not forwarded")

        let freshWatcher = try #require(await manager.catalogWatcherForTesting)
        await manager.disconnect()
        #expect(await stopped(freshWatcher), "disconnect left the catalog follower running")
        #expect(await manager.catalogWatcherForTesting == nil)
        await old.disconnect()
        listener.cancel()
        await listener.value
    }

    @Test func anEndedSessionStopsFollowingCatalogs() async throws {
        let (session, _) = try await Self.session()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "test"),
            account: FedSettings())
        #expect(await manager.installClientForTesting(session))
        let watcher = try #require(await manager.catalogWatcherForTesting)
        await session.disconnect()
        let deadline = ContinuousClock.now + .seconds(30)
        while await manager.liveSessionSerial() != nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await manager.liveSessionSerial() == nil)
        #expect(await stopped(watcher), "an ended session left its catalog follower running")
        #expect(await manager.catalogWatcherForTesting == nil)
        await manager.disconnect()
    }

    private static func session() async throws -> (SubcFedClient, CatalogPeer) {
        let peer = CatalogPeer()
        let profile = try FedPeerProfile(
            peerIdentity: "catalog-test", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: CatalogDialFactory(peer: peer))
        try await session.connect()
        return (session, peer)
    }
}

private struct CatalogDialFactory: FedCandidateDialFactory {
    let peer: CatalogPeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}

private actor CatalogPeer: FedSessionByteTransport {
    let wire = FedLoopbackByteTransport()
    let features: Set<String> = ["mgmt-v1", "effects-v1"]
    var helloAnswered = false

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    func catalog(generation: UInt64) async throws {
        let frame = FedFrame(type: "catalog", fields: ["generation": .integer(generation)],
                             body: try JSONSerialization.data(withJSONObject: ["modules": []]))
        await wire.enqueueInbound(try FedFrameCodec.encode(frame, negotiationComplete: true, negotiatedFeatures: features))
    }

    func send(_ data: Data) async throws {
        try await wire.send(data)
        let frame = try FedFrameCodec.decode(data, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        switch frame.knownType {
        case .hello:
            helloAnswered = true
            let hello = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
            await wire.enqueueInbound(try FedFrameCodec.encode(hello, negotiationComplete: false, negotiatedFeatures: features))
        case .catalog:
            try await catalog(generation: 1)
        default: break
        }
    }
}
