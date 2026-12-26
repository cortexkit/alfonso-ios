#if DEBUG
import UIKit

/// Reached through the existing transcript fixture launch route, without a test
/// runner or overlaid row views. Simulator captures show the real chat and keyboard.
@MainActor
enum InlineQuoteRenderFixture {
    private actor Client: ManagementClient {
        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try JSONSerialization.data(withJSONObject: ["messages": [
                ["ordinal": 1, "role": "user", "text": "How should we approach the next step?"],
                ["ordinal": 2, "role": "assistant", "replyMethod": "text", "text": "Start with a small, reversible step.\n\n> Keep the original goal in view.\n\nCompare the result before widening the change."]
            ], "emptyReason": "empty"])
        }
    }

    private actor Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome { .delivered }
    }

    static func makeController() -> UINavigationController {
        let controller = AlfonChatViewController(
            agentLabel: "Alfonso", session: "inline-quote-render-\(UUID().uuidString)",
            sender: Sender(), client: Client(), harness: ConversationHarness.chat, levelWiring: .fixture(level: nil),
            isForeground: { false })
        controller.title = "Alfonso"
        let navigation = UINavigationController(rootViewController: controller)
        let dark = ProcessInfo.processInfo.environment["ALFONSO_QUOTE_APPEARANCE"] == "dark"
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        navigation.navigationBar.tintColor = AgentPagePalette.UIColors.ink
        Task { @MainActor [weak controller] in
            guard let controller else { return }
            for _ in 0..<200 {
                if controller.isReadyForSubmitTesting, controller.view.window != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard controller.isReadyForSubmitTesting, let field = Self.field(in: controller.view) else { return }
            field.keyboardAppearance = dark ? .dark : .light
            let count = Int(ProcessInfo.processInfo.environment["ALFONSO_INLINE_QUOTE_FIXTURE"] ?? "1") ?? 1
            let quotes = ["Start with a small, reversible step.", "Keep the original goal in view.", "Compare the result before widening the change."]
            let comments = ["Which step should we try first?", "I would keep the scope narrow here.", "Let's compare both outcomes before choosing."]
            for index in 0..<min(max(count, 1), quotes.count) {
                controller.appendQuote(quotes[index])
                field.insertText(comments[index] + (count == 3 ? "\n\nI would like to discuss the trade-offs in detail before we continue." : ""))
            }
            controller.view.window?.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(900))
            if let ready = ProcessInfo.processInfo.environment["ALFONSO_QUOTE_READY_PATH"] {
                let keyboard = controller.view.keyboardLayoutGuide.layoutFrame.minY < controller.view.safeAreaLayoutGuide.layoutFrame.maxY - 100
                try? "ready keyboard=\(keyboard) firstResponder=\(field.isFirstResponder) scrolling=\(field.isScrollEnabled) cards=\(field.quoteAttachmentViews.count)".write(
                    toFile: ready, atomically: true, encoding: .utf8)
            }
        }
        return navigation
    }

    private static func field(in root: UIView) -> ComposerTextField? {
        if let field = root as? ComposerTextField { return field }
        return root.subviews.lazy.compactMap { field(in: $0) }.first
    }
}

/// An offline chat for inspecting the notice, its transcript clearance and the
/// real keyboard through the transcript fixture's DEBUG launch route.
@MainActor
enum ComposerBannerRenderFixture {
    private actor Client: ManagementClient {
        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "messages": (1...29).map { ordinal in
                    ["ordinal": ordinal,
                     "role": ordinal.isMultiple(of: 3) ? "user" : "assistant",
                     "text": "Transcript row \(ordinal). Keep the last line of this reply fully visible above the message bar."] as [String: Any]
                },
                "nextBeforeOrdinal": 1,
            ])
        }
    }

    private actor Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome { .delivered }
    }

    static func makeController() -> UINavigationController {
        let controller = AlfonChatViewController(
            agentLabel: "Alfonso", session: "composer-banner-render-\(UUID().uuidString)",
            sender: Sender(), client: Client(), harness: ConversationHarness.chat, levelWiring: .fixture(level: nil),
            isForeground: { false })
        controller.title = "Alfonso"
        let navigation = UINavigationController(rootViewController: controller)
        let environment = ProcessInfo.processInfo.environment
        let dark = environment["ALFONSO_BANNER_DARK"] == "1"
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        Task { @MainActor [weak controller] in
            guard let controller else { return }
            let readyURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("composer-banner-ready.txt")
            for _ in 0..<200 {
                if controller.isReadyForSubmitTesting, controller.view.window != nil,
                   controller.collectionView.numberOfItems(inSection: 0) > 0 { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard controller.isReadyForSubmitTesting, controller.view.window != nil,
                  controller.collectionView.numberOfItems(inSection: 0) > 0 else {
                try? "failed: transcript did not become ready in 10 seconds".write(to: readyURL, atomically: true, encoding: .utf8)
                return
            }
            let field = controller.composerField
            field.keyboardAppearance = dark ? .dark : .light
            if environment["ALFONSO_BANNER_KEYBOARD"] == "1" { field.becomeFirstResponder() }
            try? await Task.sleep(for: .seconds(1))
            controller.stopHoldHint = "Hold to stop"
            controller.updateComposerBanner()
            if environment["ALFONSO_BANNER_JUMP"] == "1" {
                controller.collectionView.sticksToBottom = false
                controller.collectionView.contentOffset.y -= 300
            }
            controller.view.window?.layoutIfNeeded()
            try? await Task.sleep(for: .seconds(1))
            let banner = controller.composerBanner
            let bannerFrame = banner.convert(banner.bounds, to: controller.view)
            let bar = controller.composerContainer
            let barFrame = bar.convert(bar.bounds, to: controller.view)
            let keyboardTop = controller.view.convert(controller.view.keyboardLayoutGuide.layoutFrame, to: nil).minY
            let keyboard = keyboardTop < (controller.view.window?.bounds.maxY ?? 0) - 100
            try? "ready keyboard=\(keyboard) bannerBottom=\(bannerFrame.maxY) barTop=\(barFrame.minY) jump=\(controller.isAwayFromNewest)".write(
                to: readyURL, atomically: true, encoding: .utf8)
        }
        return navigation
    }

}
#endif
