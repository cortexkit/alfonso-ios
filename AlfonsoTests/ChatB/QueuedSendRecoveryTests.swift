import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct QueuedSendRecoveryTests {
    private static let queuedID = "queued-send-1"
    private static let words = "Also check the tests."

    private static func computer() -> ChatListComputer {
        ChatListComputer([
            .person("Look at the build failure.", message: 1),
            .passage("Reading the log now.", message: 2),
            .chat(isWorking: false),
        ])
    }

    private static var waiting: ChatListSample { .waiting(words, id: queuedID) }

    @MainActor private final class Foreground {
        var active = true
        let notices = NotificationCenter()
    }

    private func openChat(_ computer: ChatListComputer, outbox: MessageOutbox, foreground: Foreground = Foreground(),
                          sender: any AlfonChatSender = ChatScreenSupport.SilentSender(),
                          hasSent: Bool = true) async throws -> ChatScreenSupport.Screen {
        let session = UUID().uuidString
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        if hasSent {
            _ = await store.append(SentMessage(id: Self.queuedID, text: Self.words), forSession: session)
        }
        let chat = AlfonChatViewController(
            agentLabel: "Sable", session: session, sender: sender, client: computer, harness: ConversationHarness.chat,
            levelWiring: .fixture(), store: store, outbox: outbox, copies: .scratch,
            isForeground: { foreground.active }, lifecycleNotifications: foreground.notices, pacesWords: false)
        let window = try ChatScreenSupport.mountChat(chat)
        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.drawing.openings == 1 && ChatScreenSupport.rowTexts(in: window).contains("Reading the log now.")
        })
        return .init(window: window, controller: chat)
    }

    private func isWaiting(_ chat: AlfonChatViewController, id: String = Self.queuedID) -> Bool {
        chat.list.drawing.entries.contains { $0.name == id && $0.state == .waiting }
    }

    private func onlyOneBubble(in screen: ChatScreenSupport.Screen, id: String = Self.queuedID) -> Bool {
        screen.controller.drawnRows.filter { $0.id == AlfonChatEntry.sentID(id) }.count == 1
            && ChatScreenSupport.rowTexts(in: screen.window).filter { $0 == Self.words }.count == 1
    }

    private func close(_ screen: ChatScreenSupport.Screen) {
        screen.controller.list.close(keeping: false)
        screen.window.isHidden = true
        screen.window.rootViewController = nil
    }

    @Test func aQueuedPhoneSendDrawsAsAnOrdinaryBubbleWhileIdleAndStreaming() async throws {
        let computer = Self.computer()
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let screen = try await openChat(computer, outbox: outbox)
        defer { close(screen) }
        let chat = screen.controller

        func checkBubble() throws {
            let id = AlfonChatEntry.sentID(Self.queuedID)
            let row = try #require(chat.drawnRows.first { $0.id == id })
            guard case .sent = row else { Issue.record("Expected a plain bubble with no action"); return }
            #expect(isWaiting(chat) && onlyOneBubble(in: screen))
        }

        try #require(chat.list.drawing.state?.activity == .idle)
        computer.put(Self.waiting)
        try #require(await ChatScreenSupport.eventually { onlyOneBubble(in: screen) })
        try checkBubble()

        computer.put(.chat(isWorking: true), .passage("The linker found the same name twice. ", message: 3, writing: true))
        try #require(await ChatScreenSupport.eventually {
            chat.list.drawing.state?.activity == .busy && ChatScreenSupport.inFlightText(in: screen.window) != nil
        })
        try checkBubble()
    }

    @Test func aWaitingMessageStaysAndGoesAheadWhenTheConnectionReturns() async throws {
        let computer = Self.computer()
        computer.put(Self.waiting, .chat(isWorking: true))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let screen = try await openChat(computer, outbox: outbox)
        defer { close(screen) }
        try #require(await ChatScreenSupport.eventually { onlyOneBubble(in: screen) })

        var bubbleCounts: [Int] = []
        let chat = screen.controller
        chat.onTranscriptRedrawForTesting = { [weak chat] in
            guard let chat else { return }
            bubbleCounts.append(chat.drawnRows.count { $0.id == AlfonChatEntry.sentID(Self.queuedID) })
        }
        defer { chat.onTranscriptRedrawForTesting = nil }
        computer.endWatches(refusing: "provider_unavailable")
        try #require(await ChatScreenSupport.eventually { chat.readProblem != nil })
        #expect(isWaiting(chat) && onlyOneBubble(in: screen))
        computer.refuse(nil)
        try #require(await ChatScreenSupport.eventually { chat.list.drawing.openings > 1 })
        #expect(isWaiting(chat) && onlyOneBubble(in: screen))

        computer.store(Self.queuedID, message: 3)
        computer.put(.passage("The tests pass.", message: 4), .chat(isWorking: false))
        try #require(await ChatScreenSupport.eventually {
            !isWaiting(chat) && ChatScreenSupport.rowTexts(in: screen.window).contains("The tests pass.")
        })
        #expect(onlyOneBubble(in: screen))
        #expect(!bubbleCounts.isEmpty && bubbleCounts.allSatisfy { $0 == 1 }, "\(bubbleCounts)")
    }

    @Test func aWaitingMessageArrivesAfterReturningBeforeTheConnectionDoes() async throws {
        let computer = Self.computer()
        let foreground = Foreground()
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let screen = try await openChat(computer, outbox: outbox, foreground: foreground)
        defer { close(screen) }

        foreground.active = false
        foreground.notices.post(name: UIApplication.willResignActiveNotification, object: nil)
        computer.endWatches(refusing: "provider_unavailable")
        try #require(await ChatScreenSupport.eventually { screen.controller.readProblem != nil })
        let attempts = computer.chatCalls.count
        foreground.active = true
        foreground.notices.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try #require(await ChatScreenSupport.eventually { computer.chatCalls.count > attempts })

        computer.put(Self.waiting, .chat(isWorking: true))
        computer.refuse(nil)
        #expect(await ChatScreenSupport.eventually {
            isWaiting(screen.controller) && onlyOneBubble(in: screen)
        })
    }

    @Test func aSendWhileTheListIsDownKeepsItsBubbleWhenTheComputerTakesIt() async throws {
        let computer = Self.computer()
        let sender = BusySender(computer: computer)
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let screen = try await openChat(computer, outbox: outbox, sender: sender, hasSent: false)
        defer { close(screen) }
        let chat = screen.controller
        computer.put(.chat(isWorking: true))
        try #require(await ChatScreenSupport.eventually {
            chat.list.drawing.state?.activity == .busy && chat.isReadyForSubmitTesting
        })
        computer.endWatches(refusing: "provider_unavailable")
        try #require(await ChatScreenSupport.eventually { chat.readProblem != nil })

        chat.draft = Self.words
        let submit = try #require(chat.submitForTesting())
        await submit.value
        let sent = try #require(chat.sentMessages.first { $0.text == Self.words })
        try #require(await ChatScreenSupport.eventually { onlyOneBubble(in: screen, id: sent.id) })
        try #require(await WatchTestSupport.eventually { await sender.attempts == [sent.id] })
        #expect(!isWaiting(chat, id: sent.id))

        computer.refuse(nil)
        try #require(await ChatScreenSupport.eventually { isWaiting(chat, id: sent.id) })
        #expect(onlyOneBubble(in: screen, id: sent.id))
        computer.store(sent.id, message: 3)
        try #require(await ChatScreenSupport.eventually {
            chat.list.drawing.entries.contains { $0.name == sent.id && $0.state == .settled }
        })
        #expect(onlyOneBubble(in: screen, id: sent.id))
        #expect(await sender.attempts == [sent.id])
    }

    private actor BusySender: AlfonChatSender {
        let computer: ChatListComputer
        private(set) var attempts: [String] = []

        init(computer: ChatListComputer) { self.computer = computer }

        func availability() async -> AlfonChatAvailability { .available }

        func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String)
            async throws -> EnqueueMessageOutcome {
            attempts.append(clientMessageID)
            computer.put(.waiting(message, id: clientMessageID))
            return .delivered
        }
    }
}
