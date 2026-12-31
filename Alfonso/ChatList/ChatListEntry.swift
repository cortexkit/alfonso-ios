import Foundation
import SignedKit

/// One thing in a chat, as Chat Views serves it: a message, a passage, a
/// thought, a call. The list names it once, so nothing here looks at a
/// neighbour or compares words to find out what belongs together.
struct ChatListEntry: Equatable, Sendable, Identifiable {
    /// What it is. One this app doesn't know is drawn as a line that says so.
    enum Kind: String, Sendable {
        case person, handOff, voiceCall, askAnswer, arrival, say, passage, thinking, call, file, empty, unreadable, chat, other
        /// The Fonso's instructions, and a step that only ended its turn. A
        /// chat draws nothing for either.
        case instructions, closing

        /// What the Fonso writes or does, as against what reaches it.
        var isOfAReply: Bool {
            switch self {
            case .say, .passage, .thinking, .call: true
            default: false
            }
        }
    }

    /// How far it is. `settled` isn't written on the wire.
    enum State: String, Sendable {
        case settled, waiting, unknown, refused, writing, running, failed, unanswered, other
        /// The unfinished end of a reply that the person stopped. No model
        /// ever gets it, and it goes as soon as the chat goes on.
        case stopped
    }

    /// The row's identity. A repeated attempt at a reply can put another kind
    /// under the same name, and that is another row. The person's own message
    /// keeps the identity the outbox gave it before it was sent.
    let id: String
    /// The name Chat Views gave it.
    let name: String
    let kind: Kind
    var state: State
    /// Where it stands. Entries sort by it. It begins with a tilde while the
    /// computer hasn't stored the message, or the message it answers.
    let place: String
    let turn: String?
    /// Whether a passage speaks to the person.
    let isFinal: Bool
    /// What it shows, in the form rows are drawn from: a message with this
    /// one part and no other.
    var message: AgentTranscriptMessage
    /// What the computer recorded about a call. Its row takes some of its
    /// words from it.
    let callRecord: ToolCallRecord?
    /// A notice that came with the result of a call above it.
    var rode: SessionNotice?
    /// The name of that call.
    let rodeCall: String?
    /// What is known of a message of the person's that waits or was refused.
    let unplaced: [String: SendingRules.JSON]?
    /// The model that this step was asked of, as `provider/model`. Nil when nobody knows it, as while the step is still being written.
    let askedModel: String?

    init?(_ raw: [String: Any]) {
        guard let name = raw["id"] as? String, !name.isEmpty else { return nil }
        self.name = name
        kind = (raw["kind"] as? String).flatMap(Kind.init) ?? .other
        state = (raw["state"] as? String).map { State(rawValue: $0) ?? .other } ?? .settled
        place = raw["place"] as? String ?? ""
        turn = raw["turn"] as? String
        let content = raw["content"] as? [String: Any] ?? [:]
        isFinal = kind == .passage && content["final"] as? Bool == true
        isCut = (content["length"] as? NSNumber).map { $0.intValue > (content["text"] as? String ?? "").utf8.count } ?? false
        id = Self.id(of: kind, name: name)
        guard var message = AgentTranscriptDecoder.message(from: Self.row(raw, name: name, kind: kind, place: place, content: content))
        else { return nil }
        message.orderedReplyRowID = id
        message.handOff = kind == .handOff || kind == .voiceCall
        message.isStopped = state == .stopped
        if kind == .person { message.changedBy = (content["changedBy"] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty } }
        if kind == .arrival || kind == .askAnswer || message.handOff {
            message.wakeResolution = Self.records(content, kind: kind)
        }
        if kind == .call, !message.toolCalls.isEmpty {
            switch state {
            case .writing, .running: message.toolCalls[0].phase = .running
            case .unanswered: message.toolCalls[0].phase = .unanswered
            default: break
            }
            // A call can be read whole by its message's number, but only once
            // the computer has stored it.
            if raw["ordinal"] == nil { message.toolCalls[0].messageOrdinal = nil }
        }
        self.message = message
        callRecord = kind == .call ? ToolCallRecord(content) : nil
        rodeCall = content["rode"] as? String
        rode = rodeCall != nil ? SessionNotice(content.merging(content["notice"] as? [String: Any] ?? [:]) { own, _ in own }) : nil
        if let notice = rode, let record = notice.noticeRecord,
           SessionWakeRecord.noticeCardRejection(record.sender, rowSender: notice.sender, wake: notice.wake) != nil {
            rode?.noticeRecord = nil
        }
        let model = (content["step"] as? [String: Any])?["model"] as? [String: Any]
        // Another model that answered in place of the asked one has a note of its own.
        askedModel = message.modelFallback?.requested ?? (model?["model"] as? String).flatMap { name in
            (model?["provider"] as? String).map { ModelNames.id(model: name, provider: $0) }
        }
        unplaced = kind == .person && state != .settled
            ? (try? JSONSerialization.data(withJSONObject: content)).flatMap { try? JSONDecoder().decode([String: SendingRules.JSON].self, from: $0) } ?? [:]
            : nil
    }

    /// The id of the row that an entry of this name has.
    static func id(of kind: Kind, name: String) -> String {
        kind == .person ? AlfonChatEntry.sentID(name) : "e:\(kind.rawValue):\(name)"
    }

    /// What woke the Fonso, and the card of the module that says so.
    private static func records(_ content: [String: Any], kind: Kind) -> SessionWakeResolution {
        let record = NoticeRecord.read(content["noticeRecord"])
        if kind == .handOff || kind == .voiceCall {
            return SessionWakeResolution(record: nil, handOffWords: record?.handOffWords,
                                         call: record.flatMap(VoiceCallRecord.init), passedOn: content["passedOn"] as? [String])
        }
        let wake = SessionWakeRecord.read(content["wake"])
        let sender = (content["notice"] as? [String: Any])?["sender"] as? String ?? ""
        // A card stands for the wake only when its module may speak for it.
        let card = record.flatMap {
            SessionWakeRecord.noticeCardRejection($0.sender, rowSender: sender, wake: wake) == nil ? NoticeCardSource(record: $0) : nil
        }
        return SessionWakeResolution(record: wake, notice: card)
    }

    /// The step of a reply that it belongs to. Notices that rode a call's
    /// result stand between a step's entries and belong to it as well.
    var step: String? { kind.isOfAReply || kind == .file || kind == .empty || rode != nil ? message.messageID : nil }

    /// Whether a step of a reply wrote it, also when nothing of it is drawn.
    var isOfAStep: Bool { kind.isOfAReply || [.file, .closing].contains(kind) }

    /// Whether the list holds only the beginning of its words.
    let isCut: Bool

    /// Whether it waits below the chat for its place. A message that is being
    /// answered and the answer can stand there for a moment, too, but they
    /// belong to the chat already.
    var waits: Bool {
        guard place.isEmpty || place.hasPrefix("~") else { return false }
        return kind == .person ? state != .settled : !isOfAStep
    }

    /// The words of a thought, a passage or a `say`.
    var words: String {
        get {
            switch kind {
            case .thinking: message.reasoning.first ?? ""
            case .say: message.spokenMessages.first?.text ?? ""
            case .passage: message.text
            default: ""
            }
        }
        set {
            switch kind {
            case .thinking:
                if message.reasoning.isEmpty { message.reasoning = [newValue] } else { message.reasoning[0] = newValue }
                message.$text = .ordered([.reasoning(0)])
            case .say:
                guard !message.spokenMessages.isEmpty else { return }
                message.spokenMessages[0].text = newValue
            case .passage:
                message.$text = .ordered([.text(newValue)])
            default: return
            }
        }
    }

    /// The entry as a row of a page, for the decoders that both share.
    private static func row(_ raw: [String: Any], name: String, kind: Kind, place: String,
                            content: [String: Any]) -> [String: Any] {
        var row: [String: Any]
        var part = content
        switch kind {
        case .person, .handOff, .voiceCall, .askAnswer, .arrival:
            row = content
            row["role"] = "user"
            if kind == .person { row["clientMessageId"] = name }
        case .unreadable:
            row = content
            row["unreadable"] = true
        default:
            // What a step says of itself stands on each of its entries.
            row = content["step"] as? [String: Any] ?? [:]
            for member in ["richUi", "network"] { row[member] = content[member] }
            part["step"] = nil
            part["partKey"] = raw["part"]
            switch kind {
            case .passage: part["type"] = "text"
            case .thinking: part["type"] = "reasoning"
            case .say: part["type"] = "message"
            case .file: part["type"] = "file"
            case .call:
                part["type"] = "tool"
                var call = part
                call["name"] = part["tool"]
                row["toolCalls"] = [call]
            default: part = [:]
            }
            if !part.isEmpty { row["parts"] = [part] }
        }
        row["role"] = row["role"] ?? "assistant"
        row["messageId"] = raw["message"] ?? name
        row["createdAtMs"] = raw["atMs"]
        // A step that has just begun has no number yet, but its place begins
        // with the one it gets.
        row["ordinal"] = raw["ordinal"] as? NSNumber ?? NSNumber(value: Int64(place.prefix { $0 != "." }) ?? 0)
        return row
    }
}
