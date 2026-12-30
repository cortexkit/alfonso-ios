import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct QueuedSendRecoveryTests {
    private static let queuedID = "d713b383-dcfa-48ab-b2d0-cfc547f63d47"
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

    private func openChat(_ computer: ChatListComputer, rig: SendingRig, foreground: Foreground = Foreground(),
                          hasSent: Bool = true) async throws -> ChatScreenSupport.Screen {
        let session = UUID().uuidString
        rig.studio.chat = computer
        rig.studio.comes()
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: session))
        if hasSent {
            let letter = SendingRig.letter(Self.words, id: Self.queuedID)
            try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
            try #require(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } })
        }
        let chat = AlfonChatViewController(
            agentLabel: "Sable", session: session, fonso: "mila", client: rig.studio, harness: ConversationHarness.chat,
            levelWiring: .fixture(), store: .scratch(), outbox: rig.driver, compositions: ChatCompositionCache(savedDrafts: rig.drafts), copies: .scratch,
            isForeground: { foreground.active }, lifecycleNotifications: foreground.notices, pacesWords: false)
        let window = try ChatScreenSupport.mountChat(chat)
        await chat.own.reading?.value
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
        screen.controller.invalidateSessionRoute()
        screen.window.isHidden = true
        screen.window.rootViewController = nil
    }

    @Test func aQueuedPhoneSendDrawsAsAnOrdinaryBubbleWhileIdleAndStreaming() async throws {
        let computer = Self.computer()
        let rig = SendingRig()
        let screen = try await openChat(computer, rig: rig)
        defer { close(screen); Task { await rig.driver.stop() } }
        let chat = screen.controller

        func checkBubble() throws {
            let id = AlfonChatEntry.sentID(Self.queuedID)
            let row = try #require(chat.drawnRows.first { $0.id == id })
            guard case .sent = row else { Issue.record("Expected a plain bubble with no action"); return }
            #expect(isWaiting(chat) && onlyOneBubble(in: screen))
        }

        try #require(chat.list.drawing.state?.activity == .idle)
        computer.put(Self.waiting)
        try #require(await ChatScreenSupport.eventually { isWaiting(chat) && onlyOneBubble(in: screen) })
        try checkBubble()

        computer.put(.chat(isWorking: true), .passage("The linker found the same name twice. ", message: 3, writing: true))
        try #require(await ChatScreenSupport.eventually {
            chat.list.drawing.state?.activity == .busy && ChatScreenSupport.inFlightText(in: screen.window) != nil
        })
        try checkBubble()
    }

    @Test func aWaitingMessageArrivesAfterReturningBeforeTheConnectionDoes() async throws {
        let computer = Self.computer()
        let foreground = Foreground()
        let rig = SendingRig()
        let screen = try await openChat(computer, rig: rig, foreground: foreground)
        defer { close(screen); Task { await rig.driver.stop() } }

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
        let rig = SendingRig()
        let screen = try await openChat(computer, rig: rig, hasSent: false)
        defer { close(screen); Task { await rig.driver.stop() } }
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
        try #require(await rig.eventually { if case .taken? = rig.driver.message(sent.id)?.state { true } else { false } })
        #expect(!isWaiting(chat, id: sent.id))

        computer.put(.waiting(Self.words, id: sent.id))
        computer.refuse(nil)
        try #require(await ChatScreenSupport.eventually { isWaiting(chat, id: sent.id) })
        #expect(onlyOneBubble(in: screen, id: sent.id))
        computer.store(sent.id, message: 3)
        try #require(await ChatScreenSupport.eventually {
            chat.list.drawing.entries.contains { $0.name == sent.id && $0.state == .settled }
        })
        #expect(onlyOneBubble(in: screen, id: sent.id))
        #expect(rig.studio.asked(InstantSendTests.enqueue).compactMap { $0["clientMessageId"] as? String } == [sent.id])
    }
}
