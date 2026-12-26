import Foundation

/// A call's words from the shared Chat Views library (`occ_chat_call_words`):
/// what it did, what it does while it runs, what it acted on and what kind of
/// work it counts as. The library words a call only when its view serves a
/// `summary`; the phone words every other call itself (`ChatToolKinds`), as
/// the desktop does, so both apps count a stretch alike.
struct ChatCallWords: Decodable, Equatable, Sendable {
    /// The library's kind of work: command, edit, read, worker, message,
    /// housekeeping or other.
    let kind: String
    let verb: String
    let now: String
    let one: String?
    let many: String?
    /// The things the call acted on, so a stretch counts each once. Empty
    /// counts the call once.
    let same: [String]
    let what: String?
    let whatMore: Int
    /// The library's own JSON for these words, which its moving line reads.
    fileprivate(set) var json = ""

    enum CodingKeys: String, CodingKey { case kind, verb, now, one, many, same, what, whatMore }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        kind = try fields.decodeIfPresent(String.self, forKey: .kind) ?? "other"
        verb = try fields.decode(String.self, forKey: .verb)
        now = try fields.decode(String.self, forKey: .now)
        one = try fields.decodeIfPresent(String.self, forKey: .one)
        many = try fields.decodeIfPresent(String.self, forKey: .many)
        same = try fields.decodeIfPresent([String].self, forKey: .same) ?? []
        what = try fields.decodeIfPresent(String.self, forKey: .what)
        whatMore = try fields.decodeIfPresent(Int.self, forKey: .whatMore) ?? 0
    }

    /// The level table's kind id for the call, as the library's own fold maps
    /// it (`WorkKind::level_kind`). A kind a later contract adds counts as other.
    var levelKind: String {
        switch kind {
        case "command": "commands"
        case "edit": "edits"
        case "read": "reads"
        case "worker": "workers"
        case "message": "sent"
        case "housekeeping": "housekeeping"
        default: "other"
        }
    }

    /// The line that says what the call does while the chat hides its
    /// stretches, worded by the library as the live line is.
    var movingTitle: String? {
        guard let line = try? OccipitalChatRules.movingLine(json) else { return nil }
        return (try? JSONDecoder().decode(ChatMovingLine.self, from: Data(line.utf8)))?.title
    }

    /// How a stretch counts the call: grouped with every call of the same verb
    /// and thing, whichever tool made it.
    var tally: ChatToolKinds.Tally {
        let noun = one.flatMap { one in many.map { ChatToolKinds.Tally.Noun(singular: one, plural: $0) } }
        return ChatToolKinds.Tally(verb: verb, noun: noun, things: same)
    }
}

/// What the library needs to word the calls of one fold: each served view's
/// `summary` by pin, and each call's record, or its start record while it has
/// none. Captured on the main actor from the tool display store and read by
/// the fold off it.
struct ChatCallWording: Sendable, Equatable {
    /// A view's `summary` cases as JSON, by pin, for views that serve one.
    var summaries: [String: String] = [:]
    var records: [String: String] = [:]
    var starts: [String: String] = [:]

    /// The inputs one call was worded from, so a later fold can tell whether
    /// its words still hold without asking the library again.
    struct Used: Sendable, Equatable {
        let pin: String
        let key: String?
        let summary: String
        let record: String?
        let start: String?
    }

    func used(for call: AgentToolCall) -> Used? {
        guard let pin = call.schemaPin, let summary = summaries[pin] else { return nil }
        return used(pin: pin, key: call.callKey, summary: summary)
    }

    /// Whether the call `used` describes would be worded from the same inputs now.
    func stillHolds(_ used: Used) -> Bool {
        guard let summary = summaries[used.pin] else { return false }
        return self.used(pin: used.pin, key: used.key, summary: summary) == used
    }

    private func used(pin: String, key: String?, summary: String) -> Used {
        let record = key.flatMap { records[$0] }
        return Used(pin: pin, key: key, summary: summary, record: record,
                    start: record == nil ? key.flatMap { starts[$0] } : nil)
    }

    /// The library's words for `call`, or nil when its view serves no summary
    /// or the library refuses the request; the phone's own words count it then.
    func words(for call: AgentToolCall, from used: Used) -> ChatCallWords? {
        guard let tool = try? JSONEncoder().encode(call.name) else { return nil }
        // Records and summaries are JSON the store already decoded once.
        // Joining them as text keeps every call from decoding them again.
        let request = "{\"tool\":\(String(decoding: tool, as: UTF8.self)),\"summary\":\(used.summary),"
            + "\"record\":\(used.record ?? "null"),\"start\":\(used.start ?? "null")}"
        guard let words = try? OccipitalChatRules.words(request) else { return nil }
        var decoded = try? JSONDecoder().decode(ChatCallWords.self, from: Data(words.utf8))
        decoded?.json = words
        return decoded
    }
}
