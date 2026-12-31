import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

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
        let legacy = OutboxFromBefore(messages: root.appending(path: "Outbox"), posts: root.appending(path: "Posts"),
                                      shares: root.appending(path: "shares.json"))
        let id = OutboxDriver.newID()
        let entry = legacy.messages.appending(path: id)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        let route = savedRoute == "core" ? #","route":"core","lastAttemptRoute":"core""# : ""
        let bytes = Data("kept bytes".utf8)
        try Data(#"{"recordID":"\#(id)","agentID":"mila","computer":"studio","session":"ses_1","text":"kept words","createdAt":"2027-01-15T08:00:00Z","attachments":[{"filename":"notes.txt","mime":"text/plain","byteCount":10}],"phase":"pending"\#(route)}"#.utf8)
            .write(to: entry.appending(path: "entry.json"))
        try bytes.write(to: entry.appending(path: "0.bin"))
        let rig = SendingRig()
        rig.fonsos.removeAll()
        await legacy.bring(to: rig.driver, chat: { _ in nil }, putBack: { _, _ in false })
        let saved = try #require(rig.driver.message(id))
        #expect(saved.text == "kept words")
        guard case let .value(files) = await rig.store.files(ofMessages: [id]) else {
            Issue.record("Couldn't read the migrated attachment")
            return
        }
        let file = try #require(files[id]?.first)
        #expect(saved.files == [file.id])
        #expect(file.name == "notes.txt" && file.mime == "text/plain")
        #expect(try Data(contentsOf: rig.store.url(for: file.storedAs)) == bytes)
        #expect(rig.studio.asked.isEmpty)

        let place = SendingRig.Rules.Place.at(chat: .init(computer: "studio", harness: "opencode2", session: "ses_1"))
        rig.studio.answers("upload.begin", .body(#"{"upload_id":"notes","chunk_bytes":100,"destination":"folder"}"#))
        rig.studio.answers("upload.chunk", .body(#"{"committed":10}"#))
        rig.studio.answers("upload.finish", .body(#"{"path":"notes.txt","size":10}"#))
        rig.studio.comes()
        rig.fonsos["mila"] = place
        rig.driver.tell(.fonso(id: "mila", place: place))
        try #require(await rig.eventually { rig.studio.asked("upload.chunk").map(\.piece) == [bytes] })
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

    @Test func aWaitingMessageUsesItsVerifiedComputerForBothAttempts() async throws {
        let rig = SendingRig()
        rig.fonsos.removeAll()
        let letter = SendingRig.letter("Keep trying the same unsent message")
        rig.laptop.comes()
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        #expect(rig.studio.asked.isEmpty && rig.laptop.asked.isEmpty)
        rig.studio.answers(InstantSendTests.enqueue, .notRun("fed_target_unavailable"), .body(#"{"ok":true}"#))
        rig.studio.comes(.init(serial: 1))
        let place = SendingRig.Rules.Place.at(chat: .init(computer: "studio", harness: "opencode2", session: "ses_1"))
        rig.fonsos["mila"] = place
        rig.driver.tell(.fonso(id: "mila", place: place))
        try #require(await rig.eventually { rig.studio.asked(InstantSendTests.enqueue).count == 1 && rig.clock.isWaitedFor(within: 5_000) })
        rig.clock.turn(by: 5_000)
        try #require(await rig.eventually { rig.studio.asked(InstantSendTests.enqueue).count == 2 })
        #expect(rig.studio.asked(InstantSendTests.enqueue).compactMap { $0["clientMessageId"] as? String } == [letter.id, letter.id])
        #expect(rig.laptop.asked.isEmpty)
    }

    @Test(arguments: ["pending", "failed", "unavailable"])
    func noRouteScreenKeepsRetryAndUnavailableStatesDistinct(_ state: String) async throws {
        let client = RouteRemovalClient(answer: "null")
        let binding = SessionRouteBinding(computer: 0, harness: "broca", session: UUID().uuidString, route: nil)
            .refreshed(with: state == "pending" || state == "failed" ? .failed : .resolved(nil))
        let screen = AlfonChatViewController(agentLabel: "A", session: binding.session,
            client: binding.reader(over: client), harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: .scratch(),
            isForeground: { false }, sessionRoute: nil, routeLookupPending: !binding.confirmedThisLaunch)
        let hasTakenLong = ConnectionLatch()
        screen.lookupLasts = ConversationFreshnessOverrun(delay: .seconds(10), sleep: { _ in await hasTakenLong.wait() },
                                                          onVisibilityChange: { [weak screen] _ in screen?.refreshScreen() })
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        screen.view.layoutIfNeeded()
        if state != "unavailable" {
            await WatchTestSupport.settle()
            #expect(screen.readState == .opening)
            #expect(!descendants(screen.view).contains { ($0 as? UILabel)?.text == "Conversation unavailable" }, "a first look says nothing of trouble")
        }
        await hasTakenLong.release()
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
