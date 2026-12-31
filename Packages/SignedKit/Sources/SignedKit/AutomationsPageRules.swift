import Foundation
import SignedCore

/// What stands where on the page of automations, and its words. All Alfonso apps for phones share them (the crate `automations-page` of
/// github.com/cortexkit/alfonso-rules).
///
/// Hand in the automations of all computers once for each new answer. A page is then asked for when somebody types or filters, when the
/// phone's time zone changes, and at the page's own ``Page/changesAt``. Its calls must not overlap.
public final class AutomationsPageRules {
    private let core: OpaquePointer
    /// The words that don't depend on what's there.
    public let words: Words
    private var clock: [Turn] = []
    private var clockFor: (zone: TimeZone, span: ClosedRange<Int64>)?

    public init(languages: [String], automations: [Automation]) throws(Refusal) {
        struct Start: Encodable { let languages: [String], all: [Automation] }
        let request = try Bridge.encode(Start(languages: languages, all: automations))
        let (core, words): (OpaquePointer?, Result<Words, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_automations_new($0, $1, reply) }
        }
        guard let core else { throw .unreadableReply }
        self.core = core
        do { self.words = try words.get() } catch { rules_automations_free(core); throw error }
        times = automations.compactMap(\.nextRunAt)
    }

    deinit { rules_automations_free(core) }

    private var times: [Int64]

    /// A newer answer of the computers.
    public func take(_ automations: [Automation]) {
        struct All: Encodable { let all: [Automation] }
        struct Event: Encodable { let automations: All }
        struct Nothing: Decodable {}
        guard let request = try? Bridge.encode(Event(automations: All(all: automations))) else { return }
        let _: Result<Nothing, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_automations_handle(core, $0, $1, reply) }
        }.1
        (times, clockFor) = (automations.compactMap(\.nextRunAt), nil)
    }

    /// The main page, or what was found as soon as something is typed.
    public func main(_ asked: Asked, now: Date, zone: TimeZone) -> Main? {
        switch show(asked, .main, now, zone) {
        case .page(let page): .page(page)
        case .found(let found): .found(found)
        default: nil
        }
    }

    /// The page of a kind. Nil when there isn't an automation of it any more.
    public func kind(_ id: String, _ asked: Asked, now: Date, zone: TimeZone) -> KindPage? {
        guard case .kind(let page) = show(asked, .kind(id: id), now, zone) else { return nil }
        return page
    }

    public func paused(_ asked: Asked, now: Date) -> [String] {
        guard case .paused(let keys) = show(asked, .paused, now, .gmt) else { return [] }
        return keys
    }

    /// “Last 20 runs” and “3 failed”.
    public func runs(count: Int, failed: Int) -> Runs? {
        guard case .runs(let runs) = ask(.runs(count: UInt64(clamping: count), failed: UInt64(clamping: failed))) else { return nil }
        return runs
    }

    private func show(_ asked: Asked, _ page: Where, _ now: Date, _ zone: TimeZone) -> Answer? {
        let now = Int64((now.timeIntervalSince1970 * 1_000).rounded(.down))
        return ask(.show(asked: asked, now: now, clock: turns(of: zone, around: now), page: page))
    }

    private func ask(_ question: Question) -> Answer? {
        guard let request = try? Bridge.encode(question) else { return nil }
        let answer: Result<Answer, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_automations_ask(core, $0, $1, reply) }
        }.1
        return try? answer.get()
    }

    // MARK: The person's clock

    /// How far the clock is ahead of Greenwich from a moment on.
    private struct Turn: Encodable { let from: Int64, seconds: Int32 }

    /// The zone's offsets from some days before now to some days after the last time that can be drawn. A page asks on each letter, so they're kept.
    private func turns(of zone: TimeZone, around now: Int64) -> [Turn] {
        if let clockFor, clockFor.zone == zone, clockFor.span.contains(now) { return clock }
        let day: Int64 = 86_400_000
        // Beyond some years nobody knows a zone's rules, and each year has two turns.
        let last = min(max(now, times.max() ?? now), now + 20 * 366 * day) + 3 * day
        let first = max(min(now, times.min() ?? now), now - 2 * 366 * day) - 3 * day
        func date(_ at: Int64) -> Date { Date(timeIntervalSince1970: Double(at) / 1_000) }
        var turns = [Turn(from: first, seconds: Int32(zone.secondsFromGMT(for: date(first))))]
        var at = date(first)
        while let next = zone.nextDaylightSavingTimeTransition(after: at), next > at, next < date(last), turns.count < 200 {
            turns.append(Turn(from: Int64(next.timeIntervalSince1970 * 1_000), seconds: Int32(zone.secondsFromGMT(for: next))))
            at = next
        }
        (clock, clockFor) = (turns, (zone, (now - day)...(now + 2 * day)))
        return turns
    }

    // MARK: What goes in

    public struct Automation: Encodable, Equatable, Sendable {
        public struct Kind: Encodable, Equatable, Sendable {
            public let id: String, title: String?, line: String?
            public init(id: String, title: String?, line: String?) { (self.id, self.title, self.line) = (id, title, line) }
        }

        public struct Fonso: Encodable, Equatable, Sendable {
            public let id: String, name: String?, workspace: String?
            public init(id: String, name: String?, workspace: String?) { (self.id, self.name, self.workspace) = (id, name, workspace) }
        }

        public struct Run: Encodable, Equatable, Sendable {
            public let at: Int64, failed: Bool
            public init(at: Int64, failed: Bool) { (self.at, self.failed) = (at, failed) }
        }

        public enum Stands: Encodable, Equatable, Sendable {
            case on
            /// The person or its Fonso turned it off.
            case paused
            /// It's off, and nobody chose that.
            case off(need: Need)
            /// A state that this app doesn't know. It may be running.
            case unknown
        }

        public let key: String
        public var name: String
        public var line: String?
        public var purpose: String?
        public var kind: Kind?
        public var fonso: Fonso?
        /// Whether it reaches all Fonsos and not only its own. No filter hides it then.
        public var reachesEveryone: Bool
        public var computer: String
        public var values: [String]
        public var stands: Stands
        /// What it needs from the person although it's on. That its last run failed is said by `lastRun`.
        public var needs: Need?
        public var heldByReview: Bool
        public var lastRun: Run?
        public var nextRunAt: Int64?
        public var runsOnce: Bool

        public init(key: String, name: String, line: String? = nil, purpose: String? = nil, kind: Kind? = nil, fonso: Fonso? = nil,
                    reachesEveryone: Bool = false, computer: String,
                    values: [String] = [], stands: Stands, needs: Need? = nil, heldByReview: Bool = false, lastRun: Run? = nil,
                    nextRunAt: Int64? = nil, runsOnce: Bool = false) {
            (self.key, self.name, self.line, self.purpose, self.kind, self.fonso, self.computer) = (key, name, line, purpose, kind, fonso, computer)
            self.reachesEveryone = reachesEveryone
            (self.values, self.stands, self.needs, self.heldByReview) = (values, stands, needs, heldByReview)
            (self.lastRun, self.nextRunAt, self.runsOnce) = (lastRun, nextRunAt, runsOnce)
        }

        private enum CodingKeys: String, CodingKey {
            case key, name, line, purpose, kind, fonso, reachesEveryone, computer, values, stands, needs, heldByReview, lastRun, nextRunAt, runsOnce
        }
    }

    public enum Need: String, Codable, Sendable, CaseIterable {
        case approval, updateApproval = "update_approval", key, signIn = "sign_in", runFailed = "run_failed", decision
        case stoppedByComputer = "stopped_by_computer", stoppedByMove = "stopped_by_move"
    }

    /// What the person looks for. In the filter an empty list lets everything through.
    public struct Asked: Encodable, Equatable, Sendable {
        public var typed: String
        public var fonsos: [String]
        public var workspaces: [String]

        public init(typed: String = "", fonsos: [String] = [], workspaces: [String] = []) {
            (self.typed, self.fonsos, self.workspaces) = (typed, fonsos, workspaces)
        }
    }

    private enum Where: Encodable { case main, paused, kind(id: String) }

    private enum Question: Encodable {
        case show(asked: Asked, now: Int64, clock: [Turn], page: Where)
        case runs(count: UInt64, failed: UInt64)
    }

    // MARK: What comes back

    public struct Words: Decodable, Equatable, Sendable {
        public let needsYou, running, pausedHeading, today, tomorrow, later, runs: SharedSentence
        public let paused, pausedList, removedList, canSetUp, nothingYet, allFine, neverRan: SharedSentence
    }

    public enum Main: Equatable, Sendable {
        case page(Page)
        case found(Found)
    }

    /// How many aren't on a page, and why.
    public struct LeftOut: Decodable, Equatable, Sendable { public let filter, search, review: Int }

    public struct Page: Decodable, Equatable, Sendable {
        public enum NeedRow: Decodable, Equatable, Sendable {
            case one(key: String, need: Need)
            /// More than two of one kind for the same reason.
            case several(kind: String, title: String, need: Need, line: SharedSentence)
        }

        public enum RunRow: Decodable, Equatable, Sendable {
            case one(key: String)
            /// Its author's short line, or when the next of them runs.
            case kind(kind: String, title: String, count: Int, line: String?, next: SharedSentence?)
        }

        public let needs: [NeedRow]
        public let running: [RunRow]
        public let paused: Int
        /// There isn't a single automation, whatever the filter hides.
        public let isEmpty: Bool
        public let leftOut: LeftOut
        public let changesAt: Int64?
    }

    public struct Found: Decodable, Equatable, Sendable {
        public struct Row: Decodable, Equatable, Sendable {
            public let key: String
            public let says: String?
            public let isPaused: Bool
        }

        public let rows: [Row]
        public let leftOut: LeftOut
    }

    public struct KindPage: Decodable, Equatable, Sendable {
        public enum About: Decodable, Equatable, Sendable {
            /// A whole purpose. It can be long.
            case purpose(text: String)
            /// A short line with nothing more behind it.
            case line(text: String)
        }

        public struct Due: Decodable, Equatable, Sendable {
            public let key: String
            public let moment: SharedSentence
        }

        public enum Others: Decodable, Equatable, Sendable {
            case byName(keys: [String])
            case byDay(today: [Due], tomorrow: [Due], later: [Due])
        }

        public let title: String
        public let about: About?
        public let needs: [String]
        public let others: Others
        public let paused: [String]
        public let leftOut: LeftOut
        public let changesAt: Int64?
    }

    public struct Runs: Decodable, Equatable, Sendable { public let last, failed: SharedSentence }

    private enum Answer: Decodable {
        case page(Page), found(Found), kind(KindPage), paused([String]), runs(Runs), gone

        init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.word {
            case "page": self = try .page(tag.read())
            case "found": self = try .found(tag.read())
            case "kind": self = try .kind(tag.read())
            case "paused": self = try .paused(tag.contents().field("keys"))
            case "runs": self = try .runs(tag.read())
            default: self = .gone
            }
        }
    }
}
