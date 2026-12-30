import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Why a Fonso takes no messages after a restore, or after another computer took the place of its own: at the end of its chat, or in
/// the middle of the page when it has none.
@MainActor
struct ChatTakesNoMessagesTests {
    private static func status(_ reason: String, state: String = "waiting") throws -> AgentChatStartStatus {
        try JSONDecoder().decode(AgentChatStartStatus.self, from: JSONSerialization.data(withJSONObject: [
            "state": state, "code": reason, "text": "The computer's own sentence.",
            "causes": [["code": "fonso_admission_wait", "group": "other", "values": ["reason": reason]]],
        ]))
    }

    @Test(arguments: [
        ("computer_replaced", "Another computer took over. Messages are answered there now.", "Computers"),
        ("residence_pending", "After a copy or restore, CortexKit still needs to check where this Fonso works.", nil),
        ("replacement_summary_pending", "The original computer is back in use. CortexKit is checking which work was interrupted.", nil),
        ("folder_not_approved", "The project folder still needs approval after the restore.", "Folder approvals"),
        ("restored_chat_pending", "CortexKit is checking the restored chat with the program that runs it.", nil),
        ("restored_chat_missing", "This Fonso can’t answer because its chat is missing after the restore.", nil),
    ])
    func eachReasonHasItsSentenceAndItsWay(_ reason: String, _ title: String, _ button: String?) throws {
        let words = ChatStartWords(try Self.status(reason), on: .init(name: "Studio", key: "studio-key"))
        #expect(words.title == title && words.way?.title == button)
        #expect(!words.text.isEmpty && words.text != "The computer's own sentence.")
    }

    /// Without the computer's key there's no page to open. Of a reason that is newer than this app only its state is said.
    @Test func whatTheAppDoesntKnowHasNoButton() throws {
        #expect(ChatStartWords(try Self.status("folder_not_approved")).way == nil)
        let later = ChatStartWords(try Self.status("a_later_reason"), on: .init(name: "Studio", key: "studio-key"))
        #expect(later.title == "Can't take messages yet" && later.text.isEmpty && later.way == nil)
        #expect(ChatStartWords(try Self.status("a_later_reason", state: "failed")).title == "Can't take messages")
    }

    /// The same code from a first start is another thing: that chat never began.
    @Test func aFirstStartKeepsItsOwnTitle() throws {
        let status = try JSONDecoder().decode(AgentChatStartStatus.self, from: Data("""
            {"state":"waiting","code":"folder_not_approved","text":"The project folder isn't approved.","causes":[{"code":"a_later_cause"}]}
            """.utf8))
        let words = ChatStartWords(status, on: .init(name: "Studio", key: "studio-key"))
        #expect(status.admissionReason == nil && words.way == nil)
        #expect(words.title == "Its chat is starting" && words.text == "The project folder isn't approved.")
    }

    /// The card stands below the chat's last message, opens its place, and goes when the Fonso takes messages again.
    /// With `MOCK_RENDER_DIR` set, the pages are saved as pictures.
    @Test func aChatWithMessagesSaysItBelowTheLastOne() async throws {
        let computer = ChatListComputer([
            .person("Which path do we recommend?", message: 1), .passage("The upper path. It stays dry at every tide.", message: 2),
            .person("Have you marked it on the map?", message: 3), .passage("Yes. The map is in the handout folder.", message: 4),
            .chat(isWorking: false),
        ])
        let screen = try ChatScreenSupport.makeScreen(client: Studio(base: computer))
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        var opened: [TroublePlace] = []
        chat.openPlace = { opened.append($0) }
        try #require(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: chat.view).contains("Yes. The map is in the handout folder.") })

        let approval = "The project folder still needs approval after the restore."
        for (reason, title) in [("folder_not_approved", approval),
                                ("restored_chat_missing", "This Fonso can’t answer because its chat is missing after the restore."),
                                ("computer_replaced", "Another computer took over. Messages are answered there now.")] {
            chat.setChatStartStatus(try Self.status(reason))
            try #require(await ChatScreenSupport.eventually { Self.section(in: chat).map(ChatScreenSupport.words)?.contains(title) == true })
            let section = try #require(Self.section(in: chat))
            #expect(section.convert(section.bounds, to: chat.view).maxY <= chat.view.bounds.maxY)
            #expect(chat.emptyStateView.isHidden)
            try save(screen.window, as: reason)
        }
        try #require(Self.button("Computers", in: chat)).sendActions(for: .touchUpInside)
        chat.setChatStartStatus(try Self.status("folder_not_approved"))
        try #require(await ChatScreenSupport.eventually { Self.button("Folder approvals", in: chat) != nil })
        try #require(Self.button("Folder approvals", in: chat)).sendActions(for: .touchUpInside)
        #expect(opened == [.computers, .folderApprovals(computerKey: "studio-key")])

        chat.setChatStartStatus(nil)
        #expect(await ChatScreenSupport.eventually { Self.section(in: chat) == nil })
    }

    /// Nothing beside the card says that the chat is empty, and the first message comes above it.
    @Test func anEmptyChatHasTheCardToo() async throws {
        let computer = ChatListComputer()
        let screen = try ChatScreenSupport.makeScreen(client: Studio(base: computer))
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        try #require(await ChatScreenSupport.eventually { ChatScreenSupport.words(in: chat.emptyStateView).contains("No messages yet") })
        chat.setChatStartStatus(try Self.status("folder_not_approved"))
        try #require(await ChatScreenSupport.eventually { Self.section(in: chat) != nil && chat.emptyStateView.isHidden })
        screen.window.layoutIfNeeded()
        try save(screen.window, as: "empty")

        computer.put(.person("The first message", message: 1))
        try #require(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: chat.view).contains("The first message") })
        screen.window.layoutIfNeeded()
        let message = try #require(chat.collectionView.visibleCells.first), card = try #require(Self.section(in: chat))
        #expect(card.convert(card.bounds, to: chat.view).minY >= message.convert(message.bounds, to: chat.view).maxY - 1)
    }

    /// A Fonso whose chat is missing has no field to write in either.
    @Test func aFonsoWithoutAChatSaysItInTheMiddleOfThePage() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let pane = EmptyChatPane(levelWiring: .fixture(level: nil))
        var opened: [TroublePlace] = []
        pane.openPlace = { opened.append($0) }
        try await AppearanceProbe.withWindow(in: scene, make: { pane }) { window, _ in
            pane.content = .start(ChatStartWords(try Self.status("folder_not_approved"), on: .init(name: "Studio", key: "studio-key")))
            window.layoutIfNeeded()
            #expect(ChatScreenSupport.words(in: pane.view) == ["The project folder still needs approval after the restore.",
                "Approve the project folder or choose its current location.", "Folder approvals"])
            try #require(Self.button("Folder approvals", in: pane)).sendActions(for: .touchUpInside)
            #expect(opened == [.folderApprovals(computerKey: "studio-key")])
            try save(window, as: "no-chat-folder")

            pane.content = .start(ChatStartWords(try Self.status("restored_chat_missing", state: "failed")))
            window.layoutIfNeeded()
            #expect(ChatScreenSupport.words(in: pane.view).first == "This Fonso can’t answer because its chat is missing after the restore.")
            #expect(Self.button("Folder approvals", in: pane) == nil)
            try save(window, as: "no-chat-missing")
        }
    }

    private static func descendants(_ view: UIView) -> [UIView] {
        view.isHidden ? [] : [view] + view.subviews.flatMap(descendants)
    }

    private static func section(in chat: UIViewController) -> ChatApprovalSectionView? {
        descendants(chat.view).compactMap { $0 as? ChatApprovalSectionView }.first
    }

    private static func button(_ title: String, in chat: UIViewController) -> UIButton? {
        descendants(chat.view).compactMap { $0 as? UIButton }.first { ($0.accessibilityLabel ?? $0.configuration?.title) == title }
    }

    private func save(_ window: UIWindow, as name: String) throws {
        guard let folder = try TestRenders.folder("no-messages") else { return }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            try #require(picture.pngData()).write(to: folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png"))
        }
        window.overrideUserInterfaceStyle = .light
    }

    /// A chat's computer with a key, which the way to its folders needs.
    private struct Studio: ManagementClient {
        let base: ChatListComputer
        var computerID: String? { "studio-key" }

        func call(method: String, params: [String: any Sendable]) async throws -> Data { try await base.call(method: method, params: params) }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            try await base.watch(method: method, params: params)
        }
    }
}
