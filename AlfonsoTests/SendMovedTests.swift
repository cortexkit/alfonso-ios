import Foundation
import SubcFed
import Synchronization
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct SendMovedTests: AsyncPredicateTestWaits {
    private nonisolated static let runnerMovingSamples = [
        "01-send-runner-moving",
        "02-send-runner-moving-host-started",
        // A message to a chat the agent has already left for good.
        "03-send-session-left",
    ]

    @Test func recordedRefusalsOfferANewSendOrEditing() async throws {
        for (sample, kind, explanation) in [
            ("01-send-moving", "agentMoving", "Ada is moving to another computer. Send it again once the move finishes."),
            ("02-send-moved-here", "agentMoved", "Ada moved to another computer."),
            ("03-send-runner-moved", "agentMoved", "Ada moved to another computer."),
            ("04-send-runner-moved-no-holder", "agentMoved", "Ada moved to another computer."),
        ] {
            let outcome = try await decodeSend(sample)
            let problem = try #require(SendProblem.forOutcome(outcome, at: .distantPast)).namingAgent("Ada")
            #expect(problem.kind.rawValue == kind)
            #expect(problem.title == "Couldn't be sent")
            #expect(problem.explanation == explanation)
            #expect(problem.detail == nil)
            #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: true) == [.sendAgain, .edit, .delete])
        }
    }

    @Test(arguments: ["01-send-moving", "02-send-moved-here"])
    func neitherRefusalWaitsOrResendsEvenAfterRelaunch(_ sample: String) async throws {
        let outcome = try await decodeSend(sample)
        let persistence = OutboxPersistence(directory: scratch())
        let store = SentMessageStore(directory: scratch())
        let probe = SendMovedRetryProbe()
        let sender = SendMovedSender(outcome: outcome)
        let (record, photo) = messageWithPhoto()
        let session = UUID().uuidString
        let outbox = MessageOutbox(persistence: persistence, sleep: { await probe.schedule($0) })
        defer { outbox.stop() }
        outbox.enqueue(record: record, session: session, computer: "first", attachments: [photo],
                       sender: sender, store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().first?.message.phase == .held })
        #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
        #expect(outbox.visibleProblem(for: record.id)?.kind.isMoveRefusal == true)
        #expect(!outbox.allowsSendingAgain(recordID: record.id))
        outbox.sendAgain(recordID: record.id)
        outbox.retryAllNow()
        outbox.networkPathChanged(satisfied: true)
        outbox.tryNow(recordID: record.id)
        outbox.stop()

        let reopened = MessageOutbox(persistence: persistence, sleep: { await probe.schedule($0) })
        defer { reopened.stop() }
        await reopened.start(persistence: persistence, makeSender: { _, _ in sender })
        #expect(reopened.standing(for: record.id)?.provablyUnsent == true)
        #expect(reopened.visibleProblem(for: record.id)?.kind.isMoveRefusal == true)
        reopened.retryAllNow()
        reopened.networkPathChanged(satisfied: true)
        #expect(await probe.waits.isEmpty)
        #expect(await sender.attempts.map(\.id) == [record.id])
        let content = try #require(await reopened.takeForEditing(recordID: record.id))
        #expect(content.text == record.text)
        #expect(content.attachments.map(\.data) == [photo.data])
    }

    @Test func sendAgainUsesTheCurrentSenderOnceWithANewIDAndTheOriginalPhoto() async throws {
        let outbox = MessageOutbox(persistence: OutboxPersistence(directory: scratch()))
        defer { outbox.stop() }
        let store = SentMessageStore(directory: scratch())
        let session = UUID().uuidString
        let (record, photo) = messageWithPhoto()
        let oldSender = SendMovedSender(outcome: try await decodeSend("02-send-moved-here"))
        let newSender = SendMovedSender(outcome: .delivered)
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: "first", attachments: [photo],
                       sender: oldSender, store: store, route: .occipital)
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .agentMoved })
        let chat = AlfonChatViewController(agentLabel: "Ada", session: session, sender: newSender,
            client: SendMovedFleetComputer(id: "second", session: session), harness: "opencode", levelWiring: .fixture(),
            store: store, outbox: outbox)
        chat.movedSendDestination = { (true, "Workshop") }
        let problem = try #require(chat.sendProblem(for: record))
        #expect(problem.explanation == "Ada moved to Workshop.")
        let actions = chat.sendProblemActions(for: record, problem: problem)
        #expect(actions.map(\.title) == ["Send again", "Edit", "Delete"])
        let sendAgain = try #require(actions.first)
        sendAgain.perform()
        sendAgain.perform()
        try #require(await eventually { await newSender.attempts.count == 1 })
        let sent = try #require(await newSender.attempts.first)
        #expect(sent.id != record.id)
        #expect(sent.text == record.text)
        #expect(sent.photos == [photo.data])
        #expect(await oldSender.attempts.map(\.id) == [record.id])
        #expect(await newSender.attempts.map(\.id) == [sent.id])
    }

    @Test(arguments: [false, true])
    func movedRefusalReadsLocationEvenWithOnePairedComputer(restoring: Bool) async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let persistence = OutboxPersistence(directory: scratch())
        let outbox = MessageOutbox(persistence: persistence)
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); outbox.stop() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let oldChat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        #expect(await computer.locationReads == 0)

        await computer.setLocation("held_elsewhere", epoch: 2)
        let sender = SendMovedSender(outcome: try await decodeSend("04-send-runner-moved-no-holder"))
        let (record, photo) = messageWithPhoto()
        let sendingOutbox = restoring ? MessageOutbox(persistence: persistence) : outbox
        defer { sendingOutbox.stop() }
        sendingOutbox.enqueue(record: record, session: session, computer: computer.computerID, attachments: [photo],
                              sender: sender, store: SentMessageStore(directory: scratch()), route: .occipital)
        if restoring {
            try #require(await eventually { await persistence.loadAll().first?.message.phase == .held })
            sendingOutbox.stop()
            await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        }
        try #require(await eventually {
            await computer.locationReads == 1 && !oldChat.routeIsActive
        })
        #expect(!(coordinator.chatController(for: SendMovedFleetComputer.agentID) is AlfonChatViewController))
        #expect(outbox.holds(recordID: record.id))

        await computer.setLocation("held_here", epoch: 3)
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            guard let chat = coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController,
                  chat.routeIsActive, let problem = chat.sendProblem(for: record) else { return false }
            return chat.sendProblemActions(for: record, problem: problem).map(\.title) == ["Send again", "Edit", "Delete"]
        })
        #expect(await sender.attempts.map(\.id) == [record.id])
    }

    @Test func movedRefusalLooksUpTheFreshPairedDestinationBeforeOfferingSendAgain() async throws {
        let session = UUID().uuidString
        let first = SendMovedFleetComputer(id: "first", session: session)
        let second = SendMovedFleetComputer(id: "second", session: session)
        await second.setLocation("held_elsewhere", epoch: 1)
        let outbox = MessageOutbox(persistence: OutboxPersistence(directory: scratch()))
        let coordinator = HomeShellLiveCoordinator(client: first, fleetClients: [first, second],
            computerNames: ["Desk", "Workshop"], outbox: outbox, routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); outbox.stop() }
        try #require(await coordinator.pollOnce())
        let oldChat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        #expect(oldChat.client.computerID == first.computerID)
        #expect(await second.routeReads == 0)

        await first.setLocation("held_elsewhere", epoch: 2)
        await second.setLocation("held_here", epoch: 2)
        let sender = SendMovedSender(outcome: try await decodeSend("03-send-runner-moved"))
        let record = SentMessage(text: "This stays held until I send it again.")
        outbox.enqueue(record: record, session: session, computer: first.computerID, attachments: [],
                       sender: sender, store: SentMessageStore(directory: scratch()), route: .occipital)
        try #require(await eventually {
            guard await second.routeReads > 0, !oldChat.routeIsActive,
                  let chat = coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController,
                  let problem = chat.sendProblem(for: record) else { return false }
            return chat.sendProblemActions(for: record, problem: problem).first?.title == "Send again"
        })
        let chat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        #expect(chat.client.computerID == second.computerID)
        #expect(chat.sendProblem(for: record)?.explanation == "Ada moved to Workshop.")
        #expect(await sender.attempts.map(\.id) == [record.id])
    }

    @Test func movedReadKeepsRowsAndChecksLocationOnceWithoutRetryingTheRefusedRoute() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        computer.chat.put(.person("An earlier message", message: 1))
        let outbox = MessageOutbox(persistence: OutboxPersistence(directory: scratch()))
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); outbox.stop() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let chat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let window = try ChatScreenSupport.mountChat(chat)
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await ChatScreenSupport.eventually {
            ChatScreenSupport.rowTexts(in: window).contains("A held row")
        })
        let heldRows = chat.drawnRows.map(\.id)
        let watch = try #require(computer.chat.watches.last)
        let callsBeforeRefusal = computer.chat.chatCalls.count
        await computer.setReadRefusal(try readRefusal("01-page-runner-moved"))

        await askForChat(on: chat)
        try #require(await eventually { await computer.locationReads == 1 && chat.readsHaveMoved })

        #expect(await eventually { watch.cancelCalled })
        #expect(chat.drawnRows.map(\.id) == heldRows)
        #expect(ChatScreenSupport.rowTexts(in: window).contains("An earlier message"))
        #expect(chat.readProblem == "Ada moved to another computer.")
        chat.reopenList()
        await askForChat(on: chat)
        #expect(computer.chat.chatCalls.count == callsBeforeRefusal + 1)
        #expect(await computer.locationReads == 1)
    }

    @Test func thePairedLocationNamesTheMoveAndTheOldChatWaitsForTheNewService() async throws {
        let session = UUID().uuidString
        let first = SendMovedFleetComputer(id: "first", session: session)
        let second = SendMovedFleetComputer(id: "second", session: session)
        await second.setLocation("held_elsewhere", epoch: 1)
        let outbox = MessageOutbox(persistence: OutboxPersistence(directory: scratch()))
        let coordinator = HomeShellLiveCoordinator(client: first, fleetClients: [first, second],
            computerNames: ["Desk", "Workshop"], outbox: outbox, routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); outbox.stop() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let oldChat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let window = try ChatScreenSupport.mountChat(oldChat)
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await ChatScreenSupport.eventually {
            ChatScreenSupport.rowTexts(in: window).contains("A held row")
        })
        await first.setLocation("held_elsewhere", epoch: 2)
        await second.setLocation("held_here", epoch: 2)
        await second.holdRouteLookup(true)
        let callsBeforeRefusal = first.chat.chatCalls.count
        await first.setReadRefusal(try readRefusal("03-page-runner-moved-holder"))
        await askForChat(on: oldChat)

        let namesDestinationWhileWaiting = await eventually {
            await second.routeReads == 1 && oldChat.readProblem == "Ada moved to Workshop."
        }
        let keptOldChat = coordinator.chatController(for: SendMovedFleetComputer.agentID) === oldChat
        let heldRows = oldChat.heldMessages.map(\.text)
        await second.holdRouteLookup(false)
        #expect(namesDestinationWhileWaiting)
        #expect(keptOldChat)
        #expect(heldRows == ["A held row"])
        try #require(await eventually {
            let chat = coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController
            return chat?.client.computerID == second.computerID && chat?.sessionRoute == .occipital
        })
        #expect(first.chat.chatCalls.count == callsBeforeRefusal + 1)
    }

    @Test(arguments: ["01-page-runner-moved", "02-details-runner-moved", "03-page-runner-moved-holder"])
    func recordedReadRefusalsDecodeAsMoved(_ sample: String) async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let details = sample == "02-details-runner-moved"
        await computer.setReadRefusal(try readRefusal(sample), details: details)
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: session, route: .occipital)
        var moved = 0
        let reader = binding.reader(over: computer, onReadMoved: { moved += 1 })
        do {
            if details {
                _ = try await reader.call(method: FedOperation.sessionDetails.rawValue,
                                          params: SessionStop.detailsParams(session: session, harness: "opencode"))
            } else {
                _ = try await reader.call(method: FedOperation.sessionChatRead.rawValue,
                                          params: ["session": session, "harness": "opencode"])
            }
            Issue.record("expected the moved refusal to reach the reader")
        } catch {
            #expect(ChatLoadProblem(error) == .agentMoved)
        }
        #expect(moved == 1)
        #expect(binding.lifetime.readRefusedAfterMove)
        #expect(!binding.lifetime.permitsWatches)
    }

    @Test func aMovedWatchEndStopsReadsAndRefreshesLocation() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let outbox = MessageOutbox(persistence: OutboxPersistence(directory: scratch()))
        let coordinator = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { coordinator.stopPolling(); coordinator.stopWatches(); outbox.stop() }
        try #require(await coordinator.pollOnce())
        try #require(await eventually {
            (coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)?.sessionRoute == .occipital
        })
        let chat = try #require(coordinator.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let window = try ChatScreenSupport.mountChat(chat)
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await ChatScreenSupport.eventually { chat.list.drawing.openings == 1 })
        let baseWatch = try #require(computer.chat.watches.last)
        let callsBeforeRefusal = computer.chat.chatCalls.count
        computer.chat.endWatches(refusing: "session_held_elsewhere")
        try #require(await eventually { await computer.locationReads == 1 })
        #expect(await eventually { baseWatch.cancelCalled })
        #expect(chat.readProblem == "Ada moved to another computer.")
        await askForChat(on: chat)
        #expect(computer.chat.chatCalls.count == callsBeforeRefusal)
    }

    private func askForChat(on chat: AlfonChatViewController) async {
        _ = try? await chat.client.call(method: FedOperation.sessionChatRead.rawValue,
                                        params: ["session": chat.session, "harness": chat.harness])
    }

    @Test func problemCardsRenderAtChatWidthWithoutMovingTheRow() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let chatWidth = scene.screen.bounds.width
        let folder = try TestRenders.folder("send-moved")
        for (sample, stem) in [("01-send-moving", "moving"), ("02-send-moved-here", "moved")] {
            let session = UUID().uuidString
            let sender = SendMovedSender(outcome: try await decodeSend(sample))
            let outbox = MessageOutbox()
            defer { outbox.stop() }
            let store = SentMessageStore(directory: scratch())
            let record = SentMessage(text: "Please take a look at this.")
            outbox.enqueue(record: record, session: session, computer: "first", attachments: [],
                           sender: sender, store: store, route: .occipital)
            try #require(await eventually { outbox.visibleProblem(for: record.id) != nil })
            let chat = AlfonChatViewController(agentLabel: "Ada", session: session, sender: sender,
                client: SendMovedFleetComputer(id: "second", session: session), harness: "opencode", levelWiring: .fixture(),
                store: store, outbox: outbox)
            let unnamed = try #require(chat.sendProblem(for: record))
            chat.movedSendDestination = { (true, "The Workshop Upstairs") }
            let problem = try #require(chat.sendProblem(for: record))
            var marked = chat.withOutboxStanding(record)
            let entry = AlfonChatEntry.sent(marked)
            let height = TranscriptRowView.height(entry: entry, width: chatWidth)
            for copy in [unnamed, problem] {
                marked.outboxStanding = .init(problem: copy, provablyUnsent: true)
                #expect(TranscriptRowView.height(entry: .sent(marked), width: chatWidth) == height)
            }
            for style in [UIUserInterfaceStyle.light, .dark] {
                let card = SendProblemCard(problem: problem, note: nil, actions: chat.sendProblemActions(for: record, problem: problem))
                let host = SendProblemCardHost(card: card)
                host.overrideUserInterfaceStyle = style
                let size = card.sizeThatFits(CGSize(width: SendProblemCard.width, height: .greatestFiniteMagnitude))
                let canvas = UIView(frame: CGRect(x: 0, y: 0, width: chatWidth, height: size.height + height + 32))
                canvas.backgroundColor = AgentPagePalette.UIColors.paper
                host.view.frame = CGRect(origin: CGPoint(x: (chatWidth - size.width) / 2, y: 12), size: size)
                host.view.backgroundColor = .secondarySystemBackground
                host.view.layer.cornerRadius = 16
                host.view.clipsToBounds = true
                canvas.addSubview(host.view)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: size.height + 20, width: chatWidth, height: height))
                row.render(entry: entry) { _ in }
                canvas.addSubview(row)
                let image = ComponentSnapshots.render(canvas, style: style, margin: 0, scale: scene.screen.scale)
                let file = "\(stem)-\(style == .light ? "light" : "dark").png"
                let data = try #require(image.pngData())
                if let folder { try data.write(to: folder.appendingPathComponent(file)) }
                print("send-moved render: \(file), chat width \(chatWidth), card width \(size.width), row height \(height)")
            }
        }
    }

    private func messageWithPhoto() -> (SentMessage, MessageAttachment) {
        let photo = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data([1, 2, 3]))
        return (SentMessage(text: "Please take a look at this.", attachments: [
            SentAttachment(filename: photo.filename, mime: photo.mime, encodedByteCount: photo.data.count, thumbnail: nil),
        ]), photo)
    }

    private func decodeSend(_ sample: String) async throws -> EnqueueMessageOutcome {
        let body = try sendReply(sample)
        let upload = PromptUploadSend(client: RecordedSendRefusal(body: body),
            store: ChatUploadStore(root: scratch()), sentStore: SentMessageStore(directory: scratch()))
        return try await upload.send(session: "s", harness: "opencode2", text: "Hello", attachments: [], messageID: "c1")
    }

    private func sendReply(_ sample: String) throws -> Data {
        let set = Self.runnerMovingSamples.contains(sample)
            ? "phone-reader-send-runner-moving-v2" : "phone-reader-send-moved-v2"
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(set)")
        return try Data(contentsOf: folder.appendingPathComponent(sample + ".json"))
    }

    private func readRefusal(_ sample: String) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-read-moved-v1")
        return try Data(contentsOf: folder.appendingPathComponent(sample + ".json"))
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("send-moved-\(UUID())")
    }
}

extension SendMovedTests {
    @Test func anOrdinarySendStaysInTheChatItWasWrittenIn() async throws {
        let store = SentMessageStore(directory: scratch())
        let original = SendMovedSender(outcome: .delivered)
        let newHead = SendMovedSender(outcome: .delivered)
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        outbox.followAgentChats(resolve: { _, _ in
            Issue.record("An ordinary send consulted the move resolver")
            return .init(session: "new", computer: "other", sender: newHead)
        }, refreshLocation: { _ in })
        let record = await queue("Written in the old chat", session: "old", computer: "original",
                                 outbox: outbox, store: store, sender: original)
        try #require(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await original.attempts.map(\.id) == [record.id])
        #expect(await newHead.attempts.isEmpty)
        #expect(await store.messages(forSession: "new").isEmpty)
    }

    @Test func onlyTheEarlierMoveCohortBlocksLaterMessagesToItsAgent() async throws {
        let store = SentMessageStore(directory: scratch())
        let moving = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let other = SendMovedSender(outcome: .delivered)
        let original = SendMovedSender(outcome: .delivered)
        let destination = SendMovedSender(outcome: .delivered)
        let sleep = HeldSleep()
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        let blocked = await queue("Wait for the move", session: "old", computer: "first", outbox: outbox, store: store, sender: moving)
        try #require(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        let later = await queue("Different chat, same agent", session: "separate", computer: "first", outbox: outbox, store: store, sender: original)
        let unrelated = SentMessage(text: "Another agent's chat")
        outbox.enqueue(record: unrelated, session: "other", computer: "first", attachments: [], sender: other,
                       store: store, route: .occipital, agentID: "another_agent")
        try #require(await eventually { !outbox.holds(recordID: unrelated.id) })
        #expect(await original.attempts.isEmpty)
        outbox.followAgentChats(resolve: { _, _ in .init(session: "new", computer: "first", sender: destination) },
                                refreshLocation: { _ in })
        try #require(await eventually { !outbox.holds(recordID: later.id) })
        #expect(await destination.attempts.map(\.id) == [blocked.id])
        #expect(await original.attempts.map(\.id) == [later.id])
    }

    @Test func aMovedRefusalWithoutAHolderStillWaitsAndRefreshes() async throws {
        let store = SentMessageStore(directory: scratch())
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        defer { outbox.stop() }
        let moving = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let noHolder = SendMovedSender(outcome: try await decodeSend("04-send-runner-moved-no-holder"))
        var refreshes = 0
        outbox.followAgentChats(resolve: { _, _ in .init(session: "old", computer: "first", sender: noHolder) },
                                refreshLocation: { _ in refreshes += 1 })
        let record = await queue("Still in line", session: "old", computer: "first", outbox: outbox, store: store, sender: moving)
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
        outbox.retryAllNow()
        try #require(await eventually { refreshes >= 1 })
        #expect(await noHolder.attempts.map(\.id).first == record.id)
        #expect(outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove)
        #expect(!outbox.allowsSendingAgain(recordID: record.id))
    }

    @Test func aLocationRefreshUsesTheDestinationBeforeSleepingAgain() async throws {
        let store = SentMessageStore(directory: scratch())
        let moving = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let destination = SendMovedSender(outcome: .delivered)
        let sleep = HeldSleep()
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        var foundDestination = false
        outbox.followAgentChats(resolve: { _, _ in
            foundDestination ? .init(session: "new", computer: "second", sender: destination) : nil
        }, refreshLocation: { _ in foundDestination = true })
        let record = await queue("Follow the new destination", session: "old", computer: "first", outbox: outbox,
                                 store: store, sender: moving)
        try #require(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        await sleep.end(.seconds(5))
        try #require(await eventually {
            if !outbox.holds(recordID: record.id) { return true }
            return await sleep.requested.count == 2
        })
        try #require(!outbox.holds(recordID: record.id))
        #expect(await destination.attempts.map(\.id) == [record.id])
        #expect(await sleep.requested == [.seconds(5)])
    }

    @Test func anUnpairedHolderStopsTheWait() async throws {
        let computer = SendMovedFleetComputer(id: "local", session: "old")
        await computer.setSendReplies([.success(try sendReply("03-send-runner-moved"))])
        let outbox = MessageOutbox()
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox, routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let record = try await queue("Unpaired destination", session: "old", computer: "local", outbox: outbox,
                                    store: SentMessageStore(directory: scratch()), sender: homeSender(home))
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.isEndedMoveWait == true })
        #expect(await computer.enqueues.map(\.id) == [record.id])
        #expect(outbox.canSendHeldAgain(record))
    }

    @Test func leavingTheFleetOrReachingThirtyMinutesStopsTheWait() async throws {
        for gone in [true, false] {
            let session = UUID().uuidString
            let computer = SendMovedFleetComputer(id: "local", session: session)
            await computer.setSendReplies([.success(try sendReply("01-send-moving"))])
            var clock = Date()
            let outbox = MessageOutbox(retryInterval: .seconds(3600), now: { clock })
            let home = HomeShellLiveCoordinator(client: computer, outbox: outbox, routeRegistry: SessionRouteRegistry(), fleetCache: nil)
            defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
            try #require(await home.pollOnce())
            let record = try await queue("Bounded wait", session: session, computer: "local", outbox: outbox,
                                        store: SentMessageStore(directory: scratch()), sender: homeSender(home))
            try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
            if gone {
                await computer.depart()
                try #require(await home.pollOnce())
            } else {
                clock = clock.addingTimeInterval(30 * 60)
                outbox.retryAllNow()
            }
            try #require(await eventually { outbox.visibleProblem(for: record.id)?.isEndedMoveWait == true })
            #expect(await computer.enqueues.map(\.id) == [record.id])
        }
    }

    @Test func aMovingSendFollowsTheAgentToAnotherComputer() async throws {
        let session = UUID().uuidString
        let first = SendMovedFleetComputer(id: "first", session: session)
        let second = SendMovedFleetComputer(id: "second", session: session)
        await second.setLocation("held_elsewhere", epoch: 1)
        await first.setSendReplies([.success(try sendReply("01-send-moving"))])
        let probe = SendMovedRetryProbe()
        let outbox = MessageOutbox(sleep: { await probe.schedule($0) })
        let home = HomeShellLiveCoordinator(client: first, fleetClients: [first, second], outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let store = SentMessageStore(directory: scratch())
        let record = try await queue("Across computers", session: session, computer: "first", outbox: outbox,
                                    store: store, sender: homeSender(home))
        try #require(await eventually { await probe.waits == [.seconds(5)] })
        #expect(outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove)
        #expect(await first.headReads == 0)
        await first.setLocation("held_elsewhere", epoch: 2)
        await second.setLocation("held_here", epoch: 2)
        try #require(await home.pollOnce())
        try #require(await eventually { await store.messages(forSession: session).first?.deliveredAt != nil })
        #expect(await first.enqueues.map(\.id) == [record.id])
        #expect(await second.enqueues == [.init(session: session, id: record.id, text: record.text)])
        #expect(await second.headReads == 1)
    }

    /// The computer that a Fonso moves to can be off for hours. Its messages wait as long as the move does, and nothing is sent
    /// meanwhile. With one paired computer the phone asks about the move only because of the refusal.
    @Test(arguments: ["stopped", "done"]) func aMessageWaitsAsLongAsTheMoveDoes(_ ending: String) async throws {
        let session = UUID().uuidString
        let first = SendMovedFleetComputer(id: "first", session: session)
        let second = SendMovedFleetComputer(id: "second", session: session)
        await second.setLocation("held_elsewhere", epoch: 1)
        await first.setSendReplies([.success(try sendReply("01-send-runner-moving"))])
        await first.setOpenMove(to: "Test VM", waitedMs: 3_600_000)
        let clock = SendMovedClock()
        let probe = SendMovedRetryProbe()
        let store = SentMessageStore(directory: scratch())
        let outbox = MessageOutbox(sleep: { await probe.schedule($0) }, now: { clock.now })
        let home = HomeShellLiveCoordinator(client: first, fleetClients: ending == "done" ? [first, second] : [first], outbox: outbox,
            sentMessages: store, routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let record = try await queue("For whoever has it then", session: session, computer: "first", outbox: outbox,
                                    store: store, sender: homeSender(home))
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
        let chat = try #require(home.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        try #require(await eventually { chat.openComputerMove?() != nil })

        for _ in 0..<3 {
            clock.advance(5 * 60 * 60)
            outbox.retryAllNow()
            try #require(await home.pollOnce())
        }
        let problem = try #require(chat.sendProblem(for: record))
        #expect(problem.kind == .waitingForAgentMove && problem.title == "Waiting for Test VM")
        #expect(problem.explanation == "Ada is moving to Test VM, which hasn't taken over yet. Your message goes out once the move is done.")
        #expect(await first.enqueues.map(\.id) == [record.id])

        await first.setOpenMove(to: nil, waitedMs: 0)
        if ending == "done" {
            await first.setLocation("held_elsewhere", epoch: 2)
            await second.setLocation("held_here", epoch: 2)
        }
        try #require(await home.pollOnce())
        try #require(await eventually { await store.messages(forSession: session).first?.deliveredAt != nil })
        #expect(await first.enqueues.map(\.id) == (ending == "done" ? [record.id] : [record.id, record.id]))
        #expect(await second.enqueues.map(\.id) == (ending == "done" ? [record.id] : []))
    }

    @Test(arguments: ["done", "aborted", "still-refused", "computer-move", "fleet-row-gone"])
    func harnessMoveWaitFollowsTheFleetRowWithoutChangingTheMessageID(_ ending: String) async throws {
        let old = UUID().uuidString
        let new = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "local", session: old)
        await computer.setHead(old, harness: "opencode2", publishInFleet: true)
        let sample = try HarnessMoveSamples.sample("fleet-status")
        let full = try #require(JSONSerialization.jsonObject(with: sample.replies[0]) as? [String: Any])
        let agents = try #require(full["agents"] as? [[String: Any]])
        var summary = try #require(agents.first?["switch"] as? [String: Any])
        let stuck = try HarnessMoveSamples.record("status-stuck-timed-out")
        summary["state"] = stuck.state
        if ending != "computer-move" { await computer.setHarnessMove(try HarnessMoveSamples.data(summary)) }

        let refusal = try sendReply("01-send-runner-moving")
        await computer.setSendReplies([.success(refusal)])
        let clock = SendMovedClock()
        let probe = SendMovedRetryProbe()
        let outbox = MessageOutbox(sleep: { await probe.schedule($0) }, now: { clock.now })
        let store = SentMessageStore(directory: scratch())
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox, sentMessages: store,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let record = try await queue("After the harness move", session: old, computer: "local", outbox: outbox,
                                     store: store, sender: homeSender(home))
        try #require(await eventually { await probe.waits.count == 1 })
        if ending == "computer-move" {
            clock.advance(30 * 60)
            outbox.retryAllNow()
            try #require(await eventually { outbox.visibleProblem(for: record.id)?.isEndedMoveWait == true })
            #expect(await computer.enqueues.map(\.id) == [record.id])
            return
        }

        clock.advance(90 * 60)
        outbox.retryAllNow()
        try #require(await eventually { await probe.waits.count == 2 })
        let problem = try #require(outbox.visibleProblem(for: record.id)).namingAgent("Ada")
        #expect(problem.kind == .waitingForAgentMove)
        #expect(problem.explanation == "Ada is moving. Your message goes out once the move is done.")
        #expect(await computer.enqueues.map(\.id) == [record.id])

        if ending == "done" { await computer.setHead(new, harness: "claude-code", publishInFleet: true) }
        if ending == "still-refused" { await computer.setSendReplies(Array(repeating: .success(refusal), count: 3)) }
        if ending == "fleet-row-gone" { await computer.depart() }
        await computer.setHarnessMove(nil)
        try #require(await home.pollOnce())
        if ending == "fleet-row-gone" {
            try #require(await eventually { outbox.visibleProblem(for: record.id)?.isEndedMoveWait == true })
            #expect(await computer.enqueues.map(\.id) == [record.id])
        } else if ending == "still-refused" {
            try #require(await eventually { await (computer.enqueues.count, probe.waits.count) == (2, 3) })
            clock.advance(30 * 60 - 1)
            outbox.retryAllNow()
            try #require(await eventually { await (computer.enqueues.count, probe.waits.count) == (3, 4) })
            #expect(outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove)
            clock.advance(1)
            outbox.retryAllNow()
            try #require(await eventually { outbox.visibleProblem(for: record.id)?.isEndedMoveWait == true })
            #expect(await computer.enqueues.map(\.id) == Array(repeating: record.id, count: 3))
        } else {
            let destination = ending == "done" ? new : old
            try #require(await eventually { await store.messages(forSession: destination).first?.deliveredAt != nil })
            #expect(await computer.enqueues.map(\.session) == [old, destination])
            #expect(await computer.enqueues.map(\.id) == [record.id, record.id])
        }
    }

    @Test(arguments: ["01-send-moving"] + SendMovedTests.runnerMovingSamples)
    func theOpenHeadMovesTheBubbleAndPreservesOrderAcrossAHarnessSwitch(_ sample: String) async throws {
        let outcome = try await decodeSend(sample)
        try #require(outcome == .agentMoving)
        let old = UUID().uuidString, new = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: old)
        // The first move retry sees the new head ahead of fleet.status.
        let moving = try sendReply(sample)
        await computer.setSendReplies([.success(moving)])
        let probe = SendMovedRetryProbe()
        let outbox = MessageOutbox(sleep: { await probe.schedule($0) })
        let store = SentMessageStore(directory: scratch())
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox, sentMessages: store,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let initialSender = try await homeSender(home)
        let first = await queue("first", session: old, computer: "first", outbox: outbox, store: store, sender: initialSender)
        try #require(await eventually { await probe.waits == [.seconds(5)] })
        let oldChat = try #require(home.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        try #require(oldChat.routeIsActive)
        let problem = try #require(outbox.visibleProblem(for: first.id)).namingAgent("Ada")
        #expect(problem.kind == .waitingForAgentMove)
        #expect(problem.explanation == "Ada is moving. Your message goes out once the move is done.")
        #expect(problem.detail == nil)
        #expect(!outbox.allowsSendingAgain(recordID: first.id))
        let second = await queue("second", session: old, computer: "first", outbox: outbox, store: store, sender: initialSender)
        let third = await queue("third", session: old, computer: "first", outbox: outbox, store: store, sender: initialSender)
        let window = try ChatScreenSupport.mountChat(oldChat)
        defer { window.isHidden = true; window.rootViewController = nil }
        await oldChat.sentReadTask?.value
        // The fixture queues directly; the composer normally draws these echoes when the person taps Send.
        oldChat.adoptStoredSent(await store.messages(forSession: old))
        oldChat.refreshScreen()
        #expect(oldChat.sentMessages.map(\.id).contains(first.id))
        let rowID = AlfonChatEntry.sentID(first.id)
        try #require(await ChatScreenSupport.eventually { oldChat.drawnRows.count { $0.id == rowID } == 1 })
        await computer.setHead(new, harness: "claude-code", publishInFleet: false)
        await computer.holdSend(true)
        outbox.retryAllNow()
        try #require(await eventually { await computer.enqueues.count == 2 })
        let newChat = try #require(home.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        #expect(newChat.session == new)
        #expect(!oldChat.sentMessages.contains { $0.id == first.id })
        #expect(await store.messages(forSession: old).map(\.id) == [second.id, third.id])
        #expect(await store.messages(forSession: new).map(\.id) == [first.id])
        window.rootViewController = newChat
        window.layoutIfNeeded()
        let oneWaitingBubble = await ChatScreenSupport.eventually { newChat.drawnRows.count { $0.id == rowID } == 1 }
        #expect(oneWaitingBubble)
        let fourth = await queue("fourth", session: new, computer: "first", outbox: outbox, store: store, sender: newChat.sender)
        await computer.holdSend(false)
        try #require(await eventually { !outbox.holds(recordID: fourth.id) })
        let enqueues = await computer.enqueues
        #expect(enqueues.map(\.id) == [first.id, first.id, second.id, third.id, fourth.id])
        #expect(enqueues.map(\.session) == [old, new, new, new, new])
        #expect(await computer.headReads == 1)
        #expect(await store.messages(forSession: old).isEmpty)
        #expect(oldChat.sentMessages.isEmpty)
        #expect(await store.messages(forSession: new).count == 4)
        for (index, record) in [first, second, third, fourth].enumerated() {
            computer.chat.put(.person(record.text, message: index + 3, id: record.id))
        }
        let rowIDs = [first, second, third, fourth].map { AlfonChatEntry.sentID($0.id) }
        try #require(await ChatScreenSupport.eventually {
            newChat.list.drawing.entries.count { $0.kind == .person } == 4
        })
        #expect(newChat.drawnRows.map(\.id).filter { rowIDs.contains($0) } == rowIDs)
    }

    @Test func aMoveThatRollsBackRetriesTheOriginalChatOnTheNormalInterval() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        await computer.setSendReplies([.success(try sendReply("01-send-moving"))])
        let sleep = HeldSleep()
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) })
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let store = SentMessageStore(directory: scratch())
        let record = try await queue("Rollback", session: session, computer: "first", outbox: outbox, store: store,
                                    sender: homeSender(home))
        try #require(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        #expect(await computer.enqueues.count == 1)
        await sleep.end(.seconds(5))
        try #require(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await computer.enqueues == Array(repeating: .init(session: session, id: record.id, text: record.text), count: 2))
        #expect(await computer.headReads == 1)
    }

    @Test func aHolderRefusalRefreshesTheLocationWithoutWaitingFiveSeconds() async throws {
        let session = UUID().uuidString
        let first = SendMovedFleetComputer(id: "first", session: session)
        let second = SendMovedFleetComputer(id: "0123456789abcdef0123456789abcdef", session: session)
        await second.setLocation("held_elsewhere", epoch: 1)
        await first.setSendReplies([.success(try sendReply("03-send-runner-moved"))])
        let probe = SendMovedRetryProbe()
        let outbox = MessageOutbox(sleep: { await probe.schedule($0) })
        let home = HomeShellLiveCoordinator(client: first, fleetClients: [first, second], outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let sender = try await homeSender(home)
        let previousReads = await second.locationReads
        await first.setLocation("held_elsewhere", epoch: 2)
        await second.setLocation("held_here", epoch: 2)
        let record = await queue("Already moved", session: session, computer: "first", outbox: outbox,
                                 store: SentMessageStore(directory: scratch()), sender: sender)
        try #require(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await second.locationReads > previousReads)
        #expect(await second.enqueues.map(\.id) == [record.id])
        #expect(await probe.waits.isEmpty)
    }

    @Test func aWaitWithNoOpenHeadDoesNotSendToTheLastAdvertisedChat() async throws {
        let old = UUID().uuidString, new = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: old)
        await computer.setSendReplies([.success(try sendReply("01-send-moving"))])
        let sleep = HeldSleep()
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) })
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let record = try await queue("Wait for a new head", session: old, computer: "first", outbox: outbox,
                                    store: SentMessageStore(directory: scratch()), sender: homeSender(home))
        try #require(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        await computer.closeHead()
        await sleep.end(.seconds(5))
        try #require(await eventually {
            let reads = await computer.headReads
            let waits = await sleep.waiting(for: .seconds(5))
            return reads == 1 && waits == 1
        })
        #expect(await computer.enqueues.map(\.session) == [old])
        #expect(outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove)

        await computer.setHead(new, harness: "claude-code", publishInFleet: true)
        try #require(await home.pollOnce())
        try #require(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await computer.enqueues.map(\.session) == [old, new])
    }

    @Test func anArchiveRefusalStopsAnExistingMoveWaitAndNeverResends() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        let archive = Data(#"{"code":"session_held_elsewhere","detail":{"archive":"0123456789abcdef0123456789abcdef"}}"#.utf8)
        await computer.setSendReplies([.success(try sendReply("01-send-moving")), .success(archive)])
        let probe = SendMovedRetryProbe()
        let persistence = OutboxPersistence(directory: scratch())
        let outbox = MessageOutbox(persistence: persistence, sleep: { await probe.schedule($0) })
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let store = SentMessageStore(directory: scratch())
        let record = try await queue("Archive", session: session, computer: "first", outbox: outbox, store: store,
                                    sender: homeSender(home))
        try #require(await eventually { await (computer.locationReads, probe.waits) == (1, [.seconds(5)]) })
        outbox.retryAllNow()
        try #require(await eventually { await persistence.loadAll().first?.message.phase == .held })
        let chat = try #require(home.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        let problem = try #require(chat.sendProblem(for: record))
        #expect(problem.isArchivedMove)
        #expect(problem.explanation == "Ada is archived.")
        #expect(chat.sendProblemActions(for: record, problem: problem).map(\.title) == ["Edit", "Delete"])
        outbox.agentChatChanged(SendMovedFleetComputer.agentID)
        outbox.retryAllNow()
        #expect(await outbox.takeForEditing(recordID: record.id)?.text == record.text)
        #expect(await computer.enqueues.map(\.id) == [record.id, record.id])
        #expect(await computer.locationReads == 1, "an archive's refusal says all that a location could")
    }

    @Test func reopeningContinuesAMoveWaitInTheSavedOrder() async throws {
        let old = UUID().uuidString, new = UUID().uuidString
        let store = SentMessageStore(directory: scratch())
        let persistence = OutboxPersistence(directory: scratch())
        let probe = SendMovedRetryProbe()
        let oldSender = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let firstRun = MessageOutbox(persistence: persistence, sleep: { await probe.schedule($0) })
        defer { firstRun.stop() }
        let first = await queue("first", session: old, computer: "first", outbox: firstRun, store: store, sender: oldSender)
        let second = await queue("second", session: old, computer: "first", outbox: firstRun, store: store, sender: oldSender)
        try #require(await eventually {
            let saved = await persistence.loadAll().map(\.message)
            return saved.count == 2 && saved.allSatisfy { $0.phase == .pending }
                && saved.contains { $0.recordID == first.id && $0.problem?.kind == .waitingForAgentMove }
        })
        firstRun.stop()

        let newSender = SendMovedSender(outcome: .delivered)
        let reopened = MessageOutbox(sleep: { await probe.schedule($0) })
        defer { reopened.stop() }
        await reopened.start(persistence: persistence, store: store) { _, _ in oldSender }
        #expect(reopened.visibleProblem(for: first.id)?.kind == .waitingForAgentMove)
        #expect(reopened.visibleProblem(for: second.id)?.kind == .waitingForAgentMove)
        reopened.followAgentChats(resolve: { id, _ in
            #expect(id == SendMovedFleetComputer.agentID)
            return .init(session: new, computer: "second", sender: newSender)
        }, refreshLocation: { _ in })
        try #require(await eventually { await store.messages(forSession: new).filter { $0.deliveredAt != nil }.count == 2 })
        #expect(await store.messages(forSession: old).isEmpty)
        #expect(await newSender.attempts.map(\.id) == [first.id, second.id])
        #expect(await oldSender.attempts.map(\.id) == [first.id])
    }

    @Test func anOlderHeldMovingEntryKeepsItsWordingAndActions() async throws {
        let session = UUID().uuidString
        let record = SentMessage(text: "Saved by an older build")
        let persistence = OutboxPersistence(directory: scratch())
        let problem = try #require(SendProblem.forOutcome(.agentMoving, at: record.sentAt))
        let saved = OutboxPersistence.Stored(recordID: record.id, session: session, text: record.text,
            createdAt: record.sentAt, attachments: [], phase: .held, problem: problem,
            mayHaveArrived: false, computer: "original", route: .occipital)
        try #require(await persistence.save(saved, attachments: []) != nil)
        let sender = SendMovedSender(outcome: .delivered)
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { _, _ in sender }
        let chat = AlfonChatViewController(agentLabel: "Ada", session: session, sender: sender,
            client: SendMovedFleetComputer(id: "original", session: session), harness: "opencode", levelWiring: .fixture(), outbox: outbox)
        let restored = try #require(chat.sendProblem(for: record))
        #expect(restored.explanation == "Ada is moving to another computer. Send it again once the move finishes.")
        #expect(chat.sendProblemActions(for: record, problem: restored).map(\.title) == ["Send again", "Edit", "Delete"])
        outbox.retryAllNow()
        #expect(await sender.attempts.isEmpty)
        #expect(await persistence.loadAll().first?.message.phase == .held)
    }

    @Test(arguments: [true, false])
    func reopeningAnOldMoveWaitDoesNotExpireBeforeTheFirstFleetSummary(stillMoving: Bool) async throws {
        let session = UUID().uuidString
        let agent = SendMovedFleetComputer.agentID
        let store = SentMessageStore(directory: scratch())
        let persistence = OutboxPersistence(directory: scratch())
        let clock = SendMovedClock()
        let sender = SendMovedSender(outcome: try await decodeSend("01-send-runner-moving"))
        let first = MessageOutbox(persistence: persistence, retryInterval: .seconds(3600), now: { clock.now })
        defer { first.stop() }
        let record = await queue("Waiting when the phone closed", session: session, computer: "first", outbox: first,
                                 store: store, sender: sender)
        try #require(await eventually {
            await persistence.loadAll().first?.message.problem?.kind == .waitingForAgentMove
        })
        first.stop()
        clock.advance(90 * 60)

        let probe = SendMovedRetryProbe()
        let reopened = MessageOutbox(sleep: { await probe.schedule($0) }, now: { clock.now })
        defer { reopened.stop() }
        reopened.followAgentChats(resolve: { _, _ in nil }, refreshLocation: { _ in })
        await reopened.start(persistence: persistence, store: store) { _, _ in sender }
        try #require(await eventually {
            let waiting = await !probe.waits.isEmpty
            return waiting || reopened.visibleProblem(for: record.id)?.isEndedMoveWait == true
        })
        try #require(reopened.visibleProblem(for: record.id)?.kind == .waitingForAgentMove)

        reopened.noteFleetMoves(visibleAgents: [agent], openMoves: stillMoving ? [agent] : [])
        reopened.retryAllNow()
        if stillMoving {
            try #require(await eventually { await probe.waits.count == 2 })
            #expect(reopened.visibleProblem(for: record.id)?.kind == .waitingForAgentMove)
        } else {
            try #require(await eventually { reopened.visibleProblem(for: record.id)?.isEndedMoveWait == true })
        }
        #expect(await sender.attempts.map(\.id) == [record.id])
    }

    @Test func anUncertainSendDoesNotFollowTheAgentOrTryAgain() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        await computer.setSendReplies([.failure(.disconnected)])
        await computer.holdSend(true)
        let clock = OutboxTestClock()
        let outbox = MessageOutbox(now: { clock.now })
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let store = SentMessageStore(directory: scratch())
        let record = try await queue("Uncertain", session: session, computer: "first", outbox: outbox, store: store,
                                    sender: homeSender(home))
        try #require(await eventually { await computer.enqueues.count == 1 })
        clock.now += MessageOutbox.resendWindow
        await computer.holdSend(false)
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .uncertain })
        let new = UUID().uuidString
        await computer.setHead(new, harness: "claude-code", publishInFleet: true)
        try #require(await home.pollOnce())
        outbox.retryAllNow()
        #expect(await computer.enqueues.map(\.id) == [record.id])
        #expect(await computer.headReads == 0)
        #expect(await store.messages(forSession: new).isEmpty)
        #expect(await store.messages(forSession: session).map(\.id) == [record.id])
    }

    @Test func aFailedRecordMoveDoesNotStopDispatch() async throws {
        let destination = SendMovedSender(outcome: .delivered)
        let moving = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let directory = scratch()
        try Data().write(to: directory)
        let store = SentMessageStore(directory: directory)
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        defer { outbox.stop() }
        outbox.followAgentChats(resolve: { _, _ in .init(session: "new", computer: "second", sender: destination) },
                                refreshLocation: { _ in })
        let record = await queue("Dispatch despite the echo failure", session: "old", computer: "first",
                                 outbox: outbox, store: store, sender: moving)
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
        outbox.retryAllNow()
        try #require(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await destination.attempts.map(\.id) == [record.id])
    }

    @Test func movingTheCohortKeepsAnEarlierHeldEchoReachableWithoutRetargetingIt() async throws {
        let persistence = OutboxPersistence(directory: scratch())
        let store = SentMessageStore(directory: scratch())
        let source = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let destination = SendMovedSender(outcome: .delivered)
        let held = SentMessage(text: "Old uncertain send")
        await store.append(held, forSession: "old")
        let saved = OutboxPersistence.Stored(recordID: held.id, session: "old", text: held.text, createdAt: held.sentAt,
            attachments: [], phase: .held,
            problem: .init(kind: .uncertain, title: "Delivery uncertain", explanation: "It may have arrived.", detail: nil, since: held.sentAt),
            mayHaveArrived: true, computer: "first", route: .occipital, lastAttemptRoute: .occipital,
            agentID: SendMovedFleetComputer.agentID, position: 1)
        try #require(await persistence.save(saved, attachments: []) != nil)
        let box = MessageOutbox(retryInterval: .seconds(3600))
        defer { box.stop() }
        await box.start(persistence: persistence, store: store) { _, _ in source }
        box.followAgentChats(resolve: { _, _ in .init(session: "new", computer: "second", sender: destination) },
                             refreshLocation: { _ in })
        let leader = await queue("Move the cohort", session: "old", computer: "first", outbox: box, store: store, sender: source)
        try #require(await eventually { box.visibleProblem(for: leader.id)?.kind == .waitingForAgentMove })
        box.retryAllNow()
        try #require(await eventually { !box.holds(recordID: leader.id) })
        let stillHeld = try #require(await persistence.loadAll().map(\.message).first { $0.recordID == held.id })
        #expect(stillHeld.session == "old" && stillHeld.computer == "first" && stillHeld.mayHaveArrived == true)
        #expect(box.visibleProblem(for: held.id)?.kind == .uncertain)
        #expect(await store.messages(forSession: "new").contains { $0.id == held.id })
        #expect(await store.messages(forSession: "old").isEmpty)
        #expect(await destination.attempts.map(\.id) == [leader.id])
        #expect(await box.takeForEditing(recordID: held.id)?.text == held.text)
    }

    @Test func savedLegacyPositionsStayInWrittenOrderAfterAnotherRestart() async throws {
        let persistence = OutboxPersistence(directory: scratch())
        let store = SentMessageStore(directory: scratch())
        let earlier = Date().addingTimeInterval(-120)
        for (index, id) in ["z-first", "a-second"].enumerated() {
            let created = earlier.addingTimeInterval(Double(index))
            let saved = OutboxPersistence.Stored(recordID: id, session: "old", text: id, createdAt: created,
                attachments: [], phase: .pending, problem: .waitingForMove(since: created), mayHaveArrived: false,
                computer: "first", route: .occipital, agentID: SendMovedFleetComputer.agentID, followsMove: true,
                moveSince: created)
            try #require(await persistence.save(saved, attachments: []) != nil)
        }
        let sender = SendMovedSender(outcome: .delivered)
        let box = MessageOutbox()
        await box.start(persistence: persistence, store: store) { _, _ in sender }
        try #require(await eventually {
            await persistence.loadAll().allSatisfy { ($0.message.position ?? 0) > 0 }
        })
        box.stop()
        let reopened = MessageOutbox()
        defer { reopened.stop() }
        await reopened.start(persistence: persistence, store: store) { _, _ in sender }
        reopened.followAgentChats(resolve: { _, _ in .init(session: "new", computer: "second", sender: sender) },
                                  refreshLocation: { _ in })
        try #require(await eventually { await sender.attempts.count == 2 })
        #expect(await sender.attempts.map(\.id) == ["z-first", "a-second"])
    }

    @Test(arguments: [0, 1, 2, 3]) func deletingAfterAnyRecordMoveWriteLeavesNoEcho(step: Int) async throws {
        let storeDirectory = scratch()
        let store = SentMessageStore(directory: storeDirectory)
        let persistence = OutboxPersistence(directory: scratch())
        let record = SentMessage(text: "Crash before or during a move")
        // The outbox record is saved first, then the destination copy, then the old copy is removed.
        if step < 3 { await store.append(record, forSession: "old") }
        if step >= 2 { await store.append(record, forSession: "new") }
        let saved = OutboxPersistence.Stored(recordID: record.id, session: step == 0 ? "old" : "new",
            text: record.text, createdAt: record.sentAt, attachments: [], phase: .pending,
            problem: .waitingForMove(since: record.sentAt), mayHaveArrived: false, computer: "first", route: .occipital,
            agentID: SendMovedFleetComputer.agentID, position: 1, recordSourceSession: step == 0 ? nil : "old", followsMove: true,
            moveSince: record.sentAt, previousRecordSessions: step == 0 ? nil : ["old"])
        try #require(await persistence.save(saved, attachments: []) != nil)
        let sender = SendMovedSender(outcome: .delivered)
        let first = MessageOutbox()
        await first.start(persistence: persistence, store: store) { _, _ in sender }
        try #require(await first.delete(recordID: record.id))
        first.stop()
        let reopened = MessageOutbox()
        defer { reopened.stop() }
        let restoredStore = SentMessageStore(directory: storeDirectory)
        await reopened.start(persistence: persistence, store: restoredStore) { _, _ in sender }
        #expect(!reopened.holds(recordID: record.id))
        #expect(await restoredStore.messages(forSession: "old").isEmpty)
        #expect(await restoredStore.messages(forSession: "new").isEmpty)
        #expect(await sender.attempts.isEmpty)
    }

    @Test(arguments: [false, true], [false, true]) func withdrawingWhileAResolverOrRecordMoveIsSuspended(
        edit: Bool, pauseTheRecordMove: Bool
    ) async throws {
        let pause = SendMoveBarrier()
        let persistence = OutboxPersistence(directory: scratch())
        let store = SentMessageStore(directory: scratch())
        if pauseTheRecordMove { await store.holdMove { await pause.wait() } }
        let moving = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let destination = SendMovedSender(outcome: .delivered)
        let outbox = MessageOutbox(persistence: persistence, retryInterval: .seconds(3600))
        defer { outbox.stop() }
        outbox.followAgentChats(resolve: { _, _ in
            if !pauseTheRecordMove { await pause.wait() }
            return .init(session: "new", computer: "first", sender: destination)
        }, refreshLocation: { _ in })
        let record = await queue("Withdraw these words", session: "old", computer: "first", outbox: outbox, store: store, sender: moving)
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
        outbox.retryAllNow()
        try #require(await eventually { await pause.entered })
        let withdraw = Task {
            if edit { return await outbox.takeForEditing(recordID: record.id)?.text == record.text }
            return await outbox.delete(recordID: record.id)
        }
        if pauseTheRecordMove {
            #expect(await eventually { await persistence.loadAll().first?.message.phase == .withdrawn })
        } else {
            #expect(await withdraw.value)
        }
        await pause.release()
        #expect(await withdraw.value)
        outbox.retryAllNow()
        #expect(await destination.attempts.isEmpty)
        #expect(await store.messages(forSession: "old").isEmpty)
        #expect(await store.messages(forSession: "new").isEmpty)
    }

    @Test func aRelocatedEntryWinsAdmissionOverASuspendedDestinationSender() async throws {
        let store = SentMessageStore(directory: scratch())
        let moving = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let resolution = SendMoveBarrier(), firstSend = SendMoveBarrier()
        let wire = MoveOrderingWire(firstSend: firstSend)
        let tagged = MoveOrderingSender(wire: wire, resolveGate: nil)
        let untagged = MoveOrderingSender(wire: wire, resolveGate: resolution)
        let box = MessageOutbox(retryInterval: .seconds(3600))
        defer { box.stop() }
        box.followAgentChats(resolve: { _, _ in .init(session: "destination", computer: "first", sender: tagged) },
                             refreshLocation: { _ in })
        let leader = await queue("Older moved message", session: "old", computer: "first", outbox: box, store: store, sender: moving)
        try #require(await eventually { box.visibleProblem(for: leader.id)?.kind == .waitingForAgentMove })
        let later = SentMessage(text: "Later untagged message")
        box.enqueue(record: later, session: "destination", computer: "first", attachments: [], sender: untagged,
                    store: store, route: .occipital)
        try #require(await eventually { await resolution.entered })
        box.retryAllNow()
        try #require(await eventually { await store.messages(forSession: "destination").contains { $0.id == leader.id } })
        await resolution.release()
        try #require(await eventually { await firstSend.entered })
        #expect(await wire.ids == [leader.id])
        await firstSend.release()
        try #require(await eventually { !box.holds(recordID: later.id) })
        #expect(await wire.ids == [leader.id, later.id])
        #expect(await wire.maxConcurrent == 1)
    }

    @Test func aPublishedBindingSendsWithoutWaitingForARecheckOrRebuildingTheChat() async throws {
        let session = UUID().uuidString
        let computer = SendMovedFleetComputer(id: "first", session: session)
        await computer.setSendReplies([.success(try sendReply("01-send-moving"))])
        let clock = SendMovedClock()
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let store = SentMessageStore(directory: scratch())
        let home = HomeShellLiveCoordinator(client: computer, outbox: outbox, sentMessages: store,
            routeRegistry: SessionRouteRegistry(), fleetCache: nil, now: { clock.now })
        defer { home.stopPolling(); home.stopWatches(); outbox.stop() }
        try #require(await home.pollOnce())
        let record = try await queue("Rollback while rechecking", session: session, computer: "first", outbox: outbox,
                                    store: store, sender: homeSender(home))
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
        let open = try #require(home.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        open.loadViewIfNeeded()
        try #require(open.routeIsActive)
        let earlierReads = await computer.routeReads
        await computer.holdRouteLookup(true)
        clock.advance(61)
        try #require(await home.pollOnce())
        try #require(await eventually { await computer.routeReads > earlierReads })
        outbox.retryAllNow()
        let sentBeforeRecheckReturns = await eventually { !outbox.holds(recordID: record.id) }
        #expect(sentBeforeRecheckReturns)
        #expect(home.chatController(for: SendMovedFleetComputer.agentID) === open)
        #expect(open.routeIsActive)
        await computer.holdRouteLookup(false)
    }

    @Test func waitingBubbleAndCardRenderWithoutCutTextAtBothSizes() async throws {
        let session = UUID().uuidString
        let store = SentMessageStore(directory: scratch())
        let sender = SendMovedSender(outcome: try await decodeSend("01-send-moving"))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let record = await queue("Please take a look at this.", session: session, computer: "first", outbox: outbox,
                                 store: store, sender: sender)
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .waitingForAgentMove })
        let chat = AlfonChatViewController(agentLabel: "Ada", session: session, sender: sender,
            client: SendMovedFleetComputer(id: "first", session: session), harness: "opencode", levelWiring: .fixture(), store: store, outbox: outbox)
        let problem = try #require(chat.sendProblem(for: record))
        let text = "Ada is moving. Your message goes out once the move is done."
        #expect(problem.explanation == text)
        let actions = chat.sendProblemActions(for: record, problem: problem)
        #expect(actions.map(\.title) == ["Edit", "Delete"])
        #expect(!outbox.allowsSendingAgain(recordID: record.id))
        let entry = AlfonChatEntry.sent(chat.withOutboxStanding(record))

        let folder = try TestRenders.folder("waiting-send")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: scene.screen.bounds.size)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            for (category, size) in [(UIContentSizeCategory.large, "default"), (.accessibilityExtraExtraExtraLarge, "axxxl")] {
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = category
                let canvas = UIViewController()
                canvas.view.backgroundColor = AgentPagePalette.UIColors.paper
                window.rootViewController = canvas
                window.makeKeyAndVisible()
                let width = window.bounds.width
                let height = TranscriptRowView.height(entry: entry, width: width, runOutcomeSize: category)
                #expect(TranscriptRowView.height(entry: .sent(record), width: width, runOutcomeSize: category) == height)
                let card = SendProblemCard(problem: problem, note: nil, actions: actions)
                let cardSize = card.measuredSize(category: category)
                // Show the whole scrollable card and the mark in the same picture.
                window.frame.size.height = max(scene.screen.bounds.height, ceil(cardSize.height + height + 48))
                card.frame = CGRect(origin: CGPoint(x: (width - cardSize.width) / 2, y: 24), size: cardSize)
                card.backgroundColor = .secondarySystemBackground
                card.layer.cornerRadius = 16
                card.clipsToBounds = true
                canvas.view.addSubview(card)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: card.frame.maxY + 12, width: width, height: height))
                row.render(entry: entry) { _ in }
                canvas.view.addSubview(row)
                window.layoutIfNeeded()
                card.layoutIfNeeded()
                row.layoutIfNeeded()
                let mark = try #require(row.subviews.compactMap { $0 as? SendProblemMarkButton }.first)
                #expect(mark.accessibilityLabel == text)
                #expect(window.bounds.contains(row.frame))
                let cut = UIKitComparison.truncations(in: window)
                #expect(cut.isEmpty, "\(appearance)/\(size): \(cut.map(\.description))")
                if let folder {
                    try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("\(appearance)-\(size).png"))
                }
            }
        }
        #expect(await outbox.takeForEditing(recordID: record.id)?.text == record.text)
        #expect(!outbox.holds(recordID: record.id))
    }

    private func queue(_ text: String, session: String, computer: String, outbox: MessageOutbox,
                       store: SentMessageStore, sender: any AlfonChatSender = SendMovedSender(outcome: .delivered)) async -> SentMessage {
        let record = SentMessage(text: text)
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: computer, attachments: [],
                       sender: sender, store: store, route: .occipital, agentID: SendMovedFleetComputer.agentID)
        return record
    }

    private func homeSender(_ home: HomeShellLiveCoordinator) async throws -> any AlfonChatSender {
        let chat = try #require(home.chatController(for: SendMovedFleetComputer.agentID) as? AlfonChatViewController)
        try #require(await eventually { await chat.sender.resolvedSender() != nil })
        return chat.sender
    }
}

private actor SendMovedRetryProbe {
    private(set) var waits: [Duration] = []
    func schedule(_ duration: Duration) async {
        waits.append(duration)
        try? await Task.sleep(for: .seconds(60))
    }
}

private actor SendMoveBarrier {
    private(set) var entered = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        if !released { await withCheckedContinuation { continuation = $0 } }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private final class SendMovedClock: Sendable {
    private let value = Mutex(Date())
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private actor MoveOrderingWire {
    let firstSend: SendMoveBarrier
    private(set) var ids: [String] = []
    private var active = 0
    private(set) var maxConcurrent = 0

    init(firstSend: SendMoveBarrier) { self.firstSend = firstSend }

    func send(_ id: String) async {
        ids.append(id)
        active += 1
        maxConcurrent = max(maxConcurrent, active)
        if ids.count == 1 { await firstSend.wait() }
        active -= 1
    }
}

private struct MoveOrderingSender: AlfonChatSender {
    let wire: MoveOrderingWire
    let resolveGate: SendMoveBarrier?

    func availability() async -> AlfonChatAvailability { .available }
    func resolvedSender() async -> ResolvedChatSender? {
        await resolveGate?.wait()
        return .init(route: .occipital, sender: self)
    }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        await wire.send(clientMessageID)
        return .delivered
    }
}

private actor SendMovedSender: AlfonChatSender {
    struct Attempt: Sendable {
        let id: String
        let text: String
        let photos: [Data]
    }

    let outcome: EnqueueMessageOutcome
    private(set) var attempts: [Attempt] = []

    init(outcome: EnqueueMessageOutcome) { self.outcome = outcome }

    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        attempts.append(.init(id: clientMessageID, text: text, photos: attachments.map(\.data)))
        return outcome
    }
}

private struct RecordedSendRefusal: ManagementClient {
    let body: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == "session.enqueue_user_message")
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}

private actor SendMovedFleetComputer: ModuleRoutingClient {
    static let agentID = "agent_send_moved"
    nonisolated let computerID: String?
    nonisolated let chat = ChatListComputer([.passage("A held row", message: 2), .chat(isWorking: false)])
    private var session: String
    private var harness = "opencode"
    private var head: (session: String, harness: String)?
    private var location = "held_here"
    private var epoch = 1
    private(set) var locationReads = 0
    private(set) var routeReads = 0
    private(set) var headReads = 0
    struct Enqueue: Equatable, Sendable {
        let session: String
        let id: String
        let text: String
    }
    private var sendReplies: [Result<Data, FedFailure>] = []
    private(set) var enqueues: [Enqueue] = []
    private var sendHeld = false
    private var detailsRefusal: Data?
    private var routeLookupHeld = false
    private var present = true
    private var harnessMove: Data?
    private var openMove: (peer: String, waitedMs: Int)?

    init(id: String, session: String) {
        computerID = id
        self.session = session
        head = (session, "opencode")
    }

    func setLocation(_ status: String, epoch: Int) { location = status; self.epoch = epoch }
    func setReadRefusal(_ data: Data, details: Bool = false) {
        if details {
            detailsRefusal = data
        } else {
            chat.answer(.sessionChatRead) { _ in
                try FedManagementClient.decodeReply(body: data, method: FedOperation.sessionChatRead.rawValue)
            }
        }
    }
    func holdRouteLookup(_ held: Bool) { routeLookupHeld = held }
    func setSendReplies(_ replies: [Result<Data, FedFailure>]) { sendReplies = replies }
    func holdSend(_ held: Bool) { sendHeld = held }
    func closeHead() { head = nil }
    func depart() { present = false }
    func setHarnessMove(_ data: Data?) { harnessMove = data }
    func setOpenMove(to peer: String?, waitedMs: Int) { openMove = peer.map { ($0, waitedMs) } }
    func setHead(_ new: String, harness: String, publishInFleet: Bool) {
        head = (new, harness)
        if publishInFleet {
            session = new
            self.harness = harness
        }
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await call(method: method, params: params)
    }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        if method == FedOperation.sessionChatWatch.rawValue { return try await chat.watch(method: method, params: params) }
        throw URLError(.unsupportedURL)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            guard present else { return FleetTestReplies.half([], method: method) }
            if method == FedOperation.fleetStatus.rawValue, let harnessMove {
                return FleetTestReplies.data(["token": "core-with-harness-move", "unchanged": false, "agents": [[
                    "agentId": Self.agentID, "residence": ["harness": harness, "state": "active", "session": session],
                    "switch": try JSONSerialization.jsonObject(with: harnessMove),
                ]]])
            }
            return FleetTestReplies.half([[
                "agentId": Self.agentID, "displayName": "Ada",
                "residence": ["harness": harness, "state": "active", "session": session],
            ]], method: method)
        case FedOperation.agentWhereMany.rawValue:
            locationReads += 1
            #expect((params["agentIds"] as? [String])?.contains(Self.agentID) == true)
            var answer: [String: Any] = ["agentId": Self.agentID, "known": true, "status": location, "epoch": epoch, "stale": false]
            if let openMove {
                answer["moving"] = ["side": "source", "status": "waiting_for_target", "step": "published",
                                    "peerName": openMove.peer, "waitingMs": openMove.waitedMs] as [String: Any]
            }
            return FleetTestReplies.data(["agents": [answer]])
        case FedOperation.agentSessionForHarness.rawValue:
            routeReads += 1
            while routeLookupHeld { try await Task.sleep(for: .milliseconds(10)) }
            let wanted = params["harness"] as? String
            if let head, wanted == head.harness {
                return FleetTestReplies.data([
                    "agentId": Self.agentID, "harness": head.harness, "session": head.session, "runner": "broca",
                ])
            }
            return FleetTestReplies.data([
                "agentId": Self.agentID, "harness": harness, "session": session, "runner": "broca",
            ])
        case FedOperation.agentSessions.rawValue:
            headReads += 1
            #expect(params["agent_id"] as? String == Self.agentID)
            #expect(params["open"] as? Bool == true)
            return FleetTestReplies.data(["sessions": head.map { [["session": $0.session, "harness": $0.harness]] } ?? []])
        case FedOperation.sessionEnqueueUserMessage.rawValue:
            enqueues.append(Enqueue(session: params["session"] as? String ?? "", id: params["clientMessageId"] as? String ?? "",
                                    text: params["text"] as? String ?? ""))
            let reply = sendReplies.isEmpty ? .success(Data(#"{"result":{"ok":true}}"#.utf8)) : sendReplies.removeFirst()
            while sendHeld, sendReplies.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            return try FedManagementClient.decodeReply(body: reply.get(), method: method)
        case FedOperation.agentAvatarRead.rawValue: return Data(#"{"avatars":[]}"#.utf8)
        case FedOperation.sessionChatRead.rawValue: return try await chat.call(method: method, params: params)
        case FedOperation.sessionDetails.rawValue:
            if let detailsRefusal { return try FedManagementClient.decodeReply(body: detailsRefusal, method: method) }
            return Data("{}".utf8)
        default: return Data("{}".utf8)
        }
    }

}
