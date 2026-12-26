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
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push-confirmation-waiting-v1")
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

@MainActor @Suite(.serialized)
struct ConfirmationWaitingPushTests {
    private typealias Fixture = ConfirmationPushFixture

    /// A refused waiting confirmation shows only the fixed line, keeps no
    /// sender category or grouping, and carries nothing a tap could use.
    static func expectRefusedConfirmationContent(
        _ shown: UNNotificationContent, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(shown.title == "Alfonso", sourceLocation: sourceLocation)
        #expect(shown.subtitle.isEmpty, sourceLocation: sourceLocation)
        #expect(shown.body == "A confirmation is waiting", sourceLocation: sourceLocation)
        #expect(shown.categoryIdentifier.isEmpty, sourceLocation: sourceLocation)
        #expect(shown.threadIdentifier.isEmpty, sourceLocation: sourceLocation)
        #expect(shown.userInfo[PushPayloadKeys.openedConfirmationRef] == nil, sourceLocation: sourceLocation)
        #expect(shown.userInfo[PushPayloadKeys.routeMAC] == nil, sourceLocation: sourceLocation)
    }

    @Test func thePinnedSampleFilesMatchTheirChecksums() throws {
        let sums = try String(contentsOf: Fixture.directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        #expect(Set(lines.compactMap { $0.last.map(String.init) }) == ["README.md", "samples.json", "submit-wire.json"])
        for line in lines {
            let name = try #require(line.last.map(String.init))
            let data = try Data(contentsOf: Fixture.directory.appendingPathComponent(name))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == String(line[0]), "\(name)")
        }
    }

    @Test func theAlertAndBothWithdrawalsOpenToTheirRecordedPlaintext() throws {
        for tag in ["send", "withdraw_before_deadline", "withdraw_after_deadline"] {
            let submit = try Fixture.submit(tag)
            // Only the second computer holds the key that sealed the samples.
            let empty = PushSenderComputer(computerID: "aa".repeated(32), machineID: nil, keys: [])
            let opened = try Fixture.open(tag, senders: [empty, try Fixture.sender()])
            #expect(opened.sender.routeComputerID == Fixture.computer, "\(tag)")
            let decoded = try #require(JSONSerialization.jsonObject(with: opened.plaintext) as? NSDictionary)
            #expect(decoded == submit.plaintext as NSDictionary, "\(tag) opened to other content")
            let confirmation = try #require(PushPayloadReader.confirmation(inPlaintext: opened.plaintext), "\(tag)")
            #expect(confirmation.notificationID == submit.collapseID)
            #expect(confirmation.computer == Fixture.computer)
            #expect(PushPayloadReader.subject(inPlaintext: opened.plaintext) == .confirmation(confirmation.requestRef))
            if tag == "send" {
                #expect(confirmation == PushConfirmation(requestRef: Fixture.reference, computer: Fixture.computer,
                    notificationID: Fixture.collapseID, eventAtMs: 1_800_000_000_000, expiresAtMs: Fixture.expiry))
                #expect(PushPayloadReader.retraction(inPlaintext: opened.plaintext) == nil)
                #expect(SilentPushRoute(plaintext: opened.plaintext) == .notActionable)
            } else {
                #expect(confirmation.isWithdrawal)
                let retraction = PushRetraction.confirmation(confirmation.requestRef, notificationID: submit.collapseID)
                #expect(PushPayloadReader.retraction(inPlaintext: opened.plaintext) == retraction)
                #expect(SilentPushRoute(plaintext: opened.plaintext) == .retraction(retraction))
            }
            // No ask, card, review or notice reading applies to it.
            #expect(PushPayloadReader.askID(inPlaintext: opened.plaintext) == nil)
            #expect(PushPayloadReader.elicitationID(inPlaintext: opened.plaintext) == nil)
            #expect(PushPayloadReader.deliveryBody(inPlaintext: opened.plaintext) == nil)
            #expect(LiveEvent.fromSealedPlaintext(opened.plaintext) == nil)
        }
    }

    @Test func theExtensionShowsOnlyTheFixedLineAndProvesTheTapsReferenceAndExpiry() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let shown = try Fixture.deliver(Fixture.alertRequest(envelope: Fixture.submit("send").envelope), marks: marks)
        #expect(shown.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedConfirmation)
        #expect(shown.title == "Alfonso")
        #expect(shown.subtitle.isEmpty)
        #expect(shown.body == "A confirmation is waiting")
        // No sender-supplied category, actions or grouping attach.
        #expect(shown.categoryIdentifier.isEmpty)
        #expect(shown.threadIdentifier.isEmpty)
        // Neither the computer's name nor any planted route survives.
        #expect(shown.userInfo[PushPayloadKeys.askID] == nil)
        let texts = [shown.title, shown.subtitle, shown.body] + shown.userInfo.values.compactMap { $0 as? String }
        #expect(!texts.contains { $0.contains("Studio") })
        #expect(shown.userInfo[PushPayloadKeys.openedConfirmationRef] as? String == Fixture.reference)
        #expect(shown.userInfo[PushPayloadKeys.openedConfirmationComputer] as? String == Fixture.computer)
        #expect((shown.userInfo[PushPayloadKeys.openedConfirmationExpiresAtMs] as? NSNumber)?.uint64Value == Fixture.expiry)
        #expect(shown.userInfo[PushPayloadKeys.verifiedComputer] as? String == Fixture.computer)
        #expect(marks.mark(computerID: Fixture.computer, subject: .confirmation(Fixture.reference)) == 1_800_000_000_000)

        let routing = Fixture.routing(shown)
        #expect(routing.claim == .confirmation(try Fixture.expectedTap()))
        #expect(routing.verifiedComputerID == Fixture.computer)
        #expect(routing.canRoute(to: [Fixture.computer]))
        let queue = RootLinkQueue()
        guard case .nothing = queue.claim(routing) else {
            Issue.record("A confirmation tap must not uncover home, change tabs or pop a screen")
            return
        }
        #expect(queue.confirmation.value == (try Fixture.expectedTap()))
        #expect(queue.ask.value == nil && queue.elicitation.value == nil && queue.room.value == nil)
    }

    /// Without a verifiable routing label the tap only opens the app.
    @Test func anUnverifiableTapOpensNothing() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let shown = try Fixture.deliver(Fixture.alertRequest(envelope: Fixture.submit("send").envelope), marks: marks)
        var variants: [(String, [AnyHashable: Any], String, [String])] = []
        func changed(_ key: String, _ value: Any?) -> [AnyHashable: Any] {
            var info = shown.userInfo
            info[key] = value
            return info
        }
        variants.append(("another reference", changed(PushPayloadKeys.openedConfirmationRef, "00".repeated(16)),
                         Fixture.collapseID, [Fixture.computer]))
        variants.append(("another expiry", changed(PushPayloadKeys.openedConfirmationExpiresAtMs,
                                                   NSNumber(value: Fixture.expiry + 1)), Fixture.collapseID, [Fixture.computer]))
        variants.append(("no expiry", changed(PushPayloadKeys.openedConfirmationExpiresAtMs, nil),
                         Fixture.collapseID, [Fixture.computer]))
        variants.append(("another computer", changed(PushPayloadKeys.openedConfirmationComputer, "bb".repeated(32)),
                         Fixture.collapseID, [Fixture.computer, "bb".repeated(32)]))
        variants.append(("no proof", changed(PushPayloadKeys.routeMAC, nil), Fixture.collapseID, [Fixture.computer]))
        variants.append(("another identifier", shown.userInfo, "relabelled", [Fixture.computer]))
        variants.append(("an unpaired computer", shown.userInfo, Fixture.collapseID, ["bb".repeated(32)]))
        variants.append(("no computer paired", shown.userInfo, Fixture.collapseID, []))
        for (name, info, identifier, paired) in variants {
            let routing = NotificationTapRouting(identifier: identifier, userInfo: info,
                                                 pairedComputerIDs: paired, tapKey: { Fixture.tapKey })
            #expect(routing.claim == .nothing, "\(name)")
            #expect(!routing.canRoute(to: paired), "\(name)")
        }
        let otherKey = NotificationTapRouting(identifier: Fixture.collapseID, userInfo: shown.userInfo,
            pairedComputerIDs: [Fixture.computer], tapKey: { SymmetricKey(size: .bits256) })
        #expect(otherKey.claim == .nothing)
        // A planted copy of the fields, without the extension's stage, is not a confirmation either.
        var planted = shown.userInfo
        planted[PushPayloadKeys.extensionStage] = PushExtensionStage.opened
        #expect(NotificationTapClaim(userInfo: planted) == .nothing)
    }

    /// The confirmation fields are added to the proof only when present, so
    /// a tap on any other kind is authenticated over its exact earlier bytes.
    @Test func otherTapsKeepTheirAuthenticatedBytes() {
        let info: [AnyHashable: Any] = [
            PushPayloadKeys.extensionStage: PushExtensionStage.opened,
            PushPayloadKeys.verifiedComputer: "aa".repeated(32),
            PushPayloadKeys.askID: "ask_1",
        ]
        // Computed independently, in another language, from the encoding
        // that existed before confirmation fields were added.
        #expect(PushTapAuthentication.signature(identifier: "ask_1", info: info, key: Fixture.tapKey)
                == "W6XTHYrjzy3YCt4GThq2tns+JynD2i4w3MppomR3eE0=")
    }

    @Test func aSealedComputerThatDidNotVerifyThePushIsRefusedAndMarksNothing() throws {
        let other = "bb".repeated(32)
        for senders in [[try Fixture.sender(id: other)], [try Fixture.sender(), try Fixture.sender(id: other)]] {
            let marks = AuthenticatedPushFixtures.freshMarks()
            let opened = try Fixture.open("send", senders: senders)
            #expect(throws: AuthenticatedPushRefusal.confirmationComputerMismatch) {
                try AuthenticatedPushGate.check(opened, requestIdentifier: Fixture.collapseID, marks: marks)
            }
            for computer in senders.map(\.computerID) {
                #expect(marks.mark(computerID: computer, subject: .confirmation(Fixture.reference)) == nil)
            }
            let shown = try Fixture.deliver(Fixture.alertRequest(envelope: Fixture.submit("send").envelope),
                                            senders: senders, marks: marks)
            #expect(shown.userInfo[PushPayloadKeys.extensionStage] as? String
                    == PushExtensionStage.refusedConfirmation)
            Self.expectRefusedConfirmationContent(shown)
            #expect(shown.userInfo[PushPayloadKeys.openedConfirmationRef] == nil)
            #expect(Fixture.routing(shown, paired: senders.map(\.computerID)).claim == .nothing)
        }
    }

    @Test func aRelabelledCollapseIDIsRefusedBeforeTheStampIsSpent() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let opened = try Fixture.open("send")
        #expect(throws: AuthenticatedPushRefusal.collapseIDMismatch) {
            try AuthenticatedPushGate.check(opened, requestIdentifier: "another-request", marks: marks)
        }
        #expect(marks.mark(computerID: Fixture.computer, subject: .confirmation(Fixture.reference)) == nil)
        #expect(try AuthenticatedPushGate.check(opened, requestIdentifier: Fixture.collapseID, marks: marks)
                == .confirmation(Fixture.reference))
    }

    /// The withdrawal can reach the phone first. The alert that follows is
    /// then a replay: it keeps the generic line and carries nothing to tap.
    @Test func aWithdrawalArrivingFirstLeavesTheLateAlertWithNothingToOpen() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let phone = try Fixture.phone()
        let outcome = AppPushOpening.open(try Fixture.submit("withdraw_before_deadline").envelope,
            sealingKeys: { [phone] }, senderComputers: { [try Fixture.sender()] }, marks: marks)
        guard case let .opened(plaintext, computer) = outcome else {
            Issue.record("The withdrawal did not open: \(outcome)")
            return
        }
        #expect(computer == Fixture.computer)
        #expect(SilentPushRoute(plaintext: plaintext)
                == .retraction(.confirmation(Fixture.reference, notificationID: Fixture.collapseID)))
        let shown = try Fixture.deliver(Fixture.alertRequest(envelope: Fixture.submit("send").envelope), marks: marks)
        #expect(shown.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.refusedConfirmation)
        Self.expectRefusedConfirmationContent(shown)
        #expect(shown.userInfo[PushPayloadKeys.openedConfirmationRef] == nil)
        #expect(Fixture.routing(shown).claim == .nothing)
        // The same withdrawal delivered again is refused as well.
        #expect(AppPushOpening.open(try Fixture.submit("withdraw_before_deadline").envelope,
            sealingKeys: { [phone] }, senderComputers: { [try Fixture.sender()] }, marks: marks)
                == .refused(PushExtensionStage.replay))
    }

    /// A withdrawal removes only the authenticated delivered alert with its
    /// reference and collapse id, from its own computer, even after expiry.
    @Test func aWithdrawalRemovesOnlyTheMatchingAuthenticatedAlert() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let alert = try Fixture.deliver(Fixture.alertRequest(envelope: Fixture.submit("send").envelope), marks: marks)
        func request(_ id: String, _ info: [AnyHashable: Any]) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.userInfo = info
            return UNNotificationRequest(identifier: id, content: content, trigger: nil)
        }
        func signed(_ id: String, reference: String, expiry: UInt64) -> UNNotificationRequest {
            var info: [AnyHashable: Any] = [
                PushPayloadKeys.extensionStage: PushExtensionStage.openedConfirmation,
                PushPayloadKeys.verifiedComputer: Fixture.computer,
                PushPayloadKeys.openedConfirmationRef: reference,
                PushPayloadKeys.openedConfirmationComputer: Fixture.computer,
                PushPayloadKeys.openedConfirmationExpiresAtMs: NSNumber(value: expiry),
            ]
            info[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(identifier: id, info: info, key: Fixture.tapKey)
            return request(id, info)
        }
        var unsigned = alert.userInfo
        unsigned[PushPayloadKeys.routeMAC] = nil
        let late = try Fixture.submit("withdraw_after_deadline")
        let lateReference = try #require(late.plaintext["request_ref"] as? String)
        let delivered = [
            request(Fixture.collapseID, alert.userInfo),
            signed("another-alert", reference: "00".repeated(16), expiry: Fixture.expiry),
            request("unsigned-copy", unsigned),
            signed(late.collapseID, reference: lateReference, expiry: 1_800_000_000_500),
            request("an-ask", [PushPayloadKeys.askID: Fixture.reference, PushPayloadKeys.verifiedComputer: Fixture.computer]),
        ].map { NotificationReconcileRunner.deliveredNotification($0, tapKey: Fixture.tapKey) }

        for (tag, expected) in [("withdraw_before_deadline", [Fixture.collapseID]),
                                ("withdraw_after_deadline", [late.collapseID])] {
            let plaintext = try Fixture.open(tag).plaintext
            let retraction = try #require(PushPayloadReader.retraction(inPlaintext: plaintext))
            #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered,
                                                          computerID: Fixture.computer) == expected, "\(tag)")
            #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered,
                                                          computerID: "bb".repeated(32)).isEmpty, "\(tag)")
            #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered,
                                                          computerID: nil).isEmpty, "\(tag)")
        }
        // The open-time sweep never treats a waiting alert as a stale ask or card.
        #expect(NotificationReconcile.staleNotificationIDs(delivered: Array(delivered.prefix(4)),
            pending: .known([]), pendingElicitations: .known([])).isEmpty)
    }

    /// Independent synthetic failures, built from the pinned alert plaintext.
    @Test func mixedSubjectsAndMalformedFieldsNameNothing() throws {
        let base = try Fixture.submit("send").plaintext
        func reads(_ edit: (inout ConfirmationPushFixture.Object) -> Void) throws -> Bool {
            var fields = base
            edit(&fields)
            let plaintext = try JSONSerialization.data(withJSONObject: fields)
            return PushPayloadReader.subject(inPlaintext: plaintext) != nil
        }
        #expect(try reads { _ in })
        let refused: [(String, (inout ConfirmationPushFixture.Object) -> Void)] = [
            ("an ask id beside it", { $0["askId"] = "ask_1" }),
            ("a card id beside it", { $0["elicitationId"] = "el_1" }),
            ("a notice beside it", { $0["noticeId"] = 4 }),
            ("an agent message beside it", { $0["agentMessageId"] = "m1" }),
            ("an uppercase reference", { $0["request_ref"] = Fixture.reference.uppercased() }),
            ("a short reference", { $0["request_ref"] = String(Fixture.reference.dropLast()) }),
            ("no reference", { $0["request_ref"] = nil }),
            ("a short computer", { $0["computer"] = String(Fixture.computer.dropLast()) }),
            ("no computer", { $0["computer"] = nil }),
            ("no collapse id", { $0["notificationId"] = nil }),
            ("an empty collapse id", { $0["notificationId"] = "" }),
            ("an expiry as text", { $0["expires_at_ms"] = String(Fixture.expiry) }),
            ("no expiry", { $0["expires_at_ms"] = nil }),
            ("a zero expiry", { $0["expires_at_ms"] = 0 }),
            ("no stamp", { $0["eventAtMs"] = nil }),
            ("a delivery kind", { $0["kind"] = "delivery" }),
            ("no kind", { $0["kind"] = nil }),
        ]
        for (name, edit) in refused {
            #expect(try !reads(edit), "\(name)")
        }
    }
}

extension ConfirmationWaitingPushTests {
    /// When the app opens, the sweep removes an authenticated alert whose
    /// original expiry has passed, and anything else iOS still shows under an
    /// identifier the extension recorded for a decrypted confirmation. A
    /// verified notification of another kind, or a clear-text label alone,
    /// removes nothing.
    @Test func theOpenTimeSweepRemovesOnlyExpiredOrRefusedConfirmationAlerts() throws {
        typealias Fixture = ConfirmationPushFixture
        let marks = AuthenticatedPushFixtures.freshMarks()
        let envelope = try Fixture.submit("send").envelope
        let opened = try Fixture.deliver(Fixture.alertRequest(envelope: envelope), marks: marks)
        #expect(opened.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedConfirmation)
        // The same push under another identifier is refused, and recorded.
        let refused = try Fixture.deliver(Fixture.alertRequest(identifier: "relabelled", envelope: envelope), marks: marks)
        #expect(refused.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.refusedConfirmation)
        Self.expectRefusedConfirmationContent(refused)
        // What iOS shows when the extension runs out of time is the sender's
        // content, with no opened stage, under an identifier it recorded.
        try marks.recordConfirmation(identifier: "timed-out")
        try marks.recordConfirmation(identifier: "recorded-ask")
        let recorded = marks.confirmationIdentifiers()
        #expect(recorded == [Fixture.collapseID, "relabelled", "timed-out", "recorded-ask"])

        func request(_ id: String, _ info: [AnyHashable: Any]) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.userInfo = info
            return UNNotificationRequest(identifier: id, content: content, trigger: nil)
        }
        var ask: [AnyHashable: Any] = [
            PushPayloadKeys.extensionStage: PushExtensionStage.opened,
            PushPayloadKeys.verifiedComputer: Fixture.computer,
            PushPayloadKeys.askID: "ask_1",
        ]
        ask[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(identifier: "recorded-ask", info: ask, key: Fixture.tapKey)
        let requests = [
            request(Fixture.collapseID, opened.userInfo),
            request("relabelled", refused.userInfo),
            request("timed-out", [PushPayloadKeys.extensionStage: PushExtensionStage.entered]),
            request("recorded-ask", ask),
            // Labels in the clear, under identifiers the extension never recorded.
            request("planted-refusal", [PushPayloadKeys.extensionStage: PushExtensionStage.refusedConfirmation]),
            request("planted-alert", opened.userInfo),
        ]
        func sweep(atMilliseconds milliseconds: UInt64) -> Set<String> {
            Set(NotificationReconcileRunner.staleConfirmationIDs(
                in: requests, recordedIdentifiers: recorded,
                now: Date(timeIntervalSince1970: Double(milliseconds) / 1000), tapKey: { Fixture.tapKey }))
        }
        #expect(sweep(atMilliseconds: Fixture.expiry - 1) == ["relabelled", "timed-out"])
        #expect(sweep(atMilliseconds: Fixture.expiry) == [Fixture.collapseID, "relabelled", "timed-out"])
        // Without the tap key nothing can be told apart, so nothing is removed.
        #expect(NotificationReconcileRunner.staleConfirmationIDs(
            in: requests, recordedIdentifiers: recorded, now: Date(timeIntervalSince1970: Double(Fixture.expiry) / 1000),
            tapKey: { throw PushSealingKey.Failure.corruptStoredKey }).isEmpty)
    }
}
