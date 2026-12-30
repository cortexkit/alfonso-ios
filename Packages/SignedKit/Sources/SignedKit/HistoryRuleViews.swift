import Foundation

extension HistoryRules {
    public typealias Reading = PermissionRules.Reading
    public typealias Heading = PermissionRules.Heading

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let answeredBy: SharedSentence
        public let byChoices: [ByChoice]
        public let by: Whose
        public let selectedFonso: String?
        public let fonso: SharedSentence
        /// The first choice of the menu of Fonsos, also while one is chosen.
        public let allFonsos: SharedSentence
        public let isAboutOne: Bool
        public let fonsos: [Named]
        public let isReading: Bool
        public let isRefreshing: Bool
        public let more: More
        public let empty: Empty?
        public let older: SharedSentence?
        public let notes: [Heading]
        public let rows: [Row]
        public let delete: [DeleteChoice]
        public let deletions: [Deletion]
    }

    public struct ByChoice: Decodable, Equatable, ApprovalPayload {
        public let by: Whose
        public let label: SharedSentence
    }

    public enum Whose: Codable, Equatable, ApprovalPayload {
        case you, yourFonsos, everybody, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "you": .you
            case "your_fonsos": .yourFonsos
            case "everybody": .everybody
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            let word = switch self {
            case .you: "you"
            case .yourFonsos: "your_fonsos"
            case .everybody: "everybody"
            case .other(let word): word
            }
            var container = encoder.singleValueContainer()
            try container.encode(word)
        }
    }

    public enum More: Decodable, Equatable, ApprovalPayload {
        case none, can, loading, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "none": .none
            case "can": .can
            case "loading": .loading
            case let word: .other(word)
            }
        }
    }

    public struct Named: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String?
    }

    public struct Empty: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let reset: SharedSentence?
    }

    public struct DeleteChoice: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let label: SharedSentence
    }

    public struct Deletion: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let words: Heading
        public let isOver: Bool
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        /// Keep the first visible row by this key when late answers appear above it.
        public let key: String
        public let at: Int64
        public let fonso: String?
        public let refusal: Bool
        public let day: SharedSentence
        public let time: SharedSentence
        public let title: Reading
        public let asker: [Reading]
        public let answer: Reading
        public let by: SharedSentence
    }

    public struct Answer: Decodable, Equatable, ApprovalPayload {
        public let key: String
        public let at: Int64
        /// The Fonso that asked, also through its worker.
        public let fonso: String?
        /// The name in the catalog of the plugin that it was about, for its logo.
        public let plugin: String?
        public let page: SharedSentence
        public let title: Reading
        public let head: [Reading]
        public let forWhom: SharedSentence?
        public let prompt: [Paragraph]
        public let promptReading: Reading?
        public let target: Reading?
        public let facts: [Detail]
        public let details: [Detail]
        public let refused: [Detail]
        /// Above `details`, when something else was refused.
        public let allowedHeading: SharedSentence?
        /// Above `refused`.
        public let refusedHeading: SharedSentence?
        public let picked: [Reading]
        public let heading: SharedSentence
        public let answer: Reading
        public let when: Labeled
        public let from: Labeled
        public let verified: Labeled?
        public let notes: [SharedSentence]
        public let permissions: [PermissionLink]
        public let workerTitle: Reading?
    }

    public struct Paragraph: Decodable, Equatable, ApprovalPayload {
        public let parts: [RuleTextPart]
    }

    public struct Detail: Decodable, Equatable, ApprovalPayload {
        public let label: Reading?
        public let filed: [Paragraph]
        public let reading: Reading?
        public let isCommand: Bool
    }

    public struct Labeled: Decodable, Equatable, ApprovalPayload {
        public let label: SharedSentence
        public let words: SharedSentence
    }

    public struct PermissionLink: Decodable, Equatable, ApprovalPayload {
        public let fonso: String
        public let words: SharedSentence
    }

    public struct QuestionWords: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let title: SharedSentence
        public let paragraphs: [SharedSentence]
        public let button: SharedSentence
        public let reason: SharedSentence
    }
}
