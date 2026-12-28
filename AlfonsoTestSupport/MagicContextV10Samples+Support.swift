import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Magic Context's own recorded requests and replies for the reads the phone
/// makes, copied byte for byte from the magic-context repository's tag
/// `mc-app-read-samples-v42`, with every file checked against the pin in project.yml.
/// The older v1 set stays for standalone token breakdowns and refusal replies
/// that the newer collection doesn't record.
enum MagicContextV10Samples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("mc-app-read-samples-v42")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func sample(_ path: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
    }

    static func params(_ path: String) throws -> NSDictionary {
        let request = try #require(sample(path)["request"] as? [String: Any])
        return try #require(request["params"] as? NSDictionary)
    }

    /// The responses already contain the management result envelope. Replay
    /// those bytes through the transport before using a read's own decoder.
    static func reply(_ path: String, method: FedOperation) throws -> Data {
        let sample = try sample(path)
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == method.rawValue)
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: #require(sample["response"])),
            method: method.rawValue)
    }
}
