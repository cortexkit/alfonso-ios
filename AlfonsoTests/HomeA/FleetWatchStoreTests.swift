import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// One watch the store opened: the operation, the resume token it sent, and
/// the names of every field in its body.
private struct WatchOpen: Equatable, Sendable {
    let method: String
    let token: String?
    let keys: [String]
}

/// A computer whose agent directory serves the agent list, where its agents
/// run, and the directory's two watches: each open takes the next scripted
/// watch queued for its operation, and is refused when none is queued.
private actor DirectoryComputer: ManagementClient {
    private var names: [String: String]
    private var generation = 1
    private var queued: [String: [ScriptedWatch]] = [:]
    private var refusals: [String] = []
    private var identityReply: Data?
    private var locationReply: Result<Data, ManagementCallError>?
    /// The token each identity read sent, nil for a read of the whole list.
    private(set) var identityTokens: [String?] = []
    /// The agents each location read asked about.
    private(set) var locationReads: [[String]] = []
    /// Every opening of the directory's two watches, identity and location,
    /// in order.
    private(set) var watchOpens: [WatchOpen] = []

    var identityOpens: [WatchOpen] { watchOpens.filter { $0.method == FedOperation.agentFleetIdentityWatch.rawValue } }

    init(_ names: [String: String]) { self.names = names }

    func rename(_ agentID: String, to name: String) {
        names[agentID] = name
        generation += 1
    }

    func add(_ agentID: String) {
        names[agentID] = agentID.capitalized
        generation += 1
    }

    func queue(_ watch: ScriptedWatch, for operation: FedOperation) {
        queued[operation.rawValue, default: []].append(watch)
    }

    /// Refuses the next watch for the identity list with `reason`. The one for the locations opens beside it at any time, and would
    /// otherwise take the refusal now and then.
    func refuseNextIdentityWatch(with reason: String) { refusals.append(reason) }

    func serve(identity: Data? = nil, locations: Result<Data, ManagementCallError>) {
        if let identity { identityReply = identity }
        locationReply = locations
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let ids = names.keys.sorted()
        switch method {
        case FedOperation.agentFleetIdentity.rawValue:
            identityTokens.append(params["token"] as? String)
            if let identityReply { return identityReply }
            return FleetTestReplies.data([
                "incarnation": "fixture", "generation": generation, "token": "identity-\(generation)",
                "unchanged": false,
                "agents": ids.map { id -> [String: Any] in
                    ["agentId": id, "displayName": names[id] ?? id, "tag": "fixture", "role": "assistant", "labels": []]
                },
            ])
        case FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.data([
                "token": "core-1", "unchanged": false,
                "agents": ids.map { id -> [String: Any] in
                    ["agentId": id, "residence": ["harness": "opencode", "state": "active", "session": "ses_\(id)"]]
                },
            ])
        case FedOperation.agentWhereMany.rawValue:
            let asked = params["agentIds"] as? [String] ?? []
            locationReads.append(asked)
            if let locationReply { return try locationReply.get() }
            return FleetTestReplies.data(["agents": asked.map { id -> [String: Any] in
                ["agentId": id, "known": true, "status": names[id] == nil ? "held_elsewhere" : "held_here",
                 "epoch": 1, "stale": false, "readAtMs": 1]
            }])
        case FedOperation.agentAvatarRead.rawValue:
            return FleetTestReplies.data(["avatars": []])
        default:
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        if method == FedOperation.fleetStatusWatch.rawValue {
            return try takeQueued(method)
        }
        watchOpens.append(WatchOpen(method: method, token: params["token"] as? String, keys: params.keys.sorted()))
        if method == FedOperation.agentFleetIdentityWatch.rawValue, !refusals.isEmpty { throw ManagementWatchEnd(reason: refusals.removeFirst()) }
        return try takeQueued(method)
    }

    private func takeQueued(_ method: String) throws -> ScriptedWatch {
        guard var waiting = queued[method], !waiting.isEmpty else { throw ManagementWatchEnd(reason: "not_watch") }
        let watch = waiting.removeFirst()
        queued[method] = waiting
        return watch
    }
}

private func identityNotice(_ kind: String) -> ManagementWatchEvent {
    WatchTestSupport.notice(["kind": kind, "token": "fixture:9", "generation": 9, "logPosition": 0,
                             "agents": [], "removed": []])
}

private func locationNotice(_ kind: String) -> ManagementWatchEvent {
    WatchTestSupport.notice(["kind": kind, "cursor": ["incarnation": "fixture", "seq": 1], "where": []])
}

private struct HubFleetScript {
    private let identity: Data
    private let here: AgentLocation
    private let elsewhere: AgentLocation
    private let startupHere: AgentLocation
    private let startupElsewhere: AgentLocation
    let homeIDs: [String]
    let vmID = "agent_0000000000000042"

    init() throws {
        identity = try Self.servedSample("agent-identity-reads-v1/fleet-identity-hub.json", .agentFleetIdentity)
        let identities = try JSONDecoder().decode(AgentFleetIdentityReply.self, from: identity)
        homeIDs = try #require(identities.agents).map(\.agentId)
        let locations = try Self.servedSample("agent-sessions-v1/where-many-hub-mixed.json", .agentWhereMany)
        let rows = try JSONDecoder().decode(AgentLocationsReply.self, from: locations).agents
        here = try #require(rows.first { $0.status == AgentLocation.heldHere && !$0.stale })
        elsewhere = try #require(rows.first { $0.status == AgentLocation.heldElsewhere && !$0.stale })
        let startup = try Self.servedSample("agent-sessions-v1/where-many-hub-startup.json", .agentWhereMany, index: 1)
        let startupRows = try JSONDecoder().decode(AgentLocationsReply.self, from: startup).agents
        startupHere = try #require(startupRows.first { $0.status == AgentLocation.heldHere && $0.stale })
        startupElsewhere = try #require(startupRows.first { $0.status == AgentLocation.heldElsewhere && $0.stale })
    }

    private static func servedSample(_ path: String, _ method: FedOperation, index: Int = 0) throws -> Data {
        let url = TestFolders.fixtures.appendingPathComponent("\(path)")
        let records = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let record = try #require(records.dropFirst(index).first)
        let reply = try #require(record["reply"])
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method.rawValue)
    }

    func identities(version: Int) throws -> Data {
        var body = try #require(try JSONSerialization.jsonObject(with: identity) as? [String: Any])
        var agents = try #require(body["agents"] as? [[String: Any]])
        agents.append(["agentId": vmID, "displayName": "TRIALPROBE-B", "labels": [], "role": "assistant", "tag": "test"])
        agents[0]["displayName"] = "Home agent \(version)"
        body["agents"] = agents
        body["incarnation"] = "directory-\(version)"
        body["token"] = "directory-\(version):3"
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// `unclaimed` are agents that have never moved. A directory answers for each one it's asked about.
    func locations(heldHere: [String], heldElsewhere: [String] = [], unclaimed: [String] = [], stale: Bool = false) -> Data {
        func row(_ id: String, _ claim: AgentLocation) -> [String: Any] {
            var row: [String: Any] = ["agentId": id, "status": claim.status, "epoch": claim.epoch, "known": claim.known,
                                      "stale": claim.stale, "readAtMs": claim.readAtMs ?? 0]
            row["holder"] = claim.holder
            return row
        }
        let localRows = heldHere.map { row($0, stale ? startupHere : here) }
        let remoteRows = heldElsewhere.map { row($0, stale ? startupElsewhere : elsewhere) }
        let others = unclaimed.map {
            ["agentId": $0, "status": AgentLocation.unclaimed, "epoch": 0, "known": true, "stale": false, "readAtMs": 0] as [String: Any]
        }
        return FleetTestReplies.data(["agents": localRows + remoteRows + others])
    }
}

@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    await WatchTestSupport.eventually(condition)
}

@MainActor
struct FleetWatchStoreTests {
    private let identityWatch = FedOperation.agentFleetIdentityWatch.rawValue
    private let locationWatch = FedOperation.agentWhereWatch.rawValue

    @Test func aQuietReopenedWatchCantKeepStaleLocations() async throws {
        try await quietRestart(staleStatus: AgentLocation.heldHere)
        try await quietRestart(staleStatus: AgentLocation.heldElsewhere)
    }

    @Test func freshClaimsHeldElsewhereLeaveCoveredWatchesQuiet() async throws {
        let first = DirectoryComputer(["remote": "Remote agent"])
        let second = DirectoryComputer([:])
        let reply = try HubFleetScript().locations(heldHere: [], heldElsewhere: ["remote"])
        let firstWatch = ScriptedWatch()
        let secondWatch = ScriptedWatch()
        for (computer, watch) in [(first, firstWatch), (second, secondWatch)] {
            await computer.serve(locations: .success(reply))
            await computer.queue(watch, for: .agentWhereWatch)
        }
        let store = AgentFleetStore(clients: [first, second], noticeReadGap: .zero)
        _ = try await store.fetch()
        let firstReads = await first.locationReads.count
        let secondReads = await second.locationReads.count
        let watches = Task { await store.runWatches() }
        defer { watches.cancel() }
        firstWatch.send(locationNotice(AgentWhereNotice.resync))
        secondWatch.send(locationNotice(AgentWhereNotice.resync))
        try #require(await eventually {
            let firstCount = await first.locationReads.count
            let secondCount = await second.locationReads.count
            return firstCount == firstReads + 1 && secondCount == secondReads + 1
                && store.snapshot?.staleSources.isEmpty == true
        })

        for _ in 0..<2 {
            let snapshot = try await store.fetch()
            #expect(snapshot.holders.isEmpty)
            #expect(snapshot.rows.map(\.agentId) == ["remote"])
            #expect(snapshot.rows.first?.residenceIsKnown == false)
        }
        #expect(await first.locationReads.count == firstReads + 1)
        #expect(await second.locationReads.count == secondReads + 1)
        watches.cancel()
        await watches.value
    }

    private func quietRestart(staleStatus: String) async throws {
        let sample = try HubFleetScript()
        let home = DirectoryComputer(Dictionary(uniqueKeysWithValues: sample.homeIDs.map { ($0, $0) }))
        let vm = DirectoryComputer([sample.vmID: "TRIALPROBE-B"])
        let identity = try sample.identities(version: 1)
        let homeClaims = sample.locations(heldHere: sample.homeIDs)
        let vmClaims = sample.locations(heldHere: [sample.vmID], heldElsewhere: sample.homeIDs)
        let staleHere = staleStatus == AgentLocation.heldHere
        // A stale held_here retains a confirmed claim, but not a holder
        // inferred solely from the prefrontal before the directory had a claim.
        await home.serve(identity: identity, locations: .success(staleHere
            ? sample.locations(heldHere: [], unclaimed: sample.homeIDs) : homeClaims))
        await vm.serve(identity: identity, locations: .success(sample.locations(heldHere: [sample.vmID], unclaimed: sample.homeIDs)))
        let homeIdentity = ScriptedWatch()
        let vmIdentity = ScriptedWatch()
        let homeLocations = ScriptedWatch()
        let vmLocations = ScriptedWatch()
        for (computer, identity, locations) in [(home, homeIdentity, homeLocations), (vm, vmIdentity, vmLocations)] {
            await computer.queue(identity, for: .agentFleetIdentityWatch)
            await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
            await computer.queue(locations, for: .agentWhereWatch)
            await computer.queue(ScriptedWatch([locationNotice(AgentWhereNotice.resync)]), for: .agentWhereWatch)
        }
        let store = AgentFleetStore(clients: [home, vm], noticeReadGap: .zero)
        let expected = Dictionary(uniqueKeysWithValues: sample.homeIDs.map { ($0, 0) } + [(sample.vmID, 1)])
        #expect(try await store.fetch().holders == expected)
        let watches = Task { await store.runWatches() }
        defer { watches.cancel() }
        #expect(await eventually {
            let homeOpens = await home.watchOpens.count
            let vmOpens = await vm.watchOpens.count
            return homeOpens == 2 && vmOpens == 2
        })

        let restartedIdentity = try sample.identities(version: 2)
        let homeStale = sample.locations(heldHere: staleHere ? sample.homeIDs : [],
                                         heldElsewhere: staleHere ? [] : sample.homeIDs, stale: true)
        let vmStale = sample.locations(heldHere: [sample.vmID], heldElsewhere: sample.homeIDs, stale: true)
        await home.serve(identity: restartedIdentity, locations: .success(homeStale))
        await vm.serve(identity: restartedIdentity, locations: .success(vmStale))
        for watch in [homeIdentity, vmIdentity, homeLocations, vmLocations] {
            watch.send(WatchTestSupport.ended("completed"))
        }
        #expect(await eventually {
            let homeOpens = await home.watchOpens.count
            let vmOpens = await vm.watchOpens.count
            return homeOpens == 4 && vmOpens == 4 && store.snapshot?.holders == [sample.vmID: 1]
                && store.snapshot?.staleSources.isEmpty == true
        }, "the reopened watches did not settle with the home locations unknown")

        // Nobody sends a notice when the directory finishes replaying claims.
        // The next regular fleet poll must read past the stale answers.
        let homeReads = await home.locationReads.count
        let vmReads = await vm.locationReads.count
        await home.serve(locations: .success(homeClaims))
        await vm.serve(locations: .success(vmClaims))
        #expect(try await store.fetch().holders == expected, "the first poll left the home locations unknown after \(staleStatus)")

        // Once located, another routine poll leaves both watched computers alone.
        _ = try await store.fetch()
        #expect(await home.locationReads.count == homeReads + 1)
        #expect(await vm.locationReads.count == vmReads + 1)
        watches.cancel()
        await watches.value
    }

    @Test func claimsRecoverWhenBothDirectoryWatchesReopenWithoutNotices() async throws {
        let sample = try HubFleetScript()
        let home = DirectoryComputer(Dictionary(uniqueKeysWithValues: sample.homeIDs.map { ($0, $0) }))
        let vm = DirectoryComputer([sample.vmID: "TRIALPROBE-B"])
        let identity = try sample.identities(version: 1)
        let homeClaims = sample.locations(heldHere: sample.homeIDs)
        let vmClaims = sample.locations(heldHere: [sample.vmID], heldElsewhere: sample.homeIDs)
        await home.serve(identity: identity, locations: .success(homeClaims))
        await vm.serve(identity: identity, locations: .success(sample.locations(heldHere: [sample.vmID])))
        let homeIdentity = ScriptedWatch()
        let vmIdentity = ScriptedWatch()
        let homeLocations = ScriptedWatch()
        let vmLocations = ScriptedWatch()
        for (computer, identity, locations) in [(home, homeIdentity, homeLocations), (vm, vmIdentity, vmLocations)] {
            await computer.queue(identity, for: .agentFleetIdentityWatch)
            await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
            await computer.queue(locations, for: .agentWhereWatch)
        }
        let store = AgentFleetStore(clients: [home, vm], noticeReadGap: .milliseconds(100))
        let expected = Dictionary(uniqueKeysWithValues: sample.homeIDs.map { ($0, 0) } + [(sample.vmID, 1)])
        #expect(try await store.fetch().holders == expected)
        let watches = Task { await store.runWatches() }
        defer { watches.cancel() }
        #expect(await eventually {
            let homeOpens = await home.watchOpens.count
            let vmOpens = await vm.watchOpens.count
            return homeOpens == 2 && vmOpens == 2
        })

        // A last read during the restart omits home claims; the peer now
        // reports those claims as held elsewhere rather than leaving them out.
        await home.serve(locations: .success(sample.locations(heldHere: [])))
        await vm.serve(locations: .success(vmClaims))
        homeLocations.send(locationNotice("changes"))
        vmLocations.send(locationNotice("changes"))
        #expect(await eventually {
            store.snapshot?.holders == [sample.vmID: 1] && store.snapshot?.staleSources.isEmpty == true
        })

        let restartedIdentity = try sample.identities(version: 2)
        await home.serve(identity: restartedIdentity, locations: .success(homeClaims))
        await vm.serve(identity: restartedIdentity, locations: .success(vmClaims))
        homeIdentity.send(WatchTestSupport.ended("completed"))
        vmIdentity.send(WatchTestSupport.ended("completed"))
        #expect(await eventually {
            let homeOpens = await home.watchOpens.count
            let vmOpens = await vm.watchOpens.count
            return homeOpens == 3 && vmOpens == 3
        })

        #expect(await eventually {
            store.snapshot?.holders == expected && store.snapshot?.rows.first?.displayName == "Home agent 2"
        }, "both identity watches reopened, but no fresh identities or locations arrived without a notice or poll")
        watches.cancel()
        await watches.value
    }

    @Test func failedLocationReadsKeepTheLastConfirmedHolders() async throws {
        let home = DirectoryComputer(["a1": "Ada"])
        let vm = DirectoryComputer(["b1": "Bea"])
        let store = AgentFleetStore(clients: [home, vm])
        let expected = ["a1": 0, "b1": 1]
        #expect(try await store.fetch().holders == expected)

        for error in [ManagementCallError(message: "dial failed"),
                      ManagementCallError(message: "not exposed", isPermanent: true, code: "not_exposed"),
                      ManagementCallError(message: "directory restarting", code: "fed_target_unavailable")] {
            await home.serve(locations: .failure(error))
            let snapshot = try await store.fetch()
            #expect(snapshot.staleSources == [.location])
            #expect(snapshot.holders == expected)
        }
    }

    /// A notice is a hint: it starts a read of the list at once, and the read,
    /// not the notice, changes what the list shows.
    @Test func anIdentityNoticeReadsTheListAtOnce() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.map(\.token) == ["identity-1"] },
                "the watch didn't resume from the last read's token")
        await computer.rename("a1", to: "Ada Lovelace")
        watch.send(identityNotice(AgentFleetIdentityNotice.changes))
        #expect(await eventually { store.snapshot?.rows.map(\.displayName) == ["Ada Lovelace"] })
        #expect(await computer.identityTokens == [nil, "identity-1"])
        task.cancel()
        await task.value
    }

    @Test func aResyncReadsTheWholeList() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 1 })
        watch.send(identityNotice(AgentFleetIdentityNotice.resync))
        #expect(await eventually { await computer.identityTokens == [nil, nil] },
                "a resync read only the changes since the held token")
        task.cancel()
        await task.value
    }

    /// The resume point is the token of the last read the list applied, never
    /// a notice's, so a reopened watch can't start past what the list shows.
    @Test func aReopenedWatchResumesFromTheLastAppliedRead() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        let first = ScriptedWatch()
        await computer.queue(first, for: .agentFleetIdentityWatch)
        await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 1 })
        await computer.rename("a1", to: "Ada Lovelace")
        first.send(identityNotice(AgentFleetIdentityNotice.changes))
        #expect(await eventually { store.snapshot?.rows.map(\.displayName) == ["Ada Lovelace"] })
        first.send(WatchTestSupport.ended("lagged"))
        #expect(await eventually { await computer.identityOpens.map(\.token) == ["identity-1", "identity-2"] })
        task.cancel()
        await task.value
    }

    /// A watch that couldn't open for want of a session opens once the
    /// computer answers a read again, without waiting for a section change.
    @Test func aWatchWithoutASessionOpensWhenTheComputerAnswersAgain() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        await computer.refuseNextIdentityWatch(with: ManagementWatchEnd.sessionLost)
        await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 1 })
        await WatchTestSupport.settle()
        #expect(await computer.identityOpens.count == 1)
        // As in the app, where the list is read again and again without a watch: on a slow machine the first answer can
        // come before the watch has begun to wait for one.
        #expect(await eventually {
            _ = try? await store.fetch()
            return await computer.identityOpens.count == 2
        }, "the computer answered a read and the watch stayed closed")
        task.cancel()
        await task.value
    }

    /// A newer run of the watches can start while an older one is still
    /// ending, as when the home screen is rebuilt. The older run's ending
    /// leaves the newer run's loops in place, so a read the computer answers
    /// still reopens the newer run's watch.
    @Test func anEndingRunLeavesANewerRunsWatchesAlone() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        _ = try await store.fetch()
        let older = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 1 })
        // The newer run's first open finds no session, so it waits for the
        // computer to answer a read.
        await computer.refuseNextIdentityWatch(with: ManagementWatchEnd.sessionLost)
        await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
        let newer = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 2 })
        older.cancel()
        await older.value
        // Read again and again, as in the app: on a slow machine the first answer can come before the newer run waits for one.
        #expect(await eventually {
            _ = try? await store.fetch()
            return await computer.identityOpens.count == 3
        }, "the older run's ending dropped the newer run's watch")
        newer.cancel()
        await newer.value
    }

    /// A `resync` that arrives while a paced read waits still gets the whole
    /// identity list: the read that covers it sends no token, even though a
    /// `changes` notice arrived after it.
    @Test func aPacedReadThatCoversAResyncAsksForTheWholeIdentityList() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .milliseconds(200))
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 1 })
        watch.send(identityNotice(AgentFleetIdentityNotice.changes))
        #expect(await eventually { await computer.identityTokens.count == 2 })

        watch.send(identityNotice(AgentFleetIdentityNotice.resync))
        watch.send(identityNotice(AgentFleetIdentityNotice.changes))
        #expect(await eventually { await computer.identityTokens.count == 3 }, "the paced read never came")
        #expect(await computer.identityTokens.last == .some(nil), "the read covering a resync sent a token")
        task.cancel()
        await task.value
    }

    @Test func aNoticeOfAnUnknownKindClosesTheWatchWithoutARead() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        let watch = ScriptedWatch()
        await computer.queue(watch, for: .agentFleetIdentityWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.identityOpens.count == 1 })
        watch.send(WatchTestSupport.notice(["kind": "snapshot", "token": "fixture:9"]))
        #expect(await eventually { watch.cancelCalled })
        await WatchTestSupport.settle()
        #expect(await computer.identityTokens == [nil])
        task.cancel()
        await task.value
    }

    /// The only computer is asked, too: an agent can have moved to one that this phone isn't paired with.
    @Test func theOnlyComputersPlacesAreWatched() async throws {
        let computer = DirectoryComputer(["a1": "Ada"])
        await computer.queue(ScriptedWatch(), for: .agentFleetIdentityWatch)
        let places = ScriptedWatch()
        await computer.queue(places, for: .agentWhereWatch)
        let store = AgentFleetStore(clients: [computer], noticeReadGap: .zero)
        #expect(try await store.fetch().holders == ["a1": 0])
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.contains { $0.method == locationWatch } })
        await computer.serve(locations: .success(FleetTestReplies.data(["agents": [[
            "agentId": "a1", "known": true, "status": "held_elsewhere", "epoch": 2, "stale": false, "readAtMs": 2,
        ]]])))
        places.send(locationNotice("changes"))
        #expect(await eventually { store.snapshot?.holders.isEmpty == true })
        task.cancel()
        await task.value
    }

    /// While a computer's location watch is open, its notices read where the
    /// agents run, and the poll no longer does. A computer without the watch
    /// keeps being polled.
    @Test func anOpenLocationWatchTakesOverThePollsLocationReads() async throws {
        let first = DirectoryComputer(["a1": "Ada"])
        let second = DirectoryComputer(["b1": "Bea"])
        let watch = ScriptedWatch()
        await first.queue(watch, for: .agentWhereWatch)
        let store = AgentFleetStore(clients: [first, second], noticeReadGap: .zero)
        _ = try await store.fetch()
        // Each computer is asked again once the other's agents arrive, so the
        // reads have settled when both last asked about every agent.
        let everyone: Set<String> = ["a1", "b1"]
        #expect(await eventually {
            let firstAsked = await first.locationReads.last.map(Set.init)
            let secondAsked = await second.locationReads.last.map(Set.init)
            return firstAsked == everyone && secondAsked == everyone
        })
        await WatchTestSupport.settle()
        let firstBefore = await first.locationReads.count

        let task = Task { await store.runWatches() }
        #expect(await eventually { await first.watchOpens.contains { $0.method == locationWatch } })
        #expect(await first.watchOpens.first { $0.method == locationWatch }?.keys == [],
                "the location watch was opened with a cursor or agent list")
        watch.send(locationNotice(AgentWhereNotice.resync))
        #expect(await eventually { await first.locationReads.count == firstBefore + 1 })

        let secondBefore = await second.locationReads.count
        _ = try await store.fetch()
        #expect(await eventually { await second.locationReads.count == secondBefore + 1 })
        await WatchTestSupport.settle()
        #expect(await first.locationReads.count == firstBefore + 1,
                "the poll read locations from a computer whose watch is open")

        watch.send(locationNotice("changes"))
        #expect(await eventually { await first.locationReads.count == firstBefore + 2 })
        task.cancel()
        await task.value
    }

    /// The watch reports the steps of a move, but not how long it has waited.
    @Test func anOpenMoveIsReadWithEachPollBesideAnOpenWatch() async throws {
        let first = DirectoryComputer(["a1": "Ada"])
        let second = DirectoryComputer(["b1": "Bea"])
        func serve(_ moving: [String: Any]?) async {
            var ada: [String: Any] = ["agentId": "a1", "known": true, "status": "held_here", "epoch": 1, "stale": false]
            ada["moving"] = moving
            let bea: [String: Any] = ["agentId": "b1", "known": true, "status": "held_elsewhere", "epoch": 1, "stale": false]
            await first.serve(locations: .success(FleetTestReplies.data(["agents": [ada, bea]])))
        }
        func open(_ waited: Int) -> [String: Any] {
            ["side": "source", "status": "waiting_for_target", "peerName": "Test VM", "waitingMs": waited]
        }
        func ada(in store: AgentFleetStore) -> AgentComputerMove? { store.snapshot?.rows.first { $0.agentId == "a1" }?.computerMove }
        await serve(nil)
        let watch = ScriptedWatch()
        await first.queue(watch, for: .agentWhereWatch)
        let store = AgentFleetStore(clients: [first, second], noticeReadGap: .zero)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await first.watchOpens.contains { $0.method == locationWatch } })
        watch.send(locationNotice(AgentWhereNotice.resync))
        await WatchTestSupport.settle()
        #expect(ada(in: store) == nil)

        await serve(open(1_000))
        watch.send(locationNotice("changes"))
        #expect(await eventually { ada(in: store) == AgentComputerMove(computer: "Test VM", waits: false) })
        await serve(open(25_000))
        _ = try await store.fetch()
        #expect(await eventually { ada(in: store) == AgentComputerMove(computer: "Test VM", waits: true) })

        await serve(nil)
        watch.send(locationNotice("changes"))
        #expect(await eventually { ada(in: store) == nil })
        await WatchTestSupport.settle()
        let reads = await first.locationReads.count
        _ = try await store.fetch()
        await WatchTestSupport.settle()
        #expect(await first.locationReads.count == reads, "the poll went on asking after the move had ended")
        task.cancel()
        await task.value
    }

    @Test func anUnknownLocationNoticeWithMalformedEntriesStartsOneRead() async throws {
        let body: [String: Any] = [
            "kind": "future-kind", "cursor": ["incarnation": "fixture", "seq": 7],
            "where": [["version": "not a number"]],
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        let decoded = try? JSONDecoder().decode(AgentWhereNotice.self, from: data)
        #expect(decoded?.kind == "future-kind")
        #expect(decoded?.cursor == AgentWhereCursor(incarnation: "fixture", seq: 7))

        let first = DirectoryComputer(["a1": "Ada"])
        let second = DirectoryComputer(["b1": "Bea"])
        let watch = ScriptedWatch()
        await first.queue(watch, for: .agentWhereWatch)
        let store = AgentFleetStore(clients: [first, second], noticeReadGap: .zero)
        _ = try await store.fetch()
        let everyone: Set<String> = ["a1", "b1"]
        #expect(await eventually {
            let firstAsked = await first.locationReads.last.map(Set.init)
            let secondAsked = await second.locationReads.last.map(Set.init)
            return firstAsked == everyone && secondAsked == everyone
        })
        await WatchTestSupport.settle()
        let before = await first.locationReads.count
        let task = Task { await store.runWatches() }
        #expect(await eventually { await first.watchOpens.contains { $0.method == locationWatch } })
        watch.send(.notice(data))
        #expect(await eventually { await first.locationReads.count == before + 1 })
        await WatchTestSupport.settle()
        #expect(await first.locationReads.count == before + 1)
        #expect(!watch.cancelCalled)
        task.cancel()
        await task.value
    }

    /// Location notices on one computer also start reads at least the gap
    /// apart, here one second: a notice a moment after a read waits for the
    /// gap, then one read covers it.
    @Test func locationNoticesSoonerThanTheGapShareOneRead() async throws {
        let first = DirectoryComputer(["a1": "Ada"])
        let second = DirectoryComputer(["b1": "Bea"])
        let watch = ScriptedWatch()
        await first.queue(watch, for: .agentWhereWatch)
        let store = AgentFleetStore(clients: [first, second], noticeReadGap: .seconds(1))
        _ = try await store.fetch()
        let everyone: Set<String> = ["a1", "b1"]
        #expect(await eventually {
            let firstAsked = await first.locationReads.last.map(Set.init)
            let secondAsked = await second.locationReads.last.map(Set.init)
            return firstAsked == everyone && secondAsked == everyone
        })
        await WatchTestSupport.settle()
        let before = await first.locationReads.count
        let task = Task { await store.runWatches() }
        #expect(await eventually { await first.watchOpens.contains { $0.method == locationWatch } })
        watch.send(locationNotice(AgentWhereNotice.resync))
        #expect(await eventually { await first.locationReads.count == before + 1 }, "the first notice didn't read at once")

        watch.send(locationNotice("changes"))
        watch.send(locationNotice("changes"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await first.locationReads.count == before + 1, "a notice a moment after a read wasn't paced")
        #expect(await eventually { await first.locationReads.count == before + 2 }, "the paced read never came")
        task.cancel()
        await task.value
    }

    /// The location watch only hints at changes, so an agent the store learns
    /// about later is still read from a watched computer.
    @Test func aNewAgentIsStillLocatedOnAWatchedComputer() async throws {
        let first = DirectoryComputer(["a1": "Ada"])
        let second = DirectoryComputer(["b1": "Bea"])
        let watch = ScriptedWatch()
        await first.queue(watch, for: .agentWhereWatch)
        let store = AgentFleetStore(clients: [first, second], noticeReadGap: .zero)
        _ = try await store.fetch()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await first.watchOpens.contains { $0.method == locationWatch } })
        watch.send(locationNotice(AgentWhereNotice.resync))
        #expect(await eventually { await first.locationReads.count == 2 })

        await second.add("b2")
        _ = try await store.fetch()
        #expect(await eventually { await first.locationReads.last?.contains("b2") == true },
                "a watched computer was never asked about an agent learned later")
        task.cancel()
        await task.value
    }
}
