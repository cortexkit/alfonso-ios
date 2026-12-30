import Foundation

extension CatalogRules {
    public struct Now: Encodable, Equatable, Sendable {
        public let steady: Int64
        public let real: Int64
        public let lasting: Int64

        /// Steady time runs through sleep, real time is Unix time, and lasting time measures the age of saved requests.
        public init(steady: Int64, real: Int64, lasting: Int64) {
            self.steady = steady
            self.real = real
            self.lasting = lasting
        }
    }

    public struct Start: Encodable, Equatable, ApprovalPayload {
        public let now: Now
        public let computers: [Computer]
        public let lists: [StoredList]
        public let records: [StoredRecord]
        public let app: App

        public init(now: Now, computers: [Computer], lists: [StoredList] = [], records: [StoredRecord] = [], app: App = .init()) {
            self.now = now
            self.computers = computers
            self.lists = lists
            self.records = records
            self.app = app
        }
    }

    public struct App: Encodable, Equatable, Sendable {
        public let languages: [String]
        public let device: PermissionRules.Device
        public let check: ApprovalMachine.App.Check

        public init(languages: [String] = Locale.preferredLanguages, device: PermissionRules.Device = .iPhone,
                    check: ApprovalMachine.App.Check = .screenLock) {
            self.languages = languages
            self.device = device
            self.check = check
        }
    }

    public struct StoredList: Encodable, Equatable, ApprovalPayload {
        public let name: String
        public let bytes: Data
        public init(name: String, bytes: Data) { self.name = name; self.bytes = bytes }
    }

    public struct StoredRecord: Encodable, Equatable, ApprovalPayload {
        public let key: String
        public let record: String
        public init(key: String, record: String) { self.key = key; self.record = record }
    }

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let key: String
        public let name: String
        public let machine: String?
        public let modules: [Named]

        public init(key: String, name: String, machine: String? = nil, modules: [Named] = []) {
            self.key = key
            self.name = name
            self.machine = machine
            self.modules = modules
        }
    }

    public struct Named: Encodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    /// The registry's kind and exact name, never a package's display title.
    public struct PackageKey: Codable, Hashable, ApprovalPayload {
        public let kind: String
        public let name: String
        public init(kind: String, name: String) { self.kind = kind; self.name = name }
    }

    public enum Filter: String, Codable, Equatable, Sendable {
        case all, plugins, skills, flows, personas, abilities
        case memoryPacks = "memory_packs"
    }

    public enum Command: Codable, Equatable, ApprovalPayload {
        case button
        case approval(computer: String)
        case underWay(computer: String, change: InstallChange)
        case other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.word {
            case "button": self = .button
            case "approval": self = .approval(computer: try tag.contents().field("computer"))
            case "under_way":
                let box = try tag.contents()
                self = .underWay(computer: try box.field("computer"), change: try box.field("change"))
            default: self = .other(tag.word)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .button: try ApprovalFields().tagged("button", to: encoder)
            case let .approval(computer): try ApprovalFields(("computer", computer)).tagged("approval", to: encoder)
            case let .underWay(computer, change):
                try ApprovalFields(("computer", computer), ("change", change)).tagged("under_way", to: encoder)
            case .other:
                throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Unknown catalog command"))
            }
        }
    }

    public typealias ReadEnd = PermissionRules.ReadEnd

    public enum FetchEnd: Encodable, Equatable, ApprovalPayload {
        case answer(status: UInt16, body: Data)
        case noAnswer
    }

    public enum CallEnd: Encodable, Equatable, ApprovalPayload {
        case answer(body: Data)
        case refused(code: String, detail: Data? = nil)
        case notSent, notKnown, notStored, done
    }

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case computers(computers: [Computer])
        case names(fonsos: [Named], projects: [Named])
        case sessionUp(computer: String), sessionDown(computer: String)
        case offers(computer: String, review: Bool, `switch`: Bool)
        case opens, closes, tryAgain
        case looks(filter: Filter, search: String, top: PackageKey?)
        case mustRead(computer: String)
        case restore(name: String, bytes: Data)
        case fetched(id: UInt64, end: FetchEnd)
        /// `asked` is the send time on the steady clock; `clockAhead` is relative to the phone's real clock.
        case heard(id: UInt64, end: ReadEnd, asked: Int64, clockAhead: Int64?)
        case noticed(id: UInt64, body: Data), watchEnded(id: UInt64)
        case tapSwitch(seen: UInt64, on: Bool, requestKey: String)
        case ended(id: UInt64, end: CallEnd)
        case packageOpens(key: PackageKey), packageCloses(key: PackageKey)
        case open(key: PackageKey, version: UInt64, command: Command)
        case closeSheet
        case yes(version: UInt64, choices: UInt64, review: String, digest: String, key: String)
        case choose(version: UInt64, list: String, choice: String, on: Bool)
        case tickAccess(version: UInt64, package: String, on: Bool)
        case rowsWereRead(id: UInt64)
        case readTicksAgain, checkAgain
        case openSource(version: UInt64, package: String)
        case openFiles(version: UInt64, package: String)
        case readAgain, closeText
        case signing(computer: String, place: ApprovalMachine.Computers, signing: ApprovalMachine.SigningHere)
        case signed(id: UInt64, end: ApprovalMachine.SignEnd)
        case found(key: String, bytes: Data?)
        case kept(key: String), notKept(key: String)
        case tick
    }
}
