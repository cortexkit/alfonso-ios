import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// `usage.cache.steps`'s published samples, copied byte for byte from
/// cortexkit/astrocyte at tag `usage-cache-steps-v1`, which names commit
/// `6db5f14ddc9116499835745f97331404f733f712`
/// (`crates/astrocyte-module/test-vectors/usage-cache-steps-v1/`).
///
/// Each file is one whole frame body as the module's own handler serves it:
/// `{"result": <reply>}` for an answer, `{"error": {code, message}}` for a
/// refusal. `SHA256SUMS` pins every file. A byte edited here is a local
/// corruption to restore; a newer producer revision is a set to adopt
/// deliberately and re-pin. Nothing in the folder is bundled into the test
/// target (`project.yml` excludes it): its README and SHA256SUMS names would
/// collide with the other sample folders' in the flat bundle.
enum UsageCacheStepsVectors {
    /// The digest of `SHA256SUMS` itself, so a file added to the folder and to
    /// the sums together is still caught.
    static let expectedSumsDigest = "7a2fb2335f02355307eafb59652597818c53349eb64b54cb9eef9e9bef294308"

    static let folder = TestFolders.fixtures
        .appendingPathComponent("usage-cache-steps-v1")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A sample reply as the store's history read receives it: the result
    /// member of the frame, through the transport's reply decoding, which keeps
    /// this operation's keys exactly as served.
    static func reply(_ name: String) throws -> Data {
        let frame = try #require(
            try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
        let result = try #require(frame["result"], "\(name) is not a reply")
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": result]),
            method: FedOperation.usageCacheSteps.rawValue)
    }

    /// A sample refusal's code, as the frame carries it.
    static func refusalCode(_ path: String) throws -> String {
        let frame = try #require(
            try JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
        let error = try #require(frame["error"] as? [String: Any], "\(path) is not a refusal")
        return try #require(error["code"] as? String)
    }

    /// The reply samples, by file name without its extension.
    static let replies = [
        "reply-context-window", "reply-earlier-steps", "reply-row-every-member",
        "reply-row-required-only", "reply-streaming", "reply-undated-steps",
    ]
}
