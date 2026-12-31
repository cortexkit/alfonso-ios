import Foundation

extension PermissionRules {
    public struct Page: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let intro: SharedSentence
        public let search: SharedSentence
        public let fonsos: SharedSentence
        public let other: SharedSentence
        public let empty: SharedSentence?
        public let notes: [Heading]
        public let restored: [Restored]
        public let holders: [Holder]
        public let checked: Timed?
        public let said: [Said]
    }

    public struct HolderPage: Decodable, Equatable, ApprovalPayload {
        public let holder: Holder
        public let rows: [Row]
        public let notes: [Heading]
        public let said: [Said]
        public let checked: Timed?
        public let changesAt: Int64?
        public let confirmAll: [ConfirmAll]
        public let empty: SharedSentence?
    }

    public struct Search: Decodable, Equatable, ApprovalPayload {
        public let groups: [Group]
        public let empty: SharedSentence?

        public struct Group: Decodable, Equatable, ApprovalPayload {
            public let holder: Holder
            public let rows: [Row]
        }
    }

    public struct Heading: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let text: SharedSentence?
        public let reasons: [Reason]
    }

    /// Why a computer refused or couldn't read something. It stands below the words that it explains, which are the same without it.
    public struct Reason: Decodable, Equatable, ApprovalPayload {
        /// The JSON list `causes` as the computer wrote it, for `CauseWords`.
        public let causes: String
        /// What the app calls the computer that gave it.
        public let computer: String
        /// The id of the module that it's about. Nil if it's about the computer's whole answer.
        public let module: String?
    }

    public struct Timed: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        /// The list is old enough that a page says its age.
        public let old: Bool
        public let changesAt: Int64?
    }

    public struct Restored: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let noticedAtMs: Int64
        public let words: SharedSentence
        public let dismiss: SharedSentence?
    }

    public struct Said: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let computer: SharedSentence
        public let subject: Reading
        public let message: Reading
        public let reason: Reason?
    }

    public struct Holder: Decodable, Equatable, ApprovalPayload {
        public let key: HolderKey
        public let fonso: String?
        public let count: UInt32
        public let title: SharedSentence
        public let countWords: SharedSentence
        public let note: SharedSentence?
        public let identity: SharedSentence?
    }

    public enum HolderKey: Codable, Equatable, Hashable, ApprovalPayload {
        case fonso(id: String), fonsoAndWorkers(id: String), anyFonso
        case project(id: String), modules, installed(id: String), programs, flows, yours, others
        case other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "any_fonso": .anyFonso
                case "modules": .modules
                case "programs": .programs
                case "flows": .flows
                case "yours": .yours
                case "others": .others
                default: .other(word)
                }
                return
            }
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "fonso": self = .fonso(id: try tag.contents().field("id"))
            case "fonsoAndWorkers": self = .fonsoAndWorkers(id: try tag.contents().field("id"))
            case "project": self = .project(id: try tag.contents().field("id"))
            case "installed": self = .installed(id: try tag.contents().field("id"))
            default: self = .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            struct ID: Encodable { let id: String }
            switch self {
            case .fonso(let id): try SendingTag.write("fonso", ID(id: id), to: encoder)
            case .fonsoAndWorkers(let id): try SendingTag.write("fonso_and_workers", ID(id: id), to: encoder)
            case .project(let id): try SendingTag.write("project", ID(id: id), to: encoder)
            case .installed(let id): try SendingTag.write("installed", ID(id: id), to: encoder)
            default:
                var value = encoder.singleValueContainer()
                switch self {
                case .anyFonso: try value.encode("any_fonso")
                case .modules: try value.encode("modules")
                case .programs: try value.encode("programs")
                case .flows: try value.encode("flows")
                case .yours: try value.encode("yours")
                case .others: try value.encode("others")
                default: throw Refusal.badRequest(part: "holder")
                }
            }
        }
    }

    /// App-written paragraphs keep line and sentence boundaries. Text the computer supplied verbatim stays separate.
    public enum Reading: Decodable, Equatable, ApprovalPayload {
        case ours([[SharedSentence]])
        case asWritten(String)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "ours": self = .ours(try tag.read())
            case "asWritten": self = .asWritten(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        public let key: String
        public let module: String
        public let refusal: Bool
        public let title: Reading
        public let lines: [Line]
        public let buttons: [Button]
        public let changesAt: Int64?
        public let service: Service?
        /// The row that this one ends with. It stands directly above this one, or above others that end with it, too.
        public let parent: String?
        /// Stands between this row and those that end with it.
        public let below: SharedSentence?
    }

    /// What a permission is for. For a mark beside it, never for a decision.
    public enum Service: Decodable, Equatable, Sendable {
        case gitHub, plugin(id: String), other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = word == "github" ? .gitHub : .other(word)
                return
            }
            let tag = try SendingTag(decoder)
            self = tag.name == "plugin" ? .plugin(id: try tag.contents().field("id")) : .other(tag.word)
        }
    }

    public struct Line: Decodable, Equatable, ApprovalPayload {
        public let role: Role
        public let says: Reading
        public let leadsTo: String?
        public let reasons: [Reason]
    }

    public enum Role: Decodable, Equatable, Sendable {
        case scope, status, places, limits, ends, stands, warning, problem
        case other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "scope": .scope
            case "status": .status
            case "places": .places
            case "limits": .limits
            case "ends": .ends
            case "stands": .stands
            case "warning": .warning
            case "problem": .problem
            case let word: .other(word)
            }
        }
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        public let command: Command
        public let words: SharedSentence
        public let underWay: Bool
    }

    public enum Command: Decodable, Equatable, ApprovalPayload {
        case revoke, allowAgain, confirm(computer: String), other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "revoke": .revoke
                case "allow_again": .allowAgain
                default: .other(word)
                }
                return
            }
            let tag = try SendingTag(decoder)
            self = tag.name == "confirm" ? .confirm(computer: try tag.contents().field("computer")) : .other(tag.word)
        }
    }

    public struct ConfirmAll: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let count: UInt32
        public let heading: Heading
        public let button: SharedSentence
    }

    public struct ServiceRule: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let removable: Removable
    }

    public enum Removable: Decodable, Equatable, Sendable {
        case notOffered, offered(asksThePerson: Bool), underway, pending, removed, other(String)

        public init(from decoder: any Decoder) throws {
            if let word = try? decoder.singleValueContainer().decode(String.self) {
                self = switch word {
                case "not_offered": .notOffered
                case "underway": .underway
                case "pending": .pending
                case "removed": .removed
                default: .other(word)
                }
                return
            }
            let tag = try SendingTag(decoder)
            self = tag.name == "offered" ? .offered(asksThePerson: try tag.contents().field("asksThePerson")) : .other(tag.word)
        }
    }
}
