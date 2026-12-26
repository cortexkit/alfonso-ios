import Foundation
import Testing
@testable import Alfonso

/// How a review's rounds become its versions, where notes sit on the version
/// they were written on, and where a note on changed text was.
@MainActor
struct ReviewHistoryTests {
    static func round(_ number: Int, _ version: String, _ snapshot: ReviewSnapshot? = nil) -> ReviewRound {
        ReviewRound(number: number, version: version, sender: ReviewAuthor(kind: "user", id: nil),
                    createdAtMs: .milliseconds(Int64(number) * 1_000), sendId: "send-\(number)",
                    hasSnapshot: snapshot?.state == "stored", delivery: nil, snapshot: snapshot)
    }

    static func note(_ id: String, round: Int, anchor: MarkdownAnchor? = nil) throws -> ReviewNote {
        ReviewNote(id: id, clientNoteId: nil, round: round, author: ReviewAuthor(kind: "user", id: nil), kind: .comment,
                   anchor: try anchor.map { try ReviewAnchor(file: $0) }, text: "Note \(id).", replacement: nil,
                   severity: nil, attachments: [], state: .open, reason: nil, stateBy: nil, stateAtMs: nil,
                   createdAtMs: .milliseconds(0), replies: [])
    }

    static func stored(_ artifact: String, _ sha: String) -> ReviewSnapshot {
        ReviewSnapshot(state: "stored", artifactId: artifact, sha256: sha, sizeBytes: 10)
    }

    // MARK: Versions

    /// Rounds in a row on one version are one entry; a version returned to
    /// after another is a new entry. Rounds are taken by number, whatever
    /// order they arrive in.
    @Test func consecutiveRoundsOnOneVersionMergeAndAReturnIsANewEntry() {
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "b", count: 64)
        let history = ReviewHistory(rounds: [Self.round(4, a), Self.round(2, a), Self.round(1, a), Self.round(3, b)], notes: [])
        #expect(history.versions.map(\.rounds) == [[1, 2], [3], [4]])
        #expect(history.versions.map(\.sha256) == [a, b, a])
        #expect(history.versions.map(\.id) == [1, 3, 4])
        #expect(history.versions.map(\.createdAtMs) == [.milliseconds(1_000), .milliseconds(3_000), .milliseconds(4_000)])
        #expect(history.current?.rounds == [4])
        #expect(history.version(ofRound: 2)?.id == 1)
        #expect(history.version(ofRound: 9) == nil)
        #expect(ReviewHistory(rounds: [], notes: []).current == nil)
    }

    /// One version's copy: the earliest stored copy among its rounds;
    /// otherwise the newest round's recorded outcome, or no copy when that
    /// round has no snapshot record.
    @Test func aMergedVersionsCopyPrefersAStoredOne() {
        let a = String(repeating: "a", count: 64)
        let unreadable = ReviewSnapshot(state: "unavailable", reason: "file_unreadable")
        let mismatch = ReviewSnapshot(state: "unavailable", reason: "version_mismatch")
        #expect(ReviewHistory.snapshot(of: [Self.round(1, a, unreadable), Self.round(2, a, Self.stored("x", a)),
                                            Self.round(3, a, Self.stored("y", a))])
            == .stored(artifactId: "x", sha256: a, sizeBytes: 10))
        #expect(ReviewHistory.snapshot(of: [Self.round(1, a, unreadable), Self.round(2, a, mismatch)])
            == .unavailable(.versionMismatch))
        #expect(ReviewHistory.snapshot(of: [Self.round(1, a)]) == ReviewSnapshotCopy.none)
    }

    /// Each version lists the notes first written on its rounds, from prefrontal's
    /// second-round sample: three on the first version, one on the second.
    @Test func eachVersionHasTheNotesFirstWrittenOnIt() throws {
        let review = try ReviewVectors.decode(DocumentReview.self, "second-round.json", ["round", "reply", "review"])
        let history = ReviewHistory(review: review)
        #expect(history.versions.map(\.rounds) == [[1], [2]])
        #expect(history.versions.map { $0.notes.map(\.id) } == [["n1", "n2", "n3"], ["n4"]])
    }

    // MARK: Notes on their own version

    /// Notes made by the reader's own anchor maker on prefrontal's stored copy, CRLF
    /// and NUL included, are placed at their passages on that version, in
    /// passage order, with a whole-document note after them. No note made
    /// this way is ever not found on its own version.
    @Test func notesArePlacedOnTheVersionTheyWereWrittenOn() throws {
        let text = SnapshotVectors.firstText
        let exact = try MarkdownAnchor.make(file: text, byteRange: 21..<32)
        #expect(exact.exact == "Exact bytes")
        let heading = try MarkdownAnchor.make(file: text, byteRange: 2..<10)
        let notes = [try Self.note("exact", round: 1, anchor: exact), try Self.note("whole", round: 2),
                     try Self.note("heading", round: 1, anchor: heading), try Self.note("later", round: 3, anchor: exact)]
        let review = try SnapshotVectors.review()
        let history = ReviewHistory(rounds: review.rounds, notes: notes)
        let first = try #require(history.versions.first)
        let placed = history.notes(on: first, text: text)
        #expect(placed.map(\.id) == ["heading", "exact", "whole"])
        #expect(placed.map(\.placement) == [.placed(byteRange: 2..<10, lines: 1...1),
                                            .placed(byteRange: 21..<32, lines: 2...2), .wholeDocument])
        for start in 0..<text.utf8.count {
            for end in (start + 1)...text.utf8.count {
                guard let anchor = try? MarkdownAnchor.make(file: text, byteRange: start..<end) else { continue }
                let placement = ReviewHistory.placement(of: try Self.note("n", round: 1, anchor: anchor), onItsVersion: text)
                #expect(placement != .notFoundOnItsVersion, "\(start)..<\(end)")
            }
        }
    }

    /// Where the quote and its whole context repeat, the search by quote
    /// can't tell the two apart, but the note's offsets on its own version
    /// still place it on the occurrence it was written on.
    @Test func repeatedTextIsPlacedByTheOffsetsItWasWrittenAt() throws {
        let block = String(repeating: "x", count: 40) + "TODO" + String(repeating: "x", count: 40)
        let text = block + "\n" + block + "\n"
        let second = (block.utf8.count + 1 + 40)..<(block.utf8.count + 1 + 44)
        let anchor = try MarkdownAnchor.make(file: text, byteRange: second)
        #expect(anchor.locate(in: text) == .outdated)
        let note = try Self.note("todo", round: 1, anchor: anchor)
        #expect(ReviewHistory.placement(of: note, onItsVersion: text) == .placed(byteRange: second, lines: 2...2))
    }

    /// Offsets that don't hold the quote are a fault, said as such: never
    /// moved to a guess, never called changed text.
    @Test func offsetsThatDontHoldTheQuoteAreNotFound() throws {
        let text = SnapshotVectors.firstText
        let wrong = MarkdownAnchor(exact: "Exact bytes", prefix: "", suffix: "", start: 0, end: 11, startLine: 1, endLine: 1)
        let past = MarkdownAnchor(exact: "Exact bytes", prefix: "", suffix: "", start: 50, end: 61, startLine: 3, endLine: 3)
        for anchor in [wrong, past] {
            #expect(ReviewHistory.placement(of: try Self.note("n", round: 1, anchor: anchor), onItsVersion: text)
                == .notFoundOnItsVersion)
        }
    }

    // MARK: Where a note was

    /// A note whose quote is gone from the text shown points at the version
    /// it was written on and the place its anchor recorded there; one whose
    /// quote and context still find exactly one passage points nowhere, and
    /// so does one without a quote. The note is
    /// prefrontal's second-round sample's question on the first version.
    @Test func aNoteOnChangedTextPointsAtWhereItWas() throws {
        let review = try ReviewVectors.decode(DocumentReview.self, "second-round.json", ["round", "reply", "review"])
        let history = ReviewHistory(review: review)
        let question = try #require(review.notes.first { $0.id == "n2" })
        let origin = try #require(history.whereThisWas(question, shown: "# Plan\n\nWe ship in two phases.\n"))
        #expect(origin.version.rounds == [1])
        #expect(origin.version.sha256 == String(repeating: "a", count: 64))
        #expect(origin.byteRange == 10..<22)
        #expect(origin.lines == 3...5)
        #expect(history.whereThisWas(question, shown: "We ship in three phases.\n") == nil)
        let whole = try #require(review.notes.first { $0.id == "n1" })
        #expect(history.whereThisWas(whole, shown: "anything") == nil)
        let orphan = try Self.note("orphan", round: 7, anchor: question.anchor?.file)
        #expect(history.whereThisWas(orphan, shown: "") == nil)
    }
}
