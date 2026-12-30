import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's fleet reader recordings. The v1.1 folder separates the vault
/// member (`…0a`) from the daemon machine (`…0b`) in approvals and removals.
enum SecretFleetReaderSamples {
    static let taggedFolder = TestFolders.fixtures
        .appendingPathComponent("secret-fleet-readers-v1")
    static let folder = taggedFolder.deletingLastPathComponent()
        .appendingPathComponent("secret-fleet-readers-v1.1")
    /// The vault every recording was made on.
    static let vaultMemberID = "fed-computer:0000000000000000000000000000000a"
    /// Each tagged file's digest. The vault published these with the tag.
    static let inventory: [String: String] = [
        "README.md": "8ce94228e155a429c3fce3ad6f035178657a12512d8ff382e8d693adb086d1e3",
        "approve-envelopes.json": "3d0976c45747a2eb545aaf6fd8ad068ba323005de101bb7edd98b54f95835042",
        "card-answers.json": "8143724d8f9f9b0f629f6db2e27bd33820ba97519ca881eba24fdffd5b3b7b06",
        "check.rs": "6def38191dff5f8302b66d9227163adb82cb0a5cfbbfe62ffc4cd4d30052e184",
        "flow-requests.json": "4bcdd8d407e6af22ff794a6623079c5e5fc697c2239a6961cd6e902750e25179",
        "removals.json": "22d19cd146e3f33d1d950da1ca60fea2685cb8e24eb5eb6d7bfe92de6913e3dc",
        "switch-cards.json": "3741bfff40612a38288bb3dcb7b37eb3ba0b057b09f93f0f4d75387fdf41f8f4",
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func array(_ name: String) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: data(name)) as? [[String: Any]])
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    /// A strict unpadded base64url member, decoded.
    static func bytes(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(Base64URL.decode))
    }

    /// A recorded reply as the JSON text a fake computer answers with.
    static func text(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    static func sha256(_ data: Data) -> String {
        Hex.lowercase(Data(SHA256.hash(data: data)))
    }

    /// The moment `millis` milliseconds after 1970, as a clock the phone reads
    /// back to exactly that millisecond. Half a millisecond is added because
    /// a `Date` keeps a floating-point count of seconds since 2001, and the
    /// exact millisecond can come back one lower once rounded down.
    static func date(millis: Int64) -> Date {
        Date(timeIntervalSince1970: (Double(millis) + 0.5) / 1_000)
    }

    /// One `approve-envelopes.json` case, by its name.
    static func approveCase(_ name: String) throws -> [String: Any] {
        let cases = try array("approve-envelopes.json").filter { $0["case"] as? String == name }
        try #require(cases.count == 1, "\(name): not exactly one case of that name")
        return cases[0]
    }

    /// One recorded statement of the pinned `secret-use-fleet-statements-v1`
    /// set: the single item a served card (`<version>-get.json`) carries.
    static func pinnedFleetStatement(_ file: String) throws -> Data {
        let url = TestFolders.fixtures
            .appendingPathComponent("secret-use-fleet-statements-v1/\(file)")
        let root = try object(try JSONSerialization.jsonObject(with: Data(contentsOf: url)))
        let use = try object(try object(try object(root["reply"])["result"])["secretUse"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        return try bytes(items[0]["statement_b64url"])
    }

}

/// The fake vault keeps one session for its whole life, so a consent key
/// registration read over it stays the live session's.
extension SecretFakeVault: ConfigConsentSessions {
    func liveSessionSerial() async -> UInt64? { 1 }
}
