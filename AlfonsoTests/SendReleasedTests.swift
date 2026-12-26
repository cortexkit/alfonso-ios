import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct SendReleasedTests: AsyncPredicateTestWaits {
    @Test func recordedRefusalKeepsTheWordsAndNeverResends() async throws {
        let session = "ses_head"
        let record = SentMessage(id: "c-released", text: "Is the release ready?")
        let store = SentMessageStore(directory: scratch())
        let persistence = OutboxPersistence(directory: scratch())
        let uploads = ChatUploadStore(root: scratch())
        let client = try ReleasedSendClient(sample: "01-send-released")
        let sender = ReleasedSendSender(upload: .init(client: client, store: uploads, sentStore: store), session: session)
        let now = Date(timeIntervalSince1970: 1_795_394_200)
        let retryInterval: Duration = .milliseconds(20)
        let first = MessageOutbox(persistence: persistence, uploadStore: uploads, retryInterval: retryInterval, now: { now })
        defer { first.stop() }
        await store.append(record, forSession: session)
        first.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().first?.message.phase == .held })

        let problem = try #require(first.visibleProblem(for: record.id))
        let end = Date(timeIntervalSince1970: 1_795_394_242.735)
        let time = SendProblem.accountTime(end, now: now)
        #expect(problem.title == "Couldn't be sent")
        #expect(problem.explanation == "This chat is ending. It takes no new messages and is deleted at \(time).")
        #expect(problem.detail == nil)
        let chat = AlfonChatViewController(agentLabel: "Ada", session: session, sender: sender,
            client: client, harness: "broca", levelWiring: .fixture(), store: store, outbox: first, sessionRoute: .occipital)
        #expect(chat.sendProblemActions(for: record, problem: problem).map(\.title) == ["Edit", "Delete"])
        #expect(!first.allowsSendingAgain(recordID: record.id))
        await firstRetryCadence(retryInterval)
        #expect(await sender.attempts == [record.id])
        first.stop()

        let restored = MessageOutbox(persistence: persistence, uploadStore: uploads, retryInterval: retryInterval, now: { now })
        defer { restored.stop() }
        await restored.start(persistence: persistence, makeSender: { _, _ in sender })
        #expect(restored.visibleProblem(for: record.id) == problem)
        #expect(!restored.allowsSendingAgain(recordID: record.id))
        #expect(!restored.canSendHeldAgain(record))
        restored.sendAgain(recordID: record.id)
        #expect(await restored.sendHeldAgain(record: record, session: session, computer: nil, sender: sender, store: store) == nil)
        restored.tryNow(recordID: record.id)
        restored.retryAllNow()
        restored.networkPathChanged(satisfied: true)
        await firstRetryCadence(retryInterval)
        #expect(await sender.attempts == [record.id])
        let edit = try #require(await restored.takeForEditing(recordID: record.id))
        #expect(edit.text == record.text)
    }

    @Test func recordedRefusalWithoutTimeOmitsIt() throws {
        let problem = try decodeProblem(ReleasedSendClient(sample: "02-send-released-no-time").body)
        #expect(problem.title == "Couldn't be sent")
        #expect(problem.explanation == "This chat is ending. It takes no new messages.")
        #expect(problem.detail == nil)
    }

    @Test(arguments: ["0", "-1", "123.5", "\"1795394242735\"", "true", "null"])
    func invalidDeletionTimesUseTheNoTimeCopy(_ value: String) throws {
        let body = Data("""
            {"code":"session_released","message":"This wording must never appear.","detail":{"deleteAfterMs":\(value)}}
            """.utf8)
        let problem = try decodeProblem(body)
        #expect(problem.explanation == "This chat is ending. It takes no new messages.")
        #expect(problem.detail == nil)
    }

    @Test func rendersReleasedChatAt402PointsInLightAndDark() throws {
        let client = try ReleasedSendClient(sample: "01-send-released")
        let problem = try decodeProblem(client.body)
        let store = SentMessageStore(directory: scratch())
        let sender = ReleasedSendSender(upload: .init(client: client, sentStore: store), session: "ses_head")
        let chat = AlfonChatViewController(agentLabel: "Ada", session: "ses_head", sender: sender,
            client: client, harness: "broca", levelWiring: .fixture(), store: store, outbox: MessageOutbox(), sessionRoute: .occipital)
        var record = SentMessage(text: "Is the release ready?")
        record.outboxStanding = .init(problem: problem, provablyUnsent: true)
        let entry = AlfonChatEntry.sent(record)
        let folder = try TestRenders.folder("send-released")
        let width: CGFloat = 402
        let height = TranscriptRowView.height(entry: entry, width: width)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let card = SendProblemCard(problem: problem, note: nil, actions: chat.sendProblemActions(for: record, problem: problem))
            let host = SendProblemCardHost(card: card)
            host.overrideUserInterfaceStyle = style
            let size = card.sizeThatFits(CGSize(width: SendProblemCard.width, height: .greatestFiniteMagnitude))
            let canvas = UIView(frame: CGRect(x: 0, y: 0, width: width, height: height + size.height + 32))
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 12, width: width, height: height))
            row.render(entry: entry) { _ in }
            canvas.addSubview(row)
            host.view.frame = CGRect(origin: CGPoint(x: (width - size.width) / 2, y: height + 20), size: size)
            host.view.backgroundColor = .secondarySystemBackground
            host.view.layer.cornerRadius = 16
            host.view.clipsToBounds = true
            canvas.addSubview(host.view)
            let image = ComponentSnapshots.render(canvas, style: style, margin: 0, scale: 3)
            #expect(image.size.width == width)
            let file = "session-released-\(style == .light ? "light" : "dark").png"
            let data = try #require(image.pngData())
            if let folder { try data.write(to: folder.appendingPathComponent(file)) }
        }
    }

    private func decodeProblem(_ body: Data) throws -> SendProblem {
        let error = try #require(throws: ManagementCallError.self) {
            _ = try FedManagementClient.decodeReply(body: body, method: "session.enqueue_user_message")
        }
        return SendProblem.forError(error, phoneIsOnline: true, at: Date(timeIntervalSince1970: 1_795_394_200))
    }

    private func firstRetryCadence(_ interval: Duration) async {
        try? await Task.sleep(for: interval * 3)
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("send-released-\(UUID())")
    }
}

private actor ReleasedSendSender: AlfonChatSender {
    let upload: PromptUploadSend
    let session: String
    private(set) var attempts: [String] = []

    init(upload: PromptUploadSend, session: String) {
        self.upload = upload
        self.session = session
    }

    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        attempts.append(clientMessageID)
        return try await upload.send(session: session, harness: "broca", text: text, attachments: attachments, messageID: clientMessageID)
    }
}

private struct ReleasedSendClient: ManagementClient {
    let body: Data

    init(sample: String) throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-send-released-v1")
        body = try Data(contentsOf: folder.appendingPathComponent(sample + ".json"))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == "session.enqueue_user_message")
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}
