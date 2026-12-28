import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's `phone-synced-change-v1.1` samples, copied byte for byte from
/// Claustrum's tag of that name into `Fixtures/phone-synced-change-v1`.
///
/// Each case runs on one vault, the desk, which has switched to fleet
/// permissions and syncs `team-key` with the laptop and the studio. A case is
/// a list of phone-route steps in the order they ran: `secret.list` first,
/// then the two `secret.delete` calls (the statement request and the signed
/// answer), and whatever came after. Every reply is the route's `result`
/// body.
enum SyncedChangeSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-synced-change-v1")
    /// The SHA-256 of `SHA256SUMS` itself, which lists `cases.json`.
    static let sumsSHA256 = "eb2ebada9ff53ff2d27ada2ff5fd1f069ddd849a63247fece1b02ca203feae2b"

    static let caseNames = [
        "delete_granted", "delete_granted_identical_copies", "delete_refused_stale_set",
        "delete_refused_statement_outdated", "delete_refused_two_versions",
    ]

    /// The desk's member id, which every statement names.
    static let desk = "fed-computer:de5c0000000000000000000000000001"
    /// The phone's fingerprint as the rig registered it, which every envelope
    /// names.
    static let phoneFingerprint = "9407e000000000000000000000000004"
    /// The sync items the laptop and the studio publish `team-key` under.
    static let laptopItem = "1a970000000000000000000000000011"
    static let studioItem = "57d10000000000000000000000000011"
    /// The moment every recorded envelope was issued (`issued_at_ms`).
    static let issuedAt = Date(timeIntervalSince1970: 1_766_000_000)
    /// The rig's test-only phone key: P-256 with every private key byte 0x1f.
    static let phoneSeed = Data(repeating: 0x1f, count: 32)

    /// One recorded phone-route step.
    struct Step {
        let method: String
        let params: [String: Any]
        let result: [String: Any]

        /// The `result` body, as the transport hands it to the phone.
        func text() throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
        }

        /// The params as the fake vault records them: every value a string.
        func stringParams() throws -> [String: String] {
            var out: [String: String] = [:]
            for (key, value) in params {
                out[key] = try #require(value as? String, "\(method): param \(key) isn't a string")
            }
            return out
        }
    }

    static func steps(_ name: String) throws -> [Step] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try #require(root["cases"] as? [String: Any])
        let named = try #require(cases[name] as? [String: Any], "\(name): no such case")
        let rows = try #require(named["steps"] as? [[String: Any]], "\(name): no steps")
        return try rows.map { row in
            #expect(row["vault"] as? String == "desk", "\(name)")
            #expect(row["route"] as? String == "phone", "\(name)")
            let request = try #require(row["request"] as? [String: Any])
            let reply = try #require(row["reply"] as? [String: Any])
            return Step(method: try #require(request["method"] as? String),
                        params: try #require(request["params"] as? [String: Any]),
                        result: try #require(reply["result"] as? [String: Any]))
        }
    }

    /// The statement bytes a statement step's reply carries.
    static func statement(_ step: Step) throws -> Data {
        let text = try #require(step.result["statement_b64url"] as? String, "\(step.method): no statement")
        return try #require(Base64URL.decode(text))
    }

    /// What one recorded statement says.
    struct Statement: Equatable {
        let requestID: String
        let incarnation: String
        /// Nil for a `v1` statement.
        let items: [SecretDeleteStatement.Item]?
    }

    static func item(_ id: String, _ version: Int64) -> SecretDeleteStatement.Item {
        SecretDeleteStatement.Item(itemID: id, version: version)
    }

    /// The statement each case's first `secret.delete` issued, and the one a
    /// later request issued when the case recorded one. Nil when the request
    /// was refused.
    static func statements(_ name: String) -> (first: Statement?, followUp: Statement?) {
        switch name {
        case "delete_granted":
            (Statement(requestID: "01KCPWTZ000000000000000002", incarnation: "00000000000000000000000000000001",
                       items: [item(laptopItem, 1)]), nil)
        case "delete_granted_identical_copies":
            (Statement(requestID: "01KCPWTZ000000000000000004", incarnation: "00000000000000000000000000000003",
                       items: [item(laptopItem, 1), item(studioItem, 1)]), nil)
        case "delete_refused_stale_set":
            (Statement(requestID: "01KCPWTZ000000000000000006", incarnation: "00000000000000000000000000000005",
                       items: [item(laptopItem, 1)]),
             Statement(requestID: "01KCPWTZ000000000000000007", incarnation: "00000000000000000000000000000008",
                       items: [item(laptopItem, 2)]))
        case "delete_refused_statement_outdated":
            (Statement(requestID: "01KCPWTZ000000000000000010", incarnation: "00000000000000000000000000000009",
                       items: nil),
             Statement(requestID: "01KCPWTZ000000000000000011", incarnation: "00000000000000000000000000000009",
                       items: [item("0000000000000000000000000000000c", 1)]))
        default:
            (nil, nil)
        }
    }

    /// The deposit keys the desk names itself with, so the session checks
    /// each statement against the desk.
    static let depositKeys =
        #"{"member_id":"fed-computer:de5c0000000000000000000000000001","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"}]}"#

    static func operation(_ method: String) throws -> FedOperation {
        try #require(FedOperation(rawValue: method), "\(method): not a phone operation")
    }
}

/// Delete statement replies built for tests whose fake vault holds a secret
/// the samples don't record.
enum SecretDeleteStatementReplies {
    /// A `ck-secret-delete-statement/v1` reply naming `name` on
    /// `SecretFakeVault.memberID`, canonical as the vault writes it.
    static func v1(
        name: String, kind: String = "agent_api_key", incarnation: String,
        requestID: String = "01HF7YAT000000000000000009", expiresAtMillis: Int64 = 1_700_000_600_000
    ) throws -> String {
        let statement: [String: Any] = [
            "v": SecretDeleteStatement.tag, "request_id": requestID, "member_id": SecretFakeVault.memberID,
            "secret": ["name": name, "kind": kind, "incarnation": incarnation],
            "request_expires_at_ms": NSNumber(value: expiresAtMillis),
        ]
        let bytes = try #require(SecretCanonicalJSON.encode(statement))
        return #"{"status":"approval_required","request_id":"\#(requestID)","statement_b64url":"\#(Base64URL.encode(bytes))","expires_at_ms":\#(expiresAtMillis)}"#
    }
}
