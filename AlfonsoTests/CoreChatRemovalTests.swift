import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct CoreChatRemovalTests {
    @Test(arguments: ["catalog-missing", "not-found", "null", "unsupported", "failed"])
    func aDirectoryAnswerNeverFallsBackToCore(_ answer: String) async throws {
        let client = RouteRemovalClient(answer: answer)
        let lookup = await SessionRouteResolver.lookup(client: client, agentID: "a", harness: "broca", session: "s")
        let expected: SessionRouteLookup = answer == "failed" ? .failed
            : .resolved(nil, runner: answer == "unsupported" ? "another-runner" : nil)
        #expect(lookup == expected)
        let binding = SessionRouteBinding(computer: 0, harness: "broca", session: "s", route: nil)
            .refreshed(with: lookup)
        do {
            _ = try await binding.reader(over: client).call(
                method: FedOperation.sessionChatRead.rawValue, params: ["harness": "broca", "session": "s"])
            Issue.record("An unreadable chat was read")
        } catch { #expect(error is SessionRoutePending) }
        #expect(await client.chatCalls == 0)
    }

    /// The tracked call that carries a dispatch check takes the same guard as
    /// every other entry point: a chat operation the reader may not make is
    /// refused on the phone and never reaches prefrontal (Agent Coordination),
    /// which no longer serves chats.
    @Test func aTrackedChatCallWithADispatchCheckNeverFallsBackToPrefrontal() async throws {
        let client = RouteRemovalClient(answer: "null")
        let reader = try #require(ModuleRoutedClient.sessionReader(over: client))
        do {
            _ = try await reader.callTracked(
                method: FedOperation.sessionEnqueueUserMessage.rawValue, params: [:], dispatchAllowed: { true })
            Issue.record("A reader sent a chat message")
        } catch { #expect(error is UndispatchedCallError) }
        #expect(await client.chatCalls == 0)
    }

    @Test(arguments: ["core", "missing"])
    func aSavedUnsentMessageWaitsAndKeepsItsExactPayload(_ savedRoute: String) async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = OutboxPersistence(directory: root)
        let photo = MessageAttachment(mime: "text/plain", filename: "notes.txt", data: Data("kept bytes".utf8))
        let id = UUID().uuidString
        await persistence.save(.init(recordID: id, session: "s", text: "kept words", createdAt: Date(),
            attachments: [.init(filename: photo.filename, mime: photo.mime)], phase: .pending,
            problem: nil, mayHaveArrived: false), attachments: [photo])
        try legacyRoute(savedRoute, id: id, root: root)
        let restored = try #require(await persistence.loadAll().first)
        #expect(restored.message.route == nil)
        #expect(restored.attachments?.map(\.data) == [photo.data])
        let sender = WaitingRemovalSender()
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh(), retryInterval: .seconds(3600))
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { _, _ in sender }
        #expect(await WatchTestSupport.eventually { outbox.routeNeeds.contains { $0.waiting } })
        #expect(outbox.standing(for: id)?.provablyUnsent == true)
        #expect(await sender.calls.isEmpty)
        await sender.proveRoute()
        outbox.retryAllNow()
        #expect(await WatchTestSupport.eventually { !outbox.holds(recordID: id) })
        let call = try #require(await sender.calls.first)
        #expect(await sender.calls.count == 1)
        #expect(call.id == id)
        #expect(call.text == "kept words")
        #expect(call.attachments.map(\.data) == [Data("kept bytes".utf8)])
        #expect(call.attachments.map(\.filename) == ["notes.txt"])
        #expect(call.attachments.map(\.mime) == ["text/plain"])
    }

    @Test(arguments: ["dispatching", "uncertain", "held", "neverResend", "pending-may-have-arrived"])
    func aLegacyAttemptThatCouldHaveArrivedNeverResendsAutomatically(_ kind: String) async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = OutboxPersistence(directory: root)
        let id = UUID().uuidString
        let phase: OutboxPersistence.Phase = kind == "dispatching" ? .dispatching
            : kind == "neverResend" || kind == "pending-may-have-arrived" ? .pending : .held
        let problem: SendProblem? = kind == "uncertain" ? .interruptedByClosing(since: Date()) : nil
        await persistence.save(.init(recordID: id, session: "s", text: "keep visible", createdAt: Date(),
            attachments: [], phase: phase, problem: problem,
            mayHaveArrived: kind == "uncertain" || kind == "pending-may-have-arrived",
            neverResend: kind == "neverResend"), attachments: [])
        try legacyRoute("core", id: id, root: root)
        let sender = WaitingRemovalSender()
        await sender.proveRoute()
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh())
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { _, _ in sender }
        outbox.retryAllNow()
        #expect(outbox.holds(recordID: id))
        #expect(outbox.standing(for: id)?.problem != nil)
        #expect(!outbox.routeNeeds.contains { $0.waiting })
        #expect(outbox.standing(for: id)?.provablyUnsent == false)
        #expect(!outbox.allowsSendingAgain(recordID: id))
        outbox.register(sender: sender, session: "s", computer: nil, route: .occipital)
        let shownProblem = try #require(outbox.standing(for: id)?.problem)
        #expect(SendProblemCard.ActionKind.offered(for: shownProblem.kind,
            sendingAgainAllowed: outbox.allowsSendingAgain(recordID: id)) == [.edit, .delete])
        outbox.sendAgain(recordID: id)
        outbox.retryAllNow()
        #expect(outbox.holds(recordID: id))
        #expect(await sender.calls.isEmpty)
        let edited = try #require(await outbox.takeForEditing(recordID: id))
        #expect(edited.text == "keep visible")
        #expect(edited.attachments.isEmpty)
    }

    @Test nonisolated func occipitalEvidenceKeepsItsSavedBytesAndCoreEvidenceIsDropped() async throws {
        let name = "core-removal-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let keptKey = "computer\u{1}s\u{1}occipital"
        defaults.set([keptKey: 123.0, "computer\u{1}s": 456.0,
                      "computer\u{1}s\u{1}core": 789.0], forKey: "messageDedupeEvidenceByComputer")
        let evidence = MessageDedupeEvidence(defaults: defaults)
        #expect(await evidence.confirms(session: "s", computer: "computer", route: .occipital))
        #expect(!(await evidence.confirms(session: "s", computer: "computer", route: nil)))
        #expect(UserDefaults(suiteName: name)?.dictionary(forKey: "messageDedupeEvidenceByComputer") as? [String: Double] == [keptKey: 123])
    }

    private func legacyRoute(_ route: String, id: String, root: URL) throws {
        let folder = SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let file = root.appendingPathComponent(folder).appendingPathComponent("entry.json")
        var entry = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        if route == "missing" { entry.removeValue(forKey: "route") }
        else { entry["route"] = route; entry["lastAttemptRoute"] = route }
        try JSONSerialization.data(withJSONObject: entry).write(to: file)
    }

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("core-chat-removal-\(UUID().uuidString)")
    }
}

private actor RouteRemovalClient: ModuleRoutingClient {
    let answer: String
    private(set) var chatCalls = 0
    init(answer: String) { self.answer = answer }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.agentSessionForHarness.rawValue else {
            chatCalls += 1
            return Data("{}".utf8)
        }
        if answer == "not-found" { throw ManagementCallError(message: "missing", code: "not_found") }
        if answer == "failed" { throw URLError(.notConnectedToInternet) }
        let runner: Any = answer == "unsupported" ? "another-runner" : NSNull()
        return try JSONSerialization.data(withJSONObject: ["agentId": "a", "runner": runner])
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        chatCalls += 1
        return Data("{}".utf8)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        chatCalls += 1
        throw ManagementCallError(message: "No watch should be opened")
    }
    func isOperationAvailable(_ method: String) async -> Bool { answer != "catalog-missing" }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
}

private actor WaitingRemovalSender: AlfonChatSender {
    struct Call: Sendable { let id: String; let text: String; let attachments: [MessageAttachment] }
    private var proven = false
    private let failFirst: Bool
    private(set) var calls: [Call] = []
    init(failFirst: Bool = false) { self.failFirst = failFirst }
    func proveRoute() { proven = true }
    func resolvedSender() async -> ResolvedChatSender? { proven ? .init(route: .occipital, sender: self) : nil }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        calls.append(.init(id: clientMessageID, text: message, attachments: attachments))
        if failFirst && calls.count == 1 { throw UndispatchedCallError(URLError(.cannotConnectToHost)) }
        return .delivered
    }
}

extension CoreChatRemovalTests {
    @Test func savedRouteProofsDiscardOnlyTheRemovedService() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("proofs.json")
        try Data(#"[{"key":{"computer":"computer","harness":"broca","session":"old"},"route":"core"},{"key":{"computer":"computer","harness":"broca","session":"kept"},"route":"thalamus"}]"#.utf8).write(to: file)
        let registry = SessionRouteRegistry(proofFile: file)
        let removed = registry.binding(computer: 0, computerID: "computer", harness: "broca", session: "old")
        let kept = registry.binding(computer: 0, computerID: "computer", harness: "broca", session: "kept")
        #expect(removed.route == nil && !removed.confirmedThisLaunch)
        #expect(kept.route == .occipital && !kept.confirmedThisLaunch)
    }

    @Test func aWaitingMessageKeepsItsRegisteredSenderAfterRouteDiscoveryAndARetry() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sender = WaitingRemovalSender(failFirst: true)
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh(), retryInterval: .seconds(3600))
        defer { outbox.stop() }
        let record = SentMessage(text: "keep trying the same unsent message")
        let store = SentMessageStore(directory: root)
        outbox.enqueue(record: record, session: "s", computer: nil, attachments: [], sender: sender, store: store)
        #expect(await WatchTestSupport.eventually { outbox.routeNeeds.contains { $0.waiting } })
        await sender.proveRoute()
        outbox.retryAllNow()
        #expect(await WatchTestSupport.eventually { await sender.calls.count == 1 })
        #expect(outbox.holds(recordID: record.id))
        outbox.retryAllNow()
        #expect(await WatchTestSupport.eventually { !outbox.holds(recordID: record.id) })
        #expect(await sender.calls.map(\.id) == [record.id, record.id])
    }

    @Test(arguments: ["pending", "failed", "unavailable"])
    func noRouteScreenKeepsRetryAndUnavailableStatesDistinct(_ state: String) async throws {
        let client = RouteRemovalClient(answer: "null")
        let binding = SessionRouteBinding(computer: 0, harness: "broca", session: UUID().uuidString, route: nil)
            .refreshed(with: state == "pending" || state == "failed" ? .failed : .resolved(nil))
        let screen = AlfonChatViewController(agentLabel: "A", session: binding.session,
            sender: WaitingRemovalSender(), client: binding.reader(over: client), harness: "broca", levelWiring: .fixture(),
            isForeground: { false }, sessionRoute: nil, routeLookupPending: !binding.confirmedThisLaunch)
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        screen.view.layoutIfNeeded()
        let body = state == "unavailable" ? "This chat can't be read from the phone." : "Looking for this chat. Retrying…"
        #expect(await WatchTestSupport.eventually {
            descendants(screen.view).compactMap { ($0 as? UILabel)?.text }.contains(body)
        })
        let labels = descendants(screen.view).compactMap { ($0 as? UILabel)?.text }
        if state == "unavailable" {
            #expect(labels.contains("Conversation unavailable"))
            #expect(labels.contains("This chat can't be read from the phone."))
            let field = try #require(descendants(screen.composerSearchRoot).compactMap { $0 as? ComposerTextField }.first)
            #expect(!field.isEditable)
            #expect(field.placeholder == "Can't send from this phone")
            #expect(field.placeholderSymbol == "lock.fill")
        } else {
            #expect(labels.contains("Looking for this chat. Retrying…"))
            #expect(!labels.contains("This chat can't be read from the phone."))
        }
        #expect(SessionRoutePending().localizedDescription == "Looking for this chat. Retrying…")
    }

    @Test func aFailedRecheckOfAnUnreadableChatReturnsToRetrying() {
        let resolved = SessionRouteBinding(computer: 0, harness: "broca", session: "s", route: nil)
            .refreshed(with: .resolved(nil))
        #expect(resolved.confirmedThisLaunch)
        let failed = resolved.refreshed(with: .failed)
        #expect(!failed.confirmedThisLaunch)
        #expect(failed.route == nil)
        #expect(!resolved.lifetime.isActive)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
