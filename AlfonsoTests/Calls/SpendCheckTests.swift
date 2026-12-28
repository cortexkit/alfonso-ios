import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Voice and Media couldn't ask whether a spending limit is reached, or earlier spending is still being added up. That's no limit,
/// and the person can try again.
struct SpendCheckTests {
    private static func object(_ name: String) throws -> [String: Any] {
        let file = TestFolders.fixtures.appendingPathComponent("spend-limit-v1.3/\(name).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    @Test(arguments: [("voice-message", "media.submit"), ("call-key", "realtime.token")], [
        (name: "not-checked", code: "spend_check_unavailable", reason: "spending_not_checked"),
        (name: "unsettled", code: "spending_unsettled", reason: "spending_unsettled"),
    ])
    func aStartThatWasNotCheckedIsNoLimit(_ start: (name: String, method: String), _ check: (name: String, code: String, reason: String)) throws {
        let answer = try #require(try Self.object("\(start.name)-\(check.name)")["answer"] as? [String: Any])
        #expect {
            try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["error": answer]), method: start.method)
        } throws: { error in
            let trouble = RefusalReason(error, from: VoiceWire.mediaModule)?.voiceTrouble
            return error.managementCode == check.code && trouble?.first.code == check.reason && trouble?.first.canTryAgain == true
        }
        let refusal = try #require(VoiceRefusal.decode(answer))
        #expect(refusal.code == check.code && refusal.serviceCause == nil && refusal.cardID == nil && refusal.retryAfterMs == 5_000)
    }

    @Test(arguments: ["not-checked", "unsettled"])
    func aCallThatEndsUncheckedNamesNoLimitAndSaysWhy(_ check: String) throws {
        let event = try #require(try Self.object("call-ended-\(check)")["event"] as? [String: Any])
        let id = try #require(event["call_id"] as? String), data = try JSONSerialization.data(withJSONObject: event)
        guard case let .ended(cause, told) = try CallWire.watchEvent(data, callID: id),
              case let .ended(geminiCause, geminiTold) = try GeminiCallWire.watchEvent(data, callID: id) else {
            Issue.record("the call didn't end")
            return
        }
        #expect(cause == nil && geminiCause == nil)
        for reason in [told, geminiTold] {
            let first = try #require(reason?.trouble(on: nil)?.first)
            #expect(first.isKnown && first.code == (check == "unsettled" ? "spending_unsettled" : "spending_not_checked"))
        }
    }
}
