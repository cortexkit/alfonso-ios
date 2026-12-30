import Foundation
import os
import SignedKit

/// What all paired computers say, joined into one list: where each Fonso is, what waits for the person, and which computer serves a room.
///
/// The shared rules decide: the crate `phone-merge` of github.com/cortexkit/alfonso-rules, which the Android app uses, too. The stores that read the computers
/// hand in what they have read, and find their own rows again by the computer and the id. So nothing is drawn from here.
///
/// It lasts as long as the pairings stay as they are. When they change, a new one begins with what the last one has kept on the disk.
@MainActor
final class JoinedLists {
    typealias Rules = OneList

    /// A name for each paired computer, in the order of pairing. A store's index of a computer is an index into this.
    let computers: [String]
    private let indices: [String: Int]
    /// Made at the first use, because the stores are made outside of the main actor.
    private lazy var rules = OneList(saved: kept.rules, order: kept.order, chosen: kept.chosen)
    private let disk: JoinedListsMemory?
    private var kept: JoinedListsMemory.Kept
    private let steady: @Sendable () -> Int64
    private struct Subject: Hashable {
        let computer: Int
        let part: Int
    }
    /// The last of each computer's answers, so that an equal one costs nothing, and to begin again should the rules have failed.
    private var said: [Subject: Rules.Said.Part] = [:]
    private var listeners: [@MainActor (Rules.News) -> Void] = []
    private static let log = Logger(subsystem: "com.cortexkit.alfonso", category: "JoinedLists")

    private(set) var fonsos: [Rules.Fonso] = []
    private var fonsosByID: [String: Rules.Fonso] = [:]
    private(set) var questions: [Rules.QuestionRow] = []
    private(set) var approvals: [Rules.ApprovalRow] = []
    private(set) var rooms: [Rules.RoomRow] = []
    private(set) var bell: Rules.Bell?

    nonisolated init(clients: [any ManagementClient], disk: JoinedListsMemory? = nil,
                     steady: @escaping @Sendable () -> Int64 = JoinedLists.sinceTheStart) {
        // Only a pretend computer has no id or another one's.
        var names: [String] = []
        for (index, client) in clients.enumerated() {
            let id = client.computerID ?? ""
            names.append(id.isEmpty || names.contains(id) ? "computer \(index)" : id)
        }
        computers = names
        indices = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        self.disk = disk
        self.steady = steady
        kept = disk?.load() ?? .init()
        order = kept.order
        chosen = kept.chosen
    }

    private nonisolated static let start = ContinuousClock.now
    /// Milliseconds that go on while the phone sleeps, too.
    nonisolated static let sinceTheStart: @Sendable () -> Int64 = { Int64((ContinuousClock.now - start) / .milliseconds(1)) }

    func index(of computer: String?) -> Int? { computer.flatMap { indices[$0] } }
    func fonso(_ id: String) -> Rules.Fonso? { fonsosByID[id] }

    /// Hears of every change, also of one that another store has brought.
    func observe(_ listener: @escaping @MainActor (Rules.News) -> Void) { listeners.append(listener) }

    /// To be called before a computer is asked for its questions. Its answer belongs to the number.
    func beginsQuestions(of computer: Int) -> Int { rules.begins(computer: computers[computer]) }

    /// What has been read together goes in together. The places have to be known by the time the questions are, or one whose Fonso is just
    /// moving is gone from the list.
    func hears(_ answers: [(computer: Int, part: Rules.Said.Part)]) {
        let news = answers.filter { said[Subject(computer: $0.computer, part: $0.part.number)] != $0.part }
        guard !news.isEmpty else { return }
        for answer in news { said[Subject(computer: answer.computer, part: answer.part.number)] = answer.part }
        take(rules.hears(paired: computers, said: news.map { .init(computer: computers[$0.computer], part: $0.part) }))
    }

    private func take(_ news: Rules.News) {
        guard !rules.hasEnded else { return beginAgain() }
        if news.wasRefused { Self.log.error("The rules for one list refused what a computer had said") }
        if let saved = news.saved { keep { $0.rules = saved } }
        if let fonsos = news.fonsos {
            self.fonsos = fonsos
            fonsosByID = Dictionary(fonsos.map { ($0.fonso, $0) }, uniquingKeysWith: { first, _ in first })
        }
        if let questions = news.questions { self.questions = questions }
        if let approvals = news.approvals { self.approvals = approvals }
        if let rooms = news.rooms { self.rooms = rooms }
        if let bell = news.bell { self.bell = bell }
        guard !news.changed.isEmpty else { return }
        for listener in listeners { listener(news) }
    }

    /// A fault in the rules ends them for good. The next ones get the same answers once, so a fault that these cause doesn't come back in a circle.
    private func beginAgain() {
        Self.log.fault("The rules for one list have failed")
        rules = OneList(saved: kept.rules, order: order, chosen: chosen)
        let all = said.map { Rules.Said(computer: computers[$0.key.computer], part: $0.value) }
        let news = rules.hears(paired: computers, said: all)
        if !rules.hasEnded { take(news) }
    }

    private func keep(_ change: (inout JoinedListsMemory.Kept) -> Void) {
        let before = kept
        change(&kept)
        if kept != before { disk?.save(kept) }
    }

    // MARK: the row of Fonsos

    /// The Fonsos from left to right, without those that the filter hides. The rules make the order anew at quiet moments only: after a start or
    /// more than five minutes away, once the computers have answered, and with another filter. Otherwise one that joins comes to the right end,
    /// and all others stay where they are.
    private(set) var order: [String]
    /// The one in the middle.
    private(set) var chosen: String?
    /// Hears of what the rules for the row have to be told although nothing was touched. The listener passes it on to `sortRow`, because it
    /// knows the filter.
    var onRowEvent: (@MainActor (Rules.DockEvent) -> Void)?
    private var rowWake: Task<Void, Never>?

    /// Tells the rules what has happened. `shown` is whom the filter lets through, or nil without one. True if the order or the one in the
    /// middle has changed.
    @discardableResult
    func sortRow(_ event: Rules.DockEvent, shown: [String]?) -> Bool {
        let now = steady()
        let row = rules.dock(event, shown: shown, now: now)
        guard !rules.hasEnded, !row.wasRefused else { return false }
        let before = (order, chosen)
        if let order = row.order { self.order = order }
        chosen = row.chosen
        keep { ($0.order, $0.chosen) = (order, row.remember) }
        rowWake?.cancel()
        rowWake = row.wakeAt.map { moment in
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(max(0, moment - now)))
                if !Task.isCancelled { self?.onRowEvent?(.rows) }
            }
        }
        return before != (order, chosen)
    }

    /// What the order of the row needs of each computer.
    enum Reading { case fonsos, questions, approvals }
    private var readings: [Int: Set<Reading>] = [:]
    private var wereAllRead = false
    private var leftFrontAt: Int64?

    /// To be called when a reading has been handed in. Questions and approvals count when their reading has failed, too: a computer needn't have them.
    func wasRead(_ reading: Reading, of computer: Int) {
        guard !wereAllRead else { return }
        readings[computer, default: []].insert(reading)
        guard readings.values.contains(where: { $0.contains(.fonsos) }) else { return }
        wereAllRead = computers.indices.allSatisfy { readings[$0]?.count == 3 }
        onRowEvent?(.answered(all: wereAllRead))
    }

    func leavesFront() { leftFrontAt = steady() }

    func returnsToFront() {
        readings = [:]
        wereAllRead = false
        onRowEvent?(.front(away: leftFrontAt.map { steady() - $0 } ?? 0))
        leftFrontAt = nil
    }
}

private extension OneList.Said.Part {
    var number: Int {
        switch self {
        case .box: 0
        case .names: 1
        case .running: 2
        case .places: 3
        case .questions: 4
        case .approvals: 5
        case .rooms: 6
        case .silent: 7
        }
    }
}

/// What the rules for one list want to know again after a start of the app: which computers have had a Fonso, how far its questions were
/// read, which computer serves a room, and how the Fonsos stood in their row. It holds no words of anybody's.
@MainActor
final class JoinedListsMemory {
    struct Kept: Codable, Equatable {
        /// The rules' own text.
        var rules: String?
        var order: [String] = []
        var chosen: String?
    }

    private let file: URL
    nonisolated init(file: URL) { self.file = file }

    nonisolated func load() -> Kept? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }

    func save(_ memory: Kept) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(memory).write(to: file, options: .atomic)
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}
