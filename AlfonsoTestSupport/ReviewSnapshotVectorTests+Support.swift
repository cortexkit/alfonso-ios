import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's review-history samples, `review-snapshots-v1`, and the reads behind
/// an earlier version's text.
enum SnapshotVectors {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("review-snapshots-v1")
    static let firstSha = "d2725e79a450c49dd540b513b0ef9065b20c27edeeea273280494edbcd84ad88"
    static let revisedSha = "ab10d762e6b32a27e192a82f9a58bfa21740feb5d86d71dbed70745131205832"
    static let oversizedSha = "c443bedc371a412937057335440b956ef28441394e67a3743cf66cc7072d8573"
    static let missingSha = "82d0cf20313a1403e7dfb77cede36b4e0b74eb648918d505f252cc6bc456429e"
    /// snapshot.bin as text: a CRLF after the heading and a NUL before the
    /// final LF.
    static let firstText = "# Reviewed document\r\nExact bytes, including NUL: \u{0}\n"

    static func data(_ file: String, _ path: [String] = []) throws -> Data {
        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(file)))
        for key in path { value = try #require((value as? [String: Any])?[key]) }
        return try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    static func review() throws -> DocumentReview {
        try JSONDecoder().decode(DocumentReview.self, from: data("review-get.json", ["reply"]))
    }

    static var snapshotBytes: Data {
        get throws { try Data(contentsOf: directory.appendingPathComponent("snapshot.bin")) }
    }

    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// An `artifact.stat` reply for `bytes`.
    static func stat(_ bytes: Data, sha256: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "size": bytes.count, "sealed": true, "sha256": sha256 ?? hex(bytes),
            "mime": "application/octet-stream", "title": "review file snapshot",
        ])
    }

    /// A version whose copy is stored as `artifact`, holding `bytes`.
    static func version(_ bytes: Data, artifact: String = "<copy>", round: Int = 1) -> ReviewHistory.Version {
        ReviewHistory.Version(sha256: hex(bytes), rounds: [round], createdAtMs: .milliseconds(Int64(round)),
                              snapshot: .stored(artifactId: artifact, sha256: hex(bytes), sizeBytes: bytes.count),
                              notes: [])
    }
}

extension ReviewVectors {
    /// Checks a call against a review-snapshots-v1 sample's request.
    static func expectSnapshotRequest(_ call: ReviewTestClient.Call, file: String) throws {
        let request = try JSONDecoder().decode(JSONValue.self, from: SnapshotVectors.data(file, ["request"]))
        #expect(JSONValue.object(["method": .string(call.method), "params": try json(call.params)]) == request)
    }
}
