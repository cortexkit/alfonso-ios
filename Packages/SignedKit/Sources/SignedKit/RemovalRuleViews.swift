import Foundation

extension RemovalRules {
    public struct Start: Encodable, ApprovalPayload {
        let device: String
        let hasKey: Bool
        let now: Int64
        let words: Words
        let fingerprint: String?

        /// `hasKey`: whether the phone has its approval key. Without one the question stands there at once, and the press makes it first.
        public init(device: String, hasKey: Bool = true, now: Int64, words: Words, fingerprint: String? = nil) {
            self.device = device
            self.hasKey = hasKey
            self.now = now
            self.words = words
            self.fingerprint = fingerprint
        }
    }

    public struct Words: Encodable, ApprovalPayload {
        let languages: [String]
        let name: String
        let fonsos: [String]
        let loses: Bool
        let notMine: NotMine?

        /// The person has pressed “That wasn’t me: remove it” on the notice about this computer. `by`: the device on which somebody said yes.
        public struct NotMine: Encodable, Equatable, Sendable {
            public let by: String?
            public init(by: String?) { self.by = by }
        }

        public init(languages: [String], name: String, fonsos: [String], loses: Bool, notMine: NotMine? = nil) {
            self.languages = languages
            self.name = name
            self.fonsos = fonsos
            self.loses = loses
            self.notMine = notMine
        }
    }

    public enum Event: Encodable, ApprovalPayload {
        case press(now: Int64)
        case keyMade(number: UInt64, keyed: Keyed, now: Int64)
        case signed(number: UInt64, signed: Signed, now: Int64)
        case came(number: UInt64, came: Came, now: Int64)
        case copiesChecked(result: Data)
        case copiesNamed(result: Data, kept: String?)
    }

    /// What became of the approval key. `noKey`: this phone can't have one that the account knows.
    public enum Keyed: Encodable, Equatable, ApprovalPayload {
        case made, stopped, unreached, noPasscode, noKey, tooMany, refused
    }

    public enum Signed: Encodable, Equatable, ApprovalPayload {
        case body(body: String)
        case stopped, noKey, refused
    }

    public enum Came: Encodable, Equatable, ApprovalPayload {
        case reply(status: UInt16, body: Data, headers: [String: String])
        case notSent, lost
    }

    public enum Offer: Encodable, ApprovalPayload {
        case text, button, unpaired, unpairedLink
    }

    public struct Routes: Decodable, Sendable {
        public let askPath: String
        public let sendPath: String
        public let featureHeader: String
        public let headers: [String]
    }

    public struct Listed: Encodable, Sendable {
        let id: String
        let platform: String
        let serves: Bool

        public init(id: String, platform: String, serves: Bool) {
            self.id = id
            self.platform = platform
            self.serves = serves
        }
    }

    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let step: Step?
        public let page: Page
        public let isBusy: Bool
        public let removed: [Entry]?
        public let copiesCheck: String?
        public let copiesNames: String?
        public let keyList: String?
    }

    public enum Step: Decodable, Equatable, ApprovalPayload {
        case makeKey(number: UInt64)
        case ask(number: UInt64, body: String)
        case sign(number: UInt64, challenge: String)
        case send(number: UInt64, body: String)
    }

    public struct Entry: Decodable, Equatable, Sendable {
        public enum Roster: String, Decodable, Sendable { case devices, keys }
        public let roster: Roster
        public let id: String
    }

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let text: SharedSentence?
        public let cards: [Card]
        public let lines: [SharedSentence]
        public let button: Button?
        public let close: SharedSentence
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        public let press: Press
        public let label: SharedSentence
        public let works: Bool
    }

    public enum Press: String, Decodable, Sendable { case remove, tryAgain = "try_again" }

    public enum Card: Decodable, Equatable, ApprovalPayload {
        case list(title: SharedSentence, points: [SharedSentence])
        case lost(title: SharedSentence)
        case others(title: SharedSentence, text: SharedSentence, remove: SharedSentence)
        case keys(title: SharedSentence, text: SharedSentence, names: KeyNames?, open: SharedSentence)
    }

    public struct KeyRow: Decodable, Equatable, ApprovalPayload {
        public let name: String
        public let kind: SharedSentence?
        public let changed: Bool
        public let state: SharedSentence
    }

    public struct KeyNames: Decodable, Equatable, ApprovalPayload {
        public let rows: [KeyRow]
        public let more: SharedSentence?
        public let incomplete: SharedSentence
        public let open: SharedSentence
    }

    public struct KeyPage: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let text: SharedSentence
        public let rows: [KeyRow]
        public let incomplete: SharedSentence
        public let delete: SharedSentence
    }

    public struct KeysLeft: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let text: SharedSentence
    }

    public struct Kept: Decodable, Equatable, ApprovalPayload {
        public let list: String
        public let page: KeyPage
        public let left: KeysLeft?
        public let isDone: Bool
    }
}
