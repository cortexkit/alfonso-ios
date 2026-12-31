import Foundation

extension PermissionRules {
    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let asks: [Call]
        public let calls: [Call]
        public let prepare: Prepare?
        public let sign: ToSign?
        /// A device check stays open only while the rules name it here.
        public let signing: UInt64?
        public let publish: Publish?
        public let seen: Seen?
        public let keep: [String]
        public let unexpected: [Unexpected]
        /// When a page that is in front has to send `wake`, by the steady clock. Nil while no computer is still starting.
        public let wakeAt: Int64?
    }

    public struct Call: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let operation: Operation
        /// Finished wire parameters. Send this text without decoding or rewriting it.
        public let params: String
    }

    public enum Operation: Decodable, Equatable, Sendable {
        case listAll, revoke, other(String)

        public var wireName: String {
            switch self {
            case .listAll: "permissions.list_all"
            case .revoke: "permissions.revoke"
            case .other(let word): word
            }
        }

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "permissions.list_all": .listAll
            case "permissions.revoke": .revoke
            case let word: .other(word)
            }
        }
    }

    public struct Prepare: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let params: String
    }

    public struct ToSign: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let bytes: Data
    }

    public struct Publish: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let ids: [String]
        public let params: String
        public let about: String
        public let deliverUntilMs: Int64
    }

    public struct Seen: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let noticedAtMs: Int64
        public let params: String
    }

    /// The rules' diagnostic for an unreadable answer. It contains no words from the answer.
    public struct Unexpected: Decodable, Equatable, Sendable {
        public let code: String
        public let computer: String
        public let part: String
    }

    public enum Asking: Decodable, Equatable, ApprovalPayload {
        case question(QuestionWords), sheet(Sheet), status(Status), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "question": self = .question(try tag.read())
            case "sheet": self = .sheet(try tag.read())
            case "status": self = .status(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public struct QuestionWords: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let row: String
        public let title: SharedSentence
        public let whom: SharedSentence
        public let identity: SharedSentence?
        public let paragraphs: [Reading]
        public let afterwards: [SharedSentence]
        public let silent: SharedSentence?
        public let elsewhere: [SharedSentence]
        public let choices: [Choice]
    }

    public struct Choice: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let label: Heading
        public let button: SharedSentence
        /// What ends with the permission, if this is chosen.
        public let alsoEnds: AlsoEnds?
    }

    public struct AlsoEnds: Decodable, Equatable, ApprovalPayload {
        public let heading: SharedSentence
        public let ends: [LinkedEnd]
    }

    public struct LinkedEnd: Decodable, Equatable, ApprovalPayload {
        public let words: Reading
        /// Only when it ends on some of the chosen computers.
        public let places: SharedSentence?
    }

    public struct Status: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence?
        public let leftOut: [LeftOut]
        public let reasons: [Reason]
        /// Something follows by itself.
        public let reading: Bool
        /// Another try can help.
        public let again: Bool
    }

    public struct LeftOut: Decodable, Equatable, ApprovalPayload {
        public let row: String
        public let subject: Reading
        public let scope: [SharedSentence]
        public let reason: SharedSentence
    }

    public struct Sheet: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: String
        public let title: SharedSentence
        public let whom: SharedSentence
        public let identity: SharedSentence?
        public let parts: [Part]
        public let some: SharedSentence?
        public let afterwards: [SharedSentence]
        public let leftOut: [LeftOut]
        /// Why more can follow than what stands in `afterwards`: what isn't known now of the computers where a refusal is lifted.
        public let notKnown: [Heading]
        public let button: SharedSentence?
        public let underWay: Bool
        public let blocked: SharedSentence?
        public let notSigned: SharedSentence?
        public let scroll: SharedSentence?
    }

    public struct Part: Decodable, Equatable, ApprovalPayload {
        public let paragraphs: [Reading]
        public let `where`: SharedSentence?
        public let ends: SharedSentence?
    }
}
