import CryptoKit
import Foundation
import Network
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct SessionRouteTests {
    @Test func unchangedFleetPollRechecksAnOpenRouteOnlyAfterAMinute() async throws {
        let session = "quiet_route_\(UUID().uuidString)"
        let client = RouteComputer(session: session, lookup: Self.row(runner: "broca", session: session))
        let clock = ReadTestClock()
        let registry = SessionRouteRegistry()
        let outbox = OutboxDriver.scratch()
        let coordinator = HomeShellLiveCoordinator(client: client, outbox: outbox, sentMessages: .scratch(), routeRegistry: registry,
            fleetCache: nil, now: clock.now)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        #expect(await coordinator.pollOnce())
        #expect(await WatchTestSupport.eventually {
            await client.lookupCount == 1 && coordinator.sessionRouteLookupCount == 0
                && registry.magicContextRunner(computerID: client.computerID,
                                               harness: "opencode", session: session) == "broca"
        })
        let opened = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        #expect(opened.sessionRunner == "broca")
        let adoptions = coordinator.fleetAdoptionCount

        clock.advance(59)
        #expect(await coordinator.pollOnce())
        #expect(await client.lookupCount == 1)
        #expect(coordinator.fleetAdoptionCount == adoptions)

        await client.setHeadRunner(ChatRouting.Runner.thalamus)
        clock.advance(2)
        #expect(await coordinator.pollOnce())
        #expect(await WatchTestSupport.eventually {
            await client.lookupCount == 2 && coordinator.sessionRouteLookupCount == 0
        })
        #expect(ObjectIdentifier(coordinator.chatController(for: agent)) != ObjectIdentifier(opened))
        #expect(registry.magicContextRunner(computerID: client.computerID,
                                           harness: "opencode", session: session) == ChatRouting.Runner.thalamus)
        #expect(coordinator.fleetAdoptionCount == adoptions)

        #expect(await coordinator.pollOnce())
        #expect(await client.lookupCount == 2)
        #expect(coordinator.fleetAdoptionCount == adoptions)
    }

    private static let samples = TestFolders.fixtures
        .appendingPathComponent("agent-session-for-harness-v1")
    private let agent = "agent_route"

    @Test func sessionForHarnessKeepsItsPinnedBytes() throws {
        let bytes = try Data(contentsOf: Self.samples.appendingPathComponent("session-for-harness.json"))
        #expect(Self.sha(bytes) == "32ec4b73a8571b8d534b76c4858d4d0190063c8343fe5aea5f2630e50a2c9544")
        let provenance = try String(contentsOf: Self.samples.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(provenance.contains("`0722cdb021b5`"))
        #expect(provenance.contains("`agent-sessions-v1.5`"))
    }

    @Test func aSingleRowRebindingChangesTheRoute() async {
        let client = RouteComputer(session: "s", lookup: Self.row(runner: nil))
        #expect(await resolve(client, session: "s") == nil)
        await client.setLookup(Self.row(runner: "thalamus-harness"))
        #expect(await resolve(client, session: "s") == .occipital)
        #expect(await client.sessionCalls.isEmpty)
    }

    @Test func pinnedRepliesResolveThroughTheRealConnectionWithOnlyHarnessAndSession() async throws {
        let bytes = try Data(contentsOf: Self.samples.appendingPathComponent("session-for-harness.json"))
        let records = try #require(try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]])
        let expected: [SessionRouteLookup] = [.resolved(.occipital, runner: "broca"), .resolved(nil),
                                            .resolved(.occipital, runner: "broca"), .resolved(nil), .failed]
        try #require(records.count == expected.count)
        for (index, record) in records.enumerated() {
            let request = try #require(record["request"] as? [String: Any])
            let params = try #require(request["params"] as? [String: Any])
            let harness = try #require(params["harness"] as? String)
            let session = try #require(params["session"] as? String)
            let fixture = try await RouteWireFixture.connected(
                reply: JSONSerialization.data(withJSONObject: try #require(record["reply"])))
            let result = await SessionRouteResolver.lookup(
                client: fixture.manager, agentID: "agent_0000000000000101", harness: harness, session: session)
            #expect(result == expected[index], "sample \(index)")
            let calls = await fixture.peer.calls
            try #require(calls.count == 1)
            let call = calls[0]
            #expect(call.method == FedOperation.agentSessionForHarness.rawValue)
            #expect(call.module == "entorhinal")
            #expect(try JSONSerialization.jsonObject(with: call.params) as? NSDictionary == [
                "harness": harness, "session": session,
            ])
            await fixture.manager.disconnect()
            await fixture.session.disconnect()
        }
    }

    @Test func theRealConnectionCanResolveOccipitalAndAMissingCatalogOperation() async throws {
        for offersRead in [true, false] {
            let fixture = try await RouteWireFixture.connected(
                reply: Self.row(runner: "thalamus-harness"), offersRead: offersRead)
            let result = await SessionRouteResolver.lookup(
                client: fixture.manager, agentID: agent, harness: "opencode", session: "s")
            #expect(result == .resolved(offersRead ? .occipital : nil, runner: offersRead ? "thalamus-harness" : nil))
            #expect(await fixture.peer.calls.count == (offersRead ? 1 : 0))
            await fixture.manager.disconnect()
            await fixture.session.disconnect()
        }
    }

    /// Every runner whose chats Occipital serves reads through it, Pi included;
    /// an unknown runner still resolves to no route.
    @Test(arguments: ["broca", "thalamus-harness", "thalamus-pi"])
    func everyHostingRunnerReadsThroughOccipital(runner: String) async {
        let client = RouteComputer(session: "s", lookup: Self.row(runner: runner))
        #expect(await SessionRouteResolver.lookup(
            client: client, agentID: agent, harness: "pi", session: "s") == .resolved(.occipital, runner: runner))
    }

    @Test(arguments: [nil, "thalamus-harness"] as [String?])
    func aRowForAnotherAgentDoesNotProveEitherRoute(runner: String?) async {
        let client = RouteComputer(session: "s", lookup: Self.row(runner: runner, agentID: "another-agent"))
        #expect(await SessionRouteResolver.lookup(
            client: client, agentID: agent, harness: "opencode", session: "s") == .failed)
        #expect(await client.lookupCount == 1)
    }

    @Test func failedMalformedAndUnknownLookupsNeverStartSessionOperations() async throws {
        let invalid = [
            Data("{}".utf8),
            Data(#"{"result":{"agent_id":"agent_route"}}"#.utf8),
            Data(#"{"result":{"agent_id":"agent_route","runner":7}}"#.utf8),
            Self.row(runner: "new-runner"),
        ]
        for reply in invalid {
            let client = RouteComputer(session: "s", lookup: reply)
            try await assertClosed(client)
        }
        let failed = RouteComputer(session: "s", lookup: nil)
        try await assertClosed(failed)
        let occipital = RouteComputer(session: "s", lookup: Self.row(runner: "thalamus-harness"))
        let plain = PlainRouteComputer(base: occipital)
        #expect(await resolve(plain, session: "s") == nil, "a nil sessionReader must not become core")
        #expect(await occipital.sessionCalls.isEmpty)
    }


    @Test func bothHostedRunnersReadSendStopAndUploadThroughOccipital() async throws {
        for (runner, harness) in [("broca", "pi"), ("thalamus-harness", "opencode")] {
            let client = RouteComputer(session: "s", lookup: Self.row(runner: runner))
            let route = try #require(await SessionRouteResolver.resolve(
                client: client, agentID: agent, harness: harness, session: "s"))
            let binding = SessionRouteBinding(computer: 0, harness: harness, session: "s", route: route)
            let reader = binding.reader(over: client, allowsStop: true)
            _ = try await reader.call(method: FedOperation.sessionChatRead.rawValue, params: ["session": "s", "harness": harness])
            _ = try await reader.call(method: FedOperation.sessionStop.rawValue, params: ["session": "s", "harness": harness])
            let request = SendingCalls(client: { _ in client })
            let send = try JSONSerialization.data(withJSONObject: ["session": "s", "harness": harness, "text": "hello", "clientMessageId": "stable-id"])
            let end = await request.run(.init(computer: "route-computer", service: "occipital", operation: "session.enqueue_user_message", params: send))
            guard case .answered = end else { Issue.record("enqueue did not answer"); return }
            let begin = try JSONSerialization.data(withJSONObject: ["session": "s", "harness": harness, "name": "photo.jpg"])
            let upload = await request.run(.init(computer: "route-computer", service: "occipital", operation: "upload.begin", params: begin))
            guard case .answered = upload else { Issue.record("upload begin did not answer"); return }
            let calls = await client.sessionCalls
            #expect(calls.map(\.method) == ["session.chat_read", "session.stop", "session.enqueue_user_message", "upload.begin"])
            for call in calls {
                #expect(call.module == "occipital", "\(runner): \(call.method)")
                #expect(call.params["harness"] as? String == harness)
            }
        }
    }

    @Test func savedSharesMoveTheReaderButKeepTheirHarnessAndIdentity() throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let routeJSON = Data(#"{"module":"thalamus-harness","harness":"opencode"}"#.utf8)
        let route = try JSONDecoder().decode(ShareTargets.Route.self, from: routeJSON)
        #expect(route.module == "occipital")
        let item = ShareInboxItem(id: FedShareCodec.mintShareID(), createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                 target: .agent(agentId: agent, session: "s", harness: "opencode", computer: "route-computer"),
                                 text: "saved share", state: .notSent, route: route)
        try item.save(to: directory)
        let savedFile = ShareInboxItem.file(id: item.id, in: directory)
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: savedFile)) as? [String: Any])
        saved["route"] = try JSONSerialization.jsonObject(with: routeJSON)
        try JSONSerialization.data(withJSONObject: saved).write(to: savedFile)
        let restored = try #require(ShareInboxItem.loadAll(from: directory).first)
        #expect(restored == item)
        let caller = ShareCaller(harness: "phone", sessionId: "phone-session", callerDirectory: "/phone")
        #expect(try ShareCall.request(for: restored, caller: caller).module == "occipital")
        #expect(ShareCall.params(for: restored, caller: caller)["harness"] as? String == "opencode")
        #expect(ShareCall.params(for: restored, caller: caller)["clientMessageId"] as? String == item.id)
    }

    /// The program that installs harnesses has the same module. Only its own operations go there.
    @Test func appSourcesNameTheOldReaderOnlyAsARunnerConstant() throws {
        let root = TestFolders.repository
        var runnerConstants = 0
        for directory in ["Alfonso", "AlfonsoShare"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "HarnessInstallWire.swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                for line in source.split(separator: "\n") where line.contains("thalamus-harness") {
                    #expect(file.lastPathComponent == "ChatRouting.swift" && line.trimmingCharacters(in: .whitespaces).hasSuffix(#"static let thalamus = "thalamus-harness""#), "\(file.path): \(line)")
                    runnerConstants += 1
                }
            }
        }
        #expect(runnerConstants == 1)
    }

    @Test func anOpenBindingKeepsItsLastProvenRouteDuringFailures() {
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital)
        #expect(binding.refreshed(with: .failed) === binding)
        #expect(binding.lifetime.isActive)
        let moved = binding.refreshed(with: .resolved(.occipital, runner: "broca"))
        #expect(moved !== binding)
        #expect(!binding.lifetime.isActive)
        #expect(moved.refreshed(with: .failed) === moved)
        #expect(moved.route == .occipital)
    }


    @Test(arguments: [false, true])
    func aDecodedButUnroutableBindingClosesAnOpenRoute(missingModuleReader: Bool) async throws {
        let client = RouteComputer(session: "s", lookup: Self.row(runner: missingModuleReader ? "thalamus-harness" : "unknown-runner"))
        let lookupClient: any ManagementClient = missingModuleReader ? PlainRouteComputer(base: client) : client
        let old = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital, runner: "broca")
        let watch = try await old.reader(over: client).watch(
            method: FedOperation.sessionChatWatch.rawValue, params: ["session": "s"])
        let lookup = await SessionRouteResolver.lookup(client: lookupClient, agentID: agent, harness: "opencode", session: "s")
        #expect(lookup == .resolved(nil, runner: missingModuleReader ? "thalamus-harness" : "unknown-runner"))
        let updated = old.refreshed(with: lookup)
        #expect(updated !== old)
        #expect(updated.route == nil)
        #expect(!old.lifetime.isActive)
        let oldWatch = try #require(await client.moduleWatches[FedOperation.sessionChatWatch.rawValue]?.first)
        #expect(await WatchTestSupport.eventually { oldWatch.cancelCalled })
        do {
            _ = try await updated.reader(over: client).call(
                method: FedOperation.sessionChatRead.rawValue, params: ["session": "s"])
            Issue.record("an authoritative unsupported runner kept the old reader")
        } catch {}
        #expect(updated.route == nil && !old.lifetime.isActive)
        #expect(await client.sessionCalls.count == 1)
        await watch.cancel()
    }

    @Test func fixtureAndLiveDemoWithoutDirectoryProofHaveNoRoute() async {
        for demo in [false, true] {
            #expect(await resolve(FixtureManagementClient(liveDemo: demo), session: "demo-head") == nil)
        }
    }


    private func resolve(_ client: any ManagementClient, session: String) async -> SessionRoute? {
        await SessionRouteResolver.resolve(client: client, agentID: agent, harness: "opencode", session: session)
    }

    @Test func magicContextReadsNameTheLookedUpRunnerNotTheHarness() async throws {
        let client = RouteComputer(session: "s", lookup: Self.row(runner: "thalamus-harness"))
        let lookup = await SessionRouteResolver.lookup(
            client: client, agentID: agent, harness: "opencode2", session: "s")
        let binding = SessionRouteBinding(computer: 0, harness: "opencode2", session: "s", route: nil)
            .refreshed(with: lookup)
        #expect(binding.route == .occipital)
        let runner = try #require(binding.magicContextRunner)
        let breakdown = MagicContextReads.tokenBreakdownParams(runner: runner, harness: binding.harness, session: binding.session)
        let why = try MagicContextReads.cacheWhyParams(runner: runner, harness: binding.harness, session: binding.session, views: [1])
        let search = MagicContextReads.searchParams(query: "needle", runner: runner, harness: binding.harness, session: binding.session)
        let scope = try #require(search["scope"] as? [String: any Sendable])
        for params in [breakdown, why, scope] {
            let identity = try #require(params["session"] as? [String: String])
            #expect(identity == ["runner": "thalamus-harness", "harness": "opencode2", "session": "s"])
        }
    }

    @Test func magicContextRequiresAProvenRunnerAndKeepsPiAndBrocaIdentities() async throws {
        for (row, available, harness, expected) in [
            (Self.row(runner: nil), true, "opencode", nil as String?),
            (Self.missing, true, "opencode", nil),
            (Data("{}".utf8), false, "opencode", nil),
            (Self.row(runner: "thalamus-pi"), true, "pi", "thalamus-pi"),
            (Self.row(runner: "broca"), true, "broca", "broca"),
        ] {
            let client = RouteComputer(session: "s", lookup: row)
            await client.setAvailable(available)
            let lookup = await SessionRouteResolver.lookup(client: client, agentID: agent, harness: harness, session: "s")
            let binding = SessionRouteBinding(computer: 0, harness: harness, session: "s", route: nil).refreshed(with: lookup)
            guard let expected else { #expect(binding.magicContextRunner == nil); continue }
            let runner = try #require(binding.magicContextRunner)
            #expect(runner == expected)
            let breakdown = MagicContextReads.tokenBreakdownParams(runner: runner, harness: harness, session: "s")
            let why = try MagicContextReads.cacheWhyParams(runner: runner, harness: harness, session: "s", views: [1])
            let search = MagicContextReads.searchParams(query: "needle", runner: runner, harness: harness, session: "s")
            let scope = try #require(search["scope"] as? [String: any Sendable])
            for params in [breakdown, why, scope] {
                #expect(params["session"] as? [String: String] == ["runner": expected, "harness": harness, "session": "s"])
            }
        }
    }

    @Test func unknownAndSavedRoutesDoNotGuessAMagicContextRunner() throws {
        for route: SessionRoute? in [nil, .occipital] {
            let binding = SessionRouteBinding(computer: 0, harness: "opencode2", session: "s", route: route,
                                              confirmedThisLaunch: false)
            #expect(binding.magicContextRunner == nil)
            #expect(binding.refreshed(with: .failed).magicContextRunner == nil)
        }
        let unsupported = SessionRouteBinding(computer: 0, harness: "opencode2", session: "s", route: nil)
            .refreshed(with: .resolved(nil, runner: "unserved"))
        #expect(unsupported.magicContextRunner == nil)
        let legacy = Data(#"[{"key":{"computer":"a","harness":"opencode2","session":"s"},"route":"thalamus"}]"#.utf8)
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("proofs.json")
        try legacy.write(to: file)
        let saved = SessionRouteRegistry(proofFile: file).binding(computer: 0, computerID: "a", harness: "opencode2", session: "s")
        #expect(saved.route == .occipital)
        #expect(saved.magicContextRunner == nil)
        let learned = saved.refreshed(with: .resolved(.occipital, runner: "thalamus-harness"))
        #expect(learned.magicContextRunner == "thalamus-harness")
        let moved = learned.refreshed(with: .resolved(.occipital, runner: "thalamus-pi"))
        #expect(moved !== learned)
        #expect(moved.magicContextRunner == "thalamus-pi")
        #expect(!learned.lifetime.isActive)
    }

    @Test(arguments: [nil, .occipital] as [SessionRoute?])
    func homeWaitsForRunnerProofBeforeReadingMagicContext(savedRoute: SessionRoute?) async throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("proofs.json")
        let session = "context_\(UUID().uuidString)"
        let harness = "opencode2"
        let runner: String? = "thalamus-harness"
        let expectedRunner = runner ?? harness
        let client = RouteComputer(session: session, lookup: Self.row(runner: runner, session: session), harness: harness)
        if let savedRoute {
            SessionRouteRegistry(proofFile: file).publish(
                SessionRouteBinding(computer: 0, harness: harness, session: session, route: savedRoute), computerID: client.computerID)
        }
        let registry = SessionRouteRegistry(proofFile: file)
        await client.holdNextLookup()
        var details: DetailsRoute?
        let coordinator = HomeShellLiveCoordinator(client: client, pushDetails: { details = $0 },
                                                   outbox: .scratch(), sentMessages: .scratch(), routeRegistry: registry, fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        await coordinator.pollOnce()
        let pending = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        pending.loadViewIfNeeded()
        pending.isInView = true
        pending.viewDidAppear(false)
        #expect(await WatchTestSupport.eventually { await client.hasHeldLookup })
        #expect(pending.sessionRunner == nil)
        pending.openAgentDetails?()
        #expect(try #require(details).runner == nil)
        #expect(await client.calls.filter { $0.method == FedOperation.sessionDataRead.rawValue }.isEmpty)

        await client.releaseLookup(Self.row(runner: runner, session: session))
        #expect(await WatchTestSupport.eventually {
            (coordinator.chatController(for: agent) as? AlfonChatViewController)?.sessionRunner == expectedRunner
        })
        let confirmed = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        // Without a saved route the chat could not read, so the proven route
        // replaces it. A saved route already read through the same service, and
        // the runner proof only names its runner, so that chat stays.
        if savedRoute == nil {
            #expect(confirmed !== pending, "a route proof replaces the chat that had no route")
        } else {
            #expect(confirmed === pending, "a runner proof for the saved route keeps the chat")
        }
        confirmed.loadViewIfNeeded()
        confirmed.isInView = true
        confirmed.viewDidAppear(false)
        defer { confirmed.viewWillDisappear(false) }
        #expect(await WatchTestSupport.eventually {
            await client.calls.contains { $0.method == FedOperation.sessionDataRead.rawValue }
        })
        let read = try #require(await client.calls.first { $0.method == FedOperation.sessionDataRead.rawValue })
        #expect(read.params["session"] as? [String: String] == ["runner": expectedRunner, "harness": harness, "session": session])
        confirmed.openAgentDetails?()
        #expect(try #require(details).runner == expectedRunner)
        #expect(details?.harness == harness)
    }

    @Test func aFirstLookupConfirmingTheSavedRouteKeepsTheOpenChatAndItsWatch() async throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("proofs.json")
        let session = "confirm_\(UUID().uuidString)"
        let client = RouteComputer(session: session, lookup: Self.row(runner: "broca", session: session))
        SessionRouteRegistry(proofFile: file).publish(
            SessionRouteBinding(computer: 0, harness: "opencode", session: session, route: .occipital),
            computerID: client.computerID)
        await client.holdNextLookup()
        let registry = SessionRouteRegistry(proofFile: file)
        let coordinator = HomeShellLiveCoordinator(client: client, outbox: .scratch(), sentMessages: .scratch(), routeRegistry: registry, fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        await coordinator.pollOnce()
        let chat = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        chat.loadViewIfNeeded()
        chat.isInView = true
        chat.viewDidAppear(false)
        #expect(await WatchTestSupport.eventually { await client.hasHeldLookup })
        // A watch on the chat's route generation, opened as the chat's own
        // list opens it: a rebuild closes that generation.
        let gate = registry.binding(computer: 0, computerID: client.computerID, harness: "opencode", session: session)
        let reader = gate.reader(over: client)
        let method = FedOperation.sessionChatWatch.rawValue
        let opened = try await reader.watch(method: method, params: ["session": session, "harness": "opencode"])
        let watch = try #require(await client.moduleWatches[method]?.first)

        await client.releaseLookup(Self.row(runner: "broca", session: session))
        #expect(await WatchTestSupport.eventually { chat.sessionRunner == "broca" })
        await WatchTestSupport.settle()
        #expect(coordinator.chatController(for: agent) === chat, "the confirmed chat was rebuilt")
        #expect(gate.lifetime.isActive, "the confirmed chat's route generation was closed")
        #expect(!watch.cancelCalled, "the confirmed chat's watch was closed")
        await opened.cancel()
    }

    private func assertClosed(_ client: RouteComputer) async throws {
        let route = await resolve(client, session: "s")
        #expect(route == nil)
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: route)
        let reader = binding.reader(over: client)
        do {
            _ = try await reader.call(method: FedOperation.sessionChatRead.rawValue, params: ["session": "s"])
            Issue.record("unresolved route accepted a read")
        } catch {}
        do {
            _ = try await reader.watch(method: FedOperation.sessionChatWatch.rawValue, params: ["session": "s"])
            Issue.record("unresolved route accepted a watch")
        } catch {}
        #expect(await client.sessionCalls.isEmpty)
    }

    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated fileprivate static func row(runner: String?, session: String = "s", agentID: String = "agent_route") -> Data {
        FleetTestReplies.data(["result": [
            "agent_id": agentID, "harness": "opencode", "session": session,
            "runner": runner as Any? ?? NSNull(),
        ]])
    }

    fileprivate static var missing: Data {
        Data(#"{"code":"not_found","message":"no row","detail":null}"#.utf8)
    }

    fileprivate static func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("session-route-\(UUID().uuidString)")
    }
}

@MainActor
extension SessionRouteTests {
    @Test func anUnreadableChatRechecksAfterAMinuteAndOpensWhenItsRunnerAppears() async throws {
        let session = "unavailable_\(UUID().uuidString)"
        let client = RouteComputer(session: session, lookup: Self.row(runner: "unsupported", session: session))
        let clock = ReadTestClock()
        let registry = SessionRouteRegistry()
        let coordinator = HomeShellLiveCoordinator(client: client, outbox: .scratch(), sentMessages: .scratch(), routeRegistry: registry,
            fleetCache: nil, now: clock.now)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        await coordinator.pollOnce()
        _ = coordinator.chatController(for: agent)
        try #require(await WatchTestSupport.eventually { await client.lookupCount == 1 })
        let unavailable = coordinator.chatController(for: agent)
        #expect(await client.sessionCalls.isEmpty)
        clock.advance(59)
        await coordinator.pollOnce()
        #expect(await client.lookupCount == 1)
        await client.setHeadRunner("broca")
        clock.advance(1)
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually {
            await client.lookupCount == 2 && coordinator.chatController(for: agent) !== unavailable
        })
        #expect(registry.binding(computer: 0, computerID: client.computerID,
                                harness: "opencode", session: session).route == .occipital)
    }

    @Test func aBindingChangeRebuildsHomeAndLookupFailuresDoNot() async throws {
        let client = RouteComputer(session: "s_\(UUID().uuidString)", lookup: Self.row(runner: "broca"))
        let clock = ReadTestClock()
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = HomeShellLiveCoordinator(
            client: client, boardSnapshots: BoardSnapshotStore(directory: directory),
            outbox: OutboxDriver.scratch(), sentMessages: .scratch(), fleetCache: nil, now: clock.now)
        let home = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: home)
        // A chat is read only while its page stands in a window.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer {
            coordinator.stopPolling()
            coordinator.stopWatches()
            coordinator.releaseToasts()
            window.isHidden = true
            window.rootViewController = nil
        }
        await coordinator.pollOnce()
        home.openBoard(agent)
        window.layoutIfNeeded()
        let method = FedOperation.sessionChatWatch.rawValue
        try #require(await WatchTestSupport.eventually(seconds: 20) { await client.moduleWatches[method]?.isEmpty == false })
        let old = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        await client.setLookup(nil)
        clock.advance(60)
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually { coordinator.sessionRouteLookupCount == 0 })
        #expect(coordinator.chatController(for: agent) === old)
        let before = await client.moduleWatches[method] ?? []
        await client.setHeadRunner("thalamus-harness")
        clock.advance(60)
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually { coordinator.chatController(for: agent) !== old })
        let new = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        defer { new.invalidateSessionRoute() }
        #expect(!home.children.contains { $0 === old })
        // The chat goes on in the new service, and nobody listens to the old one.
        #expect(await WatchTestSupport.eventually(seconds: 20) {
            await (client.moduleWatches[method] ?? []).count > before.count
        })
        #expect(await WatchTestSupport.eventually { before.allSatisfy(\.cancelCalled) })
        #expect(await client.sessionCalls.filter { $0.method == method }.allSatisfy { $0.module == "occipital" })
    }

    /// Once the session route changes, an old read and watch can't change the open chat.
    @Test func aRouteChangeDropsWhatTheOldRouteStillAnswers() async throws {
        let client = RouteComputer(session: "s", lookup: nil)
        await client.holdRead()
        let old = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital, runner: "broca")
        let params: [String: any Sendable] = ["session": "s", "harness": "opencode"]
        let read = Task { try await old.reader(over: client).call(method: FedOperation.sessionChatRead.rawValue, params: params) }
        let watch = try await old.reader(over: client).watch(method: FedOperation.sessionChatWatch.rawValue, params: params)
        var notices: [Data] = []
        let noticeTask = Task {
            for await event in watch.events {
                if case .notice(let data) = event { notices.append(data) }
            }
        }
        try #require(await WatchTestSupport.eventually { await client.hasHeldRead })

        let new = old.refreshed(with: .resolved(.occipital, runner: "thalamus-harness"))
        let answer = try await new.reader(over: client).call(method: FedOperation.sessionChatRead.rawValue, params: params)
        #expect(String(decoding: answer, as: UTF8.self).contains("new-route"))
        await client.releaseOldWork()
        do {
            _ = try await read.value
            Issue.record("A late read crossed the route lifetime fence")
        } catch { #expect(error is CancellationError) }
        await noticeTask.value
        #expect(notices.isEmpty)
        #expect(client.oldWatch.cancelCalled)
        #expect(await client.sessionCalls.allSatisfy { $0.method != FedOperation.sessionEnqueueUserMessage.rawValue })
        #expect(new.route == .occipital)
    }

    @Test func openedAndNearbyChatsAreThrottledWhileUnopenedAgentsAreNotLookedUp() async throws {
        let clock = ReadTestClock()
        let agents = Dictionary(uniqueKeysWithValues: (0..<8).map { ("agent_\($0)", "session_\($0)_\(UUID().uuidString)") })
        let client = RouteComputer(session: "unused", lookup: Self.row(runner: "broca"), agents: agents)
        let registry = SessionRouteRegistry()
        let coordinator = HomeShellLiveCoordinator(
            client: client, outbox: OutboxDriver.scratch(), sentMessages: .scratch(),
            routeRegistry: registry, fleetCache: nil, now: clock.now)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        // The client counts a request before the coordinator takes its answer, and nobody is looked up again while one is on its way.
        func lookedUp(_ count: Int) async -> Bool {
            await WatchTestSupport.eventually { await client.lookupCount == count && coordinator.sessionRouteLookupCount == 0 }
        }
        await coordinator.pollOnce()
        #expect(await lookedUp(3))
        let opened = try #require(home.focusedAgentID)
        let firstAgents = Set(await client.lookupAgents)
        #expect(firstAgents.contains(opened))
        #expect(firstAgents.count == 3, "only the mounted chat and two hidden-refresh candidates need routes")
        for _ in 0..<3 {
            clock.advance(5)
            await coordinator.pollOnce()
        }
        #expect(await client.lookupCount == 3)
        #expect(Set(await client.lookupAgents) == firstAgents)

        home.rebuildChat(for: opened)
        #expect(await lookedUp(4))
        clock.advance(60)
        await coordinator.pollOnce()
        #expect(await lookedUp(7))
        coordinator.setSceneState(.background)
        coordinator.setSceneState(.foregroundInactive)
        #expect(await lookedUp(10))
    }

    @Test func unresolvedRoutesRetryEachPollButKeepOnlyOneLookupInFlight() async throws {
        let client = RouteComputer(session: "unresolved_\(UUID().uuidString)", lookup: nil)
        let coordinator = HomeShellLiveCoordinator(
            client: client, outbox: .scratch(), sentMessages: .scratch(), routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually { await client.lookupCount == 1 })
        // The client counts a request before the coordinator adopts its failure.
        #expect(await WatchTestSupport.eventually { coordinator.sessionRouteLookupCount == 0 })
        await client.holdNextLookup()
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually { await client.hasHeldLookup })
        await coordinator.pollOnce()
        #expect(await client.lookupCount == 2)
        await client.releaseLookup(nil)
        #expect(await WatchTestSupport.eventually { coordinator.sessionRouteLookupCount == 0 })
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually { await client.lookupCount == 3 })
    }

    @Test func savedProofIsScopedByComputerHarnessAndSession() throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("proofs.json")
        let writer = SessionRouteRegistry(proofFile: file)
        writer.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital), computerID: "computer-a")
        let relaunched = SessionRouteRegistry(proofFile: file)
        let saved = relaunched.binding(computer: 4, computerID: "computer-a", harness: "opencode", session: "s")
        #expect(saved.route == .occipital)
        #expect(!saved.confirmedThisLaunch)
        #expect(relaunched.binding(computer: 0, computerID: "computer-b", harness: "opencode", session: "s").route == nil)
        #expect(relaunched.binding(computer: 0, computerID: "computer-a", harness: "pi", session: "s").route == nil)
        #expect(relaunched.binding(computer: 0, computerID: "computer-a", harness: "opencode", session: "other").route == nil)
    }


    @Test func aFailedLookupKeepsSavedProofReadsButDoesNotAuthorizeSends() async throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("proofs.json")
        let writer = SessionRouteRegistry(proofFile: file)
        writer.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital), computerID: "route-computer")
        let registry = SessionRouteRegistry(proofFile: file)
        let binding = registry.binding(computer: 0, computerID: "route-computer", harness: "opencode", session: "s")
        let client = RouteComputer(session: "s", lookup: nil)
        let result = await SessionRouteResolver.lookup(client: client, agentID: agent, harness: "opencode", session: "s")
        #expect(result == .failed)
        #expect(binding.refreshed(with: result) === binding)
        registry.publish(binding, computerID: client.computerID)
        _ = try await binding.reader(over: client).call(method: FedOperation.sessionChatRead.rawValue, params: ["session": "s"])
        #expect(!binding.confirmedThisLaunch)
        #expect(await client.sessionCalls.map(\.method) == [FedOperation.sessionChatRead.rawValue])
    }

    @Test func contradictingASavedRouteProofRebuildsTheChatAndForgetsTheProof() async throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("proofs.json")
        let session = "contradicted_\(UUID().uuidString)"
        // The directory names a runner the phone can't route, so the lookup
        // proves no route and contradicts the saved Occipital proof.
        let client = RouteComputer(session: session, lookup: Self.row(runner: "unknown-runner", session: session))
        let writer = SessionRouteRegistry(proofFile: file)
        writer.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: session, route: .occipital), computerID: client.computerID)
        let registry = SessionRouteRegistry(proofFile: file)
        await client.holdNextLookup()
        let coordinator = HomeShellLiveCoordinator(client: client, outbox: .scratch(), sentMessages: .scratch(), routeRegistry: registry, fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        await coordinator.pollOnce()
        let old = coordinator.chatController(for: "agent_route")
        let lifetime = try #require(registry.chatReadLifetime(computerID: client.computerID, harness: "opencode", session: session))
        #expect(await WatchTestSupport.eventually { await client.hasHeldLookup })
        await client.releaseLookup(Self.row(runner: "unknown-runner", session: session))
        #expect(await WatchTestSupport.eventually { coordinator.chatController(for: "agent_route") !== old })
        #expect(!lifetime.isActive)
        #expect(SessionRouteRegistry(proofFile: file).binding(computer: 0, computerID: client.computerID, harness: "opencode", session: session).route == nil)
    }
}

extension SessionRouteTests {
    @Test func shareTargetsRepublishWhenAnUnconfirmedRouteBecomesConfirmed() async throws {
        let directory = Self.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = RouteComputer(session: "share_\(UUID().uuidString)", lookup: nil)
        await client.holdNextLookup()
        let registry = SessionRouteRegistry()
        let publisher = ShareTargetsPublisher(root: directory)
        let outbox = OutboxDriver.scratch()
        let coordinator = HomeShellLiveCoordinator(client: client,
            boardSnapshots: BoardSnapshotStore(directory: directory.appendingPathComponent("boards")),
            outbox: outbox, sentMessages: .scratch(), routeRegistry: registry, fleetCache: nil, shareTargets: publisher)
        defer { coordinator.stopPolling(); coordinator.stopWatches() }
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually { await client.hasHeldLookup })
        let initial = try #require(ShareTargets.load(from: directory)?.agents.first)
        #expect(initial.route == nil)
        await client.releaseLookup(Self.row(runner: ChatRouting.Runner.thalamus))
        #expect(await WatchTestSupport.eventually { ShareTargets.load(from: directory)?.agents.first?.route != nil })
        let route = try #require(ShareTargets.load(from: directory)?.agents.first?.route)
        #expect(route.module == ModuleRoutedClient.sessionReaderModule)
        #expect(route.harness == "opencode")
    }
}

private actor RouteComputer: ModuleRoutingClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
        let module: String?
    }
    nonisolated let computerID: String? = "route-computer"
    nonisolated let oldWatch = ScriptedWatch()
    private let session: String
    private let harness: String
    private let agents: [String: String]
    private var lookup: Data?
    private var available = true
    private var holdOldWork = false
    private var sendRefusal: Data?
    private var readRefusal: ManagementCallError?
    private(set) var moduleWatches: [String: [ScriptedWatch]] = [:]
    private var holdLookup = false
    private var lookupWait: CheckedContinuation<Data, any Error>?
    private var readWait: CheckedContinuation<Data, any Error>?
    private var sendWait: CheckedContinuation<Data, any Error>?
    private(set) var calls: [Call] = []
    var sessionCalls: [Call] { calls.filter { $0.method.hasPrefix("session.") || $0.method.hasPrefix("attachment.") || $0.method.hasPrefix("upload.") } }
    var hasHeldRead: Bool { readWait != nil }
    var hasHeldLookup: Bool { lookupWait != nil }
    var lookupCount: Int { calls.filter { $0.method == FedOperation.agentSessionForHarness.rawValue }.count }
    var lookupAgents: [String] {
        calls.filter { $0.method == FedOperation.agentSessionForHarness.rawValue }.compactMap { call in
            agents.first { $0.value == call.params["session"] as? String }?.key
        }
    }

    init(session: String, lookup: Data?, agents: [String: String]? = nil, harness: String = "opencode") {
        self.session = session
        self.harness = harness
        self.lookup = lookup
        self.agents = agents ?? ["agent_route": session]
    }
    func setLookup(_ data: Data?) { lookup = data }
    func setSendRefusal(_ data: Data) { sendRefusal = data }
    func setReadRefusal(_ error: ManagementCallError?) { readRefusal = error }
    func setAvailable(_ value: Bool) { available = value }
    func holdNextLookup() { holdLookup = true }
    func releaseLookup(_ reply: Data?) {
        holdLookup = false
        if let reply { lookupWait?.resume(returning: reply) }
        else { lookupWait?.resume(throwing: URLError(.cannotConnectToHost)) }
        lookupWait = nil
    }
    func setHeadRunner(_ runner: String) {
        lookup = SessionRouteTests.row(runner: runner, session: session)
    }
    func holdRead() { holdOldWork = true }
    func releaseOldWork() {
        holdOldWork = false
        readWait?.resume(returning: Data(#"{"entries":[],"from":"old-route"}"#.utf8))
        readWait = nil
        oldWatch.send(.notice(Data(#"{"entries":[],"from":"old-route"}"#.utf8)))
        sendWait?.resume(returning: Data(#"{"ok":true}"#.utf8))
        sendWait = nil
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.agentSessionForHarness.rawValue ? available : true
    }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        guard dispatchAllowed?() ?? true else { throw CancellationError() }
        return try await answer(method: method, params: params, module: module)
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await answer(method: method, params: params, module: nil)
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await answer(method: method, params: params, module: module)
    }
    private func answer(method: String, params: [String: any Sendable], module: String?) async throws -> Data {
        calls.append(Call(method: method, params: params, module: module))
        if ["session.chat_read", "session.transcript_page", "session.details"].contains(method),
           let readRefusal { throw readRefusal }
        switch method {
        case FedOperation.uploadBegin.rawValue: return Data(#"{"result":{"upload_id":"photo","chunk_bytes":1024}}"#.utf8)
        case FedOperation.agentSessionForHarness.rawValue:
            let reply: Data
            if holdLookup { reply = try await withCheckedThrowingContinuation { lookupWait = $0 } }
            else {
                guard let lookup else { throw URLError(.cannotConnectToHost) }
                reply = lookup
            }
            let decoded = try FedManagementClient.decodeReply(body: reply, method: method)
            if agents.count > 1, var row = try JSONSerialization.jsonObject(with: decoded) as? [String: Any],
               let id = agents.first(where: { $0.value == params["session"] as? String })?.key {
                row["agentId"] = id
                return try JSONSerialization.data(withJSONObject: row)
            }
            return decoded
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half(agents.keys.sorted().map { id in
                ["agentId": id, "displayName": id, "residence": [
                    "harness": harness, "state": "active", "session": agents[id]!,
                ]] as [String: Any]
            }, method: method)
        case FedOperation.agentWhereMany.rawValue:
            return FleetTestReplies.data(["agents": (params["agentIds"] as? [String] ?? []).map {
                ["agentId": $0, "known": true, "status": "held_here", "epoch": 1, "stale": false, "readAtMs": 1] as [String: Any]
            }])
        case FedOperation.agentAvatarRead.rawValue: return Data(#"{"avatars":[]}"#.utf8)
        case FedOperation.sessionChatRead.rawValue:
            if holdOldWork && readWait == nil { return try await withCheckedThrowingContinuation { readWait = $0 } }
            return Data(#"{"entries":[],"from":"new-route"}"#.utf8)
        case FedOperation.sessionEnqueueUserMessage.rawValue:
            if let sendRefusal { return try FedManagementClient.decodeReply(body: sendRefusal, method: method) }
            if holdOldWork { return try await withCheckedThrowingContinuation { sendWait = $0 } }
            return Data(#"{"ok":true}"#.utf8)
        default: return Data("{}".utf8)
        }
    }
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        calls.append(Call(method: method, params: params, module: nil))
        return oldWatch
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        calls.append(Call(method: method, params: params, module: module))
        let watch = holdOldWork ? oldWatch : ScriptedWatch()
        moduleWatches[method, default: []].append(watch)
        return watch
    }
}

private struct PlainRouteComputer: ManagementClient {
    let base: RouteComputer
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await base.call(method: method, params: params)
    }
}

private struct RouteWireFixture {
    let session: SubcFedClient
    let peer: RouteWirePeer
    let manager: FedManagementClient

    static func connected(reply: Data, offersRead: Bool = true, watchEnd: Data? = nil,
                          refusedRead: FedOperation? = nil) async throws -> Self {
        let peer = RouteWirePeer(reply: reply, offersRead: offersRead, watchEnd: watchEnd, refusedRead: refusedRead)
        let profile = try FedPeerProfile(
            peerIdentity: "route-test", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: RouteDialFactory(peer: peer))
        try await session.connect()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "route-test"),
            account: FedSettings(), dialOverride: { session })
        return Self(session: session, peer: peer, manager: manager)
    }
}

private struct RouteDialFactory: FedCandidateDialFactory {
    let peer: RouteWirePeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}

private actor RouteWirePeer: FedSessionByteTransport {
    struct Call: Sendable {
        let method: String
        let module: String?
        let params: Data
    }
    let wire = FedLoopbackByteTransport()
    let reply: Data
    let offersRead: Bool
    let watchEnd: Data?
    let refusedRead: FedOperation?
    let features: Set<String>
    var helloAnswered = false
    private(set) var calls: [Call] = []

    init(reply: Data, offersRead: Bool, watchEnd: Data?, refusedRead: FedOperation?) {
        self.reply = reply
        self.offersRead = offersRead
        self.watchEnd = watchEnd
        self.refusedRead = refusedRead
        features = watchEnd == nil ? ["mgmt-v1", "effects-v1"] : ["mgmt-v1", "effects-v1", "subscribe-v1"]
    }
    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func send(_ data: Data) async throws {
        try await wire.send(data)
        let request = try FedFrameCodec.decode(data, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        if request.header["type"] == .string("subscribe") {
            let id = try #require(request.header["id"])
            let open = FedFrame(type: "open", fields: ["id": id])
            let end = FedFrame(type: "end", fields: ["id": id, "reason": .string("module_error")],
                               body: try #require(watchEnd))
            for frame in [open, end] {
                await wire.enqueueInbound(try FedFrameCodec.encode(frame, negotiationComplete: true, negotiatedFeatures: features))
            }
            return
        }
        let response: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered = true
            let hello = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
            var fields = hello.header.dictionary
            if watchEnd != nil { fields["max_subscriptions"] = .integer(16) }
            response = FedFrame(header: FedJSONObject(fields))
        case .catalog:
            let operations: [[String: Any]] = offersRead
                ? [["name": FedOperation.agentSessionForHarness.rawValue, "kind": "query"]] : []
            var modules: [[String: Any]] = [["module_id": "entorhinal", "management": ["operations": operations]]]
            if watchEnd != nil {
                modules.append(["module_id": "occipital", "management": ["operations": [
                    ["name": "session.chat_watch", "kind": "query", "delivery": "watch"],
                ]]])
            } else if let refusedRead {
                modules.append(["module_id": "occipital", "management": ["operations": [
                    ["name": refusedRead.rawValue, "kind": "query"],
                ]]])
            }
            response = FedFrame(type: "catalog", fields: ["generation": .integer(1)],
                                body: try JSONSerialization.data(withJSONObject: ["modules": modules]))
        case .call:
            let head = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            let method = try #require(head["method"] as? String)
            let params = try #require(head["params"] as? [String: Any])
            let module: String?
            if case let .string(value) = request.header["module"] { module = value } else { module = nil }
            calls.append(Call(method: method, module: module, params: try JSONSerialization.data(withJSONObject: params)))
            response = FedFrame(type: "call_frame", fields: [
                "effect": try #require(request.header["effect"]),
                "k": .string(method == refusedRead?.rawValue ? "error" : "response"),
                "binary": .boolean(false), "last": .boolean(true),
            ], body: reply)
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(response, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}

extension SessionRouteTests {
    @Test func pinnedReadRefusalsKeepTheirCauseThroughFedCalls() async throws {
        for (file, operation, body, expected) in try ChatLoadProblemTestsHelpers.readCauseSamples() {
            let fixture = try await RouteWireFixture.connected(reply: body, refusedRead: operation)
            do {
                _ = try await fixture.manager.call(method: operation.rawValue, params: ["session": "ses_head"],
                                                   module: "occipital")
                Issue.record("\(file) must arrive as a module refusal")
            } catch {
                #expect(error.managementCode == "provider_unavailable", "\(file)")
                #expect(error.managementFedFailure != nil, "\(file) must arrive through the SDK's error frame")
                #expect(ChatLoadProblem(error).sentence(computerName: "Studio") == expected, "\(file)")
            }
            await fixture.session.disconnect()
        }
    }

    @Test func aFedWatchEndKeepsTheReadRefusalCause() async throws {
        let samples = try ChatLoadProblemTestsHelpers.readCauseSamples()
        let sample = try #require(samples.first { $0.file == "01-page-key-unavailable.json" })
        let fixture = try await RouteWireFixture.connected(reply: Data(), watchEnd: sample.body)
        let watch = try await fixture.manager.watch(method: "session.chat_watch",
                                                    params: ["harness": "opencode", "session": "ses_head"],
                                                    module: "occipital")
        var received: ManagementWatchEnd?
        for await event in watch.events {
            if case .ended(let end) = event { received = end; break }
        }
        await watch.cancel()
        await fixture.session.disconnect()
        let end = try #require(received)
        #expect(end.moduleErrorDetail == .object(["cause": .string("key_unavailable")]))
        #expect(ChatLoadProblem(end).sentence(computerName: "Studio") == sample.expected)
    }

    @Test(arguments: [
        (#"{"runner":null}"#, ManagementRouteHint.runner(nil)),
        (#"{"runner":"prefrontal"}"#, .runner("prefrontal")),
        (#"{"runner":42}"#, nil),
        (#"{}"#, nil),
    ] as [(String, ManagementRouteHint?)])
    func aFedWatchEndPreservesOnlyStructuredRunnerHints(sample: (String, ManagementRouteHint?)) async throws {
        let refusal = Data("{\"code\":\"session_unknown\",\"message\":\"head moved\",\"detail\":\(sample.0)}".utf8)
        let fixture = try await RouteWireFixture.connected(reply: Data("{}".utf8), watchEnd: refusal)
        let watch = try await fixture.manager.watch(method: "session.chat_watch",
                                                    params: ["harness": "opencode", "session": "s"],
                                                    module: "occipital")
        var received: ManagementWatchEnd?
        for await event in watch.events {
            if case .ended(let end) = event { received = end; break }
        }
        let end = try #require(received)
        #expect(end.reason == ManagementWatchEnd.moduleError)
        #expect(end.moduleErrorCode == "session_unknown")
        #expect(end.moduleErrorMessage == "head moved")
        #expect(end.routeHint == sample.1)
        #expect(SessionRouteRefusal.requestsLookup(end) == (sample.1 != nil))
        await watch.cancel()
        await fixture.session.disconnect()
    }

    private static var hintedUnknownSession: ManagementCallError {
        ManagementCallError(message: "The head moved", code: "session_unknown", routeHint: .runner(nil))
    }

    private func routedReadFixture(session: String, route: SessionRoute = .occipital) async throws -> (
        client: RouteComputer, coordinator: HomeShellLiveCoordinator, home: HomeViewController,
        chat: AlfonChatViewController, reader: any ManagementClient
    ) {
        let client = RouteComputer(session: session, lookup: route == .occipital
            ? Self.row(runner: "thalamus-harness", session: session) : Self.missing)
        let registry = SessionRouteRegistry()
        let coordinator = HomeShellLiveCoordinator(client: client, outbox: .scratch(), sentMessages: .scratch(), routeRegistry: registry, fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        home.loadViewIfNeeded()
        coordinator.attach(to: home)
        await coordinator.pollOnce()
        #expect(await WatchTestSupport.eventually {
            registry.binding(computer: 0, computerID: client.computerID, harness: "opencode", session: session).route == route
        })
        let chat = try #require(coordinator.chatController(for: agent) as? AlfonChatViewController)
        chat.loadViewIfNeeded()
        // The chat asks for its details as it's built. That answer comes first,
        // so a test's refusal meets only what the test asks.
        await chat.sessionStop.detailsReadTaskForTesting?.value
        coordinator.stopPolling()
        coordinator.stopWatches()
        return (client, coordinator, home, chat, chat.linkScope.client)
    }

    /// The service says that the Fonso isn't there any more. The chat asks it
    /// nothing until the directory has said where the Fonso is.
    @Test(arguments: [false, true])
    func aHintedWatchEndForcesLookupBeforeTheChatAsksTheOldRouteAgain(lookupFails: Bool) async throws {
        let session = "watch_move_\(UUID().uuidString)"
        let fixture = try await routedReadFixture(session: session)
        defer { fixture.chat.invalidateSessionRoute() }
        let method = FedOperation.sessionChatWatch.rawValue
        let feed = try ChatListFeed(client: fixture.reader, session: session, harness: "opencode")
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { await fixture.client.moduleWatches[method]?.count == 1 })
        let watch = try #require(await fixture.client.moduleWatches[method]?.first)
        await fixture.client.holdNextLookup()
        watch.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.moduleError,
                                            moduleErrorCode: "session_unknown", routeHint: .runner("core"))))
        #expect(await WatchTestSupport.eventually { await fixture.client.hasHeldLookup })
        #expect(await fixture.client.lookupCount == 2)
        await feed.connectionMayBeBack()
        await WatchTestSupport.settle()
        #expect(await fixture.client.moduleWatches[method]?.count == 1)
        await fixture.client.releaseLookup(lookupFails ? nil : Self.missing)
        #expect(await WatchTestSupport.eventually { watch.cancelCalled })
        await feed.connectionMayBeBack()
        await WatchTestSupport.settle()
        #expect(await fixture.client.moduleWatches[method]?.count == 1)
        #expect(await fixture.client.lookupCount == 2)
        await feed.close()
    }

    @Test func concurrentHintedReadRefusalsJoinOneForcedLookup() async throws {
        let session = "concurrent_move_\(UUID().uuidString)"
        let fixture = try await routedReadFixture(session: session)
        defer { fixture.chat.invalidateSessionRoute() }
        await fixture.client.setReadRefusal(Self.hintedUnknownSession)
        await fixture.client.holdNextLookup()
        let before = await fixture.client.sessionCalls.count
        let reads = ["session.chat_read", "session.transcript_page", "session.details"].map { method in
            Task {
                do {
                    _ = try await fixture.reader.call(method: method, params: ["session": session, "harness": "opencode"])
                    return false
                } catch { return error is CancellationError }
            }
        }
        #expect(await WatchTestSupport.eventually {
            let held = await fixture.client.hasHeldLookup
            let calls = await fixture.client.sessionCalls.count
            return held && calls >= before + 3
        })
        await WatchTestSupport.settle()
        #expect(await fixture.client.lookupCount == 2)
        await fixture.client.releaseLookup(nil)
        for read in reads { #expect(await read.value) }
        #expect(await fixture.client.lookupCount == 2)
    }

    @Test func onlyADirectoryProofReopensWatchesAfterAHintedRefusal() async throws {
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital)
        let client = RouteComputer(session: "s", lookup: nil)
        let reader = binding.reader(over: client, recheckRoute: {})
        await client.setReadRefusal(Self.hintedUnknownSession)
        do {
            _ = try await reader.call(method: "session.details", params: ["session": "s"])
            Issue.record("The hinted refusal was accepted")
        } catch { #expect(error is CancellationError) }
        #expect(!binding.lifetime.permitsWatches)
        _ = binding.refreshed(with: .failed)
        #expect(!binding.lifetime.permitsWatches)
        do {
            _ = try await reader.watch(method: "session.chat_watch", params: ["session": "s"])
            Issue.record("A watch was dispatched without a fresh route proof")
        } catch { #expect(error is CancellationError) }
        #expect(await client.moduleWatches.isEmpty)
        _ = binding.refreshed(with: .resolved(.occipital))
        #expect(binding.lifetime.permitsWatches)
        let watch = try await reader.watch(method: "session.chat_watch", params: ["session": "s"])
        #expect(await client.moduleWatches["session.chat_watch"]?.count == 1)
        await watch.cancel()
    }

    @Test(arguments: [(SessionRoute.occipital, false)])
    func onlyHintedOccipitalRefusalsForceReadLookups(scenario: (SessionRoute, Bool)) async throws {
        let (route, hinted) = scenario
        let session = "unchanged_\(UUID().uuidString)"
        let fixture = try await routedReadFixture(session: session, route: route)
        defer { fixture.chat.invalidateSessionRoute() }
        let error = ManagementCallError(message: "The head moved", code: "session_unknown",
                                        routeHint: hinted ? .runner(nil) : nil)
        await fixture.client.setReadRefusal(error)
        do {
            _ = try await fixture.reader.call(method: "session.chat_read", params: ["session": session])
            Issue.record("The ordinary read refusal was swallowed")
        } catch { #expect(error.managementCode == "session_unknown") }
        let method = "session.chat_watch"
        let watch = try await fixture.reader.watch(method: method, params: ["session": session])
        let base = try #require(await fixture.client.moduleWatches[method]?.last)
        let end = ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: "session_unknown",
                                     routeHint: hinted ? .runner(nil) : nil)
        base.send(.ended(end))
        var received: ManagementWatchEnd?
        for await event in watch.events {
            if case .ended(let value) = event { received = value; break }
        }
        #expect(received == end)
        await WatchTestSupport.settle()
        #expect(await fixture.client.lookupCount == 1)
        await watch.cancel()
    }

}

private enum UserSendSamples {
    static func shareOutcome(_ name: String, id: String) throws -> FedShareOutcome {
        try FedShareCodec.outcome(FedFrame(type: "share_result", fields: ["share_id": .string(id), "k": .string("error")], body: reply(name)))
    }
    static func reply(_ name: String) throws -> Data {
        let root = TestFolders.tests
        let data = try Data(contentsOf: root.appendingPathComponent("Fixtures/user-send-refusals-v1/\(name).json"))
        let sample = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
    }

    /// Error samples are transport frames, not successful management response envelopes.
    static func decode(_ reply: Data, method: String) async throws -> Data {
        let peer = StoreBusyPeer(refusals: [reply])
        let client = try await peer.connect()
        do {
            let value = try await client.call(method: method, params: [:], module: "occipital")
            await client.disconnect()
            return value
        } catch {
            await client.disconnect()
            throw error
        }
    }
}

private actor RacingUserSendRefusal: ManagementClient {
    private let refusal: any Error
    init(refusal: any Error) { self.refusal = refusal }
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        await withCheckedContinuation { continuation = $0 }
        throw refusal
    }
    func release() { continuation?.resume(); continuation = nil }
}

/// Uses the real reply decoder and upload drivers while the directory changes the session's route.
private actor UserSendComputer: ModuleRoutingClient {
    nonisolated let computerID: String? = "route-computer"
    let directory: RouteComputer
    let coreReply: Data
    private(set) var calls: [RouteComputer.Call] = []
    private(set) var uploaded = Data()
    private var imageSize = 0

    init(directory: RouteComputer, sample: String) throws {
        self.directory = directory
        coreReply = try UserSendSamples.reply(sample)
    }
    func isOperationAvailable(_ method: String) async -> Bool { true }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
    func uploadPayloadLimit(module: String) async throws -> Int { 1_048_576 }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await answer(method: method, params: params, payload: nil, module: nil)
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await answer(method: method, params: params, payload: nil, module: module)
    }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        guard dispatchAllowed?() ?? true else { throw UndispatchedCallError(SessionRoutePending()) }
        return try await answer(method: method, params: params, payload: payload, module: module)
    }
    private func answer(method: String, params: [String: any Sendable], payload: Data?, module: String?) async throws -> Data {
        calls.append(.init(method: method, params: params, module: module))
        let result: [String: Any]
        switch method {
        case "attachment.begin":
            result = ["attachmentId": "att_core_only", "chunkBytes": 47_613, "maxBytes": 20_971_520,
                      "expiresAt": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000]
        case "attachment.append": result = ["landedOffset": params["offset"] as? Int ?? 0]
        case "attachment.status": result = ["landedOffsets": [0]]
        case "attachment.commit": result = ["committed": true]
        case "upload.begin":
            imageSize = params["size"] as? Int ?? 0
            result = ["upload_id": "00000000000000000000000000000001", "chunk_bytes": 1_048_576,
                      "destination": "prompt", "expires_at": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000,
                      "max_image_bytes": 5_242_880, "max_image_dimension": 8000, "media_only": false]
        case "upload.chunk":
            uploaded.append(payload ?? Data())
            result = ["committed": uploaded.count]
        case "upload.status": result = ["committed": uploaded.count]
        case "upload.finish": result = ["attachment_id": "00000000000000000000000000000001", "size": imageSize]
        case "upload.place": result = ["path": "/project/.cortexkit/uploads/photo.jpg", "size": imageSize]
        case "session.enqueue_user_message":
            if module == nil {
                if (try JSONSerialization.jsonObject(with: coreReply) as? [String: Any])?["code"] != nil {
                    return try await UserSendSamples.decode(coreReply, method: method)
                }
                return coreReply
            }
            result = ["ok": true, "duplicate": false, "clientMessageId": params["clientMessageId"] as? String ?? ""]
        default: return try await directory.call(method: method, params: params)
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try await directory.watch(method: method, params: params)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        try await directory.watch(method: method, params: params, module: module)
    }
}

@MainActor
extension SessionRouteTests {





}

extension ShareCallTests {
    @Test(arguments: ["head-moving", "send-through-app-server", "without-app-server"])
    func coreSendRefusalsHandTextSharesToTheApp(sample: String) throws {
        let outcome = try UserSendSamples.shareOutcome(sample, id: FedShareCodec.mintShareID())
        #expect(outcome.disposition == .sent && !outcome.neverRan)
        #expect(ShareOutcomeRule.next(for: outcome, claim: 1) == .moveToInbox(claim: 1))
        let unknown = FedShareOutcome(.sent, kind: "error", code: "future_refusal", body: outcome.body)
        #expect(ShareOutcomeRule.next(for: unknown, claim: 1) == .moduleRefused(code: "future_refusal"))
    }
}

extension ShareHandOffTests {
    @Test(arguments: ["head-moving", "send-through-app-server", "without-app-server"])
    func aCoreSendRefusalIsRecordedAsNeverRanBeforeTheTextShareMovesToTheApp(sample: String) throws {
        let root = ShareCallTestsHelpers.folder("core-send-refusal")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let sender = ShareSender(root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root), session: { _, _ in [] })
        var item = Self.legacyTextShare()
        item.createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let pending = try Self.recordLegacyShare(item, root: root)
        let outcome = try UserSendSamples.shareOutcome(sample, id: item.id)
        let claim = try ShareHandOffTestsHelpers.attempt(item.id, ledger: ledger, answer: outcome)
        #expect(try !ledger.withLedgerLock { try $0.mayMoveToOutbox(item.id, claim: claim) })
        #expect(sender.settle(pending, answer: ShareCallAnswer(shareID: item.id, claim: claim, outcome: outcome)) == .willSend)
        #expect(ShareInboxItem.loadAll(from: root) == [item])
        #expect(SharePending.loadAll(from: root).isEmpty)
        let entry = try #require(try ledger.entry(shareID: item.id))
        #expect(entry.moved)
        #expect(entry.lastOutcome?.disposition == .refused && entry.lastOutcome?.neverRan == true)
    }

    @Test(arguments: [false, true])
    func aCoreSendRefusalCannotMoveATextShareWithoutItsCurrentClaim(superseded: Bool) throws {
        let root = ShareCallTestsHelpers.folder("core-send-refusal-claim")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let sender = ShareSender(root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root), session: { _, _ in [] })
        let item = Self.legacyTextShare()
        let pending = try Self.recordLegacyShare(item, root: root)
        let outcome = try UserSendSamples.shareOutcome("head-moving", id: item.id)
        let claim = try ShareHandOffTestsHelpers.attempt(item.id, ledger: ledger, answer: outcome)
        if superseded { _ = try ledger.claim(item.id) }
        #expect(sender.settle(pending, answer: ShareCallAnswer(shareID: item.id, claim: superseded ? claim : nil, outcome: outcome)) == .mayHaveArrived)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(try ledger.entry(shareID: item.id)?.moved == false)
    }

    @Test func aDiscardedRestatementCannotMoveEvenAnUnmarkedShare() throws {
        let root = ShareCallTestsHelpers.folder("discarded-core-restatement")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let sender = ShareSender(root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root), session: { _, _ in [] })
        let item = Self.legacyTextShare()
        let pending = try Self.recordLegacyShare(item, root: root)
        let reply = try UserSendSamples.shareOutcome("head-moving", id: item.id)
        let restatement = try #require(ShareOutcomeRule.coreSendRefusal(reply))
        let oldClaim = try ledger.claim(item.id)
        let currentClaim = try ledger.claim(item.id)
        let newerAnswer = FedShareOutcome(.unknown, kind: "error", code: "newer_attempt")
        try ledger.record(newerAnswer, shareID: item.id, claim: currentClaim)
        #expect(try ledger.record(restatement, shareID: item.id, claim: oldClaim).disposition == .discarded)
        // An unmarked share normally permits handoff, so the discarded result must stop it first.
        #expect(try ledger.withLedgerLock { try $0.mayMoveToOutbox(item.id, claim: oldClaim) })
        #expect(try !ShareHandOff.moveToInbox(item, claim: oldClaim, ledger: ledger, root: root, restating: restatement))
        #expect(sender.settle(pending, answer: ShareCallAnswer(shareID: item.id, claim: oldClaim, outcome: reply)) == .mayHaveArrived)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        let entry = try #require(try ledger.entry(shareID: item.id))
        #expect(entry.claim == currentClaim && !entry.moved)
        #expect(entry.lastOutcome?.disposition == .unknown && entry.lastOutcome?.code == "newer_attempt")
        #expect(SharePending.loadAll(from: root).first?.state == .mayHaveArrived)
    }

    @Test func anotherClaimsRecordCannotEnterBetweenTheRestatementAndTheMove() async throws {
        func signaled(_ semaphore: DispatchSemaphore, seconds: Double = 5) async -> Bool {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: semaphore.wait(timeout: .now() + seconds) == .success)
                }
            }
        }
        let root = ShareCallTestsHelpers.folder("atomic-core-restatement")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let competingLedger = FedShareLedger(directoryURL: root)
        let item = Self.legacyTextShare()
        let reply = try UserSendSamples.shareOutcome("head-moving", id: item.id)
        let restatement = try #require(ShareOutcomeRule.coreSendRefusal(reply))
        let oldClaim = try ShareHandOffTestsHelpers.attempt(item.id, ledger: ledger, answer: reply)
        let currentClaim = try ledger.claim(item.id)
        try ledger.record(reply, shareID: item.id, claim: currentClaim)
        let restated = DispatchSemaphore(value: 0)
        let finishMove = DispatchSemaphore(value: 0)
        let competing = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        defer { finishMove.signal() }
        let move = Task.detached {
            try ShareHandOff.moveToInbox(item, claim: currentClaim, ledger: ledger, root: root,
                restating: restatement, afterRestatement: {
                    restated.signal()
                    finishMove.wait()
                })
        }
        try #require(await signaled(restated))
        let otherRecord = Task.detached {
            competing.signal()
            return try competingLedger.withLedgerLock { transaction in
                entered.signal()
                return try transaction.record(FedShareOutcome(.unknown), shareID: item.id, claim: oldClaim)
            }
        }
        try #require(await signaled(competing))
        #expect(await !signaled(entered, seconds: 0.2))
        finishMove.signal()
        #expect(try await move.value)
        #expect(try await otherRecord.value.disposition == .discarded)
        #expect(await signaled(entered))
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [item.id])
        let entry = try #require(try ledger.entry(shareID: item.id))
        #expect(entry.moved && entry.claim == currentClaim)
        #expect(entry.lastOutcome?.disposition == .refused && entry.lastOutcome?.neverRan == true)
    }
}

extension ShareHandOffTests {
    private static func legacyTextShare() -> ShareInboxItem {
        var item = ShareCallTestsHelpers.agentShare()
        item.route = nil
        return item
    }

    /// A prefrontal request already persisted by an older extension can still
    /// be settled, but the current extension must never build or send one.
    private static func recordLegacyShare(_ item: ShareInboxItem, root: URL) throws -> SharePending {
        let pending = SharePending(item: item, request: .init(
            module: "prefrontal", body: try ShareCall.body(for: item, caller: ShareCallTestsHelpers.caller)),
            state: .sending)
        try pending.save(to: root)
        return pending
    }
}

/// What the person sees of a chat while the directory looks for its Fonso, and
/// when the chat's screen is built anew.
@MainActor
@Suite(.serialized)
struct SessionRouteScreenTests {
    private static func rows(_ chat: AlfonChatViewController) -> [String] {
        chat.drawnRows.map(\.id).filter { $0.hasPrefix("s:") || $0.hasPrefix("e:passage:") }
    }

    /// The kept messages stand with a word about the search, and the computer
    /// is asked for nothing of a chat that isn't found yet.
    @Test func whileAChatIsLookedForItsKeptMessagesStandAndNothingIsRead() async throws {
        let computer = ChatListComputer([.person("How is the build?", message: 1), .passage("All tests pass.", message: 2),
                                         .chat(isWorking: false)])
        let session = UUID().uuidString, copies = ChatListCopies.scratch
        let first = try ChatScreenSupport.makeScreen(client: computer, session: session, copies: copies)
        defer { first.window.isHidden = true }
        let stored = ["s:m1", "e:passage:m2#0"]
        try #require(await ChatScreenSupport.eventually { Self.rows(first.controller) == stored })
        let key = ChatListCopies.Key(computer: nil, harness: ConversationHarness.chat, session: session)
        first.controller.invalidateSessionRoute()
        first.window.rootViewController = nil
        try #require(await WatchTestSupport.eventually(seconds: 20) { await copies.has(key) })

        let asked = computer.calls.count
        let binding = SessionRouteBinding(computer: 0, harness: ConversationHarness.chat, session: session, route: nil,
                                          confirmedThisLaunch: false)
        let chat = AlfonChatViewController(
            agentLabel: "Sable", session: session,
            client: binding.reader(over: computer), harness: ConversationHarness.chat,
            levelWiring: .fixture(values: ChatTranscriptFixture.everything),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            outbox: OutboxDriver.scratch(), copies: copies, isForeground: { true }, sessionRoute: nil, routeLookupPending: true,
            pacesWords: false)
        defer { chat.invalidateSessionRoute() }
        chat.lookupLasts = ConversationFreshnessOverrun(delay: .milliseconds(20), onVisibilityChange: { [weak chat] _ in chat?.refreshScreen() })
        first.window.rootViewController = chat
        first.window.layoutIfNeeded()
        #expect(await ChatScreenSupport.eventually { Self.rows(chat) == stored })
        #expect(ChatScreenSupport.rowTexts(in: chat.view).contains("All tests pass."))
        #expect(await ChatScreenSupport.eventually {
            ChatScreenSupport.words(in: chat.view).joined(separator: "\n").contains("Looking for this chat. Retrying…")
        })
        chat.reopenList()
        await WatchTestSupport.settle()
        #expect(computer.calls.count == asked)
    }

    /// The computer took the message and the way to it was lost before the
    /// chat's list had it. The phone's record is all there is of the message,
    /// also in a chat that is built anew: without it the message is gone.
    @Test func aDeliveredMessageStandsInAChatThatIsBuiltAnewUntilTheListHasIt() async throws {
        let rig = SendingRig()
        let message = SendingRig.letter("Is the release out?")
        let computer = ChatListComputer([.chat(isWorking: false)])
        rig.studio.chat = computer
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: "ses_1"))
        rig.studio.comes()
        #expect(await rig.driver.send(message, from: .init()) == .done(id: message.id))
        try #require(await rig.eventually { if case .taken? = rig.driver.message(message.id)?.state { true } else { false } })
        computer.refuse("runner_unavailable")
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        defer { screen.controller.invalidateSessionRoute(); screen.window.isHidden = true }
        let own = AlfonChatEntry.sentID(message.id)
        try #require(await ChatScreenSupport.eventually { screen.controller.sentMessages.count == 1 })
        #expect(await ChatScreenSupport.eventually(seconds: 3) { Self.rows(screen.controller) == [own] })

        computer.put(.person(message.text, message: 1, id: message.id), .passage("Since noon.", message: 2))
        computer.refuse(nil)
        screen.controller.reopenList()
        #expect(await ChatScreenSupport.eventually { Self.rows(screen.controller) == [own, "e:passage:m2#0"] })
    }

    /// The service says that the Fonso isn't there, and the directory can't be
    /// asked. The messages stay, without a word that the chat is gone, and new
    /// ones come once the directory has found the Fonso where it was.
    @Test func aChatThatIsLookedForAgainKeepsItsMessagesAndGoesOn() async throws {
        let home = try await HomeWithChats.open()
        defer { home.close() }
        let chat = try home.chat(home.focusedID)
        let computer = home.computer(of: home.focusedID)
        try #require(await ChatScreenSupport.eventually { home.coordinator.sessionRouteLookupCount == 0 })
        let asked = computer.chatCalls.count
        await home.client.fleet.holdNextLookup()
        let watch = try #require(computer.watches.last)
        watch.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: "session_unknown",
                                             routeHint: .runner(nil))))
        try #require(await WatchTestSupport.eventually(seconds: 20) { await home.client.fleet.hasHeldLookup })
        await WatchTestSupport.settle()
        #expect(chat.readProblem == nil && Self.rows(chat) == ["e:passage:m1#0"])
        await home.client.fleet.releaseLookup(nil)
        #expect(await ChatScreenSupport.eventually { home.coordinator.sessionRouteLookupCount == 0 })
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(computer.chatCalls.count == asked, "nothing is asked on a way that isn't proven")
        #expect(Self.rows(chat) == ["e:passage:m1#0"])
        #expect(chat.readProblem != ChatLoadProblem.unavailable.sentence(computerName: chat.computerName))

        computer.put(.passage("A new reply", message: 2))
        home.clock.advance(60)
        await home.coordinator.pollOnce()
        #expect(await ChatScreenSupport.eventually(seconds: 30) { Self.rows(chat) == ["e:passage:m1#0", "e:passage:m2#0"] })
        #expect(try home.chat(home.focusedID) === chat)
    }
}

/// The real home screen with seven Fonsos, and how often each one's chat is
/// asked for.
@MainActor
private struct HomeWithChats {
    let coordinator: HomeShellLiveCoordinator
    let controller: HomeViewController
    let window: UIWindow
    let client: HomeChatsComputer
    let sessions: [String: String]
    let clock: ReadTestClock
    let order: [String]
    var focusedID: String { order[3] }
    var neighbours: [String] { [order[1], order[2], order[4], order[5]] }

    static func open() async throws -> Self {
        let sessions = Dictionary(uniqueKeysWithValues: (0..<7).map { ("agent_\($0)", "idle_\($0)_\(UUID())") })
        let client = HomeChatsComputer(sessions: sessions)
        let clock = ReadTestClock()
        let coordinator = HomeShellLiveCoordinator(
            client: client, outbox: OutboxDriver.scratch(), sentMessages: .scratch(),
            routeRegistry: SessionRouteRegistry(), fleetCache: nil, now: clock.now)
        let controller = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: controller)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        await coordinator.pollOnce()
        var order: [String] = []
        for index in 0..<7 {
            controller.dock.focus(index: index, animated: false, notify: false)
            order.append(try #require(controller.focusedAgentID))
        }
        controller.openBoard(order[3])
        window.layoutIfNeeded()
        let home = Self(coordinator: coordinator, controller: controller, window: window, client: client,
                        sessions: sessions, clock: clock, order: order)
        try #require(await ChatScreenSupport.eventually {
            guard let chat = try? home.chat(home.focusedID) else { return false }
            return chat.parent === controller && chat.viewIfLoaded?.window != nil && chat.list.hasAnswered
        })
        // Whatever the chat still asks as it opens is over.
        try await Task.sleep(for: .milliseconds(300))
        return home
    }

    func chat(_ id: String) throws -> AlfonChatViewController {
        try #require(coordinator.chatController(for: id) as? AlfonChatViewController)
    }

    func computer(of id: String) -> ChatListComputer { client.chats[sessions[id]!]! }

    /// How often each Fonso's chat was asked for.
    func reads() -> [String: Int] { sessions.mapValues { client.chats[$0]!.chatCalls.count } }

    func close() {
        coordinator.stopPolling()
        coordinator.stopWatches()
        coordinator.releaseToasts()
        for id in sessions.keys { (try? chat(id))?.invalidateSessionRoute() }
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor
@Suite(.serialized)
struct IdleHomeChatBudgetTests {
    /// The chat that is open keeps its watch, however often the home screen is
    /// brought up to date, and asks for nothing else. The two chats on either side are asked for every
    /// fifteen seconds, so that they are current when somebody comes to them,
    /// and the others not at all.
    @Test func onlyTheFourChatsBesideTheOpenOneAreAskedForWhileNothingHappens() async throws {
        let home = try await HomeWithChats.open()
        defer { home.close() }
        for id in home.neighbours {
            try #require(await ChatScreenSupport.eventually { (try? home.chat(id))?.sessionRoute != nil })
            try home.chat(id).loadViewIfNeeded()
        }
        let focused = try home.chat(home.focusedID)
        let before = home.reads()
        var previous = before
        var lastRead: [String: Int] = [:]
        for second in stride(from: 0, to: 180, by: 5) {
            if second > 0 { home.clock.advance(5) }
            await home.coordinator.pollOnce()
            home.coordinator.launchBackgroundRefreshes()
            try #require(await ChatScreenSupport.eventually { home.coordinator.backgroundReadCount == 0 })
            let current = home.reads()
            for id in home.neighbours where current[id] != previous[id] {
                #expect(current[id] == (previous[id] ?? 0) + 1, "more than one question for \(id) in one home tick")
                if let last = lastRead[id] { #expect(second - last >= 15) }
                lastRead[id] = second
            }
            previous = current
        }
        for id in home.neighbours { #expect((previous[id] ?? 0) - (before[id] ?? 0) == 12) }
        for id in [home.focusedID, home.order[0], home.order[6]] { #expect(previous[id] == before[id]) }
        #expect(try home.chat(home.focusedID) === focused, "unchanged fleet and route checks rebuilt the open chat")
    }

    /// People go to another Fonso and come back. The chat they left hears of
    /// what is new meanwhile and asks for nothing on the way.
    @Test func aChatThatIsLeftForAMomentStaysCurrentWithoutAsking() async throws {
        let home = try await HomeWithChats.open()
        defer { home.close() }
        let left = try home.chat(home.focusedID)
        let computer = home.computer(of: home.focusedID)
        let asked = computer.chatCalls.count
        home.controller.openBoard(home.order[4])
        try #require(await ChatScreenSupport.eventually { left.parent == nil })
        computer.put(.passage("A new reply", message: 2))
        #expect(await ChatScreenSupport.eventually { left.drawnRows.compactMap(\.replyTurn).last?.text == "A new reply" })
        home.controller.openBoard(home.focusedID)
        try #require(await ChatScreenSupport.eventually { left.parent === home.controller })
        await WatchTestSupport.settle()
        #expect(try home.chat(home.focusedID) === left)
        #expect(computer.chatCalls.count == asked)
    }
}

/// Answers for the fleet and the directory as the route tests' computer does,
/// and serves each session's chat as one list.
private actor HomeChatsComputer: ModuleRoutingClient {
    nonisolated let computerID: String? = "home-chats-computer"
    nonisolated let fleet: RouteComputer
    nonisolated let chats: [String: ChatListComputer]

    init(sessions: [String: String]) {
        fleet = RouteComputer(session: "unused", lookup: SessionRouteTests.row(runner: "broca"), agents: sessions)
        chats = Dictionary(uniqueKeysWithValues: sessions.values.map {
            ($0, ChatListComputer([.passage("A held reply", message: 1), .chat(isWorking: false)]))
        })
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method.hasPrefix("session."), let session = params["session"] as? String, let chat = chats[session] {
            return try await chat.call(method: method, params: params)
        }
        return try await fleet.call(method: method, params: params)
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await call(method: method, params: params)
    }
    func isOperationAvailable(_ method: String) async -> Bool { true }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard let session = params["session"] as? String, let chat = chats[session] else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
        }
        return try await chat.watch(method: method, params: params)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        try await watch(method: method, params: params)
    }
}
