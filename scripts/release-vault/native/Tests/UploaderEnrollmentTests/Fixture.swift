import Foundation
@testable import UploaderEnrollment

let consumerName = "alfonso-ios-release"
let credentialName = "tokenkey:appstoreconnect:ckioskey"
let requestID = String(repeating: "1c", count: 32)
let secretBytes = [UInt8](repeating: 0xa4, count: 32)
let secret = String(repeating: "a4", count: 32)
/// SHA-256 of the 32 raw bytes 0xa4, computed outside Swift. The hash of the
/// 64-character hex text would be 42c1d816…, so this pins hashing of the
/// decoded bytes.
let secretHash = "86290a0505de9b7d913963007954d1d0c401ba77d3b5e72c2ac98487bf1ef9ef"
let token = String(repeating: "7d", count: 32)

/// Writes a state document by hand, with the sorted keys and spelling the
/// helper is expected to use, so encoding is checked against an independent
/// definition.
func stateJSON(
    phase: String,
    requestId: String? = nil,
    requestSecret: String? = nil,
    token: String? = nil,
    tokenGeneration: String? = nil,
    version: String = "1",
    consumer: String = consumerName,
    credential: String = credentialName
) -> String {
    var fields = [#""consumer":"\#(consumer)""#, #""credential":"\#(credential)""#, #""phase":"\#(phase)""#]
    if let requestId { fields.append(#""requestId":"\#(requestId)""#) }
    if let requestSecret { fields.append(#""requestSecret":"\#(requestSecret)""#) }
    if let token { fields.append(#""token":"\#(token)""#) }
    if let tokenGeneration { fields.append(#""tokenGeneration":\#(tokenGeneration)"#) }
    fields.append(#""version":\#(version)"#)
    return "{" + fields.joined(separator: ",") + "}"
}

let preparedJSON = stateJSON(phase: "prepared", requestSecret: secret)
let pendingJSON = stateJSON(phase: "pending", requestId: requestID, requestSecret: secret)
let collectingJSON = stateJSON(phase: "collecting", requestId: requestID)
let deniedJSON = stateJSON(phase: "denied", requestId: requestID)
let approvedJSON = stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: "1")

let expectedProposal = EnrollmentProposal(
    name: "alfonso-ios-release",
    displayName: "Alfonso TestFlight uploader",
    requestSecretHash: secretHash,
    requestedGrants: [EnrollmentGrant(exactSelector: "tokenkey:appstoreconnect:ckioskey", operation: .read)]
)
let expectedPoll = EnrollmentPoll(requestID: requestID, requestSecret: secret)
let approval = EnrollmentPollReply.approved(name: consumerName, token: token, tokenGeneration: 1)

let proposed = EnrollmentResult(.proposed, requestID: requestID)
let pendingResult = EnrollmentResult(.pending, requestID: requestID)
let approvedResult = EnrollmentResult(.approved, requestID: requestID)
let deniedResult = EnrollmentResult(.denied, requestID: requestID)
let recovery = EnrollmentResult(.recoveryRequired, requestID: requestID)
let failure = EnrollmentResult(.failed)

/// An error whose text holds every secret, to show none of it reaches a result.
struct SyntheticError: Error, CustomStringConvertible {
    var description: String { "synthetic private detail: \(secret) \(token)" }
}

/// One object standing in for the vault transport, the Keychain, the lock
/// and the random source, recording every call in order.
final class Fixture: @unchecked Sendable, EnrollmentTransport, EnrollmentConnection, EnrollmentStateStore,
    EnrollmentLock, EnrollmentSecretSource
{
    private let guardLock = NSLock()
    private var _raw: Data?
    private var _events: [String] = []
    private var _proposals: [EnrollmentProposal] = []
    private var _polls: [EnrollmentPoll] = []
    private var held = false

    // Behaviour switches, set by a test before it runs the helper.
    var randomBytesResult: @Sendable () throws -> [UInt8] = { secretBytes }
    var loadError: (any Error)?
    var connectError: (any Error)?
    /// Returns the error a write of the given phase should fail with.
    var writeError: @Sendable (String) -> (any Error)? = { _ in nil }
    var proposalReply: @Sendable () async throws -> String = { requestID }
    var pollReply: @Sendable () async throws -> EnrollmentPollReply = { .pending }

    init(_ initial: String? = nil) {
        _raw = initial.map { Data($0.utf8) }
    }

    var enrollment: UploaderEnrollment {
        UploaderEnrollment(transport: self, store: self, lock: self, secretSource: self)
    }

    func run(_ arguments: String...) async -> EnrollmentResult {
        await enrollment.run(arguments: arguments)
    }

    var raw: String? { guardLock.withLock { _raw.map { String(decoding: $0, as: UTF8.self) } } }
    var events: [String] { guardLock.withLock { _events } }
    var proposals: [EnrollmentProposal] { guardLock.withLock { _proposals } }
    var polls: [EnrollmentPoll] { guardLock.withLock { _polls } }

    private func record(_ event: String) {
        guardLock.withLock { _events.append(event) }
    }

    // MARK: EnrollmentLock

    func acquire() throws -> any EnrollmentLockHandle {
        try guardLock.withLock {
            if held { throw SyntheticError() }
            held = true
            _events.append("lock")
        }
        return Handle(fixture: self)
    }

    private struct Handle: EnrollmentLockHandle {
        let fixture: Fixture
        func release() {
            fixture.guardLock.withLock {
                fixture.held = false
                fixture._events.append("unlock")
            }
        }
    }

    // MARK: EnrollmentStateStore

    func load() throws -> Data? {
        record("load")
        if let loadError { throw loadError }
        return guardLock.withLock { _raw }
    }

    func create(_ state: Data) throws {
        let phase = Self.phase(of: state)
        record("create:\(phase)")
        if let error = writeError(phase) { throw error }
        try guardLock.withLock {
            guard _raw == nil else { throw SyntheticError() }
            _raw = state
        }
    }

    func replace(_ state: Data) throws {
        let phase = Self.phase(of: state)
        record("replace:\(phase)")
        if let error = writeError(phase) { throw error }
        try guardLock.withLock {
            guard _raw != nil else { throw SyntheticError() }
            _raw = state
        }
    }

    private static func phase(of state: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: state) as? [String: Any]
        return object?["phase"] as? String ?? "?"
    }

    // MARK: EnrollmentSecretSource

    func randomBytes() throws -> [UInt8] {
        record("secret")
        return try randomBytesResult()
    }

    // MARK: EnrollmentTransport and EnrollmentConnection

    func connect() async throws -> any EnrollmentConnection {
        record("connect")
        if let connectError { throw connectError }
        return self
    }

    func propose(_ proposal: EnrollmentProposal) async throws -> String {
        guardLock.withLock {
            _events.append("propose")
            _proposals.append(proposal)
        }
        return try await proposalReply()
    }

    func poll(_ poll: EnrollmentPoll) async throws -> EnrollmentPollReply {
        guardLock.withLock {
            _events.append("poll")
            _polls.append(poll)
        }
        return try await pollReply()
    }

    func close() async {
        record("close")
    }
}
