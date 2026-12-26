import Foundation
import Testing
@testable import EnrollmentCLI
@testable import UploaderEnrollment

struct VaultWireTests {
    @Test func exactGrantAndOneTimeCollection() throws {
        let hash = String(repeating: "a", count: 64)
        let proposal = EnrollmentProposal(name: "consumer", displayName: "Example", requestSecretHash: hash,
            requestedGrants: [.init(exactSelector: "fixture:sample", operation: .read)])
        let expected: NSDictionary = ["proposed_name": "consumer", "display_name": "Example",
            "request_secret_hash": hash, "requested_grants": [["selector": ["exact": "fixture:sample"], "operation": "read"]]]
        #expect(expected.isEqual(to: VaultWire.proposal(proposal)))
        let request = EnrollmentPoll(requestID: "request-id", requestSecret: hash)
        #expect(VaultWire.collection(request) as? [String: String] == ["request_id": "request-id", "request_secret": hash])
    }

    // Recorded replies use normalized IDs, not real requests or credentials.
    // https://github.com/cortexkit/claustrum/blob/7f97791f/crates/credentials-module/tests/fixtures/enrollment_wire_contract.json
    @Test func acceptsRecordedReplies() throws {
        #expect(try VaultWire.requestID(["result": ["request_id": "request-id"]]) == "request-id")
        #expect(try VaultWire.outcome(["result": ["status": "pending"]]) == .pending)
        #expect(try VaultWire.outcome(["result": ["status": "denied"]]) == .denied)
        let token = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
        let reply: VaultWire.Object = ["status": "approved", "name": "consumer", "token": token, "token_generation": 1]
        #expect(try VaultWire.outcome(["result": reply]) == .approved(name: "consumer", token: token, tokenGeneration: 1))
    }

    @Test func noUnknownReplyCanRestorePending() {
        let error = ["class": "transient", "code": "store_error"]
        let invalid: [VaultWire.Object] = [[:], ["status": "pending"], ["result": ["error": error]],
            ["result": ["status": "pending"], "error": error], ["result": ["status": "pending", "error": error]],
            ["result": ["status": "approved"]], ["result": ["status": "later"]]]
        for reply in invalid {
            #expect(throws: VaultWire.Failure.self) { try VaultWire.outcome(reply) }
        }
        for generation: Any in [true, 0, -1, 0.1, "1", NSNull()] as [Any] {
            let body: VaultWire.Object = ["status": "approved", "name": "consumer", "token": "test", "token_generation": generation]
            #expect(throws: VaultWire.Failure.self) { try VaultWire.outcome(["result": body]) }
        }
    }
}
