import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite struct VaultAccessApprovalTests {
    private typealias F = VaultAccessSamples

    @Test func bothProducersServeTheSameStatements() throws {
        let rows = try #require(F.sample("cases", folder: F.vaultFolder)["statements"] as? [[String: Any]])
        let list = try ElicitationReplyParser.page(from: #require(F.sample("phone-list-reply")["result"]))
        #expect(rows.count == 5)
        #expect(list.records.count == 5)
        #expect(list.unreadable.isEmpty)
        for row in rows {
            let encodedStatement = try #require(row["statement_b64url"] as? String)
            let statementBytes = try #require(Base64URL.decode(encodedStatement))
            let name = try #require(row["name"] as? String).replacingOccurrences(of: "_", with: "-")
            let record = try F.record(name + "-get-reply")
            let statement = try #require(record.vaultAccess)
            #expect(record.isVaultAccess)
            #expect(list.records.contains(record))
            #expect(statement.bytes == statementBytes)
            #expect(statement.bytes == Data(try #require(row["statement_utf8"] as? String).utf8))
            #expect(statement.statementSHA256 == row["statement_sha256"] as? String)
        }
        let unusual = try #require(F.record("grant-unusual-strings-get-reply").vaultAccess)
        #expect(unusual.principal == "reserved:módulo.ñ/β:1 (test)")
        #expect(unusual.grants.first?.selector == "apikey:café-☕/über.prod")
        #expect(try F.record("enroll-zero-grants-get-reply").vaultAccess?.grants == [])
        #expect(try F.record("enroll-four-grants-get-reply").vaultAccess?.grants.count == 4)
        #expect(try F.record("grant-without-computer-get-reply").vaultAccess?.computer == nil)
    }

    @Test func vaultApprovalsAreListed() throws {
        let result = try #require(F.sample("phone-list-reply")["result"])
        let unfiltered = try ElicitationReplyParser.page(from: result)
        try #require(unfiltered.records.count == 5)
        let reply = try CingulateListReply(raw: result)
        let page = try #require(reply.page)
        #expect(page.records == unfiltered.records)
    }

    @Test func malformedStatementsCannotBeRepairedIntoAReadableCard() throws {
        let original = try F.statementObject("enroll-four-grants-get-reply")
        let edits: [(String, Any)] = [
            ("v", "ck-manifest-binding-statement/v1"), ("extra", true), ("computer", NSNull()),
            ("computer", "fed-computer:ABC"), ("principal", "reserved:sample-four-grants"),
            ("proposed_name", "a"), ("final_name", String(repeating: "a", count: 33)), ("final_name", "other-valid"),
            ("op_sha256", String(repeating: "X", count: 64)), ("request_id", String(repeating: "A", count: 64)),
            ("issued_at_ms", true), ("expires_at_ms", 9_007_199_254_740_992 as Int64), ("expires_at_ms", 4_000_003_600_001 as Int64),
            ("display_name", NSNull()), ("display_name", ""), ("display_name", " leading"), ("display_name", "two\u{0085}lines"),
            ("display_name", "two\u{2028}lines"), ("display_name", "bidi\u{2067}text"), ("display_name", "zero\u{200D}width"),
            ("display_name", String(repeating: "e\u{0301}", count: 21)),
        ]
        for (key, value) in edits {
            var edited = original
            edited[key] = value
            let bytes = try #require(SecretCanonicalJSON.encode(edited))
            #expect(throws: VaultAccessStatement.Invalid.self, "Invalid field: \(key)") { try VaultAccessStatement(bytes: bytes) }
        }
        var edited = original
        edited["display_name"] = String(repeating: "e\u{0301}", count: 20)
        #expect(try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(edited))).displayName?.unicodeScalars.count == 40)

        let canonical = try #require(SecretCanonicalJSON.encode(original))
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: Data([0x20]) + canonical) }
        let duplicate = Data(#"{"v":"ck-vault-access-statement/v1","#.utf8) + canonical.dropFirst()
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: duplicate) }
        var raw = try F.rawCard()
        raw["expiresAtMs"] = 4_000_003_600_001 as Int64
        #expect(try ElicitationRecord(wire: raw).vaultAccess == nil)
    }

    @Test func grantCountSelectorsOperationsAndReservedNamespacesAreChecked() throws {
        var grant = try F.statementObject("grant-with-computer-get-reply")
        func exact(_ selector: String, operation: String = "read") -> [String: String] {
            ["operation": operation, "selector": selector, "selector_kind": "exact"]
        }
        let rejected: [[[String: String]]] = [
            [], [exact("x"), exact("y")], [exact("")], [exact("secret", operation: "sign")],
            [["operation": "read", "selector": "A-long-name", "selector_kind": "category"]],
            [exact("signing:bus-leaf:\u{0301}x")], [exact("kem:secret-deposit:x")], [exact("opaque:github-app-webhook:id")],
        ]
        for grants in rejected {
            grant["grants"] = grants
            let bytes = try #require(SecretCanonicalJSON.encode(grant))
            #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: bytes) }
        }
        var enroll = try F.statementObject("enroll-four-grants-get-reply")
        enroll["grants"] = Array(repeating: exact("credential"), count: 5)
        let five = try #require(SecretCanonicalJSON.encode(enroll))
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: five) }

        grant["principal"] = "reserved:callosum"
        grant["grants"] = [exact("kem:vault-transfer:arbitrary suffix")]
        #expect(try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(grant))).grants.count == 1)
        grant["principal"] = "reserved:callosum|other"
        let invalidPrincipal = try #require(SecretCanonicalJSON.encode(grant))
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: invalidPrincipal) }
    }
}
