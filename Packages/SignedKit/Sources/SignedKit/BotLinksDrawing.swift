import Foundation

extension BotLinks {
    public enum Drawn: Decodable, Equatable, ApprovalPayload {
        case page(Page), chat(Chat), github(GitHub), setup(Setup), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "page": self = .page(try tag.read())
            case "chat": self = .chat(try tag.read())
            case "github": self = .github(try tag.read())
            case "setup": self = .setup(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let rows: [Row]
        public let notLinked: SharedSentence?
        public let offers: [Offer]
        public let trouble: [SharedSentence]
        public let below: SharedSentence
        public let count: Int?
        public let needsYou: SharedSentence?
        public let isReading: Bool
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        public let key: Key
        public let place: Place
        public let needsPerson: Bool
        public let name: SharedSentence
        public let says: SharedSentence
        public let attention: SharedSentence?
    }

    public enum Key: Decodable, Equatable, ApprovalPayload {
        case github, chat(id: String), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "github": self = .github
            case "chat": self = .chat(id: try tag.contents().field("id"))
            default: self = .other(tag.word)
            }
        }
    }

    public enum Place: Decodable, Equatable, ApprovalPayload {
        case github, slack, discord, telegram, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "github": self = .github
            case "slack": self = .slack
            case "discord": self = .discord
            case "telegram": self = .telegram
            case let word: self = .other(word)
            }
        }
    }

    public struct Offer: Decodable, Equatable, ApprovalPayload {
        public let place: Place
        public let name: SharedSentence
        public let says: SharedSentence
        public let note: SharedSentence?
        public let connect: Button?
    }

    public struct Chat: Decodable, Equatable, ApprovalPayload {
        public let service: Place
        public let says: SharedSentence
        public let state: SharedSentence?
        public let heading: SharedSentence?
        public let above: [SharedSentence]
        public let people: [Person]
        public let ignored: SharedSentence?
        public let ignoredPeople: [Person]
        public let below: SharedSentence?
        public let open: Button?
        public let switchOn: Button?
        public let thisIsMe: Button?
        public let remove: Button
    }

    public struct Person: Decodable, Equatable, ApprovalPayload {
        /// Stable while this handle lives. `After.beside` refers to the same key.
        public let key: UInt64
        public let name: SharedSentence
        public let handle: SharedSentence?
        public let says: SharedSentence
        public let warnings: [SharedSentence]
        public let buttons: [Button]
        public let more: [Button]
    }

    public struct GitHub: Decodable, Equatable, ApprovalPayload {
        public let says: SharedSentence
        public let note: SharedSentence?
        public let refused: [SharedSentence]
        public let buttons: [Button]
    }

    public struct Setup: Decodable, Equatable, ApprovalPayload {
        public struct You: Decodable, Equatable, ApprovalPayload {
            public let words: SharedSentence
            public let button: Button?
        }

        public let service: Place
        public let title: SharedSentence
        public let trouble: SharedSentence?
        public let steps: [Step]
        public let you: You?
        public let stop: Button?
        public let isDone: Bool
    }

    public struct Step: Decodable, Equatable, ApprovalPayload {
        public struct Field: Decodable, Equatable, ApprovalPayload {
            public let name: SharedSentence
            public let place: SharedSentence
        }

        public let standing: Standing
        public let title: SharedSentence
        public let how: SharedSentence?
        public let hint: SharedSentence?
        public let fields: [Field]
        public let button: Button?
    }

    public enum Standing: Decodable, Equatable, ApprovalPayload {
        case done, now, later, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "done": self = .done
            case "now": self = .now
            case "later": self = .later
            case let word: self = .other(word)
            }
        }
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        public let number: UInt64
        public let label: SharedSentence
        public let look: Look
        public let checks: Bool
    }

    public enum Look: Decodable, Equatable, ApprovalPayload {
        case main, plain, danger, other(String)

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "main": self = .main
            case "plain": self = .plain
            case "danger": self = .danger
            case let word: self = .other(word)
            }
        }
    }
}
