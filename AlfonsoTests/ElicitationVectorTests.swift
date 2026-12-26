import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
import UserNotifications
@testable import Alfonso

/// Loads the live consent push vectors held under
/// `Fixtures/elicitation-records-v1/`.
///
/// This subset holds the push vectors only. Each is `{"tag": ..., "reply": ...}`,
/// where `reply` is exactly what the sealed push carries.
enum ElicitationVectorCorpus {
    /// Expected value of the `tag` field in the held vectors.
    static let producerTag = "elicitation-records-v1"

    /// SHA-256 of every held file, so a changed byte fails loudly rather than
    /// being decoded as if it were the producer's.
    static let expectedSHA256: [String: String] = [
        "push-new.json": "a92b1927747fbbde082ab30614eca87d00b8dd733873a4308144496cc2ccb3d7",
        "push-retraction.json": "03c9e43e51552ef61662c3eadacb330613facb31ebf0b04d741f532971b45f0a",
    ]

    /// SHA-256 of the local README.md provenance note beside the push samples.
    static let readmeSHA256 = "c6cb6a7530bfcd800a96b4fc016722595b904473a777f7fdb164045c75cee1ac"

    static var directory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("elicitation-records-v1", isDirectory: true)
    }

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func sha256(_ name: String) throws -> String {
        SHA256.hash(data: try bytes(name)).map { String(format: "%02x", $0) }.joined()
    }

    /// The file's `tag` field, read so the tag check can be added in one line.
    static func vectorTag(_ name: String) throws -> String? {
        let root = try JSONSerialization.jsonObject(with: try bytes(name)) as? [String: Any]
        return root?["tag"] as? String
    }

    /// The `reply` value, re-encoded as the bytes a client would return.
    static func reply(_ name: String) throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: try bytes(name)) as? [String: Any],
              let reply = root["reply"]
        else { throw ManagementCallError(message: "\(name) has no reply") }
        return try JSONSerialization.data(withJSONObject: reply, options: .fragmentsAllowed)
    }
}

@MainActor
struct ElicitationVectorTests {
    typealias K = ElicitationWireKeys
    private let harness = AuthenticatedPushHarness()

    // MARK: Held bytes

    /// The held bytes are the producer's. A failure here means a held file
    /// changed, never that the tag is missing: that is the next test's failure.
    @Test func everyHeldVectorMatchesItsPinnedDigest() throws {
        #expect(ElicitationVectorCorpus.expectedSHA256.count == 2)
        for (name, expected) in ElicitationVectorCorpus.expectedSHA256 {
            #expect(try ElicitationVectorCorpus.sha256(name) == expected,
                "\(name) is not the byte-exact producer vector")
            #expect(try ElicitationVectorCorpus.vectorTag(name) == ElicitationVectorCorpus.producerTag,
                "\(name) is labelled with a different tag")
        }
        #expect(try ElicitationVectorCorpus.sha256("README.md") == ElicitationVectorCorpus.readmeSHA256)
    }

    // MARK: Push

    private func sealed(_ plaintext: Data) throws -> Data {
        try harness.seal(plaintext)
    }

    private func opened(_ name: String) throws -> Data {
        try harness.open(sealed(ElicitationVectorCorpus.reply(name)))
    }

    @MainActor
    private final class Box { var content: UNNotificationContent? }

    @Test func theNewCardVectorRoutesToTheConsentCard() throws {
        let plaintext = try opened("push-new.json")

        #expect(SilentPushRoute(plaintext: plaintext) == .consentAppeared("el_head"))

        // The visible notification carries the id through the extension, and
        // its tap is claimed as the consent card, never as an ask.
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "An agent needs your consent"
        let box = Box()
        let alertHarness = AuthenticatedPushHarness()
        content.userInfo = [PushPayloadKeys.sealedBlob: try alertHarness.seal(
            ElicitationVectorCorpus.reply("push-new.json")).base64EncodedString()]
        alertHarness.service().didReceive(
            UNNotificationRequest(identifier: "el_head", content: content, trigger: nil)
        ) { box.content = $0 }
        let delivered = try #require(box.content)
        #expect(delivered.body == "An agent needs your consent", "lock-screen text stays generic")
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .elicitation("el_head"))
    }

    @Test func theRetractionVectorClearsOnlyThatConsentsNotification() throws {
        let route = SilentPushRoute(plaintext: try opened("push-retraction.json"))

        #expect(route == .retraction(.elicitation("el_head")))
        guard case let .retraction(retraction) = route else { return }
        let delivered = [
            DeliveredNotification(id: "n_card", askID: nil, elicitationID: "el_head", verifiedComputerID: "sender"),
            DeliveredNotification(id: "n_other_card", askID: nil, elicitationID: "el_worker", verifiedComputerID: "sender"),
            DeliveredNotification(id: "n_ask_same_id", askID: "el_head", verifiedComputerID: "sender"),
        ]
        #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered, computerID: "sender")
            == ["n_card"])
    }
}
