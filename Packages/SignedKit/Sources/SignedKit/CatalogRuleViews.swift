import Foundation

extension CatalogRules {
    /// What stands on the page, with its rows.
    @dynamicMemberLookup public struct List: Equatable, ApprovalPayload {
        private let page: ListPage
        public let rows: [Row]
        public let inUseRows: [Row]

        init(page: ListPage, rows: [Row], inUseRows: [Row]) { (self.page, self.rows, self.inUseRows) = (page, rows, inUseRows) }

        public subscript<Part>(dynamicMember part: KeyPath<ListPage, Part>) -> Part { page[keyPath: part] }

        /// Only shelf headings are ordered here. The rules give the order of all rows.
        public func shelves(in locale: Locale = .current) -> [Shelf] {
            page.shelves.sorted { left, right in
                if left.code == "other" { return false }
                if right.code == "other" { return true }
                return left.heading.compare(right.heading, locale: locale) == .orderedAscending
            }
        }
    }

    /// The page as the rules write it. It names its rows by their numbers.
    public struct ListPage: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let search: SharedSentence
        public let inUse: SharedSentence
        public let find: SharedSentence
        public let `switch`: AutomaticUpdates?
        public let empty: SharedSentence?
        public let `public`: [SharedSentence]
        public let notes: [Note]
        public let tryAgain: SharedSentence?
        let rows: [UInt64]
        /// Index into the rows, in the order of the rules.
        public let top: Int?
        public let isReading: Bool
        public let pluginsOnly: Bool
        public let filter: Filter
        public let query: String
        let inUseRows: [UInt64]
        fileprivate let shelves: [Shelf]
    }

    public struct Shelf: Decodable, Equatable, ApprovalPayload {
        public let code: String
        public let title: SharedSentence
        public let count: Int?
        public let examples: Line?

        fileprivate var heading: String {
            // Category labels have only words, with no names or values to format.
            title.pieces.compactMap { if case let .words(text) = $0 { text } else { nil } }.joined()
        }
    }

    public struct AutomaticUpdates: Decodable, Equatable, ApprovalPayload {
        public let on: Bool?
        public let canTap: Bool
        public let seen: UInt64?
        public let title: SharedSentence
        public let status: SharedSentence?
        public let scope: SharedSentence
        public let access: SharedSentence
    }

    public struct Note: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let isChecking: Bool
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        public let key: PackageKey
        /// The picture's SHA-256, not its address or contents.
        public let picture: String?
        public let title: Line
        public let by: Publisher?
        public let summary: Line?
        public let detail: SharedSentence
        public let update: SharedSentence?
    }

    /// Only `ours` is an app sentence. Draw `own` and `prose` as plain text, never as Markdown.
    public enum Line: Decodable, Equatable, ApprovalPayload {
        case ours(SharedSentence), own(String), prose(Prose), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "ours": self = .ours(try tag.contents().field("words"))
            case "own": self = .own(try tag.contents().field("text"))
            case "prose": self = .prose(try tag.contents().field("prose"))
            default: self = .other(tag.word)
            }
        }
    }

    public struct Publisher: Decodable, Equatable, ApprovalPayload {
        public let name: Line
        public let certified: SharedSentence?
    }

    public struct Fact: Decodable, Equatable, ApprovalPayload {
        public let label: SharedSentence
        public let values: [Line]

        public init(label: SharedSentence, values: [Line]) { (self.label, self.values) = (label, values) }
    }

    public enum Package: Decodable, Equatable, ApprovalPayload {
        case page(PackagePage), missing(Missing), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "page": self = .page(try tag.read())
            case "missing": self = .missing(try tag.read())
            default: self = .other(tag.word)
            }
        }
    }

    public struct Missing: Decodable, Equatable, ApprovalPayload {
        public let key: PackageKey
        public let words: [SharedSentence]
    }

    public struct PackagePage: Decodable, Equatable, ApprovalPayload {
        public let key: PackageKey
        public let picture: String?
        public let title: Line
        public let name: Line
        public let kind: SharedSentence
        public let by: Publisher?
        public let version: SharedSentence?
        public let summary: Line?
        public let outside: SharedSentence?
        public let `public`: [SharedSentence]
        public let facts: [Fact]
        public let tools: Tools?
        public let button: Button
        public let onComputers: SharedSentence
        public let computers: [PackageComputer]
        public let users: Users?
        public let turnOn: TurnOn?
        public let remove: SharedSentence?
    }

    public enum Button: Decodable, Equatable, ApprovalPayload {
        case review(words: SharedSentence, tap: Tap?), checking(SharedSentence), not(SharedSentence), nothing, other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "review":
                let box = try tag.contents()
                self = .review(words: try box.field("words"), tap: try box.optional("tap"))
            case "checking": self = .checking(try tag.contents().field("words"))
            case "not": self = .not(try tag.contents().field("words"))
            case "nothing": self = .nothing
            default: self = .other(tag.word)
            }
        }
    }

    public struct Tap: Decodable, Equatable, ApprovalPayload {
        /// Send this version with the tap, not a version from a later read.
        public let version: UInt64
        public let command: Command
    }

    public struct TurnOn: Decodable, Equatable, ApprovalPayload {
        public let button: SharedSentence
        public let title: SharedSentence
    }

    public struct Tools: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let facts: [Fact]
        public let note: SharedSentence?
    }

    public struct Fonso: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: Line
    }

    public struct Users: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let fonsos: [Fonso]
        public let projects: [Line]
        public let computers: [SharedSentence]
        public let showAll: SharedSentence
    }

    public struct PackageComputer: Decodable, Equatable, ApprovalPayload {
        public let key: String
        public let name: SharedSentence
        public let state: SharedSentence
        public let standing: Standing
        public let seen: SharedSentence?
        public let trouble: SharedSentence?
        public let review: SharedSentence?
        public let tap: Tap?
        public let chosen: SharedSentence?
        public let versions: [Version]
        public let check: [UpdateCheck]
    }

    public struct UpdateCheck: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let whom: Line?
    }

    public struct Version: Decodable, Equatable, ApprovalPayload {
        public let version: Line
        public let title: Line?
        public let by: Publisher?
        public let selection: SharedSentence
        public let state: SharedSentence
        public let standing: Standing
        public let update: [SharedSentence]
        public let cameByItself: SharedSentence?
        public let needed: Needed?
        public let memory: [Line]
        public let github: [Fact]
        public let users: Users?
    }

    public enum Standing: Decodable, Equatable, ApprovalPayload {
        case ready, needsApproval, notReady, notAvailable, notInstalled, unknown, offline, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "ready": .ready
            case "needs_approval": .needsApproval
            case "not_ready": .notReady
            case "not_available": .notAvailable
            case "not_installed": .notInstalled
            case "unknown": .unknown
            case "offline": .offline
            case let word: .other(word)
            }
        }
    }

    public struct Needed: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let packages: [Line]
    }

    public struct Prose: Decodable, Equatable, ApprovalPayload {
        public let paragraphs: [Paragraph]
    }

    public struct Paragraph: Decodable, Equatable, ApprovalPayload {
        public let parts: [Part]
    }

    public enum Part: Decodable, Equatable, ApprovalPayload {
        case words(String), code(String), lookalike(String), other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "words": self = .words(try tag.contents().field("text"))
            case "code": self = .code(try tag.contents().field("text"))
            case "lookalike": self = .lookalike(try tag.contents().field("text"))
            default: self = .other(tag.word)
            }
        }
    }

    public struct Text: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let information: TextInformation
        public let lines: [TextLine]
        public let nextOffset: UInt64?
    }

    public struct TextLine: Decodable, Equatable, ApprovalPayload {
        /// Index into `TextInformation.files`, or nil for a program.
        public let file: Int?
        public let line: Paragraph
    }

    public struct TextInformation: Decodable, Equatable, ApprovalPayload {
        public let kind: String
        public let title: SharedSentence
        public let package: Line
        public let state: SharedSentence?
        public let loaded: SharedSentence?
        public let tryAgain: SharedSentence?
        public let language: Line?
        public let cut: SharedSentence?
        public let filesTitle: SharedSentence?
        public let files: [TextFile]
        public let usedBy: TextUsers?
    }

    public struct TextFile: Decodable, Equatable, ApprovalPayload {
        public let path: Line
        public let mark: SharedSentence
        public let before: Fact?
        public let after: Fact?
        public let lineCount: Int?
        public let noLines: SharedSentence?
    }

    public struct TextUsers: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let fonsos: [Fonso]
        public let showAll: SharedSentence
        public let note: SharedSentence?
    }
}
