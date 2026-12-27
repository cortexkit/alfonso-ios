import Foundation
import SignedCore

/// The rules for pausing, resuming and stopping a Fonso's worker, for one open card. All Alfonso apps share them.
///
/// Whoever holds it gives it every event in order, carries out the orders it gets back, draws the view, and says `tick` when `wakeAt` has
/// come. Nothing here sends a call. The rules can only be used from one place at a time.
public final class WorkerRules {
    private let core: OpaquePointer?
    private var keepsRoom = false

    public init() { core = rules_worker_new() }

    deinit { rules_worker_free(core) }

    /// `now` is in milliseconds of a clock that never jumps. If the rules fail, there is nothing to do and nothing to press.
    public func handle(_ event: Event, now: Int64) -> Turn {
        if let request = try? Bridge.encode(Request(now: now, event: event)) {
            let answer: Result<Turn, Refusal> = Bridge.call { reply in
                Bridge.withBytes(request) { rules_worker_handle(core, $0, $1, reply) }
            }.1
            if case .success(let turn) = answer {
                keepsRoom = turn.view.reserves
                return turn
            }
        }
        return Turn(orders: [], view: View(reserves: keepsRoom), wakeAt: nil)
    }

    private struct Request: Encodable {
        let now: Int64
        let event: Event
    }

    public enum Action: String, Codable, Equatable, Sendable {
        case pause, resume, cancel
    }

    /// What a stop would take away.
    public struct Loss: Codable, Equatable, Sendable {
        /// Commits that are only in the worker's own copy of the project.
        public let commits: Int
        /// Whether there are files that aren't committed yet.
        public let uncommitted: Bool

        public init(commits: Int, uncommitted: Bool) {
            self.commits = commits
            self.uncommitted = uncommitted
        }
    }

    public enum Event: Encodable, Equatable, Sendable {
        /// The execution that a control would be for, nil if there is none, and whether the card keeps room for buttons.
        case row(execution: String?, reserves: Bool)
        /// Whether the computer offers the controls and can be reached, whether this is another session than before, and whether it lets this
        /// phone only look.
        case link(capable: Bool, online: Bool, newSession: Bool, onlyLooks: Bool)
        case press(action: Action)
        /// The yes to a question, with the question's own mark and the loss that the person read.
        case confirm(mark: UInt64, loss: Loss?)
        case dismiss
        case answered(number: UInt64, end: End)
        case tick
    }

    /// How a call ended. The bytes are the computer's own.
    public enum End: Encodable, Equatable, Sendable {
        case answer(body: Data)
        case refused(code: String, detail: Data?)
        case lost
    }

    public enum Order: Decodable, Equatable, Sendable {
        /// Read the state. It changes nothing on the computer.
        case ask(number: UInt64, execution: String)
        /// Nobody needs that reading any more.
        case forget(number: UInt64)
        /// Change the worker. It may leave only once.
        case send(number: UInt64, execution: String, action: Action)
        /// Read the Fonso's work again, which says more than an answer about one worker.
        case readWork
    }

    public struct Turn: Decodable, Equatable, Sendable {
        public let orders: [Order]
        public let view: View
        public let wakeAt: Int64?
    }

    public enum State: String, Decodable, Equatable, Sendable {
        case running, paused, resuming, ended, unknown
        case pausedByYou = "paused_by_you"
        case pausedByFonso = "paused_by_fonso"
        case waitsForAccount = "waits_for_account"
    }

    public struct Question: Decodable, Equatable, Sendable {
        /// Nil if the computer couldn't say what would be lost.
        public let loss: Loss?
        /// Whether the red button can be pressed yet.
        public let ready: Bool
        public let mark: UInt64

        public init(loss: Loss?, ready: Bool, mark: UInt64) {
            self.loss = loss
            self.ready = ready
            self.mark = mark
        }
    }

    public enum Notice: Decodable, Equatable, Sendable {
        case busy, onlyFonso, pauseUnsupported, notFound, onlyLooks, campaign, campaignPaused, noAnswer
        /// The computer refused a press for a reason that has no sentence of its own.
        case refused(code: String)
    }

    /// What the card shows.
    public struct View: Decodable, Equatable, Sendable {
        /// Another number whenever the buttons are for another execution.
        public let mark: UInt64
        /// Whether the card keeps room for buttons, also while there are none.
        public let reserves: Bool
        /// Nil if the work's own row says more.
        public let state: State?
        public let actions: [Action]
        /// The change that is on its way.
        public let sending: Action?
        public let question: Question?
        public let notice: Notice?

        public init(mark: UInt64 = 0, reserves: Bool = false, state: State? = nil, actions: [Action] = [], sending: Action? = nil,
                    question: Question? = nil, notice: Notice? = nil) {
            self.mark = mark
            self.reserves = reserves
            self.state = state
            self.actions = actions
            self.sending = sending
            self.question = question
            self.notice = notice
        }
    }
}
