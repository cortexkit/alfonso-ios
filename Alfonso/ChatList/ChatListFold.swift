import Foundation

/// The rows of a chat at its level of detail, kept from one answer of the
/// chat list to the next.
///
/// Folding a whole chat for each new word would cost too much, so everything
/// but the newest entries is folded once and kept (`stable`). The newest
/// ones, where a chat changes, are folded anew behind it each time.
struct ChatListFold: Sendable {
    struct Output: Sendable {
        let rows: [AlfonChatEntry]
        /// The rows before this one are the same as in the last output.
        let changedFrom: Int
    }

    /// How many of the newest entries are folded anew each time, at least and
    /// at most.
    static let looseEntries = 40...80

    private var stable: ChatFold?
    private var stableEntries = 0
    private var stableNative: [String: AlfonChatEntry] = [:]
    private var rows: [AlfonChatEntry] = []
    private var drawn: [AlfonChatEntry] = []
    /// Where the rows of each row of the fold end, beginning with 0.
    private var ends = [0]
    /// How many of the fold's rows can't change any more without a new start.
    private var settledRows = 0
    private var quotes = ChatListQuotes()
    /// What was shown when the quotes were last looked at. More words of an
    /// entry change nothing about them.
    private var counted = (whole: -1, rest: 0, live: false)
    /// The asks whose answers stand in the chat, and those of them that stand
    /// among the entries folded for good.
    private var answered: Set<String> = []
    private var answeredForGood: Set<String> = []
    /// The Fonso worked at some time since this chat was first drawn.
    private var hasWorked = false
    /// The steps under the line that ends the chat, while it stands shut and
    /// the Fonso is known not to work.
    private var underTheLine: [String] = []
    /// The same steps, once the Fonso goes on below that line. Opening it then
    /// would push away what the person looks at.
    private var shut: [String] = []
    private var shutAt: ChatLevelsTable.Values?

    /// Folds what is shown. The entries from `changedFrom` on are different
    /// from the last time; nil when none is. A level, a word list or a choice
    /// that changed needs a new fold.
    mutating func update(_ shown: ChatListShown, changedFrom: Int?, chat: ChatListState?,
                         input: ChatFoldApplier.Inputs) -> Output {
        let before = drawn
        if input.live, !hasWorked { (shut, shutAt) = (underTheLine, input.values) }
        // At another level that line never stood there.
        if !shut.isEmpty, shutAt != input.values { shut = [] }
        hasWorked = hasWorked || input.live
        guard let values = input.values, let table = input.table else {
            // What a level shows of the work isn't known without its table, but
            // a message shows at every level.
            drawn = ChatListRows.pieces(shown.from(0)).compactMap { if case .message = $0.item { $0.entry } else { nil } }
            return Output(rows: drawn, changedFrom: zip(before, drawn).prefix { $0 == $1 }.count)
        }
        if shown.whole < stableEntries || (changedFrom.map { $0 < stableEntries } ?? false)
            || stable?.wordsStillHold(under: input.wording) == false { restart() }
        let end = endOfTheLine(in: shown)
        // Steps that are folded for good can't be cut any more.
        if let end, stableNative[end] != nil, stable?.shutThrough != end { restart() }
        var stable = stable ?? ChatFold(values: values, table: table, chosen: input.chosen, wording: input.wording)
        stable.wording = input.wording
        stable.shutThrough = end
        extend(&stable, with: shown)
        self.stable = stable

        var fold = stable
        let newest = shown.from(stableEntries)
        var loose = ChatListRows.pieces(newest, after: lastStep(in: shown))
        // Under words that stand there unfinished, one line says that the reply was stopped. The run's own would say it twice.
        // At a level that leaves such words out, only the run's own is left.
        let cut = newest.last { $0.state == .stopped && ($0.kind == .passage || $0.kind == .say) && ChatListRows.grows($0, at: values) }
        let stopped = cut.flatMap { cut in loose.lastIndex { $0.item.id == cut.id } }
        if let run = chat?.lastRun, run.isWorthReporting, stopped == nil || run.state != "cancelled" {
            // Messages that still wait at the end aren't a part of the run, so
            // how it ended stands above them.
            let notTaken = newest.reversed().prefix { $0.kind == .person && $0.waits }.count
            loose.insert(ChatListRows.outcome(run), at: loose.count - notTaken)
        }
        if let stopped { loose.insert(ChatListRows.outcome(.stoppedPart), at: stopped + 1) }
        fold.append(loose.map(\.item), live: input.live, hasWorked: hasWorked, running: input.running)
        underTheLine = chat?.activity != nil && !hasWorked ? fold.stepsUnderTheLastLine : []
        let native = ChatFoldApplier.NativeEntries(
            stable: stableNative, tail: Dictionary(uniqueKeysWithValues: loose.map { ($0.item.id, $0.entry) }))
        var same = ends[settledRows]
        rows.removeSubrange(same...)
        ends.removeSubrange((settledRows + 1)...)
        let growing = Set(shown.from(stableEntries).lazy.filter { $0.state == .writing }.map(\.id))
        for row in fold.rows.dropFirst(settledRows) {
            rows += ChatFoldApplier.entries(for: row, native: native, appearance: fold.appearance, input: input).map {
                growing.contains($0.id) ? ChatListRows.growing($0) : $0
            }
            ends.append(rows.count)
        }
        settledRows = min(stable.stablePrefixRowCount, fold.rows.count)
        // The working line keeps its room when the Fonso stops. The chat
        // follows its end, so a line that took its room along would move
        // every message down, and up again when the next run begins.
        drawn = rows
        if !input.live, !rows.isEmpty { drawn.append(ChatFoldApplier.nowLine("")) }
        if changedFrom != nil || counted != (shown.whole, shown.rest.count, input.live) {
            counted = (shown.whole, shown.rest.count, input.live)
            if quotes.update(shown, isWorking: input.live) { same = 0 }
        }
        quotes.hide(in: &drawn)
        let answered = answeredForGood.union(Self.answers(in: loose))
        if answered != self.answered {
            self.answered = answered
            same = 0
        }
        shortenAnsweredAsks(records: input.records)
        same += zip(before.dropFirst(same), drawn.dropFirst(same)).prefix { $0 == $1 }.count
        return Output(rows: drawn, changedFrom: same)
    }

    /// A fold that begins again, for another level or other words for the calls. It still
    /// knows which rows were drawn, that the Fonso has worked, and which steps
    /// were under a shut line then.
    func anew() -> Self {
        var fold = Self()
        (fold.drawn, fold.hasWorked) = (drawn, hasWorked)
        (fold.underTheLine, fold.shut, fold.shutAt) = (underTheLine, shut, shutAt)
        return fold
    }

    private mutating func restart() { self = anew() }

    /// The last of the steps that stay under the shut line. One that was
    /// replaced is gone, and then the one before it is the last.
    private func endOfTheLine(in shown: ChatListShown) -> String? {
        guard let last = shut.last else { return nil }
        if stableNative[last] != nil { return last }
        let loose = shown.from(stableEntries)
        return shut.last { step in stableNative[step] != nil || loose.contains { $0.id == step } }
    }

    /// Folds in the older ones of the loose entries for good, once there are
    /// too many. One that is still under way stays loose.
    private mutating func extend(_ stable: inout ChatFold, with shown: ChatListShown) {
        guard shown.whole - stableEntries > Self.looseEntries.upperBound else { return }
        var end = stableEntries
        for index in stableEntries..<shown.whole - Self.looseEntries.lowerBound {
            let entry = shown.entries[index]
            guard ![.writing, .running, .waiting, .stopped].contains(entry.state) else { break }
            // What a step says of itself stands below its last entry, so a
            // step stays together, and with it a call and its notices.
            if entry.step == nil || shown.entries[index + 1].step != entry.step { end = index + 1 }
        }
        guard end > stableEntries else { return }
        let pieces = ChatListRows.pieces(Array(shown.entries[stableEntries..<end]), after: lastStep(in: shown))
        stable.append(pieces.map(\.item), live: false)
        for piece in pieces { stableNative[piece.item.id] = piece.entry }
        stableEntries = end
        answeredForGood.formUnion(Self.answers(in: pieces))
    }

    /// The newest entry of a step among those that are folded for good.
    private func lastStep(in shown: ChatListShown) -> ChatListEntry? { shown.entries[..<stableEntries].last(where: \.isOfAStep) }

    /// The asks that one of these answers.
    private static func answers(in pieces: [ChatListRows.Piece]) -> [String] {
        pieces.flatMap { piece -> [String] in
            guard case .message(_, .askReply, let message) = piece.item else { return [] }
            return message.wakeResolution?.record?.items.compactMap(\.askAnswer?.askID) ?? []
        }
    }

    private mutating func shortenAnsweredAsks(records: [String: String]) {
        guard !answered.isEmpty else { return }
        for index in drawn.indices {
            guard case .ask(let turn, let call, let question) = drawn[index],
                  let id = (call.callKey.flatMap { records[$0] } ?? call.output).flatMap(TranscriptAskRecord.askID),
                  answered.contains(id) else { continue }
            drawn[index] = ChatFoldApplier.answeredAsk(id, asked: turn, by: call, question: question, rowID: drawn[index].id)
        }
    }
}

/// Which of the Fonso's messages show no quote: the only answer to the
/// person's latest message, which stands right under it.
struct ChatListQuotes: Sendable {
    private struct Fact: Encodable, Equatable {
        let id: String
        let person: Bool
        let messageId: String
        var quotes: String?
    }

    private var facts: [Fact] = []
    private var hidden: Set<String> = []

    /// Answers whether it hides other quotes than before.
    mutating func update(_ shown: ChatListShown, isWorking: Bool) -> Bool {
        let entries = shown.from(0)
        // A second answer brings a quote back, so nothing is hidden in the
        // turn that still runs.
        let running = isWorking ? entries.last { $0.kind != .person }?.turn : nil
        let new = entries.compactMap { entry -> Fact? in
            guard running == nil || entry.turn != running || entry.kind == .person,
                  let message = entry.message.messageID else { return nil }
            if entry.kind == .person { return Fact(id: entry.id, person: true, messageId: message) }
            guard entry.kind == .say, let reply = entry.message.spokenMessages.first?.verifiedQuote else { return nil }
            return Fact(id: entry.id, person: false, messageId: message, quotes: reply.messageID)
        }
        guard new != facts else { return false }
        facts = new
        let before = hidden
        hidden = Self.hidden(among: new)
        return hidden != before
    }

    private static func hidden(among facts: [Fact]) -> Set<String> {
        guard facts.contains(where: { $0.quotes != nil }),
              let request = try? JSONEncoder().encode(facts),
              let reply = try? OccipitalChatRules.hiddenQuotes(String(decoding: request, as: UTF8.self))
        else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: Data(reply.utf8))) ?? []
    }

    func hide(in rows: inout [AlfonChatEntry]) {
        guard !hidden.isEmpty else { return }
        for index in rows.indices {
            guard case .message(let turn, let words) = rows[index], hidden.contains(turn.orderedReplyRowID ?? "") else { continue }
            rows[index] = .message(turn, words.omittingQuote)
        }
    }
}
