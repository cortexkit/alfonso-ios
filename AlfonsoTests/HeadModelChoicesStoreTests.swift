import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
@Suite struct HeadModelChoicesStoreTests {
    private static let agent = "agent_11111111"

    @Test func aFreshListIsPublishedWhileNamesAreStillWaiting() async throws {
        let client = PickerCacheClient()
        await client.answerChoices(try JSONEncoder().encode(CreaturePanelMock.choices()))
        await client.holdNames()
        let names = ModelNamesStore(client: client)
        let model = CreaturePanelModel(client: client, agentID: Self.agent, harness: "opencode2", session: "s",
            runner: { nil }, modelNames: names)
        let opening = Task { await model.panelOpened() }
        await client.waitForHeldCalls(1)
        #expect(model.choices.count == 25)
        #expect(model.choicesStatus == .read)
        #expect(model.names.isEmpty)
        await client.release(FedOperation.displayModelNames.rawValue, .success(Data("{\"models\":{}}".utf8)))
        await opening.value
    }

    @Test func anAnsweredEmptyListDoesNotBringBackThePendingCaptionOnRefresh() async throws {
        let client = PickerCacheClient()
        let store = HeadModelChoicesStore(client: client)
        store.remember(try CreaturePanelMock.details(.detailsRunnerHead), agent: Self.agent)
        let key = try #require(store.head(for: Self.agent)?.key)
        await client.answerChoices(Data("{\"catalog_version\":\"empty\",\"runner_module\":\"broca\",\"models\":[]}".utf8))
        _ = try await store.refresh(key)
        await client.hold()
        let model = makeModel(client, store)
        let opening = Task { await model.panelOpened() }
        await client.waitForHeldCalls(2)
        #expect(model.choicesStatus == .read)
        #expect(model.content.modelCaption == .none)
        await client.release(FedOperation.agentDetails.rawValue, .failure(ManagementCallError(message: "offline")))
        await client.release(FedOperation.routeHeadChoices.rawValue, .failure(ManagementCallError(message: "offline")))
        await opening.value
    }

    @Test func aRememberedAgentsNewChatHasChoicesBeforeAnyReplyAndCanPick() async throws {
        let client = PickerCacheClient()
        let details = try CreaturePanelMock.details(.detailsRunnerHead)
        let original = try CreaturePanelMock.choices().models
        let store = HeadModelChoicesStore(client: client)
        store.remember(details, agent: Self.agent)
        let key = try #require(store.head(for: Self.agent)?.key)
        await client.answerChoices(try JSONEncoder().encode(CreaturePanelMock.choices()))
        _ = try await store.refresh(key)
        await client.hold()
        let model = makeModel(client, store)
        #expect(model.choices == original)
        #expect(model.choicesStatus == .read)
        #expect(model.content.topRow == .switchable(HeadModelPick(try #require(details.runnerHeadModel))))
        let opening = Task { await model.panelOpened() }
        await client.waitForHeldCalls(2)
        #expect(await client.heldMethods == Set([FedOperation.agentDetails.rawValue, FedOperation.routeHeadChoices.rawValue]),
                "details and choices leave together, before either reply")
        await model.pickerOpened()
        #expect(model.choices == original)
        await model.pick(HeadModelPick(provider: "openai", model: "no-longer-offered"))
        #expect(await client.trackedPicks == 1, "a cached capability still uses the tracked mutation")
        let fresh = try choicesBody("with-tiers")
        await client.release(FedOperation.routeHeadChoices.rawValue, .success(fresh))
        for _ in 0..<100 where model.choices == original { await Task.yield() }
        #expect(model.choices == (try HeadModelSamples.choices("with-tiers").models))
        await client.release(FedOperation.agentDetails.rawValue, .success(try HeadModelWireTests.detailsBody("details-runner-head", tier: "standard")))
        await opening.value
        #expect(model.details?.runnerHeadModel?.serviceTier == "standard", "fresh details replace the remembered current model")
    }

    /// The list of a computer that has just woken up comes a moment later, instead of failing.
    @Test func routingThatIsNotReadyIsAskedAgain() async throws {
        let client = PickerCacheClient()
        await client.answerChoices(try choicesBody("with-tiers"))
        await client.refuseChoicesOnce(FedFailure.moduleError(
            code: "routing_not_ready", detail: .object(["retryable": .bool(true), "retry_after_ms": .integer(1_000)])))
        let store = HeadModelChoicesStore(client: client, routingPause: { wait in #expect(wait == .seconds(1)) })
        let list = try await store.refresh(.init(runnerModule: "broca", harness: "broca"))
        #expect(list == (try HeadModelSamples.choices("with-tiers").models))
        #expect(await client.choicesCalls == 2)
    }

    @Test func aFailedRefreshKeepsTheListAndNeverCachesAFailure() async throws {
        let client = PickerCacheClient()
        let store = HeadModelChoicesStore(client: client)
        store.remember(try CreaturePanelMock.details(.detailsRunnerHead), agent: Self.agent)
        let key = try #require(store.head(for: Self.agent)?.key)
        await client.answerChoices(try choicesBody("with-tiers"))
        let good = try await store.refresh(key)
        await client.answerChoices(nil)
        let model = makeModel(client, store)
        await model.panelOpened()
        #expect(model.choices == good)
        #expect(store.choices(for: key) == good)
        let missing = HeadModelChoicesStore.Key(runnerModule: "broca", harness: "broca")
        _ = try? await store.refresh(missing)
        #expect(store.choices(for: missing) == nil)
        #expect(await client.lastHarness == "broca", "the phone does not repair routing's harness params")
    }

    @Test func prefetchDeduplicatesKeysAndWaitsTenMinutesEvenAfterFailure() async throws {
        let client = PickerCacheClient()
        let clock = Clock()
        let store = HeadModelChoicesStore(client: client, now: { clock.time })
        let details = try CreaturePanelMock.details(.detailsRunnerHead)
        store.remember(details, agent: "one")
        store.remember(details, agent: "two")
        let other = RunnerHeadDetails(runnerHeadModel: details.runnerHeadModel, runnerModule: "broca",
            runnerHarness: "broca", pendingPlanChanges: nil, pendingPlanChangesSince: nil)
        store.remember(other, agent: "three")
        await store.prefetch(names: nil)
        #expect(await client.choicesCalls == 2)
        clock.time += 599.999
        await store.prefetch(names: nil)
        #expect(await client.choicesCalls == 2)
        clock.time += 0.001
        await store.prefetch(names: nil)
        #expect(await client.choicesCalls == 4)
    }

    @Test func listsAndHeadMetadataSurviveRelaunchAndStayComputerScoped() async throws {
        let file = cacheFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let client = PickerCacheClient()
        let store = HeadModelChoicesStore(client: client, file: file)
        store.remember(try CreaturePanelMock.details(.detailsRunnerHead), agent: Self.agent)
        let key = try #require(store.head(for: Self.agent)?.key)
        await client.answerChoices(try choicesBody("with-tiers"))
        let models = try await store.refresh(key)
        await store.flush()
        let relaunched = HeadModelChoicesStore(client: client, file: file)
        #expect(relaunched.head(for: Self.agent) == store.head(for: Self.agent))
        #expect(relaunched.choices(for: key) == models)
        #expect(makeModel(client, relaunched).choices == models)
        #expect(HeadModelChoicesStore.Key(runnerModule: "r", harness: "") == .init(runnerModule: "r", harness: nil))
        let a = PickerCacheClient(computerID: UUID().uuidString)
        let b = PickerCacheClient(computerID: UUID().uuidString)
        #expect(HeadModelChoicesStore.shared(client: a) === HeadModelChoicesStore.shared(client: a))
        #expect(HeadModelChoicesStore.shared(client: a) !== HeadModelChoicesStore.shared(client: b))
        #expect(ModelPickerCache.file(computer: "a", name: "choices") != ModelPickerCache.file(computer: "b", name: "choices"))
    }

    @Test func corruptCacheIsDiscarded() throws {
        let file = cacheFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let store = HeadModelChoicesStore(client: PickerCacheClient(), file: file)
        #expect(store.head(for: Self.agent) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try Data("{broken".utf8).write(to: file)
        let names = ModelNamesStore(client: PickerCacheClient(), file: file)
        #expect(names.answer(for: "openai/example") == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func prefetchWarmsNamesAndNamesSurviveRelaunchWithTheirExpiry() async throws {
        let file = cacheFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let client = PickerCacheClient()
        await client.answerChoices(try choicesBody("with-tiers"))
        let store = HeadModelChoicesStore(client: client)
        store.remember(try CreaturePanelMock.details(.detailsRunnerHead), agent: Self.agent)
        let names = ModelNamesStore(client: client, nowMs: { 1000 }, file: file)
        await store.prefetch(names: names)
        #expect(await client.namesCalls > 0)
        #expect(names.label(for: "openai/a-head") == "Catalog name")
        await names.flush()
        let relaunched = ModelNamesStore(client: client, nowMs: { 1000 }, file: file)
        #expect(relaunched.label(for: "openai/a-head") == "Catalog name")
        let expired = ModelNamesStore(client: client, nowMs: { 1_801_000 }, file: file)
        #expect(expired.label(for: "openai/a-head") == "Catalog name", "an expired restored name stays visible during refresh")
        let before = await client.namesCalls
        await expired.load(["openai/a-head"])
        #expect(await client.namesCalls == before + 1, "the stale restored name is still refreshed")
    }

    private func makeModel(_ client: any ManagementClient, _ store: HeadModelChoicesStore) -> CreaturePanelModel {
        CreaturePanelModel(client: client, agentID: Self.agent, harness: "opencode2", session: "second-chat",
            runner: { nil }, modelNames: nil, choicesStore: store)
    }

    private func choicesBody(_ name: String) throws -> Data {
        let pair = try HeadModelSamples.object(HeadModelSamples.choicesFolder.appendingPathComponent("\(name).json"))
        let reply = try #require(pair["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }

    private func cacheFile() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PickerCacheTests-\(UUID())/cache.json")
    }

    private final class Clock { var time: TimeInterval = 1000 }
}

/// Replies can be held independently so tests prove the UI does not wait for either read.
actor PickerCacheClient: ManagementClient {
    nonisolated let computerID: String?
    private var choices: Data?
    private var refusal: (any Error)?
    private var holding = false
    private var holdingNames = false
    private var held: [String: [CheckedContinuation<Data, any Error>]] = [:]
    private(set) var choicesCalls = 0
    private(set) var namesCalls = 0
    private(set) var trackedPicks = 0
    private(set) var lastHarness: String?
    var heldMethods: Set<String> { Set(held.keys) }

    init(computerID: String? = nil) { self.computerID = computerID }

    func answerChoices(_ data: Data?) { choices = data }
    func refuseChoicesOnce(_ error: any Error) { refusal = error }
    func hold() { holding = true }
    func holdNames() { holdingNames = true }
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func waitForHeldCalls(_ count: Int) async {
        for _ in 0..<1000 {
            if held.values.reduce(0, { $0 + $1.count }) >= count { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("expected \(count) held reads")
    }

    func release(_ method: String, _ result: Result<Data, any Error>) {
        let waiting = held.removeValue(forKey: method) ?? []
        for read in waiting { read.resume(with: result) }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.routeHeadChoices.rawValue {
            choicesCalls += 1
            lastHarness = params["harness"] as? String
            if let refusal { self.refusal = nil; throw refusal }
        }
        if method == FedOperation.displayModelNames.rawValue {
            namesCalls += 1
            if holdingNames {
                return try await withCheckedThrowingContinuation { held[method, default: []].append($0) }
            }
            let ids = params["ids"] as? [String] ?? []
            return try JSONSerialization.data(withJSONObject: ["models": Dictionary(uniqueKeysWithValues:
                ids.map { ($0, ["name": "Catalog name"]) })])
        }
        if holding, method == FedOperation.agentDetails.rawValue || method == FedOperation.routeHeadChoices.rawValue {
            return try await withCheckedThrowingContinuation { held[method, default: []].append($0) }
        }
        if method == FedOperation.agentDetails.rawValue {
            return try await HeadModelWireTests.detailsBody("details-runner-head")
        }
        if let choices, method == FedOperation.routeHeadChoices.rawValue { return choices }
        throw ManagementCallError(message: "scripted read failed")
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        trackedPicks += 1
        return try await ManagementTrackedReply(body: HeadModelWireTests.setModelBody("unchanged"), effect: "effect")
    }
}
