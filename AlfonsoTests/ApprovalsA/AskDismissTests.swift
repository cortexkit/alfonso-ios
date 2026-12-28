import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Dismissing a stale ask: the confirmation, the wire call, and the outcomes the
/// daemon can answer with.
@MainActor
struct AskDismissTests {
    // MARK: The confirming tap

    /// The first tap must send NOTHING. Asserted by counting calls that reached
    /// the client rather than by inspecting the returned value: an
    /// implementation that dismisses and then reports failure passes any
    /// assertion about the result, and fails this one.
    @Test func aSingleTapArmsWithoutDismissing() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(client.dismissCalls == 0, "the first tap must not reach the daemon")
        #expect(model.isDismissalArmed(requestID: "ask_stale", expectedRevision: 1))
    }

    @Test func theSecondTapDismisses() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled)
        #expect(client.dismissCalls == 1)
        #expect(model.isDismissalArmed(requestID: "ask_stale", expectedRevision: 1) == false)
    }

    /// Arming a dismissal must clear an armed answer, or two actions are armed at
    /// once and a single tap could fire either.
    @Test func armingADismissalClearsAnArmedAnswer() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        model.armAnswer("Ship it", requestID: "ask_stale", expectedRevision: 1)
        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(model.isArmed("Ship it", requestID: "ask_stale", expectedRevision: 1) == false)
        #expect(model.isDismissalArmed(requestID: "ask_stale", expectedRevision: 1))
    }

    @Test func armingAnAnswerClearsAnArmedDismissal() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        model.armAnswer("Ship it", requestID: "ask_stale", expectedRevision: 1)

        #expect(model.isDismissalArmed(requestID: "ask_stale", expectedRevision: 1) == false)
    }

    /// Leaving the screen must disarm, or returning later and tapping once
    /// dismisses immediately.
    @Test func leavingTheScreenDisarmsADismissal() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        model.disarmAnswer()

        #expect(model.isDismissalArmed(requestID: "ask_stale", expectedRevision: 1) == false)
    }

    // MARK: Availability

    /// A device the daemon does not offer dismissal to must send nothing, even
    /// on a confirmed second tap. Otherwise the control invites a deliberate
    /// double tap and answers with a transport error that reads as temporary.
    @Test func aDeviceWithoutTheGrantSendsNothing() async throws {
        let client = DismissFixtureClient(reply: ["ok": true], operationAvailable: false)
        let model = AskListViewModel(client: client)
        await model.refreshDismissAvailability()

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(client.dismissCalls == 0, "an ungranted dismissal must not reach the wire")
        #expect(model.dismissAvailability == .notPermitted)
    }

    /// An unresolved catalog must NOT disable the control: a transient inability
    /// to answer the question is not a refusal, and the daemon still refuses at
    /// the wire if it means to.
    @Test func anUnresolvedCatalogLeavesDismissalOffered() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        #expect(model.dismissAvailability == .unknown)
        #expect(model.dismissAvailability.isPermitted)
    }

    // MARK: The wire call

    /// The daemon scopes a dismissal by the asking session, so without one the
    /// call must not be attempted: a guessed value either fails as not-found or
    /// addresses a different agent's record.
    @Test func anAskWithNoAskerIsNotDismissed() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: nil, expectedRevision: 1)

        #expect(settled == false)
        #expect(client.dismissCalls == 0, "nothing may be sent without an asker session")
        #expect(model.status.isFailure)
    }

    @Test func theCallCarriesTheRequestAndItsAsker() async throws {
        let client = DismissFixtureClient(reply: ["ok": true])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(client.lastParams?["requestID"] as? String == "ask_stale")
        #expect(client.lastParams?["askerSessionID"] as? String == "ses_asker")
    }

    // MARK: Outcomes

    /// An answer that landed first must NOT be erased, and the surface must say
    /// so rather than reporting a dismissal that did not happen.
    @Test func anAlreadyAnsweredAskReportsTheAnswerStanding() async throws {
        let client = DismissFixtureClient(reply: ["ok": false, "code": "already_answered"])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled, "an answered ask is settled, even though nothing was dismissed")
        #expect(model.actionNotice?.text.contains("Already answered") == true)
    }

    @Test func notFoundReplyCannotDismissAnAskStillListedByTheMac() async throws {
        let client = DismissFixtureClient(
            reply: ["ok": false, "code": "not_found"],
            pendingAsks: [Self.pendingAskPayload()])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(model.status == .failed("The computer still lists this ask, so it was not dismissed."))
        #expect(model.status.isFailure)
        #expect(model.asks.map(\.requestID) == ["ask_stale"])
        #expect(model.actionNotice == nil)
    }

    @Test func notFoundReplySettlesWhenTheAskIsAbsentFromThePendingList() async throws {
        let client = DismissFixtureClient(reply: ["ok": false, "code": "not_found"])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled)
        #expect(model.actionNotice?.text == "This ask no longer exists.")
        #expect(model.asks.isEmpty)
    }

    @Test func successReplyCannotDismissAnAskStillListedByTheMac() async throws {
        let client = DismissFixtureClient(
            reply: ["ok": true],
            pendingAsks: [Self.pendingAskPayload()])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(model.status == .failed("The computer still lists this ask, so it was not dismissed."))
        #expect(model.asks.map(\.requestID) == ["ask_stale"])
        #expect(model.actionNotice == nil)
    }

    @Test func alreadyResolvedReplyCannotDismissAnAskStillListedByTheMac() async throws {
        let client = DismissFixtureClient(
            reply: ["ok": false, "code": "already_resolved"],
            pendingAsks: [Self.pendingAskPayload()])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(model.status == .failed("The computer still lists this ask, so it was not dismissed."))
        #expect(model.asks.map(\.requestID) == ["ask_stale"])
        #expect(model.actionNotice == nil)
    }

    @Test func notFoundReplyIsUnconfirmedWhenThePendingListCannotRefresh() async throws {
        let client = DismissFixtureClient(
            reply: ["ok": false, "code": "not_found"],
            pendingAsks: [Self.pendingAskPayload()])
        let model = AskListViewModel(client: client)
        await model.refresh()
        client.shouldFailPendingAsks = true

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(model.status == .failed("The dismissal couldn't be confirmed."))
        #expect(model.asks.map(\.requestID) == ["ask_stale"])
        #expect(model.actionNotice == nil)
    }

    @Test func alreadyResolvedReplyIsUnconfirmedWhenThePendingListCannotRefresh() async throws {
        let client = DismissFixtureClient(
            reply: ["ok": false, "code": "already_resolved"],
            pendingAsks: [Self.pendingAskPayload()])
        let model = AskListViewModel(client: client)
        await model.refresh()
        client.shouldFailPendingAsks = true

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(model.status == .failed("The dismissal couldn't be confirmed."))
        #expect(model.asks.map(\.requestID) == ["ask_stale"])
        #expect(model.actionNotice == nil)
    }

    @Test func successfulReplyStillSettlesWhenThePendingListCannotRefresh() async throws {
        let client = DismissFixtureClient(
            reply: ["ok": true],
            pendingAsks: [Self.pendingAskPayload()])
        let model = AskListViewModel(client: client)
        await model.refresh()
        client.shouldFailPendingAsks = true

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled)
        #expect(model.actionNotice?.text == "Ask dismissed.")
        #expect(model.asks.isEmpty)
    }

    @Test func anUnknownRefusalIsNotTreatedAsSettled() async throws {
        let client = DismissFixtureClient(reply: ["ok": false, "code": "some_new_code"])
        let model = AskListViewModel(client: client)

        await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: "ask_stale", askerSessionID: "ses_asker", expectedRevision: 1)

        #expect(settled == false)
        #expect(model.actionNotice?.text.contains("some_new_code") == true)
    }

    /// A reply carrying neither success nor a code must read as a refusal. The
    /// failure that matters is telling someone an ask is gone while it waits.
    @Test func anUnreadableReplyIsARefusal() {
        #expect(AskDismissReplyParser.parse(["unexpected": 1]) == .refused(code: "unspecified"))
        #expect(AskDismissReplyParser.parse("not an object") == .refused(code: "unreadable_reply"))
    }

    @Test func documentedRefusalCodesMapToTheirOutcomes() {
        #expect(AskDismissReplyParser.parse(["ok": false, "code": "not_found"]) == .notFound)
        #expect(
            AskDismissReplyParser.parse(["ok": false, "code": "already_resolved"])
                == .alreadyResolved)
        #expect(AskDismissReplyParser.parse(["ok": true]) == .dismissed)
    }

    private static func pendingAskPayload() -> [String: Any] {
        [
            "requestID": "ask_stale",
            "question": "Ship the change?",
            "askedAt": 1_700_000_000_000,
        ]
    }
}

/// Serves one scripted reply to the dismiss op and counts the calls that reached
/// it, so a test can assert that nothing was sent.
private final class DismissFixtureClient: ManagementClient, @unchecked Sendable {
    let reply: [String: Any]
    let operationAvailable: Bool
    var pendingAsks: [[String: Any]]
    var shouldFailPendingAsks = false
    private(set) var dismissCalls = 0
    private(set) var lastParams: [String: any Sendable]?

    init(
        reply: [String: Any],
        operationAvailable: Bool = true,
        pendingAsks: [[String: Any]] = []
    ) {
        self.reply = reply
        self.operationAvailable = operationAvailable
        self.pendingAsks = pendingAsks
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "ask.resolve_user_ask_checked":
            dismissCalls += 1
            lastParams = params
            return try JSONSerialization.data(withJSONObject: reply)
        case "ask.list_pending_for_user":
            guard !shouldFailPendingAsks else {
                throw ManagementCallError(message: "fixture pending-list failure")
            }
            return try JSONSerialization.data(withJSONObject: ["asks": pendingAsks])
        default:
            throw ManagementCallError(message: "unexpected method \(method)")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool { operationAvailable }
}

/// Clarification writes are separate from answers: they use their own daemon
/// operation, catalog grant, and thread-only reply.
@Suite @MainActor
struct AskClarificationTests {
    @Test func attachmentAndClarificationCallsUseTheirDocumentedWireParameters() async throws {
        let client = ClarificationFixtureClient()

        let attachment = try await client.askAttachmentContent(
            requestID: "ask_evidence", ref: .inline(4))
        let thread = try await client.requestAskClarification(
            requestID: "ask_evidence",
            requestText: "Which service is affected?",
            atMs: 1_786_900_000_000)

        #expect(attachment.index == 4)
        #expect(client.attachmentParams?["requestID"] as? String == "ask_evidence")
        #expect(client.attachmentParams?["index"] as? Int == 4)
        #expect(client.attachmentParams?["artifactID"] == nil,
            "an inline attachment is addressed by its ordinal alone")
        #expect(client.clarificationParams?["requestID"] as? String == "ask_evidence")
        #expect(client.clarificationParams?["requestText"] as? String == "Which service is affected?")
        #expect(client.clarificationParams?["text"] == nil, "the clarification op rejects text")
        #expect(client.clarificationParams?["atMs"] as? Int64 == 1_786_900_000_000)
        #expect(thread.map(\.text) == ["Which service is affected?"])
    }

    /// An unavailable catalog entry is a refusal before the call boundary. The
    /// call count is the observable proof that no transport request was attempted.
    @Test func anUnavailableClarificationGrantSendsNothing() async throws {
        let client = ClarificationFixtureClient(operationAvailable: false)
        let model = AskListViewModel(client: client)
        await model.refreshClarificationAvailability()

        let thread = await model.requestClarification(
            requestID: "ask_evidence", requestText: "What does this restart?")

        #expect(thread == nil)
        #expect(client.clarificationCalls == 0)
        #expect(model.clarificationAvailability == .notPermitted)
        #expect(model.status == .failed(AskListViewModel.clarificationRefusalText))
    }

    /// A failed payload fetch remains a visible digest with a retryable state;
    /// the second tap makes a second call and can replace the failure with bytes.
    @Test func aFailedAttachmentFetchCanBeRetried() async throws {
        let client = ClarificationFixtureClient(failFirstAttachmentFetch: true)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_evidence", ref: .inline(4))
        let failed = try #require(model.attachmentFetchState(requestID: "ask_evidence", ref: .inline(4)))
        #expect(failed.isRetryable)
        #expect(client.attachmentCalls == 1)

        await model.fetchAttachment(requestID: "ask_evidence", ref: .inline(4))
        guard case let .loaded(payload) = model.attachmentFetchState(requestID: "ask_evidence", ref: .inline(4)) else {
            Issue.record("the successful retry did not retain the payload")
            return
        }
        #expect(payload.data == Data("diff --git".utf8))
        #expect(client.attachmentCalls == 2)
    }

    /// Requesting clarification must not put the request into the answer engine's
    /// completed set, so the options and free-text answer remain usable afterwards.
    @Test func requestingClarificationLeavesTheAskAnswerable() async throws {
        let client = ClarificationFixtureClient()
        let model = AskListViewModel(client: client)
        await model.refreshClarificationAvailability()
        let record = try Self.pendingAsk()

        let thread = await model.requestClarification(
            requestID: record.requestID, requestText: "Which service is affected?")

        #expect(thread?.count == 1)
        #expect(record.isPending)
        #expect(model.canAnswer(record))
    }

    /// The ask arrives by decoding its producer-shaped JSON. Constructing a value
    /// with nil fields would not prove that omitted optional keys remain absent.
    private static func pendingAsk() throws -> AskRequest {
        let object: [String: Any] = [
            "requestID": "ask_evidence",
            "question": "Ship the change?",
            "askedAt": 1_700_000_000_000,
        ]
        return try JSONDecoder().decode(
            AskRequest.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

/// A recording seam for evidence and clarification operations. It deliberately
/// rejects every other call so a test cannot pass through a fallback operation.
private final class ClarificationFixtureClient: ManagementClient, @unchecked Sendable {
    let operationAvailable: Bool
    private var failFirstAttachmentFetch: Bool
    private(set) var attachmentCalls = 0
    private(set) var clarificationCalls = 0
    private(set) var attachmentParams: [String: any Sendable]?
    private(set) var clarificationParams: [String: any Sendable]?

    init(operationAvailable: Bool = true, failFirstAttachmentFetch: Bool = false) {
        self.operationAvailable = operationAvailable
        self.failFirstAttachmentFetch = failFirstAttachmentFetch
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "ask.attachment_content":
            attachmentCalls += 1
            attachmentParams = params
            if failFirstAttachmentFetch {
                failFirstAttachmentFetch = false
                throw ManagementCallError(message: "attachment fetch failed")
            }
            let reply: [String: Any] = [
                "requestID": params["requestID"] as? String ?? "",
                "index": params["index"] as? Int ?? -1,
                "title": "staged diff",
                "mime": "text/x-diff",
                "byteCount": 10,
                "contentB64": Data("diff --git".utf8).base64EncodedString(),
            ]
            return try JSONSerialization.data(withJSONObject: reply)

        case "ask.request_clarification":
            clarificationCalls += 1
            clarificationParams = params
            let requestID = params["requestID"] as? String ?? ""
            let requestText = params["requestText"] as? String ?? ""
            let reply: [String: Any] = [
                "requestID": requestID,
                "thread": [[
                    "who": "user",
                    "text": requestText,
                    "atMs": params["atMs"] as? Int64 ?? 1_700_000_000_000,
                ]],
            ]
            return try JSONSerialization.data(withJSONObject: reply)

        default:
            throw ManagementCallError(message: "unexpected method \(method)")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        operationAvailable && method == "ask.request_clarification"
    }
}
