import CoreGraphics
import Foundation
import Observation
import UIKit

/// A precomposed line in the transcript. A new value is measured and installed
/// as a new cell even when its logical identity stays the same for anchoring.
struct ChatFoldLine: Equatable, Sendable {
    /// `boxTop` and `boxEnd` open and close the box a block of work stands
    /// in (`TranscriptWorkBox`); the calls, thinking and `ride` lines between
    /// them are the box's rows. A `ride` is a notice that came with the
    /// result of the call above it.
    /// The raw value names a line in its accessibility identifier. Writing
    /// the case itself into a string reflects on the enum at run time, which
    /// cost 4 ms the first time a process drew such a line.
    enum Style: String, Equatable, Sendable {
        case stretch, call, ask, reasoning, commentary, arrival, caption, now, ride, boxTop, boxEnd
    }

    struct Facts: Equatable, Sendable {
        var messageID: String?
        let showsTime: Bool
        let duration: String?
        /// When a call that still runs began, in Unix milliseconds. Its row
        /// counts from there by itself.
        var began: Int64? = nil
        let showsTokens: Bool
        let showsSeal: Bool
    }

    /// How a call ended, at the end of its one line, as the desktop says it.
    enum Trailing: Equatable, Sendable {
        /// A few words: a count ("3 outputs"), or "Failed" in the danger
        /// colour.
        case note(String, failed: Bool)
        /// Still running: a spinner.
        case running
    }

    let id: String
    let style: Style
    var title: String
    var details: [String] = []
    /// A call's quieter second part after its title: a file's folder.
    var subtitle = ""
    var trailing: Trailing? = nil
    /// A call that failed: its icon is in the danger colour.
    var failed = false
    /// What came with a call's result, where the level keeps it to a sign on
    /// the call's row: each as "Sender: first line", for VoiceOver.
    var rides: [String] = []
    /// What a call's row says under its line, up to three lines: a room
    /// post's words.
    var body: String? = nil
    /// A command's last lines of output, in a box under its row, where the
    /// level shows commands in full.
    var preview: [String]? = nil
    /// The whole text a `ride` line opens, when it has no record to open.
    var whole: String? = nil
    var symbol: String? = nil
    var call: AgentToolCall? = nil
    var notice: NoticeCardSource? = nil
    var askID: String? = nil
    var expanded: Bool? = nil
    var time: Int64? = nil
    var separator = false
    var monospaced = false
    /// The title is a file's name: cut in its middle, keeping its end.
    var cutsMiddle = false
    /// The row stands in a work box, between its `boxTop` and `boxEnd` rows.
    var boxed = false
    /// The stored part a piece of thinking is (with `facts.messageID`), for
    /// whether Magic Context dropped it.
    var partKey: String? = nil
    /// What an `arrival` row stands for.
    var arrival: ChatArrival? = nil
    /// An arrival kept to one line, where the level keeps arrivals short.
    var short = false
    var facts: Facts? = nil
    var output: String? = nil
    /// At most this many lines of the title, cut with an ellipsis; 0 for all.
    var titleLines = 0
    /// At most this many lines of the details, cut with an ellipsis; 0 for all.
    var detailLines = 0
    /// The title's words are still coming, so the row keeps what it has laid
    /// out from one word to the next (`LiveThinkingWords`).
    var growing = false

    /// A call can get its message's name before any of its visible facts change.
    func changesOnlyItsMessage(from previous: Self) -> Bool {
        guard style == .call,
              facts?.messageID != previous.facts?.messageID else { return false }
        var previous = previous
        previous.facts?.messageID = facts?.messageID
        return self == previous
    }
}

enum ChatFoldApplier {
    struct Piece: Equatable, Sendable {
        let item: ChatFold.Item
        var entry: AlfonChatEntry? = nil
    }

    struct Inputs: Sendable {
        var table: ChatLevelsTable?
        var values: ChatLevelsTable.Values?
        var records: [String: String] = [:]
        var searchStarts: [String: String] = [:]
        var completions: [String: String] = [:]
        /// What the Fonso called the commands it left running, by their task's id.
        var commands: [String: String] = [:]
        /// What the shared library words calls from (`ChatCallWording`).
        var wording = ChatCallWording()
        var chosen: [String: Bool] = [:]
        var live = false
        /// The Fonso writes or thinks, so the working line doesn't name its
        /// last call.
        var isWriting = false
        /// The call that runs, or that ran last in this turn. Where a level
        /// leaves out the work, the chat's list has no entry for it.
        var running: ChatFold.Call? = nil
        /// A send's thinking cloud still waits for the reply's first words.
        /// The working line then keeps its room but says nothing, so the cloud
        /// and the line never show together; it speaks once the cloud folds.
        var waitsForFirstWords = false
        var agentName = ""
        /// The chat's own Alfonso, for its creature on the messages it sends.
        var agentID: String? = nil
        /// The fleet's names by agent id, for the Alfonsos its messages name.
        var agentNames: [String: String] = [:]
        /// What came from outside, to find whose message a reply answers.
        var arrivals: [AgentTranscriptMessage] = []
    }

    /// Without a recorded recipient, use the written address, the message being
    /// answered, or the opening name. An opening name alone never directs a tap.
    static func recipient(of args: [String: Any], input: Inputs) -> ChatArrival.Party {
        func string(_ key: String) -> String? { (args[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        if let name = string("agent") { return .alfonso(name: name, id: nil) }
        if let id = string("agent_id") { return .alfonso(name: input.agentNames[id] ?? id, id: id) }
        if let pmid = string("reply_to_pmid"), let sender = replySender(pmid, in: input) {
            return .alfonso(name: input.agentNames[sender.id] ?? sender.displayName ?? sender.id, id: sender.id)
        }
        if let name = openingName(string("message") ?? "") { return .alfonso(name: name, id: nil) }
        if args["external"] != nil { return .alfonso(name: String(localized: .ChatLevels.senderAnotherSession), id: nil) }
        return .alfonso(name: String(localized: .ChatLevels.arrivalUnknownSender), id: nil)
    }

    /// The sender of the peer message with this id, when this chat holds it.
    private static func replySender(_ pmid: String, in input: Inputs) -> SessionWakeRecord.Agent? {
        PeerSendRecipient.sender(ofPeerMessage: pmid, in: input.arrivals)
    }

    /// The recipient the fleet's opening names: the capitals, digits and
    /// hyphens after " → " on the first line, a leading @ dropped.
    static func openingName(_ text: String) -> String? {
        let first = text.prefix { $0 != "\n" }
        guard let arrow = first.range(of: " \u{2192} ") else { return nil }
        var rest = first[arrow.upperBound...]
        if rest.first == "@" { rest = rest.dropFirst() }
        let name = rest.prefix { $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "-") }
        return name.isEmpty ? nil : String(name)
    }

    /// An ask whose answer stands further down is one line that says so.
    static func answeredAsk(_ id: String, asked turn: AgentTranscriptMessage, by call: AgentToolCall,
                            question: TranscriptAskQuestion, rowID: String) -> AlfonChatEntry {
        let words = ChatRowWords.askStub(question: question.text, answeredFurtherDown: true)
        return .fold(.init(id: rowID, style: .ask, title: words.title, details: words.note.map { [$0] } ?? [],
                           symbol: "arrow.right", call: call, askID: id, time: turn.createdAtMs))
    }
}

extension ChatFoldApplier {
    /// The entry each item of the fold stands for: the stable part's, with
    /// the tail's in front of them. A long chat's stable part holds an entry
    /// for nearly every message, and copying it to add the tail's few on
    /// every build cost more than the rest of the build. A tail piece without
    /// an entry hides a stable entry of the same id, as setting nil in the
    /// copy did.
    struct NativeEntries {
        let stable: [String: AlfonChatEntry]
        let tail: [String: AlfonChatEntry?]

        subscript(id: String) -> AlfonChatEntry? {
            if let entry = tail[id] { return entry }
            return stable[id]
        }
    }

    static func entries(for row: ChatFold.Row, native: NativeEntries,
                        appearance: ChatFold.Appearance, input: Inputs) -> [AlfonChatEntry] {
        // A block of work stands in one box. A line parts two calls that
        // follow each other, where the level draws lines; thinking between
        // them stands without one, as on the desktop. What came with a
        // call's result that has a record of its own is an arrival: it
        // closes the box, and the calls after it open another.
        func block(_ block: ChatFold.Block) -> [AlfonChatEntry] {
            var rows: [AlfonChatEntry] = []
            var boxed: [AlfonChatEntry] = []
            var afterCall = false
            func close() {
                guard !boxed.isEmpty else { return }
                let id = rows.isEmpty ? block.id : "\(block.id):\(rows.count)"
                rows += [box(.boxTop, id)] + boxed + [box(.boxEnd, id)]
                boxed = []
            }
            for row in block.entries {
                let call = if case .call = row.item { true } else { false }
                let made = entries(for: row, native: native, appearance: appearance, input: input,
                                   separator: appearance.lines && afterCall && call)
                afterCall = call
                boxed += made.prefix { !Self.standsApart($0) }.map { entry in
                    guard case .fold(var line) = entry else { return entry }
                    line.boxed = true
                    return .fold(line)
                }
                let apart = made.drop { !Self.standsApart($0) }
                if !apart.isEmpty {
                    close()
                    rows += apart
                    afterCall = false
                }
            }
            close()
            return rows
        }
        switch row {
        case .item(let row):
            return entries(for: row, native: native, appearance: appearance, input: input)
        case .block(let calls):
            return block(calls)
        case .stretch(let stretch):
            var rows: [AlfonChatEntry] = []
            if stretch.how != .full {
                rows.append(.fold(.init(id: stretch.id, style: .stretch, title: ChatRowWords.stretchLine(stretch.summary),
                    expanded: stretch.how == .open, time: stretch.parts.lazy.compactMap(firstTime).first)))
            }
            if stretch.how != .line {
                for part in stretch.parts {
                    switch part {
                    case .block(let calls): rows += block(calls)
                    case .item(let item): rows += entries(for: item, native: native, appearance: appearance, input: input)
                    }
                }
            }
            return rows
        case .now(let now):
            guard !input.waitsForFirstWords else { return [nowLine("")] }
            switch now {
            case .working: return [nowLine(workingWords)]
            case .doing(let words): return [nowLine(words)]
            }
        }
    }

    private static func elapsedTime(for call: AgentToolCall) -> Int64? {
        guard let start = call.startedAtMs, let end = call.finishedAtMs else { return nil }
        let (difference, overflow) = end.subtractingReportingOverflow(start)
        return overflow ? nil : max(0, difference)
    }

    private static func facts(for call: ChatFold.Call, appearance: ChatFold.Appearance,
                              duration: Int64? = nil) -> ChatFoldLine.Facts? {
        guard appearance.time || appearance.tokens || appearance.seal else { return nil }
        let elapsed = appearance.time ? (duration ?? elapsedTime(for: call.source)) : nil
        // A call that still runs without a part key has no facts to look up yet.
        let contextMessageID = call.source.partKey == nil && call.source.phase == .running ? nil : call.messageID
        let runs = appearance.time && call.source.phase == .running && call.source.finishedAtMs == nil
        return .init(messageID: contextMessageID, showsTime: appearance.time,
                     duration: elapsed.map { ChatFold.lasted(max(0, $0)) },
                     began: runs && elapsed == nil ? call.source.startedAtMs : nil,
                     showsTokens: appearance.tokens, showsSeal: appearance.seal)
    }

    private static func firstTime(_ part: ChatFold.Part) -> Int64? {
        switch part {
        case .block(let block): block.entries.lazy.compactMap { firstTime($0.item) }.first
        case .item(let row): firstTime(row.item)
        }
    }

    private static func firstTime(_ item: ChatFold.Item) -> Int64? {
        switch item {
        case .call(let call), .sent(let call): call.source.startedAtMs
        case .message(_, _, let message): message.createdAtMs
        case .arrivals(_, let arrivals): arrivals.first?.message.createdAtMs
        default: nil
        }
    }

    private static func entries(for row: ChatFold.ItemRow, native: NativeEntries,
                                appearance: ChatFold.Appearance, input: Inputs,
                                separator: Bool = false) -> [AlfonChatEntry] {
        switch row.item {
        case .message(_, let kind, _):
            guard let entry = native[row.id] else { return [] }
            guard appearance.bubbles, kind == .said || kind == .reply else { return [entry] }
            switch entry {
            case .turn(var turn):
                turn.drawsReplyBubble = !turn.text.isEmpty
                return [.turn(turn)]
            case .message(var turn, let part):
                turn.drawsReplyBubble = !part.text.isEmpty
                return [.message(turn, part)]
            default: return [entry]
            }
        case .reasoning(_, let text, let part):
            var line = reasoningLine(id: row.id, text: text, short: row.short, whole: input.chosen[row.id] == true,
                                     separator: separator)
            // Where the level shows what Magic Context marks (the seal, or
            // what results cost), every piece of thinking keeps the column
            // for that mark, the piece still being written too. Its words then
            // wrap the same way while it is written, when it is stored and
            // when a mark arrives. Only a stored part can be read for a mark.
            if appearance.seal || appearance.tokens {
                line.partKey = part?.partKey
                line.facts = .init(messageID: part?.messageID, showsTime: false, duration: nil,
                                   showsTokens: appearance.tokens, showsSeal: appearance.seal)
            }
            return [.fold(line)]
        case .commentary(_, let text):
            // Commentary is the Alfonso's own words, so it keeps the type and
            // the ink of its answers, never reading as its thinking: whole, as
            // an answer is drawn, or one plain line where the level keeps it
            // short.
            if !row.short, case .turn(var words)? = native[row.id] {
                words.text = text
                words.drawsReplyBubble = false
                return [.turn(words)]
            }
            return [.fold(commentaryLine(id: row.id, text: text, short: row.short))]
        case .sent(let call):
            // A message to another Alfonso is an arrival the other way: both
            // creatures, and its words, as the desktop draws it.
            let args = ChatToolKinds.input(for: call.source)
            let at = call.source.startedAtMs ?? firstTime(row.item)
            // Until its input is known, the call stays a plain row rather
            // than a card that names nobody.
            guard args["message"] != nil else {
                return entries(for: .init(item: .call(call), short: row.short, notices: row.notices), native: native,
                               appearance: appearance, input: input, separator: separator)
            }
            let recorded = PeerSendRecipient.recorded(for: call.source, in: input.records) { input.agentNames[$0] }
            let destination = recorded.map { ChatArrival.Party.alfonso(name: $0.name, id: $0.agentID) }
                ?? recipient(of: args, input: input)
            let sent = ChatArrival(id: row.id, from: .alfonso(name: input.agentName, id: input.agentID),
                                   to: destination,
                                   text: ChatArrival.preview(args["message"] as? String ?? ""),
                                   time: at.map { ChatArrival.clock($0) } ?? "")
            return arrivalBox([sent], id: row.id, short: row.short, caption: nil).map { entry in
                guard case .fold(var line) = entry, line.style == .arrival else { return entry }
                // A tap opens the conversation with the recipient, or the
                // call's page when the phone can't tell who that is.
                line.call = call.source
                return .fold(line)
            }
        case .call(let call):
            let tool = call.source
            let arguments = ChatToolKinds.input(for: tool)
            let words = ChatToolKinds.rowText(tool: tool.name, input: arguments)
            let search = ResumedSearch(call: tool, input: arguments, records: input.records, starts: input.searchStarts)
            var duration = elapsedTime(for: tool)
            if tool.name == "bash", let key = tool.callKey {
                let completion = input.completions[key].flatMap(ToolCallJSON.decode) as? [String: Any]
                let record = input.records[key].flatMap(ToolCallJSON.decode) as? [String: Any]
                if (completion?["exitCode"] ?? record?["exitCode"]) is Int64 {
                    duration = (completion?["durationMs"] ?? record?["durationMs"]) as? Int64 ?? duration
                }
            }
            var line = ChatFoldLine(id: row.id, style: .call, title: search?.title ?? words.title, symbol: words.symbol, call: tool,
                time: firstTime(row.item), separator: separator, monospaced: words.monospaced,
                facts: facts(for: call, appearance: appearance, duration: duration))
            line.subtitle = ChatToolKinds.backgroundTask(tool: tool.name, input: arguments).flatMap { input.commands[$0] } ?? words.subtitle
            line.cutsMiddle = words.cutsMiddle
            // A call failed by its own error state, as the desktop reads it: a
            // command's exit code says nothing of failing (grep finds nothing
            // with code 1).
            line.failed = tool.hasFailed
            line.trailing = Self.trailing(for: tool, failed: line.failed, note: words.note)
            line.body = words.body.flatMap { $0.isEmpty ? nil : $0 }
            if !row.short, tool.name == "bash", let output = tool.output {
                let lines = ChatRowWords.plainLines(output).split(separator: "\n").suffix(3).map(String.init)
                if !lines.isEmpty { line.preview = lines }
            }
            var rides: [AlfonChatEntry] = []
            var arrivals: [ChatArrival] = []
            let at = tool.finishedAtMs ?? tool.startedAtMs
            for notice in row.notices {
                let source = notice.notice.source
                let ride = ChatRowWords.ride(source.text)
                // What has a record of its own is an arrival, in a box after
                // the call's.
                if let card = source.cardSource ?? source.noticeRecord.map(NoticeCardSource.init(record:)) {
                    arrivals.append(ChatArrival.recorded(card, delivered: source.text, at: at, id: notice.id))
                } else if let wake = source.wake, !wake.items.isEmpty {
                    arrivals += wake.items.enumerated().compactMap { index, item in
                        ChatArrival.arrived(item, id: "\(notice.id):\(index)", addressee: input.agentName)
                    }
                } else if notice.short {
                    line.rides.append("\(source.senderName): \(ride.line)")
                } else {
                    rides.append(.fold(.init(id: notice.id, style: .ride, title: source.senderName,
                        details: [ride.line], whole: ride.whole, symbol: "info.circle", notice: source.cardSource)))
                }
            }
            let short = input.values?.kinds[ChatToolKinds.NonTool.arrivals.rawValue]?.short == true
            return [.fold(line)] + rides + arrivalBox(arrivals, id: "\(row.id):rode", short: short,
                                                       caption: (woken: false, withResult: true, at: at))
        case .arrivals(_, let arrivals):
            return arrivals.enumerated().flatMap { index, arrival in
                arrivalRows(arrival.message, short: row.short, id: "\(row.id):arrival:\(index)", agent: input.agentName)
            }
        }
    }

    /// The rows that open and close a block's box.
    private static func box(_ style: ChatFoldLine.Style, _ id: String) -> AlfonChatEntry {
        .fold(.init(id: "\(id):\(style == .boxTop ? "top" : "end")", style: style, title: ""))
    }

    /// Whether a row a call made stands outside its block's box: the
    /// arrivals that came with its result stand in a box of their own, and
    /// rows from that box's top on are apart.
    private static func standsApart(_ entry: AlfonChatEntry) -> Bool {
        if case .fold(let line) = entry { line.style == .boxTop } else { false }
    }

    /// Arrivals that came together, in one box under a line that says how
    /// they came, as the desktop draws them (`src/chat/draw.rs`,
    /// `arrivals_block`). Kept short, each is one line, and a box of one
    /// needs no line over it.
    static func arrivalBox(_ arrivals: [ChatArrival], id: String, short: Bool,
                           caption: (woken: Bool, withResult: Bool, at: Int64?)?) -> [AlfonChatEntry] {
        guard !arrivals.isEmpty else { return [] }
        var rows = [box(.boxTop, id)]
        if let caption, !(short && arrivals.count == 1) {
            var line = ChatFoldLine(id: id + ":caption", style: .caption,
                title: ChatArrival.caption(woken: caption.woken, withResult: caption.withResult, at: caption.at,
                                           count: arrivals.count),
                symbol: caption.woken ? "waveform.path.ecg" : "arrow.turn.down.right")
            line.short = short
            line.boxed = true
            rows.append(.fold(line))
        }
        for (index, arrival) in arrivals.enumerated() {
            var line = ChatFoldLine(id: arrival.id, style: .arrival, title: arrival.text,
                                    separator: !short && index > 0, titleLines: short ? 1 : 2)
            line.arrival = arrival
            line.short = short
            line.boxed = true
            // A row alone carries the sign of how it came, with no line over it.
            if let caption, short, arrivals.count == 1 {
                line.symbol = caption.woken ? "waveform.path.ecg" : "arrow.turn.down.right"
            }
            rows.append(.fold(line))
        }
        rows.append(box(.boxEnd, id))
        return rows
    }

    /// How a call ended, at its row's end, in the desktop's order: still
    /// running, then why it ended without an answer, then failed, then the
    /// tool's own note ("lines 3–9", "2 changes").
    private static func trailing(for call: AgentToolCall, failed: Bool,
                                 note: ChatToolKinds.RowText.Note?) -> ChatFoldLine.Trailing? {
        if call.phase == .running { return .running }
        if let why = call.unanswered, !why.isEmpty {
            let words = why.replacingOccurrences(of: "_", with: " ")
            return .note(words.prefix(1).uppercased() + words.dropFirst(), failed: false)
        }
        if failed { return .note(String(localized: .ChatLevels.callFailed), failed: true) }
        if case .muted(let words) = note { return .note(words, failed: false) }
        return nil
    }

    /// The line at the chat's end that says the Alfonso works, at a level that
    /// shows each step; empty when it doesn't work. One line, so it keeps one
    /// height whatever it says.
    static func nowLine(_ text: String) -> AlfonChatEntry {
        .fold(.init(id: "now", style: .now, title: text, titleLines: 1))
    }

    static let workingWords = String(localized: .ChatLevels.standingWorking)

    /// A piece of thinking: its words beside the brain, quieter than the calls
    /// around it, as the desktop draws it. Kept short, it is its first three
    /// lines without Markdown marks or empty lines, and a press shows it
    /// whole (`whole`, kept as the row's choice); a second press folds it
    /// again.
    static func reasoningLine(id: String, text: String, short: Bool, whole: Bool,
                              separator: Bool = false) -> ChatFoldLine {
        let folded = short && !whole
        return .init(id: id, style: .reasoning, title: folded ? ChatRowWords.plainLines(text) : ChatRowWords.closingTitle(text), symbol: "brain",
                     expanded: short ? whole : nil, separator: separator, titleLines: folded ? 3 : 0)
    }

    /// Words that came between calls. Kept short, they are their first line,
    /// cut to fit one line.
    static func commentaryLine(id: String, text: String, short: Bool) -> ChatFoldLine {
        .init(id: id, style: .commentary, title: short ? ChatRowWords.plainLine(text) : text,
              titleLines: short ? 1 : 0)
    }

    /// A message that reached the Alfonso in the person's place, as the
    /// arrivals it holds in one box: what woke it, each item of its wake
    /// record; a module's notice with a record of its own; or else the
    /// message's own first line. An ask's answer shows in its ask's card,
    /// not here.
    /// The names an inbox notice's parts go by, from the headings of its text.
    private static let inboxParts = [
        "Room posts": String(localized: .ChatLevels.menuRooms), "Peer messages": String(localized: .ChatLevels.arrivalMessages),
        "Worker completions": String(localized: .ChatLevels.arrivalWorker),
        "Worker questions": String(localized: .ChatLevels.arrivalWorkerAsks),
        "Sidekick answers": String(localized: .ChatLevels.workSidekick), "Flow digests": String(localized: .ChatLevels.arrivalReminder),
    ]

    /// What an Alfonso was told with no record of it, read from the notice's
    /// own words as the desktop reads them: a notice line under who sent it,
    /// with the whole text on a tap. An inbox notice gives one line to each
    /// of its parts. The `<system-reminder>` wrapper the notice arrives in is
    /// stripped, never read for parts.
    private static func noticeLines(_ message: AgentTranscriptMessage, id: String) -> [AlfonChatEntry] {
        let ride = ChatRowWords.ride(message.text)
        func line(_ id: String, from: String, _ words: (line: String, whole: String)) -> AlfonChatEntry? {
            guard !words.line.isEmpty else { return nil }
            return .fold(.init(id: id, style: .ride, title: from, details: [words.line], whole: words.whole,
                               symbol: "info.circle"))
        }
        guard ride.whole.hasPrefix("Inbox") else {
            let sender = message.notice.map { ModuleNames.name(for: $0.sender) } ?? String(localized: .ChatLevels.arrivalNotice)
            return [line(id, from: sender, ride)].compactMap { $0 }
        }
        return ride.whole.components(separatedBy: "\n## ").dropFirst().enumerated().compactMap { index, part in
            let (heading, content) = part.firstIndex(of: "\n").map { (String(part[..<$0]), String(part[part.index(after: $0)...])) }
                ?? (part, "")
            let name = heading.trimmingCharacters(in: .whitespaces)
            let words = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return line("\(id):\(index)", from: inboxParts[name] ?? name, (ChatRowWords.plainLine(words), words))
        }
    }

    private static func arrivalRows(_ message: AgentTranscriptMessage, short: Bool, id: String, agent: String) -> [AlfonChatEntry] {
        let resolution = message.wakeResolution
        let stamp = message.createdAtMs
        var arrivals: [ChatArrival] = []
        if let record = resolution?.record {
            arrivals = record.items.enumerated().compactMap { index, item in
                ChatArrival.arrived(item, id: "\(id):\(index)", addressee: agent)
            }
            if arrivals.isEmpty, resolution?.notice == nil { return [] }
        }
        if arrivals.isEmpty, let source = resolution?.notice {
            arrivals = [ChatArrival.recorded(source, delivered: message.text, at: stamp, id: id)]
        }
        if arrivals.isEmpty { return noticeLines(message, id: id) }
        let woken = resolution?.record != nil && message.notice?.deliveredAs != "steer"
        return arrivalBox(arrivals, id: id, short: short, caption: (woken: woken, withResult: false, at: stamp))
    }
}
