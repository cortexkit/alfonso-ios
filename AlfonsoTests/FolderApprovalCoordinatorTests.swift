import Foundation
import Synchronization
import Testing
@testable import Alfonso

@MainActor
struct FolderApprovalCoordinatorTests {
    @Test(arguments: ["epoch", "file", "missingEpoch", "missingFile", "rootBytes"])
    func changedOrMissingIdentityNeverEntersTrackedCall(_ change: String) async throws {
        let project = change != "file" && change != "missingFile"
        let root = change == "rootBytes" ? "/fixture/café" : FolderApprovalScenario.root
        let initial = try project ? FolderApprovalScenario.project(root: root) : FolderApprovalScenario.workspace()
        let fixture = FolderApprovalScenario(initial)
        let visit = try fixture.visit()
        await visit.refresh()
        let row = try #require(visit.rows.first)
        let choice = try #require(visit.choice(for: row))
        switch change {
        case "epoch": await fixture.client.setInventory(try FolderApprovalScenario.project(epoch: FolderApprovalScenario.newEpoch))
        case "file": await fixture.client.setInventory(try FolderApprovalScenario.workspace(fileID: "file-2"))
        case "missingEpoch": await fixture.client.setInventory(try FolderApprovalScenario.project(epoch: nil))
        case "missingFile": await fixture.client.setInventory(try FolderApprovalScenario.workspace(fileID: nil))
        default: await fixture.client.setInventory(try FolderApprovalScenario.project(root: "/fixture/cafe\u{301}"))
        }
        await visit.approve(choice)
        #expect(await fixture.client.entered.isEmpty)
        #expect(await fixture.client.frames.isEmpty)
        #expect(visit.pending.isEmpty)
        if !project || change != "rootBytes" { return }
        let replacement = try #require(visit.rows.first?.displayPath)
        #expect(replacement == root)
        #expect(!replacement.utf8.elementsEqual(root.utf8))
    }

    @Test func unavailableAndWithdrawnOffersNeverUseAFallback() async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        await fixture.client.setOffered([])
        let visit = try fixture.visit()
        await visit.refresh()
        let row = try #require(visit.rows.first)
        #expect(visit.action(for: row) == .unavailable)
        #expect(visit.choice(for: row) == nil)

        await fixture.client.setOffered([.projectApproveRootConfirmed])
        await visit.refresh()
        let choice = try #require(visit.choice(for: row))
        await fixture.client.setOffered([])
        await visit.approve(choice)
        #expect(visit.action(for: row) == .unavailable)
        #expect(await fixture.client.entered.isEmpty)
        #expect(await fixture.client.frames.isEmpty)
        #expect(visit.pending.isEmpty)
    }

    @Test(arguments: [false, true])
    func simultaneousComputerAndProjectTapsReserveOneFrameUnlessRolledBack(_ rollback: Bool) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let computer = try fixture.visit()
        let project = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await computer.refresh()
        await project.refresh()
        let row = try #require(computer.rows.first)
        let computerChoice = try #require(computer.choice(for: row))
        let projectChoice = try #require(project.choice(for: row))
        await fixture.client.hold(.frame(1))
        let preflight = await fixture.client.nextRead
        await fixture.client.hold(.read(preflight))
        let first = Task { await computer.approve(computerChoice) }
        await fixture.client.waitFor(.read(preflight))
        #expect(project.pending.first?.phase == .waiting)
        await project.approve(projectChoice)
        #expect(await fixture.client.entered.isEmpty)
        await fixture.client.release(.read(preflight))
        await fixture.client.waitFor(.frame(1))
        if rollback { computer.close() }
        await fixture.client.release(.frame(1))
        await first.value
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.count == (rollback ? 0 : 1))
        #expect(project.pending.first?.phase == (rollback ? nil : .unresolved))
        #expect(computer.notice == nil)
    }

    @Test(arguments: ["replacement", "removal", "account", "holder", "catalog", "serial", "background", "rename"])
    func finalPredicateUsesLiveAuthorityNotAValueCopiedBeforeSuspension(_ change: String) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let visit = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await visit.refresh()
        let row = try #require(visit.rows.first)
        let choice = try #require(visit.choice(for: row))
        await fixture.client.hold(.frame(1))
        let tap = Task { await visit.approve(choice) }
        await fixture.client.waitFor(.frame(1))
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.isEmpty)
        switch change {
        case "replacement": fixture.replace(with: FolderApprovalDispatchClient(inventory: try FolderApprovalScenario.project()))
        case "removal": fixture.store.setLiveBindings(accountID: FolderApprovalScenario.account, computers: [])
        case "account": fixture.store.setLiveBindings(accountID: "different-account", computers: [fixture.computer])
        case "holder": visit.updateScope(.project(fonsoID: Data("moved".utf8), projectID: Data("pj-one".utf8)))
        case "catalog":
            let refresh = await fixture.client.nextRead
            await fixture.client.setOffered([])
            await fixture.client.catalogChanged()
            await fixture.client.waitFor(.read(refresh))
        case "serial": fixture.client.session.replace()
        case "background": visit.enterBackground()
        default: visit.updateComputerLabel("Renamed · aabbccdd")
        }
        fixture.coordinator.pruneRevokedBindings()
        await fixture.client.release(.frame(1))
        await tap.value
        let frames = await fixture.client.frames
        if change == "rename" {
            #expect(visit.computerLabel == "Renamed · aabbccdd")
            #expect(frames == [.init(method: "approve_root_confirmed", params: [
                "root": Data(FolderApprovalScenario.root.utf8),
                "expected_registration_epoch": Data(FolderApprovalScenario.epoch.utf8),
            ])])
            #expect(visit.pending.first?.phase == .unresolved)
        } else {
            #expect(frames.isEmpty)
            #expect(visit.pending.isEmpty)
            #expect(visit.notice == (change == "catalog" || change == "serial" ? .notSent : nil))
        }
    }

    @Test(arguments: [false, true])
    func stalePositiveOfferCannotEnableApprove(_ replaceClient: Bool) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let old = try fixture.visit()
        await fixture.client.hold(.offer(1))
        let probe = Task { await old.refresh() }
        await fixture.client.waitFor(.offer(1))
        if replaceClient {
            let replacement = try FolderApprovalDispatchClient(inventory: FolderApprovalScenario.project())
            await replacement.setOffered([])
            fixture.replace(with: replacement)
            let current = try fixture.visit()
            await current.refresh()
            #expect(current.action(for: try #require(current.rows.first)) == .unavailable)
        } else {
            let nextRead = await fixture.client.nextRead
            await fixture.client.setOffered([])
            await fixture.client.catalogChanged()
            await fixture.client.waitFor(.read(nextRead))
        }
        await fixture.client.release(.offer(1))
        await probe.value
        #expect(old.offered.isEmpty)
        #expect(old.rows.allSatisfy { old.choice(for: $0) == nil })
        #expect(await fixture.client.frames.isEmpty)
    }
}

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
        private let serial = Mutex<UInt64>(1)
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

extension FolderApprovalCoordinatorTests {
    @Test func aLateOutcomeCannotReplaceTheMessageForTheLastTap() async throws {
        typealias S = FolderApprovalScenario
        let paths = [S.root, "/fixture/second"]
        let roots = S.Inventory.project(roots: paths, records: paths.map { S.Inventory.record(root: $0) })
        let fixture = try S(S.Inventory.data(projects: [roots]))
        let page = try fixture.visit()
        await page.refresh()
        let client = fixture.client
        let first = try S.pick(page)
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.reply(1))
        let tap = Task { await page.approve(first) }
        await client.waitFor(.reply(1))
        defer { Task { await client.release(.reply(1)) } }
        await page.refresh()
        let second = try #require(page.rows.last.flatMap { page.choice(for: $0) })
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_approval_stale")))
        await page.approve(second)
        #expect(page.notice?.message == FolderApprovalRefusal.stale)
        await client.release(.reply(1))
        await tap.value
        #expect(page.notice?.message == FolderApprovalRefusal.stale)
        #expect(page.pending.isEmpty)
        #expect(await client.frames.map { $0.params["root"] } == paths.map { Data($0.utf8) })
    }

    @Test func bothPagesNeedAnUnambiguousProjectBeforeOfferingApproval() async throws {
        typealias S = FolderApprovalScenario
        var unreadable = S.Inventory.project(id: "other", roots: ["/fixture/other"])
        unreadable["projectId"] = nil
        let fixture = try S(S.Inventory.data(projects: [S.Inventory.project(), unreadable]))
        let computer = try fixture.visit()
        let project = try fixture.visit(scope: S.projectScope)
        await computer.refresh()
        await project.refresh()
        let row = try #require(computer.projectRows.first)
        #expect(row.displayPath == S.root)
        #expect(project.scopedProjectRows == nil)
        #expect(computer.choice(for: row) == nil)
        #expect(await fixture.client.entered.isEmpty)
    }

    @Test func anEmptyRootsListWithARegisteredFolderIsNotAnEmptyProject() async throws {
        typealias S = FolderApprovalScenario
        let contradicts = S.Inventory.project(roots: [], records: [S.Inventory.record()])
        let fixture = try S(S.Inventory.data(projects: [contradicts]))
        let project = try fixture.visit(scope: S.projectScope)
        await project.refresh()
        #expect(project.scopedProjectRows == nil)
        #expect(project.state == .unreadable)
    }

    /// The two pages share a pairing. A new owner or path can invalidate the
    /// selection even when the fields sent in the approval request are identical.
    @Test(arguments: ["owner", "workspace", "beforeOffer", "withdrawn", "unchanged"])
    func anotherReadCanVetoTheLastFrame(_ change: String) async throws {
        typealias S = FolderApprovalScenario
        let isWorkspace = change == "workspace"
        let fixture = try S(isWorkspace ? S.workspace() : S.project())
        let first = try fixture.visit(scope: isWorkspace ? .computer : S.projectScope)
        let other = try fixture.visit()
        await first.refresh()
        let choice = try S.pick(first)
        await fixture.client.hold(.frame(1))
        let tap = Task { await first.approve(choice) }
        await fixture.client.waitFor(.frame(1))
        switch change {
        case "owner", "beforeOffer":
            await fixture.client.setInventory(try S.Inventory.data(projects: [S.Inventory.project(id: "pj-other")]))
        case "workspace":
            await fixture.client.setInventory(try S.Inventory.data(workspaces: [
                S.Inventory.workspace(root: "/fixture/moved", fileID: "file-1"),
            ]))
        case "withdrawn": await fixture.client.setOffered([])
        default: break
        }
        if change == "beforeOffer" {
            // Project has already checked once for display and once at preflight.
            await fixture.client.hold(.offer(3))
            let refresh = Task { await first.refresh() }
            await fixture.client.waitFor(.offer(3))
            await fixture.client.release(.frame(1))
            await tap.value
            await fixture.client.release(.offer(3))
            await refresh.value
        } else {
            await other.refresh()
            await fixture.client.release(.frame(1))
            await tap.value
        }
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.count == (change == "unchanged" ? 1 : 0))
    }

    @Test func aStatusReadCannotOverrideNewerInventoryOrUnlockASecondTap() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let page = try fixture.visit()
        await page.refresh()
        await page.approve(try S.pick(page))
        let pending = try #require(page.pending.first)
        await fixture.client.setInventory(try S.project(state: "approved"))
        let read = await fixture.client.nextRead
        await fixture.client.hold(.read(read))
        let check = Task { await page.checkStatus(pending) }
        await fixture.client.waitFor(.read(read))
        await fixture.client.setInventory(try S.project())
        await page.refresh()
        await fixture.client.release(.read(read))
        await check.value
        #expect(page.rows.first?.status == .unapproved)
        #expect(page.pending == [pending])
        #expect(await fixture.client.frames.count == 1)
    }

    @Test func closingDuringPreflightReleasesOnlyTheUnsentReservation() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let first = try fixture.visit()
        await first.refresh()
        let choice = try S.pick(first)
        await fixture.client.hold(.read(2))
        let tap = Task { await first.approve(choice) }
        await fixture.client.waitFor(.read(2))
        first.close()
        let other = try fixture.visit(scope: S.projectScope)
        await other.refresh()
        #expect(other.pending.isEmpty)
        #expect(other.rows.contains { other.choice(for: $0) != nil })
        await fixture.client.release(.read(2))
        await tap.value
        #expect(await fixture.client.entered.isEmpty)
    }

    /// The folder's own approval is the answer, also when another project's folder is missing.
    @Test func aFoldersOwnApprovalSettlesAnUnresolvedAttempt() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let visit = try fixture.visit()
        await visit.refresh()
        await visit.approve(try S.pick(visit))
        let pending = try #require(visit.pending.first)
        await fixture.client.setInventory(try S.Inventory.data(projects: [
            S.Inventory.project(records: [S.Inventory.record(state: "approved")]),
            S.Inventory.project(id: "other", roots: [3], records: []),
        ]))
        await visit.checkStatus(pending)
        #expect(visit.pending.isEmpty)
        let row = try #require(visit.rows.first)
        try #require(row.showsApproved && row.target == pending.target)
        #expect(visit.action(for: row) == .approved)
        #expect(visit.choice(for: row) == nil)
    }

    @Test func aCatalogChangeDuringRecoveryRestoresSupportedChoices() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let page = try fixture.visit()
        await page.refresh()
        let choice = try S.pick(page)
        let client = fixture.client
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.read(3))
        await client.hold(.read(4))
        let tap = Task { await page.approve(choice) }
        await client.waitFor(.read(3))
        await client.catalogChanged()
        await client.waitFor(.read(4))
        await client.release(.read(3))
        await tap.value
        await client.release(.read(4))
        try await readTestProgress { page.rows.contains { page.choice(for: $0) != nil } }
        #expect(page.notice == .refused(FolderApprovalRefusal.declined))
        #expect(page.pending.isEmpty)
        #expect(await client.frames.count == 1)
    }
}

extension FolderApprovalCoordinatorTests {
    /// The Computer read began after the Project tap reserved its folder, so it
    /// still disproves the owner once the tap's dispatch has moved the page
    /// revision on and the Computer page can no longer display that read.
    @Test func aReadBegunAfterReservationRevokesThePermitPastADispatchFence() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.offer(2))
        await client.hold(.frame(1))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        // The same root and registration epoch, now owned by another project.
        await client.setInventory(try S.Inventory.data(projects: [S.Inventory.project(id: "pj-other")]))
        await client.hold(.read(3))
        let read = Task { await computer.refresh() }
        try await fixture.reach(.read(3))
        await client.release(.offer(2))
        try await fixture.reach(.frame(1))
        await client.release(.read(3))
        await read.value
        await client.release(.frame(1))
        await tap.value
        #expect(await client.entered.count == 1)
        #expect(await client.frames.isEmpty)
        #expect(project.pending.isEmpty)
        #expect(project.notice == .notSent)
    }

    /// A preflight read that began before another folder was reserved cannot
    /// cancel that newer reservation while the newer offer check is waiting.
    @Test func anOlderPreflightReadCannotCancelANewerReservation() async throws {
        typealias S = FolderApprovalScenario
        let second = "/fixture/second"
        let roots = [S.root, second]
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let older = try S.pick(project)
        await client.hold(.read(2))
        await client.hold(.frame(1))
        let olderTap = Task { await project.approve(older) }
        try await fixture.reach(.read(2))
        await client.setInventory(try S.Inventory.data(projects: [
            S.Inventory.project(roots: roots, records: roots.map { S.Inventory.record(root: $0) }),
        ]))
        await computer.refresh()
        let row = try #require(computer.rows.first { $0.displayPath == second })
        let newer = try #require(computer.choice(for: row))
        await client.hold(.offer(4))
        let newerTap = Task { await computer.approve(newer) }
        try await fixture.reach(.offer(4))
        await client.release(.read(2))
        try await fixture.reach(.frame(1))
        #expect(computer.pending.first { $0.path.value == second }?.phase == .waiting)
        await client.release(.offer(4))
        try await fixture.reach(.frame(2))
        await client.release(.frame(1))
        await olderTap.value
        await newerTap.value
        let frames = await client.frames
        #expect(await client.entered.count == 2)
        #expect(Set(frames.compactMap { $0.params["root"] }) == Set(roots.map { Data($0.utf8) }))
    }

    /// The tap's own preflight read proves the displayed folder changed, so the
    /// page shows the existing message for a changed folder.
    @Test func aStaleSelectionStoppedByItsPreflightReadSaysTheFolderChanged() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let page = try fixture.visit()
        await page.refresh()
        let choice = try S.pick(page)
        await fixture.client.setInventory(try S.project(epoch: S.newEpoch))
        await page.approve(choice)
        #expect(page.notice == .changed)
        #expect(page.pending.isEmpty)
        #expect(await fixture.client.entered.isEmpty)
        let replacement = try #require(page.rows.first)
        #expect(replacement.target == .project(projectID: "pj-one", root: S.root, registrationEpoch: S.newEpoch))
        #expect(page.choice(for: replacement) != nil)
    }
}

extension FolderApprovalCoordinatorTests {
    private static let secondRoot = "/fixture/second"

    private static func bothRoots() throws -> Data {
        typealias S = FolderApprovalScenario
        let roots = [S.root, secondRoot]
        return try S.Inventory.data(projects: [
            S.Inventory.project(roots: roots, records: roots.map { S.Inventory.record(root: $0) }),
        ])
    }

    /// One folder's no-offer reply began before another folder was reserved,
    /// so it stops its own tap but cannot cancel the newer reservation.
    @Test func anOlderNoOfferReplyCannotCancelANewerReservation() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(Self.bothRoots())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        await computer.refresh()
        let older = try #require(project.rows.first { $0.displayPath == S.root }.flatMap { project.choice(for: $0) })
        let newer = try #require(computer.rows.first { $0.displayPath == Self.secondRoot }
            .flatMap { computer.choice(for: $0) })
        await client.setOffered([])
        await client.hold(.offer(4))
        let olderTap = Task { await project.approve(older) }
        try await fixture.reach(.offer(4))
        await client.setOffered([.projectApproveRootConfirmed, .workspaceApproveRootConfirmed])
        await client.hold(.offer(5))
        let newerTap = Task { await computer.approve(newer) }
        try await fixture.reach(.offer(5))
        await client.release(.offer(4))
        await olderTap.value
        #expect(computer.pending.first { $0.path.value == Self.secondRoot }?.phase == .waiting)
        await client.release(.offer(5))
        await newerTap.value
        let frames = await client.frames
        #expect(await client.entered.count == 1)
        #expect(frames.map { $0.params["root"] } == [Data(Self.secondRoot.utf8)])
    }

    /// A no-offer reply that began after the reservation still vetoes it, even
    /// though the dispatch fence stops the replying page from showing its list.
    @Test func aNoOfferReplyBegunAfterReservationRevokesThePermitPastADispatchFence() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.offer(2))
        await client.hold(.frame(1))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        await client.setOffered([])
        await client.hold(.offer(3))
        let load = Task { await computer.refresh() }
        try await fixture.reach(.offer(3))
        await client.release(.offer(2))
        try await fixture.reach(.frame(1))
        await client.release(.offer(3))
        await load.value
        await client.release(.frame(1))
        await tap.value
        #expect(await client.entered.count == 1)
        #expect(await client.frames.isEmpty)
        #expect(project.pending.isEmpty)
        #expect(project.notice == .notSent)
    }

    /// A no-offer reply cannot overrule an offer reply from a check that
    /// began after it, for the same waiting folder.
    @Test func anOlderNoOfferReplyCannotOverrideANewerOfferReply() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let stale = try fixture.visit()
        let current = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.offer(2))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        await client.setOffered([])
        await client.hold(.offer(3))
        let staleLoad = Task { await stale.refresh() }
        try await fixture.reach(.offer(3))
        await client.setOffered([.projectApproveRootConfirmed, .workspaceApproveRootConfirmed])
        await current.refresh()
        await client.release(.offer(3))
        await staleLoad.value
        #expect(project.pending.first?.phase == .waiting)
        await client.release(.offer(2))
        await tap.value
        #expect(await client.entered.count == 1)
        #expect(await client.frames.count == 1)
    }

    /// The refresh started before the tap but was still waiting for its
    /// subscription, so its inventory request began after the reservation
    /// and its new owner vetoes the queued frame.
    @Test func aRefreshHeldInSubscriptionCanVetoAReservationMadeBeforeItsRead() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.subscribe(2))
        let load = Task { await computer.refresh() }
        try await fixture.reach(.subscribe(2))
        await client.hold(.offer(2))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        await client.setInventory(try S.Inventory.data(projects: [S.Inventory.project(id: "pj-other")]))
        await client.release(.subscribe(2))
        await load.value
        await client.release(.offer(2))
        await tap.value
        #expect(await client.entered.isEmpty)
        #expect(await client.frames.isEmpty)
        #expect(project.pending.isEmpty)
    }
}
