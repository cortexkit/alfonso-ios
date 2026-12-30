import Foundation

extension AutomationReviewRules {
    public typealias Start = RestoreRulesStart

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case connected(status: Bool, resume: Bool)
        case disconnected, open, close, refresh, check
        case openCanGoOn(key: UInt64)
        case openReminders(key: UInt64)
        case nextReminders(key: UInt64)
        case choose(key: UInt64, choice: Choice)
        case answer(id: UInt64, end: End)
    }

    public enum End: Encodable, Equatable, ApprovalPayload {
        /// Preserve the answer bytes: resaving JSON could discard duplicate members the rules reject.
        case answer(body: Data)
        case refused(code: String, detail: Data? = nil)
        case notSent(detail: Data? = nil)
        case mayHaveRun
    }

    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let asks: [Call]
        public let changes: [Call]
        /// An already-ended call was returned again.
        public let unexpected: UInt64?
    }

    public struct Call: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let operation: Operation
        /// Finished wire parameters. Send this text without decoding or rewriting it.
        public let params: String
    }

    public enum Operation: Decodable, Equatable, ApprovalPayload {
        case status, resume, other(String)

        public var wireName: String {
            switch self {
            case .status: "flow.restore_status"
            case .resume: "flow.restore_resume"
            case .other(let word): word
            }
        }

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "flow.restore_status": .status
            case "flow.restore_resume": .resume
            case let word: .other(word)
            }
        }
    }

    public enum Choice: Codable, Equatable, ApprovalPayload {
        case switchBackOn, keepAllOff, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "switch_back_on": .switchBackOn
            case "keep_all_off": .keepAllOff
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            let word = switch self {
            case .switchBackOn: "switch_back_on"
            case .keepAllOff: "keep_all_off"
            case .other(let word): word
            }
            try container.encode(word)
        }
    }
}
