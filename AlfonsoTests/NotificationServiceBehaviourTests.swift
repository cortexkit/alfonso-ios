import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

/// What the extension DOES with a notification, driven rather than scanned.
///
/// iOS instantiating the extension is untestable — that part is a process no
/// unit test enters, and the source-scan fences cover it. But the class itself
/// is ordinary code: a request can be constructed, `didReceive` called, and the
/// content it delivers inspected. That distinction matters because everything
/// below was previously asserted by reading source, which proves the calls are
/// present and never what they produce.
struct NotificationServiceBehaviourTests {
    private let harness = AuthenticatedPushHarness()

    /// Runs the extension against one payload and returns what it delivered.
    ///
    /// Waits for the handler rather than assuming it is called synchronously,
    /// and fails on a timeout instead of hanging: a path that never delivers is
    /// the defect this exists to catch, and iOS shows the placeholder rather
    /// than reporting it.
    @MainActor
    private func deliver(
        userInfo: [AnyHashable: Any],
        title: String = "Alfonso",
        body: String = "needs you",
        threadIdentifier: String = "sender-thread",
        service suppliedService: NotificationService? = nil,
        identifier: String? = nil
    ) async throws -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.subtitle = "sender subtitle"
        content.sound = .default
        content.threadIdentifier = threadIdentifier
        content.userInfo = userInfo
        let request = UNNotificationRequest(
            identifier: identifier ?? requestIdentifier(in: userInfo) ?? UUID().uuidString, content: content, trigger: nil)

        // The content is captured into a box rather than resumed directly: iOS's
        // handler type is not Sendable, so the value cannot cross the
        // continuation. Everything here is on the main actor, so the box is only
        // ever touched from one place.
        let box = DeliveredBox()
        let service = suppliedService ?? harness.service()
        service.didReceive(request) { delivered in
            box.content = delivered
        }
        return try #require(box.content, "the extension never delivered a notification")
    }

    /// Holds the delivered content across the handler callback.
    @MainActor
    private final class DeliveredBox {
        var content: UNNotificationContent?
    }

    /// Seals synthetic events with increasing stamps and a per-test sender key.
    private func sealedBlob(payload: [String: Any]) throws -> String {
        try harness.seal(harness.plaintext(payload)).base64EncodedString()
    }

    private func sealedBlob(askID: String) throws -> String {
        try sealedBlob(payload: [PushPayloadKeys.askID: askID])
    }

    private func sealedBlob(
        askID: String,
        recipient: Curve25519.KeyAgreement.PublicKey
    ) throws -> String {
        try harness.seal(harness.plaintext([PushPayloadKeys.askID: askID]), to: recipient).base64EncodedString()
    }

    /// Models the APNs collapse id, including a scoped card's notification id.
    /// Unreadable envelopes still reach the extension and its refusal paths.
    private func requestIdentifier(in userInfo: [AnyHashable: Any]) -> String? {
        if let blob = PushPayloadReader.sealedBlob(in: userInfo),
           let opened = try? AuthenticatedPushOpener.open(
            blob, trying: [harness.phone], senders: harness.computers()) {
            switch PushPayloadReader.subject(inPlaintext: opened.plaintext) {
            case let .ask(id)?, let .review(id)?: return id
            case let .elicitation(id)?: return PushPlaintextVectorCorpus.notificationID(in: opened.plaintext) ?? id
            case let .room(roomID, postSeq)?: return "\(roomID):\(postSeq)"
            case let .notice(id)?: return "notice-\(id)"
            case .noticeSummary?: return "notice-summary"
            case let .agentMessage(id, _)?, let .agentMessageRetraction(id, _)?: return id
            case .confirmation?: return PushPayloadReader.confirmation(inPlaintext: opened.plaintext)?.notificationID
            case nil: return nil
            }
        }
        return nil
    }

    /// Producer attribution fields stay unchanged. Older plaintext samples lack
    /// replay stamps, so only those receive a fresh synthetic event stamp.
    @MainActor
    private func deliverPlaintext(_ plaintext: Data) async throws -> UNNotificationContent {
        let fields = try #require(try JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        let bytes: Data
        if fields[PushPayloadKeys.eventAtMs] == nil {
            bytes = try harness.plaintext(fields)
        } else {
            bytes = plaintext
        }
        let blob = try harness.seal(bytes).base64EncodedString()
        return try await deliver(userInfo: [PushPayloadKeys.sealedBlob: blob, "unrelated": "preserved"])
    }

    @MainActor
    private func deliverPayload(_ payload: [String: Any]) async throws -> UNNotificationContent {
        try await deliverPlaintext(JSONSerialization.data(withJSONObject: payload))
    }

    @Test @MainActor func theAskDeliveryVectorUsesTheSealedAgentTitleAndThread() async throws {
        let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("ask-delivery.jcs"))
        #expect(delivered.title == "Ada")
        #expect(delivered.threadIdentifier == "agent-ada")
        #expect(delivered.body == "needs you")
        #expect(delivered.subtitle == "sender subtitle")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_pointer_only")
        #expect(delivered.userInfo[PushPayloadKeys.elicitationID] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == harness.computerID)
        #expect(delivered.userInfo["unrelated"] as? String == "preserved")
        #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.opened)
    }

    @Test @MainActor func anAskUpdateNamesTheAgentQuestionAndSealedReplyExcerpt() async throws {
        let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("ask-thread-update.jcs"))
        #expect(delivered.title == "Ada")
        #expect(delivered.threadIdentifier == "agent-ada")
        #expect(delivered.body == "On “Should the operator approve the launch?”: The launch is ready. Checks passed.")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_pointer_only")
        #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == harness.computerID)
        #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.opened)
    }

    /// The v1.6 thread-update shape had only its pointer and event stamp.
    /// Unsealed fields cannot supply the missing display text or attribution.
    @Test @MainActor func anOldAskUpdateKeepsTodaysGenericNotification() async throws {
        let plaintext = Data(#"{"askId":"ask_pointer_only","eventAtMs":2000,"kind":"thread_update","machineId":"machine-from-hello"}"#.utf8)
        let blob = try harness.seal(plaintext).base64EncodedString()
        let delivered = try await deliver(userInfo: [
            PushPayloadKeys.sealedBlob: blob,
            "agentName": "Unsealed agent", "agentId": "unsealed-agent",
            "question": "Unsealed question", "excerpt": "Unsealed reply",
        ], body: "An ask has an update")
        #expect(delivered.title == "Alfonso")
        #expect(delivered.body == "An ask has an update")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_pointer_only")
    }

    @Test @MainActor func reviewReplySamplesOpenThroughTheSealWithoutReplyText() async throws {
        for (sample, body) in [
            ("review-reply-one-note", "Replied to your note on plan.md"),
            ("review-reply-multi-note", "Replied to 3 notes on plan.md"),
        ] {
            let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("\(sample).jcs"))
            #expect(delivered.title == "Ada")
            #expect(delivered.body == body)
            #expect(delivered.threadIdentifier == "agent-ada")
            #expect(delivered.userInfo[PushPayloadKeys.reviewID] as? String == "rv_reply")
            #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
            #expect(delivered.userInfo[PushPayloadKeys.elicitationID] == nil)
            // The key that verified the push names the computer; the sealed
            // machine ID is only checked against it, never passed on.
            #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
            #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == harness.computerID)
            #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedReview)
            #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .review("rv_reply"))
        }
    }

    /// Every room sample opens through the seal with the agent and the room
    /// in the title and only the sealed excerpt in the body. The tap carries
    /// the room, the post and the verifying computer, never the machine id
    /// or text from outside the seal.
    @Test @MainActor func roomMentionSamplesOpenThroughTheSealAtTheirPost() async throws {
        for (sample, postSeq, body, thread) in [
            ("room-mention", UInt64(4), "Deploy window moved @operator, please confirm", "agent-host"),
            ("room-mention-floor", UInt64(5), "You have the floor", "agent-host"),
            ("room-mention-unregistered", UInt64(6), "Deploy window moved @operator, please confirm", "sender-thread"),
        ] {
            let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("\(sample).jcs"))
            #expect(delivered.title == "Host in Release planning", "\(sample)")
            #expect(delivered.body == body, "\(sample)")
            #expect(delivered.threadIdentifier == thread, "\(sample)")
            #expect(delivered.subtitle == "sender subtitle", "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.roomID] as? String == "rm_mention", "\(sample)")
            #expect((delivered.userInfo[PushPayloadKeys.postSeq] as? NSNumber)?.uint64Value == postSeq, "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.askID] == nil, "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.elicitationID] == nil, "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.reviewID] == nil, "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil, "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == harness.computerID, "\(sample)")
            #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedRoom, "\(sample)")
            #expect(NotificationTapClaim(userInfo: delivered.userInfo)
                == .room(RoomRoute(roomID: "rm_mention", postSeq: postSeq)), "\(sample)")
        }
    }

    @Test @MainActor func theElicitationDeliveryVectorUsesTheSealedAgentTitleAndThread() async throws {
        let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("elicitation-delivery.jcs"))
        #expect(delivered.title == "Grace")
        #expect(delivered.threadIdentifier == "agent-grace")
        #expect(delivered.body == "needs you")
        #expect(delivered.subtitle == "sender subtitle")
        #expect(delivered.userInfo[PushPayloadKeys.elicitationID] as? String == "el_head")
        #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == harness.computerID)
        #expect(delivered.userInfo["unrelated"] as? String == "preserved")
        #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedElicitation)
    }

    @Test @MainActor func cardSamplesKeepAgentAttributionAndShowThePhoneApprovalLines() async throws {
        for (sample, id, heading) in [
            ("card-consent-delivery", "el_consent", "Approve on this phone"),
            ("card-secret-use-delivery", "el_secret", "Approve secret use"),
        ] {
            let plaintext = try PushPlaintextVectorCorpus.bytes("\(sample).jcs")
            let delivered = try await deliver(userInfo: [
                PushPayloadKeys.sealedBlob: harness.seal(plaintext).base64EncodedString(),
                "cardKind": "rich_ui", "subject": "Unsealed subject", "agentName": "Unsealed agent",
            ], title: "Unsealed title")
            #expect(delivered.title == "Grace")
            #expect(delivered.body == "\(heading)\nGrace in project CortexKit")
            #expect(delivered.subtitle == "")
            #expect(delivered.threadIdentifier == "agent-grace")
            #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedElicitation)
            #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .elicitation(id))
            #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == harness.computerID)
            #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
        }
    }

    /// A card that takes the place of one that has just rung comes silently.
    @Test(arguments: [true, false, nil]) @MainActor func aQuietCardKeepsItsBannerWithoutASound(_ quiet: Bool?) async throws {
        var fields: [String: Any] = ["elicitationId": "el_10", "kind": "elicitation", "cardKind": "config_plan"]
        fields["quiet"] = quiet
        let delivered = try await deliver(userInfo: [
            PushPayloadKeys.sealedBlob: harness.seal(harness.plaintext(fields)).base64EncodedString(), "quiet": true])
        #expect(delivered.body == "Approve a settings change")
        #expect((delivered.sound == nil) == (quiet == true))
        #expect(delivered.interruptionLevel == (quiet == true ? .passive : .active))
    }

    @Test @MainActor func theRecordedQuietCardComesWithoutASound() async throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push-plaintext-v1/card-quiet-delivery.jcs")
        let delivered = try await deliverPlaintext(Data(contentsOf: sample))
        #expect(delivered.title == "Grace" && delivered.body == "Approve secret use\nGrace in project CortexKit")
        #expect(delivered.sound == nil && delivered.interruptionLevel == .passive)
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .elicitation("el_secret_quiet"))
    }

    @Test @MainActor func cardBannersDeriveEveryKindAndNeverUseAnUnsealedSubject() async throws {
        for (kind, heading) in [
            ("secret_use", "Approve secret use"), ("flow_install", "Approve an automation install"),
            ("consent", "Approve on this phone"), ("rich_ui", "Approve a view"),
            ("future_kind", "Approval needed"),
        ] {
            let plaintext = try harness.plaintext([
                "elicitationId": "el_\(kind)", "kind": "elicitation", "cardKind": kind,
            ])
            let delivered = try await deliver(userInfo: [
                PushPayloadKeys.sealedBlob: harness.seal(plaintext).base64EncodedString(),
                "subject": "Unsealed subject", "agentName": "Unsealed agent",
            ], title: "Unsealed title")
            #expect(delivered.title == "Alfonso")
            #expect(delivered.body == heading)
            #expect(delivered.subtitle == "")
        }
    }

    @Test @MainActor func cardRetractionSampleClearsOnlyTheDeliveredSecretCard() async throws {
        let delivery = try PushPlaintextVectorCorpus.bytes("card-secret-use-delivery.jcs")
        let identifier = try #require(PushPlaintextVectorCorpus.notificationID(in: delivery))
        let delivered = try await deliverPlaintext(delivery)
        let id = try #require(delivered.userInfo[PushPayloadKeys.elicitationID] as? String)
        #expect(id == "el_secret")
        let consent = try PushPlaintextVectorCorpus.bytes("card-consent-delivery.jcs")
        let consentID = try #require(PushPlaintextVectorCorpus.notificationID(in: consent))
        let retractionBytes = try PushPlaintextVectorCorpus.bytes("card-retraction.jcs")
        let opened = try harness.open(harness.seal(retractionBytes))
        for plaintext in [try PushPlaintextVectorCorpus.bytes("card-retraction.json"), opened] {
            let route = SilentPushRoute(plaintext: plaintext)
            #expect(route == .retraction(.elicitation("el_secret")))
            guard case let .retraction(retraction) = route else { return }
            let scope = try #require(PushPlaintextVectorCorpus.notificationID(in: plaintext))
            let notifications = [
                DeliveredNotification(id: identifier, askID: nil, elicitationID: id, verifiedComputerID: harness.computerID),
                DeliveredNotification(id: consentID, askID: nil, elicitationID: "el_consent", verifiedComputerID: harness.computerID),
                DeliveredNotification(id: id, askID: nil, elicitationID: id, verifiedComputerID: harness.computerID),
                DeliveredNotification(id: "ask-with-same-id", askID: "el_secret", verifiedComputerID: harness.computerID),
            ]
            #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: notifications,
                computerID: harness.computerID, notificationID: scope) == [identifier])
        }
    }

    @Test @MainActor func aToolAccessElicitationWithoutCardKindKeepsItsOldBanner() async throws {
        let plaintext = try harness.plaintext([
            "elicitationId": "acc_4", "kind": "elicitation",
            "agentId": "agent-grace", "agentName": "Grace",
            "subject": "Not a card without cardKind",
        ])
        let delivered = try await deliver(userInfo: [
            PushPayloadKeys.sealedBlob: harness.seal(plaintext).base64EncodedString(),
            "cardKind": "secret_use", "subject": "Unsealed subject",
        ])
        #expect(delivered.title == "Grace")
        #expect(delivered.body == "needs you")
        #expect(delivered.subtitle == "sender subtitle")
        #expect(delivered.threadIdentifier == "agent-grace")
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .elicitation("acc_4"))
    }

    @Test @MainActor func cardApprovalLinesKeepTheirAgentInLightPreviews() async throws {
        for (kind, heading) in [("secret_use", "Approve secret use"), ("flow_install", "Approve an automation install")] {
            var fields = try #require(JSONSerialization.jsonObject(
                with: PushPlaintextVectorCorpus.bytes("card-consent-delivery.jcs")) as? [String: Any])
            fields["cardKind"] = kind
            // Keep the card and notification ids paired, but give each preview a fresh stamp.
            fields[PushPayloadKeys.eventAtMs] = nil
            let delivered = try await deliverPayload(fields)
            #expect(delivered.title == "Grace")
            #expect(delivered.body == "\(heading)\nGrace in project CortexKit")
            #expect(delivered.threadIdentifier == "agent-grace")
            try drawLightPreviewIfRequested(delivered, name: "\(kind)-light.png")
        }
    }

    /// Optional notification-like previews use the delivered text, not a
    /// second implementation of its wording. They are not system banners.
    @MainActor
    private func drawLightPreviewIfRequested(_ delivered: UNNotificationContent, name: String) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"] else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let banner = HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.bubble.fill")
                .font(.system(size: 28)).foregroundStyle(.indigo)
                .frame(width: 42, height: 42).background(.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(delivered.title).font(.headline)
                    Spacer()
                    Text("now").font(.caption).foregroundStyle(.secondary)
                }
                Text(delivered.body).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16).frame(width: 374, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 22))
        .padding(8).frame(width: 390, height: 140).background(Color(white: 0.92))
        .environment(\.colorScheme, .light)
        let controller = UIHostingController(rootView: banner)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 140)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try #require(image.pngData())
        #expect(png.count > 1000)
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(name))
    }

    /// An ask whose agent prefrontal couldn't name keeps the sender's title and
    /// thread. Its question still shows: the sample carries one.
    @Test @MainActor func theUnresolvedVectorKeepsTheDeliveredTitleAndThread() async throws {
        let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("ask-delivery-unresolved.jcs"))
        #expect(delivered.title == "Alfonso")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.body == "Should the operator approve the launch?")
        #expect(delivered.subtitle == "sender subtitle")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_unresolved")
        #expect(delivered.userInfo[PushPayloadKeys.elicitationID] == nil)
    }

    @Test @MainActor func aLegacyPayloadKeepsTheDeliveredTitleAndThread() async throws {
        let delivered = try await deliverPayload(["askId": "ask_legacy"])
        #expect(delivered.title == "Alfonso")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_legacy")
        // A payload from a computer that predates machine IDs carries no
        // machine ID.
        #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
    }

    @Test @MainActor func aSealedAgentNameIsCleanedBeforeDisplay() async throws {
        let delivered = try await deliverPayload([
            "askId": "ask_clean", "agentName": " \t\u{202E}Ada\n\r\u{0000}\u{001B} Love\u{0085}\u{2028}\u{2029}\u{2066}lace\u{2069}  ",
        ])
        #expect(delivered.title == "Ada Lovelace")
        #expect(delivered.body == "needs you")
        #expect(delivered.subtitle == "sender subtitle")
    }

    @Test @MainActor func aSealedAgentNameIsCappedAt64WholeCharacters() async throws {
        let expected = String(repeating: "e\u{301}", count: 63) + "👩‍👩‍👧‍👦"
        let delivered = try await deliverPayload([
            "askId": "ask_long", "agentName": expected + "X",
        ])
        #expect(delivered.title == expected)
        #expect(delivered.title.count == 64)
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_long")
    }

    /// One of the prefrontal service's form deliveries, as the exact plaintext its
    /// sender seals: `push.json` in the samples copied from the prefrontal
    /// repository's `ask-form-v1.3` tag.
    private func formDelivery(_ key: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-form-v1/push.json")
        let samples = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sample = try #require(samples[key] as? [String: Any])
        return Data(try #require(sample["wire"] as? String).utf8)
    }

    @Test @MainActor func aFormDeliveryNamesTheFormAndItsQuestions() async throws {
        let delivered = try await deliverPlaintext(formDelivery("delivery"))
        #expect(delivered.body == "Plan the release · 6 questions")
        #expect(delivered.title == "Alfonso")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_form_v1_kinds")
    }

    @Test @MainActor func aLaterFormRoundReadsAsNewQuestions() async throws {
        let delivered = try await deliverPlaintext(formDelivery("round_delivery"))
        #expect(delivered.body == "Schedule the launch · 2 new questions")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_form_v1_two_round")
    }

    /// Prefrontal cuts a long title to 150 characters, ending in an ellipsis, before
    /// sealing it, and the phone shows that title whole.
    @Test @MainActor func aLongFormTitleIsShownAsCoreCutIt() async throws {
        let wire = try formDelivery("long_title_delivery")
        let plaintext = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let title = try #require(plaintext["title"] as? String)
        #expect(title.count == PushFormSummary.titleLimit)
        let delivered = try await deliverPlaintext(wire)
        #expect(delivered.body == title + " · 1 question")
    }

    /// A form whose title cleans to nothing, a form with no questions, an ask
    /// that isn't a form, and a retraction that names a form all keep the
    /// sender's body.
    @Test @MainActor func anUnusableFormDeliveryKeepsTheSendersBody() async throws {
        for title: Any in [" \n\t\u{2028} ", "", 42] {
            let delivered = try await deliverPayload([
                "askId": "ask_form", "answerKind": "form", "title": title, "questionCount": 2,
            ])
            #expect(delivered.body == "needs you")
        }
        let noQuestions = try await deliverPayload([
            "askId": "ask_empty", "answerKind": "form", "title": "Plan", "questionCount": 0,
        ])
        #expect(noQuestions.body == "needs you")
        let notAForm = try await deliverPayload([
            "askId": "ask_plain", "answerKind": "free_form", "title": "Plan", "questionCount": 2,
        ])
        #expect(notAForm.body == "needs you")
        let retraction = try await deliverPayload([
            "askId": "ask_gone", "kind": "retraction", "answerKind": "form", "title": "Plan", "questionCount": 2,
        ])
        #expect(retraction.body == "needs you")
    }

    @Test func aFormSummaryCountsItsQuestionsInWords() {
        #expect(PushFormSummary(title: "Plan", questionCount: 1, round: 1).body == "Plan · 1 question")
        #expect(PushFormSummary(title: "Plan", questionCount: 1, round: 3).body == "Plan · 1 new question")
        #expect(PushFormSummary(title: "Plan", questionCount: 4, round: 2).body == "Plan · 4 new questions")
        #expect(PushFormSummary(title: " Plan\n the\u{0000} launch ", questionCount: 2, round: 1).body
                == "Plan the launch · 2 questions")
        let long = String(repeating: "a", count: PushFormSummary.titleLimit + 1)
        #expect(PushFormSummary(title: long, questionCount: 2, round: 1).body
                == String(repeating: "a", count: PushFormSummary.titleLimit) + " · 2 questions")
    }

    /// A single-question ask's delivery shows its question under the agent's
    /// name: prefrontal's sample, as its sender seals it.
    @Test @MainActor func aSingleQuestionAskShowsItsQuestion() async throws {
        let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("ask-delivery-question.jcs"))
        #expect(delivered.body == "Should the operator approve the launch?")
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_with_question")
    }

    /// Prefrontal cuts a long question to 150 characters, ending in an ellipsis,
    /// before sealing it, and the phone shows that question whole. The
    /// sample has an emoji just before the cut.
    @Test @MainActor func aLongQuestionIsShownAsCoreCutIt() async throws {
        let wire = try PushPlaintextVectorCorpus.bytes("ask-delivery-question-cut.jcs")
        let fields = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let question = try #require(fields[PushPayloadKeys.question] as? String)
        #expect(question.count == PushPayloadReader.questionLimit)
        #expect(question.hasSuffix("🧠…"))
        let delivered = try await deliverPlaintext(wire)
        #expect(delivered.body == question)
    }

    /// A delivery that carries no question keeps the sender's body: prefrontal
    /// leaves the question out when it is blank, and when adding it would
    /// push the payload past its size cap.
    @Test @MainActor func aDeliveryWithoutAQuestionKeepsTheSendersBody() async throws {
        for name in ["ask-delivery-no-question", "ask-delivery-question-over-budget", "ask-delivery"] {
            let delivered = try await deliverPlaintext(PushPlaintextVectorCorpus.bytes("\(name).jcs"))
            #expect(delivered.body == "needs you", "\(name)")
        }
    }

    /// Only a delivery's question is shown (a payload with no kind is a
    /// delivery), cleaned for one line and cut to 150 characters. Any other
    /// kind that carries one, and a question that cleans to nothing or isn't
    /// text, keep the sender's body. A form shows its title, never a question.
    @Test @MainActor func onlyADeliverysQuestionIsShownCleanedAndCut() async throws {
        let cleaned = try await deliverPayload([
            "askId": "ask_q", "kind": "delivery", "question": " Ship\n it\u{0000} now? ",
        ])
        #expect(cleaned.body == "Ship it now?")
        let noKind = try await deliverPayload(["askId": "ask_q", "question": "Ship it?"])
        #expect(noKind.body == "Ship it?")
        let long = String(repeating: "q", count: PushPayloadReader.questionLimit + 1)
        let cut = try await deliverPayload(["askId": "ask_q", "kind": "delivery", "question": long])
        #expect(cut.body == String(repeating: "q", count: PushPayloadReader.questionLimit))
        for kind in ["thread_update", "ask_resolved", "retraction", "something_new"] {
            let delivered = try await deliverPayload(["askId": "ask_q", "kind": kind, "question": "Ship it?"])
            #expect(delivered.body == "needs you", "\(kind)")
        }
        for question: Any in [" \n\t\u{2028} ", "", 42] {
            let delivered = try await deliverPayload(["askId": "ask_q", "kind": "delivery", "question": question])
            #expect(delivered.body == "needs you", "\(question)")
        }
        let form = try await deliverPayload([
            "askId": "ask_form", "answerKind": "form", "title": "Plan", "questionCount": 2, "question": "Ship it?",
        ])
        #expect(form.body == "Plan · 2 questions")
        // Neither of these forms gives a summary, and neither falls back to
        // its question: one has a title that cleans to nothing, the other no
        // questions to count.
        let untitledForm = try await deliverPayload([
            "askId": "ask_form", "answerKind": "form", "title": "", "questionCount": 2, "question": "Ship it?",
        ])
        #expect(untitledForm.body == "needs you")
        let emptyForm = try await deliverPayload([
            "askId": "ask_form", "answerKind": "form", "title": "Plan", "questionCount": 0, "question": "Ship it?",
        ])
        #expect(emptyForm.body == "needs you")
    }

    @Test @MainActor func anUnusableAgentNameKeepsTheFallbackButStillGroupsTheAgent() async throws {
        for name: Any in [" \n\t\u{0000}\u{2028} ", "", 42] {
            let delivered = try await deliverPayload([
                "askId": "ask_blank", "agentName": name, "agentId": "agent-ada",
            ])
            #expect(delivered.title == "Alfonso")
            #expect(delivered.threadIdentifier == "agent-ada")
            #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_blank")
        }
    }

    @Test @MainActor func agentThreadIdentifiersAreBoundedInUTF8Bytes() async throws {
        let boundary = String(repeating: "é", count: 32)
        let accepted = try await deliverPayload([
            "askId": "ask_group", "agentId": boundary,
        ])
        #expect(accepted.threadIdentifier == boundary)
        #expect(accepted.title == "Alfonso")

        for id: Any in [boundary + "é", "", 42] {
            let refused = try await deliverPayload([
                "askId": "ask_group", "agentId": id, "agentName": "Ada",
            ])
            #expect(refused.threadIdentifier == "sender-thread")
            #expect(refused.title == "Ada")
        }
    }

    @Test @MainActor func attributionWithoutAnUnambiguousSubjectCannotChangeTheAlert() async throws {
        for ids in [[:], ["askId": "ask_both", "elicitationId": "el_both"], ["askId": ""]] {
            var payload: [String: Any] = ids
            payload["agentName"] = "Ada"
            payload["agentId"] = "agent-ada"
            let delivered = try await deliverPayload(payload)
            #expect(delivered.title == "Alfonso")
            #expect(delivered.threadIdentifier == "sender-thread")
            #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
            #expect(delivered.userInfo[PushPayloadKeys.elicitationID] == nil)
            #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.noAskID)
        }
    }

    /// Real retractions are silent and go to PushAppDelegate. A wrongly wrapped
    /// alert is reachable by calling the extension, and must not gain attribution.
    @Test @MainActor func aRetractionWrappedInAnAlertDoesNotUseAgentAttribution() async throws {
        for (idKey, id) in [("askId", "ask_withdrawn"), ("elicitationId", "el_withdrawn")] {
            let delivered = try await deliverPayload([
                idKey: id, "kind": "retraction", "agentName": "Ada", "agentId": "agent-ada",
            ])
            #expect(delivered.title == "Alfonso")
            #expect(delivered.threadIdentifier == "sender-thread")
            #expect(delivered.body == "needs you")
            #expect(delivered.subtitle == "sender subtitle")
            #expect(delivered.userInfo[idKey] as? String == id)
        }
    }

    private func rotationStore() -> PushSealingKey {
        PushSealingKey(
            service: "io.cortexkit.alfonso.tests.extension-rotation.\(UUID().uuidString)",
            account: "hpke-recipient-x25519",
            accessGroup: nil)
    }

    private func purge(_ store: PushSealingKey) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: store.serviceForTesting,
            kSecUseDataProtectionKeychain as String: true,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// A sealed payload is opened and its ask id carried to the app.
    ///
    /// The whole point of the extension: without the id in `userInfo`, a tap has
    /// nothing to route on and opens the app to wherever it was.
    @Test @MainActor func aSealedPayloadYieldsItsAskID() async throws {
        let delivered = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: try sealedBlob(askID: "ask_behaviour_1")])

        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_behaviour_1")
    }

    /// During rotation the first key is wrong for a candidate-key payload, so
    /// success requires a second attempt with a newly constructed HPKE recipient.
    /// Both paths also preserve every visible field from the sender.
    @Test @MainActor func payloadsForEitherRotationSlotOpenWithoutChangingTheAlert() async throws {
        let store = rotationStore()
        defer { purge(store) }
        let oldKey = try store.privateKey()
        let rotation = try store.beginRotation()
        let keys = try store.privateKeys()
        #expect(keys.count == 2)
        #expect(keys.first?.rawRepresentation == oldKey.rawRepresentation)
        #expect(keys.last?.rawRepresentation == rotation.newPrivateKey.rawRepresentation)
        let service = harness.service(keys: { try store.privateKeys() })

        // Candidate first: the extension must reject the committed slot, create
        // another recipient, and succeed with the second slot.
        let candidateDelivery = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: try sealedBlob(
                askID: "ask_candidate", recipient: rotation.newPrivateKey.publicKey)],
            title: "SERVER CANDIDATE",
            service: service, identifier: "ask_candidate")
        #expect(candidateDelivery.userInfo[PushPayloadKeys.askID] as? String == "ask_candidate")
        #expect(candidateDelivery.title == "SERVER CANDIDATE")
        #expect(candidateDelivery.body == "needs you")

        let committedDelivery = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: try sealedBlob(
                askID: "ask_committed", recipient: oldKey.publicKey)],
            title: "SERVER COMMITTED",
            service: service, identifier: "ask_committed")
        #expect(committedDelivery.userInfo[PushPayloadKeys.askID] as? String == "ask_committed")
        #expect(committedDelivery.title == "SERVER COMMITTED")
        #expect(committedDelivery.body == "needs you")
    }

    /// Well-formed base64 that is not a valid sealed payload.
    ///
    /// Distinct from unparseable text, and the distinction is load-bearing: text
    /// that is not base64 fails at the PARSE guard, while this reaches the
    /// opener and fails at DECRYPT. They are different branches, and a test that
    /// only supplies unparseable text leaves the decrypt branch unexercised
    /// while appearing to cover failure.
    private var undecryptableBlob: String {
        Data([SealedPushPayload.authenticatedModeVersion]).base64EncodedString()
    }

    /// Returns a v2 envelope produced by the sender's conformance fixture.
    ///
    /// A producer-generated one proves a diagnostic is decided from its actual
    /// header rather than from test-invented bytes.
    private func authenticatedProducerBlob() throws -> String {
        let corpus: PushVectorCorpus.Corpus
        switch try PushVectorCorpus.load() {
        case .absent:
            return try #require(
                nil,
                "producer corpus missing at \(PushVectorCorpus.url.path)")
        case let .valid(value):
            corpus = value
        }

        let vector = try #require(
            corpus.cases.first { $0.name == "ep-valid-auth-mode" },
            "producer corpus is missing its authenticated-mode opening case")
        let blob = try Data(validatingHex: vector.envelopeHex)
        #expect(vector.openAs == .authenticated,
                "the producer fixture is no longer an authenticated-mode envelope")
        #expect(blob.first == SealedPushPayload.authenticatedModeVersion,
                "the producer fixture no longer carries the authenticated version byte")
        return blob.base64EncodedString()
    }

    /// The producer's v2 envelope with its version byte changed to one no
    /// build knows, standing in for a format newer than this extension.
    private func unknownVersionBlob() throws -> String {
        var blob = try #require(Data(base64Encoded: try authenticatedProducerBlob()))
        // One more than the newest version this build opens.
        blob[blob.startIndex] = 0x04
        return blob.base64EncodedString()
    }

    /// A payload that cannot be PARSED still delivers a notification.
    ///
    /// Losing it entirely is worse than showing an uninformative one: iOS
    /// displays nothing at all if the handler is never called, so a question
    /// would vanish rather than merely arrive unexplained.
    @Test @MainActor func anUnparseablePayloadStillDelivers() async throws {
        let delivered = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: "not base64 at all"])

        #expect(delivered.title == "Alfonso")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
    }

    /// A payload that parses but cannot be DECRYPTED still delivers.
    ///
    /// The branch a locked phone and a corrupt blob both land on, and the one
    /// the on-device diagnostic depends on.
    @Test @MainActor func anUndecryptablePayloadStillDelivers() async throws {
        let delivered = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: undecryptableBlob])

        #expect(delivered.title == "Alfonso")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.body == "needs you")
        #expect(delivered.subtitle == "sender subtitle")
        #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
    }

    /// An envelope this extension cannot open is diagnosed before decryption.
    @Test @MainActor func anUnsupportedPayloadVersionIsDiagnosedBeforeDecryption() async throws {
        let delivered = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: try unknownVersionBlob()])
        let stage = delivered.userInfo[PushPayloadKeys.extensionStage] as? String

        #expect(stage == PushExtensionStage.unsupportedVersion)
        #expect(stage != PushExtensionStage.decryptFailed)
        #expect(delivered.title == "Alfonso")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.body == "needs you")
    }

    /// A payload sealed to a DIFFERENT device delivers without an ask id.
    ///
    /// Indistinguishable from corruption by design — but it must not open, since
    /// opening would mean the recipient key is not doing its job.
    @Test @MainActor func aPayloadForAnotherDeviceDoesNotOpen() async throws {
        let stranger = Curve25519.KeyAgreement.PrivateKey()
        let blob = try sealedBlob(askID: "ask_x", recipient: stranger.publicKey)

        let delivered = try await deliver(userInfo: [PushPayloadKeys.sealedBlob: blob])

        #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.decryptFailed)
    }

    /// A notification carrying no sealed payload is delivered untouched.
    ///
    /// Not every notification is a sealed ask, and one that is not must pass
    /// through rather than being treated as a failure.
    @Test @MainActor func anUnsealedNotificationPassesThrough() async throws {
        let delivered = try await deliver(userInfo: ["unrelated": "value"])

        #expect(delivered.title == "Alfonso")
        #expect(delivered.threadIdentifier == "sender-thread")
        #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
    }

    /// On decrypt failure the title, subtitle and body stay exactly as sent.
    ///
    /// A sender-placed marker can then tell apart an extension that ran and
    /// failed from one that never ran, without being overwritten on failure.
    ///
    /// This uses the decrypt-failure branch because that is the one a locked
    /// phone or a blob for another device reaches. A payload that fails to parse
    /// takes an earlier branch and would leave decrypt failure untested.
    @Test @MainActor func theExtensionLeavesDisplayFieldsAloneWhenItCannotDecrypt() async throws {
        let delivered = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: undecryptableBlob],
            title: "MARKER")

        #expect(delivered.title == "MARKER", """
            the extension overwrote the title on its decrypt-failure path, which \
            destroys the only signal that separates "ran and could not decrypt" \
            from "never ran" on a device
            """)
        #expect(delivered.body == "needs you")
        #expect(delivered.subtitle == "sender subtitle")
    }

    /// Every path records that the extension ran.
    ///
    /// The marker is what separates "ran and could not decrypt" from "never
    /// invoked" — two states that deliver identical content and have completely
    /// different causes. Asserted across opening and refusal paths, because a
    /// marker written on only some of them is worse than none: it would report
    /// "never invoked" for whichever failure forgot it, with false precision.
    @Test @MainActor func everyPathRecordsWhereTheExtensionStopped() async throws {
        // Each case names the fault it stands for, because that is what the
        // marker is read for: not "something failed" but which part failed.
        let cases: [(String, [AnyHashable: Any], String)] = [
            ("opened",
             [PushPayloadKeys.sealedBlob: try sealedBlob(askID: "ask_ran")],
             PushExtensionStage.opened),
            ("nothing sealed into the notification",
             ["unrelated": "value"],
             PushExtensionStage.noSealedBlob),
            ("payload present but unreadable",
             [PushPayloadKeys.sealedBlob: "not base64 at all"],
             PushExtensionStage.noSealedBlob),
            ("keys disagree",
             [PushPayloadKeys.sealedBlob: undecryptableBlob],
             PushExtensionStage.decryptFailed),
            ("authenticated envelope from a computer with no stored sender keys",
             [PushPayloadKeys.sealedBlob: try authenticatedProducerBlob()],
             PushExtensionStage.unknownSenderKey),
            ("envelope version this extension cannot open",
             [PushPayloadKeys.sealedBlob: try unknownVersionBlob()],
             PushExtensionStage.unsupportedVersion),
            ("decrypted, but carried no ask id",
             [PushPayloadKeys.sealedBlob: try sealedBlob(payload: ["unrelated": "value"])],
             PushExtensionStage.noAskID),
        ]

        for (name, userInfo, expected) in cases {
            let delivered = try await deliver(userInfo: userInfo)
            let stage = delivered.userInfo[PushPayloadKeys.extensionStage] as? String
            #expect(stage == expected,
                    "\(name): expected stage \(expected), got \(stage ?? "none")")
        }
    }

    /// Two notifications in a row both open.
    ///
    /// An HPKE context advances a sequence number per use, so a cached opener
    /// would open the first and fail every one after it — a defect that cannot
    /// appear until the second notification, which is exactly when nobody is
    /// watching.
    @Test @MainActor func aSecondNotificationAlsoOpens() async throws {
        let first = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: try sealedBlob(askID: "ask_first")])
        let second = try await deliver(
            userInfo: [PushPayloadKeys.sealedBlob: try sealedBlob(askID: "ask_second")])

        #expect(first.userInfo[PushPayloadKeys.askID] as? String == "ask_first")
        #expect(second.userInfo[PushPayloadKeys.askID] as? String == "ask_second")
    }
}

/// Older senders carry no sealed attribution. Even after successful decryption,
/// their alert text must survive unchanged rather than being replaced with an
/// empty title or a guessed agent name.
@MainActor
struct AlertAttributionTests {
    private let harness = AuthenticatedPushHarness()
    /// Delivers through the extension, capturing the result in a box.
    ///
    /// The system's handler type is not Sendable, so the delivered content cannot
    /// cross a continuation; everything here runs on the main actor, so a box
    /// touched from one place is the safe bridge.
    private func deliver(
        userInfo: [AnyHashable: Any], title: String, body: String
    ) throws -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = userInfo
        let request = UNNotificationRequest(
            identifier: "ask_attrib1", content: content, trigger: nil)

        let box = Box()
        harness.service().didReceive(request) { box.content = $0 }
        return try #require(box.content, "the extension never delivered a notification")
    }

    @MainActor
    private final class Box {
        var content: UNNotificationContent?
    }

    /// A successfully decrypted notification without attribution keeps the alert.
    @Test func adecryptedNotificationKeepsTheServerAlert() throws {
        let blob = try harness.seal(harness.plaintext(["askId": "ask_attrib1"])).base64EncodedString()
        let delivered = try deliver(
            userInfo: [PushPayloadKeys.sealedBlob: blob],
            title: "Harbor: Alfonso #47401", body: "needs you")

        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_attrib1",
                "the fixture did not decrypt, so this proves nothing about the alert")
        #expect(delivered.title == "Harbor: Alfonso #47401", """
            the extension rewrote the alert title without a usable sealed agent name; \
            older senders must keep their delivered title
            """)
        #expect(delivered.body == "needs you", "the extension rewrote the alert body")
    }

}
