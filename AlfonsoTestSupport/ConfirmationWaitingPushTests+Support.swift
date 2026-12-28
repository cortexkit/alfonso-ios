import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

/// The sender's sealed waiting-confirmation alert and its withdrawal, as
/// pinned in `push-confirmation-waiting-v1`, opened by the production opener
/// with the synthetic test keys of `push-auth-v1/push-sealed-payload.json`.
enum ConfirmationPushFixture {
    typealias Object = [String: Any]

    static let computer = "22f952e0e97bf8e1ae553cec603b0dc30157d1f6c554c7070286474027ff0800"
    static let reference = "3f2a9c41d07b5e86a1c4f9e20d6b7a53"
    static let collapseID = "48015eabe73ea52cc26e6c0ded49f9b67b8088d98a4e8db7d84a682a0fadedd5"
    static let expiry: UInt64 = 1_800_000_290_123
    static let tapKey = SymmetricKey(data: Data(repeating: 7, count: 32))

    static var directory: URL {
        TestFolders.fixtures
            .appendingPathComponent("push-confirmation-waiting-v1")
    }

    static func samples() throws -> [Object] {
        let data = try Data(contentsOf: directory.appendingPathComponent("samples.json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [Object])
    }

    /// The first submit of the sample with `tag`: its sealed envelope, the
    /// collapse id it was submitted under, and the plaintext it records.
    static func submit(_ tag: String) throws -> (envelope: Data, collapseID: String, plaintext: Object) {
        let sample = try #require(try samples().first { $0["tag"] as? String == tag }, "no sample \(tag)")
        let submits = try #require(sample["submits"] as? [Object])
        let first = try #require(submits.first)
        let params = try #require((first["submit"] as? Object)?["params"] as? Object)
        let envelope = try #require((params["sealed_payload_base64"] as? String).flatMap { Data(base64Encoded: $0) })
        return (envelope, try #require(params["collapse_id"] as? String), try #require(first["plaintext"] as? Object))
    }

    static func phone() throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: PushAuthVectorCorpus.corpus().keys.phoneRecipient.privateKeyHex))
    }

    /// A paired computer holding the corpus sender key that sealed the samples.
    static func sender(id: String = computer) throws -> PushSenderComputer {
        let keys = try PushAuthVectorCorpus.corpus().keys
        return PushSenderComputer(computerID: id, machineID: nil, keys: [
            PushSenderKey(keyID: try Data(validatingHex: try #require(keys.macSender.keyIDHex)),
                          publicKey: try Data(validatingHex: keys.macSender.publicKeyHex), state: .current),
        ])
    }

    static func open(_ tag: String, senders: [PushSenderComputer]? = nil) throws -> AuthenticatedPushOpener.Opened {
        try AuthenticatedPushOpener.open(submit(tag).envelope, trying: [phone()], senders: senders ?? [sender()])
    }

    /// The alert as the cloud delivers it: the fixed line outside the seal,
    /// plus route fields a sender planted in the clear.
    static func alertRequest(identifier: String = collapseID, envelope: Data) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "Sender placeholder"
        // A category with actions and a grouping a sender might supply.
        content.categoryIdentifier = "sender-actions"
        content.threadIdentifier = "sender-thread"
        content.userInfo = [
            PushPayloadKeys.sealedBlob: envelope.base64EncodedString(),
            PushPayloadKeys.openedConfirmationRef: "ff".repeated(16),
            PushPayloadKeys.openedConfirmationComputer: "bb".repeated(32),
            PushPayloadKeys.openedConfirmationExpiresAtMs: NSNumber(value: UInt64(4_102_444_800_000)),
            PushPayloadKeys.askID: "planted",
            PushPayloadKeys.verifiedComputer: "bb".repeated(32),
        ]
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    final class Delivered {
        var content: UNNotificationContent?
    }

    /// Runs the alert through the production extension.
    static func deliver(
        _ request: UNNotificationRequest, senders: [PushSenderComputer]? = nil, marks: PushReplayMarks
    ) throws -> UNNotificationContent {
        let phone = try phone()
        let senders = try senders ?? [sender()]
        let service = NotificationService(sealingKeys: { [phone] }, senderComputers: { senders },
                                          replayMarks: { marks }, tapKey: { tapKey })
        let box = Delivered()
        service.didReceive(request) { box.content = $0 }
        return try #require(box.content, "the extension delivered nothing")
    }

    static func routing(_ content: UNNotificationContent, identifier: String = collapseID,
                        paired: [String] = [computer]) -> NotificationTapRouting {
        NotificationTapRouting(identifier: identifier, userInfo: content.userInfo,
                               pairedComputerIDs: paired, tapKey: { tapKey })
    }

    static func expectedTap() throws -> ConfirmationTap {
        ConfirmationTap(computerID: computer, reference: try #require(ConfirmationReference(reference)), expiresAtMs: expiry)
    }
}
