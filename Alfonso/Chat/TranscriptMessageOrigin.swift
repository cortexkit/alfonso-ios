import Foundation

/// Attribution served beside a message, never guessed from its words.
/// Unknown members belong to the producer and do not affect this reader.
struct TranscriptMessageOrigin: Codable, Equatable, Sendable {
    let module: String

    static func decode(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let module = object["module"] as? String else { return nil }
        return Self(module: module)
    }
}

struct TranscriptSpeaksFor: Codable, Equatable, Sendable {
    let agentId: String

    static func decode(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let agentId = object["agentId"] as? String else { return nil }
        return Self(agentId: agentId)
    }
}

struct TranscriptNoticeMark: Codable, Equatable, Sendable {
    let sender: String
    let deliveredAs: String?

    static func decode(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let sender = object["sender"] as? String else { return nil }
        return Self(sender: sender, deliveredAs: object["deliveredAs"] as? String)
    }
}

extension AgentTranscriptMessage {
    var hasSenderMark: Bool { origin != nil || speaksFor != nil || notice != nil || sentBy != nil }
    var isOwnMessage: Bool { isFromUser && !hasSenderMark && !handOff }
}
