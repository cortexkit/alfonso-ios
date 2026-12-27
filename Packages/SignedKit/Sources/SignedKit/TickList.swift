import Foundation
import SignedCore

/// A list of things to tick, such as the mailboxes that a Fonso may read. What a tap does is a rule that all Alfonso apps share, because a
/// tick can give access: a ticked account stands for everything in it, also for what comes later, and never for its junk.
public struct TickList: Equatable, Sendable {
    public struct Row: Encodable, Equatable, Sendable {
        public let id: String
        /// The id of the row that this one lies in, as a mailbox in its account.
        public let within: String?
        /// A tick on that row doesn't mean this one.
        public let staysOut: Bool
        /// It means everything there is, so it's never ticked beside another one.
        public let standsAlone: Bool

        public init(id: String, within: String? = nil, staysOut: Bool = false, standsAlone: Bool = false) {
            (self.id, self.within) = (id, within)
            (self.staysOut, self.standsAlone) = (staysOut, standsAlone)
        }

        private enum CodingKeys: String, CodingKey { case id, within, staysOut = "stays_out", standsAlone = "stands_alone" }

        public func encode(to encoder: any Encoder) throws {
            var row = encoder.container(keyedBy: CodingKeys.self)
            try row.encode(id, forKey: .id)
            try row.encode(within, forKey: .within)
            try row.encode(staysOut, forKey: .staysOut)
            try row.encode(standsAlone, forKey: .standsAlone)
        }
    }

    public enum Mark: String, Decodable, Sendable {
        case off
        /// Only some of what lies in it.
        case partly
        case on
        /// Because the row that it lies in is ticked.
        case through

        public var isTicked: Bool { self == .on || self == .through }
    }

    /// How the list stands.
    public struct State: Decodable, Equatable, Sendable {
        public struct Row: Decodable, Equatable, Sendable {
            public let id: String
            /// Nil in every row if the list's layers make no sense. Then each row stands for itself.
            public let within: String?
            public let mark: Mark
            /// False if a tap would tick more than the list allows.
            public let canChange: Bool
        }

        public let rows: [Row]
        /// The ids ticked, in the list's order and without those that are ticked through another row. That's the answer, too.
        public let ticked: [String]
        /// The row that no longer stands for everything in it, because the tap took one thing out.
        public let noLongerFollows: String?
        /// How many ids the tap would have needed when the list allows fewer. Then nothing has changed.
        public let needs: Int?
    }

    public let rows: [Row]
    public let max: Int

    public init(_ rows: [Row], max: Int) {
        self.rows = rows
        self.max = Swift.max(0, max)
    }

    public func state(ticked: [String]) -> State { ask(ticked, tap: nil) }
    public func tapping(_ id: String, ticked: [String]) -> State { ask(ticked, tap: id) }

    private struct Asked: Encodable {
        let rows: [Row], max: Int, ticked: [String], tap: String?

        private enum CodingKeys: String, CodingKey { case rows, max, ticked, tap }

        func encode(to encoder: any Encoder) throws {
            var asked = encoder.container(keyedBy: CodingKeys.self)
            try asked.encode(rows, forKey: .rows)
            try asked.encode(max, forKey: .max)
            try asked.encode(ticked, forKey: .ticked)
            try asked.encode(tap, forKey: .tap)
        }
    }

    private func ask(_ ticked: [String], tap: String?) -> State {
        guard let request = try? Bridge.encode(Asked(rows: rows, max: max, ticked: ticked, tap: tap)) else { return stuck(ticked) }
        let answer: Result<State, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_ticks($0, $1, reply) }
        }.1
        return (try? answer.get()) ?? stuck(ticked)
    }

    /// If the rules have failed, the list shows only what's ticked by its own id, and nothing in it can be changed.
    private func stuck(_ ticked: [String]) -> State {
        let ids = Set(ticked)
        return State(rows: rows.map { .init(id: $0.id, within: nil, mark: ids.contains($0.id) ? .on : .off, canChange: false) },
                     ticked: ticked, noLongerFollows: nil, needs: nil)
    }
}
