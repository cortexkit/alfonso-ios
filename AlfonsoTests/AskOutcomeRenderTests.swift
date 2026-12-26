import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// How a settled ask reports what happened to it.
///
/// A dismissal records its note in the SAME column an answer uses, with
/// `answeredAt` left nil — so labelling by the value's presence would show a
/// dismissal as though the user had typed it as their reply. These pin the
/// distinction to the terminal timestamps and resolution instead.
@MainActor
struct AskOutcomeRenderTests {
    private func closedAsk(_ fixture: String) throws -> AskRequest {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-closed-v1/\(fixture).json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let reply = try #require(sample["reply"])
        let body = try JSONSerialization.data(withJSONObject: reply)
        let record = try FedManagementClient.decodeReply(body: body, method: FedOperation.askGet.rawValue)
        return try JSONDecoder().decode(AskRequest.self, from: record)
    }

    @Test func aTaskEndedAskReportsCancelled() throws {
        let cancelled = try closedAsk("cancelled-task-ended")

        #expect(AskDetailView.outcomeState(cancelled) == "Cancelled")
        #expect(AskDetailView.outcomeSymbol(cancelled) == "slash.circle")
        #expect(AskDetailView.outcomeExtraLine(cancelled) == "The work it was for ended before you answered.")
        #expect(AskDetailView.outcomeNoteLabel(cancelled) == nil)
    }

    @Test(arguments: ["answered-free-text", "answered-option", "answered-undelivered", "answered-form"])
    func aServedAnswerKeepsItsOutcome(fixture: String) throws {
        let answered = try closedAsk(fixture)

        #expect(AskDetailView.outcomeState(answered) == "Answered")
        #expect(AskDetailView.outcomeSymbol(answered) == "checkmark.circle.fill")
        #expect(AskDetailView.outcomeExtraLine(answered) == (fixture == "answered-undelivered" ? "Delivering to the Fonso." : nil))
        #expect(AskDetailView.outcomeNoteLabel(answered) == (fixture == "answered-form" ? nil : "Answer"))
        #expect(AskDetailView.outcomeFormRounds(answered).count == (fixture == "answered-form" ? 1 : 0))
    }

    @Test func aServedDismissalKeepsItsNote() throws {
        let dismissed = try closedAsk("dismissed-with-note")

        #expect(AskDetailView.outcomeState(dismissed) == "Dismissed")
        #expect(AskDetailView.outcomeSymbol(dismissed) == "xmark.circle")
        #expect(AskDetailView.outcomeExtraLine(dismissed) == nil)
        #expect(AskDetailView.outcomeNoteLabel(dismissed) == "Note")
        #expect(dismissed.answer == "We settled it in chat.")
    }

    @Test func anAutoProceededRecordHasNoNoteOrExplanation() throws {
        let proceeded = try closedAsk("auto-proceeded")

        #expect(AskDetailView.outcomeState(proceeded) == "Proceeded without an answer")
        #expect(AskDetailView.outcomeSymbol(proceeded) == "arrow.forward.circle")
        #expect(AskDetailView.outcomeExtraLine(proceeded) == nil)
        #expect(AskDetailView.outcomeNoteLabel(proceeded) == nil)
    }

    @Test func aCancelledAskWithoutAReasonReportsCancelled() throws {
        let cancelled = try closedAsk("cancelled-withdrawn")

        #expect(AskDetailView.outcomeState(cancelled) == "Cancelled")
        #expect(AskDetailView.outcomeSymbol(cancelled) == "slash.circle")
        #expect(AskDetailView.outcomeExtraLine(cancelled) == "It was cancelled before you answered.")
        #expect(AskDetailView.outcomeNoteLabel(cancelled) == nil)
    }

    @Test(arguments: [nil, "execution_completed"] as [String?])
    func cancellationDoesNotUseTheProjectedStateOrStoredText(resolution: String?) throws {
        let cancelled = try ask(canceledAt: 200, answer: "Staging", resolution: resolution, state: "dismissed")

        #expect(AskDetailView.outcomeState(cancelled) == "Cancelled")
        #expect(AskDetailView.outcomeSymbol(cancelled) == "slash.circle")
        #expect(AskDetailView.outcomeNoteLabel(cancelled) == nil)
    }

    @Test func cancelledOutcomeBlocksRenderInLightAndDark() throws {
        let folder = ProcessInfo.processInfo.environment["ASK_CLOSED_RENDER_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        for fixture in ["cancelled-task-ended", "cancelled-withdrawn"] {
            let cancelled = try closedAsk(fixture)
            for scheme in [ColorScheme.light, .dark] {
                let block = AskPageColumn([.init(view: AskOpeningSections(ask: cancelled).settledSection, inset: 18)],
                    padding: UIEdgeInsets(top: 18, left: 0, bottom: 18, right: 0))
                let image = try renderAskSubview(block, width: 393, style: scheme == .dark ? .dark : .light)
                let png = try #require(image.pngData())
                if let folder {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let style = scheme == .dark ? "dark" : "light"
                    try png.write(to: folder.appendingPathComponent("\(fixture)-\(style).png"))
                }
            }
        }
    }

    /// Built by decoding, because `AskRequest` has no public initializer and
    /// because decoding is how every real record arrives: a field the decoder
    /// cannot see is absent here too.
    private func ask(
        answeredAt: Int64? = nil,
        canceledAt: Int64? = nil,
        autoProceededAt: Int64? = nil,
        answer: String? = nil,
        resolution: String? = nil,
        state: String? = nil
    ) throws -> AskRequest {
        var object: [String: Any] = [
            "requestID": "ask_outcome",
            "question": "Ship it?",
            "askedAt": 1_700_000_000_000,
        ]
        if let answeredAt { object["answeredAt"] = answeredAt }
        if let canceledAt { object["canceledAt"] = canceledAt }
        if let autoProceededAt { object["autoProceededAt"] = autoProceededAt }
        if let answer { object["answer"] = answer }
        if let resolution { object["resolution"] = resolution }
        if let state { object["state"] = state }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    /// A reply with no evidence keeps the detail free of empty sections.
    @Test func absentEvidenceDoesNotCreateEmptySections() throws {
        let plain = try ask()

        #expect(plain.attachments == nil)
        #expect(plain.thread == nil)
        #expect(AskDetailView.hasAttachments(plain) == false)
        #expect(AskDetailView.hasClarificationThread(plain) == false)
    }

    /// `who` is an open wire string. A value this build does not recognise must
    /// retain its turn in the detail rather than failing the whole ask decode.
    @Test func anUnknownThreadAuthorGetsAVisibleNeutralPresentation() throws {
        let object: [String: Any] = [
            "requestID": "ask_unknown_author",
            "question": "What changed?",
            "askedAt": 1_700_000_000_000,
            "thread": [[
                "who": "system",
                "text": "The timer is suspended.",
                "atMs": 1_700_000_001_000,
            ]],
        ]
        let decoded = try JSONDecoder().decode(
            AskRequest.self, from: JSONSerialization.data(withJSONObject: object))
        let entry = try #require(decoded.thread?.first)

        #expect(AskDetailView.clarificationSpeaker(for: entry) == "Other")
        #expect(entry.who == "system")
    }

    /// A type outside the text and image renderers remains a document description
    /// instead of being sent to an incompatible decoder.
    @Test func anUnknownAttachmentTypeUsesTheDocumentPresentation() {
        #expect(AskDetailView.attachmentIcon(for: "application/x-custom") == "doc")
        #expect(AskDetailView.isTextEvidence(mime: "application/x-custom") == false)
        #expect(AskDetailView.isImage(mime: "application/x-custom") == false)
    }

    @Test func aDismissedAskReportsDismissedRatherThanAnswered() throws {
        let dismissed = try ask(canceledAt: 1_786_219_586_479, answer: "dismissed from the phone", resolution: "dismissed")

        #expect(AskDetailView.outcomeState(dismissed) == "Dismissed")
        #expect(AskDetailView.outcomeNoteLabel(dismissed) == "Note",
                "the recorded text is the reason it ended, not the user's reply")
    }

    @Test func anAnsweredAskReportsItsAnswer() throws {
        let answered = try ask(answeredAt: 1_786_219_000_000, answer: "Ship now")

        #expect(AskDetailView.outcomeState(answered) == "Answered")
        #expect(AskDetailView.outcomeNoteLabel(answered) == "Answer")
    }

    /// An ask whose deadline elapsed is neither answered nor dismissed, and
    /// saying "Answered" for it would misreport a decision nobody made.
    @Test func anAutoProceededAskSaysSoExplicitly() throws {
        let proceeded = try ask(autoProceededAt: 1_786_219_100_000, answer: "Keep branch")

        #expect(AskDetailView.outcomeState(proceeded) == "Proceeded without an answer")
        #expect(AskDetailView.outcomeNoteLabel(proceeded) == "Note")
    }

    /// A record settled by something this build does not model must report the
    /// server's own word rather than claiming it was answered.
    @Test func anUnmodelledTerminalStateIsReportedVerbatim() throws {
        let expired = try ask(state: "expired")

        #expect(expired.isPending == false, "a terminal state string still settles the record")
        #expect(AskDetailView.outcomeState(expired) == "expired")
    }

    /// The timestamps decide, not the state string. A record fetched by id
    /// carries the terminal timestamps but no projected state, so any code
    /// reading `state` to decide what happened treats a settled ask as still
    /// waiting — and then reports the wrong outcome for it.
    @Test func aDismissalWithNoStateStringStillReportsDismissed() throws {
        let dismissed = try ask(canceledAt: 1_786_219_586_479, resolution: "dismissed")

        #expect(dismissed.state == nil)
        #expect(dismissed.isPending == false)
        #expect(AskDetailView.outcomeState(dismissed) == "Dismissed")
    }
}

/// An answer that is recorded but not yet delivered says so.
///
/// The daemon stamps a resolution when delivery is CONFIRMED and stays silent
/// while it retries, so "Answered" on its own would claim the agent has the
/// answer the moment the write returns.
@MainActor
struct AnswerDeliveryStateTests {

    /// Built by decoding, because a field the decoder cannot see must be absent
    /// here too — the whole rule turns on a key the producer does not emit.
    private func ask(
        answeredAt: Int64? = nil, canceledAt: Int64? = nil, resolution: String? = nil
    ) throws -> AskRequest {
        var object: [String: Any] = [
            "requestID": "ask_delivery",
            "question": "Ship it?",
            "askedAt": 1_700_000_000_000,
        ]
        if let answeredAt { object["answeredAt"] = answeredAt }
        if let canceledAt { object["canceledAt"] = canceledAt }
        if let resolution { object["resolution"] = resolution }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    /// Answered, no resolution yet: still being delivered.
    @Test func anansweredAskWithoutResolutionIsAwaitingDelivery() throws {
        #expect(AskDetailView.isAwaitingDelivery(try ask(answeredAt: 100)), """
            an answer the agent has not received yet reads as fully delivered, \
            which is the claim the resolution exists to make honest
            """)
    }

    /// Answered and confirmed: nothing to say.
    @Test func aconfirmedAnswerIsNotAwaiting() throws {
        #expect(!AskDetailView.isAwaitingDelivery(
            try ask(answeredAt: 100, resolution: "answered_delivered")), """
            a delivered answer still advertises that it is being delivered
            """)
    }

    /// A dismissal has nothing to deliver.
    ///
    /// Without this the line would sit on every dismissed ask forever, since a
    /// dismissal never gains a delivery resolution.
    @Test func adismissalIsNotAwaitingDelivery() throws {
        #expect(!AskDetailView.isAwaitingDelivery(
            try ask(canceledAt: 200)), """
            a dismissed ask claims to be delivering an answer it never had
            """)
        #expect(!AskDetailView.isAwaitingDelivery(
            try ask(answeredAt: 100, canceledAt: 200)), """
            an ask that was answered and then cancelled still claims delivery
            """)
    }

    /// A pending ask is not awaiting delivery either.
    @Test func apendingAskIsNotAwaitingDelivery() throws {
        #expect(!AskDetailView.isAwaitingDelivery(try ask()))
    }
}
