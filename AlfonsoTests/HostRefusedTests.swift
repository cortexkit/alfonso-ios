import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

private enum HostRefusedSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-send-host-refused-v2")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        return envelope["result"] as? [String: Any] ?? envelope
    }
}

@MainActor @Suite(.serialized)
struct HostRefusedTests: AsyncPredicateTestWaits {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("host-refused-\(UUID())")
    }

    @Test func recordedHostRefusalOffersEditingInsteadOfSendingAgain() throws {
        let outcome = EnqueueMessageOutcome(reply: try HostRefusedSamples.object("01-send-refused.json"))
        let direct = try #require(SendProblem.forOutcome(outcome, at: .distantPast))
        #expect(direct.kind == .refused)
        #expect(direct.title == "Couldn't be sent")
        #expect(direct.explanation == "The Fonso's host can't read a file in this message.")
        #expect(SendProblemCard.ActionKind.offered(for: direct.kind, sendingAgainAllowed: true) == [.edit, .delete])

        let sends = ChatTranscriptFixture.queuedSends(from: try HostRefusedSamples.object("02-newest-page.json"))
        let receipt = try #require(sends.entries.first)
        let held = try #require(sends.presentation(for: receipt.clientMessageId,
            agentName: "Ada", storedIDs: [], retried: []))
        #expect(!held.canSendAgain)
        let problem = try #require(held.problem)
        #expect(problem.kind == .refused)
        #expect(problem.title == "Couldn't be sent")
        #expect(problem.explanation == "The Fonso's host can't read a file in this message.")
        #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: true) == [.edit, .delete])
    }

    @Test func eachCauseUsesItsSentenceThroughBothProductionDecoders() throws {
        let cases: [(String?, String)] = [
            ("attachment_unreadable", "The Fonso's host can't read a file in this message."),
            ("host_configuration_invalid", "The Fonso's host isn't set up correctly."),
            ("host_version_unsupported", "The Fonso's host runs a version that isn't supported."),
            ("host_policy_refused", "A policy on the Fonso's host doesn't allow this message."),
            (nil, ""), ("future_private_cause", ""),
        ]
        for (cause, sentence) in cases {
            var reply = try HostRefusedSamples.object("01-send-refused.json")
            reply["cause"] = cause
            let direct = try #require(SendProblem.forOutcome(EnqueueMessageOutcome(reply: reply), at: .distantPast))
            #expect(direct.kind == .refused)
            #expect(direct.explanation == sentence)
            #expect(direct.isHostRefused)
            #expect(try JSONDecoder().decode(SendProblem.self, from: JSONEncoder().encode(direct)) == direct)
            let held = try queuedSends(cause: cause)
            let receipt = try #require(held.entries.first)
            #expect(receipt.cause == cause)
            let presentation = try #require(held.presentation(for: receipt.clientMessageId,
                agentName: "Ada", storedIDs: [], retried: []))
            #expect(presentation.problem?.explanation == sentence)
            #expect(presentation == .hostRefused(try #require(presentation.problem)))
            #expect(!presentation.hasAction)
        }
    }

    @Test func otherReasonsKeepTheNewMessageSendAgainAction() throws {
        for reason in ["handover_failed", "future_private_reason"] {
            var reply = try HostRefusedSamples.object("01-send-refused.json")
            reply["reason"] = reason
            let problem = try #require(SendProblem.forOutcome(EnqueueMessageOutcome(reply: reply), at: .distantPast))
                .namingAgent("Ada")
            #expect(problem.kind == .notDelivered)
            #expect(problem.title == "Didn't reach Ada")
            #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: true) == [.sendAgain, .delete])
            var page = try HostRefusedSamples.object("02-newest-page.json")
            var receipts = try #require(page["queuedSends"] as? [[String: Any]])
            receipts[0]["reason"] = reason
            page["queuedSends"] = receipts
            let held = ChatTranscriptFixture.queuedSends(from: page)
            #expect(held.entries.first?.reason == reason)
            #expect(held.presentation(for: "c-unsent", agentName: "Ada", storedIDs: [], retried: [])
                == HeldSendPresentation(text: "Didn't reach Ada", canSendAgain: true, isUnsent: true))
        }
    }

    private func queuedObject(cause: String?) throws -> [String: Any] {
        var page = try HostRefusedSamples.object("02-newest-page.json")
        var receipts = try #require(page["queuedSends"] as? [[String: Any]])
        receipts[0]["cause"] = cause
        page["queuedSends"] = receipts
        return page
    }

    private func queuedSends(cause: String?) throws -> TranscriptQueuedSends {
        ChatTranscriptFixture.queuedSends(from: try queuedObject(cause: cause))
    }

    @Test func directRefusalSurvivesRelaunchWithoutAnyResendAndEditReturnsItsPayload() async throws {
        let persistence = OutboxPersistence(directory: directory())
        let store = SentMessageStore(directory: directory())
        let sender = try HostRefusedSender()
        let file = MessageAttachment(mime: "application/pdf", filename: "report.pdf", data: Data("report".utf8))
        let record = SentMessage(text: "Please read the report.", attachments: [
            SentAttachment(filename: file.filename, mime: file.mime, encodedByteCount: file.data.count, thumbnail: nil),
        ])
        await store.append(record, forSession: "s")
        let first = MessageOutbox(persistence: persistence)
        defer { first.stop() }
        first.enqueue(record: record, session: "s", computer: nil, attachments: [file], sender: sender, store: store, route: .occipital)
        try #require(await eventually { await persistence.loadAll().first?.message.problem?.isHostRefused == true })
        first.stop()
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        try #require(outbox.visibleProblem(for: record.id)?.isHostRefused == true)
        await attemptEveryResend(outbox, record: record, sender: sender, store: store)
        #expect(await sender.attempts == [record.id])
        let content = try #require(await outbox.takeForEditing(recordID: record.id))
        #expect(content.text == record.text)
        #expect(content.attachments.map(\.data) == [file.data])
        #expect(!outbox.holds(recordID: record.id))
    }

    private func attemptEveryResend(_ outbox: MessageOutbox, record: SentMessage,
                                   sender: HostRefusedSender, store: SentMessageStore) async {
        #expect(!outbox.allowsSendingAgain(recordID: record.id))
        #expect(!outbox.canSendHeldAgain(record))
        outbox.sendAgain(recordID: record.id)
        outbox.tryNow(recordID: record.id)
        outbox.retryAllNow()
        outbox.networkPathChanged(satisfied: true)
        #expect(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store) == nil)
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func bothArrivalPathsEditIntoTheMessageFieldWithOnlyFilesStillHeld() async throws {
        for source in ["direct", "queued-with-files", "queued-without-files"] {
            let session = "host-refused-edit-\(UUID())"
            let held = try queuedSends(cause: "attachment_unreadable")
            let receipt = try #require(held.entries.first)
            let sender = try HostRefusedSender()
            let file = MessageAttachment(mime: "application/pdf", filename: "report.pdf", data: Data("report".utf8))
            var record = SentMessage(text: "Summarize the attached report.", attachments: [
                SentAttachment(filename: file.filename, mime: file.mime, encodedByteCount: file.data.count, thumbnail: nil),
            ])
            record.clientMessageID = receipt.clientMessageId
            let store = SentMessageStore(directory: directory())
            await store.append(record, forSession: session)
            let persistence = OutboxPersistence(directory: directory())
            if source == "queued-with-files" {
                await persistence.save(.init(recordID: record.id, session: session, text: record.text,
                    createdAt: Date(), attachments: [.init(filename: file.filename, mime: file.mime)],
                    phase: .accepted, problem: nil, mayHaveArrived: false, route: .occipital, seenHeld: true,
                    clientMessageID: receipt.clientMessageId), attachments: [file])
            }
            let outbox = MessageOutbox(persistence: persistence)
            defer { outbox.stop() }
            await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
            let problem: SendProblem
            if source == "direct" {
                outbox.enqueue(record: record, session: session, computer: nil, attachments: [file],
                    sender: sender, store: store, route: .occipital)
                try #require(await eventually { outbox.visibleProblem(for: record.id)?.isHostRefused == true })
                problem = try #require(outbox.visibleProblem(for: record.id))
            } else {
                outbox.reconcileAcceptedPayloads(session: session, held: held, storedIDs: [])
                outbox.reconcileAccountWaits(session: session, held: held, records: [record], storedIDs: [],
                    computer: nil, sender: sender, store: store)
                problem = try #require(held.presentation(for: record, agentName: "Ada", storedIDs: [], retried: [])?.problem)
                #expect(!outbox.holds(recordID: record.id))
                var accountCode = receipt
                accountCode.runnerCode = "account_limit_exhausted"
                accountCode.retryAfterMs = 1
                #expect(accountCode.accountRetryAt() == nil)
            }
            #expect(!outbox.allowsSendingAgain(recordID: record.id))
            #expect(!outbox.canSendHeldAgain(record))
            outbox.sendAgain(recordID: record.id)
            outbox.tryNow(recordID: record.id)
            outbox.retryAllNow()
            outbox.networkPathChanged(satisfied: true)
            #expect(await outbox.sendHeldAgain(record: record, session: session, computer: nil, sender: sender, store: store) == nil)
            for _ in 0..<20 { await Task.yield() }
            #expect(await sender.attempts.count == (source == "direct" ? 1 : 0))

            let controller = AlfonChatViewController(agentLabel: "Ada", session: session, sender: sender,
                client: ChatListComputer([.chat(isWorking: false)]), harness: "opencode2", levelWiring: .fixture(),
                store: store, outbox: outbox, sessionRoute: .occipital)
            controller.loadViewIfNeeded()
            let actions = controller.sendProblemActions(for: record, problem: problem)
            #expect(actions.map(\.title) == ["Edit", "Delete"])
            try #require(actions.first).perform()
            let field = try #require(descendants(controller.view).compactMap { $0 as? ComposerTextField }.first)
            try #require(await eventually {
                field.text == record.text
                    && descendants(controller.view).contains { $0 is AttachmentTrayChip } == (source != "queued-without-files")
            })
            try #require(await eventually { await store.messages(forSession: session).isEmpty })
            controller.viewWillDisappear(false)
            controller.invalidateSessionRoute()
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    @Test func refusalRowsPremeasureEveryLineAndRenderInLightAndDarkAtChatWidth() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let chatWidth = scene.screen.bounds.width
        let folder = try TestRenders.folder("host-refused")
        for cause in ["attachment_unreadable", nil] as [String?] {
            var reply = try HostRefusedSamples.object("01-send-refused.json")
            reply["cause"] = cause
            let problem = try #require(SendProblem.forOutcome(EnqueueMessageOutcome(reply: reply), at: .distantPast))
            let plain = SentMessage(id: "c-unsent", text: "Summarize the attached report.")

            // A direct refusal comes from the phone's outbox; one the computer
            // still lists comes as a refused entry in the chat's list.
            let directStore = SentMessageStore(directory: directory())
            let directOutbox = MessageOutbox(persistence: OutboxPersistence(directory: directory()))
            defer { directOutbox.stop() }
            directOutbox.enqueue(record: plain, session: "s", computer: nil, attachments: [],
                sender: ScriptedSender([.outcome(EnqueueMessageOutcome(reply: reply))]), store: directStore, route: .occipital)
            let directRows = try await ChatScreenSupport.drawnRows(
                [], sent: [plain], outbox: directOutbox, session: "s",
                until: { chat in chat.drawnRows.contains { entry in
                    if case .heldSend = entry { return true }
                    return false
                } })
            #expect(directRows.filter { $0.sentRecord != nil }.count == 1)
            let directEntry = try #require(directRows.first { $0.sentRecord != nil })

            let queuedOutbox = MessageOutbox(persistence: OutboxPersistence(directory: directory()))
            defer { queuedOutbox.stop() }
            let waiting = ChatTranscriptFixture.waitingSamples(from: try queuedObject(cause: cause), text: plain.text)
            let queuedRows = try await ChatScreenSupport.drawnRows(
                waiting, sent: [plain], outbox: queuedOutbox,
                until: { chat in chat.drawnRows.contains { entry in
                    if case .heldSend = entry { return true }
                    return false
                } })
            #expect(queuedRows.filter { $0.sentRecord != nil }.count == 1)
            let queuedEntry = try #require(queuedRows.first { $0.sentRecord != nil })
            for entry in [directEntry, queuedEntry] {
                guard case let .heldSend(_, presentation) = entry else {
                    Issue.record("A host refusal must have its measured receipt line before insertion")
                    continue
                }
                #expect(presentation.text == problem.title + (cause == nil ? "" : "\n" + problem.explanation))
                for width: CGFloat in [170, 320, chatWidth] {
                    let measured = TranscriptRowView.height(entry: entry, width: width)
                    let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: measured))
                    var selections = 0
                    row.render(entry: entry, onSelectSendProblem: { _, _ in selections += 1 }) { _ in }
                    row.layoutIfNeeded()
                    row.layoutIfNeeded()
                    let actual = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                    #expect(abs(measured - actual) < 0.5)
                    let views = descendants(row)
                    let label = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == presentation.text })
                    let textHeight = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
                    #expect(abs(ceil(textHeight) - label.bounds.height) < 1)
                    #expect(!views.contains { $0.accessibilityIdentifier == "held-send-again" })
                    #expect(selections == 0)
                    let mark = try #require(views.compactMap { $0 as? SendProblemMarkButton }.first)
                    mark.sendActions(for: .touchUpInside)
                    #expect(selections == 1)
                }
            }
            #expect(TranscriptRowView.height(entry: directEntry, width: chatWidth)
                == TranscriptRowView.height(entry: queuedEntry, width: chatWidth))
            for style in [UIUserInterfaceStyle.light, .dark] {
                let height = TranscriptRowView.height(entry: queuedEntry, width: chatWidth)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: 20, width: chatWidth, height: height))
                row.render(entry: queuedEntry) { _ in }
                let controller = UIViewController()
                controller.view.backgroundColor = AgentPagePalette.UIColors.paper
                controller.view.addSubview(row)
                let window = UIWindow(windowScene: scene)
                window.overrideUserInterfaceStyle = style
                window.frame = CGRect(x: 0, y: 0, width: chatWidth, height: height + 40)
                window.rootViewController = controller
                window.isHidden = false
                controller.view.layoutIfNeeded()
                row.layoutIfNeeded()
                row.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat()
                format.scale = scene.screen.scale
                format.preferredRange = .standard
                let image = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { _ in
                    controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
                }
                let stem = "\(cause == nil ? "no-cause" : "attachment")-\(style == .light ? "light" : "dark")"
                let data = try #require(image.pngData())
                if let folder { try data.write(to: folder.appendingPathComponent("\(stem).png")) }
                let card = SendProblemCard(problem: problem, note: nil, actions: [
                    .init(id: "edit", title: "Edit", role: nil, isProminent: true) {},
                    .init(id: "delete", title: "Delete", role: .destructive, isProminent: false) {},
                ])
                let host = SendProblemCardHost(card: card)
                host.overrideUserInterfaceStyle = style
                host.view.frame = CGRect(origin: .zero, size: card.sizeThatFits(
                    CGSize(width: SendProblemCard.width, height: .greatestFiniteMagnitude)))
                host.view.backgroundColor = .secondarySystemBackground
                let cardImage = ComponentSnapshots.render(host.view, style: style, margin: 12, scale: 3)
                let cardData = try #require(cardImage.pngData())
                if let folder { try cardData.write(to: folder.appendingPathComponent("\(stem)-card.png")) }
                print("host-refused render: \(stem), chat width \(chatWidth), row height \(height)")
                window.isHidden = true
            }
        }
    }

    @Test func producerFilesMatchThePinnedManifest() throws {
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let manifest = try HostRefusedSamples.data("SHA256SUMS")
        #expect(digest(manifest) == "26f7b54bc9f407b814cd10d015fe0c99c8ea70b9763abcfab4139ce128109632")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(digest(try HostRefusedSamples.data(String(fields[1]))) == String(fields[0]))
        }
    }
}

private actor HostRefusedSender: AlfonChatSender {
    private let outcome: EnqueueMessageOutcome
    private(set) var attempts: [String] = []

    init() throws {
        outcome = EnqueueMessageOutcome(reply: try HostRefusedSamples.object("01-send-refused.json"))
    }

    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        attempts.append(clientMessageID)
        return outcome
    }
}
