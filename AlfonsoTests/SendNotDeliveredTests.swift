import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

private enum NotDeliveredSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-send-not-delivered-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        return envelope["result"] as? [String: Any] ?? envelope
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension SendNotDeliveredTests {
    @Test func sendAgainAfterRefusalAndRelaunchSendsTheOriginalWordsOnceUnderANewId() async throws {
        let params = try #require(NotDeliveredSamples.object("01-send-refused.request.json")["params"] as? [String: Any])
        let record = SentMessage(id: try #require(params["clientMessageId"] as? String),
                                 text: try #require(params["text"] as? String))
        let store = SentMessageStore(directory: directory())
        let persistence = OutboxPersistence(directory: directory())
        let sender = try NotDeliveredSender()
        await store.append(record, forSession: "s")
        let first = MessageOutbox(persistence: persistence)
        defer { first.stop() }
        first.enqueue(record: record, session: "s", computer: nil, attachments: [], sender: sender, store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().contains { $0.message.phase == .held } })
        first.stop()

        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        #expect(outbox.visibleProblem(for: record.id)?.kind.rawValue == "notDelivered")
        #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
        #expect(!outbox.allowsSendingAgain(recordID: record.id))
        outbox.sendAgain(recordID: record.id)
        outbox.tryNow(recordID: record.id)
        outbox.retryAllNow()
        outbox.networkPathChanged(satisfied: true)
        #expect(outbox.holds(recordID: record.id))
        var visible = record
        visible.outboxStanding = outbox.standing(for: record.id)
        let drawn = try await ChatScreenSupport.drawnRows(
            [], sent: [visible], outbox: outbox, session: "s",
            until: { chat in chat.drawnRows.contains { entry in
                if case .sent = entry { return true }
                return false
            } })
        #expect(drawn.filter { $0.sentRecord != nil } == [.sent(visible)])
        #expect(outbox.canSendHeldAgain(record))
        let controller = AlfonChatViewController(agentLabel: "Ada", session: "s", sender: sender,
            client: ChatListComputer([.chat(isWorking: false)]), harness: "opencode2", levelWiring: .fixture(),
            store: store, outbox: outbox, sessionRoute: .occipital)
        let problem = try #require(outbox.visibleProblem(for: record.id)).namingAgent("Ada")
        let actions = controller.sendProblemActions(for: record, problem: problem)
        #expect(actions.map(\.title) == ["Send again", "Delete"])
        try #require(actions.first).perform()
        try #require(await eventually { await store.messages(forSession: "s").count == 2 })
        let replacement = try #require(await store.messages(forSession: "s").last)
        #expect(replacement.id != record.id)
        #expect(replacement.text == "Deploy it to staging.")
        try #require(await eventually { await sender.attempts.count == 2 })
        #expect(await sender.attempts.map(\.id) == [record.id, replacement.id])
        #expect(await sender.attempts.map(\.text) == ["Deploy it to staging.", "Deploy it to staging."])
        #expect(!outbox.holds(recordID: record.id))
        #expect(!outbox.canSendHeldAgain(record))
        #expect(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store) == nil)
        #expect(await sender.attempts.filter { $0.id == record.id }.count == 1)
    }

    @Test func queuedSampleSendAgainUsesANewIdAndNeverSchedulesAnAccountWait() async throws {
        let held = ChatTranscriptFixture.queuedSends(from: try NotDeliveredSamples.object("02-newest-page.json"))
        let receipt = try #require(held.entries.first)
        let record = SentMessage(id: receipt.clientMessageId, text: "Keep these original words.")
        let persistence = OutboxPersistence(directory: directory())
        let store = SentMessageStore(directory: directory())
        await store.append(record, forSession: "s")
        await persistence.save(.init(recordID: record.id, session: "s", text: record.text, createdAt: Date(),
            attachments: [], phase: .accepted, problem: nil, mayHaveArrived: false, route: .occipital, seenHeld: true), attachments: [])
        let sender = try NotDeliveredSender()
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        outbox.reconcileAccountWaits(session: "s", held: held, records: [record], storedIDs: [], computer: nil, sender: sender, store: store)
        outbox.retryAllNow()
        #expect(await sender.attempts.isEmpty)
        let records = try #require(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store))
        let replacement = try #require(records.last)
        try #require(await eventually { await sender.attempts.count == 1 })
        #expect(replacement.id != record.id)
        #expect(await sender.attempts.map(\.id) == [replacement.id])
        #expect(await sender.attempts.first?.text == record.text)
        #expect(!outbox.canSendHeldAgain(record))
    }

    @Test func notDeliveredCardRendersInLightAndDark() throws {
        let outcome = EnqueueMessageOutcome(reply: try NotDeliveredSamples.object("01-send-refused.json"))
        let problem = try #require(SendProblem.forOutcome(outcome, at: .distantPast)).namingAgent("Ada")
        let actions = SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: true)
        try #require(actions == [.sendAgain, .delete])
        let cardActions: [SendProblemCard.Action] = [
            .init(id: "again", title: "Send again", role: nil, isProminent: false) {},
            .init(id: "delete", title: "Delete", role: .destructive, isProminent: false) {},
        ]
        let folder = try TestRenders.folder("send-not-delivered")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let card = SendProblemCard(problem: problem, note: nil, actions: cardActions)
            let host = SendProblemCardHost(card: card)
            host.overrideUserInterfaceStyle = style
            let size = card.sizeThatFits(CGSize(width: SendProblemCard.width, height: .greatestFiniteMagnitude))
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.backgroundColor = .secondarySystemBackground
            host.view.layer.cornerRadius = 16
            host.view.clipsToBounds = true
            let image = ComponentSnapshots.render(host.view, style: style, margin: 12, scale: 3)
            let data = try #require(image.pngData())
            if let folder {
                let path = folder.appendingPathComponent(style == .light ? "01-card-light.png" : "01-card-dark.png")
                try data.write(to: path)
                print("not-delivered card render: \(path.path)")
            }
        }
    }

    @Test func refusedAttachmentReplacementSurvivesTerminationAfterTheNewIdWasSaved() async throws {
        let storeRoot = directory()
        let store = SentMessageStore(directory: storeRoot)
        let persistence = OutboxPersistence(directory: directory())
        let sender = try NotDeliveredSender()
        let attachment = MessageAttachment(mime: "application/pdf", filename: "notes.pdf", data: Data("original bytes".utf8))
        let record = SentMessage(text: "Please read these notes.", attachments: [
            SentAttachment(filename: attachment.filename, mime: attachment.mime, encodedByteCount: attachment.data.count, thumbnail: nil)
        ])
        await store.append(record, forSession: "s")
        let first = MessageOutbox(persistence: persistence)
        defer { first.stop() }
        first.enqueue(record: record, session: "s", computer: nil, attachments: [attachment], sender: sender, store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().contains { $0.message.phase == .held } })
        first.stopAfterSavingHeldReplacement = { true }
        let saved = try #require(await first.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store))
        let replacement = try #require(saved.last)
        #expect(replacement.id != record.id)
        #expect(await sender.attempts.count == 1)
        first.stop()

        let disk = SentMessageStore(directory: storeRoot)
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        let records = await disk.messages(forSession: "s")
        outbox.reconcileAccountWaits(session: "s", held: .init(), records: records, storedIDs: [], computer: nil, sender: sender, store: disk)
        try #require(await eventually { await sender.attempts.count == 2 })
        #expect(await sender.attempts.map(\.id) == [record.id, replacement.id])
        #expect(await sender.attempts.last?.text == record.text)
        #expect(await sender.attempts.last?.attachments.first?.data == attachment.data)
        #expect(await sender.attempts.filter { $0.id == record.id }.count == 1)
    }
}

private actor NotDeliveredSender: AlfonChatSender {
    struct Attempt: Sendable {
        let id: String
        let text: String
        let attachments: [MessageAttachment]
    }
    let refusal: EnqueueMessageOutcome
    private(set) var attempts: [Attempt] = []

    init() throws {
        refusal = EnqueueMessageOutcome(reply: try NotDeliveredSamples.object("01-send-refused.json"))
    }

    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        attempts.append(.init(id: clientMessageID, text: text, attachments: attachments))
        return attempts.count == 1 ? refusal : .delivered
    }
}

@MainActor @Suite(.serialized)
struct SendNotDeliveredTests: AsyncPredicateTestWaits {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("not-delivered-\(UUID())")
    }

    @Test func recordedRefusalRequiresANewMessageAction() throws {
        let outcome = EnqueueMessageOutcome(reply: try NotDeliveredSamples.object("01-send-refused.json"))
        let problem = try #require(SendProblem.forOutcome(outcome, at: .distantPast))
        #expect(problem.kind.rawValue == "notDelivered")
        #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: true) == [.sendAgain, .delete])
    }

    @Test func producerFilesMatchPinnedManifest() throws {
        let manifest = try NotDeliveredSamples.data("SHA256SUMS")
        #expect(NotDeliveredSamples.digest(manifest) == "530c49aa3a6365d1d698c2157232120e1074f93c47d1e7efc2ea3fbef0bffefb")
        #expect(NotDeliveredSamples.digest(try NotDeliveredSamples.data("README.md")) == "54f9847aec1c4d8b739e0532383870e27745d8613c3630bcf0f36dd13b900687")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(NotDeliveredSamples.digest(try NotDeliveredSamples.data(String(fields[1]))) == String(fields[0]))
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: NotDeliveredSamples.folder.path))
            == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @Test func directRefusalOffersANewMessageInsteadOfEditingOrRetryingTheOldId() throws {
        let outcome = EnqueueMessageOutcome(reply: try NotDeliveredSamples.object("01-send-refused.json"))
        let problem = try #require(SendProblem.forOutcome(outcome, at: .distantPast)).namingAgent("Ada")
        #expect(problem.kind.rawValue == "notDelivered")
        #expect(problem.title == "Didn't reach Ada")
        #expect(problem.explanation == "The message didn't reach Ada. Nothing ran. Send again sends the same words as a new message.")
        #expect(problem.detail == nil)
        #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: true) == [.sendAgain, .delete])
        #expect(SendProblemMarkButton(problem: problem).tintColor == PaperPalette.amber)
        #expect(try JSONDecoder().decode(SendProblem.self, from: JSONEncoder().encode(problem)) == problem)
        #expect(SendProblem.forOutcome(EnqueueMessageOutcome(reply: ["ok": false, "code": "not_sent"]), at: .distantPast)?.kind == .waiting)
    }

    @Test func receiptKeepsOpenReasonsAndUsesTheExistingUnsentLine() throws {
        let held = ChatTranscriptFixture.queuedSends(from: try NotDeliveredSamples.object("02-newest-page.json"))
        let receipt = try #require(held.entries.first)
        #expect(receipt.state == "unsent")
        #expect(receipt.reason == "handover_failed")
        #expect(receipt.runnerCode == "provider_error")
        #expect(receipt.retryAfterMs == nil)
        #expect(receipt.accountRetryAt() == nil)
        let expected = HeldSendPresentation(text: "Didn't reach Ada", canSendAgain: true, isUnsent: true)
        #expect(held.presentation(for: receipt.clientMessageId, agentName: "Ada", storedIDs: [], retried: []) == expected)
        var future = try NotDeliveredSamples.object("02-newest-page.json")
        var entries = try #require(future["queuedSends"] as? [[String: Any]])
        entries[0]["reason"] = "future_private_reason"
        entries[0]["runnerCode"] = "future_private_code"
        future["queuedSends"] = entries
        let unknown = ChatTranscriptFixture.queuedSends(from: future)
        #expect(unknown.entries.first?.reason == "future_private_reason")
        #expect(unknown.entries.first?.runnerCode == "future_private_code")
        #expect(unknown.presentation(for: receipt.clientMessageId, agentName: "Ada", storedIDs: [], retried: []) == expected)
        #expect(unknown.entries.first?.accountRetryAt() == nil)
    }
}
