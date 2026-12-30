import Foundation

public struct RestoreRulesStart: Encodable, Equatable, Sendable {
    /// The app's languages, with the preferred one first.
    public let languages: [String]
    public init(languages: [String]) { self.languages = languages }
}

struct RestoreWordContext: Encodable, ApprovalPayload {
    let computer: String
    let languages: [String]?
    let names: CauseWords.Names
}

struct RestoreDispatchReply: Decodable { let mayDispatch: Bool }

/// A reason from the shared words, separate from the action that can be taken about it.
public struct RestoreCause: Decodable, Equatable, ApprovalPayload {
    public let text: SharedSentence
    public let advice: SharedSentence?
    public let step: Step?

    public struct Step: Decodable, Equatable, ApprovalPayload {
        public let step: Action
        public let about: String
    }

    public enum Action: Decodable, Equatable, ApprovalPayload {
        case cause(CauseWords.Step)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let word = try decoder.singleValueContainer().decode(String.self)
            self = CauseWords.Step(rawValue: word).map(Self.cause) ?? .other(word)
        }
    }
}

public struct RestoreNotice: Decodable, Equatable, ApprovalPayload {
    public let text: SharedSentence
    public let causes: [RestoreCause]
}
