import Foundation
import SignedCore

/// Delivery of signed answers that go to a vault before the card hears of them, and of signed permission records.
/// One actor owns the machine. Give it events in order and execute its actions in order.
public final class SignedAnswers: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let core: OpaquePointer

    public typealias Now = ApprovalMachine.Now
    public typealias Failure = ApprovalMachine.Failure

    public var description: String { "SignedAnswers" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(now: Now) throws(Failure) {
        let request = try ApprovalMachine.encode(Start(now: now))
        var reply = SignedKitReply(bytes: nil, len: 0)
        let made = Bridge.withBytes(request) { answers_start($0, $1, &reply) }
        var accepted = false
        defer {
            signed_kit_free_reply(&reply)
            if !accepted, let made { answers_free(made) }
        }
        _ = try Self.take(reply)
        guard let made else { throw .notStarted }
        core = made
        accepted = true
    }

    deinit { answers_free(core) }

    /// Set an alarm on the steady clock for `wakesAt`, replacing any previous alarm.
    /// When it fires, drain queued events before sending a tick.
    public func handle(_ event: Event, now: Now) throws(Failure) -> (actions: [Action], wakesAt: Int64?) {
        let request = try ApprovalMachine.encode(Request(now: now, event: event))
        var reply = SignedKitReply(bytes: nil, len: 0)
        Bridge.withBytes(request) { answers_handle(core, $0, $1, &reply) }
        defer { signed_kit_free_reply(&reply) }
        let value = try Self.take(reply)
        return (value.actions, value.wakeAt)
    }

    /// Reads a recorded bridge reply with the same decoder as a live call.
    public static func decodeReply(_ data: Data) throws(Failure) -> Reply {
        try ApprovalMachine.decode(data)
    }

    private static func take(_ reply: SignedKitReply) throws(Failure) -> Reply {
        guard let bytes = reply.bytes else { throw .unreadableReply }
        return try decodeReply(Data(bytes: bytes, count: reply.len))
    }

    private struct Start: Encodable, ApprovalPayload { let now: Now }

    private struct Request: Encodable, ApprovalPayload {
        let now: Now
        let event: Event
    }

    public struct Reply: Decodable, ApprovalPayload {
        public let actions: [Action]
        public let wakeAt: Int64?
    }
}

extension SignedAnswers {
    public struct Card: Codable, ApprovalPayload {
        /// The paired computer's public key in hex.
        public let computer: String
        public let id: String
        public let round: UInt64

        public init(computer: String, id: String, round: UInt64) {
            self.computer = computer
            self.id = id
            self.round = round
        }
    }

    public struct Yes: Encodable, ApprovalPayload {
        public let card: Card
        /// The resolved vault computer's public key in hex, even when it is the card's computer.
        public let vault: String
        public let call: VaultCalls.Call
        /// The vault call's exact JSON text. Never decode and re-encode it.
        public let params: String
        public let requests: [String]
        public let allOrNothing: Bool
        /// The card call's exact JSON text. Never decode and re-encode it.
        public let answer: String
        /// The steady time in milliseconds corresponding to the time named in the signed envelope.
        public let tapped: Int64
        /// The requests' deadline in Unix milliseconds.
        public let until: Int64

        public init(card: Card, vault: String, call: VaultCalls.Call, params: String, requests: [String],
                    allOrNothing: Bool, answer: String, tapped: Int64, until: Int64) {
            self.card = card
            self.vault = vault
            self.call = call
            self.params = params
            self.requests = requests
            self.allOrNothing = allOrNothing
            self.answer = answer
            self.tapped = tapped
            self.until = until
        }
    }

    public struct VaultLine: Codable, ApprovalPayload {
        /// Keep the card and vault readable even if the sealed text cannot be opened.
        public let card: Card
        public let vault: String
        /// Seal this opaque text at rest. Return it unchanged, or empty if the seal cannot be opened.
        public let content: String

        public init(card: Card, vault: String, content: String) {
            self.card = card
            self.vault = vault
            self.content = content
        }
    }

    public struct CardLine: Codable, ApprovalPayload {
        public let card: Card
        /// Seal this opaque text at rest and return it unchanged.
        public let content: String

        public init(card: Card, content: String) {
            self.card = card
            self.content = content
        }
    }

    /// Signed permission records for one computer.
    public struct Records: Encodable, ApprovalPayload {
        public let computer: String
        public let ids: [String]
        /// The call's exact JSON text. Never decode and re-encode it.
        public let params: String
        /// What the page needs to know of them after a start of the app. It isn't sent.
        public let about: String
        /// The last moment at which they are of use, in Unix milliseconds.
        public let until: Int64

        public init(computer: String, ids: [String], params: String, about: String, until: Int64) {
            self.computer = computer
            self.ids = ids
            self.params = params
            self.about = about
            self.until = until
        }
    }

    public struct RecordsLine: Codable, ApprovalPayload {
        public let computer: String
        /// A computer has only one line with this key.
        public let key: String
        /// Seal this opaque text at rest and return it unchanged.
        public let content: String

        public init(computer: String, key: String, content: String) {
            self.computer = computer
            self.key = key
            self.content = content
        }
    }

    public enum RecordsState: Decodable, Equatable, ApprovalPayload {
        case underWay
        /// A send may have arrived. The same bytes go again to find out.
        case unsure
        /// The computer has them and passes them on. Whether they count, only the lists say.
        case taken
        case refused(code: String)
        /// Surely nothing has reached the computer, and nothing will.
        case notSent
        /// Nobody knows whether they have arrived, and they don't go again.
        case maybeSent
    }

    public enum Key: Codable, ApprovalPayload {
        case yes(key: UInt64)
        case vault(card: Card)
        case card(card: Card)
        case records(computer: String, key: String)
    }

    public enum Line: Decodable, ApprovalPayload {
        case yes(line: VaultLine)
        case card(line: CardLine)
        case records(line: RecordsLine)
    }

    public enum StorageTrouble: String, Codable, ApprovalPayload {
        case full
        case other
    }

    public enum Answer: Codable, ApprovalPayload {
        /// The exact response bytes, bare or in a result envelope.
        case body(body: Data)
        case refused(code: String, detail: Data?, message: String?)

        public func encode(to encoder: Encoder) throws {
            switch self {
            case .body(let body):
                try ApprovalFields(("body", body)).tagged("body", to: encoder)
            case .refused(let code, let detail, let message):
                try ApprovalFields(("code", code), ("detail", detail), ("message", message)).tagged("refused", to: encoder)
            }
        }
    }

    public enum Outcome: Codable, ApprovalPayload {
        case ran(answer: Answer)
        case didNotRun(updating: Bool)
        case unknown
        case leftOut
    }

    public enum CardEnd: Decodable, ApprovalPayload {
        case done
        case refused(code: String)
        case tooOld
        case unpaired
    }

    public enum Receipt: Decodable, ApprovalPayload {
        case kept
        case notStored(trouble: StorageTrouble)
        case notSent
        case maybeSent
    }

    /// What the vault said without settling whether it granted the request. Not a new stage on the page.
    public enum Said: Decodable, ApprovalPayload {
        case code(code: String)
        case unreadable
    }
}

extension SignedAnswers {
    public enum Event: Encodable, ApprovalPayload {
        /// Load the vault lines oldest first after all card lines. Send this even if the store is empty.
        case yesFound(lines: [VaultLine])
        /// Restore a card line before reporting `yesFound`. If refused with part `card_line`, delete that file, log the
        /// failure without its content, and keep loading. There is no answer to send from an unreadable line.
        case cardFound(line: CardLine)
        /// Use a fresh submission key for every new press, including across relaunches. Set `mayHaveBegun` if this
        /// submission may have run before a restart.
        case yes(key: UInt64, mayHaveBegun: Bool, yes: Yes)
        /// Load the lines of signed records, oldest first. Send this even if there are none.
        case recordsFound(lines: [RecordsLine])
        /// The person has signed them.
        case records(computer: String, ids: [String], params: String, about: String, until: Int64)
        case stored(key: Key)
        case notStored(key: Key, trouble: StorageTrouble)
        case deleted(key: Key)
        case notDeleted(key: Key)
        case sessionUp(computer: String)
        /// Still report the outcome of every send on the old session.
        case sessionDown(computer: String)
        case unpaired(computer: String)
        /// There is nobody left to tell about grants for cards on this computer.
        case cardsGone(computer: String)
        /// Report the end of registration whether or not it succeeded.
        case registered(computer: String)
        /// Report each send's outcome exactly once, to the handle that issued `change`.
        case ended(change: UInt64, outcome: Outcome)
        case tick
    }

    public enum Action: Decodable, ApprovalPayload {
        /// Keep the sealed line before carrying out subsequent actions. Acknowledge a write for a vault or of records with `stored` or `notStored`.
        case store(key: Key, line: Line)
        /// Acknowledge a vault deletion with `deleted` or `notDeleted`.
        case delete(key: Key)
        /// Delete this card line before carrying out subsequent actions.
        case cardFinished(line: CardLine, end: CardEnd)
        case cardHeard(computer: String)
        /// Hand this off immediately. `time` is the transport's budget in milliseconds, including time queued.
        case send(change: UInt64, call: ApprovalMachine.Call, time: Int64)
        case register(computer: String)
        /// A receipt for storing the yes, not the result of its delivery.
        case receipt(key: UInt64, receipt: Receipt)
        /// The stage is for the approval page; `said` is optional diagnostic information, not a result.
        case vault(card: Card, stage: ApprovalMachine.VaultStage, said: Said?)
        /// How far signed records are. `about` is the caller's own text.
        case records(computer: String, key: String, about: String, state: RecordsState)
        /// The reported outcome did not belong to an outstanding send from this handle.
        case notMine(change: UInt64, outcome: Outcome)
    }
}
