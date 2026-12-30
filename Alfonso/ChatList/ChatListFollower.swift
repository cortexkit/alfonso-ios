import Foundation
import OccipitalKit
import SubcFed

/// One chat as this phone holds and follows it, by the rules all of
/// CortexKit's apps share (`ChatFollow` in OccipitalKit), with the entries its
/// screen shows.
///
/// It says what to do and does none of it: `ChatListFeed` has the connection.
/// Not `Sendable`, like the library's own: it lives inside the feed's actor.
final class ChatListFollower {
    enum View: String, Sendable { case full, simple }

    /// A place in the chat to go to.
    enum Target: Equatable, Sendable {
        case entry(String)
        /// What a stored message became, by the message's name.
        case message(String)
        /// A call, or a message sent with one, by the call's key.
        case call(String)
    }

    /// Why a question failed.
    enum Trouble: Equatable, Sendable {
        case refused(code: String, message: String, detail: FedJSONValue?)
        /// The way to the computer went away.
        case routeDead
        /// A line for the log.
        case other(String)
    }

    enum Event: Equatable, Sendable {
        /// What the screen shows from now on, by the names of its first and
        /// last entry, or nil at the chat's end. A row that folds several
        /// entries counts with its oldest one at the top of the screen, and
        /// with its newest one at the bottom.
        /// `atEnd`: the screen goes along with what comes at the chat's end. `between` names what it has in sight, there
        /// too, so that a gap in it closes. Nil until the screen has shown any entry, which counts as the end.
        case shows(View, atEnd: Bool = false, between: ClosedNames?)
        case leaves
        /// Whether the chat may keep a subscription open, over which the
        /// computer tells of every change (a watch).
        case watch(Bool)
        case connection(Bool)
        case find(Target)
        /// A watch sent something. The first is the chat as it stands.
        case notice(UInt64)
        case ended(UInt64, Trouble?)
        case answer(UInt64)
        case failed(UInt64, Trouble)
        /// The time that `wakeAtMs` named has come.
        case tick
    }

    struct ClosedNames: Equatable, Sendable {
        let first: String
        let last: String
    }

    /// Something to ask the computer.
    struct Ask: Sendable {
        let id: UInt64
        /// Whether the person sees that it's missing.
        let isOnScreen: Bool
        let isWatch: Bool
        let method: String
        let members: [String: any Sendable]
    }

    enum Found: Equatable, Sendable {
        /// The name of the first entry that belongs to the target.
        case here(String)
        case gone
        case failed(Trouble)
    }

    struct Output: Sendable {
        var drop: [UInt64] = []
        var asks: [Ask] = []
        var found: Found?
        var wakeAtMs: UInt64?
        var log: [String] = []
        /// Something is to be drawn anew.
        var draws = false
    }

    /// Entries next to each other with nothing missing between them.
    struct Run: Equatable, Sendable {
        /// How many entries it has.
        let count: Int
        /// The first place it holds, or nil from the chat's first message on.
        let from: String?
        /// The first place behind it, or nil to the chat's end.
        let before: String?
        /// How many entries of its first turn stand above it, when known.
        let entriesAbove: Int?
    }

    struct End: Equatable, Sendable {
        let log: String
        let asOf: UInt64

        init?(_ raw: [String: Any]) {
            guard let log = raw["log"] as? String, let asOf = raw["asOf"] as? NSNumber else { return nil }
            (self.log, self.asOf) = (log, asOf.uint64Value)
        }
    }

    enum Failure: Error { case unreadable }

    /// How many entries an answer has at most, how near the screen's edge may
    /// come to what isn't held, and how many stay in memory.
    static let limits = (read: 60, ahead: 80, held: 3_000)

    private let chat: ChatFollow
    private(set) var view = View.full
    private(set) var entries: [ChatListEntry] = []
    private(set) var runs: [Run] = []
    /// The chat's own state: working, waiting, stopped, its model. Nil until
    /// the watch is open, because a kept one would be wrong by now.
    private(set) var state: ChatListState?
    /// The log of the chat and how far this copy of it is, while it's whole
    /// at the chat's end and the computer goes on telling.
    private(set) var end: End?
    /// Why nothing new comes at the moment.
    private(set) var trouble: Trouble?
    /// Why no app may read this chat.
    private(set) var refused: Trouble?
    /// The first entry that changed since `drawn` was called.
    private(set) var changedFrom: Int?

    /// `kept` is what `keep` gave earlier.
    init(kept: Data = Data()) throws {
        chat = try ChatFollow(kept: kept, read: Self.limits.read, ahead: Self.limits.ahead, held: Self.limits.held)
    }

    /// Takes in what happened. `body` is what a notice or an answer brought,
    /// as it came.
    func handle(_ event: Event, body: Data = Data(), nowMs: UInt64) throws -> Output {
        let text = try chat.handle(event.json, body: body, nowMs: nowMs)
        guard let raw = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { throw Failure.unreadable }
        var output = Output()
        output.drop = (raw["drop"] as? [NSNumber] ?? []).map(\.uint64Value)
        output.asks = try (raw["asks"] as? [[String: Any]] ?? []).map(Ask.init)
        output.found = try raw["found"].map(Found.init)
        output.wakeAtMs = (raw["wakeAtMs"] as? NSNumber)?.uint64Value
        output.log = raw["log"] as? [String] ?? []
        if let drawing = raw["drawing"] as? [String: Any] {
            try draw(drawing)
            output.draws = true
        }
        return output
    }

    func keep(mostEntries: Int, mostBytes: Int) -> Data {
        Data((try? chat.keep(mostEntries: mostEntries, mostBytes: mostBytes))?.utf8 ?? "".utf8)
    }

    /// The rows are drawn up to here.
    func drawn() { changedFrom = nil }

    private func draw(_ drawing: [String: Any]) throws {
        guard let view = (drawing["view"] as? String).flatMap(View.init),
              let runs = drawing["runs"] as? [[String: Any]] else { throw Failure.unreadable }
        if let cut = drawing["cut"] as? [String: Any] { try apply(cut) }
        self.view = view
        self.runs = runs.map(Run.init)
        guard self.runs.reduce(0, { $0 + $1.count }) == entries.count else { throw Failure.unreadable }
        if let raw = drawing["chat"] as? [String: Any] { state = ChatListState(raw) }
        end = (drawing["end"] as? [String: Any]).flatMap(End.init)
        trouble = try drawing["trouble"].map(Trouble.init)
        refused = try drawing["refused"].map(Trouble.init)
    }

    private func apply(_ cut: [String: Any]) throws {
        guard let from = cut["from"] as? Int, let gone = cut["gone"] as? Int,
              from >= 0, gone >= 0, from + gone <= entries.count,
              let rows = cut["rows"] as? [[String: Any]] else { throw Failure.unreadable }
        let new = try rows.map { row -> ChatListEntry in
            if let raw = row["entry"] as? [String: Any] {
                guard let entry = ChatListEntry(raw) else { throw Failure.unreadable }
                return entry
            }
            guard let same = row["same"] as? Int, (from..<from + gone).contains(same) else { throw Failure.unreadable }
            var entry = entries[same]
            if let more = row["more"] as? String { entry.words += more }
            return entry
        }
        entries.replaceSubrange(from..<from + gone, with: new)
        changedFrom = min(changedFrom ?? from, from)
    }
}

private extension ChatListFollower.Event {
    /// As `occipital.h` describes it at `occ_chat_follow_handle`.
    var json: String {
        let value: Any = switch self {
        case .shows(let view, let atEnd, let between):
            ["shows": ["view": view.rawValue, "atEnd": atEnd, "between": between.map { [$0.first, $0.last] } as Any? ?? NSNull()] as [String: Any]]
        case .leaves: "leaves"
        case .watch(let may): ["watch": may]
        case .connection(let isThere): ["connection": isThere]
        case .find(.entry(let name)): ["find": ["entry": name]]
        case .find(.message(let name)): ["find": ["message": name]]
        case .find(.call(let key)): ["find": ["call": key]]
        case .notice(let ask): ["notice": ask]
        case .ended(let ask, let trouble):
            ["ended": ["ask": ask, "failure": trouble?.json ?? NSNull()] as [String: Any]]
        case .answer(let ask): ["answer": ask]
        case .failed(let ask, let trouble): ["failed": ["ask": ask, "failure": trouble.json] as [String: Any]]
        case .tick: "tick"
        }
        let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}

private extension ChatListFollower.Trouble {
    var json: Any {
        switch self {
        case .refused(let code, let message, let detail):
            var refused: [String: Any] = ["code": code, "message": message]
            if let detail, let data = try? JSONEncoder().encode(detail) {
                refused["detail"] = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            }
            return ["refused": refused]
        case .routeDead: return "routeDead"
        case .other(let line): return ["other": line]
        }
    }

    init(_ raw: Any) throws {
        if raw as? String == "routeDead" { self = .routeDead; return }
        guard let raw = raw as? [String: Any] else { throw ChatListFollower.Failure.unreadable }
        if let refused = raw["refused"] as? [String: Any], let code = refused["code"] as? String {
            self = .refused(code: code, message: refused["message"] as? String ?? "",
                            detail: ManagementCallError.decodeDetail(refused["detail"]))
        } else if let line = raw["other"] as? String {
            self = .other(line)
        } else {
            throw ChatListFollower.Failure.unreadable
        }
    }
}

private extension ChatListFollower.Found {
    init(_ raw: Any) throws {
        if raw as? String == "gone" { self = .gone; return }
        guard let raw = raw as? [String: Any] else { throw ChatListFollower.Failure.unreadable }
        if let name = raw["here"] as? String { self = .here(name) }
        else if let trouble = raw["failed"] { self = .failed(try .init(trouble)) }
        else { throw ChatListFollower.Failure.unreadable }
    }
}

private extension ChatListFollower.Ask {
    init(_ raw: [String: Any]) throws {
        guard let id = raw["ask"] as? NSNumber, let method = raw["method"] as? String,
              let members = raw["members"] as? [String: Any] else { throw ChatListFollower.Failure.unreadable }
        self.id = id.uint64Value
        isOnScreen = raw["need"] as? String == "onScreen"
        isWatch = raw["watch"] as? Bool == true
        self.method = method
        self.members = try members.mapValues { value -> any Sendable in
            switch value {
            case let text as String: text
            case let names as [String]: names
            case let number as NSNumber: number.uint64Value
            default: throw ChatListFollower.Failure.unreadable
            }
        }
    }
}

private extension ChatListFollower.Run {
    init(_ raw: [String: Any]) {
        let stretch = raw["stretch"] as? [String: Any] ?? [:]
        self.init(count: raw["rows"] as? Int ?? 0, from: stretch["from"] as? String,
                  before: stretch["before"] as? String,
                  entriesAbove: (stretch["above"] as? [String: Any])?["entries"] as? Int)
    }
}
