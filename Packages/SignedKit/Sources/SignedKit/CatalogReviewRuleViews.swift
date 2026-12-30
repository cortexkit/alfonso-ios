extension CatalogRules {
    public struct Sheet: Decodable, Equatable, ApprovalPayload {
        public let version: UInt64
        public let choices: UInt64
        public let key: PackageKey
        public let change: InstallChange
        public let computer: String
        public let reviewID: String?
        public let reviewDigest: String?
        public let title: SharedSentence
        public let package: Line
        public let name: Line
        public let state: [SharedSentence]
        public let isBusy: Bool
        public let about: [Line]
        /// A computer's name and what it says is installed there.
        public let computers: [ReviewPair<SharedSentence, SharedSentence>]
        public let news: SharedSentence?
        public let changed: Changed?
        public let access: [Access]
        public let onlyHere: [OnlyHere]
        public let ticks: Ticks?
        public let yes: Yes?
        public let end: SharedSentence?
        public let checkAgain: SharedSentence?
        public let close: SharedSentence

        public let choosing: [Choosing]
        public let choicesAreFixed: Bool
        public let isReviewing: Bool
        public let ticksAllow: ApprovalMachine.TicksAllow?
        public let rows: ApprovalMachine.Rows?
        public let pale: ApprovalMachine.Pale?
        public let canSayYes: Bool
        public let waitsForTheEnd: Bool
        /// Steady-clock deadlines for page actions, the yes, and expiry, respectively.
        public let readyAt: Int64
        public let yesReadyAt: Int64
        public let endsAt: Int64?
        public let textID: UInt64?
    }

    public struct Changed: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let title: SharedSentence
        /// The exact package name and the aspects that changed.
        public let packages: [ReviewPair<Line, [SharedSentence]>]
    }

    public struct Access: Decodable, Equatable, ApprovalPayload {
        public let version: UInt64
        public let package: String
        public let title: SharedSentence
        public let rights: [Right]
        public let allow: SharedSentence
        public let ticked: Bool
    }

    public struct Right: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let exact: [String]
    }

    public struct OnlyHere: Decodable, Equatable, ApprovalPayload {
        public let list: String
        public let id: String
        public let words: SharedSentence
    }

    public struct Ticks: Decodable, Equatable, ApprovalPayload {
        public let words: ApprovalWords.Ticks
        public let count: SharedSentence?
        public let tooMany: [SharedSentence]
    }

    public struct Yes: Decodable, Equatable, ApprovalPayload {
        public let button: SharedSentence
        public let isVerifying: Bool
        public let whyNot: SharedSentence?
        public let scroll: SharedSentence?
        public let asksOnceMore: SharedSentence?
    }

    public struct Choosing: Decodable, Equatable, ApprovalPayload {
        public let list: String
        public let chosen: [String]
        public let onlyHere: [String]
    }

    public struct Review: Decodable, Equatable, ApprovalPayload {
        public let tabs: [SharedSentence]
        public let summary: Line?
        public let notes: [SharedSentence]
        public let notChecked: NotChecked?
        public let flaws: [SharedSentence]
        public let outside: Outside?
        public let noMoreAccess: SharedSentence?
        public let packages: [ReviewPackage]
        public let sections: [ReviewSection]
        public let signIns: SignIns?
        public let choices: [Choices]
        public let noNotes: SharedSentence?
        public let usedBy: TextUsers?
    }

    public struct NotChecked: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let lines: [SharedSentence]
    }

    public struct Outside: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let packages: [Line]
    }

    public struct ReviewPackage: Decodable, Equatable, ApprovalPayload {
        public let key: PackageKey
        public let change: PackageChange
        public let isSubject: Bool
        public let title: Line
        public let name: Line
        public let kind: SharedSentence
        public let by: Publisher
        public let version: SharedSentence
        public let status: SharedSentence
        public let approval: SharedSentence?
        public let parents: [SharedSentence]
        public let summary: Line?
        public let skills: Fact?
        public let checksum: Fact?
        public let flow: Flow?
        public let plugin: Plugin?
        public let notes: ReviewNotes?
        public let compare: Compare?
        public let sourceTap: TextTap?
    }

    public enum PackageChange: Decodable, Equatable, ApprovalPayload {
        case added, present, updated, removed, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "added": .added
            case "present": .present
            case "updated": .updated
            case "removed": .removed
            case let word: .other(word)
            }
        }
    }

    public struct TextTap: Decodable, Equatable, ApprovalPayload {
        public let version: UInt64
        public let package: String
    }

    public struct Compare: Decodable, Equatable, ApprovalPayload {
        public let words: SharedSentence
        public let whyNot: SharedSentence?
        public let tap: TextTap?
    }

    public struct ReviewNotes: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let by: SharedSentence
        /// A version and the publisher's points about it.
        public let versions: [ReviewPair<Line, [Prose]>]
        public let missing: SharedSentence?
    }

    public struct Flow: Decodable, Equatable, ApprovalPayload {
        public let purpose: Line?
        public let warnings: [Line]
        public let canRead: Fact
        public let canChange: Fact
        /// Headings and values written by the publisher.
        public let more: [ReviewPair<Line, Line>]
        public let changes: [ReviewChange]
        public let access: [SharedSentence]
        public let news: Fact?
        public let details: SharedSentence
        public let account: [Fact]
        public let source: SharedSentence
    }

    public struct ReviewChange: Decodable, Equatable, ApprovalPayload {
        public let title: Line
        public let name: Line?
        public let mark: SharedSentence
        public let before: Fact?
        public let after: Fact?
        public let also: [SharedSentence]
    }

    public struct Plugin: Decodable, Equatable, ApprovalPayload {
        public let warnings: [Line]
        public let service: ReviewService?
        public let noService: SharedSentence?
        public let signIns: Fact?
        public let scopes: Scopes?
        /// A heading and the changes it introduces.
        public let changes: ReviewPair<SharedSentence, [ReviewChange]>?
        public let keepsAccess: SharedSentence?
    }

    public struct ReviewService: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let name: Line
        public let address: Fact
        public let tools: [Fact]
        public let toolsNote: SharedSentence?
    }

    public struct Scopes: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let rows: [Scope]
        public let note: SharedSentence
    }

    public struct Scope: Decodable, Equatable, ApprovalPayload {
        public let title: Line
        public let scope: Line
        public let mark: SharedSentence?
    }

    public struct ReviewSection: Decodable, Equatable, ApprovalPayload {
        public let title: Line
        public let packages: [SharedSentence]
        public let text: Prose
    }

    public struct SignIns: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        /// Each sign-in's name and the packages that need it.
        public let rows: [ReviewPair<Line, [SharedSentence]>]
        public let note: SharedSentence
    }

    public struct Choices: Decodable, Equatable, ApprovalPayload {
        public let key: String
        public let title: Line
        public let packages: [SharedSentence]
        public let note: Line?
        public let options: [Option]
        public let limit: SharedSentence
    }

    public struct Option: Decodable, Equatable, ApprovalPayload {
        public let id: String
        public let title: Line
        public let mark: Line?
        public let version: UInt64
        public let list: String
    }

    public struct ReviewPair<First: Decodable & Equatable & Sendable, Second: Decodable & Equatable & Sendable>:
        Decodable, Equatable, ApprovalPayload {
        public let first: First
        public let second: Second

        public init(from decoder: any Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            first = try pair.decode(First.self)
            second = try pair.decode(Second.self)
            guard pair.isAtEnd else {
                throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Expected two review values")
            }
        }
    }

    /// Checked sign-in facts for calls to the reviewing computer. Draw `Review.signIns` instead.
    public struct Needs: Decodable, Equatable, ApprovalPayload {
        public let version: UInt64
        public let computer: String
        public let reviewID: String
        public let reviewDigest: String
        public let endsAt: Int64?
        public let signIns: [NeededSignIn]
    }

    public struct NeededSignIn: Decodable, Equatable, ApprovalPayload {
        public let provider: String
        public let address: String?
        /// Where a key for it has to go. Without one no key can be given from here.
        public let reference: String?
        public let packages: [NeededPackage]
    }

    public struct NeededPackage: Decodable, Equatable, ApprovalPayload {
        public let kind: String
        public let name: String
        public let version: String
    }

    public struct UnderWay: Decodable, Equatable, ApprovalPayload {
        public let computer: String
        public let change: InstallChange
        public let isInstalling: Bool
        public let isSaved: Bool
        public let title: SharedSentence
        public let state: SharedSentence
        public let tap: Tap
    }

    public enum InstallChange: Codable, Equatable, ApprovalPayload {
        case add, update, approveHere, other(String)

        public init(from decoder: any Decoder) throws {
            self = switch try decoder.singleValueContainer().decode(String.self) {
            case "add": .add
            case "update": .update
            case "approve_here": .approveHere
            case let word: .other(word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            let word = switch self {
            case .add: "add"
            case .update: "update"
            case .approveHere: "approve_here"
            case let .other(word): word
            }
            var value = encoder.singleValueContainer()
            try value.encode(word)
        }
    }
}
