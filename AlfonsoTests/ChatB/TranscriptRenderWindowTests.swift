import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Which rows of a long conversation the chat screen draws
/// (`TranscriptRenderWindow`).
struct TranscriptRenderWindowTests {
    /// A reply written `index` seconds into the conversation.
    private static func row(_ index: Int) -> AlfonChatEntry {
        var turn = AgentTranscriptMessage(
            ordinal: Int64(index), role: "assistant", messageID: "msg_\(index)",
            text: "reply \(index)", blockSummaries: [])
        turn.createdAtMs = 1_800_000_000_000 + Int64(index) * 1_000
        return .turn(turn)
    }

    private static func rows(_ range: Range<Int>) -> [AlfonChatEntry] { range.map(row) }

    private static func ids(_ entries: [AlfonChatEntry]) -> [String] { entries.map(\.id) }

    private static func drawn(
        _ window: TranscriptRenderWindow, _ folded: [AlfonChatEntry]
    ) -> [String] {
        ids(window.drawn(from: folded))
    }

    @Test func aLongConversationOpensOnItsNewestRows() {
        let folded = Self.rows(0..<300)
        let window = TranscriptRenderWindow().resolved(for: folded)
        #expect(Self.drawn(window, folded) == Self.ids(Self.rows(260..<300)))
    }

    /// New rows at the bottom add to what is drawn; none is taken off the top.
    @Test func rowsArrivingAtTheBottomKeepEveryDrawnRow() {
        let window = TranscriptRenderWindow().resolved(for: Self.rows(0..<300))
        let later = Self.rows(0..<305)
        #expect(Self.drawn(window.resolved(for: later), later) == Self.ids(Self.rows(260..<305)))
    }

    /// Resolved for a reader following the newest, a window that would draw
    /// more than `followingCount` rows starts again from the newest
    /// `initialCount`: a level that draws several rows per message would
    /// otherwise keep every row since the floor.
    @Test func aWindowFollowingTheNewestStartsAgainOnceItHoldsTooMany() {
        let window = TranscriptRenderWindow().resolved(for: Self.rows(0..<300))
        let within = Self.rows(0..<(260 + TranscriptRenderWindow.followingCount))
        #expect(Self.drawn(window.resolved(for: within, followingNewest: true), within)
                    == Self.ids(Self.rows(260..<within.count)),
                "a window holding no more than the following count was trimmed")
        let beyond = Self.rows(0..<(261 + TranscriptRenderWindow.followingCount))
        let start = beyond.count - TranscriptRenderWindow.initialCount
        #expect(Self.drawn(window.resolved(for: beyond, followingNewest: true), beyond)
                    == Self.ids(Self.rows(start..<beyond.count)))
    }

    /// Rows without a time, such as a level's call lines, can't pin a window.
    /// Starting again pins at the nearest dated row above the newest rows
    /// rather than past them, which would draw the whole conversation.
    @Test func startingAgainPinsAtTheNearestDatedRowAboveUndatedOnes() {
        let window = TranscriptRenderWindow().resolved(for: Self.rows(0..<300))
        let undated: [AlfonChatEntry] = (300..<500).map { index in
            var turn = AgentTranscriptMessage(
                ordinal: Int64(index), role: "assistant", messageID: "msg_\(index)",
                text: "reply \(index)", blockSummaries: [])
            turn.createdAtMs = nil
            return .turn(turn)
        }
        let folded = Self.rows(0..<300) + undated
        #expect(Self.drawn(window.resolved(for: folded, followingNewest: true), folded)
                    == Self.ids(Array(folded[299...])))
    }

    /// A call line carries the call's time, which needn't follow the
    /// messages' order. Starting again never pins to one: pinned to an early
    /// call time, the window would start at the first row and draw them all.
    @Test func startingAgainSkipsCallLinesAndNeverDrawsMore() {
        let window = TranscriptRenderWindow().resolved(for: Self.rows(0..<300))
        let calls: [AlfonChatEntry] = (0..<200).map { index in
            var line = ChatFoldLine(id: "call-\(index)", style: .call, title: "Read notes.md")
            line.time = 1_000
            return .fold(line)
        }
        let folded = Self.rows(0..<300) + calls
        let started = window.resolved(for: folded, followingNewest: true)
        #expect(Self.drawn(started, folded) == Self.ids(Array(folded[299...])))
    }

    /// A call line carries its call's start, which can be earlier than the
    /// messages above it. Growth that reaches such a line draws one block
    /// more, not every row since the first one written after that time.
    @Test func growingOntoACallLineWithAnEarlyTimeDrawsOneBlock() {
        let calls: [AlfonChatEntry] = (0..<200).map { index in
            var line = ChatFoldLine(id: "call-\(index)", style: .call, title: "Read notes.md")
            line.time = 1_000
            return .fold(line)
        }
        let folded = Self.rows(0..<100) + calls + Self.rows(100..<140)
        let window = TranscriptRenderWindow().resolved(for: folded)
        #expect(Self.drawn(window, folded) == Self.ids(Self.rows(100..<140)))
        let grown = window.grown(in: folded, olderMayArrive: false).window
        #expect(Self.drawn(grown, folded) == Self.ids(Array(folded[260...])),
                "one block of growth drew \(Self.drawn(grown, folded).count) rows")
        #expect(Self.drawn(grown.resolved(for: folded), folded) == Self.ids(Array(folded[260...])),
                "drawn again for the same rows, the window moved")
    }

    /// A quote can point to a row without a time above the window. The window
    /// then starts at that row, rather than drawing the whole conversation.
    @Test func aQuotedRowWithoutATimeIsIncludedWithoutDrawingEverything() {
        let untimed = AlfonChatEntry.fold(ChatFoldLine(id: "untimed", style: .call, title: "Read notes.md"))
        let folded = Self.rows(0..<100) + [untimed] + Self.rows(100..<200)
        let window = TranscriptRenderWindow().resolved(for: folded).including(100, in: folded)
        #expect(Self.drawn(window, folded) == Self.ids(Array(folded[100...])))
    }

    /// A reader scrolled up keeps every drawn row, however many arrive.
    @Test func aWindowNotFollowingTheNewestKeepsEveryDrawnRow() {
        let window = TranscriptRenderWindow().resolved(for: Self.rows(0..<300))
        let later = Self.rows(0..<600)
        #expect(Self.drawn(window.resolved(for: later, followingNewest: false), later)
                    == Self.ids(Self.rows(260..<600)))
    }

    /// A window that grew to every row the phone holds, followed back to the
    /// newest, draws only the newest rows again.
    @Test func aWholeDrawFollowedBackToTheNewestStartsAgain() {
        let folded = Self.rows(0..<300)
        var window = TranscriptRenderWindow().resolved(for: folded)
        while window.startIndex(in: folded) > 0 {
            window = window.grown(in: folded, olderMayArrive: false).window
        }
        #expect(Self.drawn(window, folded) == Self.ids(folded))
        #expect(Self.drawn(window.resolved(for: folded, followingNewest: true), folded)
                    == Self.ids(Self.rows(260..<300)))
    }

    /// A chat that opened on a few cached rows draws the opening count once
    /// the computer's page brings older ones.
    @Test func olderRowsArrivingAboveAShortDrawFillItToTheOpeningCount() {
        let cached = Self.rows(290..<300)
        let window = TranscriptRenderWindow().resolved(for: cached)
        #expect(Self.drawn(window, cached).count == 10)
        let paged = Self.rows(200..<300)
        #expect(Self.drawn(window.resolved(for: paged), paged) == Self.ids(Self.rows(260..<300)))
    }

    /// Each approach to the top draws a block more of the rows the phone
    /// holds. The computer is asked once fewer than two blocks of held rows
    /// remain above the drawn ones, and the rows its page brings wait above
    /// the drawn rows until the reader comes near them.
    @Test func heldRowsAreDrawnAndTheComputerIsAskedTwoBlocksAhead() {
        let folded = Self.rows(0..<200)
        var window = TranscriptRenderWindow().resolved(for: folded)

        var grown = window.grown(in: folded, olderMayArrive: true)
        #expect(!grown.asksComputer, "the computer was asked while the phone held 120 more rows")
        window = grown.window
        #expect(Self.drawn(window, folded) == Self.ids(Self.rows(120..<200)))

        grown = window.grown(in: folded, olderMayArrive: true)
        #expect(!grown.asksComputer, "the computer was asked while the phone held 80 more rows")
        window = grown.window

        grown = window.grown(in: folded, olderMayArrive: true)
        #expect(grown.asksComputer, "the computer wasn't asked with 40 held rows left above")
        window = grown.window
        #expect(Self.drawn(window, folded) == Self.ids(Self.rows(40..<200)))

        grown = window.grown(in: folded, olderMayArrive: true)
        window = grown.window
        #expect(Self.drawn(window, folded) == Self.ids(folded))
        #expect(window.startIndex(in: folded) == 0)
        #expect(window != .everything, "the window drew everything while older rows could still arrive")

        let paged = Self.rows(-50..<200)
        #expect(Self.drawn(window.resolved(for: paged), paged) == Self.ids(folded),
                "the computer's older rows were drawn before the reader came near them")
        grown = window.resolved(for: paged).grown(in: paged, olderMayArrive: false)
        #expect(Self.drawn(grown.window, paged) == Self.ids(Self.rows(-40..<200)))
        #expect(!grown.asksComputer, "the computer was asked after the conversation's start arrived")
        #expect(Self.drawn(grown.window.grown(in: paged, olderMayArrive: false).window, paged) == Self.ids(paged))
    }

    /// Hiding the oldest drawn row, as hiding tool calls can, keeps the window
    /// where it was: one row older is drawn in its place.
    @Test func hidingTheOldestDrawnRowKeepsTheWindowsPlace() {
        let folded = Self.rows(0..<100)
        let window = TranscriptRenderWindow().resolved(for: folded)
        let filtered = folded.filter { $0.id != Self.row(60).id }
        #expect(Self.drawn(window.resolved(for: filtered), filtered)
                    == [Self.row(59).id] + Self.ids(Self.rows(61..<100)))
    }

    /// A message the phone is still sending sits where it was written, which
    /// can be far above the newest rows. It is drawn, and so is everything
    /// below it.
    @Test func aMessageStillBeingSentIsDrawnWhereverItSits() {
        var folded = Self.rows(0..<100)
        let record = SentMessage(
            text: "still mine", sentAt: Date(timeIntervalSince1970: 1_800_000_010.5))
        folded.insert(.sent(record), at: 11)
        let window = TranscriptRenderWindow().resolved(for: folded)
        let shown = Self.drawn(window, folded)
        #expect(shown.first == AlfonChatEntry.sent(record).id,
                "a message still being sent was hidden above the newest rows")
        #expect(shown.count == folded.count - 11)
    }

    /// Rows without a time, from a computer too old to date its turns, are
    /// drawn when growth reaches them, like any others: the window keeps its
    /// place by its row. The computer is asked while it may hold older rows.
    @Test func undatedRowsAtTheTopAreDrawnByGrowthAndAskTheComputer() {
        let undated: [AlfonChatEntry] = (0..<5).map { index in
            .turn(AgentTranscriptMessage(
                ordinal: Int64(index), role: "assistant", messageID: nil,
                text: "undated \(index)", blockSummaries: []))
        }
        let folded = undated + Self.rows(0..<60)
        let grown = TranscriptRenderWindow().resolved(for: folded).grown(in: folded, olderMayArrive: true)
        #expect(grown.asksComputer, "fewer than two blocks of held rows remained, but the computer wasn't asked")
        #expect(Self.drawn(grown.window, folded) == Self.ids(folded))
        #expect(grown.window != .everything, "the window drew everything while older rows could still arrive")
        #expect(grown.window.grown(in: folded, olderMayArrive: true).asksComputer,
                "growth stalled under rows without a time")
    }

    /// A conversation with no dated row at all is drawn whole.
    @Test func aConversationWithoutTimesIsDrawnWhole() {
        let folded: [AlfonChatEntry] = (0..<50).map { index in
            .turn(AgentTranscriptMessage(
                ordinal: Int64(index), role: "assistant", messageID: nil,
                text: "undated \(index)", blockSummaries: []))
        }
        let window = TranscriptRenderWindow().resolved(for: folded)
        #expect(Self.drawn(window, folded).count == 50)
    }
}

/// A chat the home screen builds off screen measures its first rows a few at
/// a time, pausing between steps so a frame can be drawn in between.
@MainActor
struct GradualFirstPaintTests {
    @MainActor
    private final class PauseCount {
        var value = 0
    }

    @Test func rowsAreMeasuredAFewAtATimeWithAPauseBetweenSteps() async {
        let controller = TranscriptCollectionController()
        let pauses = PauseCount()
        controller.gradualPause = { _ in pauses.value += 1 }
        let entries: [AlfonChatEntry] = (0..<40).map { index in
            var turn = AgentTranscriptMessage(
                ordinal: Int64(index), role: "assistant", messageID: "msg_\(index)",
                text: "A reply long enough to wrap across a line or two, number \(index).",
                blockSummaries: [])
            turn.createdAtMs = 1_800_000_000_000 + Int64(index) * 1_000
            return .turn(turn)
        }

        await controller.prepareHeightsGradually(for: entries, width: 390)

        // Forty rows in steps of six are seven steps, with a pause between each.
        #expect(pauses.value == 6, "the rows were measured in \(pauses.value + 1) steps, not 7")
        #expect(entries.allSatisfy { controller.hasMeasuredHeight(of: $0, width: 390) },
                "a row was left unmeasured")
    }
}
