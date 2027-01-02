import Foundation

extension BotLinks {
    public enum Press: Decodable, Equatable, ApprovalPayload {
        case send(Send), ask(Question), open(address: String), setup(service: Place), save(Save), card(id: String)
        case github(step: GitHubStep), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "send": self = .send(try tag.read())
            case "ask": self = .ask(try tag.read())
            case "open": self = .open(address: try tag.contents().field("address"))
            case "setup": self = .setup(service: try tag.contents().field("service"))
            case "save": self = .save(try tag.read())
            case "card": self = .card(id: try tag.contents().field("id"))
            case "github": self = .github(step: try tag.contents().field("step"))
            default: self = .other(tag.word)
            }
        }
    }

    public struct Send: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        public let part: String
        public let operation: String
        public let body: String
        public let waitMs: UInt64
        public let checks: Bool
    }

    public struct Question: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let text: SharedSentence
        public let yes: Button
        public let no: SharedSentence
    }

    public struct Save: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        public let provider: String
        public let fields: [String]
        public let label: String
    }

    public enum GitHubStep: Decodable, Equatable, ApprovalPayload {
        case begin, `continue`, repositories, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "begin": self = .begin
            case "continue": self = .continue
            case "repositories": self = .repositories
            case let word: self = .other(word)
            }
        }
    }

    public enum Outcome: Decodable, Equatable, ApprovalPayload {
        /// There was no readable list since the send. Read it again before asking about the same change.
        case isOpen
        case after(After)

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            if try fields.decodeIfPresent(Bool.self, forKey: .isOpen) == true {
                self = .isOpen
            } else {
                self = .after(try After(from: decoder))
            }
        }

        private enum Key: String, CodingKey { case isOpen }
    }

    public struct After: Decodable, Equatable, ApprovalPayload {
        public let then: Then
        public let sentences: [SharedSentence]
        public let again: Button?
        public let takeBack: Send?
        public let delete: String?
        public let beside: UInt64?
        public let code: Code?
    }

    public enum Then: Decodable, Equatable, ApprovalPayload {
        case nothing, read, readAndAsk, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "nothing": self = .nothing
            case "read": self = .read
            case "read_and_ask": self = .readAndAsk
            case let word: self = .other(word)
            }
        }
    }

    public struct Code: Decodable, Equatable, ApprovalPayload {
        public let code: String
        public let open: String?
        /// The app stops showing the code at this instant on the steady clock, in milliseconds.
        public let until: Int64
        public let how: SharedSentence
        public let untilWords: SharedSentence
    }
}
