import Foundation

/// A marked piece of filed text. A code or lookalike is not interchangeable with ordinary words.
public enum RuleTextPart: Decodable, Equatable, ApprovalPayload {
    case words(text: String), code(text: String), lookalike(text: String), other(String)

    public init(from decoder: any Decoder) throws {
        let tag = try SendingTag(decoder)
        switch tag.name {
        case "words": self = .words(text: try tag.contents().field("text"))
        case "code": self = .code(text: try tag.contents().field("text"))
        case "lookalike": self = .lookalike(text: try tag.contents().field("text"))
        default: self = .other(tag.word)
        }
    }
}

extension FolderRules {
    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let title: SharedSentence
        public let warning: SharedSentence
        public let workspacesTitle: SharedSentence
        public let projectsTitle: SharedSentence
        public let notes: [SharedSentence]
        /// Why the computer refused the list, as the JSON list `causes`. It stands below `notes`.
        public let causes: String?
        public let retry: SharedSentence?
        /// The computer has said that there's no folder. Without a list this is false, too.
        public let nothing: Bool
        public let isReading: Bool
        public let workspaces: [Row]
        public let projects: [Row]
        public let tapped: [Row]
        public let sheet: Sheet?
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        /// An approval that no longer has a row in the list has no key to press.
        public let key: String?
        public let name: [RuleTextPart]
        public let path: [PathStep]
        public let kind: SharedSentence
        public let status: SharedSentence?
        public let why: SharedSentence?
        /// What the computer says to `why`, as the JSON list `causes`.
        public let causes: String?
        public let button: SharedSentence?
    }

    public struct PathStep: Decodable, Equatable, ApprovalPayload {
        /// Keep these pieces together when breaking a displayed path across lines.
        public let parts: [RuleTextPart]
    }

    public struct Sheet: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let title: SharedSentence
        public let name: [RuleTextPart]
        public let path: [PathStep]
        public let warning: SharedSentence
        public let status: SharedSentence?
        public let approve: SharedSentence?
    }
}
