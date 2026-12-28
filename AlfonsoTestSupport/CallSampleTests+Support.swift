import CallKit
import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum CallSamples {
    static func folder(_ name: String = "phone-voice-front-v1") -> URL {
        TestFolders.fixtures.appendingPathComponent("\(name)")
    }
    static func object(_ name: String, set: String = "phone-voice-front-v1") throws -> [String: Any] {
        try VoiceSamples.object(Data(contentsOf: folder(set).appendingPathComponent(name + ".json")))
    }
    static func body(_ name: String, set: String = "phone-voice-front-v1") throws -> Data {
        let exchange = try object(name, set: set)
        let answer = try #require((exchange["answer"] ?? exchange["reply"]) as? [String: Any])
        return try VoiceSamples.json(answer["result"] ?? answer)
    }
}

enum CatalogTrustSamples {
    static let directory = ProcessInfo.processInfo.environment["CATALOG_TRUST_PRIVATE_SAMPLES"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    static func failure(_ reason: String, code: String = "engine_unavailable") -> [String: any Sendable] {
        ["code": code, "detail": ["reason": reason], "message": "Synthetic server text, not app copy"]
    }

    static func refusal(_ reason: String, method: String, code: String = "engine_unavailable") -> any Error {
        let detail = FedJSONObject(["reason": .string(reason),
            "class": .string(reason == "catalog_withdrawn" ? "permanent" : "transient"),
            "retry_after_ms": .integer(5_000)])
        return FedManagementClient.moduleSource(for: method).attributing(
            FedFailure.moduleError(code: code, message: "Synthetic server text, not app copy", detail: .object(detail)))
    }
}
