import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The producers' held samples for voice messages: colliculus's
/// `phone-voice-message-v3` exchanges and routing's
/// `route-select-media-v1.4` and `v1.5` request/reply pairs. Every selection is decoded, and
/// every request the phone builds is compared with the sample's body.
enum VoiceSamples {
    static let fixtures = TestFolders.fixtures
    static let media = fixtures.appendingPathComponent("phone-voice-message-v3")
    static let routing = fixtures.appendingPathComponent("route-select-media-v1.3")
    static let biasRouting = fixtures.appendingPathComponent("route-select-media-v1.5")

    static let selectionRefusals: [(String, String, String?)] = [
        ("unknown-consumer", "unknown_consumer", nil),
        ("caller-not-owner", "consumer_not_owned", nil),
        ("caller-direct", "consumer_not_owned", nil),
        ("invalid-request", "invalid_request", nil),
        ("kind-mismatch", "invalid_request", nil),
        ("invalid-requirements", "invalid_requirements", nil),
        ("flow-scope-not-supported", "flow_scope_not_supported", nil),
        ("store-error", "store_error", nil),
        ("no-route", "no_route", "no_available_model"),
        ("reachability-unavailable", "no_route", "no_available_model"),
        ("requirements-unmet", "no_route", "no_available_model"),
        ("no-engines", "no_route", "no_available_model"),
        ("missing-capability", "no_route", "missing_capability"),
    ]

    static func mediaExchange(_ name: String) throws -> [String: Any] {
        try object(Data(contentsOf: media.appendingPathComponent("\(name).json")))
    }

    static func routingPair(_ name: String) throws -> [String: Any] {
        try object(Data(contentsOf: routing.appendingPathComponent("\(name).json")))
    }

    /// A recorded request without the spoken language, which this phone never names.
    static func withoutLanguage(_ request: [String: Any]) throws -> [String: Any] {
        var request = request
        var params = try #require(request["params"] as? [String: Any])
        var requirements = try #require(params["requirements"] as? [String: Any])
        requirements["language"] = nil
        params["requirements"] = requirements
        request["params"] = params
        return request
    }

    static func routingRequest(_ name: String) throws -> Data {
        let pair = try Data(contentsOf: routing.appendingPathComponent("\(name).json"))
        let prefix = Data("{\"request\":".utf8)
        #expect(pair.starts(with: prefix))
        let boundary = try #require(pair.range(of: Data(",\"reply\":".utf8)))
        return pair.subdata(in: prefix.count..<boundary.lowerBound)
    }

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    /// A colliculus sample's success body, as the transport hands it over
    /// (the `result` member, unwrapped).
    static func mediaResult(_ name: String) throws -> Data {
        let answer = try #require(try mediaExchange(name)["answer"] as? [String: Any])
        return try json(try #require(answer["result"]))
    }

    static func mediaRefusal(_ name: String) throws -> VoiceRefusal {
        let answer = try #require(try mediaExchange(name)["answer"] as? [String: Any])
        return try #require(VoiceRefusal.decode(answer))
    }

    static func routingResult(_ name: String) throws -> Data {
        try routingReply(name)
    }

    /// The reply's original bytes, including its result envelope when present.
    /// The producer's compact pairs have a fixed boundary between the bodies.
    static func routingReply(_ name: String) throws -> Data {
        let pair = try Data(contentsOf: routing.appendingPathComponent("\(name).json"))
        let boundary = try #require(pair.range(of: Data(",\"reply\":".utf8)))
        #expect(pair.last == Character("}").asciiValue)
        return pair.subdata(in: boundary.upperBound..<pair.index(before: pair.endIndex))
    }

    static func routingRefusal(_ name: String) throws -> VoiceRefusal {
        try #require(VoiceRefusal.decode(VoiceWire.object(routingReply(name))))
    }

    /// Compares two JSON values exactly, after a round trip through
    /// JSONSerialization so number and string types match.
    static func sameJSON(_ lhs: Any, _ rhs: Any) throws -> Bool {
        let left = try JSONSerialization.jsonObject(with: json(lhs), options: .fragmentsAllowed)
        let right = try JSONSerialization.jsonObject(with: json(rhs), options: .fragmentsAllowed)
        return (left as AnyObject).isEqual(right)
    }

    static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }
}

enum MediaSpendingSamples {
    static func exchange(_ name: String) throws -> [String: Any] {
        let url = VoiceSamples.fixtures.appendingPathComponent("colliculus-spend-limit-v1/\(name).json")
        return try VoiceSamples.object(Data(contentsOf: url))
    }

    static func refusal(_ name: String, addingCard cardID: String? = nil) throws -> FedFailure {
        let sample = try exchange(name)
        #expect(sample["frame"] as? String == "error")
        let answer = try #require(sample["answer"] as? [String: Any])
        let code = try #require(answer["code"] as? String)
        var detail = try #require(answer["detail"] as? [String: Any])
        if let cardID { detail["card_id"] = cardID }
        return try .moduleError(code: code, message: answer["message"] as? String,
                                detail: .object(FedJSONObject.snapshot(detail)))
    }
}
