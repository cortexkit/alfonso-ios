import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct RunnerHeldSendTests: AsyncPredicateTestWaits {
    private let sendNames = ["01-send-held", "03-send-behind", "07-send-steer-held"]
    private let agentName = "Broca"

    @Test func aMessageSaysSendingOnlyUntilTheRunnerTakesIt() throws {
        let one = try queuedSends("02-page-held")
        let two = try queuedSends("04-page-two-held")
        let taken = try queuedSends("06-page-taken")
        let steer = try queuedSends("08-page-steer-held")
        #expect(one.entries.map(\.clientMessageId) == ["c-first"])
        #expect(two.entries.map(\.clientMessageId) == ["c-first", "c-second"])
        #expect(two.entries.map(\.state) == ["queued", "queued"])
        #expect(two.entries.map { $0.held?.sinceMs } == [1_795_640_000_000, 1_795_640_002_000])
        #expect(two.entries.map { $0.held?.untilMs } == [1_795_640_600_000, 1_795_640_602_000])
        #expect(taken.entries.map(\.clientMessageId) == ["c-first", "c-second"])
        #expect(taken.entries.map(\.state) == ["queued", "queued"])
        #expect(taken.entries.allSatisfy { $0.held == nil })
        #expect(steer.entries.filter { $0.held != nil }.map(\.clientMessageId) == ["c-steer"])
        // Held for a restarting runner, the message still goes by itself.
        let sending = HeldSendPresentation(text: "Sending…", canSendAgain: false, stillGoes: true)
        #expect(presentation("c-first", in: one) == sending)
        #expect(presentation("c-first", in: two) == sending)
        #expect(presentation("c-second", in: two) == sending)
        #expect(presentation("c-first", in: taken) == nil)
        #expect(presentation("c-second", in: taken) == nil)
        #expect(presentation("c-steer", in: steer) == sending)
        #expect(one.presentation(for: "c-first", agentName: agentName, storedIDs: ["c-first"], retried: []) == nil)
    }

    private func result(_ name: String) throws -> [String: Any] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-send-awaits-v2/\(name).json")
        let reply = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    private func receipts(_ name: String) throws -> [[String: Any]] { try #require(result(name)["queuedSends"] as? [[String: Any]]) }

    /// The words about the restart stand under the message that waits for it,
    /// and go when the runner has taken it.
    @Test func aRunnerRestartExplainsOnlyTheMessageThatWaitsForIt() throws {
        let id = try #require(result("01-send-restarting")["clientMessageId"] as? String)
        let expected = HeldSendPresentation(text: "The runner is restarting. Your message will start when it’s ready.",
                                            canSendAgain: false, stillGoes: true)
        for (name, status) in [("02-page-restarting", Optional(expected)), ("03-page-started", nil)] {
            let sends = try RunnerHeldSamples.sends(receipts(name))
            try #require(sends.entries.map(\.state) == ["queued"])
            #expect(presentation(id, in: sends) == status)
            #expect(presentation("another", in: sends) == nil)
            #expect(sends.presentation(for: id, agentName: agentName, storedIDs: [id], retried: []) == nil)
        }
        let updateID = try #require(result("04-send-updating-thalamus")["clientMessageId"] as? String)
        #expect(presentation(updateID, in: try RunnerHeldSamples.sends(receipts("05-page-updating-thalamus"))) == expected)

        let receipt = try #require(receipts("02-page-restarting").first)
        // Words about a wait that can't be read never cost the message itself.
        let others: [Any] = [["party": "other", "reason": "runner_restart"], ["party": "runner", "reason": "unknown"],
                             "malformed"]
        for awaits in others {
            let sends = try RunnerHeldSamples.sends([receipt.merging(["awaits": awaits]) { $1 }])
            #expect(sends.entries.map(\.clientMessageId) == [id])
            #expect(presentation(id, in: sends) == nil)
        }
        let failed = try RunnerHeldSamples.sends([receipt.merging(["state": "unsent"]) { $1 }])
        #expect(presentation(id, in: failed)?.isUnsent == true)
    }

    /// Chat Views' own two answers for a message whose computer can't reach its Credential Vault: while the runner tries, and
    /// after it has given up.
    @Test func aMissingVaultIsNamedWhileItIsAwaitedAndAfterwards() throws {
        let samples = ServedSampleFolder(name: "chat-list-vault-wait-v2", manifest: "e223a3fe29eebe6b8c4c14a9d75bd98bc46ba4cb37a6356f7e753c24eee8bdb9")
        try samples.checkManifest()
        func shown(_ name: String, on computer: String?) throws -> HeldSendPresentation? {
            let raw = try #require(samples.object("vault-wait", [name])["entries"] as? [[String: Any]])
            let entry = try #require(raw.compactMap { ChatListEntry($0) }.first { $0.name == "c-first" }?.queued)
            return TranscriptQueuedSends(entries: [entry]).presentation(
                for: "c-first", agentName: agentName, computerName: computer, storedIDs: [], retried: [])
        }
        #expect(try shown("waiting", on: "studio") == HeldSendPresentation(
            text: "The Credential Vault on studio can’t be reached right now. Your message will start when it’s back.",
            canSendAgain: false, stillGoes: true))
        let refused = try #require(try shown("refused", on: nil))
        #expect(refused.text == "Didn't reach Broca\nThe Credential Vault on the computer couldn't be reached in time.")
        #expect(refused.isUnsent && refused.canSendAgain && !refused.stillGoes)

        let chat = try #require((samples.object("vault-wait", ["refused"])["entries"] as? [[String: Any]])?.last)
        let run = try JSONSerialization.data(withJSONObject: #require((chat["content"] as? [String: Any])?["lastRun"]))
        #expect(try JSONDecoder().decode(TranscriptLastRun.self, from: run).reportingText(computerName: "studio")
            == "No answer: the Credential Vault on studio couldn't be reached in time.")
        let wait = TranscriptLastRun(state: "active", awaits: .init(party: "runner", reason: "credential_vault_unavailable"))
        #expect(wait.reportingText(computerName: "studio") == "Waiting for the Credential Vault on studio.")
    }

    /// The computer keeps such a message for as long as the Sleep lasts, so no time stands beside it.
    @Test func aMessageToASleepingFonsoSaysThatItWaitsForItToWake() throws {
        let receipt = try #require(receipts("02-page-restarting").first)
        let name = try #require(receipt["clientMessageId"] as? String)
        func shown(_ change: [String: Any]) throws -> HeldSendPresentation? {
            presentation(name, in: try RunnerHeldSamples.sends([receipt.merging(change) { $1 }]))
        }
        #expect(try shown(["awaits": ["party": "person", "reason": "agent_asleep", "sinceMs": 1]]) == HeldSendPresentation(
            text: "This waits until \(agentName) wakes up.", canSendAgain: false, stillGoes: true))
        #expect(try shown(["awaits": ["party": "person", "reason": "runner_restart"]]) == nil)
        let moved = try #require(try shown(["state": "unsent", "reason": "session_moving"]))
        #expect(moved.text.hasSuffix("\n\(agentName) was moving, so this wasn't sent.") && moved.canSendAgain)
    }

    /// Chat Views holds the message as long as these last, so it names what ends them and no time.
    @Test(arguments: [
        ("session_restoring", "person", "needs_folder",
         "This chat comes back once its folder is chosen on Studio. It was /work/meadow. Your message goes out when the chat is back."),
        ("session_restoring", "runner", "restoring",
         "This chat is being brought back from the backup. Your message goes out when the chat is back."),
        ("run_paused", "person", "auth_required",
         "Broca's last reply is paused until you sign in again. Your message goes out when the reply goes on."),
        ("run_paused", "runner", "account_limit",
         "Broca's last reply is paused until its account has room. Your message goes out when the reply goes on."),
        ("run_paused", "person", "spend_limit", "A spending limit pauses Broca's last reply. Your message goes out when the reply goes on."),
        ("key_unavailable", "person", nil,
         "The Credential Vault on Studio is locked or still starting. Your message goes out when the vault is ready."),
    ] as [(String, String, String?, String)])
    func aMessageHeldWithoutAnEndSaysWhatEndsTheWait(_ reason: String, party: String, cause: String?, words: String) throws {
        let receipt = try #require(receipts("02-page-restarting").first)
        let name = try #require(receipt["clientMessageId"] as? String)
        var awaits: [String: Any] = ["party": party, "reason": reason, "sinceMs": 1, "path": "/work/meadow"]
        awaits["cause"] = cause
        let sends = try RunnerHeldSamples.sends([receipt.merging(["awaits": awaits]) { $1 }])
        #expect(sends.presentation(for: name, agentName: agentName, computerName: "Studio", storedIDs: [], retried: [])
            == HeldSendPresentation(text: words, canSendAgain: false, stillGoes: true))
    }

    /// The entry of a kept message has only the code, and the chat may have another model by now.
    @Test(arguments: [
        ("provider_not_signed_in", nil, "No key or sign-in is left for this Fonso's model. Add one on Studio or choose another model, then send again."),
        ("model_unknown", nil, "This Fonso's model isn't available any more. Choose another model, then send again."),
        ("account_selection_final", "spending_placement_changed",
         "The spending check was for a different key or cost. Send it again to check the current cost."),
        ("pre_user_unavailable", nil, "A part of CortexKit couldn't check your message."),
        ("session_restoring", "needs_owner",
         "You can read this chat, but it takes no messages: nobody on Studio answers for its account yet."),
    ] as [(String, String?, String)])
    func aMessageItsRunnerRefusedSaysWhy(_ code: String, cause: String?, words: String) throws {
        let receipt = try #require(receipts("02-page-restarting").first)
        let name = try #require(receipt["clientMessageId"] as? String)
        var change: [String: Any] = ["state": "unsent", "reason": "runner_refused", "runnerCode": code, "endedAtMs": 2]
        change["cause"] = cause
        let sends = try RunnerHeldSamples.sends([receipt.merging(change) { $1 }])
        let shown = try #require(sends.presentation(for: name, agentName: agentName, computerName: "Studio", storedIDs: [], retried: []))
        #expect(shown.text == "Didn't reach Broca\n\(words)" && shown.canSendAgain && shown.isUnsent)
    }

    @Test func timeoutExplainsWhyAndOffersOneNewSend() throws {
        let expired = try queuedSends("09-page-given-up")
        let receipt = try #require(expired.entries.last)
        #expect(receipt.clientMessageId == "c-steer")
        #expect(receipt.state == "unsent")
        #expect(receipt.reason == "runner_unavailable")
        #expect(receipt.held == nil)
        #expect(receipt.endedAtMs == 1_795_640_660_000)
        #expect(receipt.accountRetryAt() == nil)
        let status = try #require(presentation("c-steer", in: expired))
        #expect(status.text == "Didn't reach Broca\nBroca was restarting and didn't come back in time.")
        #expect(status.isUnsent && status.hasAction)
        #expect(expired.presentation(for: "c-steer", agentName: agentName, storedIDs: [], retried: ["c-steer"])?.hasAction == false)
    }

    @Test func acceptedHeldReceiptsNeverResendTheOldId() async throws {
        let records = try sendNames.map(RunnerHeldSamples.record)
        // ManagementClient receives the result body after the transport unwraps it.
        let bodies = try sendNames.map { try JSONSerialization.data(withJSONObject: RunnerHeldSamples.result($0)) }
        let client = RunnerHeldReceiptClient(bodies: Dictionary(uniqueKeysWithValues: zip(records.map(\.id), bodies)))
        let firstRequest = try RunnerHeldSamples.object("01-send-held.request")
        let params = try #require(firstRequest["params"] as? [String: Any])
        let session = try #require(params["session"] as? String)
        let harness = try #require(params["harness"] as? String)
        let sender = liveOccipitalTestSender(client: client, session: session, harness: harness)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("runner-held-send-\(UUID())")
        let store = SentMessageStore(directory: directory.appendingPathComponent("sent"))
        let persistence = OutboxPersistence(directory: directory.appendingPathComponent("outbox"))
        let outbox = MessageOutbox(persistence: persistence)
        defer { outbox.stop() }
        for record in records {
            await store.append(record, forSession: session)
            outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store, route: .occipital)
            try #require(await eventually {
                await persistence.loadAll().contains { $0.message.recordID == record.id && $0.message.phase == .accepted }
            }, "The held receipt must take the accepted path for \(record.id)")
            #expect(!outbox.holds(recordID: record.id))
        }
        let expired = try queuedSends("09-page-given-up")
        outbox.reconcileAcceptedPayloads(session: session, held: expired, storedIDs: [])
        outbox.reconcileAccountWaits(session: session, held: expired, records: records, storedIDs: [],
            computer: nil, sender: sender, store: store)
        outbox.retryAllNow()
        #expect(await client.attempts.map(\.id) == records.map(\.id))

        let original = try #require(records.last)
        let updated = try #require(await outbox.sendHeldAgain(record: original, session: session, computer: nil, sender: sender, store: store))
        let replacementID = try #require(updated.first { $0.id == original.id }?.resentAsMessageID)
        #expect(replacementID != original.id)
        try #require(await eventually { await client.attempts.count == 4 })
        #expect(await client.attempts.map(\.id) == records.map(\.id) + [replacementID])
        #expect(await client.attempts.map(\.text) == records.map(\.text) + [original.text])
    }

    @Test(arguments: [CGFloat(170), 320, 402])
    func rowHeightTracksTheStatusWhenAWaitingMessageChanges(_ width: CGFloat) async throws {
        let before = try await rows("02-page-held", sendCount: 1)
        let after = try await rows("06-page-taken", sendCount: 2)
        let expired = try await rows("09-page-given-up", sendCount: 3)
        let held = try #require(before.last { $0.sentRecord != nil })
        let taken = try #require(after.first { $0.id == held.id })
        // It stands above the two that still wait.
        let unsent = try #require(expired.first { $0.sentRecord != nil })
        let row = TranscriptRowView()

        let heldHeight = layout(held, in: row, at: width)
        let status = try #require(descendants(row).compactMap { $0 as? HeldSendStatusView }.first)
        let label = try #require(status.subviews.compactMap { $0 as? UILabel }.first)
        #expect(label.text == "Sending…")
        #expect(label.textColor == AgentPagePalette.UIColors.inkSoft)
        #expect(label.bounds.height > 0)
        #expect(!status.subviews.contains { $0 is UIButton })

        let takenHeight = layout(taken, in: row, at: width)
        #expect(takenHeight < heldHeight)
        #expect(!descendants(row).contains { $0 is HeldSendStatusView })
        #expect(layout(held, in: row, at: width) == heldHeight)
        #expect(descendants(row).contains { $0 is HeldSendStatusView })

        _ = layout(unsent, in: row, at: width)
        let failedStatus = try #require(descendants(row).compactMap { $0 as? HeldSendStatusView }.first)
        let explanation = try #require(failedStatus.subviews.compactMap { $0 as? UILabel }.first)
        let textHeight = ceil(explanation.sizeThatFits(CGSize(width: explanation.bounds.width, height: .greatestFiniteMagnitude)).height)
        #expect(abs(textHeight - explanation.bounds.height) < 1)
        #expect(failedStatus.subviews.contains { $0.accessibilityIdentifier == "held-send-again" })
    }

    @Test func exportHeldSendRenders() async throws {
        let directory = try TestRenders.folder("send-held")
        let width: CGFloat = 402
        for (sample, count) in [("02-page-held", 1), ("04-page-two-held", 2), ("09-page-given-up", 3)] {
            let chat = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 0))
            var bottom: CGFloat = 12
            for entry in try await rows(sample, sendCount: count) {
                let row = TranscriptRowView()
                chat.addSubview(row)
                bottom += layout(entry, in: row, at: width, y: bottom)
            }
            chat.frame.size.height = bottom + 12
            for style in [UIUserInterfaceStyle.light, .dark] {
                let image = ComponentSnapshots.render(chat, style: style, margin: 0, scale: 3)
                try #require(image.cgImage?.width == 1_206)
                let appearance = style == .light ? "light" : "dark"
                let data = try #require(image.pngData())
                if let directory { try data.write(to: directory.appendingPathComponent("\(sample)-\(appearance).png")) }
            }
        }
    }

    /// What the chat's screen draws while the computer holds the sample's
    /// messages, all of them sent from this phone.
    private func rows(_ name: String, sendCount: Int) async throws -> [AlfonChatEntry] {
        let session = "ses_head"
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for record in try sendNames.prefix(sendCount).map(RunnerHeldSamples.record) {
            await store.append(record, forSession: session)
        }
        let page = try RunnerHeldSamples.result(name)
        let computer = ChatListComputer(ChatListSample.page(AgentTranscriptDecoder.decode(page).messages)
            + (try RunnerHeldSamples.waiting(name)) + [.chat(isWorking: false)])
        let outbox = MessageOutbox()
        let screen = try ChatScreenSupport.makeScreen(client: computer, session: session, store: store, outbox: outbox)
        let chat = screen.controller
        defer {
            chat.invalidateSessionRoute()
            screen.window.isHidden = true
            outbox.stop()
        }
        try #require(await ChatScreenSupport.eventually {
            chat.sentMessages.count == sendCount && chat.waitingEntries.count == sendCount && !chat.isPreparingRows
                && chat.drawnRows.count { $0.sentRecord != nil } == sendCount
                // The rows follow what the list says a moment later.
                && chat.drawnRows.allSatisfy { row in
                    guard let record = row.sentRecord else { return true }
                    let said = chat.waitingPresentation(for: record)
                    if case .heldSend(_, let shown) = row { return shown == said }
                    return said == nil
                }
        })
        return chat.drawnRows
    }

    private func layout(_ entry: AlfonChatEntry, in row: TranscriptRowView, at width: CGFloat, y: CGFloat = 0) -> CGFloat {
        let height = TranscriptRowView.height(entry: entry, width: width)
        row.frame = CGRect(x: 0, y: y, width: width, height: height)
        row.render(entry: entry) { _ in }
        row.layoutIfNeeded()
        let fitting = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(height - fitting) < 0.5)
        return height
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func queuedSends(_ name: String) throws -> TranscriptQueuedSends {
        TranscriptQueuedSends(entries: ChatListSample.read(try RunnerHeldSamples.waiting(name)).compactMap(\.queued))
    }

    private func presentation(_ id: String, in queuedSends: TranscriptQueuedSends) -> HeldSendPresentation? {
        queuedSends.presentation(for: id, agentName: agentName, storedIDs: [], retried: [])
    }
}

private enum RunnerHeldSamples {
    static func object(_ name: String) throws -> [String: Any] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-send-held-v1")
        let data = try Data(contentsOf: folder.appendingPathComponent("\(name).json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func result(_ name: String) throws -> [String: Any] {
        try #require(try object(name)["result"] as? [String: Any])
    }

    /// The sample's receipts as entries of the chat's list: Chat Views puts
    /// everything it says of a message that has no place yet into its entry.
    static func waiting(_ name: String) throws -> [ChatListSample] {
        let sent = try ["01-send-held", "03-send-behind", "07-send-steer-held"].map(record)
        return try waiting(#require(result(name)["queuedSends"] as? [[String: Any]])) { id in
            sent.first { $0.id == id }?.text ?? ""
        }
    }

    static func sends(_ receipts: [[String: Any]]) throws -> TranscriptQueuedSends {
        try TranscriptQueuedSends(entries: ChatListSample.read(waiting(receipts) { _ in "" }).compactMap(\.queued))
    }

    private static func waiting(_ receipts: [[String: Any]], text: (String) -> String) throws -> [ChatListSample] {
        try receipts.map { receipt in
            let id = try #require(receipt["clientMessageId"] as? String)
            return .waiting(text(id), id: id, sentAtMs: try #require(receipt["acceptedAtMs"] as? Int),
                            state: receipt["state"] as? String == "unsent" ? "refused" : "waiting", receipt)
        }
    }

    static func record(_ name: String) throws -> SentMessage {
        let params = try #require(try object("\(name).request")["params"] as? [String: Any])
        let id = try #require(params["clientMessageId"] as? String)
        let text = try #require(params["text"] as? String)
        return SentMessage(id: id, text: text)
    }
}

private actor RunnerHeldReceiptClient: ManagementClient {
    let bodies: [String: Data]
    private(set) var attempts: [(id: String, text: String)] = []

    init(bodies: [String: Data]) { self.bodies = bodies }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.sessionEnqueueUserMessage.rawValue,
              let id = params["clientMessageId"] as? String, let text = params["text"] as? String else {
            throw ManagementCallError(message: "Unexpected send fixture request")
        }
        attempts.append((id, text))
        if let body = bodies[id] { return body }
        return try JSONSerialization.data(withJSONObject: ["ok": true, "clientMessageId": id])
    }
}
