import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// Renders the command palette in a real chat screen, light and dark, for
/// review: the suggestions after `/`, a picked Flush context with its preview
/// and Run, an unavailable preview, Context status with its facts and table,
/// the hold under way, a run waiting for approval, the scheduled result, and
/// a press voided by a stale preview.
/// The images go to /private/tmp/command-renders.
@MainActor
@Suite("Command palette renders", .serialized)
struct CommandPaletteRenderTests {
    static let folder = URL(fileURLWithPath: "/private/tmp/command-renders", isDirectory: true)
    /// Occipital's recorded replies: the available flush preview, its
    /// scheduled run, and a run under a version no preview gave.
    static var flushAvailable: Data {
        get throws { try PhoneCommandSamples.reply("10-preview-flush-available", method: .commandsPreview) }
    }
    static var scheduled: String {
        get throws {
            String(decoding: try PhoneCommandSamples.reply("11-run-flush-scheduled", method: .commandsRun), as: UTF8.self)
        }
    }
    static var stale: String {
        get throws {
            String(decoding: try PhoneCommandSamples.reply("08-run-flush-stale", method: .commandsRun), as: UTF8.self)
        }
    }
    static let transcript = #"""
    {"acceptedModalities":["image","pdf","text"],"acceptsAttachments":true,"activity":"idle","activityAtMs":1793431700000,
     "historyVersion":2,"lastRun":{"runId":"run_1","state":"completed"},"nextBeforeOrdinal":1,
     "version":"history:2:lineage:lin_render","messages":[
     {"blockSummaries":[],"createdAtMs":1793431600000,"messageId":"msg_render_1","network":"unknown","ordinal":11,"role":"user",
      "text":"Can you finish the review notes before lunch?",
      "parts":[{"partIndex":0,"partKey":"prt_1","text":"Can you finish the review notes before lunch?","type":"text"}]},
     {"blockSummaries":[],"createdAtMs":1793431610000,"completedAtMs":1793431650000,"messageId":"msg_render_2","network":"unknown","ordinal":12,"role":"assistant",
      "text":"Done. The notes are in the review, grouped by file, with the two blocking ones first.",
      "parts":[{"partIndex":0,"partKey":"prt_2","text":"Done. The notes are in the review, grouped by file, with the two blocking ones first.","type":"text"}]},
     {"blockSummaries":[],"createdAtMs":1793431660000,"messageId":"msg_render_3","network":"unknown","ordinal":13,"role":"user",
      "text":"Thanks. Next, the migration plan for the settings screen.",
      "parts":[{"partIndex":0,"partKey":"prt_3","text":"Thanks. Next, the migration plan for the settings screen.","type":"text"}]},
     {"blockSummaries":[],"createdAtMs":1793431670000,"completedAtMs":1793431700000,"messageId":"msg_render_4","network":"unknown","ordinal":14,"role":"assistant",
      "text":"I'll start with the screens that read settings directly, then move the stored values in one step so nothing reads a half-moved setting.",
      "parts":[{"partIndex":0,"partKey":"prt_4","text":"I'll start with the screens that read settings directly, then move the stored values in one step so nothing reads a half-moved setting.","type":"text"}]}
    ]}
    """#

    private struct Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

    private struct Screen {
        let controller: AlfonChatViewController
        let window: UIWindow
        let field: ComposerTextField
        let host: CommandHost
    }

    private func open(_ host: CommandHost, style: UIUserInterfaceStyle,
                      size: CGSize = CGSize(width: 393, height: 852)) async throws -> Screen {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("command-render-\(UUID().uuidString)", isDirectory: true)
        let entries = try ChatListSample.entries(page: Data(Self.transcript.utf8)) + [.chat(isWorking: false)]
        let controller = AlfonChatViewController(
            agentLabel: "Alfonso", session: "ses_ff62ce462ffe6w3gKG1wPcHK6N", sender: Sender(),
            client: ChatListHost(chat: ChatListComputer(entries), other: host),
            harness: "opencode2", levelWiring: .fixture(), computerName: "home-mac",
            store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
            isForeground: { true }, sessionRoute: .occipital)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let field = try #require(descendants(controller.view).compactMap { $0 as? ComposerTextField }.first)
        for _ in 0..<300 where controller.commandPalette.commands.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!controller.commandPalette.commands.isEmpty, "the command list didn't load")
        #expect(await ChatScreenSupport.eventually { controller.drawnRows.count >= 4 }, "the chat didn't load")
        try await Task.sleep(for: .milliseconds(400))
        return Screen(controller: controller, window: window, field: field, host: host)
    }

    private func close(_ screen: Screen) {
        screen.controller.invalidateSessionRoute()
        screen.window.isHidden = true
        screen.window.rootViewController = nil
    }

    private func pick(_ title: String, on screen: Screen) async throws {
        let command = try #require(screen.controller.commandPalette.commands.first { $0.title == title })
        screen.controller.pickCommand(command)
        await screen.controller.commandPalette.previewLoaded()
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func aRestingComposerMountsItsAccessoriesOnlyWhenShown() async throws {
        let screen = try await open(CommandHost(previews: [try Self.flushAvailable]),
                                    style: .light)
        defer { close(screen) }
        let chat = screen.controller
        let bar = chat.composerContainer
        #expect(!descendants(chat.view).contains { $0 is CommandOverlayView })
        #expect(!descendants(chat.view).contains { $0 is CommandComposerRow || $0 is VoiceComposerStrip })
        let restingHeight = bar.bounds.height

        await measureFirstUse("voice strip") {
            bar.setVoiceStrip(.recording(elapsed: 0, cancelArmed: false))
            chat.view.layoutIfNeeded()
            #expect(descendants(bar).contains { $0 is VoiceComposerStrip })
            #expect(screen.field.alpha == 0)
            #expect(bar.bounds.height == restingHeight)
        }
        bar.setVoiceStrip(.hidden)
        chat.view.layoutIfNeeded()
        #expect(bar.bounds.height == restingHeight)

        await measureFirstUse("command suggestions") {
            screen.field.text = "/"
            chat.textViewDidChange(screen.field)
            chat.view.layoutIfNeeded()
            #expect(descendants(chat.view).contains { $0 is CommandOverlayView && !$0.isHidden })
        }
        let command = try #require(chat.commandPalette.suggestions.first)
        await measureFirstUse("command row") {
            chat.pickCommand(command)
            chat.view.layoutIfNeeded()
            #expect(descendants(bar).contains { $0 is CommandComposerRow })
        }
    }

    private func measureFirstUse(_ name: String, action: @escaping @MainActor () -> Void) async {
        await withCheckedContinuation { continuation in
            let meter = MainRunLoopWork()
            var synchronousTime: TimeInterval?
            meter.start { turn, _ in
                guard let synchronousTime else { return }
                meter.stop()
                print(String(format: "Composer first use (%@): %.3f ms synchronous, %.3f ms main turn",
                             name, synchronousTime * 1_000, turn * 1_000))
                continuation.resume()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) {
                let start = CACurrentMediaTime()
                action()
                synchronousTime = CACurrentMediaTime() - start
            }
        }
    }

    @Test func changedPreviewCancelsTheHoldAlreadyInProgress() async throws {
        let older = Data(UserCommandRunTests.flushAvailable.utf8)
        let newer = Data(UserCommandRunTests.flushAvailableAgain.utf8)
        let screen = try await open(CommandHost(previews: [older, newer]),
                                    style: .light)
        defer { close(screen) }
        try await pick("Flush context", on: screen)
        let palette = screen.controller.commandPalette
        try #require(palette.runnablePreview?.version == "flush-v1")
        let button = try #require(descendants(screen.controller.commandRow).first {
            $0.accessibilityIdentifier == "command-run"
        })
        let hold = try #require(button.gestureRecognizers?.compactMap { $0 as? ComposerStopHoldRecognizer }.first)
        hold.onPressingChanged?(true)
        func animatesHold() -> Bool { button.layer.sublayers?.contains { $0.animation(forKey: "hold") != nil } == true }
        defer { hold.onPressingChanged?(false) }
        try #require(animatesHold())

        palette.conversationChanged()
        let deadline = ContinuousClock.now + .seconds(3)
        while palette.runnablePreview?.version != "flush-v2", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(palette.runnablePreview?.version == "flush-v2")
        #expect(!animatesHold(), "a hold must not carry over to the replacement preview")
        #expect(await screen.host.runRequests.isEmpty)
    }

    @Test func rendersEveryStateInLightAndDark() async throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            // The suggestions after a slash.
            do {
                let screen = try await open(
                    CommandHost(previews: [try Self.flushAvailable]), style: style)
                defer { close(screen) }
                screen.field.text = "/"
                screen.controller.textViewDidChange(screen.field)
                try await Task.sleep(for: .milliseconds(300))
                #expect(screen.controller.commandPalette.suggestions.count == 2)
                try export(screen, "01-suggestions-\(appearance)")
            }
            // Flush context picked, its preview available, and Run.
            do {
                let screen = try await open(
                    CommandHost(previews: [try Self.flushAvailable], runs: [.hang]),
                    style: style)
                defer { close(screen) }
                try await pick("Flush context", on: screen)
                let row = try #require(descendants(screen.window).compactMap { $0 as? CommandComposerRow }.first)
                #expect(row.runTitleForTesting == "Run Flush context")
                try export(screen, "02-flush-available-\(appearance)")

                row.setHoldProgressForTesting(0.45)
                try export(screen, "05-hold-in-progress-\(appearance)")

                let run = Task { await screen.controller.commandPalette.run(held: true) }
                try await Task.sleep(for: CommandPalette.approvalNoticeDelay + .milliseconds(400))
                #expect(screen.controller.commandPalette.phase == .running(waitingForApproval: true))
                try export(screen, "06-waiting-for-approval-\(appearance)")
                run.cancel()
            }
            // An unavailable preview.
            do {
                let screen = try await open(CommandHost(previews: [
                    try PhoneCommandSamples.reply("phone-03-preview-flush", method: .commandsPreview),
                ]), style: style)
                defer { close(screen) }
                try await pick("Flush context", on: screen)
                try export(screen, "03-flush-unavailable-\(appearance)")
            }
            // Context status: facts, and the table opened.
            do {
                let screen = try await open(CommandHost(previews: [
                    try PhoneCommandSamples.reply("phone-04-preview-status", method: .commandsPreview),
                ]), style: style)
                defer { close(screen) }
                try await pick("Context status", on: screen)
                try export(screen, "04a-status-\(appearance)")
                screen.controller.commandPalette.tableExpanded = true
                try await Task.sleep(for: .milliseconds(300))
                try export(screen, "04b-status-table-\(appearance)")
            }
            // A press under a preview that went stale: nothing ran, and the
            // fresh preview waits for another press.
            do {
                let screen = try await open(CommandHost(
                    previews: [try Self.flushAvailable, try Self.flushAvailable], runs: [.reply(try Self.stale)]), style: style)
                defer { close(screen) }
                try await pick("Flush context", on: screen)
                await screen.controller.commandPalette.run(held: true)
                await screen.controller.commandPalette.previewLoaded()
                try await Task.sleep(for: .milliseconds(300))
                #expect(screen.controller.commandPalette.notice == CommandWording.outcome("preview_stale"))
                #expect(screen.controller.commandPalette.runnablePreview != nil)
                try export(screen, "08-stale-preview-\(appearance)")
            }
            // The scheduled result.
            do {
                let screen = try await open(CommandHost(
                    previews: [try Self.flushAvailable], runs: [.reply(try Self.scheduled)]),
                    style: style)
                defer { close(screen) }
                try await pick("Flush context", on: screen)
                await screen.controller.commandPalette.run(held: true)
                try await Task.sleep(for: .milliseconds(300))
                #expect(screen.controller.commandPalette.result?.sentence == "Takes effect on the Fonso's next request.")
                try export(screen, "07-scheduled-result-\(appearance)")
            }
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    @Test func rendersV14AFTStatusInLightAndDark() async throws {
        let folder = URL(fileURLWithPath: "/private/tmp/command-v14-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let samples = PhoneCommandRecording.v3
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let screen = try await open(CommandHost(
                list: samples.reply("01-list-opencode2", method: .commandsList),
                previews: [samples.reply("03-preview-aft-status-opencode2", method: .commandsPreview)]), style: style, size: CGSize(width: 393, height: 852))
            defer { close(screen) }
            try await pick("AFT status", on: screen)
            screen.controller.commandPalette.tableExpanded = true
            screen.controller.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let labels = descendants(screen.window).compactMap { $0 as? UILabel }.filter { $0.text == "Unavailable" }
            #expect(labels.count == 4)
            for label in labels {
                #expect(label.textColor.resolvedColor(with: label.traitCollection)
                        == AgentPagePalette.UIColors.ink.resolvedColor(with: label.traitCollection))
            }
            try export(screen, "aft-status-phone-\(appearance)", folder: folder)
        }
    }

    private func export(_ screen: Screen, _ name: String, folder: URL? = nil) throws {
        screen.window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: screen.window.bounds, format: format).image { _ in
            _ = screen.window.drawHierarchy(in: screen.window.bounds, afterScreenUpdates: true)
        }
        let data = try #require(image.pngData())
        try data.write(to: (folder ?? Self.folder).appendingPathComponent(name + ".png"))
    }

    /// The real AFT answer includes a fifth fact, and wrapup explains its
    /// deferred effect over several lines. Check both on the narrow phone too.
    @Test func rendersV3StatusAndWrapupInLightAndDark() async throws {
        let folder = URL(fileURLWithPath: "/private/tmp/command-v3-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let samples = PhoneCommandRecording.v3
        for (device, size) in [("phone", CGSize(width: 393, height: 852)),
                                ("narrow", CGSize(width: 320, height: 568))] {
            for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                for (name, title, filename) in [
                    ("03-preview-aft-status-opencode2", "AFT status", "aft-status"),
                    ("06-preview-wrapup-opencode2", "Summarize history", "wrapup-preview"),
                ] {
                    let screen = try await open(CommandHost(
                        list: samples.reply("01-list-opencode2", method: .commandsList),
                        previews: [samples.reply(name, method: .commandsPreview)]),
                        style: style, size: size)
                    defer { close(screen) }
                    try await pick(title, on: screen)
                    screen.controller.commandPalette.tableExpanded = true
                    screen.controller.view.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(300))
                    let labels = descendants(screen.window).compactMap { $0 as? UILabel }
                    if filename == "aft-status" {
                        #expect(labels.contains { $0.text == "Shells running" })
                        #expect(labels.contains { $0.text == "3,492" })
                        #expect(screen.controller.commandPalette.runnablePreview == nil)
                    } else {
                        #expect(labels.contains { $0.text == "1,199 messages" })
                        #expect(screen.controller.commandPalette.runnablePreview != nil)
                    }
                    try export(screen, "\(filename)-\(device)-\(appearance)", folder: folder)
                }
            }
        }
    }

    @Test func pickingSettingsFocusesTheFirstFieldAndPreviewUpdatesKeepItsCaret() async throws {
        let list = try CommandSettingsSamples.list(args: #"""
        [{"key":"pin","kind":"toggle","label":"Pin note","default":true},
         {"key":"count","kind":"number","label":"Count","default":20},
         {"key":"note","kind":"text","label":"Note","default":"Meeting notes"}]
        """#)
        let host = try CommandHost(list: list, previews: [try Self.flushAvailable])
        let screen = try await open(host, style: .light)
        defer { close(screen) }
        try #require(screen.field.becomeFirstResponder())
        try await pick("Settings", on: screen)
        let number = try settingsField("count", on: screen)
        let note = try settingsField("note", on: screen)
        #expect(number.isFirstResponder)
        #expect(number.keyboardType == .decimalPad)
        #expect(!note.isFirstResponder)
        #expect(number.text == "20")
        let noteText = try #require(note.text)
        let delegate = try #require(note.delegate)
        #expect(delegate.textField?(note, shouldChangeCharactersIn: NSRange(0..<noteText.utf16.count),
                                   replacementString: String(repeating: "📝", count: 2_000)) == true)
        #expect(delegate.textField?(note, shouldChangeCharactersIn: NSRange(0..<noteText.utf16.count),
                                   replacementString: String(repeating: "📝", count: 2_001)) == false)
        #expect(delegate.textField?(note, shouldChangeCharactersIn: NSRange(location: 0, length: 0),
                                   replacementString: "a\nb") == false)

        number.text = "0"
        number.sendActions(for: .editingChanged)
        #expect(!screen.controller.commandRow.runEnabled)
        await screen.controller.commandPalette.previewLoaded()
        #expect(try settingsField("count", on: screen) === number)
        #expect(number.isFirstResponder)
        #expect(number.text == "0")
        #expect(screen.controller.commandRow.runEnabled)
    }

    @Test func emptyPreviewReloadKeepsOnlySettingsHeight() async throws {
        let list = try CommandSettingsSamples.list(args: #"""
        [{"key":"pin","kind":"toggle","label":"Pin note","default":true},
         {"key":"note","kind":"text","label":"Note","default":"Meeting notes"}]
        """#)
        let screen = try await open(CommandHost(list: list, previews: [Self.emptyPreview]), style: .light)
        defer { close(screen) }
        try await pick("Settings", on: screen)
        let controller = screen.controller
        let field = try settingsField("note", on: screen)
        let card = try #require(descendants(controller.view).first { $0 is CommandCardView })
        controller.view.layoutIfNeeded()
        let height = card.bounds.height
        let bottomPadding = height - field.convert(field.bounds, to: card).maxY
        #expect(abs(bottomPadding - CommandOverlayMetrics.padding) < 1)
        #expect(controller.commandRow.runEnabled)

        field.text = "Updated notes"
        field.sendActions(for: .editingChanged)
        controller.view.layoutIfNeeded()
        #expect(controller.commandPalette.preview == .loading)
        #expect(!controller.commandRow.runEnabled)
        #expect(card.bounds.height == height)
        #expect(!descendants(card).compactMap { $0 as? UILabel }.contains { $0.text == "Loading the preview…" })

        await controller.commandPalette.previewLoaded()
        controller.view.layoutIfNeeded()
        #expect(controller.commandRow.runEnabled)
        #expect(card.bounds.height == height)
    }

    @Test func capturesApprovedSettingsStates() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["ALFONSO_COMMAND_SETTINGS_CAPTURE"] == "1", let folder = try TestRenders.folder("") else { return }
        let sizes = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }
        let size = try #require(sizes.first)
        let recording = PhoneCommandRecording.v3
        let list = try recording.reply("01-list-opencode2", method: .commandsList)
        let preview = try recording.reply("06-preview-wrapup-opencode2", method: .commandsPreview)

        do {
            let screen = try await open(CommandHost(list: list, previews: [preview],
                previewRefusals: [2: CommandSettingsSamples.refusal(field: "args.messages_to_keep")]), style: .light, size: size)
            defer { close(screen) }
            try await pick("Summarize history", on: screen)
            let number = try settingsField("messages_to_keep", on: screen)
            try #require(number.isFirstResponder)
            try await awaitSimulatorCapture("01-number-20", folder: folder)
            number.text = "2.5"
            number.sendActions(for: .editingChanged)
            await screen.controller.commandPalette.previewLoaded()
            try #require(!screen.controller.commandRow.runEnabled)
            try await awaitSimulatorCapture("07-refused-value", folder: folder)
        }

        do {
            let command = try CommandSettingsSamples.list(args: #"""
            [{"key":"focus","kind":"choice","label":"Focus","default":"keep","options":[{"value":"keep","label":"Keep current"},{"value":"name","label":"Naming"}]}]
            """#, title: "Set focus")
            let screen = try await open(CommandHost(list: command, previews: [Self.emptyPreview]),
                                        style: .light, size: size)
            defer { close(screen) }
            try #require(screen.field.becomeFirstResponder())
            try await pick("Set focus", on: screen)
            #expect(!screen.field.isFirstResponder)
            try await awaitSimulatorCapture("04-choice-menu", folder: folder)
        }

        do {
            let command = try CommandSettingsSamples.list(args: #"""
            [{"key":"pin","kind":"toggle","label":"Pin note","default":true},
             {"key":"note","kind":"text","label":"Note","default":"Meeting notes"}]
            """#, title: "Set chat note")
            let screen = try await open(CommandHost(list: command, previews: [Self.emptyPreview]),
                                        style: .light, size: size)
            defer { close(screen) }
            try await pick("Set chat note", on: screen)
            try #require(try settingsField("note", on: screen).isFirstResponder)
            try await awaitSimulatorCapture("05-toggle-and-text", folder: folder)
        }

        do {
            let command = try CommandSettingsSamples.list(args: #"""
            [{"key":"messages_to_keep","kind":"number","label":"Maximum messages without summarizing now","default":20}]
            """#, title: "Summarize history")
            let screen = try await open(CommandHost(list: command, previews: [preview]),
                                        style: .light, size: size)
            defer { close(screen) }
            screen.controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            try await pick("Summarize history", on: screen)
            let field = try settingsField("messages_to_keep", on: screen)
            #expect(field.frame.minX == 0, "the long label should put the field below it, at the leading edge")
            #expect(field.font?.pointSize == 14)
            try await awaitSimulatorCapture("08-largest-accessibility-text", folder: folder)
        }
    }

    private static let emptyPreview = Data(#"{"version":"example-v1","available":true}"#.utf8)

    private func settingsField(_ key: String, on screen: Screen) throws -> UITextField {
        try #require(descendants(screen.controller.view).compactMap { $0 as? UITextField }.first {
            $0.accessibilityIdentifier == "command-argument-\(key)"
        })
    }

    /// Ask the host for a whole-simulator screenshot so the system keyboard and menu appear in the picture.
    private func awaitSimulatorCapture(_ name: String, folder: URL) async throws {
        let marker = folder.appendingPathComponent("\(name).ready")
        let png = folder.appendingPathComponent("\(name).png")
        if FileManager.default.fileExists(atPath: png.path) { try FileManager.default.removeItem(at: png) }
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        let deadline = ContinuousClock.now + .seconds(30)
        while !FileManager.default.fileExists(atPath: png.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(FileManager.default.fileExists(atPath: png.path), "The simulator did not capture \(name)")
    }
}
