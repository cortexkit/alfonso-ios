import AvatarKit
import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Renders of mentions while typing, light and dark, at 390 by 844 points
/// and three pixels to the point: the names offered after "@" and a picked
/// chip in the chat's bar, the room's bar (with the Urgent switch the chip
/// brings), an ask's own-answer box and a review note. The real screens
/// and inputs are driven as typing drives them. The images go to
/// /private/tmp/mention-renders for review; the folder is outside the
/// repository on purpose.
@MainActor
@Suite("Mention renders", .serialized)
struct MentionRenderTests {
    static let folder = URL(fileURLWithPath: "/private/tmp/mention-renders", isDirectory: true)

    // MARK: Chat

    private struct Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

@Test func rendersTheChatBar() async throws {
        let fleet = try await MentionRenderTestsHelpers.fleet()
        let messages = [
            ("user", "Can you finish the review notes before lunch?"),
            ("assistant", "Done. The notes are in the review, grouped by file, with the two blocking ones first."),
            ("user", "Thanks. Next, the migration plan for the settings screen."),
            ("assistant", "I'll start with the screens that read settings directly, then move the stored values in one step."),
        ]
        for (appearance, style) in MentionRenderTestsHelpers.styles {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("mention-render-\(UUID().uuidString)", isDirectory: true)
            let session = "ses_mention_render_\(appearance)"
            ChatCompositionCache.shared.removeComposition(for: session)
            let controller = AlfonChatViewController(
                agentLabel: "ALFONSO", session: session, sender: Sender(),
                client: MentionRenderTestsHelpers.chat(messages, other: try CommandHost(previews: [])),
                harness: "opencode2", levelWiring: .fixture(), computerName: "studio",
                store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
                copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
                isForeground: { true }, sessionRoute: .occipital)
            controller.mentionSource = fleet.source
            let window = try MentionRenderTestsHelpers.window(style: style)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer {
                controller.invalidateSessionRoute()
                window.isHidden = true
                window.rootViewController = nil
                ChatCompositionCache.shared.removeComposition(for: session)
            }
            let field = try #require(MentionRenderTestsHelpers.descendants(controller.view).compactMap { $0 as? ComposerTextField }.first)
            try #require(await ChatScreenSupport.eventually { controller.drawnRows.count >= messages.count })
            try await Task.sleep(for: .milliseconds(300))
            controller.textViewDidBeginEditing(field)
            field.insertText("Can you check with @AL")
            controller.textViewDidChange(field)
            #expect(controller.mentionNamesForTesting == ["ALE", "ALFONSO"])
            try await export(window, "chat-list-\(appearance)")
            controller.pickMentionForTesting("ALE")
            field.insertText("whether the notes are ready, and ask @su")
            controller.textViewDidChange(field)
            controller.pickMentionForTesting("SUKI")
            field.insertText("too")
            controller.textViewDidChange(field)
            #expect(MentionDraft.chips(in: field.textStorage).map(\.name) == ["ALE", "SUKI"])
            try await export(window, "chat-chip-\(appearance)")
        }
    }

@Test func rendersTheRoomBar() async throws {
        let fleet = try await MentionRenderTestsHelpers.fleet()
        for (appearance, style) in MentionRenderTestsHelpers.styles {
            let room = try await MentionRenderTestsHelpers.openRoom(fleet: fleet, style: style)
            defer { room.window.isHidden = true; room.window.rootViewController = nil }
            room.controller.textViewDidBeginEditing(room.field)
            room.field.insertText("@")
            room.controller.textViewDidChange(room.field)
            #expect(room.controller.mentionHandlesForTesting == ["ALE", "SUKI", "all", "ALFONSO", "MO", "OPAL"])
            try await export(room.window, "room-list-\(appearance)")
            room.controller.pickMentionForTesting("ALE")
            room.field.insertText("can you check the plan with ")
            room.controller.textViewDidChange(room.field)
            room.field.insertText("@su")
            room.controller.textViewDidChange(room.field)
            room.controller.pickMentionForTesting("SUKI")
            #expect(MentionDraft.chips(in: room.field.textStorage).map(\.name) == ["ALE", "SUKI"])
            #expect(room.controller.showsUrgencyForTesting, "a post naming members offered no Urgent switch")
            try await export(room.window, "room-chip-urgent-\(appearance)")
        }
    }

    // MARK: Ask and review

    /// Types "@" and `letters` into the mention box `identifier`, exports
    /// the list, picks `name`, types `after`, and exports the chip.
    private func renderBox<V: View>(
        _ view: V, box identifier: String, letters: String, pick name: String, before: String, after: String,
         names: (list: String, chip: String), style: UIUserInterfaceStyle
    ) async throws {
        let host = UIHostingController(rootView: view
            .environment(\.dynamicTypeSize, .large))
        try await renderBox(host, box: identifier, letters: letters, pick: name, before: before, after: after,
                            names: names, style: style)
    }

private func renderBox(
        _ host: UIViewController, box identifier: String, letters: String, pick name: String, before: String, after: String,
        names: (list: String, chip: String), style: UIUserInterfaceStyle
    ) async throws {
        let window = try MentionRenderTestsHelpers.window(style: style)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        let box = try #require(MentionRenderTestsHelpers.descendants(host.view).compactMap { $0 as? MentionTextView }
            .first { $0.accessibilityIdentifier == identifier })
        if box.delegate is MentionTextBoxView { try #require(box.becomeFirstResponder()) }
        box.delegate?.textViewDidBeginEditing?(box)
        box.insertText(before + "@" + letters)
        box.delegate?.textViewDidChange?(box)
        try await Task.sleep(for: .milliseconds(400))
        let list = try #require(MentionRenderTestsHelpers.descendants(host.view).compactMap { $0 as? MentionSuggestionListView }
            .first { !$0.items.isEmpty }, "no names offered in \(identifier)")
        try await export(window, names.list)
        list.pickForTesting(name)
        box.insertText(after)
        box.delegate?.textViewDidChange?(box)
        try await Task.sleep(for: .milliseconds(400))
        #expect(MentionDraft.chips(in: box.textStorage).map(\.name) == [name])
        try await export(window, names.chip)
    }

@Test func rendersTheAskAnswerBox() async throws {
        let fleet = try await MentionRenderTestsHelpers.fleet()
        let ask = try OwnAnswerVectors.open("single")
        for (appearance, style) in MentionRenderTestsHelpers.styles {
            let model = AskListViewModel(client: FormTestClient(record: try JSONEncoder().encode(ask), replies: []))
            model.syncFormDraft(with: ask)
            model.setFormValue(.own(""), question: "pick", requestID: ask.requestID)
            let detail = AskDetailView(model: model, ask: ask, mentionSource: fleet.source)
            let page = AskScreenFixture(detail)
                .background(Color(uiColor: PaperPalette.paper).ignoresSafeArea())
            try await renderBox(
                page, box: "ask-form-answer", letters: "AL", pick: "ALE", before: "Ship it once ",
                after: "has run the checks",
                names: ("ask-answer-list-\(appearance)", "ask-answer-chip-\(appearance)"), style: style)
        }
    }

@Test func rendersTheReviewNoteBox() async throws {
        let fleet = try await MentionRenderTestsHelpers.fleet()
        for (appearance, style) in MentionRenderTestsHelpers.styles {
            let composer = ReviewNoteComposer(
                model: try await MentionInputTestsHelpers.reviewModel(), draft: ReviewNoteDraft(kind: .comment), close: {}, mentionSource: fleet.source)
            try await renderBox(
                composer, box: "review-note-field", letters: "S", pick: "SUKI", before: "Could ",
                after: "check this passage against the plan?",
                names: ("review-note-list-\(appearance)", "review-note-chip-\(appearance)"), style: style)
        }
    }

    static func controllers(from controller: UIViewController) -> [UIViewController] {
        [controller] + controller.children.flatMap(controllers)
    }

private func export(_ window: UIWindow, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(300))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(image.size == MentionRenderTestsHelpers.size)
        let data = try #require(image.pngData())
        #expect(data.count > 20_000, "\(name) drew too little")
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try data.write(to: Self.folder.appendingPathComponent(name + ".png"))
    }
}
