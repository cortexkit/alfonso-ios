import Foundation
import SignedKit
import Testing

enum ApprovalStandingSamples {
    private static let folder = TestFolders.fixtures.appendingPathComponent("approval-key-standing-v1-pretag")

    private static func recorded(_ caseName: String) throws -> [String: String] {
        let cases = try ConfigConsentSamples.json(folder, "cases.json")
        return try #require((cases["paired"] as? [String: [String: String]])?[caseName])
    }

    static func reply(_ caseName: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: recorded(caseName))
    }

    static func fingerprint() throws -> String {
        try #require(recorded("counts")["fingerprint"])
    }

    static func session(_ id: UInt64 = 1, offersStanding: Bool = true) throws -> ApprovalStanding.Session {
        try .init(id: id, pairing: "pairing", account: "account", key: fingerprint(),
                  offersStanding: offersStanding, offersRegister: true)
    }
}
