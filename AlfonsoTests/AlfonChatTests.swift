import Foundation
import CryptoKit
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

@MainActor
struct AlfonChatTests {
    @Test func occipitalSendUsesItsOwnModuleWithTheHeadsSessionAndStableId() async throws {
        let request = try #require(JSONSerialization.jsonObject(with: S3SendSamples.data("phone-reader-no-runner-v1", "04-head-send.request.json")) as? [String: Any])
        let session = try #require(request["session"] as? String)
        let harness = try #require(request["harness"] as? String)
        let text = try #require(request["text"] as? String)
        let id = try #require(request["clientMessageId"] as? String)
        let client = S3RoutingClient()
        let registry = SessionRouteRegistry()
        registry.publish(SessionRouteBinding(computer: 0, harness: harness, session: session, route: .occipital), computerID: client.computerID)
        let sender = try #require(registry.gate(base: liveOccipitalTestSender(client: client, session: session), session: session, computerID: client.computerID))
        #expect(await sender.availability() == .available)
        #expect(try await sender.send(text, [], clientMessageID: id) == .delivered)
        let call = try #require(await client.calls.first)
        #expect(call.module == "occipital")
        #expect(call.method == "session.enqueue_user_message")
        try S3SendSamples.expectWireParams(call.params, toMatch: request)
    }


    @Test func aRoutedOutboxSendPrefersItsRegisteredClientOnItsOriginalComputer() async throws {
        let registeredClient = S3RoutingClient(computerID: "computer-A")
        let factoryClient = S3RoutingClient(computerID: "computer-A")
        let otherComputer = S3RoutingClient(computerID: "computer-B")
        let registry = SessionRouteRegistry()
        let session = "same-session"
        for client in [registeredClient, otherComputer] {
            registry.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: session, route: .occipital), computerID: client.computerID)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("core-sender-precedence-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory.appendingPathComponent("sent"))
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh())
        defer { outbox.stop() }
        var factoryRequests: [String?] = []
        await outbox.start(persistence: OutboxPersistence(directory: directory.appendingPathComponent("outbox"))) { session, computer in
            factoryRequests.append(computer)
            return liveOccipitalTestSender(client: factoryClient, session: session)
        }
        outbox.register(sender: liveOccipitalTestSender(client: otherComputer, session: session), session: session, computer: otherComputer.computerID, route: .occipital)
        let registered = SessionRouteOutboxSender(base: liveOccipitalTestSender(client: registeredClient, session: session), session: session, computerID: registeredClient.computerID, registry: registry)
        let record = SentMessage(text: "same client and computer")
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: registeredClient.computerID, attachments: [], sender: registered, store: store)
        #expect(await WatchTestSupport.eventually { !outbox.holds(recordID: record.id) })
        #expect(factoryRequests.isEmpty)
        #expect(await factoryClient.calls.isEmpty)
        #expect(await otherComputer.calls.isEmpty)
        let call = try #require(await registeredClient.calls.first)
        #expect(call.module == "occipital")
        #expect(call.params["session"] as? String == session)
        #expect(call.params["clientMessageId"] as? String == record.id)
        #expect(await registeredClient.calls.count == 1)
    }

    @Test func anOccipitalSendWithoutATargetHarnessNeverUsesTheAmbientHarness() async throws {
        let client = S3RoutingClient()
        let routed = try #require(ModuleRoutedClient.sessionSender(over: client))
        let sender = liveOccipitalTestSender(client: routed, session: "unknown-harness", route: .occipital, harness: nil)
        do {
            _ = try await sender.send("hello", [], clientMessageID: "id")
            Issue.record("A missing target harness fell back to the phone's harness")
        } catch { #expect(SendFailureDisposition(error) == .notEnqueued) }
        #expect(await client.calls.isEmpty)
    }

    @Test func anUnprovenRouteNeverDispatchesOrRefusesASend() async throws {
        let client = S3RoutingClient()
        let sender = SessionRouteSender(
            base: liveOccipitalTestSender(client: client, session: "head-session"),
            route: nil, lifetime: SessionRouteLifetime())
        #expect(await sender.availability() == .unknown)
        #expect(await sender.resolvedSender() == nil)
        do {
            _ = try await sender.send("hello", [], clientMessageID: "fixed-id")
            Issue.record("An unproven route dispatched")
        } catch {
            #expect(SendFailureDisposition(error) == .notEnqueued)
            #expect(SendProblem.forError(error, phoneIsOnline: true, at: Date()).kind == .waiting)
        }
        #expect(await client.calls.isEmpty)
    }

    @Test func theWorkerReaderRemainsReadOnlyWhileTheHeadSenderRoutesEnqueue() async throws {
        let client = S3RoutingClient()
        let reader = try #require(ModuleRoutedClient.sessionReader(over: client))
        let sender = try #require(ModuleRoutedClient.sessionSender(over: client))
        #expect(!reader.operations.contains("session.enqueue_user_message"))
        #expect(sender.operations == reader.operations.union([
            "session.enqueue_user_message", "session.stop", "upload.begin", "upload.chunk",
            "upload.status", "upload.finish", "upload.abort", "upload.place",
            "commands.list", "commands.preview", "commands.run", "session.chat_take_back",
        ]))
        do {
            _ = try await reader.call(method: "session.enqueue_user_message", params: [:])
            Issue.record("A read-only chat client forwarded an enqueue to prefrontal")
        } catch { #expect(SendFailureDisposition(error) == .notEnqueued) }
        _ = try await sender.call(method: "session.enqueue_user_message", params: [:])
        #expect(await client.calls.map(\.module) == ["occipital"])
    }

    // MARK: Conversation extraction




    // MARK: Producer siding



    // MARK: Send path

    @Test func sendingEnqueuesTheMessageForTheAgentSession() async throws {
        let client = RecordingChatClient()
        let sender = liveOccipitalTestSender(client: client, session: "ses_target")

        _ = try await sender.send("ship it")

        let calls = await client.calls
        #expect(calls.count == 1)
        #expect(calls.first?.method == "session.enqueue_user_message")
        #expect(calls.first?.session == "ses_target")
        #expect(calls.first?.text == "ship it")
    }

    /// The message's id reaches the wire as `clientMessageId`, so the computer
    /// can tell a repeat from a new message.
    @Test func sendingCarriesTheMessagesID() async throws {
        let client = RecordingChatClient()
        let sender = liveOccipitalTestSender(client: client, session: "ses_target")

        _ = try await sender.send("ship it", [], clientMessageID: "rec-1")

        #expect(await client.calls.first?.clientMessageID == "rec-1")
    }

    /// A receipt with a `duplicate` field shows that the conversation's
    /// computer keeps message ids, so `MessageDedupeEvidence` records the
    /// conversation as one whose dropped messages may be resent. A receipt
    /// without the field doesn't, and a send that carried no id records
    /// nothing at all.
    @Test func aReceiptCarryingDuplicateConfirmsItsConversation() async throws {
        let evidence = MessageDedupeEvidenceTests.fresh()
        let current = RecordingChatClient(reply: ["ok": true, "duplicate": false])
        _ = try await occipitalTestSender(current).enqueueUserMessage(
            session: "ses_current", text: "hello", clientMessageID: "rec-1",
            dedupeEvidence: evidence, harness: "opencode")
        #expect(await evidence.confirms(session: "ses_current", computer: nil))

        let older = RecordingChatClient(reply: ["ok": true, "effectId": "eff_1"])
        _ = try await occipitalTestSender(older).enqueueUserMessage(
            session: "ses_older", text: "hello", clientMessageID: "rec-2",
            dedupeEvidence: evidence, harness: "opencode")
        let olderConfirmed = await evidence.confirms(session: "ses_older", computer: nil)
        #expect(!olderConfirmed)

        _ = try await occipitalTestSender(current).enqueueUserMessage(
            session: "ses_without_id", text: "hello", dedupeEvidence: evidence, harness: "opencode")
        let withoutIDConfirmed = await evidence.confirms(session: "ses_without_id", computer: nil)
        #expect(!withoutIDConfirmed, "a send without an id was taken as evidence")
        #expect(await current.calls.last?.clientMessageID == nil)
    }

    /// Sending is offered only when the daemon's per-device catalog carries the
    /// operation, so the action is disabled up front rather than failing on use.
    @Test func availabilityFollowsTheDaemonCatalog() async {
        let permitted = liveOccipitalTestSender(
            client: CatalogChatClient(serves: true), session: "ses_target")
        #expect(await permitted.availability() == .available)

        let refused = liveOccipitalTestSender(
            client: CatalogChatClient(serves: false), session: "ses_target")
        #expect(await refused.availability() == .notPermitted)
    }

    /// The explanation must not name a cause the phone cannot know: an operation
    /// the daemon does not serve and one it has not granted to this device are
    /// indistinguishable from here.
    @Test func theRefusalExplanationClaimsNoCause() {
        let explanation = try! #require(AlfonChatAvailability.notPermitted.explanation)
        #expect(explanation.contains("not set up to receive messages from this device"))
        for claim in ["update", "newer", "old", "version"] {
            #expect(explanation.lowercased().contains(claim) == false,
                    "the explanation must not claim '\(claim)'")
        }
        #expect(AlfonChatAvailability.available.explanation == nil)
        #expect(AlfonChatAvailability.unknown.explanation == nil)
    }

    /// An undetermined availability still allows sending: a transient transport
    /// problem must not disable a feature that works.
    @Test func anUndeterminedAvailabilityStillAllowsSending() {
        #expect(AlfonChatAvailability.unknown.canSend)
        #expect(AlfonChatAvailability.available.canSend)
        #expect(AlfonChatAvailability.notPermitted.canSend == false)
    }

    // MARK: Reply outcomes
    //
    // The daemon answers a send with several shapes that need different
    // treatment: one is safe to send again, one must never be, and one is an
    // authorization state. They arrive as ordinary successful calls, so a client
    // that ignored the body would report every one of them as delivered.

    @Test func aSuccessfulReplyReadsAsDelivered() {
        let outcome = EnqueueMessageOutcome(reply: ["ok": true, "effectId": "eff_1"])
        #expect(outcome == .delivered)
        #expect(SendProblem.forOutcome(outcome, at: Date()) == nil)
    }

    /// A terminal failure must not invite a retry that cannot succeed.
    @Test func aTerminalFailureIsHeldRatherThanRetried() {
        let outcome = EnqueueMessageOutcome(reply: [
            "ok": false, "effectId": "eff_2", "code": "target_session_missing",
            "terminal": true, "error": "that session no longer exists",
        ])
        #expect(outcome == .terminalFailure(code: "target_session_missing",
                                            message: "that session no longer exists"))
        #expect(SendProblem.forOutcome(outcome, at: Date())?.kind == .refused)
    }

    /// A message that provably never left is the one case where sending again
    /// is both safe and necessary, so the outbox tries it again.
    @Test func aNotSentReplyIsTriedAgain() {
        let outcome = EnqueueMessageOutcome(reply: [
            "ok": false, "effectId": "eff_3", "code": "not_sent", "terminal": false,
        ])
        #expect(outcome == .notSent)
        #expect(SendProblem.forOutcome(outcome, at: Date())?.kind == .waiting)
    }

    /// Occipital checks this app's admission before it reads the session, so
    /// this refusal is the session's plan or its runner turning the message
    /// away. Retrying can't fix it, and it doesn't blame the phone's setup.
    @Test func anUnauthorizedReplyReadsAsTheRunnersRefusal() {
        let outcome = EnqueueMessageOutcome(reply: ["ok": false, "code": "enqueue_not_authorized"])
        #expect(outcome == .notAuthorized)
        let problem = SendProblem.forOutcome(outcome, at: Date())
        #expect(problem?.kind == .refused)
        #expect(problem?.explanation == "This Fonso's runner refused the message.")
    }

    /// An unrecognized shape must never read as delivered: claiming delivery on
    /// a reply this client does not understand is the one failure that loses a
    /// message without telling anyone.
    @Test func anUnrecognizedReplyFailsClosedRatherThanClaimingDelivery() {
        for reply in [["unexpected": "shape"] as Any, "a string" as Any, [1, 2] as Any] {
            let outcome = EnqueueMessageOutcome(reply: reply)
            #expect(outcome != .delivered)
            #expect(SendProblem.forOutcome(outcome, at: Date()) != nil)
        }
    }

    /// A send failure keeps the transport's own text, which is what makes a
    /// transport problem diagnosable.
    @Test func aSendFailureKeepsTheTransportText() async {
        let client = FailingChatClient(error: ManagementCallError(message: "noiseHandshake failed"))
        let sender = liveOccipitalTestSender(client: client, session: "ses_target")

        do {
            _ = try await sender.send("ship it")
            Issue.record("the send should have failed")
        } catch {
            #expect(shortError(error).contains("noiseHandshake"))
        }
    }

    // MARK: Fixtures

    private static var summary: BoardSummary {
        let raw: [String: Any] = ["harness": "opencode", "session": "ses_target", "displayName": "SUBC"]
        let data = try! JSONSerialization.data(withJSONObject: raw)
        return try! JSONDecoder().decode(BoardSummary.self, from: data)
    }

    private static func text(_ block: BoardBlock) -> String {
        if case let .text(props) = block.props { return props.text }
        return block.digest.title
    }

    static func chatBlock(id: String, text: String, producer: String?) -> BoardBlock {
        var props: [String: Any] = ["text": text]
        if let producer { props["producer"] = producer }
        let raw: [String: Any] = [
            "blockId": id, "lane": "chat", "kind": "text", "rev": 1,
            "props": props, "digest": ["title": text],
        ]
        let data = try! JSONSerialization.data(withJSONObject: raw)
        return try! JSONDecoder().decode(BoardBlock.self, from: data)
    }
}

// MARK: - Doubles

/// Serves one board whose lanes mix conversation and board state.
private struct ChatBoardClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let blocks: [[String: Any]] = [
            block(id: "c1", lane: "chat", text: "first from alfonso", producer: "tee"),
            block(id: "s1", lane: "status", text: "working"),
            block(id: "c2", lane: "chat", text: "reply from user", producer: "user"),
            block(id: "a1", lane: "artifacts", text: "a report"),
            block(id: "c3", lane: "chat", text: "second from alfonso", producer: "tee"),
        ]
        return try JSONSerialization.data(withJSONObject: [
            "roomId": "room_target",
            "sessionId": "ses_target",
            "vocabulary": "v1",
            "servedSeq": 1,
            "lanes": ["chat", "status", "artifacts"],
            "blocks": blocks,
        ])
    }

    private func block(id: String, lane: String, text: String, producer: String? = nil) -> [String: Any] {
        var props: [String: Any] = ["text": text]
        if let producer { props["producer"] = producer }
        return [
            "blockId": id, "lane": lane, "kind": "text", "rev": 1,
            "props": props, "digest": ["title": text],
        ]
    }
}

/// Records what reached the wire, so the send assertion is about the call the
/// daemon would actually receive.
private actor RecordingChatClient: ManagementClient {
    struct Call {
        let method: String
        let session: String?
        let text: String?
        let clientMessageID: String?
    }

    private(set) var calls: [Call] = []
    /// The reply every call gets.
    private let reply: Data

    init(reply: [String: any Sendable] = ["ok": true]) {
        self.reply = try! JSONSerialization.data(withJSONObject: reply)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(
            method: method,
            session: params["session"] as? String,
            text: params["text"] as? String,
            clientMessageID: params["clientMessageId"] as? String))
        return reply
    }
}

private struct FailingChatClient: ManagementClient {
    let error: any Error

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw error
    }
}

/// Answers catalog lookups the way a daemon does for a device that has, or has
/// not, been granted the operation.
private struct CatalogChatClient: ManagementClient {
    let serves: Bool

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true])
    }

    func isOperationAvailable(_ method: String) async -> Bool { serves }
}


/// The send rule must be ENFORCED where the effect happens, not only expressed
/// by a disabled button.
///
/// A `.disabled()` modifier lives inside a view body that only SwiftUI
/// evaluates, so a rule enforced there alone is invisible to every test —
/// deleting it leaves the suite green while the app sends messages it should
/// have refused. These assert the predicate the send path itself consults.
@MainActor
struct SendGuardTests {

    /// A device the daemon has not authorized may not send, whatever else is true.
    @Test func anUnauthorizedDeviceMayNotSend() {
        #expect(AlfonChatViewController.maySend(
            availability: .notPermitted, isSending: false, draft: "ship it") == false)
    }

    /// A send already in flight blocks another, so one tap cannot become two
    /// messages while the first is still settling.
    @Test func aSendInFlightBlocksAnother() {
        #expect(AlfonChatViewController.maySend(
            availability: .available, isSending: true, draft: "ship it") == false)
    }

    /// Whitespace is not a message. Sending one would wake an alfonso with
    /// nothing to answer.
    @Test func whitespaceIsNotSendable() {
        for blank in ["", "   ", "\n", "  \n\t "] {
            #expect(AlfonChatViewController.maySend(
                availability: .available, isSending: false, draft: blank) == false,
                    "a draft of only whitespace must not be sendable")
        }
    }

    /// And the permitting case genuinely permits — without this the guard could
    /// be satisfied by refusing everything, which no other assertion here would
    /// notice.
    @Test func anAuthorizedDeviceWithRealTextMaySend() {
        #expect(AlfonChatViewController.maySend(
            availability: .available, isSending: false, draft: "ship it"))
        // Undetermined availability also sends: a transport hiccup while asking
        // must not disable a composer that works.
        #expect(AlfonChatViewController.maySend(
            availability: .unknown, isSending: false, draft: "ship it"))
    }
}


/// The rule must be enforced where the effect happens.
///
/// Asserting that an error came back is not enough: a broken implementation
/// that performs the send and THEN reports an error passes every
/// returned-error assertion. These assert THE CALL WAS NEVER MADE.
@MainActor
struct SendBoundaryEnforcementTests {

    /// Counts what actually reached the wire, so a refusal can be checked by its
    /// absence rather than by what was returned.
    private final class CountingClient: ManagementClient, @unchecked Sendable {
        private(set) var enqueueCalls = 0

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == LiveAlfonChatSender.operation { enqueueCalls += 1 }
            return try JSONSerialization.data(withJSONObject: ["ok": true])
        }
    }

    /// An empty message never reaches the daemon \u2014 asserted by the call count,
    /// not by the error.
    @Test func anEmptyMessageNeverReachesTheDaemon() async {
        let client = CountingClient()
        let sender = liveOccipitalTestSender(client: client, session: "ses_target")

        for blank in ["", "   ", "\n\t "] {
            _ = try? await sender.send(blank)
        }
        #expect(client.enqueueCalls == 0, "an empty message must not be sent")
    }

    /// And a real message DOES reach it, so the guard cannot be satisfied by
    /// refusing everything \u2014 which the assertion above alone would not catch.
    @Test func arealMessageDoesReachTheDaemon() async throws {
        let client = CountingClient()
        let sender = liveOccipitalTestSender(client: client, session: "ses_target")

        _ = try await sender.send("ship it")
        #expect(client.enqueueCalls == 1)
    }
}


/// A second send while the first is still on its way must not reach the
/// computer.
///
/// The composer disables its button during a send, but a rule kept only in the
/// view can't be reached by a test, so deleting it would leave the suite green.
/// It matters because a computer running an older version ignores the message
/// id, and would deliver the repeat as a second message to the agent.
struct ConcurrentSendTests {

    /// Counts calls that reached the wire and holds the first one open, so a
    /// second send overlaps it exactly as a double tap would.
    private actor GateKeeper {
        private(set) var calls = 0
        private var release: CheckedContinuation<Void, Never>?

        func record() { calls += 1 }

        /// Holds only the FIRST call. A later one returns at once, so a missing
        /// guard shows up as an extra call rather than as a hang: the second
        /// send would otherwise block on a continuation nobody resumes, and the
        /// test would time out instead of reporting what went wrong.
        func hold() async {
            guard calls == 1 else { return }
            await withCheckedContinuation { continuation in
                release = continuation
            }
        }

        func open() {
            release?.resume()
            release = nil
        }
    }

    private struct HoldingClient: ManagementClient {
        let gate: GateKeeper

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            await gate.record()
            await gate.hold()
            return try JSONSerialization.data(withJSONObject: ["ok": true])
        }
    }

    @Test func aSecondSendDuringAnInflightSendNeverReachesTheWire() async throws {
        let gate = GateKeeper()
        let sender = liveOccipitalTestSender(client: HoldingClient(gate: gate), session: "ses_x")

        // The first send blocks inside the client, mid-flight.
        let first = Task { try await sender.send("first") }
        // Wait until it is genuinely on the wire rather than merely scheduled;
        // otherwise the second send might win the race for a reason unrelated
        // to the guard.
        while await gate.calls == 0 { await Task.yield() }

        // The sender rejects this before sending anything, so the outbox
        // treats it as a message that never left, not as one that may have
        // arrived.
        let refusal = await #expect(throws: UndispatchedCallError.self) {
            try await sender.send("second")
        }
        #expect(refusal.map { SendFailureDisposition($0) } == .notEnqueued)
        let reached = await gate.calls
        #expect(reached == 1, "the second send reached the wire; \(reached) calls were made")

        await gate.open()
        _ = try await first.value
    }

    /// And a send after the first completes is allowed — without this the guard
    /// could be satisfied by refusing every send after the first, forever.
    @Test func aSendAfterTheFirstCompletesIsAllowed() async throws {
        let gate = GateKeeper()
        let sender = liveOccipitalTestSender(client: HoldingClient(gate: gate), session: "ses_x")

        let first = Task { try await sender.send("first") }
        while await gate.calls == 0 { await Task.yield() }
        await gate.open()
        _ = try await first.value

        let second = Task { try await sender.send("second") }
        while await gate.calls < 2 { await Task.yield() }
        await gate.open()
        _ = try await second.value

        let reached = await gate.calls
        #expect(reached == 2, "the later send should have reached the wire")
    }
}

/// Copied from `crates/thalamus-app-reader/test-vectors/` in the `thalamus`
/// repository. Its phone-reader-broca-echo-v1 and
/// phone-reader-broca-sends-v1 tags pin commits ca05917c7f26 and 6139bc1ff respectively.
/// Thalamus's phone-reader-no-runner-v1 tag (object 437bc92b) pins
/// 735738bb1c7d1dce04d736fb77f68f6d1a85c2be.
private enum S3SendSamples {
    static func expectWireParams(_ params: [String: any Sendable], toMatch request: [String: Any]) throws {
        let phoneSession = request["sessionId"] as? String ?? "phone-session"
        let callerDirectory = request["callerDirectory"] as? String ?? "/phone"
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: phoneSession, callerDirectory: callerDirectory,
            method: "session.enqueue_user_message")
        let actual = try #require(JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
        var expected = request
        // These send recordings predate the phone's explicit steer mode.
        expected["mode"] = "steer"
        expected["sessionId"] = phoneSession
        expected["callerDirectory"] = callerDirectory
        #expect(Set(actual.keys) == ["harness", "session", "text", "clientMessageId", "sessionId", "callerDirectory", "mode"])
        #expect(actual as NSDictionary == expected as NSDictionary)
    }

    static func folder(_ set: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(set)")
    }
    static func data(_ set: String, _ file: String) throws -> Data {
        try Data(contentsOf: folder(set).appendingPathComponent(file))
    }
    static func body(_ set: String, _ file: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data(set, file), method: "session.enqueue_user_message")
    }
    static func object(_ set: String, _ file: String) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: body(set, file))
        return try #require(JSONKeyNormalizer.camelize(raw) as? [String: Any])
    }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
struct AlfonChatSendSampleTests {
    @Test(arguments: [
        ("phone-reader-broca-echo-v1", "0f548590e0707a956e31e0389abbb76f4724036224bff2c3225a1cd18cf0e9a2", 12, "f2ff649f8b2c600bbc0ef00cb81d204d7f992b1eaff3031cbd32619724dd1d27"),
        ("phone-reader-broca-sends-v1", "f67cfa8b5bf03cece3c9b6463b1a3fad45d152ef9ff84c2715dccfcad76d4bd1", 20, "d0cd3ea0c5808df852ddb759a108a90e5c0a78a02208c143f91a2abc0cda67d5"),
        ("phone-reader-no-runner-v1", "0aa061805aa3827ee434d63c22cc2a23ff63d3c64a89bb7f8ec555abfeb7c0e5", 33, "445f0cfc1ef3b924ab11bd7281eaef1ad8b37570039146ca54348bd7e7f799de"),
    ])
    func everyProducerFileMatchesThePinnedManifest(_ set: String, _ digest: String, _ count: Int, _ readmeDigest: String) throws {
        let manifest = try S3SendSamples.data(set, "SHA256SUMS")
        #expect(S3SendSamples.digest(manifest) == digest)
        #expect(S3SendSamples.digest(try S3SendSamples.data(set, "README.md")) == readmeDigest)
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == count)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(S3SendSamples.digest(try S3SendSamples.data(set, String(fields[1]))) == String(fields[0]))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: S3SendSamples.folder(set).path)
        #expect(Set(files) == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @Test func recordedSendsAndEchoReplayThroughTheSenderAndTimeline() async throws {
        for (set, requestFile, receiptFile, pageFile, rowID) in [
            ("phone-reader-broca-echo-v1", "06-new-send-receipt.request.json", "06-new-send-receipt.json", "07-new-newest-page-after-send.json", "m8"),
            ("phone-reader-broca-sends-v1", "04-send-receipt.request.json", "04-send-receipt.json", "05-newest-page-after-send.json", "m12"),
        ] {
            let request = try #require(JSONSerialization.jsonObject(with: S3SendSamples.data(set, requestFile)) as? [String: Any])
            let id = try #require(request["clientMessageId"] as? String)
            let text = try #require(request["text"] as? String)
            let session = try #require(request["session"] as? String)
            let client = S3RoutingClient(reply: try S3SendSamples.body(set, receiptFile))
            let harness = try #require(request["harness"] as? String)
            let registry = SessionRouteRegistry()
            registry.publish(SessionRouteBinding(computer: 0, harness: harness, session: session, route: .occipital), computerID: client.computerID)
            let sender = try #require(registry.gate(base: liveOccipitalTestSender(client: client, session: session), session: session, computerID: client.computerID))
            #expect(try await sender.send(text, [], clientMessageID: id) == .delivered)
            let call = try #require(await client.calls.first)
            #expect(call.module == "occipital")
            try S3SendSamples.expectWireParams(call.params, toMatch: request)
            let page = AgentTranscriptDecoder.decode(try S3SendSamples.object(set, pageFile))
            let row = try #require(page.messages.first { $0.messageID == rowID })
            #expect(row.isFromUser)
            #expect(row.clientMessageID == (set.contains("echo") ? id : nil))
            if set.contains("echo") {
                var record = SentMessage(id: id, text: text, sentAt: Date(timeIntervalSince1970: 1))
                record.attachments = [SentAttachment(filename: "photo.png", mime: "image/png", encodedByteCount: 1, thumbnail: Data([7]))]
                record.deliveredAt = record.sentAt
                let sorted = page.messages.sorted { $0.ordinal < $1.ordinal }
                let entries = try await ChatScreenSupport.drawnRows(ChatListSample.page(sorted), sent: [record])
                let turns = entries.compactMap { entry -> AgentTranscriptMessage? in
                    if case .turn(let turn) = entry { return turn }
                    return nil
                }
                let echoed = try #require(turns.first { $0.messageID == rowID })
                #expect(echoed.localPreviews == [Data([7])])
                #expect(turns.count { $0.messageID == rowID } == 1)
                #expect(entries.allSatisfy { $0.sentRecord == nil })
            }
        }
    }

    @Test func recordedRefusalUsesItsCodeNotItsWording() throws {
        let raw = try S3SendSamples.data("phone-reader-broca-sends-v1", "07-send-after-run-ended.json")
        let object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(EnqueueMessageOutcome(reply: object) == .terminalFailure(code: "task_paused", message: nil))
        var changed = object
        changed["message"] = "accepted and delivered"
        #expect(EnqueueMessageOutcome(reply: changed) == .terminalFailure(code: "task_paused", message: nil))
        do {
            _ = try FedManagementClient.decodeReply(body: raw, method: "session.enqueue_user_message")
            Issue.record("Refusal was read as a receipt")
        } catch {
            #expect((error as? ManagementCallError)?.code == "task_paused")
        }
    }

    @Test func recordedPagesAndDetailsFromBothSendSetsReplayThroughPhoneDecoders() throws {
        for set in ["phone-reader-broca-echo-v1", "phone-reader-broca-sends-v1"] {
            let files = try FileManager.default.contentsOfDirectory(atPath: S3SendSamples.folder(set).path)
            for file in files where file.hasSuffix(".json") && !file.hasSuffix(".request.json") {
                if file.contains("page") {
                    let page = AgentTranscriptDecoder.decode(try S3SendSamples.object(set, file))
                    #expect(!page.messages.isEmpty)
                    #expect(page.messages.allSatisfy { $0.messageID != nil })
                    #expect(Set(page.messages.map(\.ordinal)).count == page.messages.count)
                } else if file.contains("details") {
                    let details = try WorkSessionDetails.decode(S3SendSamples.body(set, file))
                    #expect(details.model != nil)
                }
            }
        }
    }

    @Test func routeHintsSurviveTopLevelAndNestedRefusalDecoding() throws {
        let bytes = try S3SendSamples.data("phone-reader-no-runner-v1", "04-head-send.refusal.json")
        let refusal = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let nested = try JSONSerialization.data(withJSONObject: ["error": refusal])
        for data in [bytes, nested] {
            do {
                _ = try FedManagementClient.decodeReply(body: data, method: "session.enqueue_user_message")
                Issue.record("A route refusal was read as a receipt")
            } catch {
                #expect((error as? ManagementCallError)?.routeHint == .runner(nil))
                #expect(error.managementCode == "not_found")
                #expect(SendFailureDisposition(error) == .notEnqueued)
            }
        }
        #expect(ManagementRouteHint.decode(["runner": "thalamus-harness"]) == .runner("thalamus-harness"))
        #expect(ManagementRouteHint.decode(["runner": 7]) == nil)
        #expect(ManagementRouteHint.decode([:]) == nil)
    }
}

private actor S3RoutingClient: ModuleRoutingClient {
    struct Call: Sendable {
        let method: String
        let module: String?
        let params: [String: any Sendable]
    }
    nonisolated let computerID: String?
    private let reply: Data
    private(set) var calls: [Call] = []
    init(reply: Data = Data(#"{"ok":true}"#.utf8), computerID: String? = "s3-computer") {
        self.reply = reply
        self.computerID = computerID
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, module: nil, params: params))
        return reply
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        calls.append(Call(method: method, module: module, params: params))
        return reply
    }
    func isOperationAvailable(_ method: String) async -> Bool { false }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { module == "occipital" }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        throw ManagementCallError(message: "unused watch")
    }
}
