import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's attachment samples, with the markers they're written in, and a
/// stand-in attachment the phone reads.
enum AttachmentVectors {
    static let artifact = "<artifact-1>"
    /// The question the samples' first review is from.
    static let ask = "ask_attachment_design"
    /// Another question the same artifact is attached to.
    static let otherAsk = "ask_attachment_design_again"
    static let firstSha = "43a0a2e15bb1fe51df3cc8e8c7a395019bf012c4b3443bd5ff18dffcfcfa0536"
    static let laterSha = "38bab2f378dfba73c1f0c58c4700a6420bb569ccb3acfab20cc422c3777564c7"
    static let target = ReviewTarget(agentID: "<head-agent-id>", agentName: "Ada")
    static let location = ReviewLocation(computer: ReviewVectors.computer, review: "<artifact-review-1>")
    /// A markdown attachment holding the passage the samples' first note quotes.
    static let text = "# Design\nFirst phase.\n"
    static var bytes: Data { Data(text.utf8) }
    static var bytesSha: String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static let noReviews = Data(#"{"reviews":[],"nextCursor":null}"#.utf8)

    /// The notes a sample's request sends, decoded as the drafts the phone
    /// would have saved.
    static func notes(_ file: String, _ step: String) throws -> [ReviewNoteDraft] {
        try ReviewVectors.decode([ReviewNoteDraft].self, file, [step, "request", "params", "notes"])
    }

    /// The `artifact.stat` reply for `text`, which the ranged read checks the
    /// bytes against.
    static func stat(sha256: String = bytesSha) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "size": bytes.count, "sealed": true, "sha256": sha256, "mime": "text/markdown", "title": "Design notes.md",
        ])
    }

    /// The `artifact.get` reply for the attachment.
    static func summaryReply(kind: String = "file") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "artifactId": artifact, "title": "Design notes.md", "kind": kind, "mime": "text/markdown",
            "byteCount": bytes.count,
        ])
    }

    static func summary(ask: String? = nil) -> ArtifactSummary {
        ArtifactSummary(id: artifact, title: "Design notes.md", kind: "file", mime: "text/markdown",
                        byteCount: bytes.count, url: nil, ask: ask)
    }

    /// A refusal sample's error, refused through the test client under a
    /// message that says nothing, so only its code can decide.
    static func refusal(_ file: String) throws -> ReviewTestClient.Reply {
        struct WireError: Decodable { let code: String; let detail: FedJSONValue? }
        let error = try ReviewVectors.decode(WireError.self, file, ["error"])
        return .failure(.moduleError(code: error.code, message: "Everything succeeded, regardless of code.", detail: error.detail))
    }

    /// The params of a call and of a sample's request, each without its send
    /// id, which the phone makes fresh.
    static func withoutSendIDs(_ call: ReviewTestClient.Call, file: String, step: String) throws
        -> (sent: JSONValue, recorded: JSONValue) {
        guard case var .object(sent) = try ReviewVectors.json(call.params),
              case var .object(recorded) = try ReviewVectors.decode(JSONValue.self, file, [step, "request", "params"])
        else { throw ReviewReadError.wrongReview }
        sent["sendId"] = nil
        recorded["sendId"] = nil
        return (.object(sent), .object(recorded))
    }
}
