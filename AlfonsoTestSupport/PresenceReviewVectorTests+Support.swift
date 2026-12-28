import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum PresenceReviewFixture {
    typealias Object = [String: Any]

    static func object(_ path: String...) throws -> Object {
        let url = TestFolders.fixtures
            .appendingPathComponent("presence-review-vectors-v1.0/cases.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        try #require(object["version"] as? String == "presence-review-vectors-v1.0")
        for key in path { object = try #require(object[key] as? Object) }
        return object
    }

    static func bytes(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    static var receipt: OperatorPresenceMoment {
        .init(monotonic: .now, wall: Date(timeIntervalSince1970: 1_796_687_700))
    }

    static func review(_ notice: Object, receivedAt: OperatorPresenceMoment) throws -> OperatorPresenceReviewRequest {
        let decoded = try OperatorPresenceNotice.decode(bytes(notice), receivedAt: receivedAt)
        let review: OperatorPresenceReviewRequest? = if case .review(let request) = decoded { request } else { nil }
        return try #require(review)
    }

    static func answer(_ scenario: Object) throws -> [String: String] {
        let answer = try #require(scenario["answer"] as? Object)
        let request = try #require(answer["request"] as? Object)
        #expect(request["method"] as? String == FedOperation.presenceAnswer.rawValue)
        return try #require(request["params"] as? [String: String])
    }

    static func signature(_ params: [String: String]) throws -> Data {
        try #require(params["signature"].flatMap { Data(base64Encoded: $0) })
    }

    static func isUnavailable(_ notice: OperatorPresenceNotice, id: String?,
                              reason: OperatorPresenceReviewReadFailure) -> Bool {
        guard case let .reviewUnavailable(actualID, actualReason, _) = notice else { return false }
        return actualID == id && actualReason == reason
    }

    static func publicKey() throws -> Data {
        let fixture = try object()
        return try #require((fixture["phone_public_key_sec1_hex"] as? String).flatMap { Hex.data($0, length: 130) })
    }
}

enum DaemonReviewFixture {
    typealias Object = PresenceReviewFixture.Object

    static let directory = TestFolders.fixtures
        .appendingPathComponent("operator-review-v1-v1.0")

    struct ServiceSamples: Decodable {
        struct Review: Decodable {
            let number: Int
            let request_id: String
            let summary: String
            let review_digest: String
            let review: String
        }

        struct ReservedName: Decodable {
            struct Name: Decodable { let display_name: String }
            let number: Int
            let manifest: Name
            let catalog: Name
            let summary: String
        }

        let computer_name: String
        let expires_at_ms: UInt64
        let opened_by: String
        let service_reviews: [Review]
        let reserved_module_names: [ReservedName]

        static func load() throws -> Self {
            let bytes = try Data(contentsOf: directory.appendingPathComponent("service-samples.json"))
            return try JSONDecoder().decode(Self.self, from: bytes)
        }
    }

    struct Sample {
        let name: String
        let steps: [Object]

        func canonicalization() -> Object? { steps.first { $0["kind"] as? String == "canonicalize" } }

        func body(peer: String, type: String, direction: String) throws -> Object {
            let step = try #require(steps.first {
                $0["kind"] as? String == "frame" && $0["peer"] as? String == peer
                    && $0["type"] as? String == type && $0["direction"] as? String == direction
            })
            return try #require(step["body"] as? Object)
        }

        func canonicalDocument(fallbackFields: Object? = nil) throws -> Object {
            var fields = try #require(canonicalization()?["fields"] as? Object ?? fallbackFields)
            let request = try body(peer: "module", type: "REQUEST", direction: "to_daemon")
            fields["format"] = "operator-review-canonical/v1"
            fields["summary"] = request["summary"]
            fields["review"] = request["review"]
            return fields
        }
    }

    static func cases(_ name: String) throws -> [Sample] {
        let bytes = try Data(contentsOf: directory.appendingPathComponent("samples.json"))
        let root = try #require(JSONSerialization.jsonObject(with: bytes) as? Object)
        let samples = try #require(root["samples"] as? [Object])
        let sample = try #require(samples.first { $0["name"] as? String == name })
        return try #require(sample["cases"] as? [Object]).map { item in
            try .init(name: #require(item["name"] as? String), steps: #require(item["steps"] as? [Object]))
        }
    }
}
