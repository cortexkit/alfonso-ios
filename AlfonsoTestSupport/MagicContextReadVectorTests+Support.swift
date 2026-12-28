import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Magic Context's app-read samples, copied byte for byte from the
/// magic-context repository at tag `mc-app-read-samples-v1` (annotated tag
/// object `7e96aeba08a0dcf1ab9e4773f467effdc2830a7f`), which names commit
/// `20d7be8c018e42deff07f1136c641130d9d11a0e`
/// (`crates/mc-module/testdata/app-read-samples/`).
///
/// Each sample is `{name, request: {method, params}, response}` for an answer,
/// or `{name, request, refusal: {code, message, detail}}` for a refusal.
/// `SHA256SUMS` pins every file. Nothing in the folder is bundled into the
/// test target (`project.yml` excludes it): its README and SHA256SUMS names
/// would collide with other sample folders' in the flat bundle.
enum MagicContextSamples {
    /// The digest of `SHA256SUMS` itself, so a file added to the folder and to
    /// the sums together is still caught.
    static let expectedSumsDigest = "187da9db4dd6f80226ae0f36a7b1ab565ca26615327fa82d7c827015187663e0"

    static let folder = TestFolders.fixtures
        .appendingPathComponent("mc-app-read-samples-v1")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sample(_ path: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
    }

    /// The sample's request parameters.
    static func params(_ path: String) throws -> NSDictionary {
        let request = try #require(sample(path)["request"] as? [String: Any])
        return try #require(request["params"] as? NSDictionary)
    }

    /// The sample's reply as a call through the fed client returns it: the
    /// served body wrapped in a result frame and read by the transport's own
    /// reply decoding for `method`.
    static func reply(_ path: String, method: FedOperation) throws -> Data {
        let response = try #require(sample(path)["response"], "\(path) is not an answer")
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": response]), method: method.rawValue)
    }

    /// The error a call through the fed client throws for a refusal sample.
    static func refusal(_ path: String, method: FedOperation) throws -> any Error {
        let refusal = try #require(sample(path)["refusal"] as? [String: Any], "\(path) is not a refusal")
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["code": refusal["code"] ?? NSNull(), "message": refusal["message"] ?? NSNull()],
        ])
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: method.rawValue)
        } catch {
            return error
        }
        Issue.record("\(path) decoded as an answer")
        return CancellationError()
    }

    /// The breakdown samples, by path.
    static let breakdownAnswers = [
        "session_data.read/token-breakdown-provider.json",
        "session_data.read/token-breakdown-estimate.json",
        "session_data.read/token-breakdown-unmanaged.json",
    ]
    static let breakdownUnavailable = "session_data.read/token-breakdown-mode3-unavailable.json"
}
