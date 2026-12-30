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

        public init(languages: [String] = Locale.preferredLanguages, device: PermissionRules.Device = .iPhone) {
            self.languages = languages
            self.device = device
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
    public struct PackageKey: Codable, Equatable, ApprovalPayload {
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
        case found(key: String, bytes: Data?)
        case kept(key: String), notKept(key: String)
        case tick
    }
}
