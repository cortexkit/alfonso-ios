import Foundation

extension AutomationReviewRules {
    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let status: Status
        public let card: Card?
        public let notice: Notice?
    }

    public struct Card: Decodable, Equatable, ApprovalPayload {
        public let heading: SharedSentence
        public let intro: SharedSentence?
        public let canGoOn: Link
        public let reminders: Link
        public let buttons: [Button]
        public let advice: SharedSentence?
        public let detail: Detail?
        /// Keep drawing the buttons when they are disabled or a choice is being checked.
        public let canPress: Bool
        public let sending: Choice?
    }

    public struct Link: Decodable, Equatable, ApprovalPayload {
        /// Pass this value back as shown, not the key from a newer card.
        public let key: UInt64
        public let label: SharedSentence
        public let count: Int
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        /// Pass this value back as shown, together with the button's choice.
        public let key: UInt64
        public let label: SharedSentence
        public let choice: Choice
    }

    public struct Notice: Decodable, Equatable, ApprovalPayload {
        public let kind: NoticeKind
        public let words: RestoreNotice
        /// What the receipt actually records, which may be different from the button pressed.
        public let confirmed: Choice?
        public let checkAgain: SharedSentence?
    }

    public enum Detail: Decodable, Equatable, ApprovalPayload {
        case canGoOn(CanGoOn), reminders(Reminders), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "canGoOn": self = .canGoOn(try tag.read())
            case "reminders": self = .reminders(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public struct CanGoOn: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let intro: SharedSentence
        /// The choice counts for this many, also for those that the app can't list.
        public let count: Int
    }

    public struct Reminders: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let intro: SharedSentence
        public let incomplete: SharedSentence?
        public let nextOffset: Int?
        public let nextKey: UInt64?
        public let rows: [Reminder]
    }

    public struct Reminder: Decodable, Equatable, ApprovalPayload {
        public let flowID: String?
        public let agentID: String?
        public let heading: SharedSentence?
        public let title: SharedSentence?
        public let note: SharedSentence?
        public let outcome: SharedSentence
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        public let wouldResume: Bool
        /// The row belongs in this review's Can go on list.
        public let canGoOn: Bool
        /// Ordinary Resume should lead to the review instead for a held row.
        public let restorePending: Bool
        public let label: SharedSentence?
        public let causes: [RestoreCause]
    }

    public enum Status: Decodable, Equatable, ApprovalPayload {
        case neverAsked, unavailable, empty, pending, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "never_asked": .neverAsked
            case "unavailable": .unavailable
            case "empty": .empty
            case "pending": .pending
            case let word: .other(word)
            }
        }
    }

    public enum NoticeKind: Decodable, Equatable, ApprovalPayload {
        case changed, waiting, confirmed, unknown, notSent, refused, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "changed": .changed
            case "waiting": .waiting
            case "confirmed": .confirmed
            case "unknown": .unknown
            case "not_sent": .notSent
            case "refused": .refused
            case let word: .other(word)
            }
        }
    }
}
