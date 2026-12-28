import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Claustrum's published bytes are the independent reference for the phone's readers and encoders.
enum SecretMultiHostVectors {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("secret-multi-host-vectors-v1")

    static func cases(_ file: String) throws -> [[String: Any]] {
        let bytes = try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try #require(object["cases"] as? [[String: Any]])
    }

    static func canonical(_ object: [String: Any]) throws -> Data {
        try #require(SecretCanonicalJSON.encode(object))
    }

    static func bytes(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(SecretVectors.hexBytes))
    }

    static func assertScope(_ scope: SecretExtendedScope, equals object: [String: Any]) throws {
        switch scope {
        case let .apiKey(rules, location):
            let expected = try #require(object["rules"] as? [[String: String]])
            #expect(rules.map(\.host) == expected.compactMap { $0["host"] })
            #expect(rules.map(\.pathPrefix) == expected.compactMap { $0["path_prefix"] })
            #expect(location == object["location"] as? String)
        case let .siteLogin(origins):
            #expect(origins == object["origins"] as? [String])
        }
    }
}
