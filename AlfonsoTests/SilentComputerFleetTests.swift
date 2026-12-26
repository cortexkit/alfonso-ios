import Foundation
import Testing
@testable import Alfonso

@MainActor struct FleetIndependentLocationTests {
    @Test func routineFleetPollingReturnsWhenEveryReadStaysSilent() async throws {
        let computer = ReadTestComputer("home")
        let clock = ReadTestClock()
        let fleet = AgentFleetStore(clients: [computer], now: clock.now, readSilenceSleep: clock.sleep)
        _ = try await fleet.fetch()
        let operation = FedOperation.agentFleetIdentity.rawValue
        await computer.hold([operation])
        var returned = false
        let polling = Task { _ = try? await fleet.fetch(); returned = true }
        defer { polling.cancel() }
        try await readTestProgress { await computer.count(operation) == 2 }
        try await readTestProgress { await clock.sleeper.waiting }
        clock.advance(21)
        await clock.sleeper.release()
        let bounded = await WatchTestSupport.eventually { returned }
        #expect(bounded, "an unanswered routine pass must release the owner without a peer reply")
        if !bounded { polling.cancel() }
        await polling.value
        await computer.hold([])
        _ = try await fleet.fetch()
        #expect(await computer.count(operation) == 3)
    }

    @Test func routineLocationPollingReplacesAnUnansweredOlderCall() async throws {
        let a = ReadTestComputer("a")
        let b = ReadTestComputer("b")
        let clock = ReadTestClock()
        let fleet = AgentFleetStore(clients: [a, b], now: clock.now, readSleep: { duration in
            try await Task.sleep(for: duration == ComputerReadPolicy.replyGrace ? .milliseconds(50) : duration)
        })
        _ = try await fleet.fetch()
        let operation = FedOperation.agentWhereMany.rawValue
        let before = await b.count(operation)
        await b.hold([operation])
        _ = try await fleet.fetch()
        #expect(await b.count(operation) == before + 1)

        clock.advance(21)
        await b.hold([])
        _ = try await fleet.fetch()
        #expect(await b.count(operation) == before + 2, "where_many never reached the stuck-read replacement policy")
        await b.cancelAll()
    }

    @Test func locationsStartBeforeSilentComputersListFinishes() async throws {
        let fast = ReadTestComputer("fast")
        let silent = ReadTestComputer("silent", held: [FedOperation.agentFleetIdentity.rawValue,
                                                               FedOperation.fleetStatus.rawValue])
        let clock = ReadTestClock()
        let fleet = AgentFleetStore(clients: [fast, silent], now: clock.now, readSleep: clock.sleep)
        var returned = false
        let poll = Task { _ = try? await fleet.fetch(); returned = true }
        defer { poll.cancel(); Task { await silent.cancelAll(); await clock.sleeper.release() } }
        try await readTestProgress { await silent.count(FedOperation.agentWhereMany.rawValue) > 0 }
        #expect(!returned)
        try await readTestProgress { fleet.snapshot?.holders["fast"] == 0 }
        try await readTestProgress { await clock.sleeper.waiting }
        await clock.sleeper.release()
        try await readTestProgress { returned }
        #expect(fleet.snapshot?.rows.map(\.agentId) == ["fast"])
    }
}

@MainActor struct FleetIndependentAvatarTests {
    @Test func silentAvatarNeverBlocksFleetOrAnotherComputersCreature() async throws {
        let silent = ReadTestComputer("silent", held: [FedOperation.agentAvatarRead.rawValue])
        let fast = ReadTestComputer("fast")
        let clock = ReadTestClock()
        let loader = AgentFleetAvatarLoader(clients: [silent, fast], now: clock.now, readSleep: clock.sleep)
        var returned = false
        let poll = Task { _ = try? await loader.fetch(); returned = true }
        defer { poll.cancel(); Task { await silent.cancelAll(); await clock.sleeper.release() } }
        try await readTestProgress { returned }
        #expect(Set(loader.rows.map(\.id)) == ["silent", "fast"])
        try await readTestProgress { loader.rows.first { $0.id == "fast" }?.resolvedAvatar != nil }
        #expect(loader.rows.first { $0.id == "silent" }?.resolvedAvatar == nil)
        #expect(await silent.count(FedOperation.agentAvatarRead.rawValue) == 1)
        await silent.release(FedOperation.agentAvatarRead.rawValue)
        try await readTestProgress { loader.rows.first { $0.id == "silent" }?.resolvedAvatar != nil }
    }
}

@MainActor func readTestCacheSnapshot() async throws -> AgentFleetSnapshot {
    let a = try await AgentFleetStore(client: ReadTestComputer("a")).fetch().rows[0]
    let b = try await AgentFleetStore(client: ReadTestComputer("b")).fetch().rows[0]
    // Identity and residence intentionally come from different computers.
    return AgentFleetSnapshot(rows: [a, b], staleSources: [], holders: ["a": 1, "b": 0],
                              identitySources: ["a": 0, "b": 1])
}

@MainActor struct FleetCacheRoundTripTests {
    @Test func fleetCacheRoundTripsStaticKeysAndWritesOnlyChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = AgentFleetDiskCache(file: directory.appendingPathComponent("fleet.json"))
        let snapshot = try await readTestCacheSnapshot()
        disk.save(snapshot, computerKeys: ["key-a", "key-b"])
        let restored = try #require(disk.load(computerKeys: ["key-b", "key-a"]))
        #expect(restored.rows == snapshot.rows)
        #expect(restored.holders == ["a": 0, "b": 1])
        #expect(restored.identitySources == ["a": 1, "b": 0])
        #expect(restored.staleSources.isSuperset(of: [.identity, .residence]))
        let stamp = Date(timeIntervalSince1970: 1_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: disk.file.path)
        disk.save(snapshot, computerKeys: ["key-a", "key-b"])
        let attributes = try FileManager.default.attributesOfItem(atPath: disk.file.path)
        #expect(attributes[.modificationDate] as? Date == stamp)
        disk.save(AgentFleetSnapshot(rows: [], staleSources: []), computerKeys: ["key-a", "key-b"])
        #expect(disk.load(computerKeys: ["key-a", "key-b"])?.rows.isEmpty == true)
    }
}

@MainActor struct FleetCachePairingTests {
    @Test func fleetCacheDropsUnpairedHolderAndIdentitySource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = AgentFleetDiskCache(file: directory.appendingPathComponent("fleet.json"))
        let snapshot = try await readTestCacheSnapshot()
        disk.save(snapshot, computerKeys: ["key-a", "key-b"])
        #expect(disk.load(computerKeys: ["key-a"])?.rows.isEmpty == true)
        #expect(disk.load(computerKeys: ["key-b"])?.rows.isEmpty == true)
        #expect(disk.load(computerKeys: [])?.rows.isEmpty == true)
    }
}

@MainActor struct FleetCacheCorruptionTests {
    @Test func unparseableFleetCacheIsDeleted() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not JSON".utf8).write(to: file)
        let disk = AgentFleetDiskCache(file: file)
        #expect(disk.load(computerKeys: ["a"]) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

@MainActor struct FleetCacheHomeTests {
    @Test func coordinatorDrawsCachedFleetBeforeItsFirstPollAnswers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = AgentFleetDiskCache(file: directory.appendingPathComponent("fleet.json"))
        let client = ReadTestComputer("cached")
        let snapshot = try await AgentFleetStore(client: client).fetch()
        disk.save(snapshot, computerKeys: ["public-key-cached"])
        await client.hold(["*"])
        let coordinator = HomeShellLiveCoordinator(client: client, fleetCache: disk)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        #expect(controller.focusedAgentID == "cached")
        #expect(coordinator.fleetStaleSources.isSuperset(of: [.identity, .residence]))
        let poll = Task { await coordinator.pollOnce() }
        defer { poll.cancel(); coordinator.stopPolling(); Task { await client.cancelAll() } }
        try await readTestProgress { await client.count(FedOperation.agentFleetIdentity.rawValue) == 2 }
        #expect(controller.focusedAgentID == "cached")
        await client.hold([])
        await client.releaseAll()
        _ = await poll.value
        #expect(coordinator.fleetStaleSources.isEmpty)
    }
}

@MainActor struct FleetCacheGenomeTests {
    @Test func restoredFleetDrawsItsCreatureFromTheGenomeDiskStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = AgentFleetDiskCache(file: directory.appendingPathComponent("fleet.json"))
        let genomes = AvatarGenomeDiskStore(directory: directory.appendingPathComponent("genomes"))
        let client = ReadTestComputer("cached")
        let snapshot = try await AgentFleetStore(client: client).fetch()
        disk.save(snapshot, computerKeys: ["public-key-cached"])
        genomes.save(.init(genome: "0a1b", type: "creature.classic", version: 2), fingerprint: client.fingerprint)
        await client.hold(["*"])
        let loader = AgentFleetAvatarLoader(clients: [client], genomeStore: genomes, fleetCache: disk)
        let rows = try #require(loader.restore())
        #expect(rows.map(\.id) == ["cached"])
        #expect(rows.first?.resolvedAvatar?.genome == "0a1b")
        #expect(await client.count(FedOperation.agentFleetIdentity.rawValue) == 1)
        #expect(await client.count(FedOperation.agentAvatarRead.rawValue) == 0)
    }
}

@MainActor struct SingleComputerJoinPreservationTests {
    @Test func oneComputerKeepsLastCompleteJoinWhenOnlyOneHalfAnswers() async throws {
        let client = ReadTestComputer("old")
        let store = AgentFleetStore(client: client)
        let first = try await store.fetch()
        await client.rename("new")
        await client.fail([FedOperation.fleetStatus.rawValue])
        let snapshot = try await store.fetch()
        #expect(snapshot.rows == first.rows)
        #expect(snapshot.staleSources == [.residence])
        #expect(snapshot.unreachable.isEmpty)
    }
}

@MainActor struct FleetCacheConversationTests {
    @Test func liveSessionReplacesAChatBuiltFromACachedResidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = AgentFleetDiskCache(file: directory.appendingPathComponent("fleet.json"))
        let client = ReadTestComputer("cached")
        let snapshot = try await AgentFleetStore(client: client).fetch()
        disk.save(snapshot, computerKeys: ["public-key-cached"])
        let coordinator = HomeShellLiveCoordinator(client: client, fleetCache: disk)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        let old = coordinator.chatController(for: "cached")
        await client.changeSession("session-new-\(UUID().uuidString)")
        _ = await coordinator.pollOnce()
        let current = coordinator.chatController(for: "cached")
        #expect(old !== current, "the live row retained the cached conversation controller")
        coordinator.stopPolling()
    }
}
