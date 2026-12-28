import Foundation

/// A citation resolved by the computer, not a paraphrase supplied by an agent.
package enum RoomVerifiedWords: Codable, Equatable {
    case ask(Ask)
    case clarification(Clarification)
    case userMessage(UserMessage)

    package struct Ask: Codable, Equatable {
        package var askID: String
        package var question: String
        package var options: [Option]
        package var answer: String
        package var answeredAt: Double
        package var channel: String?

        package struct Option: Codable, Equatable {
            package var label: String
            package var description: String?
            package var recommended: Bool?

            package init(label: String, description: String? = nil, recommended: Bool? = nil) {
                self.label = label
                self.description = description
                self.recommended = recommended
            }
        }

        package enum CodingKeys: String, CodingKey {
            case askID = "askId"
            case question, options, answer, channel
            case answeredAt
        }

        package init(askID: String, question: String, options: [Option], answer: String, answeredAt: Double, channel: String? = nil) {
            self.askID = askID
            self.question = question
            self.options = options
            self.answer = answer
            self.answeredAt = answeredAt
            self.channel = channel
        }
    }

    package struct Clarification: Codable, Equatable {
        package var askID: String
        package var question: String
        package var text: String
        package var clarifiedAt: Double
        package var channel: String?

        package enum CodingKeys: String, CodingKey {
            case askID = "askId"
            case question, text, clarifiedAt, channel
        }

        package init(askID: String, question: String, text: String, clarifiedAt: Double, channel: String? = nil) {
            self.askID = askID
            self.question = question
            self.text = text
            self.clarifiedAt = clarifiedAt
            self.channel = channel
        }
    }

    package struct UserMessage: Codable, Equatable {
        package var messageID: String
        package var partIndex: Int
        package var text: String

        package enum CodingKeys: String, CodingKey {
            case messageID = "messageId"
            case partIndex
            case text
        }

        package init(messageID: String, partIndex: Int, text: String) {
            self.messageID = messageID
            self.partIndex = partIndex
            self.text = text
        }
    }

    private enum CodingKeys: String, CodingKey { case kind }

    package init(from decoder: Decoder) throws {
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

    package func encode(to encoder: Encoder) throws {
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
