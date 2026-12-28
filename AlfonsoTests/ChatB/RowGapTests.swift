import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A row is as tall as what it draws, and no taller.
///
/// The clipping work addressed a row that drew MORE than it promised. This is
/// the other direction: a row promising more than it draws leaves a band of
/// screen nothing occupies, reported as large gaps between consecutive
/// machine-injected user turns.
@MainActor
@Suite("row gap")
struct RowGapTests {
    private func descendants<T>(of type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { view in
            let current = (view as? T).map { [$0] } ?? []
            return current + descendants(of: type, in: view)
        }
    }

    private func promisedVersusDrawn(
        _ text: String, width: CGFloat = 402
    ) -> (promised: CGFloat, drawn: CGFloat) {
        let entry = AlfonChatEntry.turn(AgentTranscriptMessage(
            ordinal: 1, role: "user", text: text, blockSummaries: []))
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: .zero)
        row.render(entry: entry) { _ in }
        row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        row.layoutIfNeeded()
        let drawn = row.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        return (promised, drawn)
    }

    /// The shape that was reported: a turn whose whole content is an injected
    /// reminder block, several of them in a row.
    @Test func aReminderTurnLeavesNoEmptyBand() {
        let (promised, drawn) = promisedVersusDrawn("""
            <system-reminder>
            Work wi_00000001 finished (completed).
            Review the delivery with work("show", id=wi_00000001)
            </system-reminder>
            """)

        #expect(abs(promised - drawn) < 1, """
            the row promised \(promised)pt and draws \(drawn)pt, leaving \
            \(promised - drawn)pt of screen that nothing occupies
            """)
    }

    /// Searches for the mismatch rather than guessing which message has it.
    ///
    /// The reported gap did not reproduce on the two texts that were
    /// photographed, so this sweeps lengths and widths and reports the worst
    /// disagreement it finds. A test that only ever tries the example in the
    /// report cannot distinguish "fixed" from "not reproduced".
    @Test func noLengthOrWidthLeavesAnEmptyBand() {
        var worst: (promised: CGFloat, drawn: CGFloat, words: Int, width: CGFloat)?
        for width in [393.0, 402.0, 430.0, 440.0] as [CGFloat] {
            for words in stride(from: 4, through: 200, by: 7) {
                let body = (0..<words).map { "reminder\($0)" }.joined(separator: " ")
                let (promised, drawn) = promisedVersusDrawn(
                    "<system-reminder>\n\(body)\n</system-reminder>", width: width)
                let gap = promised - drawn
                if gap > (worst.map { $0.promised - $0.drawn } ?? 0) {
                    worst = (promised, drawn, words, width)
                }
            }
        }
        let found = worst.map { $0.promised - $0.drawn } ?? 0
        #expect(found < 1, """
            worst disagreement \(found)pt: promised \(worst?.promised ?? 0)pt and \
            drew \(worst?.drawn ?? 0)pt at \(worst?.words ?? 0) words, \
            \(worst?.width ?? 0)pt wide
            """)
    }

    /// A reminder wrapped around a longer notice, which is the other reported
    /// case and wraps to many more lines.
    @Test func aLongReminderTurnLeavesNoEmptyBand() {
        let (promised, drawn) = promisedVersusDrawn("""
            <system-reminder>
            <peer-message-notice pmid="pm_b523d81e" from="CEDAR" urgency="medium" sent="11s ago">
            YOUR AMBIGUITY FLAG IS CORRECT AND I CANNOT RESOLVE IT FROM HERE
            </peer-message-notice>
            Read it in full with peer_inbox(action="read", pmid="pm_b523d81e") when you reach a
            stopping point: no need to break focus now.
            </system-reminder>
            """)

        #expect(abs(promised - drawn) < 1, """
            the row promised \(promised)pt and draws \(drawn)pt, leaving \
            \(promised - drawn)pt of screen that nothing occupies
            """)
    }

    /// Grouped tool calls have no intrinsic width. The row must offer its full
    /// content width before the flow can build line stacks; otherwise it reserves
    /// their measured height while every chip remains unattached and invisible.
    @Test func aGroupedToolRunDrawsInsideItsPromisedHeight() {
        let names = [
            "work", "bash", "work", "bash", "bash",
            "bash", "bash", "write", "work", "board",
        ]
        let entry = AlfonChatEntry.turn(.init(ordinal: 1, role: "assistant", text: "", blockSummaries: names))
        let width: CGFloat = 402
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: .zero)
        row.render(entry: entry) { _ in }
        row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        row.layoutIfNeeded()

        let chips = descendants(of: ToolChipView.self, in: row)
        #expect(chips.map(\.name) == names)
        guard chips.count == names.count else { return }
        let frames = chips.map { row.convert($0.bounds, from: $0) }
        #expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 })
        let occupied = frames.map(\.maxY).max()! - frames.map(\.minY).min()!
            + TranscriptRowView.verticalPadding * 2
        #expect(abs(promised - occupied) < 1, """
            the grouped run promised \(promised)pt and its chips occupy \(occupied)pt, \
            leaving \(promised - occupied)pt of empty screen
            """)
    }

    /// An assistant turn whose text is present but draws nothing.
    ///
    /// Emptiness is tested with `isEmpty`, which a string of whitespace passes:
    /// the row then measures a body for it while the body renders no glyphs, and
    /// the difference is a band of screen nothing occupies. Real transcripts
    /// carry these — a step that emitted only a newline between tool calls.
    @Test func awhitespaceOnlyAssistantTurnLeavesNoEmptyBand() {
        for text in ["\n", "   ", "\n\n  \n", "\t"] {
            let entry = AlfonChatEntry.turn(AgentTranscriptMessage(
                ordinal: 2, role: "assistant", text: text, blockSummaries: []))
            let promised = TranscriptRowView.height(entry: entry, width: 402)
            let row = TranscriptRowView(frame: .zero)
            row.render(entry: entry) { _ in }
            row.frame = CGRect(x: 0, y: 0, width: 402, height: promised)
            row.layoutIfNeeded()
            let drawn = row.systemLayoutSizeFitting(
                CGSize(width: 402, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(promised - drawn) < 1, """
                whitespace-only text promised \(promised)pt and drew \(drawn)pt, \
                leaving \(promised - drawn)pt of empty screen
                """)
        }
    }

    /// A line is its row's only part, so the row places it by frame at the
    /// height the row promised less its padding: no constraint of the line's
    /// for each row to solve.
    @Test func aLineRowPlacesItsLineByFrameAtThePromisedHeight() throws {
        let entry = AlfonChatEntry.fold(ChatFoldLine(id: "a", style: .call, title: "Read a.swift"))
        let width: CGFloat = 402
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
        row.render(entry: entry) { _ in }
        row.layoutIfNeeded()
        let line = try #require(descendants(of: ChatCallLineView.self, in: row).first)
        let padding = TranscriptRowView.outerVerticalPadding(for: entry)
        #expect(line.convert(line.bounds, to: row) == CGRect(
            x: TranscriptRowView.horizontalPadding, y: padding,
            width: width - TranscriptRowView.horizontalPadding * 2, height: promised - padding * 2))
        let constraints = row.constraints + descendants(of: UIView.self, in: row).flatMap(\.constraints)
        #expect(!constraints.contains { $0.firstItem === line || $0.secondItem === line })
    }

    /// A bubble, a reply or a thought alone in its row is placed by frame,
    /// with no constraint on its words, and its last line ends where the
    /// row's measurement said: the text bottom plus the room under it.
    @Test func aRowOfOneTextPartDrawsItsWordsWhereTheRowPromised() throws {
        let user = AgentTranscriptMessage(ordinal: 1, role: "user",
            text: "Can you check the contrast on the settings page, and the footer too?", blockSummaries: [])
        let reply = AgentTranscriptMessage(ordinal: 2, role: "assistant",
            text: "The footer text is too light, so I changed it to the darker grey.\n\nIt reads well now.",
            blockSummaries: [])
        var bubbled = reply
        bubbled.drawsReplyBubble = true
        var thought = AgentTranscriptMessage(ordinal: 3, role: "assistant", text: "", blockSummaries: [])
        thought.reasoning = ["Checking the footer colour against the paper."]
        let cases: [(AlfonChatEntry, CGFloat)] = [
            (.turn(user), UserMessageBubbleView.padding),
            (.turn(reply), 0),
            (.turn(bubbled), ChatReplyBubble.vertical),
            (.turn(thought), ReasoningBodyView.verticalInset),
        ]
        for width in [393.0, 402.0] as [CGFloat] {
            for (entry, roomUnderWords) in cases {
                let promised = TranscriptRowView.height(entry: entry, width: width)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
                row.render(entry: entry) { _ in }
                row.layoutIfNeeded()
                let texts = descendants(of: UITextView.self, in: row)
                try #require(!texts.isEmpty, "\(entry.id) drew no words")
                let bottom = texts.map { $0.convert($0.bounds, to: row).maxY }.max()!
                let drawn = bottom + roomUnderWords + TranscriptRowView.outerVerticalPadding(for: entry)
                #expect(abs(promised - drawn) < 1, "\(entry.id) at \(width): promised \(promised), words end at \(drawn)")
                let constraints = row.constraints + descendants(of: UIView.self, in: row).flatMap(\.constraints)
                #expect(!constraints.contains { $0.firstItem is UITextView || $0.secondItem is UITextView })
            }
        }
    }

    /// A row of one part holds no stack, so the part brings no view or
    /// constraint it doesn't use. A row reused for an entry of stacked parts
    /// makes its stack then, and still draws a later one-part entry where it
    /// promised.
    @Test func aRowMakesAStackOnlyForStackedParts() throws {
        let user = AlfonChatEntry.turn(AgentTranscriptMessage(ordinal: 1, role: "user",
            text: "Can you check the contrast on the settings page?", blockSummaries: []))
        let line = AlfonChatEntry.fold(ChatFoldLine(id: "a", style: .call, title: "Read a.swift"))
        let row = TranscriptRowView(frame: .zero)
        func draw(_ entry: AlfonChatEntry) -> CGFloat {
            let promised = TranscriptRowView.height(entry: entry, width: 402)
            row.render(entry: entry) { _ in }
            row.frame = CGRect(x: 0, y: 0, width: 402, height: promised)
            row.layoutIfNeeded()
            return promised
        }
        func stacks() -> Int { row.subviews.count { $0 is UIStackView } }

        for entry in [user, line] {
            _ = draw(entry)
            #expect(stacks() == 0, "\(entry.id) made a stack it doesn't use")
        }
        let outcome = AlfonChatEntry.runOutcome(TranscriptLastRun(state: "interrupted"))
        _ = draw(outcome)
        #expect(stacks() == 1, "a row of stacked parts drew without its stack")
        let note = try #require(descendants(of: TranscriptRunOutcomeView.self, in: row).first)
        #expect(note.convert(note.bounds, to: row).minY == TranscriptRowView.outerVerticalPadding(for: outcome))

        let promised = draw(user)
        let words = try #require(descendants(of: UITextView.self, in: row).first)
        let bottom = words.convert(words.bounds, to: row).maxY
        #expect(abs(promised - (bottom + UserMessageBubbleView.padding + TranscriptRowView.outerVerticalPadding(for: user))) < 1,
                "a bubble drawn after stacked parts ends away from where its row promised")
    }

    /// Building a row breaks no Auto Layout constraint, fresh or reused. A user
    /// bubble broke two on every build: the row adds it at a one-point
    /// placeholder width before it knows its own, and the bubble's required
    /// leading gap couldn't fit beside the capsule's padding there. Each break
    /// is logged and recovered from, which costs time on every row built.
    @Test func buildingRowsBreaksNoConstraint() throws {
        let entries: [AlfonChatEntry] = [
            .turn(AgentTranscriptMessage(ordinal: 1, role: "user",
                text: "Can you check the contrast on the settings page?", blockSummaries: [])),
            .turn(AgentTranscriptMessage(ordinal: 2, role: "assistant",
                text: "The footer text is too light, so I changed it to the darker grey.", blockSummaries: [])),
        ]
        let row = TranscriptRowView(frame: .zero)
        let broken = try ConstraintBreakRecorder.recording(in: row) {
            // Fresh, then reused for each kind in turn, as a cell is.
            for entry in entries + entries {
                row.render(entry: entry) { _ in }
                row.frame = CGRect(x: 0, y: 0, width: 402, height: TranscriptRowView.height(entry: entry, width: 402))
                row.layoutIfNeeded()
            }
        }
        #expect(broken.isEmpty, "broke \(broken)")
    }
}

/// Records the constraints Auto Layout breaks inside `root` while `body`
/// runs, through the engine's delegate call on the view hosting them. Runs
/// synchronously on the main actor, so no other test's layout happens in
/// between.
@MainActor
private enum ConstraintBreakRecorder {
    static var root: UIView?
    static var breaks: [String] = []

    static func recording(in root: UIView, _ body: () -> Void) throws -> [String] {
        let system = try #require(class_getInstanceMethod(UIView.self,
            NSSelectorFromString("engine:willBreakConstraint:dueToMutuallyExclusiveConstraints:")),
            "UIKit no longer tells a view about a constraint it breaks")
        let recorder = try #require(class_getInstanceMethod(UIView.self,
            #selector(UIView.recordBreak(_:willBreakConstraint:dueToMutuallyExclusiveConstraints:))))
        (self.root, breaks) = (root, [])
        method_exchangeImplementations(system, recorder)
        defer {
            method_exchangeImplementations(system, recorder)
            self.root = nil
        }
        body()
        return breaks
    }

    /// Checked when the break happens: a rebuilt row removes the views whose
    /// constraints broke, so they are no longer inside `root` afterwards.
    static func note(_ constraint: NSLayoutConstraint) {
        guard let root, [constraint.firstItem, constraint.secondItem].contains(where: {
            ($0 as? UIView)?.isDescendant(of: root) == true
        }) else { return }
        breaks.append("\(constraint)")
    }
}

private extension UIView {
    /// Swapped in for UIKit's method by `ConstraintBreakRecorder`; the call to
    /// itself reaches UIKit's original while the two are swapped.
    @objc func recordBreak(_ engine: AnyObject, willBreakConstraint constraint: NSLayoutConstraint,
                           dueToMutuallyExclusiveConstraints constraints: [NSLayoutConstraint]) {
        MainActor.assumeIsolated { ConstraintBreakRecorder.note(constraint) }
        recordBreak(engine, willBreakConstraint: constraint, dueToMutuallyExclusiveConstraints: constraints)
    }
}
