import AvatarKit
import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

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
    static let size = CGSize(width: 390, height: 844)
    static let styles: [(String, UIUserInterfaceStyle)] = [("light", .light), ("dark", .dark)]

    // MARK: The fleet

    struct Fleet {
        let creatures: [String: UIImage]
        func target(_ name: String, detail: String) -> MentionTarget {
            .agent(name, detail: detail, creature: creatures[name])
        }
        var source: MentionSuggestionSource {
            let targets = [("ALF", "studio"), ("ALFONSO", "home-server"), ("SUBC", "studio"), ("OCCI", "laptop"), ("MC", "laptop")]
                .map { target($0.0, detail: $0.1) }
            return { MentionSuggestions.fleet(targets, prefix: $0) }
        }
    }

    /// Real creatures: two wild ones from the avatar package's fixtures and
    /// three classic ones from the genomes the room renders use.
    static func fleet() async throws -> Fleet {
        let renderer = AvatarRenderer()
        var creatures: [String: UIImage] = [:]
        let wild = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/avatarkit-wild-v1")
        for (name, file) in [("ALFONSO", "wild-port-0007.hex"), ("SUBC", "wild-port-0005.hex")] {
            let genome = try String(contentsOf: wild.appendingPathComponent(file), encoding: .utf8)
            let avatar = ResolvedAgentAvatar(
                agentId: name, fingerprint: "mention-render-\(name)",
                genome: genome.trimmingCharacters(in: .whitespacesAndNewlines), type: wildAvatarType, version: 1)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await renderer.prepare([request])
            creatures[name] = try #require(renderer.image(request))
        }
        for (name, seed) in [("ALF", "9874ac90a64ce488cbf0ac1a21a3ce95"),
                             ("OCCI", "abcdef01234567899876543210fedcba"),
                             ("MC", "123456789abcdef00fedcba987654321")] {
            let avatar = ResolvedAgentAvatar(
                agentId: name, fingerprint: "mention-render-\(name)",
                genome: String(repeating: seed, count: 64), type: classicAvatarType, version: 2)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await renderer.prepare([request])
            creatures[name] = try #require(renderer.image(request))
        }
        return Fleet(creatures: creatures)
    }

    // MARK: Chat

    private struct Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

    /// A chat of `messages`, oldest first, as (role, text), on a computer that
    /// `other` answers everything else for.
    static func chat(_ messages: [(String, String)], other: any ManagementClient) -> ChatListHost {
        ChatListHost(chat: ChatListComputer(messages.enumerated().map { index, message in
            message.0 == "user" ? .person(message.1, message: index + 1) : .passage(message.1, message: index + 1)
        } + [.chat(isWorking: false)]), other: other)
    }

    @Test func rendersTheChatBar() async throws {
        let fleet = try await Self.fleet()
        let messages = [
            ("user", "Can you finish the review notes before lunch?"),
            ("assistant", "Done. The notes are in the review, grouped by file, with the two blocking ones first."),
            ("user", "Thanks. Next, the migration plan for the settings screen."),
            ("assistant", "I'll start with the screens that read settings directly, then move the stored values in one step."),
        ]
        for (appearance, style) in Self.styles {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("mention-render-\(UUID().uuidString)", isDirectory: true)
            let session = "ses_mention_render_\(appearance)"
            ChatCompositionCache.shared.removeComposition(for: session)
            let controller = AlfonChatViewController(
                agentLabel: "ALFONSO", session: session, sender: Sender(),
                client: Self.chat(messages, other: try CommandHost(previews: [])),
                harness: "opencode2", levelWiring: .fixture(), computerName: "studio",
                store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
                copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
                isForeground: { true }, sessionRoute: .occipital)
            controller.mentionSource = fleet.source
            let window = try Self.window(style: style)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer {
                controller.invalidateSessionRoute()
                window.isHidden = true
                window.rootViewController = nil
                ChatCompositionCache.shared.removeComposition(for: session)
            }
            let field = try #require(Self.descendants(controller.view).compactMap { $0 as? ComposerTextField }.first)
            try #require(await ChatScreenSupport.eventually { controller.drawnRows.count >= messages.count })
            try await Task.sleep(for: .milliseconds(300))
            controller.textViewDidBeginEditing(field)
            field.insertText("Can you check with @AL")
            controller.textViewDidChange(field)
            #expect(controller.mentionNamesForTesting == ["ALF", "ALFONSO"])
            try await export(window, "chat-list-\(appearance)")
            controller.pickMentionForTesting("ALF")
            field.insertText("whether the notes are ready, and ask @su")
            controller.textViewDidChange(field)
            controller.pickMentionForTesting("SUBC")
            field.insertText("too")
            controller.textViewDidChange(field)
            #expect(MentionDraft.chips(in: field.textStorage).map(\.name) == ["ALF", "SUBC"])
            try await export(window, "chat-chip-\(appearance)")
        }
    }

    // MARK: Rooms

    static func roomReply() throws -> Data {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/rooms-operator-v1/lifecycle/read.json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        var reply = try #require(sample["reply"] as? [String: Any])
        var snapshot = try #require(reply["snapshot"] as? [String: Any])
        var room = try #require(snapshot["room"] as? [String: Any])
        room["title"] = "Release"
        room["roomId"] = "rm_mentions"
        // A channel, where a post that names someone offers the Urgent switch.
        room["mode"] = "channel"
        snapshot["room"] = room
        let members: [(String, String, String, String)] = [
            ("Robin", "ck-operator", "operator", "human"),
            ("ALF", "opencode", "ses_alf", "member"),
            ("SUBC", "opencode", "ses_subc", "member"),
        ]
        snapshot["members"] = members.map { name, harness, session, role in
            ["ackCursor": 0, "createdAt": 1_800_000_003_000, "displayName": name,
             "identity": ["harness": harness, "sessionId": session], "lastRoute": NSNull(), "role": role,
             "roomId": "rm_mentions", "rsvp": "accepted", "servedSeq": 0, "signalWatermark": 0,
             "updatedAt": 1_800_000_003_000] as [String: Any]
        }
        snapshot["enteredMembers"] = members.map { ["harness": $0.1, "sessionId": $0.2] }
        reply["snapshot"] = snapshot
        reply["events"] = [[
            "actionable": true, "author": ["harness": "opencode", "kind": "member", "sessionId": "ses_subc"],
            "body": ["text": "The migration plan is up. I left the stored values for last."], "createdAt": 1_800_000_004_000,
            "kind": "post", "roomId": "rm_mentions", "seq": 1,
        ] as [String: Any]]
        reply["servedSeq"] = 1
        return try JSONSerialization.data(withJSONObject: reply)
    }

    private struct RoomClient: ManagementClient {
        let reply: Data
        func call(method: String, params: [String: any Sendable]) async throws -> Data { reply }
    }

    struct RoomRender {
        let window: UIWindow
        let controller: RoomScreenController
        let field: ComposerTextField
    }

    /// The room screen on a channel whose members are the reader, ALF and
    /// SUBC, with ALFONSO, OCCI and MC elsewhere in the fleet.
    static func openRoom(fleet: Fleet, style: UIUserInterfaceStyle) async throws -> RoomRender {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent_alf", name: "ALF", harness: "opencode", session: "ses_alf", creature: fleet.creatures["ALF"]),
            .init(agentID: "agent_subc", name: "SUBC", harness: "opencode", session: "ses_subc", creature: fleet.creatures["SUBC"]),
            .init(agentID: "agent_alfonso", name: "ALFONSO", harness: "opencode", session: "ses_alfonso", creature: fleet.creatures["ALFONSO"]),
            .init(agentID: "agent_occi", name: "OCCI", harness: "opencode", session: "ses_occi", creature: fleet.creatures["OCCI"]),
            .init(agentID: "agent_mc", name: "MC", harness: "opencode", session: "ses_mc", creature: fleet.creatures["MC"]),
        ])
        let model = RoomsViewModel(clients: [RoomClient(reply: try roomReply())], computerKeys: ["render-computer"],
                                   creatures: directory)
        let window = try window(style: style)
        window.traitOverrides.preferredContentSizeCategory = .large
        let screen = RoomScreenController(model: model, roomId: "rm_mentions")
        let host = UINavigationController(rootViewController: screen)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        for _ in 0..<150 {
            if model.snapshot != nil,
               let field = descendants(screen.view).compactMap({ $0 as? ComposerTextField }).first,
               !(field.superview?.isHidden ?? true), ancestorsVisible(field) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(500))
        let field = try #require(descendants(screen.view).compactMap { $0 as? ComposerTextField }.first)
        return RoomRender(window: window, controller: screen, field: field)
    }

    @Test func rendersTheRoomBar() async throws {
        let fleet = try await Self.fleet()
        for (appearance, style) in Self.styles {
            let room = try await Self.openRoom(fleet: fleet, style: style)
            defer { room.window.isHidden = true; room.window.rootViewController = nil }
            room.controller.textViewDidBeginEditing(room.field)
            room.field.insertText("@")
            room.controller.textViewDidChange(room.field)
            #expect(room.controller.mentionHandlesForTesting == ["ALF", "SUBC", "all", "ALFONSO", "MC", "OCCI"])
            try await export(room.window, "room-list-\(appearance)")
            room.controller.pickMentionForTesting("ALF")
            room.field.insertText("can you check the plan with ")
            room.controller.textViewDidChange(room.field)
            room.field.insertText("@su")
            room.controller.textViewDidChange(room.field)
            room.controller.pickMentionForTesting("SUBC")
            #expect(MentionDraft.chips(in: room.field.textStorage).map(\.name) == ["ALF", "SUBC"])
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
        let window = try Self.window(style: style)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        let box = try #require(Self.descendants(host.view).compactMap { $0 as? MentionTextView }
            .first { $0.accessibilityIdentifier == identifier })
        if box.delegate is MentionTextBoxView { try #require(box.becomeFirstResponder()) }
        box.delegate?.textViewDidBeginEditing?(box)
        box.insertText(before + "@" + letters)
        box.delegate?.textViewDidChange?(box)
        try await Task.sleep(for: .milliseconds(400))
        let list = try #require(Self.descendants(host.view).compactMap { $0 as? MentionSuggestionListView }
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
        let fleet = try await Self.fleet()
        let ask = try OwnAnswerVectors.open("single")
        for (appearance, style) in Self.styles {
            let model = AskListViewModel(client: FormTestClient(record: try JSONEncoder().encode(ask), replies: []))
            model.syncFormDraft(with: ask)
            model.setFormValue(.own(""), question: "pick", requestID: ask.requestID)
            let detail = AskDetailView(model: model, ask: ask, mentionSource: fleet.source)
            let page = AskScreenFixture(detail)
                .background(Color(uiColor: PaperPalette.paper).ignoresSafeArea())
            try await renderBox(
                page, box: "ask-form-answer", letters: "AL", pick: "ALF", before: "Ship it once ",
                after: "has run the checks",
                names: ("ask-answer-list-\(appearance)", "ask-answer-chip-\(appearance)"), style: style)
        }
    }

    @Test func rendersTheReviewNoteBox() async throws {
        let fleet = try await Self.fleet()
        for (appearance, style) in Self.styles {
            let composer = ReviewNoteComposer(
                model: try await MentionInputTests.reviewModel(), draft: ReviewNoteDraft(kind: .comment), close: {}, mentionSource: fleet.source)
            try await renderBox(
                composer, box: "review-note-field", letters: "S", pick: "SUBC", before: "Could ",
                after: "check this passage against the plan?",
                names: ("review-note-list-\(appearance)", "review-note-chip-\(appearance)"), style: style)
        }
    }

    // MARK: Drawing

    static func window(style: UIUserInterfaceStyle) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        return window
    }

    static func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    static func controllers(from controller: UIViewController) -> [UIViewController] {
        [controller] + controller.children.flatMap(controllers)
    }

    static func ancestorsVisible(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let next = current {
            if next.isHidden { return false }
            current = next.superview
        }
        return true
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
        #expect(image.size == Self.size)
        let data = try #require(image.pngData())
        #expect(data.count > 20_000, "\(name) drew too little")
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try data.write(to: Self.folder.appendingPathComponent(name + ".png"))
    }
}
