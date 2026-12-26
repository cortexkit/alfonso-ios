import Foundation

/// The single consumer this helper enrolls, and the single credential it asks for.
/// None of these are configurable: a different consumer or credential is a
/// different helper.
public enum UploaderEnrollmentIdentity {
    public static let consumer = "alfonso-ios-release"
    public static let displayName = "Alfonso TestFlight uploader"
    /// The one credential the consumer may read. It is requested by exact
    /// selector only; there is no list, category or fallback request.
    public static let credential = "tokenkey:appstoreconnect:ckioskey"
}

/// The two commands the helper accepts.
public enum EnrollmentMode: String, Sendable, CaseIterable {
    /// Ask the vault owner to approve read access, or report the request
    /// already waiting for approval.
    case propose
    /// Ask once whether the waiting request was approved, and store the
    /// result.
    case collect

    /// Accepts exactly one argument naming a mode; anything else is refused.
    public init?(arguments: [String]) {
        guard arguments.count == 1, let mode = EnrollmentMode(rawValue: arguments[0]) else { return nil }
        self = mode
    }
}

/// The sanitized outcome of one run. It never carries an error description,
/// a secret, a secret hash or a token.
public enum EnrollmentStatus: String, Sendable, CaseIterable {
    /// Nothing is stored. Only reading the state reports this.
    case missing
    /// A secret is stored, but the vault has not acknowledged a proposal for
    /// it. Only reading the state reports this.
    case prepared
    case proposed
    case pending
    case approved
    case denied
    /// The outcome of a poll is unknown (lost reply, refused reply, or a
    /// failed write after the poll). Polling again could not be trusted, so
    /// the request needs the vault owner's attention.
    case recoveryRequired = "recovery_required"
    /// The process is not signed with the entitlement the data protection
    /// Keychain requires, so no state could be read or written.
    case keychainEntitlementMissing = "keychain_entitlement_missing"
    /// The Keychain is still locked, because nobody has unlocked this computer
    /// since it started.
    case keychainLocked = "keychain_locked"
    case failed
    case invalidMode = "invalid_mode"
}

public struct EnrollmentResult: Sendable, Equatable {
    public let status: EnrollmentStatus
    /// The vault's public request ID, always 64 lowercase hex characters.
    /// Present for proposed, pending, approved, denied and recovery_required.
    public let requestID: String?

    init(_ status: EnrollmentStatus, requestID: String? = nil) {
        self.status = status
        self.requestID = requestID
    }

    /// True for the outcomes that leave enrollment on track.
    public var succeeded: Bool {
        status == .proposed || status == .pending || status == .approved
    }

    /// One line of JSON holding only the status and the public request ID.
    /// Both values come from fixed vocabularies (a status name, or a
    /// validated lowercase hex ID), so they need no escaping.
    public var jsonLine: String {
        if let requestID {
            return #"{"status":"\#(status.rawValue)","requestId":"\#(requestID)"}"#
        }
        return #"{"status":"\#(status.rawValue)"}"#
    }
}

// MARK: - Transport

/// One requested grant: read access to a credential named exactly.
public struct EnrollmentGrant: Sendable, Equatable {
    public enum Operation: String, Sendable { case read }

    public let exactSelector: String
    public let operation: Operation
}

/// The proposal sent to the vault.
public struct EnrollmentProposal: Sendable, Equatable {
    public let name: String
    public let displayName: String
    /// Lowercase hex SHA-256 of the 32 raw secret bytes.
    public let requestSecretHash: String
    public let requestedGrants: [EnrollmentGrant]
}

/// The one-shot poll sent to the vault. It carries the request secret, so its
/// description is redacted.
public struct EnrollmentPoll: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let requestID: String
    /// Lowercase hex encoding of the 32 raw secret bytes.
    public let requestSecret: String

    public var description: String { "EnrollmentPoll(requestID: \(requestID), requestSecret: <redacted>)" }
    public var debugDescription: String { description }
}

/// A poll reply the transport understood. A reply it cannot map to one of
/// these cases must be thrown as an error, which the helper treats as an
/// unknown outcome.
public enum EnrollmentPollReply: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    case pending
    case denied
    /// `name` is the consumer the vault enrolled, `token` the bearer it
    /// issued, and `tokenGeneration` its positive generation number.
    case approved(name: String, token: String, tokenGeneration: Int64)

    public var description: String {
        switch self {
        case .pending: "pending"
        case .denied: "denied"
        case .approved(let name, _, let generation):
            "approved(name: \(name), token: <redacted>, tokenGeneration: \(generation))"
        }
    }

    public var debugDescription: String { description }
}

/// Opens connections to the vault. The helper connects at most once per run.
public protocol EnrollmentTransport: Sendable {
    func connect() async throws -> any EnrollmentConnection
}

/// One open connection. The helper sends at most one request on it and then
/// closes it, whether or not the request succeeded.
public protocol EnrollmentConnection: Sendable {
    /// Sends the proposal and returns the vault's public request ID.
    func propose(_ proposal: EnrollmentProposal) async throws -> String
    /// Polls once. The vault may consume a one-time token on this call even
    /// if no reply arrives, so the helper never repeats it.
    func poll(_ poll: EnrollmentPoll) async throws -> EnrollmentPollReply
    /// Must not throw: once a reply is stored, closing cannot change the
    /// outcome.
    func close() async
}

// MARK: - Local dependencies

/// Errors a state store may throw. `unavailable` and any other error are
/// reported as `failed`.
public enum EnrollmentStoreError: Error, Sendable, Equatable {
    /// The process lacks the entitlement the data protection Keychain needs.
    case missingEntitlement
    /// The Keychain refuses until this computer has been unlocked once.
    case locked
    /// Any other Keychain failure.
    case unavailable
}

/// Holds the one encoded enrollment state. There is deliberately no delete:
/// a state is only ever created once and then replaced in place.
public protocol EnrollmentStateStore: Sendable {
    /// Returns nil only when no state exists; any read failure throws.
    func load() throws -> Data?
    /// Creates the state; must fail if one already exists.
    func create(_ state: Data) throws
    /// Atomically replaces the existing state; must fail if none exists.
    func replace(_ state: Data) throws
}

/// An exclusive lock held for a whole run, across every await.
public protocol EnrollmentLock: Sendable {
    /// Throws if another holder has the lock and does not release it within
    /// the time this lock is set to wait, which may be zero.
    func acquire() throws -> any EnrollmentLockHandle
}

public protocol EnrollmentLockHandle: Sendable {
    /// Called exactly once, when the run finishes.
    func release()
}

/// Supplies fresh request secrets.
public protocol EnrollmentSecretSource: Sendable {
    /// Returns 32 cryptographically random bytes.
    func randomBytes() throws -> [UInt8]
}
