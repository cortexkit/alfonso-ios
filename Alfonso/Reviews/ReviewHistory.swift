import Foundation

/// The versions of a reviewed document that its review saw, oldest first.
///
/// History keeps only the versions a round was sent on: a version of the file
/// that no round named is not in it. Rounds are taken in round-number order,
/// and consecutive rounds that name the same version are one entry, since
/// they're the same text. A version a later round returns to, after a
/// different one, is a new entry: the reader went back to it, and the notes
/// of the rounds in between were written on other text.
struct ReviewHistory: Equatable, Sendable {
    struct Version: Equatable, Sendable, Identifiable {
        /// The version as the rounds named it: a file's or attachment's
        /// SHA-256, or a diff's head commit.
        let sha256: String
        /// The numbers of the rounds sent on it, ascending.
        let rounds: [Int]
        /// When the first of those rounds was sent.
        let createdAtMs: ReviewTime
        /// The copy prefrontal kept of it; see `ReviewHistory.snapshot(of:)`.
        let snapshot: ReviewSnapshotCopy
        /// The notes first written on it, in the review's order.
        let notes: [ReviewNote]

        /// Its first round's number, which no other entry shares.
        var id: Int { rounds[0] }
    }

    let versions: [Version]

    /// The version the newest round named, which is the last entry.
    var current: Version? { versions.last }

    init(review: DocumentReview) {
        self.init(rounds: review.rounds, notes: review.notes)
    }

    init(rounds: [ReviewRound], notes: [ReviewNote]) {
        versions = Self.versions(rounds: rounds, notes: notes)
    }

    /// The entry holding round `number`, or nil when no round has it.
    func version(ofRound number: Int) -> Version? {
        versions.first { $0.rounds.contains(number) }
    }

    /// The versions `rounds` saw, with the notes first written on each. Rounds
    /// with the same number keep the order they came in, so the result never
    /// depends on how the sort breaks ties.
    static func versions(rounds: [ReviewRound], notes: [ReviewNote]) -> [Version] {
        let ordered = rounds.enumerated().sorted { lhs, rhs in
            lhs.element.number == rhs.element.number ? lhs.offset < rhs.offset : lhs.element.number < rhs.element.number
        }.map(\.element)
        var runs: [[ReviewRound]] = []
        for round in ordered {
            if let last = runs.last?.last, last.version == round.version {
                runs[runs.count - 1].append(round)
            } else {
                runs.append([round])
            }
        }
        return runs.map { run in
            let numbers = run.map(\.number)
            return Version(sha256: run[0].version, rounds: numbers, createdAtMs: run[0].createdAtMs,
                           snapshot: snapshot(of: run), notes: notes.filter { numbers.contains($0.round) })
        }
    }

    /// The copy of a version sent on several rounds in a row: the earliest
    /// round's stored copy, since every round on the version names the same
    /// bytes. It isn't read here, so it can still fail its checks when shown.
    /// With no stored copy, the newest round's recorded outcome says why,
    /// since it's prefrontal's latest attempt, or no copy when that round has none.
    static func snapshot(of run: [ReviewRound]) -> ReviewSnapshotCopy {
        let copies = run.map { $0.snapshot?.copy ?? .none }
        if let stored = copies.first(where: { if case .stored = $0 { true } else { false } }) { return stored }
        return copies.last ?? .none
    }

    // MARK: Notes on a version

    /// The notes first written on `version`, placed in `text`, which must be
    /// that version's own text: those placed in the order of their passages,
    /// then the rest in the order they were written.
    func notes(on version: Version, text: String) -> [ReviewVersionNote] {
        let placed = version.notes.enumerated().map { index, note in
            (note: ReviewVersionNote(note: note, placement: Self.placement(of: note, onItsVersion: text)), order: index)
        }
        return placed.sorted { lhs, rhs in
            switch (lhs.note.placement, rhs.note.placement) {
            case let (.placed(left, _), .placed(right, _)):
                left.lowerBound == right.lowerBound ? lhs.order < rhs.order : left.lowerBound < right.lowerBound
            case (.placed, _): true
            case (_, .placed): false
            default: lhs.order < rhs.order
            }
        }.map(\.note)
    }

    /// Where `note` is in `text`, the text of the version it was written on.
    ///
    /// The note was made on exactly these bytes, so its anchor's stored UTF-8
    /// offsets are where its quote is, even in text that repeats, where a
    /// search by quote and context could find two candidates. The bytes there
    /// must be the quote; when they aren't, the note says so rather than being
    /// moved to a guess.
    static func placement(of note: ReviewNote, onItsVersion text: String) -> ReviewNotePlacement {
        guard let anchor = note.anchor?.file else { return .wholeDocument }
        let bytes = text.utf8
        guard anchor.start >= 0, anchor.start < anchor.end, anchor.end <= bytes.count else { return .notFoundOnItsVersion }
        let start = bytes.index(bytes.startIndex, offsetBy: anchor.start)
        let end = bytes.index(bytes.startIndex, offsetBy: anchor.end)
        guard bytes[start..<end].elementsEqual(anchor.exact.utf8) else { return .notFoundOnItsVersion }
        let span = MarkdownSourceSpan.inFile(text, byteRange: anchor.start..<anchor.end)
        return .placed(byteRange: span.byteRange, lines: span.startLine...span.endLine)
    }

    /// The notes first written on `version` when its text can't be shown, in
    /// the review's order: each at the lines its anchor recorded, a note with
    /// no passage as on the whole file, and one whose recorded lines are
    /// unusable as not placed.
    func notesAsRecorded(on version: Version) -> [ReviewVersionNote] {
        version.notes.map { note in
            guard let anchor = note.anchor?.file else {
                return ReviewVersionNote(note: note, placement: .wholeDocument)
            }
            guard anchor.startLine >= 1, anchor.startLine <= anchor.endLine else {
                return ReviewVersionNote(note: note, placement: .notFoundOnItsVersion)
            }
            return ReviewVersionNote(note: note, placement: .asRecorded(lines: anchor.startLine...anchor.endLine))
        }
    }

    // MARK: Where a note was

    /// For a note the reader can't place in the text shown, the version it was
    /// written on and the place its anchor recorded there, so that version can
    /// be opened at that spot. The recorded place isn't checked against that
    /// version's text here; the version page places notes itself.
    ///
    /// `shown` is the text the note is being read against, normally the
    /// current version. The note can't be placed there when its quote and
    /// context don't find exactly one passage (`MarkdownAnchor.locate`): its
    /// text changed, or it now appears more than once. Nil when the note is
    /// found once in `shown`, quotes no passage, or was written on a round the
    /// history doesn't have.
    func whereThisWas(_ note: ReviewNote, shown: String) -> ReviewNoteOrigin? {
        guard let anchor = note.anchor?.file, anchor.locate(in: shown) == .outdated,
              let version = version(ofRound: note.round),
              anchor.start >= 0, anchor.start < anchor.end, anchor.startLine >= 1, anchor.startLine <= anchor.endLine
        else { return nil }
        return ReviewNoteOrigin(version: version, byteRange: anchor.start..<anchor.end,
                                lines: anchor.startLine...anchor.endLine)
    }
}

/// Where a note sits on the version it was written on.
enum ReviewNotePlacement: Equatable, Sendable {
    /// Its quote, as UTF-8 byte offsets and one-based lines of that version.
    case placed(byteRange: Range<Int>, lines: ClosedRange<Int>)
    /// A note on the whole document, or one whose anchor names no passage.
    case wholeDocument
    /// Its anchor's offsets don't hold its quote in its own version's text.
    /// That never happens to a note prefrontal kept intact, so it marks a fault to
    /// fix, never text that changed: the note is listed unplaced, never moved.
    case notFoundOnItsVersion
    /// Its version's text can't be shown, so it is listed at the lines its
    /// anchor recorded when it was written, without being placed in any text.
    case asRecorded(lines: ClosedRange<Int>)
}

/// One note on the version it was written on.
struct ReviewVersionNote: Equatable, Sendable, Identifiable {
    let note: ReviewNote
    let placement: ReviewNotePlacement
    var id: String { note.id }
}

/// The version a note on changed text was written on, and where its quote was.
struct ReviewNoteOrigin: Equatable, Sendable {
    let version: ReviewHistory.Version
    /// The quote's UTF-8 byte offsets in that version, end exclusive.
    let byteRange: Range<Int>
    /// The quote's one-based lines in that version.
    let lines: ClosedRange<Int>
}
