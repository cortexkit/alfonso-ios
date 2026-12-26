import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Cingulate's served `secret_use` cards, and records built from them.
///
/// Copied byte for byte from the cingulate repository at tag
/// `consent-plain-names-v1`, folder
/// `test-vectors/secret-use-approval-v1/`: what `consent.get` serves a phone
/// that declares `secret-use-approval`, decoded here through the same reply
/// path and record decoder the app uses. The folder's `secret-approval-v1.json`
/// is the vault's vector file, already held under `Fixtures/secret-approval-v1`.
enum SecretUseSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-use-approval-v1")

    static let singleSHA256 = "06c9d042925ee18ace2dc34267c4cbaadbe786beaef45d6f9ea77efade55fd83"
    static let batchSHA256 = "0419cd63ab57761c72bdb09992727833032febf6cd2d34785f443a9a1346b822"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A served sample, through the production reply path and decoder.
    static func record(_ name: String) throws -> ElicitationRecord {
        let body = try FedManagementClient.decodeReply(body: bytes(name), method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The single sample's `result` object, for building variants.
    static func singleObject() throws -> [String: Any] {
        let root = try #require(try JSONSerialization.jsonObject(with: bytes("single-phone-get.json")) as? [String: Any])
        return try #require(root["result"] as? [String: Any])
    }

    /// The vault's approval statement as an editable object.
    static func statementObject() throws -> [String: Any] {
        let bytes = try SecretVectors.cases()[0].statementBytes[0]
        return try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    /// Canonical statement bytes: the vault's statement with `edit` applied.
    static func statement(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try statementObject()
        edit(&object)
        return try #require(SecretCanonicalJSON.encode(object))
    }

    /// A pending `secret_use` record carrying `items`, each a request id and
    /// statement bytes, with Cingulate's fixed options and the subject given.
    static func record(
        items: [(String?, Data?)], subject: [String: Any] = ["agentId": "agent-A", "headAgentId": "agent-A", "label": "agent-A"],
        id: String = "el_1"
    ) throws -> ElicitationRecord {
        try ElicitationRecord(wire: recordObject(items: items, subject: subject, id: id))
    }

    /// The JSON object of `record(items:subject:id:)`.
    static func recordObject(
        items: [(String?, Data?)], subject: [String: Any] = ["agentId": "agent-A", "headAgentId": "agent-A", "label": "agent-A"],
        id: String = "el_1"
    ) throws -> [String: Any] {
        var object = try singleObject()
        object["elicitationId"] = id
        object["subject"] = subject
        object["secretUse"] = ["items": items.map { requestID, statement -> [String: Any] in
            var item: [String: Any] = [:]
            if let requestID { item["request_id"] = requestID }
            if let statement { item["statement_b64url"] = Base64URL.encode(statement) }
            return item
        }]
        return object
    }

    /// The JSON text of `consent.answer`'s reply: the card served as
    /// `object` (the single sample by default), answered with `choice`. With
    /// `signedEnvelope`, the card's recorded signed answer carries those
    /// bytes, as Cingulate records a fleet-mode allow.
    static func answerReply(choice: String, object: [String: Any]? = nil, signedEnvelope: Data? = nil) throws -> String {
        var object = try object ?? singleObject()
        object["state"] = "answered"
        object["answeredChoiceId"] = choice
        if let signedEnvelope { object["secretUseAnswer"] = ["envelope_b64url": Base64URL.encode(signedEnvelope)] }
        let reply: [String: Any] = ["ok": true, "alreadyAnswered": false, "elicitation": object]
        return String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
    }

    /// A request id on the card, one of the vault vector's.
    static let firstID = "01HF7YAT000000000000000001"
    static let secondID = "01HF7YAT000000000000000002"

    /// A statement for `requestID`, expiring at `expiresAt` milliseconds.
    static func statement(requestID: String, expiresAt: Int64 = 1_700_000_600_000,
                          agentID: Any = "agent-A") throws -> Data {
        try statement { object in
            object["request_id"] = requestID
            object["request_expires_at_ms"] = expiresAt
            object["agent_id"] = agentID
        }
    }

    /// A directory that knows agent-A as ALF.
    @MainActor
    static func directory(creature: UIImage? = nil) -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent-A", name: "ALF", harness: "pi", session: "s-alf", creature: creature),
            .init(agentID: "agent_x", name: "ALF", harness: "pi", session: "s-worker-head", creature: creature),
            .init(agentID: "agent-B", name: "PLEX", harness: "pi", session: "s-plex", creature: nil),
        ])
        return directory
    }

    /// Read the labels SwiftUI exposes to VoiceOver, including virtual elements
    /// that aren't UIKit subviews.
    @MainActor
    static func accessibilityLabels(in view: UIView) -> [String] {
        view.layoutIfNeeded()
        var seen = Set<ObjectIdentifier>()
        func labels(_ element: NSObject) -> [String] {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return [] }
            if let view = element as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
            var result = element.accessibilityLabel.map { [$0] } ?? []
            if let view = element as? UIView { result += view.subviews.flatMap(labels) }
            let count = element.accessibilityElementCount()
            if count > 0 && count < 1_000 {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject { result += labels(child) }
                }
            }
            return result
        }
        return labels(view)
    }
}

/// The vault's worker statements and grant row, held for replay.
enum SecretWorkerSamples {
    static let digest = "f2614530d96a7faa73755a54bded23e6718c4026b42f15efd8994c68f9185296"
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-worker-agent-v1")

    static func vectors() throws -> [[String: Any]] {
        let bytes = try Data(contentsOf: folder.appendingPathComponent("secret-worker-agent-v1.json"))
        try #require(SecretUseSamples.sha256(bytes) == digest, "the published worker sample changed")
        let root = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try #require(root["vectors"] as? [[String: Any]])
    }

    static func vector(_ name: String) throws -> [String: Any] {
        try #require(try vectors().first { $0["case"] as? String == name })
    }

    static func statement(
        _ name: String = "worker-local-v1", requestID: String? = nil, expiresAt: Int64? = nil
    ) throws -> Data {
        let sample = try vector(name)
        let bytes = try #require((sample["statement_b64url"] as? String).flatMap(Base64URL.decode))
        try #require(SecretUseSamples.sha256(bytes) == sample["statement_sha256"] as? String,
                     "\(name): the canonical statement digest changed")
        var object = try #require(sample["statement"] as? [String: Any])
        try #require(SecretCanonicalJSON.encode(object) == bytes, "\(name): statement bytes aren't canonical")
        guard requestID != nil || expiresAt != nil else { return bytes }
        // Batches need distinct request ids, and renders need a live expiry.
        // All identity and scope fields remain the producer's values.
        if let requestID { object["request_id"] = requestID }
        if let expiresAt { object["request_expires_at_ms"] = expiresAt }
        return try #require(SecretCanonicalJSON.encode(object))
    }

    /// Put the producer's grant row in the existing secret-list reply wrapper.
    @MainActor
    static func secretListBody() throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(
            with: SecretListFlowVectors.body("api_key_agent_and_flow")) as? [String: Any])
        var secrets = try #require(root["secrets"] as? [[String: Any]])
        secrets[0]["grants"] = [try #require(try vector("worker-grant-secret-list")["grant"] as? [String: Any])]
        secrets[0]["flow_grants"] = []
        root["secrets"] = secrets
        return try JSONSerialization.data(withJSONObject: root)
    }
}

/// Cingulate's served `secret_use` cards for requests forwarded to the home
/// vault (`v2` statements), and records built from them.
///
/// Copied byte for byte from the cingulate repository at tag
/// `consent-plain-names-v1`, folder `test-vectors/secret-use-approval-v2/`.
/// The folder carries the vault's `secret-approval-v2.json`
/// unchanged, which `SecretForwardedVectors` reads.
enum SecretUseV2Samples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-use-approval-v2")

    /// The digest of the folder's `SHA256SUMS`, as the producer published it.
    static let sumsSHA256 = "9e324de3425cbc64d848dc0d6f9eada87386308fbca71e93347a39bda4245dbb"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    /// One sample file's top-level object.
    static func file(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    /// A served card (`single-phone-get.json` or `batch-phone-get.json`),
    /// through the production reply path and decoder.
    static func record(_ name: String) throws -> ElicitationRecord {
        let body = try FedManagementClient.decodeReply(body: bytes(name), method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// A served card's `result` object, for building variants.
    static func object(_ name: String) throws -> [String: Any] {
        try #require(try file(name)["result"] as? [String: Any])
    }

    /// The single card's object carrying `items` in place of its own, each a
    /// request id and statement bytes.
    static func record(items: [(String, Data)]) throws -> ElicitationRecord {
        var object = try object("single-phone-get.json")
        object["secretUse"] = ["items": items.map { ["request_id": $0.0, "statement_b64url": Base64URL.encode($0.1)] }]
        return try ElicitationRecord(wire: object)
    }

    /// One recorded call's `params`, as the phone sends them.
    static func params(_ name: String) throws -> [String: Any] {
        try #require(try file(name)["params"] as? [String: Any])
    }

    /// One recorded call's reply `result`, as JSON text: the unwrapped body a
    /// fake computer answers with.
    static func resultText(_ name: String) throws -> String {
        let reply = try #require(try file(name)["reply"] as? [String: Any])
        return String(decoding: try JSONSerialization.data(withJSONObject: try #require(reply["result"])), as: UTF8.self)
    }

    /// The filings Cingulate refuses, by name, each with the items it filed.
    static func refusals() throws -> [(name: String, items: [[String: Any]])] {
        let cases = try #require(try file("filer-refusals.json")["cases"] as? [[String: Any]])
        return try cases.map { refusal in
            let params = try #require(refusal["params"] as? [String: Any])
            let secretUse = try #require(params["secret_use"] as? [String: Any])
            return (try #require(refusal["name"] as? String), try #require(secretUse["items"] as? [[String: Any]]))
        }
    }
}
