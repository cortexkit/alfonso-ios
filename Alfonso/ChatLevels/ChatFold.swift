import Foundation

/// A fold of the chat's display transcript, after the reader has stored the
/// transcript and fed all of its calls to the tool display store.
struct ChatFold: Sendable {
    enum MessageKind: Sendable, Equatable {
        case user, said, reply, ask, askReply
        /// Changes, media, lines and captions stand apart without ending the turn.
        case other
        /// A local send still waiting to enter the chat.
        case queuedUser
    }

    struct Arrival: Sendable, Equatable {
        let message: AgentTranscriptMessage
        var part: TranscriptUserPart? = nil

        /// Nothing but the notice's own words says what arrived.
        var hasNoRecord: Bool {
            message.wakeResolution?.record == nil && message.wakeResolution?.notice == nil
        }
    }

    struct Notice: Sendable, Equatable {
        let id: String
        let source: SessionNotice
    }

    struct TokenCount: Sendable, Equatable {
        let tokens: UInt64
        var estimated = false
    }

    struct Context: Sendable, Equatable {
        var tokens: TokenCount? = nil
        var stamped = false
        var dropped = false
        var notSent = false
    }

    struct Call: Sendable, Equatable {
        let id: String
        let source: AgentToolCall
        var messageID: String? = nil
        var notices: [Notice] = []
        var context = Context()
    }

    /// Ordered display items, with stable ids supplied by the transcript projection.
    /// Reasoning is a piece of internal thinking; commentary is the agent's
    /// outward text to nobody. A sent message is a `peer_send` promoted out of
    /// the work block; its call remains the tap target. Arrivals are groups of
    /// incoming attributed rows. Result notices (Rides) belong to their call,
    /// not to the arrivals. A message covers the desktop's items that always
    /// stand in the chat: user, said, reply, ask, ask reply, changes, media,
    /// line and caption. A queued user message is drawn after the stored items.
    /// A stored part of a message, as Magic Context names it.
    struct PartRef: Sendable, Equatable {
        let messageID: String
        let partKey: String
    }

    enum Item: Sendable, Equatable, Identifiable {
        case message(id: String, kind: MessageKind, source: AgentTranscriptMessage)
        /// `part` names a stored piece, for whether Magic Context dropped it.
        case reasoning(id: String, text: String, part: PartRef? = nil)
        case commentary(id: String, text: String)
        case sent(Call)
        case arrivals(id: String, items: [Arrival])
        case call(Call)

        var id: String {
            switch self {
            case .message(let id, _, _), .reasoning(let id, _, _), .commentary(let id, _), .arrivals(let id, _): id
            case .call(let call), .sent(let call): call.id
            }
        }
    }

    /// The renderer uses these for message bubbles, work-block separators and
    /// the time, token and drop-mark slots. They never change the call payload.
    struct Appearance: Sendable, Equatable {
        let bubbles: Bool
        let lines: Bool
        let time: Bool
        let tokens: Bool
        let seal: Bool
    }

    struct ItemRow: Sendable, Equatable, Identifiable {
        let item: Item
        let short: Bool
        var notices: [NoticeRow] = []
        var id: String { item.id }
    }

    struct NoticeRow: Sendable, Equatable, Identifiable {
        let notice: Notice
        /// A sign on the call rather than a notice body.
        let short: Bool
        var id: String { notice.id }
    }

    struct Block: Sendable, Equatable, Identifiable {
        let id: String
        /// Calls and reasoning. A result notice stays attached to its call.
        fileprivate(set) var entries: [ItemRow]
    }

    enum Part: Sendable, Equatable {
        case block(Block)
        case item(ItemRow)
    }

    struct Summary: Sendable, Equatable {
        struct Span: Sendable, Equatable {
            let first: Int64
            let last: Int64
        }

        let phrases: [String]
        let failed: Int
        let long: Span?
        let took: String
        let tokens: TokenCount?
    }

    enum How: String, Sendable {
        case line = "Line", open = "Open", full = "Full"
    }

    struct Stretch: Sendable, Equatable, Identifiable {
        let id: String
        fileprivate(set) var how: How
        fileprivate(set) var newest: Bool
        let summary: Summary
        let parts: [Part]
    }

    /// What the line that ends the chat says while the Alfonso works, as the
    /// desktop's: where the chat shows the work's steps, only that it works;
    /// where it leaves them out, what the newest call of the turn does, or
    /// that it thinks.
    enum Now: Sendable, Equatable {
        case working
        case doing(String)
    }

    enum Row: Sendable, Equatable, Identifiable {
        case item(ItemRow)
        case block(Block)
        case stretch(Stretch)
        /// The line that ends the chat while the Alfonso works.
        case now(Now)

        var id: String {
            switch self {
            case .item(let row): row.id
            case .block(let block): block.id
            case .stretch(let stretch): stretch.id
            case .now: "now"
            }
        }
    }

    let appearance: Appearance
    private(set) var rows: [Row] = []
    private let values: ChatLevelsTable.Values
    private let rules: ChatLevelsTable.ToolKinds
    private let thinkingLabel: String?
    private let chosen: [String: Bool]
    private var openStretch: StretchBuilder?
    private var openBlock: Block?
    private var newestFinishedIndex: Int?
    private var provisionalCount = 0
    private var queued: [Row] = []
    /// The last of the steps that stood as one shut line at the chat's end when
    /// the Fonso began to work. While it works, they stay under that line, and
    /// what it does now stands below. Set before each append.
    var shutThrough: String?
    /// What the newest call since the person's last message does, whatever the
    /// level shows of it.
    private var lastDoing: String?
    /// What the library words calls from. Set before each append, so new
    /// calls take the newest records and views.
    var wording = ChatCallWording()
    /// What each call the library worded was worded from, by item id.
    private var wordedFrom: [String: ChatCallWording.Used] = [:]
    /// Pins of calls counted with the phone's own words because their view
    /// served no summary, or wasn't held yet.
    private var unwordedPins: Set<String> = []

    /// Rows below this count cannot change when items are appended. A later
    /// append can still change the newest open stretch, the provisional tail,
    /// and the working indication that follows it.
    var stablePrefixRowCount: Int {
        min(newestFinishedIndex ?? rows.count, rows.count - provisionalCount)
    }

    init(_ items: [Item] = [], values: ChatLevelsTable.Values, table: ChatLevelsTable,
         chosen: [String: Bool] = [:], wording: ChatCallWording = .init(), live: Bool = false) {
        self.values = values
        self.wording = wording
        rules = table.toolKinds
        thinkingLabel = table.kinds.first { $0.id == ChatToolKinds.NonTool.thinking.rawValue }?.label
        self.chosen = chosen
        appearance = Appearance(bubbles: values.bubbles, lines: values.lines, time: values.time,
                                tokens: values.tokens, seal: values.seal)
        append(items, live: live)
    }
}

extension ChatFold {
    /// Append ordered items from the same transcript. Prepending older pages,
    /// replacing an input or changing values requires a fresh fold.
    /// `running` is the call that runs or ran last, also one that isn't among
    /// the items. The line that ends the chat keeps it while the Fonso thinks or
    /// writes: a turn is mostly thinking, so that line would seldom name a step.
    /// `hasWorked`: the Fonso worked since the chat was first drawn. The steps
    /// at the chat's end that were open then stay open, also when the turn ends
    /// without a word. They fold when something follows that stands for itself.
    mutating func append(_ items: [Item], live: Bool, hasWorked: Bool = false, running: Call? = nil) {
        // Only the tail is provisional. The previous newest finished stretch
        // may also have to change how it stands when a newer one gets work.
        rows.removeLast(provisionalCount)
        for item in items { add(item) }
        let finishedAfter = rows.count

        if let block = openBlock { rows.append(.block(block)) }
        appendStretch(live: live || hasWorked, finished: false)
        rows.append(contentsOf: queued)
        if live {
            if values.hidesStretches {
                let doing = running.map { doing($0, library: libraryWords(for: $0)) } ?? lastDoing
                rows.append(.now(.doing(doing ?? thinkingLabel ?? String(localized: .ChatLevels.doingThink))))
            } else {
                rows.append(.now(.working))
            }
        }
        provisionalCount = rows.count - finishedAfter
    }

    /// The library's words for a call whose view serves a summary, noting
    /// what they came from. A view that arrives later, or a record that
    /// lands, rewords the call, so a fold that counted it otherwise can't be
    /// extended (`wordsStillHold`).
    private mutating func libraryWords(for call: Call) -> ChatCallWords? {
        guard let used = wording.used(for: call.source) else {
            if let pin = call.source.schemaPin { unwordedPins.insert(pin) }
            return nil
        }
        wordedFrom[call.id] = used
        return wording.words(for: call.source, from: used)
    }

    /// What the Fonso does while `call` runs, in a few words.
    private func doing(_ call: Call, library: ChatCallWords?) -> String {
        if let title = library?.movingTitle { return title }
        let name = call.source.name, input = ChatToolKinds.input(for: call.source)
        // A command has no title before it's written.
        if name == "bash", input.isEmpty, call.source.phase == .running { return String(localized: .ChatLevels.doingWriteCommand) }
        return ChatToolKinds.doing(tool: name, input: input)
    }

    /// Whether every call already folded would be worded the same from
    /// `wording`: no view it lacked has since served a summary, and no call
    /// the library worded has a changed view, record or start record.
    func wordsStillHold(under wording: ChatCallWording) -> Bool {
        !unwordedPins.contains { wording.summaries[$0] != nil } && wordedFrom.values.allSatisfy(wording.stillHolds)
    }

    private mutating func add(_ item: Item) {
        let kind: String
        var tally: ChatToolKinds.Tally?
        switch item {
        case .message(_, let kind, _):
            let row = Row.item(ItemRow(item: item, short: false))
            if kind == .queuedUser {
                queued.append(row)
                return
            }
            finishTail()
            rows.append(row)
            if kind == .user { lastDoing = nil }
            return
        case .reasoning: kind = ChatToolKinds.NonTool.thinking.rawValue
        case .commentary: kind = ChatToolKinds.NonTool.commentary.rawValue
        case .sent:
            kind = ChatToolKinds.NonTool.sent.rawValue
        case .arrivals: kind = ChatToolKinds.NonTool.arrivals.rawValue
        case .call(let call):
            let library = libraryWords(for: call)
            let input = library == nil ? ChatToolKinds.input(for: call.source) : [:]
            let words = library?.tally ?? ChatToolKinds.tally(tool: call.source.name, input: input)
            kind = library?.levelKind ?? rules.kind(for: call.source.name, input: input)
            if values.hidesStretches { lastDoing = doing(call, library: library) }
            tally = words
        }

        guard let setting = values.kinds[kind], setting.show else { return }
        // A hidden stretch has no row to open. Keep its enabled items in the
        // transcript without changing the saved grouping preference.
        let grouped = setting.group && !values.hidesStretches
        let row = ItemRow(item: item, short: setting.short, notices: noticeRows(for: item))
        switch item {
        // A notice with no record is read from its own words, a line for each
        // part, and takes its place in the work around it, as the desktop's
        // notice lines do. One with a record is an arrival of its own.
        case .arrivals(_, let items) where !grouped && items.allSatisfy(\.hasNoRecord):
            finishStretch()
            if openBlock == nil { openBlock = Block(id: "a:\(item.id)", entries: []) }
            openBlock?.entries.append(row)
        case .call, .reasoning:
            if grouped {
                finishBlock()
                beginStretch(at: item.id)
                openStretch?.appendEntry(row)
                openStretch?.summary.record(item, tally: tally)
                if item.id == shutThrough { openStretch?.shut() }
            } else {
                finishStretch()
                if openBlock == nil { openBlock = Block(id: "a:\(item.id)", entries: []) }
                openBlock?.entries.append(row)
            }
        default:
            if grouped {
                finishBlock()
                beginStretch(at: item.id)
                openStretch?.parts.append(.item(row))
                openStretch?.summary.record(item, tally: tally)
                if item.id == shutThrough { openStretch?.shut() }
            } else {
                finishTail()
                rows.append(.item(row))
            }
        }
    }

    private func noticeRows(for item: Item) -> [NoticeRow] {
        guard let rides = values.kinds[ChatToolKinds.NonTool.rides.rawValue], rides.show else { return [] }
        switch item {
        case .call(let call), .sent(let call): return call.notices.map { NoticeRow(notice: $0, short: rides.short) }
        default: return []
        }
    }

    private mutating func beginStretch(at id: String) {
        if openStretch == nil { openStretch = StretchBuilder(id: "run:\(id)") }
    }

    private mutating func finishTail() {
        finishBlock()
        finishStretch()
    }

    private mutating func finishBlock() {
        if let block = openBlock {
            rows.append(.block(block))
            openBlock = nil
        }
    }

    private mutating func finishStretch() {
        appendStretch(live: false, finished: true)
        openStretch = nil
    }

    private mutating func appendStretch(live: Bool, finished: Bool) {
        guard values.stretches != "hidden", let tail = openStretch else { return }
        let summary = tail.summary.result
        guard !summary.phrases.isEmpty else {
            // Commentary has no summary of its own. Show the notes without
            // a heading and leave the last group of actual work open.
            for case .item(let row) in tail.parts { rows.append(.item(row)) }
            return
        }
        demotePreviousStretch()
        if live, values.stretches == "collapsed", chosen[tail.id] == nil, let shut = tail.shutPart {
            rows.append(.stretch(Stretch(id: tail.id, how: .line, newest: true, summary: shut.summary, parts: shut.parts)))
            let later = tail.partsBelow(shut)
            if !later.isEmpty {
                rows.append(.stretch(Stretch(id: "below:\(tail.id)", how: .full, newest: true, summary: summary, parts: later)))
            }
            return
        }
        if finished { newestFinishedIndex = rows.count }
        rows.append(.stretch(Stretch(id: tail.id, how: how(for: tail.id, newest: true, live: live),
                                     newest: true, summary: summary, parts: tail.parts)))
    }

    private mutating func demotePreviousStretch() {
        guard let index = newestFinishedIndex, case .stretch(var stretch) = rows[index], stretch.newest else { return }
        stretch.newest = false
        stretch.how = how(for: stretch.id, newest: false, live: false)
        rows[index] = .stretch(stretch)
    }

    private func how(for id: String, newest: Bool, live: Bool) -> How {
        if values.stretches == "open" { return .full }
        if let open = chosen[id] { return open ? .open : .line }
        return (values.stretches == "older" && newest) || (values.stretches == "collapsed" && live) ? .open : .line
    }

    /// The steps under the line that ends the chat, as long as that line is shut by the settings and not by the person.
    var stepsUnderTheLastLine: [String] {
        guard values.stretches == "collapsed", let tail = openStretch, chosen[tail.id] == nil,
              !tail.summary.result.phrases.isEmpty else { return [] }
        return tail.parts.flatMap { part in
            switch part {
            case .block(let block): block.entries.map(\.id)
            case .item(let row): [row.id]
            }
        }
    }

    private struct StretchBuilder: Sendable {
        /// The first steps of a stretch, and the line for only them.
        struct Shut: Sendable {
            let parts: [Part]
            let summary: Summary
        }

        let id: String
        var parts: [Part] = []
        var summary = SummaryBuilder()
        private(set) var shutPart: Shut?

        /// Everything so far stays under the shut line.
        mutating func shut() { shutPart = Shut(parts: parts, summary: summary.result) }

        /// What came after that. A block that goes on is cut where the line ends.
        func partsBelow(_ shut: Shut) -> [Part] {
            var below = Array(parts.dropFirst(shut.parts.count))
            if case .block(let before) = shut.parts.last, case .block(let block) = parts[shut.parts.count - 1],
               block.entries.count > before.entries.count {
                let entries = Array(block.entries.dropFirst(before.entries.count))
                below.insert(.block(Block(id: "s:\(entries[0].id)", entries: entries)), at: 0)
            }
            return below
        }

        mutating func appendEntry(_ row: ItemRow) {
            if case .block = parts.last, case .block(var block) = parts.removeLast() {
                block.entries.append(row)
                parts.append(.block(block))
            } else {
                parts.append(.block(Block(id: "s:\(row.id)", entries: [row])))
            }
        }
    }
}

extension ChatFold {
    /// Counts a stretch as its items arrive, so appending a call does not walk
    /// the calls already in that stretch or any earlier stretch.
    struct SummaryBuilder: Sendable {
        private struct Done: Sendable {
            let tally: ChatToolKinds.Tally
            var things: Set<String> = []
            /// Calls that named no thing; each counts once.
            var unnamed = 0

            var phrase: String {
                tally.phrase(things.count + unnamed)
            }
        }

        private var done: [Done] = []
        private var index: [String: Int] = [:]
        private var arrived = 0
        private var thought = false
        private var failed = 0
        private var first: Int64?
        private var last: Int64?
        private var tokens: TokenCount?

        mutating func record(_ item: Item, tally: ChatToolKinds.Tally? = nil) {
            switch item {
            case .reasoning: thought = true
            case .arrivals(_, let items): arrived += items.count
            case .sent: count(ChatToolKinds.Counted.sentMessages.tally)
            case .call(let call):
                count(tally ?? ChatToolKinds.Counted.madeCalls.tally)
                if call.source.hasFailed { failed += 1 }
                if let at = call.source.startedAtMs, at != 0 { first = min(first ?? at, at) }
                if let end = call.source.finishedAtMs, end != 0 { last = max(last ?? end, end) }
                if !call.context.dropped, !call.context.notSent, let count = call.context.tokens {
                    let (sum, overflow) = (tokens?.tokens ?? 0).addingReportingOverflow(count.tokens)
                    tokens = TokenCount(tokens: overflow ? .max : sum,
                                        estimated: count.estimated || tokens?.estimated == true)
                }
            case .commentary, .message: break
            }
        }

        private mutating func count(_ tally: ChatToolKinds.Tally) {
            let position: Int
            if let existing = index[tally.key] {
                position = existing
            } else {
                position = done.count
                index[tally.key] = position
                done.append(Done(tally: tally))
            }
            let things = tally.things.filter { !$0.isEmpty }
            if things.isEmpty {
                done[position].unnamed += 1
            } else {
                done[position].things.formUnion(things)
            }
        }

        var result: Summary {
            let namedLimit = 4
            var phrases = done.prefix(namedLimit).map(\.phrase)
            if arrived > 0, phrases.count < namedLimit { phrases.append(String(localized: .ChatLevels.tallyArrived(count: arrived))) }
            if phrases.isEmpty, thought { phrases.append(String(localized: .ChatLevels.tallyThought)) }
            let more = done.count + (arrived > 0 ? 1 : 0) - namedLimit
            if more > 0 { phrases.append(String(localized: .ChatLevels.tallyAndMore(count: more))) }

            var long: Summary.Span?
            var took = ""
            if let first, let last, last > first {
                let (difference, overflow) = last.subtractingReportingOverflow(first)
                let elapsed = overflow ? Int64.max : difference
                if elapsed > 600_000 { long = Summary.Span(first: first, last: last) }
                took = ChatFold.lasted(elapsed)
            }
            return Summary(phrases: phrases, failed: failed, long: long, took: took, tokens: tokens)
        }
    }

    static func lasted(_ ms: Int64) -> String {
        func rounded(_ unit: Int64) -> Int64 { ms / unit + (ms % unit >= unit / 2 ? 1 : 0) }
        func padded(_ n: Int64) -> String { n < 10 ? "0\(n)" : "\(n)" }
        if ms < 1_000 { return String(localized: .ChatLevels.runningMilliseconds(count: String(ms))) }
        if ms < 60_000 {
            let seconds = String(format: ms < 10_000 ? "%.1f" : "%.0f", Double(ms) / 1_000)
            return String(localized: .ChatLevels.runningSeconds(seconds: seconds))
        }
        if ms < 3_600_000 {
            let seconds = rounded(1_000)
            return String(localized: .ChatLevels.runningMinutes(minutes: String(seconds / 60), seconds: padded(seconds % 60)))
        }
        let minutes = rounded(60_000)
        return String(localized: .ChatLevels.runningHours(hours: String(minutes / 60), minutes: padded(minutes % 60)))
    }

    static func thousands(_ n: UInt64) -> String {
        let digits = String(n)
        return digits.enumerated().map { at, digit in
            (at > 0 && (digits.count - at).isMultiple(of: 3) ? "," : "") + String(digit)
        }.joined()
    }
}
