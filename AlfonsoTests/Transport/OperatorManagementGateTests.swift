import Foundation
import Network
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct OperatorManagementGateTests {
    @Test func missingOperationsKeepOriginalCallAndWatchErrors() async throws {
        for (features, watchReason) in [
            (operatorGateFeatures, "unsupported"),
            (operatorGateFeatures.union(["subscribe-v1"]), "not_watch"),
        ] {
            let fixture = try await OperatorGateFixture.connected(features: features)
            do {
                _ = try await fixture.manager.call(method: "gate.missing", params: [:])
                Issue.record("A missing operation was called")
            } catch {
                #expect(error as? FedFailure == .catalogTargetUnavailable)
                #expect(!(error is UndispatchedCallError))
            }
            do {
                _ = try await fixture.manager.watch(method: "gate.missing", params: [:])
                Issue.record("A missing operation was watched")
            } catch {
                #expect((error as? ManagementWatchEnd)?.reason == watchReason)
                #expect(!(error is UndispatchedCallError))
            }
            #expect(try await fixture.peer.callCount() == 0)
            #expect(try await fixture.peer.subscriptionCount() == 0)
            await fixture.manager.disconnect()
        }
    }

    @Test func aTrackedCallRefusesConfirmationBeforeHandoff() async throws {
        let fixture = try await OperatorGateFixture.connected()
        let checks = LockedValue(0)
        // Keep the test transport from writing the inert query even if the
        // confirmation decision was missed and it reaches final admission.
        do {
            _ = try await fixture.manager.callTracked(method: "gate.confirm", params: [:], dispatchAllowed: {
                checks.withLock { count in
                    count += 1
                    return count == 1
                }
            })
            Issue.record("Expected a local confirmation decision")
        } catch let error as ManagementTrackedCallError {
            #expect(error.effect == nil)
            #expect(error.underlying is UndispatchedCallError)
            #expect(error.underlying.unwrappingUndispatched as? OperatorAuthorizationError == .required)
        }
        #expect(try await fixture.peer.callCount() == 0)
        await fixture.manager.disconnect()
    }

    @Test func noAuthorizationSendsNothingAndAnUnmarkedOperationIsUnaffected() async throws {
        let fixture = try await OperatorGateFixture.connected()
        await expectRefusal(.required) { try await fixture.manager.call(method: "gate.confirm", params: [:]) }
        #expect(try await fixture.peer.callCount() == 0)
        _ = try await fixture.manager.call(method: "gate.plain", params: [:])
        #expect(try await fixture.peer.callCount() == 1)
        await fixture.manager.disconnect()
    }

    @Test func aValidAuthorizationSendsExactlyOnceAndCannotBeReused() async throws {
        let fixture = try await OperatorGateFixture.connected()
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let token = try await fixture.authorize(scope: scope)
        _ = try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token)
        #expect(try await fixture.peer.callCount() == 1)
        await expectRefusal(.alreadyUsed) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token)
        }
        #expect(try await fixture.peer.callCount() == 1)
        await fixture.manager.disconnect()
    }

    @Test func simultaneousDispatchCannotFanOutOneActivation() async throws {
        let fixture = try await OperatorGateFixture.connected()
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let token = try await fixture.authorize(scope: scope)
        let first = Task { try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token) }
        let second = Task { try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token) }
        let results = await [first.result, second.result]
        #expect(results.filter { if case .success = $0 { true } else { false } }.count == 1)
        let failures = results.compactMap { result -> OperatorAuthorizationError? in
            guard case let .failure(error) = result else { return nil }
            return (error as? UndispatchedCallError)?.underlying as? OperatorAuthorizationError
        }
        #expect(failures == [.alreadyUsed])
        #expect(try await fixture.peer.callCount() == 1)
        await fixture.manager.disconnect()
    }

    @Test func confirmationDeadlineIsThirtySecondsFromConsumeAndNeverResends() async throws {
        let clock = OperatorTestClock()
        let deadline = ManualOperatorDeadline()
        let fixture = try await OperatorGateFixture.connected(
            now: { clock.now }, replyToCalls: false,
            sleepUntil: { try await deadline.sleep(until: $0) })
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let token = try await fixture.authorize(scope: scope)
        clock.advance(.seconds(2))
        let consumedAt = clock.now
        let call = Task { try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token) }
        await fixture.peer.waitForCall()
        #expect(await deadline.waitUntilScheduled() == consumedAt.advanced(by: .seconds(30)))
        clock.advance(.seconds(30))
        await deadline.elapse()
        do {
            _ = try await call.value
            Issue.record("The unanswered privileged call did not time out")
        } catch {
            #expect(error is OperatorCallTimedOut)
            #expect(SendFailureDisposition(error) == .unknown)
        }
        await expectRefusal(.alreadyUsed) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token)
        }
        #expect(try await fixture.peer.callCount() == 1)
        await fixture.manager.disconnect()
    }

    @Test func theOverallDeadlineAlsoBoundsAStalledDialBeforeHandoff() async throws {
        let clock = OperatorTestClock()
        let deadline = ManualOperatorDeadline()
        let fixture = try await OperatorGateFixture.connected(
            now: { clock.now }, sleepUntil: { try await deadline.sleep(until: $0) })
        let barrier = OperatorDialBarrier(session: fixture.session)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "gate-test-peer"),
            account: FedSettings(), dialOverride: { await barrier.dial() }, authorizationGate: fixture.gate)
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let request = try OperatorRequest(
            computerKey: Data(repeating: 7, count: 32), module: FedManagementClient.moduleID, method: "gate.confirm",
            params: FedManagementClient.wireParams(
                [:], harness: "ck-app", sessionID: FedManagementClient.appSessionID(),
                callerDirectory: FedManagementClient.appCallerDirectory(), method: "gate.confirm"),
            stateRevision: nil)
        let token = try await fixture.gate.authorize(
            request: request, action: .manageComputer, scope: scope, authenticator: AcceptOperatorAuthentication())
        let consumedAt = clock.now
        let call = Task { try await manager.call(method: "gate.confirm", params: [:], authorization: token) }
        await barrier.waitForDial()
        #expect(await deadline.waitUntilScheduled() == consumedAt.advanced(by: .seconds(30)))
        clock.advance(.seconds(30))
        await deadline.elapse()
        do {
            _ = try await call.value
            Issue.record("A stalled dial escaped the overall action deadline")
        } catch {
            #expect(error is OperatorCallTimedOut)
            #expect(SendFailureDisposition(error) == .unknown)
        }
        #expect(try await fixture.peer.callCount() == 0)
        await barrier.release()
        await manager.disconnect()
        await fixture.manager.disconnect()
    }

    @Test func expiryWrongParamsComputerMethodAndRevisionEachSendNothing() async throws {
        let clock = OperatorTestClock()
        let fixture = try await OperatorGateFixture.connected(now: { clock.now })
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let expired = try await fixture.authorize(scope: scope)
        clock.advance(.seconds(10))
        await expectRefusal(.expired) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: expired)
        }
        let token = try await fixture.authorize(scope: scope)
        await expectRefusal(.mismatch) {
            try await fixture.manager.call(method: "gate.confirm", params: ["different": true], authorization: token)
        }
        await expectRefusal(.mismatch) {
            try await fixture.manager.call(method: "gate.plain", params: [:], authorization: token)
        }
        await expectRefusal(.mismatch) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token, stateRevision: "changed")
        }
        let other = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "08", count: 32), name: "other"),
            account: FedSettings(), dialOverride: { fixture.session }, authorizationGate: fixture.gate)
        await expectRefusal(.mismatch) {
            try await other.call(method: "gate.confirm", params: [:], authorization: token)
        }
        #expect(try await fixture.peer.callCount() == 0)
        await fixture.manager.disconnect()
    }

    @Test func backgroundingDropsALiveAuthorizationBeforeItCanSend() async throws {
        let fixture = try await OperatorGateFixture.connected()
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let token = try await fixture.authorize(scope: scope)
        fixture.notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await expectRefusal(.invalidated) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token)
        }
        #expect(try await fixture.peer.callCount() == 0)
        await fixture.manager.disconnect()
    }

    @Test func disconnectAndPresentationChangesDropLiveAuthorizations() async throws {
        let fixture = try await OperatorGateFixture.connected()
        let scope = OperatorAuthorizationScope()
        let presentation = try await fixture.authorize(scope: scope)
        scope.invalidate()
        await expectRefusal(.invalidated) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: presentation)
        }
        let nextScope = OperatorAuthorizationScope()
        defer { nextScope.invalidate() }
        let disconnected = try await fixture.authorize(scope: nextScope)
        await fixture.manager.disconnect()
        await expectRefusal(.invalidated) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: disconnected)
        }
        #expect(try await fixture.peer.callCount() == 0)
    }

    @Test func aCancelledScreenTaskSendsNothingBeforeTheSDKHandoff() async throws {
        let fixture = try await OperatorGateFixture.connected()
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let token = try await fixture.authorize(scope: scope)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token)
        }
        do {
            _ = try await task.value
            Issue.record("A cancelled action dispatched")
        } catch let error as UndispatchedCallError {
            #expect(error.underlying is CancellationError)
        }
        await expectRefusal(.invalidated) {
            try await fixture.manager.call(method: "gate.confirm", params: [:], authorization: token)
        }
        #expect(try await fixture.peer.callCount() == 0)
        await fixture.manager.disconnect()
    }

    /// Holding a request in SubcFed's admission queue can't be arranged with a
    /// live session, so the wiring is read from the source: a marked
    /// operation's call passes SubcFed the approval's last check, also inside
    /// a change that is followed to its end, an unmarked one passes none, and
    /// SubcFed's veto reaches callers as never sent.
    @Test func aMarkedCallPassesTheLastCheckBeforeItsFrameIsWritten() throws {
        let source = try String(contentsOf: TestFolders.repository
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        // A change of Mail has a check of its own. It carries no approval, so a marked operation is refused before it comes to that.
        #expect(source.contains("        } else {\n"
            + "            preSendCheck = operation.confirm ? { @Sendable [authorization] in authorization?.allowsWrite() == true } : nil\n"))
        #expect(source.contains("params: fields, target: target(for: method, module: module),\n"
            + "                                      authorization: nil, mailSession: session)"))
        #expect(source.contains("target: target, method: method, params: params, preSendCheck: preSendCheck)"))
        #expect(source.contains("body = try await FollowedChange.run(allowed: preSendCheck) { allowed in\n"
            + "                    try await client.callManagement(target: target, method: method, params: params, preSendCheck: allowed)"))
        #expect(source.contains("} catch is FedPreSendVetoed {\n"
            + "            // Nothing was written, and SubcFed records the call as not sent.\n"
            + "            throw UndispatchedCallError(authorization?.refusal\n"
            + "                ?? (Task.isCancelled ? CancellationError() : OperatorAuthorizationError.required))"))
    }

    @Test func missingCatalogFailsClosedAndAWatchCannotBypassConfirmation() async throws {
        let fixture = try await OperatorGateFixture.connected()
        await #expect(throws: FedFailure.catalogTargetUnavailable) {
            try await fixture.manager.call(method: "gate.missing", params: [:])
        }
        await #expect(throws: OperatorAuthorizationError.required) {
            try await fixture.manager.watch(method: "gate.confirm", params: [:])
        }
        #expect(try await fixture.peer.callCount() == 0)
        await fixture.manager.disconnect()

        let unconnected = try DisconnectDuringDialTestsHelpers.makeSession()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "test"),
            account: FedSettings(), dialOverride: { unconnected },
            authorizationGate: OperatorAuthorizationGate(notifications: NotificationCenter()))
        await #expect(throws: FedFailure.disconnected) {
            try await manager.call(method: "gate.confirm", params: [:])
        }
        do {
            _ = try await manager.watch(method: "gate.confirm", params: [:])
            Issue.record("An unready session opened a watch")
        } catch {
            #expect((error as? ManagementWatchEnd)?.reason == "session_lost")
        }
        await manager.disconnect()
    }

    private func expectRefusal(
        _ expected: OperatorAuthorizationError,
        _ call: () async throws -> Data
    ) async {
        do {
            _ = try await call()
            Issue.record("Expected a local operator-authorization refusal: \(expected)")
        } catch let error as UndispatchedCallError {
            #expect(error.underlying as? OperatorAuthorizationError == expected)
        } catch {
            Issue.record("Expected a provably unsent refusal, got \(error)")
        }
    }
}

private struct OperatorGateFixture {
    let session: SubcFedClient
    let peer: OperatorGatePeer
    let manager: FedManagementClient
    let gate: OperatorAuthorizationGate
    let notifications: NotificationCenter

    func authorize(scope: OperatorAuthorizationScope) async throws -> OperatorAuthorization {
        try await manager.authorize(
            action: .manageComputer, method: "gate.confirm", params: [:], scope: scope,
            authenticator: AcceptOperatorAuthentication())
    }

    static func connected(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now },
        replyToCalls: Bool = true,
        features: Set<String> = operatorGateFeatures,
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        }
    ) async throws -> Self {
        let peer = OperatorGatePeer(replyToCalls: replyToCalls, features: features)
        let profile = try FedPeerProfile(
            peerIdentity: "gate-test-peer", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(
                candidateID: "lan-test", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile,
            keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: OperatorGateDialFactory(peer: peer))
        try await session.connect()
        let notifications = NotificationCenter()
        let gate = OperatorAuthorizationGate(notifications: notifications, now: now, sleepUntil: sleepUntil)
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "gate-test-peer"),
            account: FedSettings(), dialOverride: { session }, authorizationGate: gate)
        return Self(session: session, peer: peer, manager: manager, gate: gate, notifications: notifications)
    }
}

private let operatorGateFeatures: Set<String> = ["mgmt-v1", "effects-v1"]

private actor OperatorGatePeer: FedSessionByteTransport {
    private let wire = FedLoopbackByteTransport()
    private var helloAnswered = false
    private let replyToCalls: Bool
    private let features: Set<String>
    private var calls = 0
    private var callWaiter: CheckedContinuation<Void, Never>?

    init(replyToCalls: Bool = true, features: Set<String> = operatorGateFeatures) {
        self.replyToCalls = replyToCalls
        self.features = features
    }

    func waitForCall() async {
        if calls > 0 { return }
        await withCheckedContinuation { callWaiter = $0 }
    }

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func callCount() async throws -> Int {
        try await wire.sentFrames(features: features).filter { $0.knownType == .call }.count
    }
    func subscriptionCount() async throws -> Int {
        try await wire.sentFrames(features: features).filter { $0.header["type"] == .string("subscribe") }.count
    }

    func send(_ bytes: Data) async throws {
        try await wire.send(bytes)
        let request = try FedFrameCodec.decode(
            bytes, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered = true
            let hello = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
            var fields = hello.header.dictionary
            if features.contains("subscribe-v1") { fields["max_subscriptions"] = .integer(16) }
            reply = FedFrame(header: FedJSONObject(fields))
        case .catalog:
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: Data("""
                {"modules":[{"module_id":"prefrontal","management":{"operations":[
                {"name":"gate.confirm","kind":"query","confirm":true},
                {"name":"gate.plain","kind":"query"}]}}]}
                """.utf8))
        case .call:
            calls += 1
            callWaiter?.resume()
            callWaiter = nil
            if !replyToCalls { return }
            guard let effect = request.header["effect"] else { throw FedFailure.disconnected }
            reply = FedFrame(type: "call_frame", fields: [
                "effect": effect, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: Data(#"{"result":{"ok":true}}"#.utf8))
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(
            reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}

private actor ManualOperatorDeadline {
    private var deadline: ContinuousClock.Instant?
    private var sleeper: CheckedContinuation<Void, Error>?
    private var scheduled: CheckedContinuation<ContinuousClock.Instant, Never>?

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        self.deadline = deadline
        scheduled?.resume(returning: deadline)
        scheduled = nil
        try await withCheckedThrowingContinuation { sleeper = $0 }
    }

    func waitUntilScheduled() async -> ContinuousClock.Instant {
        if let deadline { return deadline }
        return await withCheckedContinuation { scheduled = $0 }
    }

    func elapse() { sleeper?.resume(); sleeper = nil }
}

private actor OperatorDialBarrier {
    let session: SubcFedClient
    private var started = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var held: CheckedContinuation<Void, Never>?
    init(session: SubcFedClient) { self.session = session }
    func dial() async -> SubcFedClient {
        started = true
        waiter?.resume()
        waiter = nil
        await withCheckedContinuation { held = $0 }
        return session
    }
    func waitForDial() async {
        if started { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() { held?.resume(); held = nil }
}

private struct OperatorGateDialFactory: FedCandidateDialFactory {
    let peer: OperatorGatePeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}
