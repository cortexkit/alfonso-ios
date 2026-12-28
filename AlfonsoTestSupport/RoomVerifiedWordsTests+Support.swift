import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

enum VerifiedWordsSamples {
    static let root = TestFolders.fixtures
        .appendingPathComponent("room-verified-words-v1")
    static let files = ["rooms-read.json", "rooms-read-for-user.json", "rooms-posts-watch.json"]

    static func result(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: reply(name)) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(name))) as? [String: Any])
        let request = try #require(sample["request"] as? [String: Any])
        let method = try #require(request["method"] as? String)
        if let notices = sample["notices"] as? [[String: Any]] {
            #expect(method == FedOperation.roomsPostsWatch.rawValue)
            let notice = try JSONSerialization.data(withJSONObject: #require(notices.first))
            return FedManagementWatch.normalised(notice,
                verbatim: FedManagementClient.verbatimReplyOperations.contains(method))
        }
        // The phone never calls rooms.read, so it has no FedOperation case; replay the fixture's recorded method.
        #expect(method == (name == "rooms-read-for-user.json" ? FedOperation.roomsReadForUser.rawValue : "rooms.read"))
        let envelope = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        return try FedManagementClient.decodeReply(body: envelope, method: method)
    }
}

final class VerifiedWordsClient: ManagementClient, @unchecked Sendable {
    let reply: Data
    init(reply: Data) { self.reply = reply }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.roomsListForUser.rawValue { return Data(#"{"rooms":[]}"#.utf8) }
        return reply
    }
}
