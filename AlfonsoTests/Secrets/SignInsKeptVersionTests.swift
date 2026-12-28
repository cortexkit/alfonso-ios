import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The vault's recordings of a synced key before and after the person chose
/// which computer's version to keep. The kept version can come back under a new
/// `item_id`, so only the end of the conflict says that the choice was made.
struct SignInsKeptVersionTests {
    @Test func theChoiceIsMadeWhenTheRowHasNoConflictLeft() throws {
        let file = ManageSamples.folder.deletingLastPathComponent()
            .appendingPathComponent("manage-resolve-after-v1/cases.json")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(cases.count == 3)
        for recorded in cases {
            let name = try #require(recorded["name"] as? String)
            func row(_ member: String) throws -> SignInRow {
                let body = try FedManagementClient.decodeReply(
                    body: ManageSamples.json(["result": ["rows": [try #require(recorded[member])]]]),
                    method: FedOperation.connectorsList.rawValue)
                return try #require(SignInList.decode(body).rows.first, "\(name) \(member)")
            }
            let request = try #require((recorded["request"] as? [String: Any])?["params"] as? [String: Any])
            let keep = try #require(request["keep"] as? String)
            let before = try row("row_before")
            #expect(try row("row_after").conflict == nil, "\(name)")
            if name == "retry_after_lost_reply" {
                #expect(before.conflict == nil && before.keepVersion(keep) == nil, "nothing is offered a second time")
            } else {
                let sent = try ManageSamples.sent(try #require(before.keepVersion(keep)))
                // The row has them in the other order.
                #expect(sent == request as NSDictionary, "\(name)")
                for change in [before.remove, before.setPlan(tier: "pro"), before.setChargeBasis(.payPerUse)] {
                    let ids = try ManageSamples.sent(change)["items"].map { try #require($0 as? [[String: Any]]) }?
                        .compactMap { $0["item_id"] as? String }
                    #expect(ids == ids?.sorted() && ids?.count == 2, "\(change.method)")
                }
            }
        }
    }
}
