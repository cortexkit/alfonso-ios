import Foundation
import SignedCore

/// The rules for changing a Fonso's model, for one chat: whether anything has to be asked, what the change costs, which moments can be
/// chosen, and what stands in the row of a change that waits. All Alfonso apps share them.
///
/// Whoever holds it gives it every event in order, does what it gets back, and draws the sheet as long as there is one. Nothing here sends
/// a call. It can only be used from one place at a time.
public final class ModelChoosing {
    private let core: OpaquePointer?

    public init() { core = rules_model_change_new() }

    deinit { rules_model_change_free(core) }

    /// How long after a pick the event ``Event/slow`` comes. Most costs are there before, and then no sheet has to come and go.
    public static let opensAfter = Duration.milliseconds(Int64(clamping: rules_model_change_opens_after()))

    /// Nil if the rules fail or an event can't be read. Then there is nothing to do and nothing to show.
    public func handle(_ event: Event) -> Turn? {
        guard let request = try? Bridge.encode(event) else { return nil }
        let answer: Result<Turn, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_model_change_handle(core, $0, $1, reply) }
        }.1
        return try? answer.get()
    }

    /// The row of a waiting change. Nil when the runner says nothing that can be read.
    /// - Parameter change: `modelChange` from Chat Views, or the runner's own `model_change`.
    public static func row(change: Data, facts: Facts) -> Row? {
        struct Asked: Encodable { let change: Data, facts: Facts }
        struct Said: Decodable { let row: Row? }
        guard let request = try? Bridge.encode(Asked(change: change, facts: facts)) else { return nil }
        let answer: Result<Said, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_model_change_row($0, $1, reply) }
        }.1
        return try? answer.get().row
    }

    public enum Event: Encodable, Equatable, Sendable {
        /// The person picked a model. It takes the place of an earlier choice.
        case pick(facts: Facts)
        /// The person tapped the row of a change that waits.
        case waiting(change: Data, facts: Facts)
        /// Something in the facts has changed: the turn has ended, another one began, or it uses another model now.
        case facts(facts: Facts)
        case costs(id: UInt64, answer: CostsAnswer)
        case press(button: Button.ID)
        /// ``ModelChoosing/opensAfter`` has passed since the pick.
        case slow
    }

    /// How the reading of the costs ended. The bytes are the reply's value, as it came.
    public enum CostsAnswer: Encodable, Equatable, Sendable {
        case answer(body: Data)
        case lost
        /// The computer doesn't have this call. Then the change goes out as it always did.
        case notOffered
    }

    /// A model as the runner takes it, with the effort and the speed if they were picked.
    public struct Selection: Codable, Equatable, Sendable {
        public let provider: String
        public let model: String
        public let variant: String?
        public let serviceTier: String?

        public init(provider: String, model: String, variant: String?, serviceTier: String?) {
            (self.provider, self.model, self.variant, self.serviceTier) = (provider, model, variant, serviceTier)
        }
    }

    /// What the app knows. It's handed in anew whenever any of it has changed.
    public struct Facts: Encodable, Equatable, Sendable {
        public struct Model: Encodable, Equatable, Sendable {
            public let selection: Selection
            /// What the app calls the model.
            public let name: String
            /// The same with effort and speed.
            public let full: String

            public init(selection: Selection, name: String, full: String) { (self.selection, self.name, self.full) = (selection, name, full) }
        }

        /// How reading the conversation again would be paid for.
        public enum Pays: Encodable, Equatable, Sendable {
            case unknown
            case plan(name: String?)
            case byUse(price: Price?)
        }

        /// The price of a million tokens read, in billionths of the currency's unit.
        public struct Price: Encodable, Equatable, Sendable {
            public let nanosPerMillion: UInt64
            public let currency: String

            public init(nanosPerMillion: UInt64, currency: String) { (self.nanosPerMillion, self.currency) = (nanosPerMillion, currency) }
        }

        public enum Turn: Encodable, Equatable, Sendable {
            case none
            /// The run's id is nil where the app doesn't know it.
            case running(runID: String?)
            /// The turn waits, because its model's limit is used up. The time is in milliseconds since 1970.
            case waitingForLimit(runID: String?, resetsAtMs: Int64?)
        }

        /// What the reason for a refused change needs to name things.
        struct Around: Encodable, Equatable, Sendable {
            struct Computer: Encodable, Equatable, Sendable { let name: String, id: String? }
            let computer: Computer, names: CauseWords.Names
        }

        public var languages: [String]
        /// Nil for a chat without a Fonso.
        public var fonso: String?
        public var picked: Model
        /// The model that the turn uses, or that of the chat while nothing runs.
        public var current: Model
        public var pays: Pays
        public var turn: Turn
        let around: Around

        /// - Parameter computer: What the person calls the computer that the chat is on, or nil without a name.
        public init(languages: [String] = Bundle.main.preferredLocalizations, fonso: String?, picked: Model, current: Model, pays: Pays,
                    turn: Turn, computer: String?, names: CauseWords.Names = .init()) {
            (self.languages, self.fonso, self.picked, self.current, self.pays, self.turn) = (languages, fonso, picked, current, pays, turn)
            around = .init(computer: .init(name: computer ?? "", id: nil), names: names)
        }
    }

    public struct Turn: Decodable, Equatable, Sendable {
        public let does: Does?
        /// Nil while nothing is open.
        public let sheet: Sheet?
    }

    public enum Does: Decodable, Equatable, Sendable {
        /// Read what the picked model costs, and hand the answer in with this id.
        case read(id: UInt64)
        /// Change the model. It may leave only once, and the choice is over. `modelFrom` is nil while nobody knows whether the
        /// computer takes that member. The change counts from the next turn then.
        case send(model: Selection, modelFrom: String?, modelBasis: String?)
        case close
    }

    public struct Sheet: Decodable, Equatable, Sendable {
        public let title: SharedSentence
        public let lines: [Line]
        public let buttons: [Button]
    }

    public struct Line: Decodable, Equatable, Sendable {
        public enum Kind: String, Decodable, Sendable {
            /// The costs are on their way.
            case reading
            /// What holds the turn up.
            case holds
            case cost
            /// Why the change can't work, didn't happen, or its costs aren't known.
            case problem
        }

        public let says: SharedSentence
        public let kind: Kind
    }

    public struct Button: Decodable, Equatable, Sendable, Identifiable {
        public enum ID: String, Codable, Sendable {
            case now, change, keep, cancel, close
            case afterTurn = "after_turn"
            case tryAgain = "try_again"
        }

        public let id: ID
        public let title: SharedSentence
        /// What only this button brings with it.
        public let below: [SharedSentence]
        /// The press that loses less.
        public let filled: Bool
    }

    /// Tapping it opens the sheet with ``Event/waiting(change:facts:)``.
    public struct Row: Decodable, Equatable, Sendable {
        public let text: SharedSentence
        /// Whether the change was tried and didn't happen.
        public let problem: Bool
        /// The name of the one thing that VoiceOver can do without the sheet.
        public let keep: SharedSentence
    }
}
