import Foundation
import SignedCore

/// Keep one handle for the configured pairing across visits, and serialize its calls.
public final class DeviceRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_devices_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_devices_free(handle)
            throw refusal
        }
    }

    deinit { rules_devices_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_devices_handle(core, $0, $1, reply) }
        }
        // A corrupt turn might already have consumed the right to send. Never replay it.
        if case .failure(let refusal) = result {
            if case .badRequest = refusal {} else { ended = true }
        }
        return try result.get()
    }

    public func maySign(_ ticket: Ticket, clock: Clock) throws(Refusal) -> Bool {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(Query.maySign(ticket: ticket.number, clock: clock))
        let (_, result): (Void, Result<Bool, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_devices_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private enum Query: Encodable { case maySign(ticket: UInt64, clock: Clock) }
}

extension DeviceRules {
    public struct Start: Encodable, ApprovalPayload {
        public let identity: Identity
        public let computer: String
        public let languages: [String]
        public let known: [String: String]

        public init(identity: Identity, computer: String, languages: [String], known: [String: String] = [:]) {
            self.identity = identity
            self.computer = computer
            self.languages = languages
            self.known = known
        }
    }

    public struct Identity: Encodable, Equatable, ApprovalPayload {
        public let computer: String
        public let phone: String

        public init(computer: String, phone: String) {
            self.computer = computer
            self.phone = phone
        }
    }

    public struct Session: Encodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let authenticated: Identity
        public let productionPhone: Bool
        public let operations: Operations
        public let approvalKey: Data?

        public init(id: UInt64, authenticated: Identity, productionPhone: Bool, operations: Operations, approvalKey: Data?) {
            self.id = id
            self.authenticated = authenticated
            self.productionPhone = productionPhone
            self.operations = operations
            self.approvalKey = approvalKey
        }
    }

    public struct Operations: Encodable, Equatable, ApprovalPayload {
        public let read: Bool
        public let watch: Bool
        public let rename: Bool
        public let unpair: Bool
        public let introduce: Bool

        public init(read: Bool, watch: Bool, rename: Bool, unpair: Bool, introduce: Bool) {
            self.read = read
            self.watch = watch
            self.rename = rename
            self.unpair = unpair
            self.introduce = introduce
        }
    }

    public struct Clock: Encodable, Equatable, ApprovalPayload {
        public let epoch: UInt64
        public let steadyMs: UInt64

        public init(epoch: UInt64, steadyMs: UInt64) {
            self.epoch = epoch
            self.steadyMs = steadyMs
        }
    }

    public enum Connection: Encodable, Equatable, ApprovalPayload {
        case offline
        case live(facts: Session)
    }

    public enum Event: Encodable, ApprovalPayload {
        case setSession(connection: Connection)
        case refresh
        case pageReply(ticket: UInt64, body: Data, clock: Clock)
        case readEnded(ticket: UInt64)
        case watchNotice(ticket: UInt64, body: Data, clock: Clock)
        case watchEnded(ticket: UInt64)
        case press(key: UInt64, name: String?)
        case confirm(ticket: UInt64, yes: Bool, clock: Clock)
        case signed(ticket: UInt64, reply: SignReply, clock: Clock)
        case dispatch(ticket: UInt64, clock: Clock)
        case mutationReply(ticket: UInt64, reply: MutationReply)
        case mutationNotSent(ticket: UInt64)
        case cancelAction(ticket: UInt64)
        case close
        case reopen
    }

    public enum SignReply: Encodable, ApprovalPayload {
        case signature(bytes: Data)
        case cancelled
        case failed
    }

    public enum MutationReply: Encodable, ApprovalPayload {
        case reply(body: Data)
        case errorCode(code: String)
        case notSent
        case unknown
    }

    public struct Turn: Decodable, ApprovalPayload {
        public let section: Section?
        public let effects: [Effect]
        public let dispatched: Call?
        public let ownPairingID: String?
    }

    public struct Ticket: Decodable, Equatable, Hashable, ApprovalPayload {
        public let number: UInt64
        public let session: UInt64
    }

    public struct Call: Decodable, ApprovalPayload {
        public let ticket: Ticket
        public let method: String
        public let params: String
    }

    public enum Effect: Decodable, ApprovalPayload {
        case read(call: Call)
        case watch(call: Call)
        case stopWatch(ticket: Ticket)
        case confirm(ticket: Ticket, question: Question, device: SharedSentence)
        case cancelConfirm(ticket: Ticket)
        case sign(ticket: Ticket, key: Data, statement: Data)
        case cancelSign(ticket: Ticket)
        /// A queued change. Only the call returned by `dispatch` can be sent.
        case mutation(call: Call)
        case outcome(ticket: Ticket, line: SharedSentence?)
    }
}
