import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum VaultAccessSamples {
    static let vaultFolder = "vault-access-approval-vectors-v1"
    static let cingulateFolder = "vault-access-cards-served-v1"
    static let member = "fed-computer:5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"

    static func sample(_ file: String, folder: String = cingulateFolder) throws -> [String: Any] {
        let fixtures = TestFolders.fixtures
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent(folder).appendingPathComponent(file + ".json"))
        return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    static func record(_ file: String = "grant-with-computer-get-reply", computer: Int = 0) throws -> ElicitationRecord {
        var record = try ElicitationRecord(wire: rawCard(file))
        record.computer = computer
        return record
    }

    static func rawCard(_ file: String = "grant-with-computer-get-reply") throws -> [String: Any] {
        try #require(sample(file)["result"] as? [String: Any])
    }

    static func statementObject(_ file: String) throws -> [String: Any] {
        let statement = try #require(record(file).vaultAccess)
        return try #require(JSONSerialization.jsonObject(with: statement.bytes) as? [String: Any])
    }

    static func body(_ outer: Any, method: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: outer), method: method.rawValue)
    }

    static func bodyText(_ file: String, method: FedOperation = .consentAnswer) throws -> String {
        String(decoding: try body(sample(file), method: method), as: UTF8.self)
    }

    static func client(member: String? = VaultAccessSamples.member, key: String = "vault-test-computer") -> VaultAccessTestClient {
        let fixtures = ["grant-with-computer", "grant-without-computer", "grant-unusual-strings", "enroll-zero-grants", "enroll-four-grants"]
        var records: [String: String] = [:]
        for fixture in fixtures {
            let file = fixture + "-get-reply"
            if let raw = try? rawCard(file), let id = raw["elicitationId"] as? String,
               let body = try? bodyText(file, method: .consentGet) { records[id] = body }
        }
        let home = member == Self.member ? #"{"home":true,"home_member_id":null}"#
            : #"{"home":false,"home_member_id":"\#(Self.member)"}"#
        return VaultAccessTestClient(SecretFakeVault(computerID: key, memberID: member,
            standingReplies: [FedOperation.secretHome.rawValue: .body(home)], consentCards: records))
    }
}
