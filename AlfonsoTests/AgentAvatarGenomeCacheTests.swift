import Foundation
import Testing
@testable import Alfonso

struct AgentAvatarGenomeCacheTests {
    @Test func knownFingerprintFetchCountIsZeroAndUnknownFingerprintFetchCountIsOne() throws {
        let held = try fleetAgent(id: "agent-held", fingerprint: "fingerprint-held")
        let unknown = try fleetAgent(id: "agent-unknown", fingerprint: "fingerprint-unknown")
        var cache = AgentAvatarGenomeCache()
        cache.store(
            AgentAvatarReadReply(avatars: [AgentAvatarReadRow(
                agentId: held.agentId,
                genome: "held-genome",
                type: "creature.classic",
                version: 2,
            )]),
            for: [held])

        let warmFetches = try cache.readRequestsForMissingAvatars(in: [held])
        let mixedFetches = try cache.readRequestsForMissingAvatars(in: [held, unknown])

        #expect(warmFetches.count == 0)
        #expect(mixedFetches.count == 1)
        #expect(try #require(mixedFetches.first).agentIds == [unknown.agentId])
    }

    @Test func sameFingerprintAcrossAgentIDsHitsGenomeCacheWithoutAFetch() throws {
        let owner = try fleetAgent(id: "agent-owner", fingerprint: "fingerprint-shared")
        let peer = try fleetAgent(id: "agent-peer", fingerprint: "fingerprint-shared")
        var cache = AgentAvatarGenomeCache()
        cache.store(
            AgentAvatarReadReply(avatars: [AgentAvatarReadRow(
                agentId: owner.agentId,
                genome: "shared-genome",
                type: "creature.classic",
                version: 2,
            )]),
            for: [owner])

        #expect(cache.resolvedAvatar(for: peer)?.genome == "shared-genome")
        #expect(try cache.readRequestsForMissingAvatars(in: [peer]).count == 0)
    }

    @Test func sameAgentWithRerolledFingerprintMissesGenomeCache() throws {
        let before = try fleetAgent(id: "agent-rerolled", fingerprint: "fingerprint-before")
        let after = try fleetAgent(id: before.agentId, fingerprint: "fingerprint-after")
        var cache = AgentAvatarGenomeCache()
        cache.store(
            AgentAvatarReadReply(avatars: [AgentAvatarReadRow(
                agentId: before.agentId,
                genome: "before-genome",
                type: "creature.classic",
                version: 2,
            )]),
            for: [before])

        #expect(cache.resolvedAvatar(for: before)?.genome == "before-genome")
        #expect(cache.resolvedAvatar(for: after) == nil)
        let fetches = try cache.readRequestsForMissingAvatars(in: [after])
        #expect(fetches.count == 1)
        #expect(try #require(fetches.first).agentIds == [after.agentId])
    }

    /// Four agents per read, so a reply of wild genomes stays small enough not
    /// to hold an ask behind it on a slow link.
    @Test func missingAvatarReadsAreFetchedFourAtATime() throws {
        let agents = try (0..<9).map { index in
            try fleetAgent(id: "agent-\(index)", fingerprint: "fingerprint-\(index)")
        }

        let requests = try AgentAvatarGenomeCache().readRequestsForMissingAvatars(in: agents)

        #expect(requests.map { $0.agentIds.count } == [4, 4, 1])
    }

    @Test func avatarReadOperationIsNamedWithoutMakingALiveCall() {
        #expect(AgentAvatarReadRequest.operation == FedOperation.agentAvatarRead.rawValue)
    }

    private func fleetAgent(id: String, fingerprint: String) throws -> AgentFleetRow {
        let data = Data("""
        {
          "agentId": "\(id)",
          "avatar": {
            "fingerprint": "\(fingerprint)",
            "type": "creature.classic",
            "version": 2
          }
        }
        """.utf8)
        return try JSONDecoder().decode(AgentFleetRow.self, from: data)
    }

}

struct AgentFleetAvatarLoaderTests {
    @Test func aRerollBetweenIdentityAndAvatarReadsDoesNotPoisonTheCache() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/agent-identity-reads-v1/avatar-read.json")
        let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [[String: Any]])
        let record = try #require(records.first)
        let reply = try #require(record["reply"])
        let body = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: reply), method: FedOperation.agentAvatarRead.rawValue)
        let sample = try #require(JSONDecoder().decode(AgentAvatarReadReply.self, from: body).avatars.first)
        let previous = String(repeating: "1", count: 32)
        let stale = String(repeating: "2", count: 32)
        // This is the fingerprint the pinned fleet-identity sample gives the
        // first returned avatar. The two older rows model prior re-rolls.
        let current = "b4c04a5d931e65a48e022b8943678d55"
        let initialFleet = fleetReply([(sample.agentId, previous)])
        let staleFleet = fleetReply([(sample.agentId, stale)])
        let currentFleet = fleetReply([(sample.agentId, current)])
        let client = FleetAvatarScriptClient(fleetReplies: [initialFleet, staleFleet, staleFleet, currentFleet], avatarSteps: [
            .reply([AgentAvatarReadRow(agentId: sample.agentId, genome: "00ff", type: sample.type, version: sample.version)]),
            .body(body), .body(body),
        ])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AvatarGenomeDiskStore(directory: directory)
        let peer = FleetAvatarScriptClient(fleetReplies: [fleetReply([])])
        let loader = AgentFleetAvatarLoader(clients: [client, peer], genomeStore: store)

        @MainActor func readAvatar() async throws -> AgentFleetAvatarRow {
            _ = try await loader.fetch()
            await loader.waitForAvatars()
            return try #require(loader.rows.first { $0.id == sample.agentId })
        }

        let initial = try await readAvatar()
        #expect(initial.resolvedAvatar?.genome == "00ff")
        let mismatched = try await readAvatar()
        #expect(mismatched.agent.avatar?.fingerprint == stale)
        #expect(mismatched.resolvedAvatar == nil)
        #expect(mismatched.displayAvatar == initial.resolvedAvatar)
        #expect(store.load(fingerprint: stale) == nil)
        #expect(store.load(fingerprint: current)?.genome == sample.genome)
        let afterMismatch = await client.identityTokens
        #expect(afterMismatch.count == 2, "the mismatch shouldn't start an immediate identity read")

        let stillStale = try await readAvatar()
        #expect(stillStale.resolvedAvatar == nil)
        #expect(stillStale.displayAvatar == initial.resolvedAvatar)
        let corrected = try await readAvatar()
        #expect(corrected.resolvedAvatar?.fingerprint == current)
        #expect(corrected.resolvedAvatar?.genome == sample.genome)
        #expect(corrected.displayAvatar == corrected.resolvedAvatar)
        #expect(await client.avatarCallCount() == 3, "the corrected row should use the held genome")
        let requests = await client.identityTokens
        #expect(requests.map { $0 == nil } == [true, false, true, false],
                "only the next identity read should discard its token")
        let peerRequests = await peer.identityTokens
        #expect(peerRequests.map { $0 == nil } == [true, false, false, false],
                "the mismatch must not discard another computer's token")
    }

    @Test func unknownFingerprintBatchCallCountIsCeilingOfNOverFour() async throws {
        for (count, expectedCalls) in [(1, 1), (4, 1), (5, 2), (64, 16), (65, 17)] {
            let fleet = fleetReply((0..<count).map { ("agent-\($0)", "fingerprint-\($0)") })
            let client = FleetAvatarScriptClient(fleetReplies: [fleet])
            let loader = AgentFleetAvatarLoader(client: client)

            let rows = try await loader.fetch()

            #expect(rows.count == count)
            #expect(await client.avatarCallCount() == expectedCalls)
            #expect(rows.allSatisfy { $0.resolvedAvatar != nil })
        }
    }

    @Test func secondFetchWithHeldFingerprintsIssuesZeroAvatarBatchCalls() async throws {
        let fleet = fleetReply([
            ("agent-one", "fingerprint-one"),
            ("agent-two", "fingerprint-two"),
        ])
        let client = FleetAvatarScriptClient(fleetReplies: [fleet, fleet])
        let loader = AgentFleetAvatarLoader(client: client)

        _ = try await loader.fetch()
        #expect(await client.avatarCallCount() == 1)
        let secondRows = try await loader.fetch()

        #expect(secondRows.allSatisfy { $0.resolvedAvatar != nil })
        #expect(await client.avatarCallCount() == 1)
    }

    @Test func unchangedAgentIDWithRerolledFingerprintTriggersAnotherFetch() async throws {
        let firstFleet = fleetReply([("agent-one", "fingerprint-before")])
        let secondFleet = fleetReply([("agent-one", "fingerprint-after")])
        let client = FleetAvatarScriptClient(fleetReplies: [firstFleet, secondFleet])
        let loader = AgentFleetAvatarLoader(client: client)

        let firstRows = try await loader.fetch()
        let secondRows = try await loader.fetch()

        #expect(firstRows.first?.resolvedAvatar?.fingerprint == "fingerprint-before")
        #expect(secondRows.first?.resolvedAvatar?.fingerprint == "fingerprint-after")
        #expect(await client.avatarCallCount() == 2)
    }

    @Test func sparseBatchReplyAssociatesByAgentIDAndLeavesGapsUnresolved() async throws {
        let fleet = fleetReply([
            ("agent-a", "fingerprint-a"),
            ("agent-b", "fingerprint-b"),
            ("agent-c", "fingerprint-c"),
        ])
        let returned = AgentAvatarReadRow(
            agentId: "agent-b",
            genome: "genome-b",
            type: "creature.classic",
            version: 2)
        let client = FleetAvatarScriptClient(
            fleetReplies: [fleet],
            avatarSteps: [.reply([returned])])
        let loader = AgentFleetAvatarLoader(client: client)

        let rows = try await loader.fetch()
        let agentA = try #require(rows.first { $0.agent.agentId == "agent-a" })
        let agentB = try #require(rows.first { $0.agent.agentId == "agent-b" })
        let agentC = try #require(rows.first { $0.agent.agentId == "agent-c" })

        #expect(agentA.resolvedAvatar == nil)
        #expect(agentB.resolvedAvatar?.genome == "genome-b")
        #expect(agentB.resolvedAvatar?.agentId == "agent-b")
        #expect(agentC.resolvedAvatar == nil)
    }

    @Test func failedAvatarBatchPreservesFleetAndRetriesOnLaterFetch() async throws {
        let fleet = fleetReply([("agent-one", "fingerprint-one")])
        let client = FleetAvatarScriptClient(
            fleetReplies: [fleet, fleet],
            avatarSteps: [.failure, .echo])
        let loader = AgentFleetAvatarLoader(client: client)

        let failedRows = try await loader.fetch()
        #expect(failedRows.map(\.agent.agentId) == ["agent-one"])
        #expect(failedRows.first?.resolvedAvatar == nil)
        #expect(await client.avatarCallCount() == 1)

        let retriedRows = try await loader.fetch()
        #expect(retriedRows.first?.resolvedAvatar?.genome == "genome-agent-one")
        #expect(await client.avatarCallCount() == 2)
    }

    /// A cold launch draws from the genomes the last launch kept: a new loader
    /// over the same store asks the computer for none of them.
    @Test func aColdLaunchReadsKeptGenomesWithoutAskingTheComputer() async throws {
        let store = AvatarGenomeDiskStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true))
        let fleet = fleetReply([
            ("agent-one", String(repeating: "a", count: 32)),
            ("agent-two", String(repeating: "b", count: 32)),
        ])
        let genomes = [
            AgentAvatarReadRow(agentId: "agent-one", genome: "0a1b", type: "creature.classic", version: 2),
            AgentAvatarReadRow(agentId: "agent-two", genome: "2c3d", type: "creature.classic", version: 2),
        ]
        let firstLaunch = FleetAvatarScriptClient(fleetReplies: [fleet], avatarSteps: [.reply(genomes)])
        _ = try await AgentFleetAvatarLoader(client: firstLaunch, genomeStore: store).fetch()
        #expect(await firstLaunch.avatarCallCount() == 1)

        let relaunch = FleetAvatarScriptClient(fleetReplies: [fleet])
        let rows = try await AgentFleetAvatarLoader(client: relaunch, genomeStore: store).fetch()
        #expect(await relaunch.avatarCallCount() == 0, "a cold launch asked again for genomes it kept")
        #expect(rows.first { $0.agent.agentId == "agent-two" }?.resolvedAvatar?.genome == "2c3d")
    }

    private func fleetReply(_ agents: [(String, String)]) -> Data {
        let rows = agents.map { agentID, fingerprint in
            """
            {"agentId":"\(agentID)","avatar":{"fingerprint":"\(fingerprint)","type":"creature.classic","version":2}}
            """
        }
        return Data("{\"agents\":[\(rows.joined(separator: ","))]}".utf8)
    }
}

/// The genome store on disk, which lets a cold launch draw creatures without
/// fetching genomes the phone already holds.
struct AvatarGenomeDiskStoreTests {
    private let entry = AvatarGenomeDiskStore.Entry(genome: "00ff", type: "creature.classic", version: 2)

    /// A store one folder down inside a folder of its own, so the folder a
    /// path escaping the store would reach is unique to the test too. With the
    /// store directly in the shared temporary folder, a file one run's escape
    /// left there failed every later run on that simulator.
    private func makeStore(limit: Int = 256) -> AvatarGenomeDiskStore {
        var store = AvatarGenomeDiskStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("genomes", isDirectory: true))
        store.maximumEntries = limit
        return store
    }

    private func fingerprint(_ digit: Character) -> String {
        String(repeating: digit, count: 32)
    }

    @Test func aSavedGenomeLoadsBackUnderItsFingerprint() {
        let store = makeStore()
        store.save(entry, fingerprint: fingerprint("a"))
        #expect(store.load(fingerprint: fingerprint("a")) == entry)
        #expect(store.load(fingerprint: fingerprint("b")) == nil)
    }

    /// A fingerprint names a file, and it comes from the computer, so one
    /// that isn't plain hex is refused before it can name a path.
    @Test func aFingerprintThatIsNotPlainHexIsNeitherSavedNorRead() {
        let store = makeStore()
        let escape = "../" + fingerprint("a")
        store.save(entry, fingerprint: escape)
        #expect(store.load(fingerprint: escape) == nil)
        let outside = store.directory.deletingLastPathComponent()
            .appendingPathComponent(fingerprint("a") + ".json")
        #expect(!FileManager.default.fileExists(atPath: outside.path), "a fingerprint named a path outside the store")
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    }

    @Test func aFileThatCannotBeReadIsFetchedAgain() throws {
        let store = makeStore()
        store.save(entry, fingerprint: fingerprint("a"))
        try Data("{\"genome\":".utf8).write(
            to: store.directory.appendingPathComponent(fingerprint("a") + ".json"))
        #expect(store.load(fingerprint: fingerprint("a")) == nil)
    }

    @Test func pastTheLimitTheOldestEntriesGo() throws {
        let store = makeStore(limit: 2)
        let older: [(Character, TimeInterval)] = [("a", -300), ("b", -200)]
        for (digit, age) in older {
            store.save(entry, fingerprint: fingerprint(digit))
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: age)],
                ofItemAtPath: store.directory.appendingPathComponent(fingerprint(digit) + ".json").path)
        }
        store.save(entry, fingerprint: fingerprint("c"))
        #expect(store.load(fingerprint: fingerprint("a")) == nil, "the oldest entry was kept past the limit")
        #expect(store.load(fingerprint: fingerprint("b")) == entry)
        #expect(store.load(fingerprint: fingerprint("c")) == entry)
    }
}

private actor FleetAvatarScriptClient: ManagementClient {
    enum AvatarStep: Sendable {
        case echo
        case reply([AgentAvatarReadRow])
        case body(Data)
        case failure
    }

    enum ScriptError: Error {
        case avatarReadFailed
        case unexpectedMethod(String)
    }

    private let fleetReplies: [Data]
    private let avatarSteps: [AvatarStep]
    private var fleetCallCount = 0
    private var avatarRequests: [[String]] = []
    private(set) var identityTokens: [String?] = []

    init(fleetReplies: [Data], avatarSteps: [AvatarStep] = []) {
        self.fleetReplies = fleetReplies
        self.avatarSteps = avatarSteps
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            if method == FedOperation.agentFleetIdentity.rawValue { identityTokens.append(params["token"] as? String) }
            let index = min(fleetCallCount / 2, fleetReplies.count - 1)
            fleetCallCount += 1
            let object = try JSONSerialization.jsonObject(with: fleetReplies[index]) as! [String: Any]
            return FleetTestReplies.half(object["agents"] as! [[String: Any]], method: method)
        case FedOperation.agentWhereMany.rawValue:
            return Data(#"{"agents":[]}"#.utf8)
        case FedOperation.agentAvatarRead.rawValue:
            let agentIDs = params["agentIds"] as? [String] ?? []
            avatarRequests.append(agentIDs)
            let stepIndex = avatarRequests.count - 1
            let step = stepIndex < avatarSteps.count ? avatarSteps[stepIndex] : .echo
            switch step {
            case .echo:
                let rows = agentIDs.map {
                    AgentAvatarReadRow(
                        agentId: $0,
                        genome: "genome-\($0)",
                        type: "creature.classic",
                        version: 2)
                }
                return try JSONEncoder().encode(AgentAvatarReadReply(avatars: rows))
            case .reply(let rows):
                return try JSONEncoder().encode(AgentAvatarReadReply(avatars: rows))
            case .body(let data):
                return data
            case .failure:
                throw ScriptError.avatarReadFailed
            }
        default:
            throw ScriptError.unexpectedMethod(method)
        }
    }

    func avatarCallCount() -> Int {
        avatarRequests.count
    }
}
