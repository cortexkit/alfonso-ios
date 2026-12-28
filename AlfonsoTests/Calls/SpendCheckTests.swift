import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Voice and Media couldn't ask whether a spending limit is reached. That's no limit, and the person can try again.
struct SpendCheckTests {
    private static func object(_ name: String) throws -> [String: Any] {
        let file = TestFolders.fixtures.appendingPathComponent("spend-limit-v1.2/\(name).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    @Test(arguments: [("voice-message-not-checked", "media.submit"), ("call-key-not-checked", "realtime.token")])
    func aStartThatWasNotCheckedIsNoLimit(_ name: String, _ method: String) throws {
        let answer = try #require(try Self.object(name)["answer"] as? [String: Any])
        #expect {
            try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["error": answer]), method: method)
        } throws: { error in
            let trouble = RefusalReason(error, from: VoiceWire.mediaModule)?.voiceTrouble
            return error.managementCode == "spend_check_unavailable" && trouble?.first.code == "spending_not_checked" && trouble?.first.canTryAgain == true
        }
        let refusal = try #require(VoiceRefusal.decode(answer))
        #expect(refusal.code == "spend_check_unavailable" && refusal.serviceCause == nil && refusal.cardID == nil && refusal.retryAfterMs == 5_000)
    }

    @Test func aCallThatEndsUncheckedNamesNoLimit() throws {
        let event = try #require(try Self.object("call-ended-not-checked")["event"] as? [String: Any])
        let id = try #require(event["call_id"] as? String), data = try JSONSerialization.data(withJSONObject: event)
        guard case let .ended(cause) = try CallWire.watchEvent(data, callID: id) else {
            Issue.record("the call didn't end")
            return
        }
        #expect(cause == nil)
    }
}
