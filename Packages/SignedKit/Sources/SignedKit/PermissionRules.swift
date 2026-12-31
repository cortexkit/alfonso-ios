import Foundation
import SignedCore

/// Shared rules for the permissions page. One owner serializes calls, does each turn's work once, and brings back its end.
public final class PermissionRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_permissions_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_permissions_free(handle)
            throw refusal
        }
    }

    deinit { rules_permissions_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_permissions_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(let refusal):
            // Work might have been issued even if the app could not decode the turn. It cannot be replayed.
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    /// `steady` is a moment of the same clock as `Clocks.steady`.
    public func page(steady: Int64) throws(Refusal) -> Page { try ask(.page(steady: steady)) }
    public func holder(_ key: HolderKey, now: Int64) throws(Refusal) -> HolderPage { try ask(.holder(key: key, now: now)) }
    public func search(_ text: String, now: Int64) throws(Refusal) -> Search { try ask(.search(text: text, now: now)) }

    public func asking(cannotSign: Blocked? = nil) throws(Refusal) -> Asking? {
        let answer: AskingAnswer = try ask(.asking(cannotSign: cannotSign))
        return answer.asking
    }

    public func toKeep(computer: String) throws(Refusal) -> Data? {
        let answer: KeepAnswer = try ask(.toKeep(computer: computer))
        return answer.bytes
    }

    public func serviceRules(computer: String) throws(Refusal) -> [ServiceRule] {
        let answer: ServiceAnswer = try ask(.serviceRules(computer: computer))
        return answer.rules
    }

    private func ask<Answer: Decodable>(_ question: Question) throws(Refusal) -> Answer {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<Answer, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_permissions_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct AskingAnswer: Decodable { let asking: Asking? }
    private struct KeepAnswer: Decodable { let bytes: Data? }
    private struct ServiceAnswer: Decodable { let rules: [ServiceRule] }

    private enum Question: Encodable {
        case page(steady: Int64)
        case holder(key: HolderKey, now: Int64)
        case search(text: String, now: Int64)
        case asking(cannotSign: Blocked?)
        case toKeep(computer: String)
        case serviceRules(computer: String)
    }
}

extension PermissionRules {
    public struct Start: Encodable, Equatable, Sendable {
        public let languages: [String]
        public let device: Device
        public let check: Check

        public init(languages: [String], device: Device, check: Check) {
            self.languages = languages
            self.device = device
            self.check = check
        }
    }

    public enum Device: String, Encodable, Sendable { case iPhone = "iphone", iPad = "ipad" }
    public enum Check: String, Encodable, Sendable {
        case faceID = "face_id", touchID = "touch_id", screenLock = "screen_lock"
        case sign
    }

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let key: String
        public let name: String
        public let machine: String?
        public let modules: [Module]

        public init(key: String, name: String, machine: String? = nil, modules: [Module] = []) {
            self.key = key
            self.name = name
            self.machine = machine
            self.modules = modules
        }
    }

    public struct Module: Encodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String

        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public struct Fonso: Encodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String
        public let on: String?

        public init(id: String, name: String, on: String? = nil) { self.id = id; self.name = name; self.on = on }
    }

    /// How old a list is goes by a clock that nobody can set. Dates go by the phone's date.
    public struct Clocks: Encodable, Equatable, Sendable {
        /// Milliseconds since any fixed moment.
        public let steady: Int64
        /// Milliseconds since 1970.
        public let real: Int64

        public init(steady: Int64, real: Int64) { (self.steady, self.real) = (steady, real) }
    }

    public enum Event: Encodable, Equatable, ApprovalPayload {
        case computers(computers: [Computer])
        case fonsos(fonsos: [Fonso])
        case language(languages: [String])
        case restore(computer: String, bytes: Data)
        case read(computers: [String])
        case heard(id: UInt64, end: ReadEnd, now: Clocks)
        case wake(steady: Int64)
        case press(row: String)
        case pressConfirm(row: String, computer: String)
        case pressConfirmAll(holder: HolderKey, computer: String)
        case pressId(computer: String, module: String, id: String)
        case again, dismiss
        case confirm(id: UInt64, choice: UInt64)
        case ended(id: UInt64, end: CallEnd)
        case prepared(id: UInt64, end: ReadEnd)
        case sign(id: UInt64, publicKey: Data, now: SignTime)
        case signed(id: UInt64, end: SignEnd)
        case published(computer: String, about: String, state: Published)
        case putAway(id: UInt64)
        case close, closeOverTheRules
        case canDismissWentBack(computers: [String])
        case dismissWentBack(computer: String, noticedAtMs: Int64)
        case wentBackSeenEnded(computer: String, noticedAtMs: Int64, answered: Bool)
    }

    public enum ReadEnd: Encodable, Equatable, ApprovalPayload {
        case answer(body: Data)
        /// `detail` is the JSON object beside the code. The rules take the reason (`causes`) out of it and hand it to the page.
        case refused(code: String, detail: Data? = nil)
        case noAnswer
    }

    /// Report the transport's result without guessing whether the computer acted.
    public enum CallEnd: Encodable, Equatable, ApprovalPayload {
        case answer(body: Data)
        case refused(code: String, detail: Data? = nil)
        case notSent, notKnown
    }

    public struct SignTime: Encodable, Equatable, Sendable {
        public let ms: Int64
        public let clock: Clock

        public enum Clock: String, Encodable, Sendable { case computer, phone }
        public init(ms: Int64, clock: Clock) { self.ms = ms; self.clock = clock }
    }

    public enum SignEnd: Encodable, Equatable, ApprovalPayload {
        case signature(bytes: Data)
        case notVerified, notPossible
    }

    public enum Published: Encodable, Equatable, ApprovalPayload {
        case underWay, unsure, taken
        case refused(code: String)
        case notSent, maybeSent
    }

    public enum Blocked: String, Encodable, Sendable {
        case preparing, noScreenLock = "no_screen_lock", noFinger = "no_finger", noSensor = "no_sensor", notAccepted = "not_accepted"
    }
}
