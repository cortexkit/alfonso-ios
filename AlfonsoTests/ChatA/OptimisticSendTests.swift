import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A sender that can be held open, so a test can observe the moment BETWEEN a
/// message being committed to and the daemon accepting it.
///
/// That window is the whole subject here: the point of recording a message
/// before delivery is that it is visible during this interval, and a test that
/// only looks after the call returns cannot tell an optimistic record from the
/// confirmed one that replaced it.
private actor HeldSender: AlfonChatSender {
    private var outcome: EnqueueMessageOutcome
    private var thrown: Error?
    private var release: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    private(set) var didEnter = false

    init(outcome: EnqueueMessageOutcome = .delivered, thrown: Error? = nil) {
        self.outcome = outcome
        self.thrown = thrown
    }

    nonisolated func availability() async -> AlfonChatAvailability {
        .available
    }

    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID _: String) async throws
        -> EnqueueMessageOutcome
    {
        didEnter = true
        entered?.resume()
        entered = nil
        await withCheckedContinuation { release = $0 }
        if let thrown { throw thrown }
        return outcome
    }

    /// Waits until the send has ACTUALLY begun.
    ///
    /// Without this the test asserts against a race it usually loses: the send
    /// may not have entered the sender yet, so "the record exists" would be true
    /// for the wrong reason.
    func waitUntilSending() async {
        guard !didEnter else { return }
        await withCheckedContinuation { entered = $0 }
    }

    func finish() {
        release?.resume()
        release = nil
    }
}

@MainActor
struct OptimisticSendTests {

    private func store() -> SentMessageStore {
        SentMessageStore(
            directory: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    /// The message is recorded while the send is still in flight.
    @Test func themessageIsVisibleBeforeTheDaemonAnswers() async {
        let sender = HeldSender()
        let store = store()
        let session = "ses_optimistic"

        let sending = Task {
            let record = SentMessage(text: "hello")
            _ = await store.append(record, forSession: session)
            _ = try? await sender.send("hello", [])
        }
        await sender.waitUntilSending()

        let visible = await store.messages(forSession: session)
        #expect(visible.map(\.text) == ["hello"], """
            the message was not recorded until the daemon answered, so the \
            conversation stays empty for the whole round trip while the reader \
            watches a spinner
            """)

        await sender.finish()
        _ = await sending.value
    }

    /// A refusal takes the record back.
    ///
    /// Recording before delivery buys immediacy at the cost of having to retract,
    /// and the retraction is the half that keeps the store honest: it is a record
    /// of what THIS DEVICE sent, and a record of something that never arrived is
    /// worse than no record at all.
    @Test func arefusalRemovesTheRecord() async {
        let store = store()
        let session = "ses_refused"
        let record = SentMessage(text: "not delivered")
        _ = await store.append(record, forSession: session)

        let after = await store.remove(id: record.id, forSession: session)

        #expect(after.isEmpty, """
            a refused message stayed in the conversation, so the screen shows a \
            message the alfonso never received
            """)
        let reread = await store.messages(forSession: session)
        #expect(reread.isEmpty, "the retraction was not persisted")
    }

    /// Retracting one message leaves the others alone.
    @Test func aretractionTakesOnlyItsOwnMessage() async {
        let store = store()
        let session = "ses_mixed"
        let first = SentMessage(text: "landed")
        let second = SentMessage(text: "refused")
        _ = await store.append(first, forSession: session)
        _ = await store.append(second, forSession: session)

        let after = await store.remove(id: second.id, forSession: session)

        #expect(after.map(\.text) == ["landed"], """
            the retraction removed more than the message it was given, so \
            earlier messages disappear when a later one is refused
            """)
    }
}

/// Whether a failed send hands the words back, decided by what the failure
/// proves about the daemon's queue.
///
/// Handing a message back that the daemon DID queue invites a resend, and the
/// daemon cannot recognise a repeat, so the agent receives it twice. Each group
/// below has a case that retracts and a case that must not.
struct SendFailureDispositionTests {

    /// A reply from the daemon saying no is proof the message was not queued; a
    /// message-only error proves nothing, because a reply that arrived but could
    /// not be read produces the same type.
    @Test func daemonRefusalsRetractButACodelessErrorDoesNot() {
        #expect(SendFailureDisposition(ManagementCallError(
            message: "session.enqueue_user_message: invalid_request: refused",
            code: "invalid_request")) == .notEnqueued)
        #expect(SendFailureDisposition(
            FedFailure.moduleError(code: "invalid_request")) == .notEnqueued)
        #expect(SendFailureDisposition(ManagementCallError(
            message: "session.enqueue_user_message: fed result body was not a JSON object"))
            == .unknown)
    }

    /// Failing before the call was dispatched retracts; the same transport error
    /// raised while waiting for the reply does not.
    @Test func anUndispatchedFailureRetractsButTheSameBareErrorDoesNot() {
        #expect(SendFailureDisposition(
            UndispatchedCallError(FedFailure.disconnected)) == .notEnqueued)
        #expect(SendFailureDisposition(AttachmentUploadError.expired) == .notEnqueued)
        #expect(SendFailureDisposition(FedFailure.disconnected) == .unknown)
    }

    /// Admission, catalog and dial failures happen before a request exists,
    /// and a QR pairing session carries no requests at all; an indeterminate
    /// mutation or a cancelled wait may follow one that left.
    @Test func admissionCatalogAndDialFailuresRetractButIndeterminateOnesDoNot() {
        for failure: FedFailure in [
            .admissionQueueFull, .admissionQueueTimedOut, .catalogTargetUnavailable,
            .allCandidatesFailed([]), .noEligibleCandidates([]),
            .candidateTimedOut(stage: .carrierConnect),
            .pairingNotAccepted(reason: .declined),
        ] {
            #expect(SendFailureDisposition(failure) == .notEnqueued, "\(failure)")
        }
        #expect(SendFailureDisposition(FedFailure.indeterminateMutation) == .unknown)
        #expect(SendFailureDisposition(CancellationError()) == .unknown)
    }

    /// A reply that arrived but could not be decoded may describe a queued
    /// message, so it does not retract.
    @Test func apostReplyDecodeFailureDoesNotRetract() throws {
        let decodeFailure: Error
        do {
            _ = try JSONSerialization.jsonObject(with: Data("not json".utf8))
            Issue.record("the fixture bytes decoded")
            return
        } catch {
            decodeFailure = error
        }
        #expect(SendFailureDisposition(decodeFailure) == .unknown)
    }
}

/// The marker for a call that failed before being sent changes nothing a retry
/// classifier sees.
struct UndispatchedCallErrorTransparencyTests {

    private let samples: [Error] = [
        FedFailure.moduleError(code: "unauthorized", message: "not a member"),
        FedFailure.moduleError(code: "busy"),
        FedFailure.catalogTargetUnavailable,
        FedFailure.allCandidatesFailed([]),
        ManagementCallError(message: "refused for good", isPermanent: true),
        ManagementCallError(message: "session.enqueue_user_message: invalid_request: no",
                            code: "invalid_request"),
        ManagementCallError(message: "Could not reach your computer."),
        AttachmentUploadError.expired,
        AttachmentUploadError.rejected("attachment_digest_mismatch"),
    ]

    @Test func permanentRefusalIsClassifiedAsTheBareError() {
        for error in samples {
            #expect(ManagementCallError.isPermanentRefusal(UndispatchedCallError(error))
                == ManagementCallError.isPermanentRefusal(error), "\(error)")
        }
        // Both answers occur in the samples, so the comparison is not trivially
        // equal on a classifier that always answers the same.
        #expect(samples.contains { ManagementCallError.isPermanentRefusal($0) })
        #expect(samples.contains { !ManagementCallError.isPermanentRefusal($0) })
    }

    @Test func cancellationAndCodeLookThroughTheMarker() {
        #expect(UndispatchedCallError(CancellationError()).isCancellation)
        #expect(UndispatchedCallError(ManagementCallError(message: "x", code: "busy")).code == "busy")
        let twice = UndispatchedCallError(UndispatchedCallError(FedFailure.disconnected))
        #expect(twice.underlying as? FedFailure == .disconnected, "the marker nested itself")
    }
}

/// Where the not-sent marker is applied: only before the message call begins.
struct UndispatchedMarkingTests {

    /// A client whose every call fails as a dropped session does.
    private actor DroppingClient: ManagementClient {
        private(set) var methods: [String] = []

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            methods.append(method)
            throw FedFailure.disconnected
        }

        func uploadPayloadLimit() async throws -> Int { 1_048_576 }

        func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                        dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
            try await call(method: method, params: params)
        }
    }

    /// An attachment that fails to upload means the message call never started.
    @Test func astagingFailureIsMarkedAsNeverSent() async {
        let client = DroppingClient()
        let attachment = MessageAttachment(
            mime: "image/png", filename: "a.png", data: Data([1, 2, 3]))

        await #expect(throws: UndispatchedCallError.self) {
            _ = try await occipitalTestSender(client).enqueueUserMessage(
                session: "ses_staging", text: "caption", attachments: [attachment], harness: "opencode")
        }
        #expect(await client.methods.contains(FedOperation.uploadBegin.rawValue))
        #expect(await client.methods.contains(FedOperation.sessionEnqueueUserMessage.rawValue)
            == false, "the fixture reached the message call, so staging was not exercised")
    }

    /// The same failure from the message call itself may follow a request that
    /// left, so it stays unmarked.
    @Test func amessageCallFailureIsNotMarked() async {
        let client = DroppingClient()
        do {
            _ = try await occipitalTestSender(client).enqueueUserMessage(
                session: "ses_plain", text: "hello", harness: "opencode")
            Issue.record("the dropping client let a send succeed")
        } catch {
            #expect((error is UndispatchedCallError) == false)
            #expect(SendFailureDisposition(error) == .unknown)
            #expect(await client.methods == [FedOperation.sessionEnqueueUserMessage.rawValue])
        }
    }

    /// A client that cannot even connect fails before anything is sent. The
    /// computer has no key, so connecting fails locally without touching the
    /// network.
    @Test func afailureToConnectIsMarkedAsNeverSent() async throws {
        let client = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home-mac"), account: FedSettings())
        do {
            _ = try await client.call(
                method: FedOperation.sessionEnqueueUserMessage.rawValue, params: ["text": "hi"])
            Issue.record("a client with no peer key completed a call")
        } catch {
            #expect(error is UndispatchedCallError, "connect failure arrived unmarked: \(error)")
            #expect(SendFailureDisposition(error) == .notEnqueued)
        }
    }
}

/// What the chat screen does with a send that fails, observed through the sent
/// message store and the saved draft.
@MainActor
@Suite(.serialized)
struct SendFailureScreenTests {

    private actor ThrowingSender: AlfonChatSender {
        let error: any Error
        private var sent = false
        /// Availability checks made after the send failed. The screen starts one
        /// after it has finished handling the failure, so it marks the moment the
        /// outcome can be read.
        private(set) var rechecks = 0

        init(_ error: any Error) { self.error = error }

        func availability() async -> AlfonChatAvailability {
            if sent { rechecks += 1 }
            return .available
        }

        func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID _: String) async throws
            -> EnqueueMessageOutcome
        {
            sent = true
            throw error
        }
    }

    private struct EmptyTranscriptClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "messages": [[String: Any]](),
                "emptyReason": "empty",
                "acceptsAttachments": false,
                "acceptedMimeTypes": [String](),
            ])
        }
    }

    private func descendant<T: UIView>(
        of type: T.Type, identifiedBy identifier: String, in root: UIView
    ) -> T? {
        if let match = root as? T, match.accessibilityIdentifier == identifier { return match }
        for child in root.subviews {
            if let match = descendant(of: type, identifiedBy: identifier, in: child) { return match }
        }
        return nil
    }

    private func eventually(_ predicate: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// What the screen and the outbox hold once a failed send is handled.
    private struct Outcome {
        let records: [String]
        let draft: String
        /// Whether the outbox still holds the message.
        let held: Bool
        /// The mark the conversation shows on the message now.
        let problem: SendProblem.Kind?
        /// Whether the message's row draws the mark.
        let rowShowsMark: Bool
    }

    /// Sends "hello" through a screen whose sender fails with `error`, and
    /// returns what the store, the saved draft and the outbox hold once the
    /// failure is handled.
    private func sendFailing(with error: any Error) async throws -> Outcome {
        let session = "ses_send_failure_\(UUID().uuidString)"
        ChatCompositionCache.shared.setDraft("hello", for: session)
        defer { ChatCompositionCache.shared.removeComposition(for: session) }
        let sender = ThrowingSender(error)
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        // Its own outbox, whose next try is an hour away, so the test reads
        // the state the first failure leaves.
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        defer { outbox.stop() }
        let controller = AlfonChatViewController(
            agentLabel: "Test agent", session: session, sender: sender,
            client: EmptyTranscriptClient(), harness: ConversationHarness.chat, levelWiring: .fixture(), store: store,
            outbox: outbox)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        controller.loadViewIfNeeded()
        controller.view.layoutIfNeeded()

        let ready = await eventually {
            descendant(
                of: UIButton.self, identifiedBy: "message-composer-send",
                in: controller.composerSearchRoot)?
                .isEnabled == true
        }
        try #require(ready, "the send control never became available")
        let send = try #require(
            descendant(
                of: UIButton.self, identifiedBy: "message-composer-send",
                in: controller.composerSearchRoot))
        send.sendActions(for: .touchUpInside)
        let handled = await eventually { await sender.rechecks > 0 }
        try #require(handled, "the failed send was never handled")

        let records = await store.messages(forSession: session)
        let id = try #require(records.first?.id)
        let problem = outbox.visibleProblem(for: id)?.kind
        let markInRow: @MainActor () -> Bool = {
            descendant(
                of: SendProblemMarkButton.self,
                identifiedBy: SendProblemMarkButton.accessibilityID,
                in: controller.view) != nil
        }
        // A marked message gets its row redrawn on the next layout, so that is
        // waited for; an unmarked one is read as it is.
        let rowShowsMark = problem == nil ? markInRow() : await eventually { markInRow() }
        return Outcome(
            records: records.map(\.text),
            draft: ChatCompositionCache.shared.composition(for: session).draft,
            held: outbox.holds(recordID: id),
            problem: problem,
            rowShowsMark: rowShowsMark)
    }

    /// A connection that drops while waiting for the reply leaves the message on
    /// screen and does not offer the words for a second send. It goes out again
    /// by itself under the same id, so it isn't marked as one that may be lost.
    @Test func adroppedReplyKeepsTheMessageAndDoesNotRestoreTheDraft() async throws {
        let outcome = try await sendFailing(with: FedFailure.disconnected)
        #expect(outcome.records == ["hello"], """
            a send that may have reached the daemon was taken back, inviting a \
            resend that delivers the message twice
            """)
        #expect(outcome.draft.isEmpty, "the words were handed back for a second send")
        #expect(outcome.held, "the message is not sent again")
        #expect(outcome.problem != .uncertain && outcome.problem != .refused)
    }

    /// A message that never left stays on screen and waits for its next try,
    /// rather than going back into the composer for the reader to send again.
    @Test func amessageThatNeverLeftStaysAndIsTriedAgain() async throws {
        let outcome = try await sendFailing(
            with: UndispatchedCallError(FedFailure.disconnected))
        #expect(outcome.records == ["hello"], "a message that never left was taken off the screen")
        #expect(outcome.draft.isEmpty, "the words went back to the composer instead of being retried")
        #expect(outcome.held, "the outbox let go of a message that never left")
        #expect(outcome.problem == nil, "a message was marked the moment its first try failed")
    }

    /// A refusal marks the message at once, with the mark drawn in its row.
    @Test func arefusedMessageIsMarkedInItsRow() async throws {
        let outcome = try await sendFailing(
            with: ManagementCallError(message: "bad part", code: "invalid_request"))
        #expect(outcome.records == ["hello"])
        #expect(outcome.draft.isEmpty)
        #expect(outcome.problem == .refused)
        #expect(outcome.rowShowsMark, "a refused message was not marked in its row")
    }
}
