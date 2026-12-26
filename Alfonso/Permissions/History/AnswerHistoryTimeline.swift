import Foundation

/// One answer and the computer whose Approvals keeps it. Each computer numbers
/// its own entries, so only both together identify one.
struct LocatedAnswer: Hashable, Sendable, Identifiable {
    struct Key: Hashable, Sendable {
        let computerID: String
        let entryID: String
    }

    let computerID: String
    let entry: AnswerHistoryEntry
    var id: Key { Key(computerID: computerID, entryID: entry.id) }
}

/// Merges the histories of several computers into one list, newest first,
/// while each is read a page at a time.
///
/// `shown` grows at its end. An entry joins it once no computer can
/// still serve one that belongs above it: every other computer has been read to
/// a point at least as old, or has nothing older, or is left out. Without that
/// wait, the next page of a computer that answers a lot would push its entries
/// in between rows that the person has already read.
///
/// The one exception is a computer that was left out for being slow and
/// answers after all (`receiveLate`). Its entries go where they belong, and the
/// page keeps in place what the person reads.
struct AnswerHistoryTimeline: Equatable, Sendable {
    static let pageSize = 50

    /// Why a computer's history isn't in the list.
    enum Absence: Hashable, Sendable {
        case noAnswer
        /// Its Approvals keeps no history that this phone may read.
        case notOffered
        /// It answered with something else than a page.
        case unreadable
    }

    private struct Source: Equatable, Sendable {
        enum State: Equatable, Sendable {
            /// There may be more, from `before` on; nil before its first page.
            case open(before: String?)
            case ended
            case absent(Absence)
        }

        let computerID: String
        var state = State.open(before: nil)
        /// Where the last page that was asked for starts, to go on from after being left out.
        var before: String?
        /// Answered late, and not yet read down to the end of the list.
        var isCatchingUp = false
        var entries: [AnswerHistoryEntry] = []
        /// The time each entry is merged by. Never newer than the one before
        /// it, so the order a computer served stays as it is even if its clock
        /// was once set back.
        var times: [Int64] = []
        var taken = 0
        var known: Set<String> = []

        var isOpen: Bool { if case .open = state { true } else { false } }
        var hasAnswered: Bool { state != .open(before: nil) }
        var waiting: Int { entries.count - taken }
    }

    private var sources: [Source]
    private(set) var shown: [LocatedAnswer] = []
    /// The time and computer each shown entry was merged by.
    private var places: [Place] = []

    /// Newer first, and the computer paired first at the same time.
    private struct Place: Equatable, Comparable, Sendable {
        let time: Int64
        let source: Int
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.time == rhs.time ? lhs.source < rhs.source : lhs.time > rhs.time }
    }

    /// `computerIDs` in the order the computers are paired, which decides
    /// between two answers of the same millisecond.
    init(computerIDs: [String]) { sources = computerIDs.map { Source(computerID: $0) } }

    /// Every computer has answered once or is left out.
    var hasFirstAnswers: Bool { sources.allSatisfy(\.hasAnswered) }
    /// Nothing more can join the list.
    var isComplete: Bool { !sources.contains(where: \.isOpen) }
    /// At least one computer's history was read.
    var hasHistory: Bool { sources.contains { if case .absent = $0.state { !$0.entries.isEmpty } else { $0.hasAnswered } } }

    /// The computers left out, in their order, and whether a part of their
    /// history is in the list all the same.
    var absences: [(computerID: String, reason: Absence, isPartlyShown: Bool)] {
        sources.compactMap { source in
            guard case let .absent(reason) = source.state else { return nil }
            return (source.computerID, reason, !source.entries.isEmpty)
        }
    }

    /// The computers to read next, each with where its page starts. The one the
    /// list waits for has nothing left to merge. The others are read early
    /// enough that the list won't wait for them soon after.
    var nextReads: [(computerID: String, before: String?)] {
        sources.compactMap { source in
            guard case let .open(before) = source.state, source.waiting < Self.pageSize / 2 else { return nil }
            return (source.computerID, before)
        }
    }

    /// The computers that answered late and may still serve entries that belong above the list's end.
    var isCatchingUp: Bool { !catchUpReads.isEmpty }
    var catchUpReads: [(computerID: String, before: String?)] {
        sources.filter { $0.isCatchingUp && $0.waiting == 0 }.compactMap { source in
            guard case let .open(before) = source.state else { return nil }
            return (source.computerID, before)
        }
    }

    /// Takes in the page of a computer that was left out for being slow.
    mutating func receiveLate(_ page: AnswerHistoryPage, from computerID: String) {
        guard let index = sources.firstIndex(where: { $0.computerID == computerID }),
              sources[index].state == .absent(.noAnswer) else { return }
        sources[index].state = .open(before: sources[index].before)
        sources[index].isCatchingUp = true
        receive(page, from: computerID)
    }

    mutating func receive(_ page: AnswerHistoryPage, from computerID: String) {
        guard let index = sources.firstIndex(where: { $0.computerID == computerID }),
              case let .open(before) = sources[index].state else { return }
        for entry in page.entries where sources[index].known.insert(entry.id).inserted {
            sources[index].entries.append(entry)
            sources[index].times.append(min(entry.answeredAtMs, sources[index].times.last ?? .max))
        }
        // The same place again would never end.
        if let next = page.nextBefore, next != before {
            sources[index].state = .open(before: next)
            sources[index].before = next
        } else {
            sources[index].state = .ended
        }
        if sources[index].isCatchingUp { catchUp(index) }
        merge()
    }

    /// Leaves a computer out from here on, so that it doesn't hold back the
    /// others. What it already served stays.
    mutating func leaveOut(_ computerID: String, because reason: Absence) {
        guard let index = sources.firstIndex(where: { $0.computerID == computerID }), sources[index].isOpen else { return }
        sources[index].state = .absent(reason)
        sources[index].isCatchingUp = false
        merge()
    }

    /// Puts a late computer's entries where they belong, down to the list's end.
    /// From there on it's merged like the others.
    private mutating func catchUp(_ index: Int) {
        guard let end = places.last else { sources[index].isCatchingUp = false; return }
        var position = 0
        while sources[index].waiting > 0 {
            let place = Place(time: sources[index].times[sources[index].taken], source: index)
            guard place < end else { break }
            while places[position] <= place { position += 1 }
            shown.insert(answer(sources[index].taken, of: index), at: position)
            places.insert(place, at: position)
            sources[index].taken += 1
        }
        let reached = sources[index].times.last.map { Place(time: $0, source: index) }
        sources[index].isCatchingUp = sources[index].isOpen && sources[index].waiting == 0 && reached.map { $0 < end } ?? true
    }

    private func answer(_ entry: Int, of index: Int) -> LocatedAnswer {
        LocatedAnswer(computerID: sources[index].computerID, entry: sources[index].entries[entry])
    }

    private mutating func merge() {
        while let next = newestWaiting() {
            let place = Place(time: sources[next].times[sources[next].taken], source: next)
            let mayBePreceded = sources.indices.contains { index in
                guard index != next, sources[index].isOpen, sources[index].waiting == 0 else { return false }
                return sources[index].times.last.map { Place(time: $0, source: index) < place } ?? true
            }
            if mayBePreceded { return }
            shown.append(answer(sources[next].taken, of: next))
            places.append(place)
            sources[next].taken += 1
        }
    }

    private func newestWaiting() -> Int? {
        var best: Int?
        for index in sources.indices where sources[index].waiting > 0 {
            guard let held = best else { best = index; continue }
            if sources[index].times[sources[index].taken] > sources[held].times[sources[held].taken] { best = index }
        }
        return best
    }
}
