import Foundation

/// Routing's last good lists and each agent's last reported head, shared by all chats.
@MainActor
final class HeadModelChoicesStore {
    private static var computers: [String: HeadModelChoicesStore] {
        get { AppStores.current.headModelChoices }
        set { AppStores.current.headModelChoices = newValue }
    }

    static func shared(client: any ManagementClient) -> HeadModelChoicesStore {
        guard let key = client.computerID else { return HeadModelChoicesStore(client: client) }
        if let store = computers[key] {
            store.client = client
            return store
        }
        let store = HeadModelChoicesStore(client: client, file: ModelPickerCache.file(computer: key, name: "choices"))
        computers[key] = store
        return store
    }

    /// Mirrors choicesParams: an empty harness and an absent harness send the same request.
    struct Key: Codable, Hashable, Sendable {
        let runnerModule: String
        let harness: String?

        init(runnerModule: String, harness: String?) {
            self.runnerModule = runnerModule
            self.harness = harness.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    struct Head: Codable, Equatable {
        let runnerModule: String?
        let runnerHarness: String?
        let canSwitchModel: Bool
        let model: RunnerHeadModel?

        init(_ details: RunnerHeadDetails) {
            runnerModule = details.runnerModule
            runnerHarness = details.runnerHarness
            canSwitchModel = details.canSwitchModel
            model = details.runnerHeadModel
        }

        var key: Key? {
            guard canSwitchModel, let runnerModule else { return nil }
            return Key(runnerModule: runnerModule, harness: runnerHarness)
        }
    }

    private struct List: Codable {
        let key: Key
        let models: [HeadModelChoice]
    }

    private struct Snapshot: Codable {
        var version = 1
        var lists: [List] = []
    }

    private struct HeadsSnapshot: Codable {
        var version = 1
        var heads: [String: Head] = [:]
    }

    private(set) var client: any ManagementClient
    private let file: URL?
    private let headsFile: URL?
    private let now: () -> TimeInterval
    private let writer = ModelPickerCacheWriter()
    private var heads: [String: Head] = [:]
    private var lists: [Key: [HeadModelChoice]] = [:]
    /// Why a list was empty when it was last read. Not kept on disk: it's over soon, or needs another read anyway.
    private var reasons: [Key: EmptyModelList] = [:]
    private var reads: [Key: Task<HeadChoicesReply, any Error>] = [:]
    private var lastPrefetch: [Key: TimeInterval] = [:]

    /// The time between two reads while a program is still starting.
    let pause: @MainActor () async throws -> Void
    private let routingPause: @MainActor (Duration) async throws -> Void

    init(client: any ManagementClient, file: URL? = nil, now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         pause: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(10)) },
         routingPause: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.client = client
        self.pause = pause
        self.routingPause = routingPause
        self.file = file
        headsFile = file?.deletingLastPathComponent().appendingPathComponent("heads.json")
        self.now = now
        if let snapshot = ModelPickerCache.load(Snapshot.self, from: file), snapshot.version == 1 {
            for list in snapshot.lists { lists[list.key] = list.models }
        }
        if let snapshot = ModelPickerCache.load(HeadsSnapshot.self, from: headsFile), snapshot.version == 1 {
            heads = snapshot.heads
        }
    }

    func head(for agent: String) -> Head? { heads[agent] }
    func choices(for key: Key) -> [HeadModelChoice]? { lists[key] }
    func whyEmpty(for key: Key) -> EmptyModelList? {
        guard reasons[key] == .noLogin, let program = key.harness.flatMap(HarnessProgram.init(chatHarness:)),
              ComputerPrograms.shared(by: client).hasJustBecomeReady(program) else { return reasons[key] }
        return .starting
    }

    func remember(_ details: RunnerHeadDetails, agent: String) {
        let head = Head(details)
        guard heads[agent] != head else { return }
        heads[agent] = head
        writer.save(HeadsSnapshot(heads: heads), to: headsFile)
    }

    /// Foreground reads share an already running prefetch, but never wait for disk or names.
    func refresh(_ key: Key) async throws -> [HeadModelChoice] {
        if let read = reads[key] { return try await read.value.models }
        let client = client, routingPause = routingPause
        let read = Task {
            let data = try await RoutingRetry.run(sleep: routingPause) {
                try await ModelPickerTiming.call(client, method: FedOperation.routeHeadChoices.rawValue,
                    params: HeadModelWire.choicesParams(runnerModule: key.runnerModule, harness: key.harness))
            }
            let start = ModelPickerTiming.begin("choices.decode")
            defer { ModelPickerTiming.end("choices.decode", since: start) }
            return try HeadChoicesReply.decode(data)
        }
        reads[key] = read
        defer { reads[key] = nil }
        let reply = try await read.value
        lists[key] = reply.models
        reasons[key] = reply.models.isEmpty ? reply.empty.flatMap { EmptyModelList(rawValue: $0.reason) } : nil
        save()
        return reply.models
    }

    /// Each app launch refreshes remembered keys. Within that app run, foreground-entry
    /// attempts, including failures, are at least ten minutes apart per key.
    func prefetch(names: ModelNamesStore?) async {
        let keys = Set(lists.keys).union(heads.values.compactMap(\.key))
        let time = now()
        let due = keys.filter { key in
            guard let last = lastPrefetch[key] else { return true }
            return time - last >= 600
        }
        for key in due { lastPrefetch[key] = time }
        await withTaskGroup(of: Void.self) { group in
            for key in due {
                group.addTask(priority: .background) {
                    await ManagementReadPriority.withBackground { await self.prefetchKey(key, names: names) }
                }
            }
        }
    }

    private func prefetchKey(_ key: Key, names: ModelNamesStore?) async {
        // Cached names can be warmed even when routing is temporarily unavailable.
        let ids = lists[key]?.map(\.modelID) ?? []
        async let cachedNames: Void? = names?.load(ids)
        if let models = try? await refresh(key) { await names?.load(models.map(\.modelID)) }
        _ = await cachedNames
    }

    private func save() {
        writer.save(Snapshot(lists: lists.map { List(key: $0.key, models: $0.value) }), to: file)
    }

    func flush() async { await writer.flush() }

    /// A chat page can still hold this store, and must not write it back.
    func forgetAll() async {
        heads = [:]
        lists = [:]
        reasons = [:]
        lastPrefetch = [:]
        await writer.flush()
    }
}
