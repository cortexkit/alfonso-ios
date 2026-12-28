import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An ask page's own failures read as plain sentences, and the computer's
/// text and refusal codes never reach the page (`AskPageFailure`).
@Suite @MainActor struct AskPageFailureTests {
    /// A refusal as prefrontal sends it, with its code and its own explanation.
    private static let refusal = ManagementCallError(
        message: "ask.resolve_user_ask: session_scope_required: head/session actions require a scoped route",
        code: "session_scope_required")

    /// Each action has a sentence for each way a call fails, and none of them
    /// carries the computer's text.
    @Test func eachAskPageFailureReadsAsAPlainSentence() {
        let notSent = UndispatchedCallError(URLError(.notConnectedToInternet))
        let dropped = URLError(.networkConnectionLost)
        func says(_ error: Error, _ action: AskPageFailure.Action) -> String {
            AskPageFailure.sentence(for: error, while: action)
        }
        #expect(says(Self.refusal, .check) == "Couldn't check this ask for changes, so it may be out of date.")
        #expect(says(Self.refusal, .answerNotRecorded) == "The computer refused the answer, so it wasn't recorded.")
        #expect(says(dropped, .answerNotRecorded)
            == "Your answer didn't reach the computer, so it wasn't recorded. Try again.")
        #expect(says(Self.refusal, .dismissal) == "The computer refused the dismissal.")
        #expect(says(notSent, .dismissal) == "The dismissal wasn't sent: your phone couldn't reach the computer.")
        #expect(says(dropped, .dismissal) == "The connection dropped, so it's not known whether the ask was dismissed.")
        #expect(says(Self.refusal, .question) == "The computer refused the question.")
        #expect(says(notSent, .question) == "Your question wasn't sent: your phone couldn't reach the computer.")
        #expect(says(dropped, .question) == "The connection dropped, so it's not known whether your question arrived.")
    }

    /// The status carries only the sentence, never the computer's text, and a
    /// cancelled call shows nothing at all.
    @Test func theComputersTextIsNotKept() {
        let status = AskPageFailure.status(for: Self.refusal, while: .dismissal)
        #expect(status == .failed("The computer refused the dismissal."))
        let cancelled = AskPageFailure.status(for: CancellationError(), while: .dismissal)
        #expect(cancelled == nil)
    }

    /// Through the engine: a refused dismissal says so in plain words, and
    /// the computer's text appears nowhere.
    @Test func aRefusedDismissalReadsPlainly() async {
        let computer = FailingAskComputer(failure: Self.refusal)
        let model = AskListViewModel(client: computer)
        await model.refresh()
        // The first call arms the dismissal; the second sends it.
        _ = await model.dismissAsk(requestID: "ask_a", askerSessionID: "session_agent", expectedRevision: 1)
        _ = await model.dismissAsk(requestID: "ask_a", askerSessionID: "session_agent", expectedRevision: 1)
        #expect(await computer.calls.contains(FedOperation.askResolveUserAskChecked.rawValue))
        #expect(model.status == .failed("The computer refused the dismissal."))
    }

    /// A clarifying question that never left the phone says so.
    @Test func anUnsentQuestionReadsPlainly() async {
        let computer = FailingAskComputer(failure: UndispatchedCallError(URLError(.notConnectedToInternet)))
        let model = AskListViewModel(client: computer)
        await model.refresh()
        _ = await model.requestClarification(requestID: "ask_a", requestText: "Which branch?")
        #expect(await computer.calls.contains(FedOperation.askRequestClarification.rawValue))
        #expect(model.status.message == "Your question wasn't sent: your phone couldn't reach the computer.")
    }

    /// A failed check of an opened ask for a newer version says the page may
    /// be out of date.
    @Test func aFailedCheckReadsPlainly() async {
        let computer = FailingAskComputer(failure: URLError(.networkConnectionLost))
        let model = AskListViewModel(client: computer)
        _ = await model.loadDetail(requestID: "ask_a")
        #expect(await computer.calls.contains(FedOperation.askGet.rawValue))
        #expect(model.status.message == "Couldn't check this ask for changes, so it may be out of date.")
    }

    /// A failed ask action shows its sentence with no Details control and no
    /// trace of the computer's text.
    @Test func theAskPageShowsNoneOfTheComputersText() async throws {
        let model = AskListViewModel(client: FailingAskComputer(failure: Self.refusal))
        let ask = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "ask_a"))
        _ = await model.loadDetail(requestID: ask.requestID)
        let page = AskDetailView(model: model, ask: ask, sceneState: .background)
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        page.view.layoutIfNeeded()
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(page.view)
        let texts = views.compactMap { ($0 as? UITextView)?.text } + views.compactMap { ($0 as? UILabel)?.text }
            + views.compactMap(\.accessibilityLabel)
        #expect(texts.contains { $0.contains("Couldn't check this ask for changes") }, "the failure sentence is missing")
        #expect(!views.contains { $0.accessibilityLabel == "Details" })
        #expect(!texts.contains { $0.contains("session_scope_required") })
    }

    /// The engine is shared by every ask, so a page shows a line only for its
    /// own ask, and a change to the asks list doesn't take that line away.
    @Test(arguments: [(SecretFakeVault.Settled.lookupFailed(.timedOut), "This answer is still settling."),
                      (SecretFakeVault.Settled.indeterminate, "so it wasn't recorded. Try again.")])
    func anAnswersLineStaysOnItsOwnAskWhenTheListChanges(outcome: SecretFakeVault.Settled, line: String) async throws {
        let client = LostAnswerClient(record: LostAnswerFixture.record())
        await client.script(.askPersistAnswer, .lost)
        await client.settle(LostAnswerClient.effect(1), outcome)
        let model = AskListViewModel(client: client)
        let answered = try LostAnswerFixture.pending()
        let other = LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: "ask_other"))
        func shows(_ ask: AskRequest) -> Bool {
            let page = AskDetailView(model: model, ask: ask, sceneState: .background)
            page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            page.view.layoutIfNeeded()
            func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
            return descendants(page.view).contains { view in
                [(view as? UILabel)?.text, (view as? UITextView)?.text, view.accessibilityLabel]
                    .contains { $0?.contains(line) == true }
            }
        }

        _ = await model.submitConfirmedAnswer("Ship now", requestID: answered.requestID)
        try #require(shows(answered))
        #expect(!shows(other), "another ask's page shows this ask's line")

        // The first list this phone reads always counts as a change.
        #expect(await model.refresh())
        #expect(shows(answered), "a changed list took away the line on the ask it belongs to")
        #expect(!shows(other))
    }

    @Test func failedAttachmentRowsSayWhatHappenedAndOnlyOfferRetryWhenItHelps() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let cases: [(name: String, code: String?, fleet: Bool, retry: Bool, line: String)] = [
            ("transport", nil, false, true, "Didn't load. Tap to try again."),
            ("refused", "store_busy", false, true, "The computer didn't send it. Tap to try again."),
            ("named", "store_busy", true, true, "home-mac didn't send it. Tap to try again."),
            ("gone", "artifact_unknown", true, false, "home-mac doesn't have it anymore."),
        ]
        for sample in cases {
            let owner = RefusingAttachmentComputer(hasAsk: true, code: sample.code)
            let clients: [any ManagementClient] = sample.fleet ? [RefusingAttachmentComputer(hasAsk: false, code: nil), owner] : [owner]
            let model = AskListViewModel(clients: clients)
            await model.refresh()
            let ask = try #require(model.asks.first)
            let ref = AskAttachmentRef.inline(0)
            await model.refreshClarificationAvailability(requestID: ask.requestID)
            await model.refreshDismissAvailability(requestID: ask.requestID)
            await model.fetchAttachment(requestID: ask.requestID, ref: ref)
            #expect(model.attachmentFetchState(requestID: ask.requestID, ref: ref) == (sample.retry ? .failed(sample.code) : .refused(sample.code)))
            let environment = AppEnvironment(managementClient: owner, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            let page = AskRecordScreen(requestID: ask.requestID, engine: model, initial: ask,
                computerNames: sample.fleet ? ["studio", "home-mac"] : ["home-mac"], environment: environment,
                activity: UserActivityMonitor(), sceneState: .background, now: { Date(timeIntervalSince1970: 16 * 86_400 + 1) })
            try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
                let label = sample.retry ? "Retry loading Before Build 496" : "Before Build 496"
                let row = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? AskPageButton }
                    .first { $0.accessibilityLabel == label })
                #expect(row.isEnabled == sample.retry)
                #expect(row.accessibilityValue == sample.line)
                #expect(!WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == "Details" })
                if !sample.retry { #expect(!row.accessibilityActivate()) }
                if let folder = try TestRenders.folder("rows") {
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(
                        UIKitComparison.capture(window).png, named: sample.name)
                }
            }
        }
    }
}

/// A fake computer that lists one ask (`ask.list_pending_for_user`) and fails
/// `ask.get`, dismissals (`ask.resolve_user_ask`) and clarifying questions
/// (`ask.request_clarification`) with the same error.
private actor FailingAskComputer: ManagementClient {
    private let failure: any Error
    private(set) var calls: [String] = []

    init(failure: any Error) { self.failure = failure }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(method)
        switch method {
        case FedOperation.askListPendingForUser.rawValue:
            let ask: [String: Any] = [
                "requestID": "ask_a", "question": "A test ask.", "askedAt": 1_000,
                "askerSessionID": "session_agent", "options": [["label": "Yes"]],
            ]
            return try JSONSerialization.data(withJSONObject: ["asks": [ask]])
        case FedOperation.askGet.rawValue, FedOperation.askResolveUserAskChecked.rawValue,
             FedOperation.askRequestClarification.rawValue:
            throw failure
        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }
}

private struct RefusingAttachmentComputer: ManagementClient {
    let hasAsk: Bool
    let code: String?

    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.artifactReadRange.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askListPendingForUser.rawValue:
            let ask: [String: Any] = [
                "requestID": "ask_attachment_failure", "question": "Is build 496 ready to ship?",
                "askedAt": 1_000, "context": "Check the screenshot against the release checklist.",
                "attachments": [["index": 0, "title": "Before Build 496", "mime": "image/png", "byteCount": 53_000]],
            ]
            return try JSONSerialization.data(withJSONObject: ["asks": hasAsk ? [ask] : []])
        case FedOperation.artifactStat.rawValue:
            if let code {
                throw ManagementCallError(message: "Internal attachment diagnostic", code: code,
                    moduleSource: ManagementModuleSource(moduleID: "prefrontal", prefrontalModuleID: "prefrontal"))
            }
            throw URLError(.networkConnectionLost)
        default:
            throw ManagementCallError(message: "Unexpected \(method)")
        }
    }
}
