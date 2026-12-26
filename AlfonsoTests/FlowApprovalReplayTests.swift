import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// A card answer and a vault approval are distinct receipts. These are the
/// vault's recorded approvals; the card replies are in FlowEntryCardRecordingTests.
struct FlowApprovalReplayTests {
    private typealias Object = [String: Any]

    private func examples() throws -> Object {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/vault-app-approval-vectors-v2.1")
        let sums = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        let data = try Data(contentsOf: directory.appendingPathComponent("cases.json"))
        try #require(Hex.lowercase(Data(SHA256.hash(data: sums))) == "5dc353df6a260b8f4f5a33babad84914d566f5f837ae43ad00f52634c6bc8e20")
        let parts = String(decoding: sums, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
        try #require(parts == [Hex.lowercase(Data(SHA256.hash(data: data))), "cases.json"])
        return try #require(JSONSerialization.jsonObject(with: data) as? Object)
    }

    private func reply(_ call: Object, method: String) throws -> Data {
        try #require(call["method"] as? String == method)
        let body = try #require(call["body"] as? Object)
        return try JSONSerialization.data(withJSONObject: #require(body["result"]))
    }

    @Test(arguments: ["paired_phone", "paired_desktop"])
    func oneApprovalCoversEveryRequestInOrder(_ approver: String) throws {
        let sample = try examples()
        let instant = try #require(sample["at_ms"] as? Int64)
        let keys = try #require(sample["phone_keys_register_params"] as? [String: [String: String]])
        let publicKey = try #require(keys[approver]?["approval_pub"].flatMap { Hex.data($0, length: 130) })
        let cases = try #require(sample["cases"] as? [Object]).filter {
            $0["approver"] as? String == approver && $0["name"] as? String != "grant_conflict"
        }
        let expected = ["approve_saved_key": ["saved"], "approve_connect": ["connection"],
                        "approve_mixed_flow": ["saved", "connection", "secret"]]
        try #require(cases.count == expected.count && Set(cases.compactMap { $0["name"] as? String }) == Set(expected.keys))
        for item in cases {
            let name = try #require(item["name"] as? String)
            let route = try #require(item["route"] as? String)
            let prefix = approver == "paired_phone" ? "fed-phone:" : "fed-app:"
            try #require(route.hasPrefix(prefix))
            let entries = try #require(item["flow_requests"] as? [Object])
            var types: [String] = []
            var requests: [SecretUseRequest] = []
            var identities: [SecretFlowIdentity] = []
            for entry in entries {
                let result = try reply(entry, method: "secret.request_flow_approval")
                // The vault returns the same approval_required fields for a
                // flow request as for a delete. The statement type differs.
                let request = try SecretReply.deleteRequest(from: result)
                let statement = try SecretFlowStatement(bytes: request.statement)
                try #require(statement.requestID == request.requestID)
                try #require(statement.requestExpiresAtMillis == request.expiresAtMillis)
                try #require(statement.askingMemberID == nil)
                identities.append(statement.flow)
                switch statement.entry {
                case .credential: types.append("saved")
                case .connect: types.append("connection")
                case .secret: types.append("secret")
                }
                requests.append(SecretUseRequest(requestID: request.requestID, statement: request.statement,
                                                 expiresAtMillis: request.expiresAtMillis))
            }
            try #require(types == expected[name])
            let flow = try #require(identities.first)
            #expect(identities.allSatisfy { $0 == flow })
            let check = SecretApprovalDispatchCheck(requests: requests, duration: .version,
                clock: { Date(timeIntervalSince1970: Double(instant) / 1000) })
            #expect(check.currentFault == nil)
            let calls = try #require(item["approvals"] as? [Object])
            try #require(calls.count == 1)
            let params = try #require(calls[0]["params"] as? [String: String])
            let envelope = try #require(params["envelope_b64url"].flatMap(Base64URL.decode))
            let signature = try #require(params["signature_b64url"].flatMap(Base64URL.decode))
            let built = try SecretEnvelope(decision: .allow, duration: .version, grantExpiresAtMillis: 0,
                issuedAtMillis: instant, deviceFingerprint: String(route.dropFirst(prefix.count)),
                items: requests.map { .init(requestID: $0.requestID, statementSHA256: $0.statementSHA256) }).canonicalBytes()
            #expect(envelope == built)
            #expect(SecretSignature.isValid(signature, for: built, publicKey: publicKey))
            let results = try SecretReply.results(from: reply(calls[0], method: "secret.approve"))
            #expect(results.map(\.requestID) == requests.map(\.requestID))
            #expect(results.allSatisfy { $0.isGranted })

            // Only the ordinary secret is listed. An empty list cannot tell us
            // whether the vault approved either of the other two permissions.
            let followUp = try #require(item["follow_up"] as? Object)
            let secrets = try SecretReply.list(from: reply(followUp, method: "secret.list"))
            if name == "approve_mixed_flow" {
                let grants = secrets.flatMap(\.flowGrants)
                try #require(grants.count == 1)
                #expect(grants[0].installID == flow.installID)
                #expect(grants[0].flowID == flow.flowID)
                #expect(grants[0].version == flow.version)
            } else {
                #expect(secrets.isEmpty)
            }
        }
    }

    @Test func aConflictingKeyIsARefusalNotAnApprovalWithNoResults() throws {
        let cases = try #require(try examples()["cases"] as? [Object])
        let row = try #require(cases.first { $0["name"] as? String == "grant_conflict" })
        let calls = try #require(row["approvals"] as? [Object])
        try #require(calls.count == 2)
        let first = try SecretReply.results(from: reply(calls[0], method: "secret.approve"))
        try #require(first.count == 1 && first[0].isGranted)
        let second = try reply(calls[1], method: "secret.approve")
        let refusal = try #require(SecretRefusal(reply: second))
        #expect(refusal.known == .grantConflict)
        #expect(!refusal.isRetryable)
        #expect(throws: SecretReplyFault.self) { try SecretReply.results(from: second) }
    }
}
