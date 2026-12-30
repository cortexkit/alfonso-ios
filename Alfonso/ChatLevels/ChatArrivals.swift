import Foundation
import SubcFed

/// One thing that reached the Alfonso, as the desktop's chat says it
/// (`src/chat/live.rs`, `arrived` and `recorded`): who it is from, what it is
/// about, its words, when, and how it stands. Things that came together
/// stand in one box under a line that says how they came
/// (`ChatFoldApplier.arrivalBox`).
struct ChatArrival: Equatable, Sendable {
    /// What an arrival is, where it isn't another Alfonso's message.
    enum Mark: Equatable, Sendable {
        case message, rooms, worker, workerAsks, sidekick, approval, flow, ask, command, mail, notice

        var name: String {
            switch self {
            case .message: String(localized: .ChatLevels.arrivalMessage)
            case .rooms: String(localized: .ChatLevels.menuRooms)
            case .worker: String(localized: .ChatLevels.arrivalWorkDelivered)
            case .workerAsks: String(localized: .ChatLevels.arrivalWorkerAsks)
            case .sidekick: String(localized: .ChatLevels.workSidekick)
            case .approval: String(localized: .ChatLevels.arrivalApproval)
            case .flow: String(localized: .ChatLevels.arrivalFlow)
            case .ask: String(localized: .ChatLevels.arrivalYourAsk)
            case .command: String(localized: .ChatLevels.arrivalCommand)
            case .mail: String(localized: .ChatLevels.arrivalNewMail)
            case .notice: String(localized: .ChatLevels.arrivalNotice)
            }
        }

        /// The SF Symbol nearest the desktop's Lucide sign for it.
        var symbol: String {
            switch self {
            case .message: "bubble.left"
            case .rooms: "number"
            case .worker: "shippingbox"
            case .workerAsks: "questionmark.bubble"
            case .sidekick: "text.magnifyingglass"
            case .approval: "checkmark.shield"
            case .flow: "point.3.connected.trianglepath.dotted"
            case .ask: "clock"
            case .command: "terminal"
            case .mail: "envelope"
            case .notice: "bell"
            }
        }

        /// A sentence about the work goes over the words, where only a short
        /// name fits beside the mark.
        var titled: Bool { self == .worker || self == .workerAsks || self == .sidekick }
    }

    enum Party: Equatable, Sendable {
        case alfonso(name: String, id: String?)
        case mark(Mark, label: String? = nil)

        var name: String {
            switch self {
            case .alfonso(let name, _): name
            case .mark(let mark, let label): label ?? mark.name
            }
        }
    }

    /// A few words at an arrival's end: how a command ended.
    struct Note: Equatable, Sendable {
        enum Tone: Equatable, Sendable { case muted, success, danger }
        let text: String
        let tone: Tone
    }

    /// What a tap on the arrival opens.
    enum Opens: Equatable, Sendable {
        case peer(ReceivedPeerMessage)
        case room(RoomRoute)
        case workItem(String)
        case notice(NoticeCardSource)
        case ask(String)
    }

    let id: String
    var from: Party
    var to: Party? = nil
    /// What it is about: a room's title, a worker's title, a command's state.
    var subject: String? = nil
    /// The words set heavier before its words: who wrote a room's post, or
    /// how many posts there are.
    var lead: String? = nil
    var text: String
    var time: String
    var urgent = false
    var ended: Note? = nil
    var opens: Opens? = nil

    /// The work's title over the words, where the mark is one that has one.
    var title: String? {
        if case .mark(let mark, _) = from, mark.titled { return subject }
        return nil
    }

    /// The room a room post's arrival is in, for its title.
    var roomID: String? {
        if case .room(let route)? = opens { return route.roomID }
        return nil
    }
}

extension AlfonChatEntry {
    /// The rooms a row names by id, whose titles the chat fills in when the
    /// room list has them: a wake card's rooms, or a room post's arrival.
    var wakeRoomIDs: [String] {
        switch self {
        case .turn(let message): message.wakeRoomIDs
        case .fold(let line): line.arrival?.roomID.map { [$0] } ?? []
        default: []
        }
    }

    /// The rooms it names that it has no title for yet.
    var missingWakeRoomIDs: Set<String> {
        switch self {
        case .turn(let message): Set(message.wakeRoomIDs.filter { message.wakeRoomTitles[$0] == nil })
        case .fold(let line): line.arrival?.subject == nil ? Set(wakeRoomIDs) : []
        default: []
        }
    }

    /// The row with the rooms' titles it didn't have. A room post's arrival
    /// shows the title as what it is about, on its one small line, so the
    /// row keeps its height.
    func withWakeRoomTitles(_ titles: [String: String]) -> AlfonChatEntry {
        switch self {
        case .turn(var message):
            message.wakeRoomTitles.merge(titles) { known, _ in known }
            return .turn(message)
        case .fold(var line):
            guard var arrival = line.arrival, arrival.subject == nil, let room = arrival.roomID,
                  let title = titles[room] else { return self }
            arrival.subject = title
            line.arrival = arrival
            return .fold(line)
        default:
            return self
        }
    }
}

extension ChatArrival {

    /// When something arrived, as the chat's rows say it: the time today,
    /// with the day before that.
    static func clock(_ ms: Int64, now: Date = Date(), locale: Locale = .current) -> String {
        let values = SentenceValues(now: now, locale: locale)
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        if isToday(ms, now: now) {
            return values.time(date)
        }
        return values.dayAndTime(date, year: .never)
    }

    private static func isToday(_ ms: Int64, now: Date = Date()) -> Bool {
        Calendar.current.isDate(Date(timeIntervalSince1970: Double(ms) / 1000), inSameDayAs: now)
    }

    /// The line over arrivals that came together: how they came, and how
    /// many. `woken` is a wake; `withResult` came with a call's result.
    static func caption(woken: Bool, withResult: Bool, at ms: Int64?, count: Int) -> String {
        let how = switch (woken, withResult) {
        case (true, _): wokenWords(at: ms)
        case (_, true): arrivedWithResultWords(at: ms)
        default: arrivedWords(at: ms)
        }
        return "\(String(localized: how)) \u{b7} \(String(localized: .ChatLevels.arrivalItems(count: count)))"
    }

    // Without a time these say only how things came. The time of another day starts with its date.
    private static func wokenWords(at ms: Int64?) -> LocalizedStringResource {
        guard let ms else { return .ChatLevels.arrivalWoken }
        return isToday(ms) ? .ChatLevels.arrivalWokenAt(time: clock(ms)) : .ChatLevels.arrivalWokenOn(day: clock(ms))
    }

    private static func arrivedWords(at ms: Int64?) -> LocalizedStringResource {
        guard let ms else { return .ChatLevels.arrivalArrived }
        return isToday(ms) ? .ChatLevels.arrivalArrivedAt(time: clock(ms)) : .ChatLevels.arrivalArrivedOn(day: clock(ms))
    }

    private static func arrivedWithResultWords(at ms: Int64?) -> LocalizedStringResource {
        guard let ms else { return .ChatLevels.arrivalWithResult }
        return isToday(ms) ? .ChatLevels.arrivalWithResultAt(time: clock(ms)) : .ChatLevels.arrivalWithResultOn(day: clock(ms))
    }

    /// Keep the entire opening. An arrow and a colon can be part of the
    /// message itself, including a field name in a JSON example.
    static func preview(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// An item of a wake record. Nil for the answer to an ask: the ask's
    /// card shows it.
    static func arrived(_ item: SessionWakeRecord.Item, id: String, addressee: String) -> ChatArrival? {
        guard item.kind != "ask_answer" else { return nil }
        func string(_ key: String) -> String? {
            if case .string(let value)? = item.refs[key], !value.isEmpty { return value }
            return nil
        }
        func integer(_ key: String) -> Int64? {
            if case .integer(let value)? = item.refs[key] { return Int64(clamping: value) }
            return nil
        }
        // The name at delivery takes precedence over a later rename. The
        // subject is display text only; destinations still use the typed ids.
        let subject = string("subject").flatMap { text -> String? in
            let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return line.isEmpty ? nil : line
        }
        var row = ChatArrival(id: id, from: .mark(.notice),
                              text: item.excerpt.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                              time: clock(item.at))
        switch item.kind {
        case "peer_message":
            let from = item.from.map { $0.displayName ?? $0.id } ?? String(localized: .ChatLevels.arrivalUnknownSender)
            row.from = .alfonso(name: from, id: item.from?.id)
            row.to = item.to.map { .alfonso(name: $0.displayName ?? $0.id, id: $0.id) } ?? .alfonso(name: addressee, id: nil)
            row.text = preview(item.excerpt)
            row.opens = item.receivedMessage.map(Opens.peer)
        case "room_post":
            let posts = max(1, (integer("last_seq") ?? 1) - (integer("first_seq") ?? 1) + 1)
            // The excerpt starts with who wrote the newest post.
            var who: String?
            var said = row.text
            if let colon = row.text.range(of: ": ") {
                let name = row.text[..<colon.lowerBound]
                if !name.isEmpty, name.allSatisfy({ ($0.isASCII && ($0.isUppercase || $0.isNumber)) || $0 == "-" }) {
                    who = String(name)
                    said = String(row.text[colon.upperBound...])
                }
            }
            row.from = .mark(.rooms)
            row.subject = subject
            row.lead = posts > 1
                ? String(localized: .ChatLevels.arrivalPosts(number: String(posts), count: Int(clamping: posts))) : who
            row.text = preview(said)
            if let room = string("room") {
                row.opens = .room(RoomRoute(roomID: room, postSeq: integer("first_seq").map { UInt64(max(1, $0)) }))
            }
        case "worker_question":
            row.from = .mark(.workerAsks)
            row.subject = subject
            row.opens = string("ask").map(Opens.ask)
        case "work_result":
            row.from = .mark(.worker)
            row.subject = subject
            // Older records have only "<title> — finished". Avoid repeating
            // the title, but never drop different words from the excerpt.
            if let dash = row.text.range(of: " \u{2014} ", options: .backwards) {
                let how = row.text[dash.upperBound...]
                let title = String(row.text[..<dash.lowerBound])
                if !how.isEmpty, !how.contains(" "), subject == nil || subject == title {
                    row.subject = title
                    row.text = how.prefix(1).uppercased() + how.dropFirst()
                }
            }
            if let id = string("item"), WorkItemReference.matches(id) { row.opens = .workItem(id) }
        case "sidekick_answer":
            row.from = .mark(.sidekick)
            row.subject = subject
            if row.text.hasPrefix("[SIDEKICK ANSWER]") {
                row.text = String(row.text.dropFirst(17).drop { $0 == " " || $0 == ":" })
            }
        case "approval_card":
            row.from = .mark(.approval)
        case "notice" where item.mail != nil:
            row.from = .mark(.mail)
            row.text = item.mail?.words ?? ""
        case "notice":
            row.subject = subject
            if string("family") == "flow_digest" {
                row.from = .mark(.flow)
                // A flow's digest starts with the flow's name.
                if let colon = row.text.range(of: ": ") {
                    let flow = row.text[..<colon.lowerBound].components(separatedBy: " v").first ?? ""
                    if !flow.isEmpty, subject == nil || subject == flow,
                       flow.allSatisfy({ ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }) {
                        row.subject = flow
                        row.text = String(row.text[colon.upperBound...])
                    }
                }
            } else {
                // Some notices are titled "Notice", which the mark says already.
                // Computers write that title in English whatever the phone's language is.
                row.subject = [subject, string("title")].compactMap(\.self).first { $0 != "Notice" }
            }
        default:
            break
        }
        return row
    }

    /// A module's notice with a record of its own. A command left in the
    /// background has its own card: how it stands, what it was for, how
    /// long it took, and its exit code. Any other record is its module's
    /// notice, named for the module, with its own first line.
    static func recorded(_ source: NoticeCardSource, delivered: String?, at ms: Int64?, id: String) -> ChatArrival {
        let record = source.record
        let time = ms.map { clock($0) } ?? ""
        guard let command = ChatRowWords.command(record, inTranscript: true) else {
            var text = ChatRowWords.plainLine(ChatRowWords.ride(delivered ?? "").whole)
            if text.isEmpty, case .string(let words)? = record.data["text"] { text = ChatRowWords.plainLine(words) }
            return ChatArrival(id: id, from: .mark(.notice), subject: ModuleNames.name(for: record.sender),
                               text: text, time: time, opens: .notice(source))
        }
        let words = record.data
        func string(_ key: String) -> String? {
            if case .string(let value)? = words[key], !value.isEmpty { return value }
            return nil
        }
        func integer(_ key: String) -> Int64? {
            if case .integer(let value)? = words[key] { return Int64(clamping: value) }
            return nil
        }
        let matched = string("watch_reason") == "pattern_match"
        let running = record.view.contains("still_running") || string("kind") == "still_running"
            || string("status") == "running"
        let took = (integer("duration_ms") ?? integer("elapsed_ms")).map { ms in
            running ? String(localized: .ChatLevels.arrivalSoFar(time: ChatFold.lasted(ms))) : ChatFold.lasted(ms)
        }
        let printed = matched ? string("watch_match").map { String(localized: .ChatLevels.arrivalPrinted(text: $0)) } : nil
        let about = command.description ?? ChatRowWords.plainLine(command.command)
        let said = [about, took, printed].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{b7} ")
        let ended = integer("exit_code").map { code in
            Note(text: String(localized: .ChatLevels.shellsExit(code: String(code))), tone: code == 0 ? .success : .danger)
        }
        return ChatArrival(id: id, from: .mark(.command),
                           subject: matched ? String(localized: .ChatLevels.commandWatchMatched) : running ? String(localized: .ChatLevels.commandStillRunning) : String(localized: .ChatLevels.commandEnded),
                           text: said, time: time, ended: ended, opens: .notice(source))
    }
}
