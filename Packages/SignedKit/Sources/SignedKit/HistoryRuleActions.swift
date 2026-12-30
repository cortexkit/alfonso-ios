import Foundation

extension HistoryRules {
    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let asks: [Call]
        public let deletes: [Delete]
        public let checks: [Check]
        /// Readings whose answers no longer count.
        public let forget: [UInt64]
        public let wakeAt: Int64?
        public let unexpected: [Unexpected]
    }

    public struct Call: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let operation: Operation
        /// Finished wire parameters. Send this text without decoding or rewriting it.
        public let params: String
    }

    public struct Delete: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let operation: Operation
        /// Finished wire parameters. Send this text without decoding or rewriting it.
        public let params: String
        /// The delete may leave only before this moment on the same clock as the events.
        public let until: Int64
    }

    public struct Check: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let reason: SharedSentence
    }

    public enum Operation: Decodable, Equatable, ApprovalPayload {
        case history, delete, other(String)

        public var wireName: String {
            switch self {
            case .history: "consent.history"
            case .delete: "consent.history_delete"
            case .other(let word): word
            }
        }

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "consent.history": .history
            case "consent.history_delete": .delete
            case let word: .other(word)
            }
        }
    }

    /// The rules' diagnostic for an unreadable answer. The reason quotes nothing from the answer.
    public struct Unexpected: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let reason: String
    }
}
