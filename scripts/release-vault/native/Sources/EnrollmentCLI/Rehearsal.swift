import Foundation
import os
import UploaderEnrollment

/// A proposal, a pending reply and an approval against invented values in
/// memory. It never reaches the vault, the Keychain or the lock file.
enum RehearsalRun {
    static func outcome() async -> CommandOutcome {
        let rig = Rehearsal()
        let enrollment = UploaderEnrollment(transport: rig, store: rig, lock: rig, secretSource: rig)
        var lines: [String] = []
        for mode in [EnrollmentMode.propose, .collect, .collect] {
            let result = await enrollment.run(mode)
            lines.append("Simulation: \(result.jsonLine)")
            if !result.succeeded { return CommandOutcome(lines: lines, succeeded: false) }
        }
        return CommandOutcome(lines: lines, succeeded: true)
    }
}

private final class Rehearsal: EnrollmentTransport, EnrollmentConnection, EnrollmentStateStore,
                               EnrollmentLock, EnrollmentLockHandle, EnrollmentSecretSource {
    private let state = OSAllocatedUnfairLock<Data?>(initialState: nil)
    private let polls = OSAllocatedUnfairLock(initialState: 0)
    func acquire() throws -> any EnrollmentLockHandle { self }
    func release() {}
    func load() throws -> Data? { state.withLock { $0 } }
    func create(_ data: Data) throws { state.withLock { $0 = data } }
    func replace(_ data: Data) throws { state.withLock { $0 = data } }
    func randomBytes() throws -> [UInt8] { Array(0..<32) }
    func connect() async throws -> any EnrollmentConnection { self }
    func close() async {}
    func propose(_ proposal: EnrollmentProposal) async throws -> String {
        guard let grants = VaultWire.proposal(proposal)["requested_grants"] as? [VaultWire.Object],
              grants.count == 1, grants[0]["operation"] as? String == "read",
              grants[0]["selector"] as? [String: String] == ["exact": UploaderEnrollmentIdentity.credential]
        else { throw VaultWire.Failure.invalidReply }
        return try VaultWire.requestID(["result": ["request_id": String(repeating: "ac", count: 32)]])
    }
    func poll(_ poll: EnrollmentPoll) async throws -> EnrollmentPollReply {
        guard VaultWire.collection(poll)["request_id"] as? String == String(repeating: "ac", count: 32)
        else { throw VaultWire.Failure.invalidReply }
        let first = polls.withLock { $0 += 1; return $0 == 1 }
        if first { return try VaultWire.outcome(["result": ["status": "pending"]]) }
        let result: VaultWire.Object = ["status": "approved", "name": UploaderEnrollmentIdentity.consumer,
            "token": String(repeating: "bf", count: 32), "token_generation": 1]
        return try VaultWire.outcome(["result": result])
    }
}
