import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ApprovalSignedPageTests {
    @Test func aSignInRequestShowsWhatTheComputerWillPress() throws {
        let card = try #require(try RecordedApprovalCards.cards(in: "secret-sign-in-v1/worker-card.json", isSigned: true).first)
        let phone = try ApprovalSignedPageTestsHelpers.Phone(card.data, vault: SignedSample.home(card.object()))
        let words = try #require(phone.words?.signed?.question.line)
        let sentence = ApprovalText(now: phone.now).plain(words)
        #expect(sentence.contains("sign-in button"))
        #expect(UIKitComparison.visibleTexts(in: phone.view).contains(sentence))
    }

    @Test func onlyTheLoginThatSignsInSaysItBesideItsName() throws {
        let card = try #require(try RecordedApprovalCards.cards(in: "secret-sign-in-v1/worker-card.json", isSigned: true).first)
        var wire = try card.object()
        var use = try #require(wire["secretUse"] as? [String: Any])
        let items = try #require(use["items"] as? [[String: Any]])
        let encoded = try #require(items.first?["statement_b64url"] as? String)
        let bytes = try #require(Base64URL.decode(encoded))
        var filling = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        filling["sign_in"] = nil
        let id = "01HF7YAT000000000000000002"
        filling["request_id"] = id
        let filled = try #require(SecretCanonicalJSON.encode(filling))
        use["items"] = items + [["request_id": id, "statement_b64url": Base64URL.encode(filled)]]
        wire["secretUse"] = use
        let phone = try ApprovalSignedPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire), vault: SignedSample.home(wire))
        let signed = try #require(phone.words?.signed)
        let common = ApprovalText(now: phone.now).plain(try #require(signed.question.line))
        #expect(!common.contains("presses"))
        try #require(signed.requests.count == 2)
        #expect(signed.requests[1].signsIn == nil)
        let presses = ApprovalText(now: phone.now).plain(try #require(signed.requests[0].signsIn))
        #expect(presses == "Also presses the sign-in button")
        #expect(UIKitComparison.visibleTexts(in: phone.view).filter { $0 == presses }.count >= 1)
    }
}
