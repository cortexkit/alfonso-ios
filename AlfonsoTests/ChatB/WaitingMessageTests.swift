import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Editing and deleting a message that waits while the Fonso works, against
/// the answers Chat Views recorded (`phone-chat-take-back-v2`).
@MainActor
struct WaitingMessageTests: AsyncPredicateTestWaits {
    private typealias Support = ChatScreenSupport

    private nonisolated static func sample(_ name: String) throws -> [String: Any] {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-chat-take-back-v2")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name + ".json"))) as? [String: Any])
    }

    /// What the app gets to read of a recorded reply.
    private nonisolated static func reply(_ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: #require(sample(name)["result"]))
    }

    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private let file = MessageAttachment(mime: "application/pdf", filename: "note.pdf", data: Data("original PDF bytes".utf8))

    // MARK: The computer's answers

    @Test(arguments: [
        ("02-gone", "c-1", nil), ("03-asked-again", "c-1", nil), ("05-unavailable", "c-2", .unavailable),
        ("06-unsupported", "c-2", .unsupported), ("07-unknown", "c-2", .unknown), ("08-delivered", "c-2", .delivered),
    ] as [(String, String, ChatTakeBack.Stay?)])
    func eachRecordedAnswerIsRead(_ name: String, id: String, stay: ChatTakeBack.Stay?) async throws {
        let request = try #require(Self.sample(name + ".request")["params"] as? [String: Any])
        let computer = ChatListComputer([])
        let reply = try Self.reply(name)
        computer.answer(.sessionChatTakeBack) { _ in reply }
        let takeBack = ChatTakeBack(client: computer, session: "alfonso:head", harness: "broca")
        var answers: [ChatTakeBack.Stay?] = []
        takeBack.takeWaiting(id) { answers.append($0) }
        #expect(!takeBack.mayAsk(for: id) && takeBack.names.isEmpty, "it stays in sight until the computer has answered")
        try #require(await Support.eventually { !answers.isEmpty })
        #expect(answers == [stay])
        #expect(takeBack.names == (stay == nil ? [id] : []))
        #expect(takeBack.mayAsk(for: id) == (stay == nil || stay == .unavailable))
        #expect(takeBack.isAwaited(id) == (stay == .unknown))
        let call = try #require(computer.calls.last { $0.method == FedOperation.sessionChatTakeBack.rawValue })
        #expect(call.members["session"] == request["session"] as? String && call.members["harness"] == request["harness"] as? String)
        #expect(call.members["ids"] == "\(try #require(request["ids"] as? [String]))")
    }

    /// A reason of a later version, and no answer at all: only the list knows.
    @Test(arguments: [#"{"gone":[],"stays":{"a":"asleep"}}"#, #"{"gone":[]}"#, nil] as [String?])
    func whatNobodyCanSayIsUnknown(_ reply: String?) async throws {
        let computer = ChatListComputer([])
        computer.answer(.sessionChatTakeBack) { _ in
            guard let reply else { throw ManagementCallError(message: "no", code: "unsupported") }
            return Data(reply.utf8)
        }
        let takeBack = ChatTakeBack(client: computer, session: "s", harness: "broca")
        var answer: ChatTakeBack.Stay?
        takeBack.takeWaiting("a") { answer = $0 }
        #expect(await Support.eventually { answer == .unknown })
        takeBack.forgetStays(except: [])
        #expect(!takeBack.isAwaited("a"))
    }

    // MARK: The outbox

    private func acceptedOutbox(_ persistence: OutboxPersistence, record: SentMessage, store: SentMessageStore,
                                session: String) async throws -> MessageOutbox {
        let outbox = MessageOutbox(persistence: persistence)
        _ = await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: record.attachments.isEmpty ? [] : [file],
                       sender: Sender(), store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().contains { $0.message.phase == .accepted } })
        return outbox
    }

    private func recordWithFile() -> SentMessage {
        SentMessage(id: "c-1", text: "Read this", attachments: [
            SentAttachment(filename: "note.pdf", mime: "application/pdf", encodedByteCount: file.data.count, thumbnail: nil),
        ])
    }

    private func waits(_ id: String = "c-1") -> TranscriptQueuedSends {
        .init(entries: [.init(clientMessageId: id, acceptedAtMs: 0, state: "queued")])
    }

    /// The app closed after the computer gave the message back and before its
    /// words were in the message field.
    @Test func wordsWantedBackOutliveTheApp() async throws {
        let persistence = OutboxPersistence(directory: folder())
        let store = SentMessageStore(directory: folder())
        let record = recordWithFile()
        let first = try await acceptedOutbox(persistence, record: record, store: store, session: "s")
        first.reconcileAcceptedPayloads(session: "s", held: waits(), storedIDs: [])
        #expect(first.canWantBack(record))
        #expect(await first.wantBack(recordID: record.id))
        first.reconcileAcceptedPayloads(session: "s", held: .init(), storedIDs: [], asked: ["c-1"])
        #expect(first.canWantBack(record), "the list may say it's gone before the answer is here")
        first.stop()

        let second = MessageOutbox(persistence: persistence)
        defer { second.stop() }
        await second.start(persistence: persistence, makeSender: { _, _ in Sender() })
        second.reconcileAcceptedPayloads(session: "s", held: .init(truncated: true), storedIDs: [])
        #expect(second.standing(for: record.id) == nil, "a chat that isn't read whole says nothing of it")
        second.reconcileAcceptedPayloads(session: "s", held: .init(), storedIDs: [])
        let problem = try #require(second.standing(for: record.id)?.problem)
        #expect(problem.isTakenBack && problem.title == "Taken back")
        #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: second.allowsSendingAgain(recordID: record.id))
            == [.edit, .delete])
        let content = try #require(await second.takeForEditing(recordID: record.id))
        #expect(content.text == record.text && content.attachments.map(\.data) == [file.data])
    }

    /// The Fonso changed its harness, and the computer keeps the message that never arrived in the new chat. What this phone
    /// kept of it follows, so it can be sent again with its file. A message to another Fonso on another computer stays where it is.
    @Test(arguments: [(true, true), (true, false), (false, true)])
    func anUndeliveredMessageKeepsItsFileInTheFonsosNewChat(sameFonso: Bool, outlivesTheApp: Bool) async throws {
        let persistence = OutboxPersistence(directory: folder())
        let store = SentMessageStore(directory: folder())
        let record = recordWithFile()
        _ = await store.append(record, forSession: "old")
        let first = MessageOutbox(persistence: persistence)
        first.enqueue(record: record, session: "old", computer: "studio", attachments: [file], sender: Sender(), store: store,
                       route: .occipital, agentID: "ada")
        try #require(await eventually { await persistence.loadAll().contains { $0.message.phase == .accepted } })
        first.reconcileAcceptedPayloads(session: "old", held: waits(), storedIDs: [])
        let outbox = outlivesTheApp ? MessageOutbox(persistence: persistence) : first
        defer { outbox.stop() }
        var start: Task<Void, Never>?
        if outlivesTheApp {
            first.stop()
            start = Task { await outbox.start(persistence: persistence, store: store, makeSender: { _, _ in Sender() }) }
            // The chat can ask while the outbox still reads what it kept.
            await Task.yield()
        }
        await outbox.bringOwnMessages(named: ["c-1"], to: "new", agentID: sameFonso ? "ada" : "birch", computer: sameFonso ? "studio" : "laptop")
        await start?.value
        #expect(await store.messages(forSession: "old").map(\.id) == (sameFonso ? [] : ["c-1"]))
        #expect(await store.messages(forSession: "new").map(\.id) == (sameFonso ? ["c-1"] : []))
        guard sameFonso else { return }

        // Only the new chat's list decides about it from now on.
        outbox.reconcileAcceptedPayloads(session: "old", held: .init(), storedIDs: [])
        let refused = TranscriptQueuedSends(entries: [.init(clientMessageId: "c-1", acceptedAtMs: 0, state: "refused")])
        outbox.reconcileAcceptedPayloads(session: "new", held: refused, storedIDs: [])
        #expect(outbox.canSendHeldAgain(record))
        let sender = Recorder()
        let records = try #require(await outbox.sendHeldAgain(record: record, session: "new", computer: "studio", sender: sender, store: store, agentID: "ada"))
        #expect(records.map(\.text) == [record.text, record.text])
        #expect(await eventually { await sender.files == [[file.data]] })
    }

    /// Another device deleted it, or the Fonso has it: nothing stays behind.
    @Test(arguments: [(false, false), (true, true)])
    func aMessageThatIsDoneIsLetGo(wanted: Bool, arrived: Bool) async throws {
        let persistence = OutboxPersistence(directory: folder())
        let record = recordWithFile()
        let outbox = try await acceptedOutbox(persistence, record: record, store: SentMessageStore(directory: folder()), session: "s")
        defer { outbox.stop() }
        outbox.reconcileAcceptedPayloads(session: "s", held: waits(), storedIDs: [])
        if wanted { #expect(await outbox.wantBack(recordID: record.id)) }
        outbox.reconcileAcceptedPayloads(session: "s", held: .init(), storedIDs: arrived ? ["c-1"] : [])
        #expect(!outbox.canWantBack(record) && outbox.standing(for: record.id) == nil)
        #expect(await eventually { await persistence.loadAll().isEmpty })
    }

    /// A send that comes in after its message was taken back.
    @Test func aTryForATakenBackMessageEndsWithoutAWord() async throws {
        let store = SentMessageStore(directory: folder())
        let persistence = OutboxPersistence(directory: folder())
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        let record = SentMessage(id: "c-1", text: "Read this")
        _ = await store.append(record, forSession: "s")
        let answer = EnqueueMessageOutcome(reply: try #require(Self.sample("04-its-send-comes-late")["result"]))
        outbox.enqueue(record: record, session: "s", computer: nil, attachments: [], sender: Sender(answer: answer),
                       store: store, route: .occipital)
        #expect(await eventually { await store.messages(forSession: "s").isEmpty })
        #expect(await eventually { await persistence.loadAll().isEmpty })
        #expect(outbox.standing(for: record.id) == nil)
    }

    // MARK: The chat

    private static func menuTitles(_ chat: AlfonChatViewController, _ id: String) -> [String] {
        guard let row = chat.drawnRows.last(where: { ($0.sentRecord?.clientMessageID ?? $0.sentRecord?.id) == id }),
              let menu = chat.collectionController.messageMenu(for: row) else { return [] }
        return menu.children.compactMap { $0 as? UIMenu }.flatMap(\.children).map(\.title)
    }

    /// Two messages wait: one of this phone's and one of another device's.
    private func chat(_ computer: ChatListComputer) async throws -> (Support.Screen, SentMessage) {
        let session = UUID().uuidString
        let store = SentMessageStore(directory: folder())
        let mine = recordWithFile()
        let outbox = try await acceptedOutbox(OutboxPersistence(directory: folder()), record: mine, store: store, session: session)
        let screen = try Support.makeScreen(client: computer, session: session, store: store, outbox: outbox)
        try #require(await Support.eventually {
            screen.controller.waitingEntries.count == 2 && screen.controller.sentMessages.count == 1
        })
        // iOS asks a list for a menu only when all of its menu methods are of
        // the same generation.
        #expect(screen.controller.collectionView?.contextMenuInteraction != nil, "holding a message opens nothing")
        return (screen, mine)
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

    /// The new chat's page finds the phone's own copy by itself: the file stands with the message, and it can be sent again.
    @Test func theNewChatOffersToSendTheUndeliveredMessageAgain() async throws {
        let store = SentMessageStore(directory: folder())
        let persistence = OutboxPersistence(directory: folder())
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        let record = recordWithFile(), session = UUID().uuidString
        _ = await store.append(record, forSession: "old")
        outbox.enqueue(record: record, session: "old", computer: "studio", attachments: [file], sender: Sender(), store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().contains { $0.message.phase == .accepted } })

        let computer = ChatListComputer([.say("On it.", message: 1), .chat(isWorking: false)])
        let screen = try Support.makeScreen(client: ChatListHost(chat: computer, other: Studio()), session: session, store: store, outbox: outbox)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        try #require(await Support.eventually { chat.list.hasAnswered })
        // It can come a moment after the chat has opened.
        computer.put(.waiting("Read this", id: "c-1", sentAtMs: 10, state: "refused", ["reason": "runner_unavailable"]))
        try #require(await Support.eventually { chat.sentMessages.map(\.id) == ["c-1"] })
        #expect(!chat.isFromAnotherDevice(record))
        #expect(await Support.eventually { chat.waitingPresentation(for: record)?.canSendAgain == true })
        #expect(chat.drawnRows.compactMap(\.sentRecord).map(\.attachments.count) == [1])
    }

    @Test func editPutsTheMessageBackBeforeNewerWords() async throws {
        let computer = Self.computer()
        let reply = try Self.reply("02-gone")
        computer.answer(.sessionChatTakeBack) { [weak computer] _ in
            computer?.withdraw("c-1")
            return reply
        }
        let (screen, mine) = try await chat(computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        chat.draft = "And one more thing"
        chat.updateComposer()
        try #require(await Support.eventually { chat.waitingActions(for: mine)?.edit != nil })
        chat.waitingActions(for: mine)?.edit?()
        #expect(await Support.eventually { chat.draft == "Read this\n\nAnd one more thing" })
        #expect(await Support.eventually { chat.stagedAttachments.map(\.provisionalFilename) == ["note.pdf"] })
        #expect(await Support.eventually { chat.sentMessages.isEmpty && chat.waitingEntries.keys.sorted() == ["c-2"] })
        #expect(!chat.drawnRows.contains { $0.sentRecord?.id == "c-1" })
        #expect(chat.outbox.standing(for: "c-1") == nil && !chat.outbox.hasPayloadForEditing(recordID: "c-1"))
    }

    @Test func deleteOfAnotherDevicesMessageTakesItAway() async throws {
        let computer = Self.computer()
        computer.answer(.sessionChatTakeBack, #"{"gone":["c-2"],"stays":{}}"#)
        let (screen, _) = try await chat(computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        let row = try #require(chat.drawnRows.last { $0.sentRecord?.id == "c-2" })
        let theirs = try #require(row.sentRecord)
        try #require(await Support.eventually { chat.waitingActions(for: theirs) != nil })
        let actions = try #require(chat.waitingActions(for: theirs))
        #expect(actions.edit == nil)
        actions.delete()
        #expect(await Support.eventually { !chat.drawnRows.contains { $0.sentRecord?.id == "c-2" } })
        #expect(chat.draft.isEmpty)
    }

    /// Too late, or not now: the message stands there as before, and the
    /// person is told why.
    @Test(arguments: [
        ("delivered", "Sable already has this message.", false), ("unavailable", "Couldn't take the message back. Try again.", true),
        ("unsupported", "Sable can't give this message back.", false), ("unknown", nil, false),
    ] as [(String, String?, Bool)])
    func aMessageThatStaysIsLeftAsItWas(_ reason: String, words: String?, mayTryAgain: Bool) async throws {
        let computer = Self.computer()
        computer.answer(.sessionChatTakeBack, #"{"gone":[],"stays":{"c-1":"\#(reason)"}}"#)
        let (screen, mine) = try await chat(computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        var notes: [String] = []
        chat.onShortNote = { notes.append($0) }
        try #require(await Support.eventually { chat.waitingActions(for: mine)?.edit != nil })
        chat.waitingActions(for: mine)?.edit?()
        try #require(await Support.eventually { computer.calls.contains { $0.method == FedOperation.sessionChatTakeBack.rawValue } })
        #expect(await Support.eventually { chat.takeBack.asking.isEmpty && chat.takeBack.mayAsk(for: "c-1") == mayTryAgain })
        #expect(notes == [words].compactMap { $0 } && chat.draft.isEmpty)
        #expect((chat.waitingActions(for: mine)?.edit != nil) == mayTryAgain)
        #expect(await Support.eventually {
            (chat.waitingPresentation(for: mine) == .takingBack) == (reason == "unknown")
                && chat.drawnRows.contains { $0.sentRecord?.id == "c-1" }
        })
        #expect(chat.outbox.hasPayloadForEditing(recordID: "c-1"), "its words are still here")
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
        let session = UUID().uuidString
        let store = SentMessageStore(directory: folder())
        let mine = SentMessage(id: "c-1", text: "Use the trail map from yesterday's walk.")
        let outbox = try await acceptedOutbox(OutboxPersistence(directory: folder()), record: mine, store: store, session: session)
        let bounds = UIScreen.main.bounds
        let screen = try Support.makeScreen(client: computer, session: session, store: store, outbox: outbox,
                                            width: bounds.width, height: bounds.height)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        try #require(await Support.eventually { chat.waitingActions(for: mine)?.edit != nil })
        let bubble = try #require(AskDiagramTestsHelpers.descendants(UserMessageBubbleView.self, in: chat.view)
            .first { $0.text.hasPrefix("Use the trail map") }).capsule
        let place = bubble.convert(CGPoint(x: bubble.bounds.midX, y: bubble.bounds.midY), to: nil)
        try Data("\(Int(place.x)) \(Int(place.y))".utf8).write(to: ready)
        #expect(await Support.eventually(seconds: 60) { !FileManager.default.fileExists(atPath: ready.path) })
    }

    private actor Recorder: AlfonChatSender {
        private(set) var files: [[Data]] = []
        func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
        nonisolated func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            files.append(attachments.map(\.data))
            return .delivered
        }
    }

    /// A paired computer whose only answers are a chat's.
    private struct Studio: ManagementClient {
        var computerID: String? { "studio" }
        func call(method: String, params: [String: any Sendable]) async throws -> Data { throw URLError(.unsupportedURL) }
    }

    private struct Sender: AlfonChatSender {
        var answer = EnqueueMessageOutcome.delivered
        func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            answer
        }
    }
}
