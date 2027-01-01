import Foundation
import SignedCore

/// The phone's side of the exchange with a new computer that shows a code: five messages, which the account service carries without being able
/// to read them. Only one call at a time may run on an exchange.
///
/// Each step can be taken once. When one fails, the exchange is over and the person needs another code; that's the protection against
/// guessing. The code and the keys stay behind the handle.
public final class AddExchange {
    public enum Code: Encodable, Sendable {
        /// Twelve digits, with or without gaps.
        case typed(String)
        /// What this app's own camera has read.
        case scanned(String)

        public func encode(to encoder: Encoder) throws {
            var object = encoder.container(keyedBy: Kind.self)
            switch self {
            case let .typed(text): try object.encode(text, forKey: .typed)
            case let .scanned(text): try object.encode(text, forKey: .scanned)
            }
        }

        private enum Kind: String, CodingKey { case typed, scanned }
    }

    public enum Failure: String, Error, Decodable, Sendable {
        /// One of the two is too old for the other.
        case version
        case wrongCode = "wrong_code"
        /// These four are faults, never the person's.
        case malformed, notAllowed = "not_allowed", signature, outOfOrder
    }

    /// What the new computer says about itself. Its name is the other side's word and proves nothing.
    public struct About: Decodable, Equatable, Sendable {
        public struct Member: Decodable, Equatable, Sendable {
            public let account: String
            public let enrollmentID: String
        }

        public let deviceKey: String
        public let ed25519: String
        public let machineID: String
        public let machineKey: String
        public let name: String
        public let platform: String
        /// There when the computer is in an account already. It's only connected with others then.
        public let member: Member?
    }

    /// Everything that a yes of the person covers.
    public struct Decision: Encodable, Equatable, Sendable {
        public struct Account: Encodable, Equatable, Sendable {
            public let id: String
            let keyID: String, publicKey: String
            /// The account and its signing key as this phone has verified them.
            public init(id: String, keyID: String, publicKey: String) { (self.id, self.keyID, self.publicKey) = (id, keyID, publicKey) }
        }

        public struct Phone: Encodable, Equatable, Sendable {
            let deviceKey: String, ed25519: String, name: String
            public init(deviceKey: String, ed25519: String, name: String) { (self.deviceKey, self.ed25519, self.name) = (deviceKey, ed25519, name) }
        }

        public struct Computer: Encodable, Equatable, Sendable {
            let deviceKey: String, machineID: String, name: String, pairingID: String
            /// `pairingID` is this phone's pairing as that computer knows it.
            public init(deviceKey: String, machineID: String, name: String, pairingID: String) {
                (self.deviceKey, self.machineID, self.name, self.pairingID) = (deviceKey, machineID, name, pairingID)
            }
        }

        public struct Proof: Encodable, Equatable, Sendable {
            let keyID: Data, attestation: Data
            public init(keyID: Data, attestation: Data) { (self.keyID, self.attestation) = (keyID, attestation) }
        }

        public var account: Account
        public var phone: Phone
        /// The computers that the question names, and no others.
        public var computers: [Computer]
        public var replaces: String?
        /// The other computers let one from another network in after ten minutes.
        public var near: Bool
        public var proof: Proof?
        public var nowMs: Int64

        public init(account: Account, phone: Phone, computers: [Computer], replaces: String?, near: Bool, proof: Proof?, nowMs: Int64) {
            (self.account, self.phone, self.computers, self.replaces) = (account, phone, computers, replaces)
            (self.near, self.proof, self.nowMs) = (near, proof, nowMs)
        }
    }

    public enum Receipt: Equatable, Sendable {
        public enum Reason: String, Decodable, Sendable { case accountNotAccepted = "account_not_accepted", storage, expired }
        case stored
        case notStored(Reason)
    }

    /// The four digits to look the request up with at the account service. They're not secret.
    public let finder: String
    private let core: OpaquePointer

    public init(_ code: Code) throws(Failure) {
        let request: Data
        do { request = try Bridge.encode(code) } catch { throw .malformed }
        let (handle, result): (OpaquePointer?, Result<Says, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_add_exchange_new($0, $1, reply) }
        }
        guard let handle, case let .success(says) = result, let finder = says.finder else {
            rules_add_exchange_free(handle)
            throw (try? result.get())?.failed?.why ?? .malformed
        }
        (core, self.finder) = (handle, finder)
    }

    deinit { rules_add_exchange_free(core) }

    /// The exchange's own id. Count the try under it before ``begin(request:first:)``.
    public func run(of first: Data) throws(Failure) -> Data { try says(ask(.run(m0: first)).run) }

    /// The first message to send. `first` is the new computer's, as the service gave it.
    public func begin(request: String, first: Data) throws(Failure) -> Data { try message(.begin(request: request, m0: first)) }

    /// The new computer, and the challenge that this app's proof has to be about.
    public func read(_ second: Data) throws(Failure) -> (about: About, challenge: Data) {
        let question = try says(take(.read(m2: second)).question)
        return (question.about, question.challenge)
    }

    /// The text for the other computers, to be signed with the key that they know, or nil if there are none. Prepare again when anything in the
    /// decision has changed: ``approve()`` sends what was prepared last.
    public func prepare(_ decision: Decision) throws(Failure) -> Data? { try take(.prepare(decision)).toSign?.text }

    /// The decision to send. From here on nothing else can be decided.
    public func approve() throws(Failure) -> Data { try message(.approve) }
    public func decline() throws(Failure) -> Data { try message(.decline) }

    public func receipt(_ fourth: Data) throws(Failure) -> Receipt {
        let said = try take(.receipt(m4: fourth))
        if let no = said.notStored { return .notStored(no.reason) }
        guard said.stored != nil else { throw .malformed }
        return .stored
    }

    /// What the other computers get. Only there once the new computer has said that it has stored the approval.
    public func statements(signature: Data) throws(Failure) -> Data { try says(ask(.statements(signature: signature)).statements) }

    // MARK: The bridge

    private enum Step: Encodable {
        case begin(request: String, m0: Data)
        case read(m2: Data)
        case prepare(Decision)
        case approve, decline
        case receipt(m4: Data)

        func encode(to encoder: Encoder) throws {
            var object = encoder.container(keyedBy: Name.self)
            switch self {
            case let .begin(request, m0): try object.encode(Begin(request: request, m0: m0), forKey: .begin)
            case let .read(m2): try object.encode(["m2": m2], forKey: .read)
            case let .prepare(decision): try object.encode(decision, forKey: .prepare)
            case .approve: try object.encode([String: Bool](), forKey: .approve)
            case .decline: try object.encode([String: Bool](), forKey: .decline)
            case let .receipt(m4): try object.encode(["m4": m4], forKey: .receipt)
            }
        }

        private enum Name: String, CodingKey { case begin, read, prepare, approve, decline, receipt }
        private struct Begin: Encodable { let request: String, m0: Data }
    }

    private enum Question: Encodable {
        case run(m0: Data)
        case statements(signature: Data)
    }

    private struct Says: Decodable {
        struct Failed: Decodable { let why: Failure }
        struct Send: Decodable { let message: Data }
        struct Asks: Decodable { let about: About, challenge: Data }
        struct ToSign: Decodable { let text: Data }
        struct NotStored: Decodable { let reason: Receipt.Reason }
        struct Nothing: Decodable {}

        let finder: String?
        let failed: Failed?
        let send: Send?
        let question: Asks?
        let toSign: ToSign?
        let stored: Nothing?
        let notStored: NotStored?
        let run: Data?
        let statements: Data?
    }

    private func message(_ step: Step) throws(Failure) -> Data { try says(take(step).send).message }

    private func says<Part>(_ part: Part?) throws(Failure) -> Part {
        guard let part else { throw .malformed }
        return part
    }

    private func take(_ step: Step) throws(Failure) -> Says {
        try call(step) { rules_add_exchange_handle(core, $0, $1, $2) }
    }

    private func ask(_ question: Question) throws(Failure) -> Says {
        try call(question) { rules_add_exchange_ask(core, $0, $1, $2) }
    }

    private func call(_ request: some Encodable,
                      _ run: (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<SignedKitReply>) -> Void) throws(Failure) -> Says {
        let bytes: Data
        do { bytes = try Bridge.encode(request) } catch { throw .malformed }
        let (_, result): (Void, Result<Says, Refusal>) = Bridge.call { reply in Bridge.withBytes(bytes) { run($0, $1, reply) } }
        switch result {
        case let .success(says):
            if let failed = says.failed { throw failed.why }
            return says
        case .failure(.badRequest): throw .outOfOrder
        case .failure: throw .malformed
        }
    }
}
