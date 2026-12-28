import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A transcript that stops early says why, attributed to the run rather than to
/// the transcript.
struct LastRunOutcomeTests {

    /// The full terminal decodes.
    @Test func aLineageTerminalDecodes() throws {
        let chat = ChatListState(["content": [
            "lastRun": [
                "runId": "run_9",
                "state": "interrupted",
                "reason": "superseded",
            ],
        ]])

        let run = try #require(chat.lastRun)
        #expect(run.runID == "run_9")
        #expect(run.state == "interrupted")
        #expect(run.reason == "superseded")
    }

    /// An omitted key means no run, not a run with nothing in it.
    ///
    /// The producer omits the whole key rather than sending an empty object, so those
    /// two facts stay distinguishable. Treating an absent key as a present-but-blank
    /// run would render a note with no content.
    @Test func anAbsentKeyIsNoRun() throws {
        #expect(ChatListState(["content": ["activity": ["state": "idle"]]]).lastRun == nil)
    }

    /// An object carrying nothing recognised is also no run.
    ///
    /// Defence against a producer that sends `{}` despite the contract: an empty
    /// outcome would render as a note with a blank state, which reads as a rendering
    /// fault rather than as missing information.
    @Test func anEmptyObjectIsNoRun() throws {
        #expect(ChatListState(["content": ["lastRun": [String: Any]()]]).lastRun == nil)
    }

    /// A partial terminal keeps what it has.
    ///
    /// A run that started and has not finished carries an id and no state. Dropping
    /// the whole outcome because one field is missing would discard information the
    /// producer deliberately sent.
    @Test func aPartialTerminalKeepsWhatItHas() throws {
        let chat = ChatListState(["content": ["lastRun": ["runId": "run_3"]]])

        let run = try #require(chat.lastRun)
        #expect(run.runID == "run_3")
        #expect(run.state == nil)
        #expect(!run.isWorthReporting, "a run with no state should not produce a note")
    }

    /// A clean outcome is not reported; an abnormal one is.
    @Test func onlyAnAbnormalOutcomeIsWorthReporting() async {
        for state in ["completed", "active", "interrupted", "max_steps", "error"] {
            let lines = await outcomeLines(state)
            #expect(lines.count == (["completed", "active"].contains(state) ? 0 : 1), "\(state)")
        }
    }

    /// A state this build has never seen IS reported.
    ///
    /// The producer owns this vocabulary and may extend it. An unknown state must
    /// surface rather than be swallowed: an unexplained stop is the defect this
    /// exists to fix, so failing toward saying something is the safe direction.
    @Test func anUnknownStateStillSurfaces() async {
        let lines = await outcomeLines("quarantined_by_a_future_build")
        #expect(lines == ["The reply ended before it finished."])
    }

    private func outcomeLines(_ state: String) async -> [String] {
        let drawing = await ChatListSample.drawing([
            .passage("The reply", message: 1),
            .chat(isWorking: state == "active", ["lastRun": ["runId": "r1", "state": state]]),
        ])
        return drawing.rows.compactMap { row in
            guard case .runOutcome(let run) = row else { return nil }
            return run.reportingText
        }
    }
}
