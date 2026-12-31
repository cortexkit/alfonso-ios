import Foundation
import SubcFed
import Testing
import SubcChatAskSupport
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

// End-to-end coverage of the Asks vertical against the fixture client: the same
// list → detail → answer → refresh path the live daemon will drive. These
// assertions fail if the seam stops decoding real reply shapes (null
// handling, conflict outcomes, a form's answers).

// @MainActor: the view model is main-actor-isolated and AskRequest is not
// Sendable, so assertions on model state must run on the same actor.
@Suite @MainActor struct AskFlowTests {
    @Test func pendingAsksDecodeWithServerOrderPreserved() async throws {
        let client = FixtureManagementClient()
        let page = try await client.pendingAsks()
        let asks = page.asks

        #expect(page.unreadable.isEmpty)
        #expect(asks.count == 4)
        // Server order is ascending askedAt; the client must not re-sort.
        let times = asks.map(\.askedAt)
        #expect(times == times.sorted())
        // Oldest first: the server lists in ascending askedAt order.
        let first = try #require(asks.first)
        #expect(first.urgency == "low")
        #expect(first.isPending)
        let newest = try #require(asks.last)
        #expect(newest.urgency == "high")
        #expect(newest.options?.map(\.label) == ["Ship now", "Hold until you review the diff"])
    }

    /// A level that only a newer version of Agent Coordination knows is shown as the computer sent it, with a capital.
    @Test func aQuestionsUrgencyIsSaidInTheAppsOwnWords() {
        #expect(["low", "high", "urgent", "critical"].map(AskOpeningSections.urgency) == ["Low", "High", "Urgent", "Critical"])
    }

    @Test func askGetReturnsRecordAndNilForUnknown() async throws {
        let client = FixtureManagementClient()
        let known = try await client.ask(requestID: "ask_fixture_release")
        #expect(known?.question.hasPrefix("Ship the verified ingestion fix") == true)

        let missing = try await client.ask(requestID: "ask_never_existed")
        #expect(missing == nil)
    }

    @Test func answerRoundTripRecordsAnswerAndPrunesPendingList() async throws {
        let client = FixtureManagementClient()
        let outcome = try await client.persistAnswer(
            requestID: "ask_fixture_release", expectedRevision: 1, answer: "Ship now")

        guard case let .answered(request, alreadyAnswered) = outcome else {
            Issue.record("expected .answered, got \(outcome)")
            return
        }
        #expect(!alreadyAnswered)
        #expect(request.answer == "Ship now")
        #expect(request.state == "answered")
        #expect(!request.isPending)

        // The answered ask must leave the pending list on the next poll.
        let pending = try await client.pendingAsks().asks
        #expect(!pending.contains { $0.requestID == "ask_fixture_release" })
        #expect(pending.count == 3)
    }

    /// The demo form records each answer under its question, so the form page
    /// can be tried end to end with no paired computer.
    @Test func aFormAnswerRoundTripRecordsEachAnswer() async throws {
        let client = FixtureManagementClient()
        let outcome = try await client.persistFormAnswers(
            requestID: "ask_fixture_form", expectedRevision: 1,
            answers: ["owner": .string("admin"), "seats": .number(120), "platforms": .strings(["ios"])])
        guard case let .answered(request, _) = outcome else {
            Issue.record("expected .answered, got \(outcome)")
            return
        }
        let answers = try #require(request.rounds?.first?.answers)
        #expect(answers["owner"] == AskFormAnswer(source: "person", value: .string("admin")))
        #expect(answers["seats"] == AskFormAnswer(source: "person", value: .number(120)))
        #expect(answers["platforms"] == AskFormAnswer(source: "person", value: .array([.string("ios")])))
        #expect(!request.isPending)
    }

    @Test func secondAnswerSurfacesConflictWithRecordedState() async throws {
        let client = FixtureManagementClient()
        _ = try await client.persistAnswer(requestID: "ask_fixture_panel", expectedRevision: 1, answer: "3 seats")
        let second = try await client.persistAnswer(requestID: "ask_fixture_panel", expectedRevision: 1, answer: "5 seats")

        guard case let .answeredElsewhereOrAutoProceeded(request) = second else {
            Issue.record("expected conflict outcome, got \(second)")
            return
        }
        // The conflict reply carries the first answer, not the rejected one.
        #expect(request.answer == "3 seats")
    }

    @Test func answeringUnknownAskReportsNotFound() async throws {
        let client = FixtureManagementClient()
        let outcome = try await client.persistAnswer(requestID: "ask_gone", expectedRevision: 1, answer: "yes")
        #expect(outcome == .notFound)
    }

    @Test func viewModelSubmitBlocksDoubleSubmitAndRefreshesList() async throws {
        let client = FixtureManagementClient()
        let model = AskListViewModel(client: client)
        await model.refresh()
        #expect(model.asks.count == 4)

        let updated = await model.submitConfirmedAnswer("Keep branch", requestID: "ask_fixture_worktree")
        #expect(updated?.answer == "Keep branch")
        #expect(model.asks.count == 3)

        // A second submit for the same ask is a no-op: the request is completed
        // locally, so no conflict round-trip is even attempted.
        let again = await model.submitConfirmedAnswer("Delete branch", requestID: "ask_fixture_worktree")
        #expect(again == nil)
    }

    // MARK: Uncertain answer outcomes
    //
    // A failed write says nothing about whether the answer was recorded: the
    // request may have been served and only its reply lost, and several of the
    // transport's failures mean exactly that. So rather than inferring an
    // outcome from the error, the surface re-reads the record — a plain read,
    // which stays available when writing is not — and reports what the server
    // actually holds. These cover each answer that read can come back with.

    /// The answer landed despite the failed reply: the user must be told it was
    /// sent, and the ask must leave the pending list.
    @Test func anAnswerThatLandedDespiteAFailedReplyReportsSuccess() async throws {
        let client = UncertainAnswerClient(
            mutationError: ManagementCallError(message: "fed_seq_fenced"),
            recordAfterFailure: .answered("Ship now"))
        let model = AskListViewModel(client: client)

        let result = await model.submitConfirmedAnswer("Ship now", requestID: "ask_uncertain")

        #expect(result?.answer == "Ship now")
        #expect(model.status.isFailure == false)
        #expect(AskDetailView.noticeText(for: "ask_uncertain", notice: model.actionNotice) == "Answer sent.")
    }

    /// Recorded, but carrying a DIFFERENT answer — decided elsewhere while this
    /// device was failing. Reporting "Answer sent." would misattribute the
    /// decision, so the copy says the recorded answer is being shown.
    @Test func anAnswerRecordedElsewhereIsReportedAsAlreadyAnswered() async throws {
        let client = UncertainAnswerClient(
            mutationError: ManagementCallError(message: "fed_outcome_expired"),
            recordAfterFailure: .answered("Hold until you review the diff"))
        let model = AskListViewModel(client: client)

        let result = await model.submitConfirmedAnswer("Ship now", requestID: "ask_uncertain")

        #expect(result?.answer == "Hold until you review the diff")
        #expect(model.status.isFailure == false)
        #expect(AskDetailView.noticeText(for: "ask_uncertain", notice: model.actionNotice)?.contains("Already answered") == true)
    }

    /// Still pending on the server means the answer genuinely did NOT land. That
    /// is a real failure and safe to retry, which the user needs to know.
    @Test func anAnswerThatDidNotLandReportsFailure() async throws {
        let client = UncertainAnswerClient(
            mutationError: ManagementCallError(message: "carrierConnect failed"),
            recordAfterFailure: .stillPending)
        let model = AskListViewModel(client: client)

        let result = await model.submitConfirmedAnswer("Ship now", requestID: "ask_uncertain")

        #expect(result == nil)
        #expect(model.status.isFailure)
        #expect(model.status == .failed("Your answer didn't reach the computer, so it wasn't recorded. Try again."))
        // The connection's own error text, which here names the step that
        // failed (`carrierConnect`), never reaches the page.
        #expect(model.status.message?.contains("carrierConnect") == false)
    }

    /// With no authority reachable, the honest report is uncertainty — never a
    /// claim in either direction.
    @Test func anUnreachableRecordReportsStillSettling() async throws {
        let client = UncertainAnswerClient(
            mutationError: ManagementCallError(message: "indeterminateMutation"),
            recordAfterFailure: .unreachable)
        let model = AskListViewModel(client: client)

        _ = await model.submitConfirmedAnswer("Ship now", requestID: "ask_uncertain")

        #expect(model.status == .unsettled)
        #expect(model.status.isFailure == false)
        let message = try #require(model.status.message)
        #expect(message.contains("still settling"))
        // The wording must not blame the user's answer or suggest it was lost.
        #expect(message.lowercased().contains("failed") == false)
    }

    /// A record that no longer exists is settled one way or another, so the ask
    /// must leave the pending list rather than linger as answerable.
    @Test func aVanishedRecordPrunesTheAskWithoutClaimingAnOutcome() async throws {
        let client = UncertainAnswerClient(
            mutationError: ManagementCallError(message: "indeterminateMutation"),
            recordAfterFailure: .gone)
        let model = AskListViewModel(client: client)

        let result = await model.submitConfirmedAnswer("Ship now", requestID: "ask_uncertain")

        #expect(result == nil)
        #expect(model.status.isFailure == false)
        #expect(AskDetailView.noticeText(for: "ask_uncertain", notice: model.actionNotice) == "This ask is no longer open.")
    }

    // MARK: Notice scoping
    //
    // The answer engine is shared by every ask detail, so a notice recorded for
    // one answer must not render on a different ask. The load-bearing case is not
    // "a notice exists after answering" — that passes against the broken code —
    // but "the notice for an ask the user did NOT answer is nil".

    /// Answering one ask records its confirmation against THAT ask only: opening a
    /// different pending ask afterwards must show no notice, while the answered
    /// ask still sees its own.
    @Test func answerNoticeIsScopedToTheAnsweredAsk() async throws {
        let client = FixtureManagementClient()
        let model = AskListViewModel(client: client)
        await model.refresh()

        _ = await model.submitConfirmedAnswer("Ship now", requestID: "ask_fixture_release")

        // The confirmation belongs to the ask that was answered...
        #expect(
            AskDetailView.noticeText(for: "ask_fixture_release", notice: model.actionNotice)
                == "Answer sent.")
        // ...and is not painted onto a different ask opened next.
        #expect(AskDetailView.noticeText(for: "ask_fixture_panel", notice: model.actionNotice) == nil)
    }

    /// The rendering decision the detail body calls: a notice shows only for its
    /// own ask, and never when there is no notice. Guards the call site, not just
    /// the rule — a shared notice rendered unscoped would fail the mismatch case.
    @Test func noticeTextOnlyMatchesItsOwnAsk() {
        let notice = ScopedAskNotice(requestID: "ask_a", text: "Answer sent.")
        #expect(AskDetailView.noticeText(for: "ask_a", notice: notice) == "Answer sent.")
        #expect(AskDetailView.noticeText(for: "ask_b", notice: notice) == nil)
        #expect(AskDetailView.noticeText(for: "ask_a", notice: nil) == nil)
    }

    @Test func emptyAnswerIsRejectedWithoutACall() async throws {
        let client = FixtureManagementClient()
        let model = AskListViewModel(client: client)
        let result = await model.submitConfirmedAnswer("   ", requestID: "ask_fixture_release")
        #expect(result == nil)
        #expect(model.status == .failed("Choose an answer first."))

        // The ask must remain pending — nothing was sent.
        let record = try await client.ask(requestID: "ask_fixture_release")
        #expect(record?.isPending == true)
    }
}

/// Fails the answer mutation, then serves a scripted record read — the shape of
/// a mutation whose reply was lost while the daemon may or may not have served
/// it.
private struct UncertainAnswerClient: ManagementClient {
    enum RecordAfterFailure {
        /// Recorded on the server, carrying this answer.
        case answered(String)
        /// Untouched: the mutation never reached the store.
        case stillPending
        /// The record read fails too — no authority reachable.
        case unreachable
        /// The record is gone (consumed or expired).
        case gone
    }

    let mutationError: any Error
    let recordAfterFailure: RecordAfterFailure

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "ask.persist_answer":
            throw mutationError
        case "ask.get":
            switch recordAfterFailure {
            case let .answered(answer):
                return try Self.encode(answer: answer)
            case .stillPending:
                return try Self.encode(answer: nil)
            case .unreachable:
                throw ManagementCallError(message: "record read failed")
            case .gone:
                return Data("null".utf8)
            }
        case "ask.list_pending_for_user":
            // The pending list is re-read after resolution; an empty list keeps
            // these assertions about the answer path, not about list decoding.
            return try JSONSerialization.data(withJSONObject: ["asks": []])
        default:
            throw ManagementCallError(message: "unexpected method \(method)")
        }
    }

    /// A record whose `state` is set only when answered, matching the wire: a
    /// pending ask carries no terminal state.
    private static func encode(answer: String?) throws -> Data {
        var request: [String: Any] = [
            "requestID": "ask_uncertain",
            "question": "Ship the fix now?",
            "askedAt": Int64(Date().timeIntervalSince1970 * 1_000),
        ]
        if let answer {
            request["answer"] = answer
            request["state"] = "answered"
            request["answeredAt"] = Int64(Date().timeIntervalSince1970 * 1_000)
        }
        // The seam hands back the UNWRAPPED result body: the fed client strips
        // the envelope before returning, so a double that wraps it would be
        // testing a shape the surfaces never see.
        return try JSONSerialization.data(withJSONObject: request)
    }
}

@MainActor
struct AskNoticeCallSiteTests {
    @Test func theHostedDetailOnlyShowsItsOwnNotice() async throws {
        let client = FixtureManagementClient()
        let model = AskListViewModel(client: client)
        let loaded = try await client.ask(requestID: "ask_fixture_panel")
        let ask = try #require(loaded)
        await model.refresh()
        await model.submitConfirmedAnswer("Ship now", requestID: "ask_fixture_release")
        let otherNotice = try #require(model.actionNotice)
        try #require(otherNotice.requestID == "ask_fixture_release")

        let page = AskDetailView(model: model, ask: ask, sceneState: .background)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        try #require(page.view.window === window)
        #expect(!showsNotice(otherNotice.text, in: page.view), "Another ask's notice must not appear")

        await model.submitConfirmedAnswer("3 seats", requestID: ask.requestID)
        try #require(model.actionNotice?.requestID == ask.requestID)
        #expect(await pageEventually {
            window.layoutIfNeeded()
            return showsNotice("Answer sent.", in: page.view)
        })
    }

    private func showsNotice(_ text: String, in view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        if let label = view as? UILabel, label.text == text, !label.bounds.isEmpty { return true }
        return view.subviews.contains { showsNotice(text, in: $0) }
    }
}

/// How a transport failure reads to a person.
///
/// The transport's failure type renders itself, and a module's refusal shows
/// only its code. This pins the property the app depends on rather than the
/// wording: an error reaching a status surface must not arrive wearing the
/// syntax of the value that produced it.
///
/// The app briefly stripped `Optional(...)` here, back when the transport type
/// had no description and Swift rendered it by dumping its structure. That is
/// fixed at the source now, so this asserts the outcome instead of the repair
/// — and it fails if the conformance is ever lost, which is the only way the
/// problem returns.
struct TransportErrorTextTests {

    @Test func aModuleRefusalShowsOnlyItsCode() {
        let failure = FedFailure.moduleError(
            code: "unknown_member", message: "ck-app:ckios-7FC2 is not a member of rm_1")
        let refusal = ManagementCallError(message: "The agent ask was not found.", code: "invalid_request")

        #expect(shortError(failure) == "unknown_member", """
            rendered as \(shortError(failure)); the computer's message is written \
            for its logs, so a screen shows the app's own sentence and only the code
            """)
        #expect(shortError(refusal) == "invalid_request")
        let status = AskPageFailure.status(for: refusal, while: .answerNotRecorded)
        #expect(status == .failed("The computer refused the answer, so it wasn't recorded."))
    }

    /// A failure with no module message still says something, and still does
    /// not leak the enum's syntax.
    @Test func aCodeOnlyFailureStillReadsAsProse() {
        let rendered = shortError(FedFailure.moduleError(code: "unknown_member"))

        #expect(rendered.contains("Optional(") == false)
        #expect(rendered.contains("moduleError(") == false, """
            rendered as \(rendered); the enum's own structure reached the screen, \
            which happens when a case has no description and Swift falls back to \
            dumping it
            """)
        #expect(rendered.isEmpty == false)
    }
}
