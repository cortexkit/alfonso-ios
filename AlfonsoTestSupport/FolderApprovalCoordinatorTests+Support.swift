import Foundation
import Testing
@testable import Alfonso

@MainActor
final class FolderApprovalScenario {
    typealias Inventory = FolderApprovalInventoryFixtures
    static let root = Inventory.root
    static let epoch = Inventory.epoch
    static let newEpoch = "00000000000000000000000000000002"
    static let account = "folder-account"
    static let key = String(repeating: "a", count: 64)
    static let projectScope = FolderApprovalScope.project(fonsoID: Data("fonso".utf8), projectID: Data("pj-one".utf8))

    let client: FolderApprovalDispatchClient
    let store = CatalogReviewStore()
    let coordinator: FolderApprovalCoordinator
    var computer: CatalogInstalledStore.Computer { .init(publicKey: Self.key, client: client) }

    init(_ inventory: Data) {
        client = FolderApprovalDispatchClient(inventory: inventory)
        coordinator = FolderApprovalCoordinator { [store] account, key in store.binding(accountID: account, computerKey: key) }
        replace(with: client)
    }

    func replace(with client: FolderApprovalDispatchClient) {
        store.setLiveBindings(accountID: Self.account, computers: [.init(publicKey: Self.key, client: client)])
        coordinator.pruneRevokedBindings()
    }

    func visit(scope: FolderApprovalScope = .computer) throws -> FolderApprovalModel {
        let binding = try #require(store.binding(accountID: Self.account, computerKey: Self.key))
        let client = try #require(binding.client as? FolderApprovalDispatchClient)
        return FolderApprovalModel(binding: binding, coordinator: coordinator, computerLabel: "Studio", scope: scope,
                                   offerCheck: { _, method in await client.offer(method) },
                                   sessionSerial: { client.session.current })
    }

    static func project(root: String = root, epoch: String? = epoch, state: String = "unapproved") throws -> Data {
        var record = Inventory.record(root: root, state: state)
        record["registrationEpoch"] = epoch
        return try Inventory.data(projects: [Inventory.project(roots: [root], records: [record])])
    }

    static func workspace(fileID: String? = "file-1", state: String = "unapproved") throws -> Data {
        var workspace = Inventory.workspace(state: state)
        workspace["fileId"] = fileID
        return try Inventory.data(workspaces: [workspace])
    }

    /// Waits a bounded time for the stand-in client to arrive at a gate.
    func reach(_ point: FolderApprovalDispatchClient.Point) async throws {
        let client = client
        try await readTestProgress("The client never reached \(point)") { await client.hasReached(point) }
    }

    static func pick(_ model: FolderApprovalModel) throws -> FolderApprovalModel.Choice {
        let row = try #require(model.rows.first)
        return try #require(model.choice(for: row))
    }
}

actor FolderApprovalDispatchClient: ManagementCatalogSource {
    final class Session: Sendable {
        private let serial = LockedValue<UInt64>(1)
        var current: UInt64 { serial.withLock { $0 } }
        func replace() { serial.withLock { $0 += 1 } }
    }

    enum Point: Hashable, Sendable {
        case read(Int), offer(Int), frame(Int), reply(Int), lookup(Int), subscribe(Int)
    }

    struct Frame: Equatable, Sendable {
        let method: String
        let params: [String: Data]
    }

    struct EffectLookup: Equatable, Sendable {
        let effect: String
        let method: String
        let timeout: Duration
    }

    enum Failure: Error {
        case synthetic
    }

    nonisolated let session = Session()
    private var inventory: Data?
    private var offered: Set<FedOperation> = [.projectApproveRootConfirmed, .workspaceApproveRootConfirmed]
    private var write: Result<ManagementTrackedReply, any Error> = .failure(ManagementTrackedCallError(
        effect: nil, underlying: Failure.synthetic))
    private var withoutFrame = false
    private var lookup: Result<Data, any Error> = .failure(Failure.synthetic)
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private(set) var readCount = 0
    private var offerCount = 0
    private var subscribeCount = 0
    private(set) var entered: [String] = []
    private(set) var frames: [Frame] = []
    private(set) var lookups: [EffectLookup] = []
    private var reached: Set<Point> = []
    private var held: Set<Point> = []
    private var waiting: [Point: [CheckedContinuation<Void, Never>]] = [:]
    private var stopped: [Point: CheckedContinuation<Void, Never>] = [:]

    init(inventory: Data) { self.inventory = inventory }

    var nextRead: Int { readCount + 1 }
    func setInventory(_ data: Data?) { inventory = data }
    func setOffered(_ methods: Set<FedOperation>) { offered = methods }
    func setWrite(_ result: Result<ManagementTrackedReply, any Error>, withoutFrame: Bool = false) {
        write = result
        self.withoutFrame = withoutFrame
    }
    func setLookup(_ result: Result<Data, any Error>) { lookup = result }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        #expect(includeSessionReplacements && includeCatalogChanges)
        subscribeCount += 1
        await pause(at: .subscribe(subscribeCount))
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        observers[id] = continuation
        continuation.yield()
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }
    func catalogChanged() { for continuation in observers.values { continuation.yield() } }

    func offer(_ method: FedOperation) async -> Bool {
        #expect(!observers.isEmpty, "The offer must be probed after subscribing")
        offerCount += 1
        let result = offered.contains(method)
        await pause(at: .offer(offerCount))
        return result
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.userScopeInventory.rawValue, params.isEmpty else {
            Issue.record("Unexpected ordinary call: \(method)")
            throw Failure.synthetic
        }
        readCount += 1
        let answer = inventory
        await pause(at: .read(readCount))
        guard let answer else { throw Failure.synthetic }
        return answer
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        Issue.record("Unexpected invocation without the dispatch predicate: \(method)")
        throw Failure.synthetic
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        let allowed = try #require(dispatchAllowed)
        #expect(method == "approve_root_confirmed" || method == "approve_workspace_root_confirmed")
        entered.append(method)
        let index = entered.count
        await pause(at: .frame(index))
        guard allowed() else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        if withoutFrame { return try write.get() }
        let bytes = try params.mapValues { Data(try #require($0 as? String).utf8) }
        frames.append(Frame(method: method, params: bytes))
        let answer = write
        await pause(at: .reply(index))
        return try answer.get()
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append(EffectLookup(effect: effect, method: method, timeout: timeout))
        let answer = lookup
        await pause(at: .lookup(lookups.count))
        return try answer.get()
    }

    func hold(_ point: Point) { held.insert(point) }

    func release(_ point: Point) {
        held.remove(point)
        stopped.removeValue(forKey: point)?.resume()
    }

    func waitFor(_ point: Point) async {
        if reached.contains(point) { return }
        await withCheckedContinuation { waiting[point, default: []].append($0) }
    }

    func hasReached(_ point: Point) -> Bool { reached.contains(point) }

    /// Lets every held call continue, so a failed test leaves no task waiting.
    func releaseAll() {
        for point in held { release(point) }
    }

    private func pause(at point: Point) async {
        reached.insert(point)
        for continuation in waiting.removeValue(forKey: point) ?? [] { continuation.resume() }
        if held.contains(point) { await withCheckedContinuation { stopped[point] = $0 } }
    }
}
