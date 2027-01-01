import Foundation
import SignedCore

/// Shared rules for the approval key at one paired computer. Serialize calls on each handle.
public final class ApprovalStanding {
    private let core: OpaquePointer
    private var ended = false
    public private(set) var view: View

    public init() throws(Refusal) {
        let request = try Bridge.encode(ApprovalFields())
        let (handle, result): (OpaquePointer?, Result<View, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_approval_standing_new($0, $1, reply) }
        }
        switch result {
        case .success(let view):
            guard let handle else { throw .unreadableReply }
            core = handle
            self.view = view
        case .failure(let refusal):
            rules_approval_standing_free(handle)
            throw refusal
        }
    }

    deinit { rules_approval_standing_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> [Action] {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_approval_standing_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            view = turn.view
            return turn.actions
        case .failure(let refusal):
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    public func mayLeave(_ number: UInt64) -> Bool {
        guard !ended, let request = try? Bridge.encode(Question.mayLeave(number: number)) else { return false }
        let (_, result): (Void, Result<Bool, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_approval_standing_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return (try? result.get()) ?? false
    }

    public static func verify(_ standing: Standing, words: Words) throws(Refusal) -> Verify {
        try info(.verify(standing: standing, words: words))
    }

    public static func onItsPage(_ ask: AskAgain, words: Words) throws(Refusal) -> AskAgainWords {
        try info(.onItsPage(failed: ask.failed, canPress: ask.canPress, isUnderWay: ask.isUnderWay, words: words))
    }

    /// What stands where a computer's sign-ins would be while it keeps its vault from this phone. `fingerprint` is the phone's own.
    public static func vault(fingerprint: String, words: Words) throws(Refusal) -> VaultWords {
        try info(.vault(fingerprint: fingerprint, words: words))
    }

    public struct VaultWords: Decodable, Equatable, ApprovalPayload {
        public let text: SharedSentence
        /// To be typed on that computer. It's the same in every language.
        public let command: String
    }

    private static func info<T: Decodable>(_ query: Info) throws(Refusal) -> T {
        let request = try Bridge.encode(query)
        let (_, result): (Void, Result<T, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_approval_standing_info($0, $1, reply) }
        }
        return try result.get()
    }

    private enum Question: Encodable { case mayLeave(number: UInt64) }
    private enum Info: Encodable {
        case verify(standing: Standing, words: Words)
        case onItsPage(failed: Failed?, canPress: Bool, isUnderWay: Bool, words: Words)
        case vault(fingerprint: String, words: Words)
    }
    private struct Turn: Decodable { let actions: [Action]; let view: View }
}

extension ApprovalStanding {
    public struct Session: Encodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let pairing: String
        public let account: String
        public let key: String?
        public let offersStanding: Bool
        public let offersRegister: Bool

        public init(id: UInt64, pairing: String, account: String, key: String?, offersStanding: Bool, offersRegister: Bool) {
            self.id = id
            self.pairing = pairing
            self.account = account
            self.key = key
            self.offersStanding = offersStanding
            self.offersRegister = offersRegister
        }
    }

    public enum Front: Encodable, Equatable, ApprovalPayload {
        case settings(card: String), verify(request: String), computer
    }

    public enum Event: Encodable, ApprovalPayload {
        case session(session: Session?)
        case front(front: Front?)
        case answered(number: UInt64, reply: Data?)
        case askAgain
        case asked(number: UInt64, end: End)
    }

    public enum End: String, Encodable, ApprovalPayload { case sent, refused, unknown }

    public enum Action: Decodable, Equatable, ApprovalPayload {
        case read(number: UInt64, session: UInt64)
        case register(number: UInt64, session: UInt64, key: String)
    }

    public enum Standing: String, Codable, ApprovalPayload {
        case counts, waits
        case notListed = "not_listed"
        case notKnown = "not_known"
        case noKey = "no_key"
    }

    public enum Note: String, Decodable, ApprovalPayload {
        case waits
        case notListed = "not_listed"
    }

    public struct View: Decodable, Equatable, ApprovalPayload {
        public let standing: Standing
        public let askAgain: AskAgain?
    }

    public struct AskAgain: Decodable, Equatable, ApprovalPayload {
        public let canPress: Bool
        public let isUnderWay: Bool
        public let failed: Failed?
    }

    public enum Failed: String, Codable, ApprovalPayload { case refused, unknown }

    public struct Words: Encodable, ApprovalPayload {
        public let computer: String
        public let device: ApprovalMachine.App.Device
        public let languages: [String]

        public init(computer: String, device: ApprovalMachine.App.Device, languages: [String]) {
            self.computer = computer
            self.device = device
            self.languages = languages
        }
    }

    public struct Verify: Decodable, Equatable, ApprovalPayload {
        public let note: Note?
        public let maySayYes: Bool
        public let words: ApprovalWords.Heading?
    }

    public struct AskAgainWords: Decodable, Equatable, ApprovalPayload {
        public let note: ApprovalWords.Heading
        public let askAgain: SharedSentence
        public let failed: SharedSentence?
    }
}
