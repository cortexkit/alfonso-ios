import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// The samples the creature panel and its model picker read: routing's
/// `route.head_choices` replies (striatum tag `route-head-choices-vectors-v1.4`)
/// and prefrontal's `agent.details` read-back of the head's model with the
/// `runner_head.set_model` samples (prefrontal tag
/// `runner-head-set-model-vectors-v1.4`). Both folders are copied byte for
/// byte, pinned in project.yml, and read from their source paths.
enum HeadModelSamples {
    static let fixtures = TestFolders.fixtures
    static let choicesFolder = fixtures.appendingPathComponent("route-head-choices-v1")
    static let runnerHeadFolder = fixtures.appendingPathComponent("runner-head-set-model-v1")
    static let defaultEffortFolder = fixtures.appendingPathComponent("phone-session-default-effort-v1")

    static func sessionReply(_ name: String, method: FedOperation) throws -> Data {
        let body = try Data(contentsOf: defaultEffortFolder.appendingPathComponent("\(name).json"))
        return try FedManagementClient.decodeReply(body: body, method: method.rawValue)
    }

    /// The digest of each folder's `SHA256SUMS`, so a file added to a folder
    /// and to its sums together is still caught.
    static let choicesSumsDigest = "09721ffc5b8185735b11d6b377e8b1340404e52d6f686599f309023bba0cf583"
    static let runnerHeadSumsDigest = "d9fed723b80c770d3655fe54dc2a8b167e1ddccda0715dc9dc74b52eb0b73e28"

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func object(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// A choices pair's `result`, as the transport hands it over.
    static func choices(_ name: String) throws -> HeadChoicesReply {
        let pair = try object(choicesFolder.appendingPathComponent("\(name).json"))
        let reply = try #require(pair["reply"] as? [String: Any])
        return try HeadChoicesReply.decode(JSONSerialization.data(withJSONObject: #require(reply["result"])))
    }

    /// An `agent.details` sample's reply body.
    static func detailsReply(_ name: String) throws -> Data {
        let pair = try object(runnerHeadFolder.appendingPathComponent("\(name).json"))
        return try JSONSerialization.data(withJSONObject: #require(pair["reply"]))
    }
}
