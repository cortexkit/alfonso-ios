import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// The samples Agent Coordination (the computer's ask module) recorded for
/// `ask.resolve_user_ask_checked` through its real handler on a paired-phone
/// route. `Fixtures/ask-dismiss-checked-v1/README.md` describes each one.
enum DismissCheckedSamples {
    static func object(_ name: String) throws -> [String: Any] {
        let url = TestFolders.fixtures
            .appendingPathComponent("ask-dismiss-checked-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// The reply's `result`, as the transport hands it to the phone.
    static func result(_ name: String) throws -> Data {
        let reply = try #require(object(name)["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }

    /// A question as `ask.get` served it.
    static func record(_ name: String) throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: result(name))
    }

    /// The revised question of `read-after-stale` as it was before the agent
    /// changed it: the same record with its first question and no `revision`.
    static func beforeTheEdit() throws -> Data {
        var raw = try #require(JSONSerialization.jsonObject(with: result("read-after-stale")) as? [String: Any])
        for key in ["revision", "revisions", "updatedAtMs"] { raw[key] = nil }
        raw["question"] = "Deploy the release now?"
        return try JSONSerialization.data(withJSONObject: raw)
    }

    /// A sample's request as the phone sends it. The phone sends no `at`,
    /// writes its own resolution, and names the asking session, as Dismiss
    /// always has. The method, the question and `expectedRevision` are the
    /// sample's own, unless `expectedRevision` is given.
    static func phoneRequest(_ name: String, askerSessionID: String, expectedRevision: Int? = nil) throws -> String {
        var request = try #require(object(name)["request"] as? [String: Any])
        var params = try #require(request["params"] as? [String: Any])
        #expect(params["at"] != nil, "\(name) no longer carries the time the phone leaves out")
        params["at"] = nil
        params["resolution"] = "dismissed from the phone"
        params["askerSessionID"] = askerSessionID
        if let expectedRevision { params["expectedRevision"] = expectedRevision }
        request["params"] = params
        return String(decoding: try JSONSerialization.data(withJSONObject: request, options: .sortedKeys), as: UTF8.self)
    }
}
