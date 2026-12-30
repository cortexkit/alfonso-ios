import Foundation

extension KeyEditRules {
    public enum Event: Encodable, ApprovalPayload {
        case beginRead
        case access(connected: Bool, changes: Changes)
        case read(id: UInt64, reading: Reading, rulePorts: Bool)
        case websiteChanged(field: Int, text: String)
        case websiteLeft(field: Int)
        case addWebsite
        case removeWebsite(field: Int)
        case cancelWebsites
        case openReplace
        case closeReplace
        case keyChanged(looked: Looked)
        case press(part: Part, unixMs: UInt64, random: [UInt8])
        case ended(attempt: UInt64, answer: Answer)
        case close
        case pairingEnded
    }

    public enum Changes: String, Encodable, ApprovalPayload {
        case allowed, unsupported, readOnly = "read_only", elsewhere, missingSetup = "missing_setup"
    }

    public enum Reading: Encodable, ApprovalPayload {
        case row(body: Data), gone, unavailable
    }

    public enum Answer: Encodable, Equatable, ApprovalPayload {
        case answered(body: Data), notSent, notPrepared, lost
    }

    public enum Part: String, Encodable, ApprovalPayload { case websites, key }
    public enum Kind: String, Decodable, ApprovalPayload { case apiKey = "api_key", login }

    public enum Looked: String, Encodable, ApprovalPayload {
        case empty, fine, neverInAHeader = "never_in_a_header", tooShort = "too_short"
        case placeholder, cantBeSent = "cant_be_sent", tooLong = "too_long"
    }

    public struct Turn: Decodable, Equatable, ApprovalPayload {
        public let reading: UInt64?
        public let actions: [Action]
    }

    public enum Action: Decodable, Equatable, ApprovalPayload {
        case websites(attempt: UInt64, id: String, method: String, body: Data)
        case key(attempt: UInt64, id: String, method: String, fields: Data, replaces: Data, aad: Data,
                 material: Material, seal: Seal)
        case forgetKey, forgetSealed, readAgain
    }

    public enum Material: Decodable, Equatable, ApprovalPayload {
        case apiKeyTrimAscii
        case login(username: String, codesAddress: String)
    }

    public enum Seal: String, Decodable, ApprovalPayload { case anew, theSameBytes = "the_same_bytes" }

    public struct Card: Decodable, Equatable, ApprovalPayload {
        public let offerEdit: Bool
        public let dim: Bool
        public let label: SharedSentence
        public let awaits: SharedSentence?
        public let behind: SharedSentence?
        public let coverage: [String: SharedSentence]
    }

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let kind: Kind?
        public let title: SharedSentence
        public let labels: Labels
        public let offerEdit: Bool
        public let offerReplace: Bool
        public let websites: [Field]
        public let canAdd: Bool
        public let canRemove: Bool
        public let canType: Bool
        public let currentWebsites: [String]?
        public let websiteHints: [SharedSentence]
        public let saveWebsites: Button
        public let replaceOpen: Bool
        public let newValue: SharedSentence
        public let replaceTitle: SharedSentence
        public let replacementGoes: SharedSentence
        public let replacementKeeps: SharedSentence?
        public let keyProblem: SharedSentence?
        public let replaceKey: Button
        public let awaits: SharedSentence?
        public let behind: SharedSentence?
        public let coverage: [Coverage]
        public let missing: SharedSentence?
        public let closed: Bool
    }

    public struct Labels: Decodable, Equatable, ApprovalPayload {
        public let edit: SharedSentence
        public let websites: SharedSentence
        public let key: SharedSentence
        public let add: SharedSentence
        public let remove: SharedSentence
        public let cancel: SharedSentence
        public let saveWebsites: SharedSentence
        public let replace: SharedSentence
        public let replaceKey: SharedSentence
        public let saved: SharedSentence
        public let neverShown: SharedSentence
        public let currentWebsites: SharedSentence
    }

    public struct Field: Decodable, Equatable, ApprovalPayload {
        public let text: String
        public let problem: SharedSentence?
    }

    public struct Coverage: Decodable, Equatable, ApprovalPayload {
        public let permission: String
        public let websites: [String]
        public let line: SharedSentence?
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        public let blocked: Blocked?
        public let underWay: Bool
        public let lastTry: LastTry
        public let why: SharedSentence?
        public let lines: [SharedSentence]
    }

    public enum Blocked: String, Decodable, ApprovalPayload {
        case nothingChanged = "nothing_changed", somethingWrong = "something_wrong"
        case theOtherIsUnderWay = "the_other_is_under_way", underWay = "under_way"
        case noConnection = "no_connection", unsupported, readOnly = "read_only"
        case elsewhere, missingSetup = "missing_setup", waitsForAnotherComputer = "waits_for_another_computer"
        case differentVersions = "different_versions", notEditable = "not_editable", gone
        case reading, notOpen = "not_open", ended, other

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    public enum LastTry: String, Decodable, ApprovalPayload {
        case none, done, changed, missing, declined, notAnswered = "not_answered", refused
        case notReached = "not_reached", unclear, leftUnclear = "left_unclear", other

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }
}
