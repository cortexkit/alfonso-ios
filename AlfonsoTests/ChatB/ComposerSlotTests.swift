import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ComposerSlotTests {
    @Test(arguments: [
        // canSend, stoppable -> slot
        (true, false, ComposerSlot.send),
        (true, true, .send),
        (false, true, .holdToStop),
        (false, false, .none),
    ])
    func theSlotFollowsItsRule(_ canSend: Bool, _ stoppable: Bool, _ expected: ComposerSlot) {
        #expect(ComposerSlot.rule(canSend: canSend, runStoppable: stoppable) == expected)
    }

    /// The chat screen stays plain UIKit.
    @Test func theChatScreenStaysUIKit() throws {
        #expect(try !AlfonChatSource.read().contains("UIHostingController"))
    }
}

@MainActor
@Suite(.serialized)
struct ComposerSlotChatTests {
    private actor Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

    /// Tapping into an empty field brings no control to the send button's
    /// place, and no room for one, even on a chat with a known Fonso whose
    /// computer offers a call's key. The arrow comes with the first words.
    @Test func aFocusedEmptyFieldShowsNoControl() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("composer-slot-tests-\(UUID().uuidString)", isDirectory: true)
        let session = "ses_composer_slot_\(UUID().uuidString)"
        let host = MentionRenderTestsHelpers.chat([("user", "Open the project")], other: try CommandHost(previews: []))
        let controller = AlfonChatViewController(
            agentLabel: "ALFONSO", session: session, sender: Sender(), client: host,
            harness: "opencode2", levelWiring: .fixture(), computerName: "studio",
            store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
            isForeground: { true }, sessionRoute: .occipital)
        controller.linkScope.reviewTarget = ReviewTarget(agentID: "example-agent", agentName: "ALFONSO")
        controller.computerOffersCallToken = true
        controller.voiceWordList = VoiceWordList(version: "v1", terms: [], privacy: .remoteAllowed, biasRemote: false)
        let window = try MentionRenderTestsHelpers.window(style: .light)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.invalidateSessionRoute()
            window.isHidden = true
            window.rootViewController = nil
            ChatCompositionCache.shared.removeComposition(for: session)
        }
        controller.view.layoutIfNeeded()
        let bar = controller.composerContainer
        let field = controller.composerField
        let button = try #require(MentionRenderTestsHelpers.descendants(bar).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "message-composer-send" })
        try #require(await realtimeEventually { field.isEditable && controller.isReadyForSubmitTesting })

        field.becomeFirstResponder()
        controller.textViewDidBeginEditing(field)
        controller.view.layoutIfNeeded()
        try #require(field.isFirstResponder && controller.composerBarIsWide)
        #expect(controller.composerSlot == .none)
        #expect(button.isHidden)
        let trailing = bar.bounds.maxX - field.convert(field.bounds, to: bar).maxX
        let expected = ComposerMetrics.textTrailing(editing: true, stacked: false, hasSendControl: false)
        #expect(abs(trailing - expected) < 0.5, "the field ends \(trailing) before the bar's edge, not \(expected)")

        field.text = "Open the project"
        controller.textViewDidChange(field)
        #expect(controller.composerSlot == .send)
        #expect(!button.isHidden && button.accessibilityLabel == "Send message")
    }
}
