import CryptoKit
import Foundation
@testable import Alfonso

/// Loads checked-in Broca tool-call page vectors from prefrontal's fixture file.
enum BrocaToolCallsVectorCorpus {
    struct Corpus {
        let comment: String
        let resultBodiesThatMustNotAppear: [String]
        let reply: [String: Any]
        let sha256: String
    }

    /// Digest of the exact fixture bytes decoded by the tests.
    static let expectedSHA256 = "79624e13c47aac0e40459c73f009b15b28e13b03628e29b080ecac43779a6f27"

    enum Load {
        case absent
        case valid(Corpus)
    }

    static var heldURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("broca-tool-calls-v1.json")
    }

    static func load() throws -> Load {
        guard FileManager.default.fileExists(atPath: heldURL.path) else { return .absent }
        let data = try Data(contentsOf: heldURL)
        let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let comment = root["$comment"] as? String,
              let resultBodies = root["resultBodiesThatMustNotAppear"] as? [String],
              let reply = root["reply"] as? [String: Any]
        else {
            throw ManagementCallError(message: "broca tool-calls fixture has a malformed root")
        }
        return .valid(Corpus(
            comment: comment,
            resultBodiesThatMustNotAppear: resultBodies,
            reply: reply,
            sha256: sha256))
    }
}
