import Testing
@testable import Alfonso

enum ChatFoldFixtures {
    static func table() throws -> ChatLevelsTable {
        try #require(ChatLevelsTable.load(onFailure: { Issue.record("Could not load bundled chat tables: \($0)") }))
    }

    static func values(_ id: String, in table: ChatLevelsTable) throws -> ChatLevelsTable.Values {
        try #require(table.levels.first { $0.id == id }).values
    }

    static func source(_ name: String, _ json: String = "{}") -> AgentToolCall {
        AgentToolCall(name: name, argumentsJSON: json, argumentsTruncated: false, outputBytes: nil, index: 0)
    }

    static func call(_ id: String, _ name: String, _ json: String = "{}", notices: [ChatFold.Notice] = []) -> ChatFold.Item {
        .call(ChatFold.Call(id: id, source: source(name, json), notices: notices))
    }

    static func notice(_ id: String) -> ChatFold.Notice {
        ChatFold.Notice(id: id, source: SessionNotice(sender: "Magic Context", text: "Context 41% full", deliveredAs: "result"))
    }

    static func message(_ id: String, _ kind: ChatFold.MessageKind, _ text: String) -> ChatFold.Item {
        let role = kind == .user || kind == .queuedUser ? "user" : "assistant"
        return .message(id: id, kind: kind, source: transcript(id, role: role, text: text))
    }

    static func transcript(_ id: String, role: String, text: String) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: 0, role: role, messageID: id, text: text, blockSummaries: [])
    }

    static func ids(_ fold: ChatFold) -> [String] {
        fold.rows.map { row in
            switch row {
            case .stretch(let stretch): "\(stretch.id):\(stretch.how.rawValue)"
            case .now(.working): "now:Working"
            case .now(.doing(let words)): "now:\(words)"
            default: row.id
            }
        }
    }

    static func blockIDs(_ block: ChatFold.Block) -> [String] {
        block.entries.flatMap { [$0.id] + $0.notices.map(\.id) }
    }
}
