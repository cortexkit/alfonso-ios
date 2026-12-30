import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Editing and deleting a message that waits while the Fonso works, against
/// the answers Chat Views recorded (`phone-chat-take-back-v2`).
@MainActor
struct WaitingMessageTests {
    private typealias Support = ChatScreenSupport
    private let file = MessageAttachment(mime: "application/pdf", filename: "note.pdf", data: Data("original PDF bytes".utf8))
    private let preview = Data([13, 27, 42])

    private nonisolated static func sample(_ name: String) throws -> [String: Any] {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-chat-take-back-v2")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name + ".json"))) as? [String: Any])
    }

    /// What the app gets to read of a recorded reply.
    private nonisolated static func reply(_ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: #require(sample(name)["result"]))
    }

    private static func menuTitles(_ chat: AlfonChatViewController, _ id: String) -> [String] {
        guard let row = chat.drawnRows.last(where: { $0.sentRecord?.id == id }),
              let menu = chat.collectionController.messageMenu(for: row) else { return [] }
        return menu.children.compactMap { $0 as? UIMenu }.flatMap(\.children).map(\.title)
    }


    private func chat(_ computer: ChatListComputer, words: String = "Read this", size: CGSize = CGSize(width: 390, height: 844)) async throws
    -> (Support.Screen, SendingRig) {
        let rig = SendingRig()
        let address = SendingRules.Address(computer: "studio", harness: ConversationHarness.chat, session: "ses_1")
        rig.fonsos["mila"] = .at(chat: address)
        rig.studio.chat = computer
        rig.studio.comes()
        let files = await MessageAttachment.toStore([file])
        let look = try JSONEncoder().encode(SentLook(attachments: [.init(file, thumbnail: preview)]))
        // The list has this message. Import the original request in doubt so that the list, not a second upload, settles it.
        let sent = SendingRules.Brought(id: "c-1", firstID: nil, to: .fonso(fonso: "mila", mode: .steer), text: words,
            files: files.map(\.rules), written: TurnedClock.begin,
            was: .mayHaveLeft(door: .chat(address), firstAt: TurnedClock.begin, given: [.path("note.pdf")]))
        try #require(await rig.driver.takeIn(sent, from: .init(files: files.map(\.new), about: look)) == .done(id: "c-1"))
        let chat = AlfonChatViewController(agentLabel: "Sable", session: "ses_1", fonso: "mila", client: rig.studio,
            harness: ConversationHarness.chat, levelWiring: .fixture(), store: .scratch(), outbox: rig.driver,
            compositions: ChatCompositionCache(savedDrafts: rig.drafts), copies: .scratch, pacesWords: false)
        let window = try Support.mountChat(chat)
        window.frame.size = size
        try #require(await Support.eventually { chat.waitingEntries.count == 2 && chat.drawnRows.contains { $0.sentRecord?.id == "c-1" } })
        #expect(chat.collectionView?.contextMenuInteraction != nil, "holding a message opens nothing")
        return (.init(window: window, controller: chat), rig)
    }

    private static func computer(givesBack: Bool = true) -> ChatListComputer {
        ChatListComputer([
            .say("On it.", message: 1),
            .waiting("Read this", id: "c-1", sentAtMs: 10), .waiting("From the computer", id: "c-2", sentAtMs: 11),
            .chat(isWorking: true, givesBack ? ["sender": ["takeBack": true]] : [:]),
        ])
    }

    @Test(arguments: [true, false])
    func theMenuOffersWhatTheComputerCanDo(givesBack: Bool) async throws {
        let (screen, _) = try await chat(Self.computer(givesBack: givesBack))
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually {
            Self.menuTitles(screen.controller, "c-1") == (givesBack ? ["Copy", "Quote", "Edit", "Delete"] : ["Copy", "Quote"])
        })
        #expect(Self.menuTitles(screen.controller, "c-2") == (givesBack ? ["Copy", "Quote", "Delete"] : ["Copy", "Quote"]))
    }

    @Test func editPutsTheMessageBackBeforeNewerWords() async throws {
        let computer = Self.computer()
        let reply = try Self.reply("02-gone")
        computer.answer(.sessionChatTakeBack) { [weak computer] _ in
            computer?.withdraw("c-1")
            return reply
        }
        let (screen, rig) = try await chat(computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        chat.composerField.text = "And one more thing"
        chat.textViewDidChange(chat.composerField)
        chat.composerField.selectedRange = NSRange(location: 3, length: 0)
        try #require(await Support.eventually { Self.menuTitles(chat, "c-1").contains("Edit") })
        let answer = String(decoding: reply, as: UTF8.self)
        rig.studio.answers("session.chat_take_back", .body(answer))
        await chat.own.carryOut(.edit, on: "c-1")
        computer.withdraw("c-1")
        #expect(await Support.eventually { chat.draft == "Read this\n\nAnd one more thing" })
        #expect(chat.composerField.selectedRange == NSRange(location: "Read this\n\n".utf16.count + 3, length: 0))
        #expect(await Support.eventually { chat.stagedAttachments.map(\.provisionalFilename) == ["note.pdf"] })
        #expect(await Support.eventually { chat.sentMessages.isEmpty && chat.waitingEntries.keys.sorted() == ["c-2"] })
        #expect(!chat.drawnRows.contains { $0.sentRecord?.id == "c-1" })
        #expect(rig.driver.message("c-1") == nil)
    }

    /// The computer of the old chat could send it again as a whole. In the new one the person takes it back, with its file.
    @Test func theNewChatGivesTheUndeliveredMessageBackWithItsFile() async throws {
        let rig = SendingRig()
        let old = SendingRules.Address(computer: "studio", harness: ConversationHarness.chat, session: "ses_1")
        let new = SendingRules.Address(computer: "laptop", harness: ConversationHarness.chat, session: "ses_2")
        rig.fonsos["mila"] = .at(chat: old)
        let files = await MessageAttachment.toStore([file])
        let look = try JSONEncoder().encode(SentLook(attachments: [.init(file, thumbnail: preview)]))
        let id = OutboxDriver.newID()
        let sent = SendingRules.Brought(id: id, firstID: nil, to: .fonso(fonso: "mila", mode: .steer), text: "Read this",
            files: files.map(\.rules), written: TurnedClock.begin,
            was: .stopped(why: .unknown, code: "runner_unavailable", since: TurnedClock.begin, again: .newID(notBefore: nil), left: .chat(old)))
        try #require(await rig.driver.takeIn(sent, from: .init(files: files.map(\.new), about: look)) == .done(id: id))
        await rig.endAndOpenAgain()
        rig.fonsos["mila"] = .at(chat: new)
        rig.driver.tell(.fonso(id: "mila", place: .at(chat: new)))
        rig.laptop.chat = ChatListComputer([.waiting("Read this", id: id, state: "refused", ["reason": "runner_unavailable"]), .chat(isWorking: false)])
        let screen = try Support.makeScreen(client: rig.laptop, session: new.session, fonso: "mila", outbox: rig.driver)
        let unrelated = try Support.makeScreen(client: rig.laptop, session: new.session, fonso: "birch", outbox: rig.driver)
        defer { screen.window.isHidden = true; unrelated.window.isHidden = true }
        let chat = screen.controller
        try #require(await Support.eventually {
            chat.drawnRows.contains { $0.sentRecord?.id == id && $0.sentRecord?.attachments.first?.thumbnail == preview }
                && chat.own.buttons(of: id).map(\.command).contains(.edit)
        })
        #expect(unrelated.controller.sentMessages.allSatisfy { $0.id != id })
        guard case let .value(held) = await rig.store.attachments(ofMessage: id) else { Issue.record("Couldn't read the file"); return }
        #expect(held.found.compactMap(\.preparedAttachment).map(\.data) == [file.data])
        #expect(!chat.own.buttons(of: id).contains { $0.command == .sendAgain })
    }

    /// Holding the message has to lift it. Its words can be selected again
    /// once it's a part of the chat.
    @Test func onlyAMessageInTheChatLetsItsWordsBeSelected() async throws {
        let computer = Self.computer()
        let (screen, _) = try await chat(computer)
        defer { screen.window.isHidden = true }
        func bubble(_ text: String) -> UserMessageBubbleView? {
            AskDiagramTestsHelpers.descendants(UserMessageBubbleView.self, in: screen.controller.view).first { $0.text == text }
        }
        #expect(await Support.eventually { bubble("Read this")?.isTextSelectable == false })
        computer.store("c-1", message: 2)
        #expect(await Support.eventually { bubble("Read this")?.isTextSelectable == true })
    }

    /// Holds a chat with two waiting messages on the simulator's screen, for a
    /// picture of its menu taken from outside (`WAITING_PICTURE` names the file
    /// that says it's ready).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WAITING_PICTURE"] != nil))
    func aChatForThePicture() async throws {
        let ready = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["WAITING_PICTURE"]))
        let computer = ChatListComputer([
            .person("Is the handout ready?", message: 1),
            .passage("Nearly. The map is in, and I moved the opening hours to the first page.", message: 2),
            .person("Good. Print a test page, please.", message: 3),
            .passage("I'm checking the page size first.", message: 4, final: false),
            .waiting("Use the trail map from yesterday's walk.", id: "c-1", sentAtMs: 10),
            .waiting("Include the notes from the northern ridge.", id: "c-2", sentAtMs: 11),
            .chat(isWorking: true, ["sender": ["takeBack": true]]),
        ])
        computer.answer(.sessionChatTakeBack) { [weak computer] _ in
            computer?.withdraw("c-1")
            return Data(#"{"gone":["c-1"],"stays":{}}"#.utf8)
        }
        let bounds = UIScreen.main.bounds
        let (screen, rig) = try await chat(computer, words: "Use the trail map from yesterday's walk.", size: bounds.size)
        rig.studio.answers("session.chat_take_back", .body(#"{"gone":["c-1"],"stays":{}}"#))
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        try #require(await Support.eventually { Self.menuTitles(chat, "c-1").contains("Edit") })
        let bubble = try #require(AskDiagramTestsHelpers.descendants(UserMessageBubbleView.self, in: chat.view)
            .first { $0.text.hasPrefix("Use the trail map") }).capsule
        let place = bubble.convert(CGPoint(x: bubble.bounds.midX, y: bubble.bounds.midY), to: nil)
        try Data("\(Int(place.x)) \(Int(place.y))".utf8).write(to: ready)
        #expect(await Support.eventually(seconds: 60) { !FileManager.default.fileExists(atPath: ready.path) })
    }

}
