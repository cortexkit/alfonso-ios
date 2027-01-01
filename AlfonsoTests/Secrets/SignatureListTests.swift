import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Cards approved with one signature over a list, as Approvals recorded them
/// (`grant-card-batch-v2` and `flow-install-grants-v2`).
struct SignatureListSamples: Sendable {
    typealias Object = [String: Any]

    let folder: String
    let card: String
    /// The computer that filed the card.
    var machineID = "10000000000000000000000000000000"

    static let twoKeys = Self(folder: "flow-install-grants-v2", card: "two-keys")
    static let twoKeysAndConnection = Self(folder: "flow-install-grants-v2", card: "two-keys-and-connection")
    static let oneKeyAndConnection = Self(folder: "flow-install-grants-v2", card: "one-key-and-connection",
                                          machineID: "0000000000000000000000000000000b")
    static let oneKey = Self(folder: "flow-install-grants-v2", card: "one-key")
    static let vaultMemberID = "fed-computer:0000000000000000000000000000000a"
    static let recordedNow = Date(timeIntervalSince1970: 1_800_000_000)

    static func bytes(_ folder: String, _ file: String) throws -> Data {
        try Data(contentsOf: TestFolders.fixtures
            .appendingPathComponent("\(folder)/\(file)"))
    }

    static func file(_ folder: String, _ name: String) throws -> Object {
        try #require(JSONSerialization.jsonObject(with: bytes(folder, "\(name).json")) as? Object)
    }

    static func object(_ root: Object, _ path: String...) throws -> Object {
        var value = root
        for key in path { value = try #require(value[key] as? Object, "Missing object: \(key)") }
        return value
    }

    static func decoded(_ object: Object, _ key: String) throws -> Data {
        try #require((object[key] as? String).flatMap(Base64URL.decode))
    }

    /// The card a paired phone is served.
    func served() throws -> Object {
        try Self.object(Self.file(folder, card), "get", "reply")
    }

    func recorded(_ device: String = "paired-phone") throws -> Object {
        try Self.object(Self.file(folder, card), "approve", device)
    }

}

struct SignatureListTests {
    private typealias S = SignatureListSamples

    @Test(arguments: [
        ("grant-card-batch-v2", "0a46317bb028ad668ce44a95999c97c5d198c596a46e15a1ed1aeee9ce85a854",
         ["both-forms", "most-records", "plugins", "refusals", "rsa-answer", "signature-list-member", "signing-input", "six-records", "two-records"]),
        ("flow-install-grants-v2", "28deec6eaa86fa2fd365da5dc1cced9257a6de1aa6a3a6bb7c150c2d0853e6a8",
         ["both-forms", "one-key", "one-key-and-connection", "refusals", "rsa-answer", "signature-list-member",
          "signing-input", "two-keys", "two-keys-and-connection", "real-two-keys", "real-mixed-flow-and-connection"]),
        ("secret-approve-digests-v1", "88aab5a4ee9035a3eb6c7ffdd5c35c2e178cb35eb7becba611e6aeaa828f92a9", ["cases"]),
    ])
    func theSamplesArePinnedByteForByte(folder: String, sums: String, files: [String]) throws {
        func digest(_ data: Data) -> String { Hex.lowercase(Data(SHA256.hash(data: data))) }
        let listed = try S.bytes(folder, "SHA256SUMS")
        #expect(digest(listed) == sums)
        let names = try String(decoding: listed, as: UTF8.self).split(separator: "\n").map { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            try #require(parts.count == 2)
            #expect(try digest(S.bytes(folder, parts[1])) == parts[0], "\(parts[1])")
            return parts[1]
        }
        #expect(Set(names).subtracting(["README.md"]) == Set(files.map { "\($0).json" }))
    }
}
