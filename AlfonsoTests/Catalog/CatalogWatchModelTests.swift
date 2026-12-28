import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct CatalogWatchModelTests {
    @Test func aCatalogVisitPausesItsInstalledReadsAndWatchesUntilThePhoneReturns() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil), body: catalogPage(rows: []))])
            let first = ScriptedWatch(), second = ScriptedWatch()
            let computer = CatalogWatchComputer([.reply(try Self.body("1")), .hold, .reply(try Self.body("3"))],
                                                watches: [first, second])
            let installed = CatalogInstalledStore(pollInterval: .seconds(60))
            let suite = "catalog-lifetime-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let environment = AppEnvironment(managementClient: ChatListComputer(),
                transportDescription: "Catalog fixture", enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true), computerClients: [],
                deletionGate: AccountDeletionGate(defaults: defaults))
            let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
                pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
                projectsPollSleep: nil, catalogAccountID: { "test" }, makeCatalogModel: { id, profile in
                    CatalogSessionModel(accountID: id, profileStore: profile,
                        readers: .init(publicClient: CatalogURLStub.client()), installed: installed, machineIDs: { [:] })
                }, defaults: defaults, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
                onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
            defer { router.stop(); Task { await computer.releaseAll() } }
            router.startHome()
            router.openCatalog()
            // Only the installed reader sees this client. No other Home reader
            // may consume its two watch streams or the held response.
            installed.bind(computers: [.init(publicKey: "one", client: computer)], accountID: "test")
            await WatchTestSupport.settle()
            #expect(await computer.watchCount == 0)
            #expect(await computer.readCount == 0)
            router.setSceneState(.foregroundActive)
            try #require(await WatchTestSupport.eventually {
                let watches = await computer.watchCount
                return watches == 1 && installed.snapshots["one"]?.freshness == .current
            })
            first.send(.notice(try #require(CatalogComputerSamples.watchNotices().first)))
            try #require(await WatchTestSupport.eventually { await computer.isHolding(2) })
            router.setSceneState(.background)
            try #require(await WatchTestSupport.eventually { first.readerStopped })
            #expect(installed.snapshots["one"]?.freshness == .stale)
            #expect(installed.snapshots["one"]?.versions.first?.version == "1")
            router.setSceneState(.foregroundActive)
            router.setSceneState(.foregroundActive)
            try #require(await WatchTestSupport.eventually {
                let watches = await computer.watchCount
                return watches == 2 && installed.snapshots["one"]?.freshness == .current
            })
            await computer.answer(2, with: try Self.body("2"))
            await WatchTestSupport.settle()
            #expect(installed.snapshots["one"]?.versions.first?.version == "3")
            #expect(await computer.readCount == 3)
            router.stop()
            try #require(await WatchTestSupport.eventually { second.readerStopped })
            #expect(installed.snapshots.isEmpty)
        }
    }

    @Test func onlyCompleteCurrentAnswersWithEverySiblingUnpinnedInferRemoval() throws {
        let current = try snapshot(rows: [Self.row("1", pinned: false), Self.row("2", pinned: false)])
        let id = try #require(current.versions.first?.id)
        #expect(current.readiness(for: id)?.removalLabel == "Removal pending")
        for sample in [
            try snapshot(rows: [Self.row("1", pinned: false), Self.row("2", pinned: nil)]),
            try snapshot(rows: [Self.row("1", pinned: false), Self.row("", pinned: false)]),
            try snapshot(rows: [Self.row("1", pinned: false), ["name": "@example/flow"]]),
            try snapshot(rows: [Self.row("1", pinned: false), Self.row("2", pinned: false), Self.row("2", pinned: true)]),
            CatalogInstalledSnapshot(answer: current.answer, freshness: .stale),
            CatalogInstalledSnapshot(answer: current.answer, freshness: .awaitingRead),
        ] {
            #expect(sample.readiness(for: id)?.label == "Ready to use")
            #expect(sample.readiness(for: id)?.removalLabel == nil)
        }
    }

    @Test func unknownReadinessDoesNotEraseAPinAndUnknownServicesStayNeutral() throws {
        var first = Self.row("1", pinned: true)
        first["here"] = "unexpected"
        var second = Self.row("2", pinned: false)
        second["here"] = "waiting"
        second["waitingFor"] = ["internal-service", "automations", "basal", "other-service"]
        let snapshot = try snapshot(rows: [first, second])
        let ids = snapshot.versions.map(\.id)
        try #require(ids.count == 2)
        #expect(snapshot.readiness(for: ids[0])?.label == "Status unknown")
        #expect(snapshot.selection(for: ids[0]) == .selected)
        #expect(snapshot.readiness(for: ids[1]) == .waiting(services: ["another service", "Automations"]))
    }

    @Test func watchNoticeDuringReadOwesOneFollowUpAndIsNeverData() async throws {
        let before = try Self.body("1", agents: ["old-agent"], pinned: false)
        let after = try Self.body("1", agents: ["new-agent"], pinned: true)
        let watch = ScriptedWatch()
        let computer = CatalogWatchComputer([.reply(before), .hold, .hold], watches: [watch], holdOpening: true)
        let clock = CatalogPollClock()
        let store = CatalogInstalledStore(waitForPoll: { try await clock.wait($0) })
        let run = Task { await store.run(computers: [.init(publicKey: "a", client: computer)], accountID: "owner") }
        defer { store.stop(); Task { await computer.releaseAll() } }

        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .current })
        clock.tick()
        try #require(await WatchTestSupport.eventually { await computer.isHolding(2) })
        try #require(await WatchTestSupport.eventually { await computer.watchCount == 1 })
        await computer.openWatch()
        let notice = try #require(CatalogComputerSamples.watchNotices().first)
        watch.send(.notice(notice))
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .awaitingRead })
        #expect(store.snapshots["a"]?.versions.first?.uses.agents == ["old-agent"])
        #expect(await computer.readCount == 2, "the hinted read waits for the read already in flight")
        await computer.answer(2, with: before)
        try #require(await WatchTestSupport.eventually { await computer.isHolding(3) })
        let old = try #require(store.snapshots["a"])
        let id = try #require(old.versions.first?.id)
        #expect(old.freshness == .awaitingRead)
        #expect(old.readiness(for: id)?.removalLabel == nil)
        await computer.answer(3, with: after)
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .current })
        #expect(store.snapshots["a"]?.versions.first?.uses.agents == ["new-agent"])
        #expect(await computer.readCount == 3)
        store.stop()
        await run.value
        #expect(watch.readerStopped)
    }

    @Test func failedHintRetriesByPollEvenWithAnOpenWatchUntilCovered() async throws {
        let before = try Self.body("1", pinned: false)
        let watch = ScriptedWatch()
        let computer = CatalogWatchComputer([.reply(before), .fail, .reply(try Self.body("2"))], watches: [watch])
        let clock = CatalogPollClock()
        let store = CatalogInstalledStore(waitForPoll: { try await clock.wait($0) })
        let run = Task { await store.run(computers: [.init(publicKey: "a", client: computer)], accountID: "owner") }
        defer { store.stop() }

        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .current })
        watch.send(.notice(try #require(CatalogComputerSamples.watchNotices().first)))
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .stale })
        let stale = try #require(store.snapshots["a"])
        let id = try #require(stale.versions.first?.id)
        #expect(stale.readiness(for: id)?.label == "Ready to use")
        #expect(stale.readiness(for: id)?.removalLabel == nil)
        clock.tick()
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.versions.first?.version == "2" })
        #expect(store.snapshots["a"]?.freshness == .current)
        clock.tick()
        try #require(await WatchTestSupport.eventually { await clock.waitCount == 3 })
        await WatchTestSupport.settle()
        #expect(await computer.readCount == 3, "the answer covers the hint without closing the watch")
        #expect(!watch.readerStopped)
        #expect(await computer.watchCount == 1)
        store.stop()
        await run.value
    }

    @Test func unreachableComputerRecoversWithoutChangingTheOtherSelection() async throws {
        let a = CatalogWatchComputer([.reply(try Self.body("1"))], watches: [ScriptedWatch()])
        let b = CatalogWatchComputer([.fail, .reply(try Self.body("2"))])
        let clock = CatalogPollClock()
        let store = CatalogInstalledStore(waitForPoll: { try await clock.wait($0) })
        let run = Task { await store.run(computers: [.init(publicKey: "a", client: a), .init(publicKey: "b", client: b)],
                                         accountID: "owner") }
        defer { store.stop() }

        try #require(await WatchTestSupport.eventually {
            store.snapshots["a"]?.freshness == .current && store.snapshots["b"]?.freshness == .stale
        })
        #expect(store.snapshots["b"]?.answer == nil)
        clock.tick()
        try #require(await WatchTestSupport.eventually { store.snapshots["b"]?.freshness == .current })
        let package = CatalogInstalledVersion.PackageID(kind: "flow", name: "@example/flow")
        #expect(store.snapshots["a"]?.selectedVersions(for: package) == ["1"])
        #expect(store.snapshots["b"]?.selectedVersions(for: package) == ["2"])
        store.stop()
        await run.value
    }

    @Test func swappingIndicesKeepsKeysButRestartsWatchesAndCoverage() async throws {
        let aFirst = ScriptedWatch(), aSecond = ScriptedWatch()
        let bFirst = ScriptedWatch(), bSecond = ScriptedWatch()
        let a = CatalogWatchComputer([.reply(try Self.body("a1")), .hold, .hold, .reply(try Self.body("a3"))],
                                     watches: [aFirst, aSecond])
        let b = CatalogWatchComputer([.reply(try Self.body("b1")), .hold], watches: [bFirst, bSecond])
        let aBinding = CatalogInstalledStore.Computer(publicKey: "a", client: a)
        let bBinding = CatalogInstalledStore.Computer(publicKey: "b", client: b)
        let store = CatalogInstalledStore(pollInterval: .seconds(60))
        let first = Task { await store.run(computers: [aBinding, bBinding], accountID: "owner") }
        defer { store.stop(); Task { await a.releaseAll(); await b.releaseAll() } }
        try #require(await WatchTestSupport.eventually {
            store.snapshots["a"]?.freshness == .current && store.snapshots["b"]?.freshness == .current
        })
        let notices = try CatalogComputerSamples.watchNotices()
        try #require(notices.count == 3)
        aFirst.send(.notice(notices[2]))
        try #require(await WatchTestSupport.eventually { await a.isHolding(2) })

        let second = Task { await store.run(computers: [bBinding, aBinding], accountID: "owner") }
        try #require(await WatchTestSupport.eventually {
            let aReady = await a.isHolding(3)
            let bReady = await b.isHolding(2)
            return aReady && bReady
        })
        first.cancel()
        await first.value
        #expect(aFirst.readerStopped && bFirst.readerStopped)
        #expect(store.snapshots["a"]?.versions.first?.version == "a1")
        #expect(store.snapshots["b"]?.versions.first?.version == "b1")
        #expect(store.snapshots["a"]?.freshness == .stale && store.snapshots["b"]?.freshness == .stale)
        await a.answer(3, with: try Self.body("a2"))
        await b.answer(2, with: try Self.body("b2"))
        await a.answer(2, with: try Self.body("discard-me"))
        try #require(await WatchTestSupport.eventually {
            store.snapshots["a"]?.versions.first?.version == "a2" && store.snapshots["b"]?.versions.first?.version == "b2"
        })
        await WatchTestSupport.settle()
        #expect(store.snapshots["a"]?.versions.first?.version == "a2")
        aSecond.send(.notice(notices[0]))
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.versions.first?.version == "a3" })
        #expect(store.snapshots["b"]?.versions.first?.version == "b2")
        #expect(await a.watchCount == 2)
        #expect(await b.watchCount == 2)
        store.stop()
        await second.value
    }

    @Test func replacingAClientOrAccountAndStoppingRejectsOverlappingReplies() async throws {
        let oldWatch = ScriptedWatch(), newWatch = ScriptedWatch(), accountWatch = ScriptedWatch()
        let old = CatalogWatchComputer([.reply(try Self.body("old")), .hold], watches: [oldWatch])
        let new = CatalogWatchComputer([.hold, .hold], watches: [newWatch, accountWatch])
        let removed = CatalogWatchComputer([.reply(try Self.body("removed"))])
        let store = CatalogInstalledStore(pollInterval: .seconds(60))
        let first = Task {
            await store.run(computers: [.init(publicKey: "key", client: old), .init(publicKey: "removed", client: removed)],
                            accountID: "owner")
        }
        defer { store.stop(); Task { await old.releaseAll(); await new.releaseAll() } }
        try #require(await WatchTestSupport.eventually {
            store.snapshots["key"]?.freshness == .current && store.snapshots["removed"]?.freshness == .current
        })
        let notice = try #require(CatalogComputerSamples.watchNotices().first)
        oldWatch.send(.notice(notice))
        try #require(await WatchTestSupport.eventually { await old.isHolding(2) })

        let binding = CatalogInstalledStore.Computer(publicKey: "key", client: new)
        let replacement = Task { await store.run(computers: [binding], accountID: "owner") }
        try #require(await WatchTestSupport.eventually { await new.isHolding(1) })
        await first.value
        #expect(oldWatch.readerStopped)
        #expect(store.snapshots["removed"] == nil)
        #expect(store.snapshots["key"]?.answer == nil)
        await new.answer(1, with: try Self.body("replacement"))
        try #require(await WatchTestSupport.eventually { store.snapshots["key"]?.freshness == .current })
        await old.answer(2, with: try Self.body("old-late"))
        await WatchTestSupport.settle()
        #expect(store.snapshots["key"]?.versions.first?.version == "replacement")
        try #require(await WatchTestSupport.eventually { await new.watchCount == 1 })

        let differentAccount = Task { await store.run(computers: [binding], accountID: "different owner") }
        try #require(await WatchTestSupport.eventually { await new.isHolding(2) })
        await replacement.value
        #expect(newWatch.readerStopped)
        #expect(store.snapshots["key"]?.answer == nil)
        try #require(await WatchTestSupport.eventually { await new.watchCount == 2 })
        store.stop()
        await differentAccount.value
        await new.answer(2, with: try Self.body("after-stop"))
        await WatchTestSupport.settle()
        #expect(accountWatch.readerStopped)
        #expect(store.snapshots.isEmpty)
        #expect(await new.readCount == 2)
    }

    @Test func refreshAfterOutcomeRechecksBothReadersAndIgnoresSupersededReply() async throws {
        let aWatch = ScriptedWatch(), bWatch = ScriptedWatch()
        let a = CatalogWatchComputer([.reply(try Self.body("a1")), .hold, .hold], watches: [aWatch])
        let b = CatalogWatchComputer([.reply(try Self.body("b1")), .hold], watches: [bWatch])
        let time = CatalogReadClock()
        let store = CatalogInstalledStore(pollInterval: .seconds(60), now: { time.now })
        let run = Task { await store.run(computers: [.init(publicKey: "a", client: a), .init(publicKey: "b", client: b)],
                                         accountID: "owner") }
        defer { store.stop(); Task { await a.releaseAll(); await b.releaseAll() } }
        try #require(await WatchTestSupport.eventually {
            store.snapshots["a"]?.freshness == .current && store.snapshots["b"]?.freshness == .current
        })
        aWatch.send(.notice(try #require(CatalogComputerSamples.watchNotices().first)))
        try #require(await WatchTestSupport.eventually { await a.isHolding(2) })
        let cutoff = time.now
        time.advance(by: .seconds(1))

        store.refreshInstalled(accountID: "owner", startedAfter: cutoff)
        try #require(await WatchTestSupport.eventually { await a.isHolding(3) })
        try #require(await WatchTestSupport.eventually { await b.isHolding(2) }, "the quiet reader must also recheck")
        store.refreshInstalled(accountID: "owner", startedAfter: cutoff)

        await a.answer(3, with: try Self.body("a3"))
        await b.answer(2, with: try Self.body("b2"))
        try #require(await WatchTestSupport.eventually {
            store.snapshots["a"]?.versions.first?.version == "a3" && store.snapshots["b"]?.versions.first?.version == "b2"
        })
        let aStarted = try #require(store.snapshots["a"]?.readStartedAt)
        let bStarted = try #require(store.snapshots["b"]?.readStartedAt)
        #expect(aStarted > cutoff)
        #expect(bStarted > cutoff)
        await a.answer(2, with: try Self.body("a2-late"))
        await WatchTestSupport.settle()
        #expect(store.snapshots["a"]?.versions.first?.version == "a3")
        #expect(store.snapshots["a"]?.readStartedAt == aStarted)
        #expect(await a.readCount == 3)
        #expect(await b.readCount == 2)
        store.stop()
        await run.value
    }

    @Test func coveredReaderPollReplacesHungOutcomeReadOnlyAfterThreshold() async throws {
        let watch = ScriptedWatch()
        let computer = CatalogWatchComputer([.reply(try Self.body("1")), .reply(try Self.body("2")), .hold, .hold],
                                            watches: [watch])
        let poll = CatalogPollClock()
        let time = CatalogReadClock()
        let store = CatalogInstalledStore(now: { time.now }, waitForPoll: { try await poll.wait($0) })
        let run = Task { await store.run(computers: [.init(publicKey: "a", client: computer)], accountID: "owner") }
        defer { store.stop(); Task { await computer.releaseAll() } }
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.versions.first?.version == "1" })
        // A completed read after the notice confirms the watch is open and the notice has been handled.
        watch.send(.notice(try #require(CatalogComputerSamples.watchNotices().first)))
        try #require(await WatchTestSupport.eventually {
            store.snapshots["a"]?.versions.first?.version == "2" && store.snapshots["a"]?.freshness == .current
        })
        poll.tick()
        try #require(await WatchTestSupport.eventually { await poll.waitCount == 2 })
        await WatchTestSupport.settle()
        #expect(await computer.readCount == 2, "polling skips the settled reader")

        let cutoff = time.now
        time.advance(by: .seconds(1))
        store.refreshInstalled(accountID: "owner", startedAfter: cutoff)
        try #require(await WatchTestSupport.eventually { await computer.isHolding(3) })
        time.advance(by: .seconds(ComputerReadPolicy.stuckReadAfter - 1))
        poll.tick()
        try #require(await WatchTestSupport.eventually { await poll.waitCount == 3 })
        await WatchTestSupport.settle()
        #expect(await computer.readCount == 3, "a poll before the threshold must not duplicate the forced read")
        #expect(store.snapshots["a"]?.versions.first?.version == "2")

        time.advance(by: .seconds(2))
        poll.tick()
        try #require(await WatchTestSupport.eventually { await computer.isHolding(4) }, "polling replaces a stuck forced read")
        await computer.answer(4, with: try Self.body("4"))
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.versions.first?.version == "4" })
        let started = try #require(store.snapshots["a"]?.readStartedAt)
        #expect(started > cutoff)
        await computer.answer(3, with: try Self.body("3-late"))
        poll.tick()
        try #require(await WatchTestSupport.eventually { await poll.waitCount == 5 })
        await WatchTestSupport.settle()
        #expect(store.snapshots["a"]?.versions.first?.version == "4")
        #expect(store.snapshots["a"]?.readStartedAt == started)
        #expect(await computer.readCount == 4)
        #expect(!watch.readerStopped)
        store.stop()
        await run.value
    }

    private func snapshot(rows: [[String: Any]]) throws -> CatalogInstalledSnapshot {
        let data = try JSONSerialization.data(withJSONObject: ["packages": rows])
        return CatalogInstalledSnapshot(answer: try CatalogInstalledAnswer.decode(data), freshness: .current)
    }

    private static func row(_ version: String, pinned: Bool?) -> [String: Any] {
        var result: [String: Any] = ["kind": "flow", "name": "@example/flow", "here": "active", "version": version]
        if let pinned { result["pinned"] = pinned }
        return result
    }

    private static func body(_ version: String, agents: [String] = [], pinned: Bool = true) throws -> Data {
        var result = row(version, pinned: pinned)
        result["usedBy"] = ["agents": agents, "projects": [], "computer": []]
        return try JSONSerialization.data(withJSONObject: ["packages": [result]])
    }
}

@MainActor private final class CatalogReadClock {
    private(set) var now = ContinuousClock.now

    func advance(by duration: Duration) { now = now.advanced(by: duration) }
}

private actor CatalogPollClock {
    private let ticks: AsyncStream<Void>
    private nonisolated let continuation: AsyncStream<Void>.Continuation
    private(set) var waitCount = 0

    init() { (ticks, continuation) = AsyncStream.makeStream(of: Void.self) }

    nonisolated func tick() { continuation.yield(()) }

    func wait(_: Duration) async throws {
        waitCount += 1
        for await _ in ticks { return }
        throw CancellationError()
    }
}

private actor CatalogWatchComputer: ManagementClient {
    enum Read: Sendable { case reply(Data), fail, hold }

    private var reads: [Read]
    private var watches: [ScriptedWatch]
    private var holdOpening: Bool
    private var watchOpening: CheckedContinuation<Void, Never>?
    private var held: [Int: CheckedContinuation<Data, any Error>] = [:]
    private(set) var readCount = 0
    private(set) var watchCount = 0

    init(_ reads: [Read], watches: [ScriptedWatch] = [], holdOpening: Bool = false) {
        self.reads = reads
        self.watches = watches
        self.holdOpening = holdOpening
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.catalogInstalled.rawValue && params.isEmpty)
        readCount += 1
        guard !reads.isEmpty else { throw URLError(.badServerResponse) }
        switch reads.removeFirst() {
        case .reply(let data):
            return data
        case .fail:
            throw URLError(.notConnectedToInternet)
        case .hold:
            // Deliberately ignore task cancellation to exercise late replies.
            return try await withCheckedThrowingContinuation { held[readCount] = $0 }
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == FedOperation.catalogInstalledWatch.rawValue && params.isEmpty)
        watchCount += 1
        guard !watches.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed) }
        let watch = watches.removeFirst()
        if holdOpening { await withCheckedContinuation { watchOpening = $0 } }
        return watch
    }

    func isHolding(_ number: Int) -> Bool { held[number] != nil }

    func answer(_ number: Int, with body: Data) {
        held.removeValue(forKey: number)?.resume(returning: body)
    }

    func openWatch() {
        holdOpening = false
        watchOpening?.resume()
        watchOpening = nil
    }

    func releaseAll() {
        openWatch()
        for continuation in held.values { continuation.resume(throwing: CancellationError()) }
        held.removeAll()
    }
}

// MARK: - Shared automatic package updates

/// A paired computer for the automatic updates switch: scripted installed
/// reads, an optional installed watch, tracked writes and settled-outcome
/// lookups, and every request it saw. Its availability can change while the
/// client stays the same, as a real connection's can.
actor AutoUpdatesTestComputer: ManagementCatalogSource {
    enum Read: Sendable { case reply(Data), fail, hold }
    enum Write: Sendable { case reply(Data), refuse(String), fail(any Error), lose(effect: String), hold }

    struct Sent: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    private var reads: [Read]
    private var writes: [Write]
    private var settled: [Result<Data, any Error>]
    private var offersWrite: Bool
    private var watches: [ScriptedWatch]
    private var availabilityListeners: [AsyncStream<Void>.Continuation] = []
    private var gatesDispatch: Bool
    private var dispatchGate: CheckedContinuation<Void, Never>?
    private var heldRead: CheckedContinuation<Data, any Error>?
    private var heldWrite: CheckedContinuation<Data, any Error>?
    private(set) var readCount = 0
    private(set) var attempts = 0
    private(set) var bareCalls: [String] = []
    private(set) var sent: [Sent] = []
    private(set) var lookups: [String] = []
    private(set) var probes: [String] = []
    private(set) var watchCount = 0

    /// The last read repeats once the script runs out. Without `watches`, the
    /// installed watch is refused and the reads are polled.
    init(reads: [Read], writes: [Write] = [], settled: [Result<Data, any Error>] = [],
         offersWrite: Bool = true, gatesDispatch: Bool = false, watches: [ScriptedWatch] = []) {
        self.reads = reads
        self.writes = writes
        self.settled = settled
        self.offersWrite = offersWrite
        self.gatesDispatch = gatesDispatch
        self.watches = watches
    }

    /// A fresh stream per listener: a rebound reader cancels its old stream
    /// without ending the next one.
    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        availabilityListeners.append(continuation)
        return stream
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.catalogInstalledWatch.rawValue, !watches.isEmpty else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
        }
        watchCount += 1
        return watches.removeFirst()
    }

    /// Stops offering the change and reports an availability change, as a
    /// computer whose operation list changed does.
    func withdrawWrite() {
        offersWrite = false
        for listener in availabilityListeners { listener.yield(()) }
    }

    /// Offers the change again and reports an availability change.
    func restoreWrite() {
        offersWrite = true
        for listener in availabilityListeners { listener.yield(()) }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.catalogInstalled.rawValue, params.isEmpty else {
            bareCalls.append(method)
            throw URLError(.unsupportedURL)
        }
        readCount += 1
        let next = reads.count > 1 ? reads.removeFirst() : (reads.first ?? .fail)
        switch next {
        case .reply(let body): return body
        case .fail: throw URLError(.notConnectedToInternet)
        case .hold: return try await withCheckedThrowingContinuation { heldRead = $0 }
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, dispatchAllowed: nil)
    }

    /// Like the transport, checks `dispatchAllowed` once more just before the frame is written.
    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        attempts += 1
        if gatesDispatch { await withCheckedContinuation { dispatchGate = $0 } }
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        sent.append(.init(method: method, params: params))
        let effect = "effect-\(sent.count)"
        guard !writes.isEmpty else { throw ManagementTrackedCallError(effect: nil, underlying: URLError(.badServerResponse)) }
        switch writes.removeFirst() {
        case .reply(let body):
            return .init(body: body, effect: effect)
        case .refuse(let code):
            throw ManagementTrackedCallError(effect: effect,
                                             underlying: ManagementCallError(message: "Private producer wording", code: code))
        case .fail(let error):
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        case .lose(let lost):
            throw ManagementTrackedCallError(effect: lost, underlying: URLError(.networkConnectionLost))
        case .hold:
            let body = try await withCheckedThrowingContinuation { heldWrite = $0 }
            return .init(body: body, effect: effect)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append("\(effect) \(method)")
        guard !settled.isEmpty else { throw FedSettledOutcomeError.timedOut }
        return try settled.removeFirst().get()
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        probes.append(method)
        return method != FedOperation.catalogAutoUpdatesSet.rawValue || offersWrite
    }

    func setReads(_ next: [Read]) { reads = next }
    func isHoldingRead() -> Bool { heldRead != nil }
    func isHoldingWrite() -> Bool { heldWrite != nil }
    func isHoldingDispatch() -> Bool { dispatchGate != nil }

    func answerRead(_ body: Data) {
        heldRead?.resume(returning: body)
        heldRead = nil
    }

    func answerWrite(_ body: Data) {
        heldWrite?.resume(returning: body)
        heldWrite = nil
    }

    func openDispatch() {
        gatesDispatch = false
        dispatchGate?.resume()
        dispatchGate = nil
    }

    func releaseAll() {
        openDispatch()
        heldRead?.resume(throwing: CancellationError())
        heldRead = nil
        heldWrite?.resume(throwing: CancellationError())
        heldWrite = nil
    }
}

enum AutoUpdatesSamples {
    static let otherComputer = String(repeating: "b1", count: 16)
    static let fleet = String(repeating: "0f", count: 16)
    static let otherFleet = String(repeating: "fc", count: 16)

    /// A setting as the transport hands it over: camelized, with change
    /// metadata only after the first change, and a fleet only for a computer
    /// that follows a shared registry.
    static func setting(_ position: Int, on: Bool, fleet: String? = nil, changedOn: String = otherComputer) -> [String: Any] {
        var setting: [String: Any] = position > 0
            ? ["on": on, "logPosition": position, "changedAtMs": 1_000 + position, "changedOn": changedOn]
            : ["on": false, "logPosition": 0]
        if let fleet { setting["fleet"] = fleet }
        return setting
    }

    static func installed(_ setting: [String: Any]?) -> AutoUpdatesTestComputer.Read {
        var answer: [String: Any] = ["packages": []]
        if let setting { answer["autoUpdates"] = setting }
        return .reply(catalogData(answer))
    }

    static func read(_ position: Int, on: Bool, fleet: String? = nil) -> AutoUpdatesTestComputer.Read {
        installed(setting(position, on: on, fleet: fleet))
    }

    /// An installed answer's bytes, for releasing a held read.
    static func installedBody(_ position: Int, on: Bool, fleet: String? = nil) -> Data {
        catalogData(["packages": [], "autoUpdates": setting(position, on: on, fleet: fleet)])
    }

    static func reply(_ position: Int, on: Bool, fleet: String? = nil) -> Data {
        catalogData(setting(position, on: on, fleet: fleet))
    }
}

/// Request keys handed out in order, one per write.
@MainActor final class AutoUpdatesKeys {
    private var next: [String]
    private(set) var issued: [String] = []

    init(_ keys: [String] = ["key-1", "key-2", "key-3"]) { next = keys }

    func make() -> String {
        let key = next.isEmpty ? "key-extra-\(issued.count)" : next.removeFirst()
        issued.append(key)
        return key
    }
}

/// A started visit whose installed reads repeat only on `clock.tick()` or a refresh.
@MainActor func autoUpdatesSession(_ computers: [(String, AutoUpdatesTestComputer)], keys: AutoUpdatesKeys? = AutoUpdatesKeys(),
                                   reviews: CatalogReviewStore = CatalogReviewStore())
    -> (model: CatalogSessionModel, clock: AutoUpdatesPollClock, reviews: CatalogReviewStore, installed: CatalogInstalledStore) {
    CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil), body: catalogPage(rows: []))])
    let clock = AutoUpdatesPollClock()
    let installed = CatalogInstalledStore(waitForPoll: { try await clock.wait($0) })
    let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
    let model: CatalogSessionModel
    if let keys {
        model = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()),
                                    installed: installed, machineIDs: { [:] }, makeRequestKey: { keys.make() })
    } else {
        model = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()),
                                    installed: installed, machineIDs: { [:] })
    }
    let paired = computers.map { CatalogInstalledStore.Computer(publicKey: $0.0, client: $0.1) }
    reviews.setLiveBindings(accountID: "test", computers: paired)
    model.useReviewStore(reviews)
    model.start(computers: paired)
    return (model, clock, reviews, installed)
}

actor AutoUpdatesPollClock {
    private let ticks: AsyncStream<Void>
    private nonisolated let continuation: AsyncStream<Void>.Continuation

    init() { (ticks, continuation) = AsyncStream.makeStream(of: Void.self) }

    nonisolated func tick() { continuation.yield(()) }

    func wait(_: Duration) async throws {
        for await _ in ticks { return }
        throw CancellationError()
    }
}

@MainActor
struct CatalogAutoUpdatesTests {
    private typealias Samples = AutoUpdatesSamples
    private static let method = "catalog.auto_updates_set"

    @Test func neverSetSwitchTurnsOnOnceAtTheDisplayedPositionAndSettlesOnTheReRead() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(0, on: false)],
                                            writes: [.reply(Samples.reply(1, on: true))])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let before = model.autoUpdates.display
            #expect(before.on == false)
            #expect(before.status == nil)
            #expect(before.token?.registry == .standalone(computerKey: "a"))
            #expect(model.autoUpdates.set(false, displayed: before.token) == nil, "the switch already shows Off")
            await a.setReads([Samples.read(1, on: true)])
            let readsBefore = await a.readCount
            let write = try #require(model.autoUpdates.set(true, displayed: before.token))
            await write.value
            let sent = await a.sent
            #expect(sent.count == 1)
            Self.expectWrite(sent.first, on: true, position: 0, fleet: nil, key: "key-1")
            try #require(await WatchTestSupport.eventually {
                let shown = model.autoUpdates.display
                return shown.on == true && shown.status == nil && shown.token != nil
            })
            #expect(await a.readCount > readsBefore, "settling re-reads through the installed refresh")
            #expect(await a.attempts == 1)
            #expect(await a.lookups.isEmpty)
            #expect(!(await a.bareCalls).contains(Self.method), "the change only travels as a tracked call")
        }
    }

    @Test func pendingWriteShowsCheckingOffersNoSecondSendAndStaysTrackedAcrossForeground() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(4, on: true)], writes: [.hold])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let token = model.autoUpdates.display.token
            _ = try #require(model.autoUpdates.set(false, displayed: token))
            try #require(await WatchTestSupport.eventually { await a.isHoldingWrite() })
            let pending = model.autoUpdates.display
            #expect(pending.on == true, "no optimistic toggle")
            #expect(pending.status == .checking)
            #expect(pending.status?.line == "Checking the setting…")
            #expect(pending.token == nil)
            #expect(model.autoUpdates.set(false, displayed: token) == nil)
            // The frame already left the phone: leaving and returning keeps it tracked.
            model.setForeground(false)
            model.setForeground(true)
            await a.setReads([Samples.read(5, on: false)])
            await a.answerWrite(Samples.reply(5, on: false))
            try #require(await WatchTestSupport.eventually {
                let shown = model.autoUpdates.display
                return shown.on == false && shown.status == nil
            })
            #expect(await a.attempts == 1)
            #expect(await a.sent.count == 1)
            Self.expectWrite((await a.sent).first, on: false, position: 4, fleet: nil, key: "key-1")
        }
    }

    @Test func fleetWriteGoesToTheFirstOfferingComputerReportingTheWinnerWithItsFleet() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(3, on: false, fleet: Samples.fleet)], offersWrite: true)
            let b = AutoUpdatesTestComputer(reads: [Samples.read(4, on: true, fleet: Samples.fleet)], offersWrite: false)
            let c = AutoUpdatesTestComputer(reads: [Samples.read(4, on: true, fleet: Samples.fleet)],
                                            writes: [.lose(effect: "lost-1")])
            let (model, _, _, installed) = autoUpdatesSession([("a", a), ("b", b), ("c", c)])
            defer { model.stop(); Task { await a.releaseAll(); await b.releaseAll(); await c.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a", "b", "c"]))
            let display = model.autoUpdates.display
            #expect(display.on == true, "the newest position in the fleet wins")
            #expect(display.token?.target.computerKey == "c", "a reports an older position and b can't write")
            #expect(display.token?.registry == .fleet(Samples.fleet))
            _ = try #require(model.autoUpdates.set(false, displayed: display.token))
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.status == .unconfirmed })
            Self.expectWrite((await c.sent).first, on: false, position: 4, fleet: Samples.fleet, key: "key-1")
            // The lost reply is looked up on the computer that was sent it, never resent anywhere.
            #expect(await c.lookups == ["lost-1 \(Self.method)"])
            #expect(model.autoUpdates.display.status == .unconfirmed)
            #expect(model.autoUpdates.display.status?.line == "Couldn't confirm the change.")
            #expect(await c.sent.count == 1)
            #expect(await a.attempts == 0)
            #expect(await b.attempts == 0)
        }
    }

    @Test func lostReplyIsAcceptedOnlyFromTheRecordedOutcome() async throws {
        try await withCatalogNetwork { @MainActor in
            // The re-read after the recorded reply is held, then reports the change.
            let a = AutoUpdatesTestComputer(reads: [Samples.read(0, on: false, fleet: Samples.fleet), .hold,
                                                    Samples.read(2, on: true, fleet: Samples.fleet)],
                                            writes: [.lose(effect: "lost-1")],
                                            settled: [.success(Samples.reply(2, on: true, fleet: Samples.fleet))])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            _ = try #require(model.autoUpdates.set(true, displayed: model.autoUpdates.display.token))
            try #require(await WatchTestSupport.eventually { await a.lookups.count == 1 })
            // The recorded reply proves the value while the re-read still reports the old one.
            try #require(await WatchTestSupport.eventually { await a.isHoldingRead() })
            #expect(model.autoUpdates.display == .init(on: true, status: .checking, token: nil))
            await a.answerRead(Samples.installedBody(2, on: true, fleet: Samples.fleet))
            try #require(await WatchTestSupport.eventually {
                let shown = model.autoUpdates.display
                return shown.on == true && shown.status == nil && shown.token != nil
            })
            #expect(await a.sent.count == 1)
            #expect(await a.lookups == ["lost-1 \(Self.method)"])
        }
    }

    @Test func replyFromAnotherFleetOrWithoutAdvancingIsNotProof() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(
                reads: [Samples.read(2, on: false, fleet: Samples.fleet)],
                writes: [.reply(Samples.reply(3, on: true, fleet: Samples.otherFleet)),
                         .reply(Samples.reply(3, on: true)),
                         .reply(Samples.reply(2, on: true, fleet: Samples.fleet))])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            for attempt in 1...3 {
                try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
                let token = model.autoUpdates.display.token
                let write = try #require(model.autoUpdates.set(true, displayed: token))
                await write.value
                #expect(model.autoUpdates.display.on == false, "attempt \(attempt) never moves the switch")
                #expect(model.autoUpdates.display.status == .unconfirmed)
                #expect(model.autoUpdates.set(true, displayed: token) == nil, "a failure needs a fresh tap")
            }
            let sent = await a.sent
            #expect(sent.count == 3)
            for (index, write) in sent.enumerated() {
                Self.expectWrite(write, on: true, position: 2, fleet: Samples.fleet, key: "key-\(index + 1)")
            }
        }
    }

    @Test func settingChangedAtTheSamePositionInAnotherFleetRefreshesWithoutResending() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(0, on: false, fleet: Samples.otherFleet),
                                                    Samples.read(0, on: false, fleet: Samples.fleet)],
                                            writes: [.refuse("setting_changed"), .reply(Samples.reply(2, on: true, fleet: Samples.fleet))])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let stale = try #require(model.autoUpdates.display.token)
            #expect(stale.registry == .fleet(Samples.otherFleet))
            let write = try #require(model.autoUpdates.set(true, displayed: stale))
            await write.value
            try #require(await WatchTestSupport.eventually {
                model.autoUpdates.display.token?.registry == .fleet(Samples.fleet)
            })
            let refreshed = model.autoUpdates.display
            #expect(refreshed.on == false, "equal positions in two fleets are never compared")
            #expect(refreshed.status == .changedElsewhere)
            #expect(refreshed.status?.line == "This setting changed on another device.")
            #expect(refreshed.token?.setting.logPosition == 0)
            #expect(model.autoUpdates.set(true, displayed: stale) == nil)
            #expect(await a.sent.count == 1, "a conflict is never retried by itself")
            Self.expectWrite((await a.sent).first, on: true, position: 0, fleet: Samples.otherFleet, key: "key-1")
            // A deliberate tap on the refreshed switch sends against the new fleet.
            let retry = try #require(model.autoUpdates.set(true, displayed: refreshed.token))
            await retry.value
            Self.expectWrite((await a.sent).last, on: true, position: 0, fleet: Samples.fleet, key: "key-2")
        }
    }

    @Test func settingChangedNeverOffersTheRefusedRevisionAgain() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(6, on: true)], writes: [.refuse("setting_changed")])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let readsBefore = await a.readCount
            let write = try #require(model.autoUpdates.set(false, displayed: model.autoUpdates.display.token))
            await write.value
            try #require(await WatchTestSupport.eventually { await a.readCount > readsBefore })
            await WatchTestSupport.settle()
            let shown = model.autoUpdates.display
            #expect(shown.on == true)
            #expect(shown.status == .changedElsewhere)
            #expect(shown.token == nil, "the computer said this revision is out of date")
            #expect(await a.sent.count == 1)
        }
    }

    @Test(arguments: [
        ("operator_declined", "Not changed. Verifying it’s you didn’t complete."),
        ("operator_presence_unavailable", "Not changed. Verifying it’s you didn’t complete."),
        ("hub_not_ready", "Not changed. The computers aren't connected to each other yet. Try again in a moment."),
        ("request_key_conflict", "Not changed."),
        ("invalid_request", "Not changed."),
    ])
    func refusalShowsPlainCopyAndChangesNothing(code: String, line: String) async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(2, on: false, fleet: Samples.fleet)], writes: [.refuse(code)])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let token = model.autoUpdates.display.token
            let write = try #require(model.autoUpdates.set(true, displayed: token))
            await write.value
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let shown = model.autoUpdates.display
            #expect(shown.on == false)
            #expect(shown.status?.line == line)
            #expect(shown.status?.line.contains(code) == false)
            #expect(shown.token != token, "a failure needs a fresh tap on the redrawn switch")
            #expect(model.autoUpdates.set(true, displayed: token) == nil)
            #expect(await a.sent.count == 1)
            #expect(await a.lookups.isEmpty, "a refusal is the answer, not a lost reply")
            Self.expectWrite((await a.sent).first, on: true, position: 2, fleet: Samples.fleet, key: "key-1")
        }
    }

    @Test func disagreeingComputersAtOnePositionInOneFleetAreUnavailable() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(5, on: true, fleet: Samples.fleet)])
            let b = AutoUpdatesTestComputer(reads: [Samples.read(5, on: false, fleet: Samples.fleet)])
            let (model, _, _, installed) = autoUpdatesSession([("a", a), ("b", b)])
            defer { model.stop(); Task { await a.releaseAll(); await b.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a", "b"]))
            #expect(model.autoUpdates.display == .init(on: nil, status: .unavailable, token: nil))
            #expect(model.autoUpdates.display.status?.line == "Setting unavailable")
        }
    }

    @Test func computersFollowingDifferentRegistriesAreUnavailableEvenAtEqualPositions() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(3, on: true)])
            let b = AutoUpdatesTestComputer(reads: [Samples.read(3, on: true, fleet: Samples.fleet)])
            let c = AutoUpdatesTestComputer(reads: [Samples.read(9, on: true, fleet: Samples.fleet)])
            let (model, _, _, installed) = autoUpdatesSession([("a", a), ("b", b), ("c", c)])
            defer { model.stop(); Task { await a.releaseAll(); await b.releaseAll(); await c.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a", "b", "c"]))
            let display = model.autoUpdates.display
            #expect(display == .init(on: nil, status: .unavailable, token: nil))
            #expect(await a.attempts + b.attempts + c.attempts == 0)
        }
    }

    @Test func olderReadNeverReplacesANewerOneEvenAfterItsComputerGoesStale() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(7, on: true, fleet: Samples.fleet), .fail])
            let b = AutoUpdatesTestComputer(reads: [Samples.read(6, on: false, fleet: Samples.fleet)])
            let (model, clock, _, installed) = autoUpdatesSession([("a", a), ("b", b)])
            defer { model.stop(); Task { await a.releaseAll(); await b.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a", "b"]))
            #expect(model.autoUpdates.display.token?.target.computerKey == "a")
            #expect(model.autoUpdates.display.on == true)
            clock.tick()
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.on == nil })
            #expect(await a.readCount == 2)
            let display = model.autoUpdates.display
            #expect(display.on == nil, "b's older Off never replaces a's newer On")
            #expect(display.status == .unavailable)
            #expect(display.token == nil)
        }
    }

    @Test func malformedCurrentSettingIsUnavailableAndProbesNoWrite() async throws {
        try await withCatalogNetwork { @MainActor in
            let missingChange: [String: Any] = ["on": true, "logPosition": 3]
            let badFleet: [String: Any] = ["on": false, "logPosition": 0, "fleet": "not-a-fleet"]
            for setting in [missingChange, badFleet] {
                let a = AutoUpdatesTestComputer(reads: [Samples.installed(setting)])
                let (model, _, _, _) = autoUpdatesSession([("a", a)])
                defer { model.stop(); Task { await a.releaseAll() } }
                try #require(await WatchTestSupport.eventually { await a.readCount > 0 })
                await WatchTestSupport.settle()
                #expect(model.showsAutoUpdates)
                #expect(model.autoUpdates.display == .init(on: nil, status: .unavailable, token: nil))
                #expect(!(await a.probes).contains(Self.method))
            }
        }
    }

    @Test func newerReadBeforeDispatchStopsTheWriteAndStaleTapsSendNothing() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(1, on: false)], writes: [.reply(Samples.reply(2, on: true))],
                                            gatesDispatch: true)
            let (model, clock, _, _) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let drawn = model.autoUpdates.display.token
            let write = try #require(model.autoUpdates.set(true, displayed: drawn))
            try #require(await WatchTestSupport.eventually { await a.isHoldingDispatch() })
            await a.setReads([Samples.read(3, on: true)])
            clock.tick()
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.on == true })
            await a.openDispatch()
            await write.value
            #expect(await a.sent.isEmpty, "the view changed before the frame was written")
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            #expect(model.autoUpdates.display.status == nil)
            #expect(model.autoUpdates.display.token?.setting.logPosition == 3)
            #expect(model.autoUpdates.set(false, displayed: drawn) == nil, "the tap drawn at position 1 is stale")
            await WatchTestSupport.settle()
            #expect(await a.attempts == 1)
            #expect(await a.sent.isEmpty)
        }
    }

    @Test func pairingOrForegroundChangeBeforeDispatchStopsTheWrite() async throws {
        try await withCatalogNetwork { @MainActor in
            for change in ["pairing", "foreground"] {
                let a = AutoUpdatesTestComputer(reads: [Samples.read(1, on: false)], writes: [.reply(Samples.reply(2, on: true))],
                                                gatesDispatch: true)
                let (model, _, _, _) = autoUpdatesSession([("a", a)])
                defer { model.stop(); Task { await a.releaseAll() } }
                try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
                let drawn = model.autoUpdates.display.token
                let write = try #require(model.autoUpdates.set(true, displayed: drawn))
                try #require(await WatchTestSupport.eventually { await a.isHoldingDispatch() })
                if change == "pairing" {
                    model.update(computers: [], computerNames: [:], fleet: [])
                    #expect(!model.showsAutoUpdates)
                } else {
                    model.setForeground(false)
                    model.setForeground(true)
                }
                await a.openDispatch()
                await write.value
                #expect(await a.sent.isEmpty, "\(change) change")
                #expect(model.autoUpdates.set(true, displayed: drawn) == nil)
            }
        }
    }

    @Test func endingTheVisitForgetsTheSettingAndIgnoresALateReply() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(1, on: false)], writes: [.hold])
            let (model, _, _, _) = autoUpdatesSession([("a", a)])
            defer { Task { await a.releaseAll() } }
            try #require(await WatchTestSupport.eventually { model.autoUpdates.display.token != nil })
            let write = try #require(model.autoUpdates.set(true, displayed: model.autoUpdates.display.token))
            try #require(await WatchTestSupport.eventually { await a.isHoldingWrite() })
            model.stop()
            await a.answerWrite(Samples.reply(2, on: true))
            await write.value
            #expect(model.autoUpdates.display == .init(on: nil, status: .unavailable, token: nil))
            #expect(await a.sent.count == 1)
        }
    }

    @Test func switchDrawnForOneTargetCannotSendAfterTheTargetIsReplaced() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(2, on: false, fleet: Samples.fleet)])
            let b = AutoUpdatesTestComputer(reads: [Samples.read(2, on: false, fleet: Samples.fleet)],
                                            writes: [.reply(Samples.reply(3, on: true, fleet: Samples.fleet))])
            let (model, _, reviews, installed) = autoUpdatesSession([("a", a), ("b", b)])
            defer { model.stop(); Task { await a.releaseAll(); await b.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a", "b"]))
            let page = CatalogListPage(model: model, onBack: {}, onSelection: { _ in })
            page.loadViewIfNeeded()
            #expect(model.autoUpdates.display.token?.target.computerKey == "a")
            let old = try #require(Self.autoUpdatesSwitch(in: page))
            #expect(old.isEnabled && !old.isOn)
            // An ordinary redraw with the same token keeps the same switch, and VoiceOver focus with it.
            #expect(Self.autoUpdatesSwitch(in: page) === old)

            // The same setting, now reachable only through another computer.
            let remaining = [CatalogInstalledStore.Computer(publicKey: "b", client: b)]
            reviews.setLiveBindings(accountID: "test", computers: remaining)
            model.update(computers: remaining, computerNames: [:], fleet: [])
            try #require(await Self.everyComputerChecked(installed, ["b"]))
            let token = try #require(model.autoUpdates.display.token)
            #expect(token.target.computerKey == "b")
            #expect(token.setting.on == false && token.setting.logPosition == 2 && token.setting.fleet == Samples.fleet)
            let current = try #require(Self.autoUpdatesSwitch(in: page))
            #expect(current !== old)

            old.setOn(true, animated: false)
            old.sendActions(for: .valueChanged)
            await WatchTestSupport.settle()
            #expect(!old.isOn, "the retained switch goes back to its drawn position")
            #expect(await a.attempts == 0)
            #expect(await b.attempts == 0)
            #expect(model.autoUpdates.display.token == token, "the refused press changed nothing")

            current.setOn(true, animated: false)
            current.sendActions(for: .valueChanged)
            try #require(await WatchTestSupport.eventually { await b.sent.count == 1 })
            Self.expectWrite((await b.sent).first, on: true, position: 2, fleet: Samples.fleet, key: "key-1")
            #expect(await a.attempts == 0)
        }
    }

    @Test(arguments: ["omitted setting", "malformed setting", "failed read", "write withdrawn", "watch notice"])
    func targetThatStopsReportingTheTappedRevisionBeforeDispatchGetsNoFrame(change: String) async throws {
        try await withCatalogNetwork { @MainActor in
            let watch = ScriptedWatch()
            let a = AutoUpdatesTestComputer(reads: [Samples.read(1, on: false)], writes: [.reply(Samples.reply(2, on: true))],
                                            gatesDispatch: true, watches: change == "watch notice" ? [watch] : [])
            let (model, clock, _, installed) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a"]))
            if change == "watch notice" { try #require(await WatchTestSupport.eventually { await a.watchCount == 1 }) }
            let write = try #require(model.autoUpdates.set(true, displayed: model.autoUpdates.display.token))
            try #require(await WatchTestSupport.eventually { await a.isHoldingDispatch() })
            let readsBefore = await a.readCount
            switch change {
            case "omitted setting", "malformed setting":
                let malformed: [String: Any] = ["on": true, "logPosition": 1]
                await a.setReads([Samples.installed(change == "omitted setting" ? nil : malformed)])
                clock.tick()
                try #require(await WatchTestSupport.eventually {
                    installed.snapshots["a"]?.answer != nil && installed.snapshots["a"]?.answer?.autoUpdates == nil
                })
            case "failed read":
                await a.setReads([.fail])
                clock.tick()
                try #require(await WatchTestSupport.eventually { installed.snapshots["a"]?.freshness == .stale })
            case "write withdrawn":
                await a.withdrawWrite()
                try #require(await WatchTestSupport.eventually {
                    !installed.autoUpdatesWritable.contains { $0.key.computerKey == "a" && $0.value }
                })
            default:
                watch.send(.notice(try #require(CatalogComputerSamples.watchNotices().first)))
                // The notice marks the answer as needing a read; the hinted read may follow at once.
                try #require(await WatchTestSupport.eventually {
                    let reads = await a.readCount
                    return installed.snapshots["a"]?.freshness != .current || reads > readsBefore
                })
            }
            await a.openDispatch()
            await write.value
            #expect(await a.sent.isEmpty, "\(change) before the frame was written")
            #expect(await a.attempts == 1)
            #expect(model.autoUpdates.display.status != .checking)
        }
    }

    @Test func confirmedSaveIsNotShownAgainAsPendingAfterAnOutageOrRebind() async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(0, on: false)], writes: [.reply(Samples.reply(1, on: true))])
            let (model, clock, _, installed) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a"]))
            await a.setReads([Samples.read(1, on: true)])
            let write = try #require(model.autoUpdates.set(true, displayed: model.autoUpdates.display.token))
            await write.value
            try #require(await WatchTestSupport.eventually {
                let shown = model.autoUpdates.display
                return shown.on == true && shown.status == nil
            })
            // The confirmed computer stops answering: no saved value and no pending check come back.
            await a.setReads([.fail])
            clock.tick()
            try #require(await WatchTestSupport.eventually { installed.snapshots["a"]?.freshness == .stale })
            #expect(model.autoUpdates.display == .init(on: nil, status: .unavailable, token: nil))
            model.setForeground(false)
            #expect(model.autoUpdates.display == .init(on: nil, status: .unavailable, token: nil))
            #expect(await a.sent.count == 1)
        }
    }

    @Test(arguments: ["failed read", "write withdrawn"])
    func switchDrawnBeforeAnEligibilityGapCannotSendWhenTheSameRevisionReturns(gap: String) async throws {
        try await withCatalogNetwork { @MainActor in
            let a = AutoUpdatesTestComputer(reads: [Samples.read(2, on: false, fleet: Samples.fleet)])
            let (model, clock, _, installed) = autoUpdatesSession([("a", a)])
            defer { model.stop(); Task { await a.releaseAll() } }
            try #require(await Self.everyComputerChecked(installed, ["a"]))
            let page = CatalogListPage(model: model, onBack: {}, onSelection: { _ in })
            page.loadViewIfNeeded()
            let old = try #require(Self.autoUpdatesSwitch(in: page))
            let drawn = try #require(model.autoUpdates.display.token)

            // An unchanged read keeps the token and the switch.
            let firstRead = installed.snapshots["a"]?.readStartedAt
            clock.tick()
            try #require(await WatchTestSupport.eventually { installed.snapshots["a"]?.readStartedAt != firstRead })
            #expect(model.autoUpdates.display.token == drawn)
            #expect(Self.autoUpdatesSwitch(in: page) === old)

            if gap == "failed read" {
                await a.setReads([.fail])
                clock.tick()
                try #require(await WatchTestSupport.eventually { installed.snapshots["a"]?.freshness == .stale })
                #expect(model.autoUpdates.display.token == nil)
                await a.setReads([Samples.read(2, on: false, fleet: Samples.fleet)])
                clock.tick()
            } else {
                await a.withdrawWrite()
                try #require(await WatchTestSupport.eventually {
                    !installed.autoUpdatesWritable.contains { $0.key.computerKey == "a" && $0.value }
                })
                #expect(model.autoUpdates.display.token == nil)
                await a.restoreWrite()
            }
            try #require(await WatchTestSupport.eventually {
                installed.snapshots["a"]?.freshness == .current
                    && installed.autoUpdatesWritable.contains { $0.key.computerKey == "a" && $0.value }
            })
            let returned = try #require(model.autoUpdates.display.token)
            #expect(returned.setting == drawn.setting && returned.target == drawn.target, "the identical revision is back")
            #expect(returned != drawn, "the gap retired every earlier token")
            let current = try #require(Self.autoUpdatesSwitch(in: page))
            #expect(current !== old)

            old.setOn(true, animated: false)
            old.sendActions(for: .valueChanged)
            #expect(model.autoUpdates.set(true, displayed: drawn) == nil)
            await WatchTestSupport.settle()
            #expect(!old.isOn)
            #expect(await a.attempts == 0)
            #expect(await a.sent.isEmpty)
            #expect(model.autoUpdates.display.token == returned)
        }
    }

    /// Waits until each named computer's read is recorded as current and its
    /// write lookup has answered, so the winner and the writer are settled.
    private static func everyComputerChecked(_ installed: CatalogInstalledStore, _ keys: [String]) async -> Bool {
        await WatchTestSupport.eventually {
            keys.allSatisfy { key in
                installed.snapshots[key]?.freshness == .current
                    && installed.autoUpdatesWritable.contains { $0.key.computerKey == key }
            }
        }
    }

    private static func autoUpdatesSwitch(in page: CatalogListPage) -> UISwitch? {
        func switches(_ view: UIView) -> [UISwitch] {
            ((view as? UISwitch).map { [$0] } ?? []) + view.subviews.flatMap { switches($0) }
        }
        return page.render(width: 350, category: .large).flatMap { switches($0.make()) }.first
    }

    private static func expectWrite(_ sent: AutoUpdatesTestComputer.Sent?, on: Bool, position: Int, fleet: String?, key: String) {
        #expect(sent?.method == method)
        var keys: Set<String> = ["on", "expect_log_position", "request_key"]
        if fleet != nil { keys.insert("expect_fleet") }
        #expect(Set(sent?.params.keys.map { $0 } ?? []) == keys)
        #expect(sent?.params["on"] as? Bool == on)
        #expect(sent?.params["expect_log_position"] as? Int == position)
        #expect(sent?.params["expect_fleet"] as? String == fleet)
        #expect(sent?.params["request_key"] as? String == key)
    }
}
