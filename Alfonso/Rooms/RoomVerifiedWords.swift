import Foundation

/// A citation resolved by the computer, not a paraphrase supplied by an agent.
enum RoomVerifiedWords: Codable, Equatable {
    case ask(Ask)
    case clarification(Clarification)
    case userMessage(UserMessage)

    struct Ask: Codable, Equatable {
        var askID: String
        var question: String
        var options: [Option]
        var answer: String
        var answeredAt: Double
        var channel: String?

        struct Option: Codable, Equatable {
            var label: String
            var description: String?
            var recommended: Bool?
        }

        enum CodingKeys: String, CodingKey {
            case askID = "askId"
            case question, options, answer, channel
            case answeredAt
        }
    }

    struct Clarification: Codable, Equatable {
        var askID: String
        var question: String
        var text: String
        var clarifiedAt: Double
        var channel: String?

        enum CodingKeys: String, CodingKey {
            case askID = "askId"
            case question, text, clarifiedAt, channel
        }
    }

    struct UserMessage: Codable, Equatable {
        var messageID: String
        var partIndex: Int
        var text: String

        enum CodingKeys: String, CodingKey {
            case messageID = "messageId"
            case partIndex
            case text
        }
    }

    private enum CodingKeys: String, CodingKey { case kind }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "ask": self = .ask(try Ask(from: decoder))
        case "ask_clarification": self = .clarification(try Clarification(from: decoder))
        case "user_message": self = .userMessage(try UserMessage(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container,
                debugDescription: "Unknown verified words kind")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .ask(ask):
            try container.encode("ask", forKey: .kind)
            try ask.encode(to: encoder)
        case let .clarification(clarification):
            try container.encode("ask_clarification", forKey: .kind)
            try clarification.encode(to: encoder)
        case let .userMessage(message):
            try container.encode("user_message", forKey: .kind)
            try message.encode(to: encoder)
        }
    }
}
