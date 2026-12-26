import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

@MainActor
struct ScopedElicitationPushTests {
    private struct Sample {
        let collapseID: String
        var fields: [String: Any]

        init(_ name: String) throws {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/elicitation-push-scope-v1/\(name).json")
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            collapseID = try #require(object["collapse_id"] as? String)
            fields = try #require(object["plaintext"] as? [String: Any])
        }

        func plaintext() throws -> Data {
            try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        }
    }

    private struct Fixture {
        let a = AuthenticatedPushHarness()
        let b = AuthenticatedPushHarness()
        let tapKey = SymmetricKey(size: .bits256)
        let bID = "bc".repeated(32)
        let history = PushFailureHistory(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("scoped-push-\(UUID().uuidString)/history.json"))

        var rows: [PushSenderComputer] {
            func row(_ sender: AuthenticatedPushHarness, id: String, machine: String) -> PushSenderComputer {
                PushSenderComputer(computerID: id, machineID: machine, keys: [.init(
                    keyID: SealedPushPayload.keyID(for: sender.sender.publicKey),
                    publicKey: sender.sender.publicKey.rawRepresentation, state: .current)])
            }
            return [row(a, id: a.computerID, machine: "machine-from-hello"),
                    row(b, id: bID, machine: "machine-from-hello-b")]
        }

        func blob(_ sample: Sample, fromB: Bool = false) throws -> Data {
            try (fromB ? b : a).seal(sample.plaintext(), to: a.phone.publicKey)
        }

        func openInApp(_ blob: Data, identifier: String?, rule: PushReplayMarks.Rule = .strictlyNewer)
            -> AppPushOpening.Outcome {
            AppPushOpening.open(blob, sealingKeys: { [a.phone] }, senderComputers: { rows },
                                marks: a.marks, requestIdentifier: identifier, rule: rule)
        }

        func deliver(_ blob: Data, identifier: String, previous: [UNNotificationRequest] = []) throws
            -> UNNotificationRequest {
            let service = NotificationService(
                sealingKeys: { [a.phone] }, senderComputers: { rows }, replayMarks: { a.marks },
                pictureDataForAgent: { _ in nil }, failureHistory: { history },
                deliveredNotifications: { $0(previous) }, tapKey: { tapKey })
            let content = UNMutableNotificationContent()
            content.title = "Alfonso"
            content.body = "Needs attention"
            content.userInfo = [PushPayloadKeys.sealedBlob: blob.base64EncodedString()]
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            var shown: UNNotificationContent?
            service.didReceive(request) { shown = $0 }
            return UNNotificationRequest(identifier: identifier, content: try #require(shown), trigger: nil)
        }

        func cleanHistory() {
            try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent())
        }
    }

    @Test(arguments: ["scoped", "unscoped", "long-card"])
    func pinnedDeliveriesOpenInBothReaders(_ form: String) throws {
        let fixture = Fixture()
        defer { fixture.cleanHistory() }
        let sample = try Sample("\(form)-delivery")
        let cardID = try #require(sample.fields["elicitationId"] as? String)
        let blob = try fixture.blob(sample)
        let shown = try fixture.deliver(blob, identifier: sample.collapseID)
        #expect(shown.content.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedElicitation)
        #expect(shown.content.userInfo[PushPayloadKeys.elicitationID] as? String == cardID)
        #expect(fixture.openInApp(blob, identifier: sample.collapseID, rule: .consumingHandOff)
                == .opened(try sample.plaintext(), verifiedComputerID: fixture.a.computerID))

        if form != "long-card" {
            let retraction = try Sample("\(form)-retraction")
            let opened = try fixture.openInApp(fixture.blob(retraction), identifier: nil)
            #expect(opened == .opened(try retraction.plaintext(), verifiedComputerID: fixture.a.computerID))
        }
    }

    @Test func aScopedMismatchDoesNotReplaceAnAuthenticatedBanner() throws {
        let fixture = Fixture()
        defer { fixture.cleanHistory() }
        let good = try Sample("scoped-delivery")
        let bad = try Sample("refusal-notification-id-mismatch")
        let blob = try fixture.blob(bad)
        let refusal = PushExtensionStage.notificationIDMismatch
        let emptyFallback = try fixture.deliver(blob, identifier: bad.collapseID)
        #expect(emptyFallback.content.userInfo[PushPayloadKeys.extensionStage] as? String == refusal)
        #expect(emptyFallback.content.body == "Needs attention")
        #expect(emptyFallback.content.userInfo[PushPayloadKeys.elicitationID] == nil)
        #expect(fixture.openInApp(blob, identifier: bad.collapseID) == .refused(refusal))

        // Even if APNs agrees with the bad sealed id, that id still has to name
        // the computer and card in the seal. Silent wakes have no request id.
        let badSealedID = try #require(bad.fields["notificationId"] as? String)
        #expect(fixture.openInApp(blob, identifier: badSealedID) == .refused(refusal))
        #expect(fixture.openInApp(blob, identifier: nil) == .refused(refusal))
        let goodBlob = try fixture.blob(good)
        #expect(fixture.openInApp(goodBlob, identifier: badSealedID) == .refused(refusal))

        // The valid push has the same stamp. A refusal must not consume it.
        let original = try fixture.deliver(goodBlob, identifier: good.collapseID)
        #expect(original.content.body == "Approve a settings change")
        let preserved = try fixture.deliver(blob, identifier: bad.collapseID, previous: [original])
        #expect(preserved.content.body == original.content.body)
        #expect(preserved.content.userInfo[PushPayloadKeys.routeMAC] as? String
                == original.content.userInfo[PushPayloadKeys.routeMAC] as? String)
        #expect(fixture.history.entries().map(\.stage) == [refusal, refusal])

        let unsignedContent = try #require(original.content.mutableCopy() as? UNMutableNotificationContent)
        var info = unsignedContent.userInfo
        info[PushPayloadKeys.routeMAC] = nil
        unsignedContent.userInfo = info
        let unsigned = UNNotificationRequest(identifier: original.identifier, content: unsignedContent, trigger: nil)
        let notPreserved = try fixture.deliver(blob, identifier: bad.collapseID, previous: [unsigned])
        #expect(notPreserved.content.body == "Needs attention")
        #expect(notPreserved.content.userInfo[PushPayloadKeys.elicitationID] == nil)
    }

    @Test func aPresentButUnusableScopeIsNotAnUnscopedPush() throws {
        let fixture = Fixture()
        defer { fixture.cleanHistory() }
        let sample = try Sample("scoped-delivery")
        let cardID = try #require(sample.fields["elicitationId"] as? String)
        let refused = AppPushOpening.Outcome.refused(PushExtensionStage.notificationIDMismatch)
        for invalid: Any in [NSNull(), 17, ""] {
            var bad = sample
            bad.fields["notificationId"] = invalid
            #expect(fixture.openInApp(try fixture.blob(bad), identifier: cardID) == refused)
        }
        var missingMachine = sample
        missingMachine.fields["machineId"] = nil
        #expect(fixture.openInApp(try fixture.blob(missingMachine), identifier: sample.collapseID) == refused)

        let legacy = try Sample("unscoped-delivery")
        #expect(fixture.openInApp(try fixture.blob(legacy), identifier: sample.collapseID)
                == .refused(PushExtensionStage.collapseIDMismatch))
    }

    @Test func aScopedRetractionRemovesOnlyItsComputersBannerForTheSharedCard() throws {
        let fixture = Fixture()
        defer { fixture.cleanHistory() }
        let a = try Sample("shared-a-delivery")
        let b = try Sample("shared-b-delivery")
        #expect(a.collapseID != b.collapseID)
        let aRequest = try fixture.deliver(fixture.blob(a), identifier: a.collapseID)
        let bRequest = try fixture.deliver(fixture.blob(b, fromB: true), identifier: b.collapseID)
        let card = "el_1736"
        for computer in [fixture.a.computerID, fixture.bID] {
            #expect(fixture.a.marks.mark(computerID: computer, subject: .elicitation(card)) == 1_700_000_000_000)
        }

        let delivered = [aRequest, bRequest].map { NotificationReconcileRunner.deliveredNotification($0, tapKey: fixture.tapKey) }
        #expect(delivered.map(\.elicitationID) == [card, card])
        #expect(delivered.map(\.verifiedComputerID) == [fixture.a.computerID, fixture.bID])
        // The same computer may still have a valid unscoped banner on screen.
        let legacy = DeliveredNotification(id: card, askID: nil, elicitationID: card,
                                           verifiedComputerID: fixture.a.computerID)
        for (name, fromB, expected) in [("shared-a-retraction", false, a), ("shared-b-retraction", true, b)] {
            let sample = try Sample(name)
            let blob = try fixture.blob(sample, fromB: fromB)
            guard case let .opened(plaintext, computerID) = fixture.openInApp(blob, identifier: nil),
                  case let .retraction(retraction) = SilentPushRoute(plaintext: plaintext) else {
                Issue.record("\(name) did not open as a silent retraction")
                return
            }
            let notificationID = PushPayloadReader.notificationIDField(inPlaintext: plaintext) as? String
            #expect(NotificationReconcile.notificationIDs(
                clearedBy: retraction, delivered: delivered + [legacy], computerID: computerID,
                notificationID: notificationID) == [expected.collapseID])
            #expect(fixture.openInApp(blob, identifier: nil) == .refused(PushExtensionStage.replay))
        }
    }

    @Test func aScopedTapAndSweepUseTheAuthenticatedCardIDNotTheRequestID() throws {
        let fixture = Fixture()
        defer { fixture.cleanHistory() }
        let sample = try Sample("shared-b-delivery")
        let shown = try fixture.deliver(fixture.blob(sample, fromB: true), identifier: sample.collapseID)
        let computers = [fixture.a.computerID, fixture.bID]
        let tap = NotificationTapRouting(identifier: shown.identifier, userInfo: shown.content.userInfo,
                                         pairedComputerIDs: computers, tapKey: { fixture.tapKey })
        #expect(tap.claim == .elicitation("el_1736"))
        #expect(tap.verifiedComputerID == fixture.bID)

        let relabelled = UNNotificationRequest(identifier: "el_1736.fedcba9876543210", content: shown.content, trigger: nil)
        let unauthenticatedTap = NotificationTapRouting(identifier: relabelled.identifier, userInfo: relabelled.content.userInfo,
                                                       pairedComputerIDs: [fixture.bID], tapKey: { fixture.tapKey })
        #expect(unauthenticatedTap.claim == .nothing)
        #expect(NotificationReconcileRunner.staleNotificationIDs(
            in: [shown], pending: .unavailable, pendingElicitations: .known(["el_1736"]), tapKey: { fixture.tapKey }).isEmpty)
        #expect(NotificationReconcileRunner.staleNotificationIDs(
            in: [shown, relabelled], pending: .unavailable, pendingElicitations: .known([]), tapKey: { fixture.tapKey })
                == [sample.collapseID])
    }
}
