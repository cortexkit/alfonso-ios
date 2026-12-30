import Foundation
import SignedCore

/// The shared list from all paired computers. One owner serializes calls; the list keeps only the fields the rules
/// need. The caller keeps its original rows and finds them again using the ids and computer keys in each reply.
public final class OneList {
    private let core: OpaquePointer?
    public private(set) var hasEnded: Bool
    public let savedWasRead: Bool

    public init(saved: String?, order: [String], chosen: String?) {
        guard let request = try? Bridge.encode(Start(saved: saved, dock: StartDock(order: order, chosen: chosen))) else {
            core = nil
            hasEnded = true
            savedWasRead = false
            return
        }
        let (handle, result): (OpaquePointer?, Result<Started, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_one_list_new($0, $1, reply) }
        }
        core = handle
        if case .success(let started) = result, handle != nil {
            hasEnded = false
            savedWasRead = started.savedWasRead
        } else {
            hasEnded = true
            savedWasRead = false
        }
    }

    deinit { rules_one_list_free(core) }

    /// Call before asking this computer for its questions. A zero reading carries no information about places.
    public func begins(computer: String) -> Int {
        let reading: Result<Reading, Refusal> = send(Begins(computer: computer), rules_one_list_begins)
        return (try? reading.get().reading) ?? 0
    }

    /// Send all the paired keys in pairing order. Omitting a part keeps the last answer; omitting a computer forgets it.
    public func hears(paired: [String], said: [Said]) -> News {
        let result: Result<News, Refusal> = send(Hears(paired: paired, said: said), rules_one_list_hears)
        switch result {
        case .success(let news): return news
        case .failure(.badRequest): return .refused
        case .failure: return .empty
        }
    }

    /// `now` is steady milliseconds. Pass nil for `shown` when all Fonsos pass the filter.
    public func dock(_ event: DockEvent, shown: [String]?, now: Int64) -> Dock {
        let result: Result<Dock, Refusal> = send(DockRequest(now: now, event: event, shown: shown), rules_one_list_dock)
        switch result {
        case .success(let dock): return dock
        case .failure(.badRequest): return .refused
        case .failure: return .empty
        }
    }

    private func send<Answer: Decodable>(
        _ value: some Encodable,
        _ call: (OpaquePointer?, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<SignedKitReply>) -> Void
    ) -> Result<Answer, Refusal> {
        guard !hasEnded else { return .failure(.unreadableReply) }
        guard let request = try? Bridge.encode(value) else { return .failure(.badRequest(part: "encoding")) }
        let (_, result): (Void, Result<Answer, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { call(core, $0, $1, reply) }
        }
        switch result {
        case .success, .failure(.badRequest): break
        case .failure: hasEnded = true
        }
        return result
    }

    private struct Start: Encodable { let saved: String?; let dock: StartDock }
    private struct StartDock: Encodable { let order: [String]; let chosen: String? }
    private struct Started: Decodable { let savedWasRead: Bool }
    private struct Begins: Encodable { let computer: String }
    private struct Reading: Decodable { let reading: Int }
    private struct Hears: Encodable { let paired: [String]; let said: [Said] }
    private struct DockRequest: Encodable { let now: Int64; let event: DockEvent; let shown: [String]? }
}

extension OneList {
    public struct Said: Encodable, Equatable, Sendable {
        public let computer: String
        public let part: Part

        public init(computer: String, part: Part) {
            self.computer = computer
            self.part = part
        }

        public enum Part: Equatable, Sendable {
            case box(String?)
            case names(logPosition: Int64, fonsos: [String])
            case running([Run])
            case places([Place])
            case questions(reading: Int?, rows: [Question])
            case approvals([Approval])
            case rooms([Room])
            case silent(Int64?)
        }

        private enum CodingKeys: String, CodingKey {
            case computer, box, names, running, places, questions, approvals, rooms, silent
        }
        private struct Names: Encodable { let logPosition: Int64; let fonsos: [String] }
        private struct Questions: Encodable { let reading: Int?; let rows: [Question] }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(computer, forKey: .computer)
            switch part {
            case .box(let box): try container.encode(box, forKey: .box)
            case .names(let logPosition, let fonsos):
                try container.encode(Names(logPosition: logPosition, fonsos: fonsos), forKey: .names)
            case .running(let rows): try container.encode(rows, forKey: .running)
            case .places(let rows): try container.encode(rows, forKey: .places)
            case .questions(let reading, let rows):
                try container.encode(Questions(reading: reading, rows: rows), forKey: .questions)
            case .approvals(let rows): try container.encode(rows, forKey: .approvals)
            case .rooms(let rows): try container.encode(rows, forKey: .rooms)
            case .silent(let since): try container.encode(since, forKey: .silent)
            }
        }
    }

    public enum Board: String, Encodable, Equatable, Sendable { case blocked, working, other }

    public struct Run: Encodable, Equatable, Sendable {
        public let fonso: String
        public let running: Bool
        public let board: Board?
        public let questions: UInt32?
        public let active: Int64?

        public init(fonso: String, running: Bool, board: Board?, questions: UInt32?, active: Int64?) {
            self.fonso = fonso
            self.running = running
            self.board = board
            self.questions = questions
            self.active = active
        }
    }

    public enum PlaceStatus: Encodable, Equatable, Sendable {
        case heldHere, heldElsewhere, archived, unclaimed
        case other(String)

        public func encode(to encoder: Encoder) throws {
            let word: String = switch self {
            case .heldHere: "held_here"
            case .heldElsewhere: "held_elsewhere"
            case .archived: "archived"
            case .unclaimed: "unclaimed"
            case .other(let word): word
            }
            var container = encoder.singleValueContainer()
            try container.encode(word)
        }
    }

    public struct Place: Encodable, Equatable, Sendable {
        public let fonso: String
        public let status: PlaceStatus
        public let known: Bool
        public let stale: Bool
        public let epoch: Int64
        public let holderBox: String?
        public let holderName: String?

        public init(fonso: String, status: PlaceStatus, known: Bool, stale: Bool, epoch: Int64,
                    holderBox: String?, holderName: String?) {
            self.fonso = fonso
            self.status = status
            self.known = known
            self.stale = stale
            self.epoch = epoch
            self.holderBox = holderBox
            self.holderName = holderName
        }
    }

    public struct Question: Encodable, Equatable, Sendable {
        public let id: String
        public let revision: Int64
        public let asker: String?
        public let head: String?
        public let stops: Bool
        public let readable: Bool
        public let counts: Bool
        public let askedAt: Int64?

        public init(id: String, revision: Int64, asker: String?, head: String?, stops: Bool,
                    readable: Bool, counts: Bool, askedAt: Int64?) {
            self.id = id
            self.revision = revision
            self.asker = asker
            self.head = head
            self.stops = stops
            self.readable = readable
            self.counts = counts
            self.askedAt = askedAt
        }
    }

    public struct Approval: Encodable, Equatable, Sendable {
        public let id: String
        public let round: Int64?
        public let fonso: String?
        public let stops: Bool
        public let readable: Bool
        public let counts: Bool

        public init(id: String, round: Int64?, fonso: String?, stops: Bool, readable: Bool, counts: Bool) {
            self.id = id
            self.round = round
            self.fonso = fonso
            self.stops = stops
            self.readable = readable
            self.counts = counts
        }
    }

    public struct Room: Encodable, Equatable, Sendable {
        public let id: String
        public let headSeq: UInt64
        public let active: Int64?

        public init(id: String, headSeq: UInt64, active: Int64?) {
            self.id = id
            self.headSeq = headSeq
            self.active = active
        }
    }

    public enum DockEvent: Encodable, Equatable, Sendable {
        case rows, filter
        case answered(all: Bool)
        case touched(on: Bool)
        case front(away: Int64)
        case chosen(fonso: String)

        private enum Members: Encodable {
            case answered(all: Bool), touched(on: Bool), front(away: Int64), chosen(fonso: String)
        }

        public func encode(to encoder: Encoder) throws {
            switch self {
            case .rows, .filter:
                var container = encoder.singleValueContainer()
                try container.encode(self == .rows ? "rows" : "filter")
            case .answered(let all): try Members.answered(all: all).encode(to: encoder)
            case .touched(let on): try Members.touched(on: on).encode(to: encoder)
            case .front(let away): try Members.front(away: away).encode(to: encoder)
            case .chosen(let fonso): try Members.chosen(fonso: fonso).encode(to: encoder)
            }
        }
    }

    public struct News: Decodable, Equatable, Sendable {
        public let changed: [String]
        public let fonsos: [Fonso]?
        public let questions: [QuestionRow]?
        public let approvals: [ApprovalRow]?
        public let rooms: [RoomRow]?
        public let bell: Bell?
        public let saved: String?
        public private(set) var wasRefused = false

        private enum CodingKeys: String, CodingKey { case changed, fonsos, questions, approvals, rooms, bell, saved }
        fileprivate static let empty = News(
            changed: [], fonsos: nil, questions: nil, approvals: nil, rooms: nil, bell: nil, saved: nil
        )
        fileprivate static let refused = News(
            changed: [], fonsos: nil, questions: nil, approvals: nil, rooms: nil, bell: nil, saved: nil, wasRefused: true
        )
    }

    public struct Fonso: Decodable, Equatable, Sendable {
        public let fonso: String
        public let nameFrom: String
        public let at: Location
        public let epoch: Int64?
        public let runsOn: String?
        public let placeFrom: String?
        public let silentSince: Int64?
        public let badge: Badge
    }

    public enum Location: Decodable, Equatable, Sendable {
        case on(String), notRunning, archived, elsewhere(name: String?, notPaired: Bool), unknown
        case other(String)

        private enum CodingKeys: String, CodingKey { case on, elsewhere }
        private struct Elsewhere: Decodable { let name: String?; let notPaired: Bool }

        public init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let word = try? single.decode(String.self) {
                self = switch word {
                case "not_running": .notRunning
                case "archived": .archived
                case "unknown": .unknown
                default: .other(word)
                }
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.on) {
                self = .on(try container.decode(String.self, forKey: .on))
            } else {
                let elsewhere = try container.decode(Elsewhere.self, forKey: .elsewhere)
                self = .elsewhere(name: elsewhere.name, notPaired: elsewhere.notPaired)
            }
        }
    }

    public struct Badge: Decodable, Equatable, Sendable {
        public let waiting: UInt32
        public let stopping: UInt32
        public let exact: Bool
    }

    public struct QuestionRow: Decodable, Equatable, Sendable {
        public let question: String
        public let computer: String
        public let silentSince: Int64?
        public let listed: Bool
        public let fonso: String?
        public let revision: Int64
        public let stops: Bool
        public let readable: Bool
        public let counts: Bool
    }

    public struct ApprovalRow: Decodable, Equatable, Sendable {
        public let computer: String
        public let id: String
        public let round: Int64?
        public let silentSince: Int64?
        public let fonso: String?
        public let stops: Bool
        public let readable: Bool
        public let counts: Bool
    }

    public struct RoomRow: Decodable, Equatable, Sendable {
        public let room: String
        public let computer: String
        public let silentSince: Int64?
        public let headSeq: UInt64
    }

    public struct Bell: Decodable, Equatable, Sendable {
        public let silent: [Silent]
        public let nothingWaits: Bool
        public let questionsMayBeMissing: Bool
        public let namesRead: Bool

        public struct Silent: Decodable, Equatable, Sendable {
            public let computer: String
            public let since: Int64
        }
    }

    public struct Dock: Decodable, Equatable, Sendable {
        public let order: [String]?
        public let chosen: String?
        public let remember: String?
        public let wakeAt: Int64?
        public private(set) var wasRefused = false

        private enum CodingKeys: String, CodingKey { case order, chosen, remember, wakeAt }
        fileprivate static let empty = Dock(order: nil, chosen: nil, remember: nil, wakeAt: nil)
        fileprivate static let refused = Dock(order: nil, chosen: nil, remember: nil, wakeAt: nil, wasRefused: true)
    }
}
