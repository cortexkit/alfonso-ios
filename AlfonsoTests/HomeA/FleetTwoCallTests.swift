import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum FleetVectors {
    static let root = TestFolders.fixtures
        .appendingPathComponent("fleet-two-call-v3")
    static func object(_ file: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(file))) as! [String: Any]
    }
    static func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    static func canonical(_ data: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: [.sortedKeys])
    }
    static func success() throws -> [String: Any] { try object("join.json")["success"] as! [String: Any] }
    static func update(_ cache: inout AgentFleetJoinCache, vector: [String: Any]) throws -> AgentFleetSnapshot {
        try cache.update(identity: .success(data(vector["identityReply"]!)),
                         residence: .success(data(vector["coreReply"]!)))
    }
    static func expected(_ snapshot: AgentFleetSnapshot, _ rows: Any) throws -> Bool {
        try canonical(JSONEncoder().encode(snapshot.rows)) == canonical(data(rows))
    }
    static func avatarRecord(_ key: String) throws -> [String: Any] {
        let records = try object("entorhinal-served.json")["avatar_read"] as! [String: Any]
        return records[key] as! [String: Any]
    }
    static func avatarRequest(_ key: String) throws -> AgentAvatarReadRequest {
        try JSONDecoder().decode(AgentAvatarReadRequest.self, from: data(avatarRecord(key)["request"]!))
    }
    static func servedRows() throws -> [AgentFleetRow] {
        var cache = AgentFleetJoinCache()
        return try cache.update(
            identity: .success(FedManagementClient.decodeReply(
                body: data(object("entorhinal-served.json")["full"]!), method: FedOperation.agentFleetIdentity.rawValue)),
            residence: .success(FedManagementClient.decodeReply(
                body: data(object("core-served.json")["full"]!), method: FedOperation.fleetStatus.rawValue))).rows
    }
    static func avatarClient(_ key: String) throws -> FleetAvatarServedClient {
        let record = try avatarRecord(key)
        let request = record["request"] as! [String: Any]
        return try FleetAvatarServedClient(
            identity: data(object("entorhinal-served.json")["full"]!),
            residence: data(object("core-served.json")["full"]!),
            avatar: data(record), agentIDs: request["agentIds"] as! [String])
    }
    static func unchanged(_ source: AgentFleetSnapshot.Source) -> Data {
        source == .identity
            ? Data(#"{"incarnation":"fixture","generation":1,"token":"identity-1","unchanged":true}"#.utf8)
            : Data(#"{"token":"core-1","unchanged":true}"#.utf8)
    }
}

struct FleetTwoCallVectorTests {
    @Test func everyVendoredFileMatchesItsProducerDigest() throws {
        let hashes = [
            "join.json": "6103409df3e2cb28e9f44e0134b60d55888e9469d6608b0307970c127aa41fb6",
            "core-served.json": "87527ed4dfb2f8f89e6915dbb962673ffc82ec9d5b11ebf33ff97ce72dcfb1eb",
            "entorhinal-served.json": "827087ec724188ee99cc34b1bdbd6e3ec4fa454341116ade467a45efdbc6c8f1",
            "README.md": "04bf808943cd3f98ec6168411190e80464225ca296724ee3d4f6c0e59e7a0398",
        ]
        for (file, hash) in hashes {
            let bytes = try Data(contentsOf: FleetVectors.root.appendingPathComponent(file))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == hash)
        }
    }

    /// Prefrontal's rows carry each agent's activity, and the joined rows keep it:
    /// busy and idle with when each began, unknown with no time.
    @Test func servedRowsCarryEachAgentsActivity() throws {
        let rows = Dictionary(uniqueKeysWithValues: try FleetVectors.servedRows().map { ($0.agentId, $0) })
        #expect(rows["agent_0000000000000003"]?.activity == "busy")
        #expect(rows["agent_0000000000000003"]?.activityAtMs == 12_000)
        #expect(rows["agent_0000000000000004"]?.activity == "idle")
        #expect(rows["agent_0000000000000004"]?.activityAtMs == 11_500)
        #expect(rows["agent_0000000000000001"]?.activity == "unknown")
        #expect(rows["agent_0000000000000001"]?.activityAtMs == nil)
    }

    @Test func heldFleetManifestIsPinned() throws {
        let manifest = try Data(contentsOf: FleetVectors.root.appendingPathComponent("SHA256SUMS"))
        #expect(CoreWatchVectors.digest(manifest) == "34f9151cbb4fe9f7e111175240d971f1c128fa07e2a561359c21f5a31e621c8c")
    }

    @Test func realFullAndUnchangedRepliesDecodeAndEveryRefusalThrows() throws {
        for (file, operation) in [("entorhinal-served.json", FedOperation.agentFleetIdentity),
                                  ("core-served.json", FedOperation.fleetStatus)] {
            let served = try FleetVectors.object(file)
            for key in ["full", "unchanged"] {
                let body = try FedManagementClient.decodeReply(body: FleetVectors.data(served[key]!), method: operation.rawValue)
                if operation == .agentFleetIdentity {
                    let reply = try JSONDecoder().decode(AgentFleetIdentityReply.self, from: body)
                    #expect(reply.unchanged == (key == "unchanged"))
                    #expect(reply.agents?.count == (key == "full" ? 4 : nil))
                    #expect(reply.generation == 8)
                    #expect(reply.incarnation == "0123456789abcdef")
                } else {
                    let reply = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: body)
                    #expect(reply.unchanged == (key == "unchanged"))
                    #expect(reply.agents?.count == (key == "full" ? 4 : nil))
                    if key == "full" {
                        #expect(reply.agents?[0].residence == nil)
                        #expect(reply.agents?[1].board?.statusState == "focused")
                    }
                }
            }
            for key in ["invalid_request", "unavailable"] {
                let refusal = served[key] as! [String: Any]
                let wireError = refusal["error"] as! [String: Any]
                do {
                    _ = try FedManagementClient.decodeReply(body: FleetVectors.data(refusal), method: operation.rawValue)
                    Issue.record("refusal decoded as success")
                } catch let error as ManagementCallError {
                    #expect(error.code == wireError["code"] as? String)
                    #expect(error.message.contains(wireError["message"] as! String))
                }
            }
        }
    }

    @Test func joinMatchesEveryExpectedWireFieldAndStateAnnotation() throws {
        let vector = try FleetVectors.success()
        var cache = AgentFleetJoinCache()
        let result = try FleetVectors.update(&cache, vector: vector)
        #expect(try FleetVectors.expected(result, vector["expectedJoinedRows"]!))
        let states = vector["expectedStates"] as! [[String: String]]
        #expect(result.rows.map(\.agentId) == states.map { $0["agentId"]! })
        #expect(result.rows.map { $0.state.rawValue } == states.map { $0["state"]! })
        #expect(result.staleSources.isEmpty)
        #expect(result.rows[1].pendingAskCount == nil)
        #expect(result.rows[1].latestActivityMs == nil)
        #expect(result.rows[2].residence?.session == "session-current")
        #expect(result.rows[3].residence?.state == "sleeping")
    }

    @Test func everyFailureVectorKeepsWarmRowsOrSurfacesTheColdError() throws {
        let vectors = try FleetVectors.object("join.json")["failures"] as! [[String: Any]]
        for vector in vectors {
            var cache = AgentFleetJoinCache()
            if let previous = vector["previousCompleteRows"] {
                cache.restore(rows: try JSONDecoder().decode([AgentFleetRow].self, from: FleetVectors.data(previous)))
            }
            let failed = vector["failedRead"] as! [String: String]
            let error = ManagementCallError(message: "\(failed["code"]!): \(failed["message"]!)", code: failed["code"])
            let side = vector["side"] as! String
            let identity: Result<Data, Error> = side == "identity" ? .failure(error) : .success(try FleetVectors.data(vector["identityReply"]!))
            let core: Result<Data, Error> = side == "core" ? .failure(error) : .success(try FleetVectors.data(vector["coreReply"]!))
            do {
                let result = try cache.update(identity: identity, residence: core)
                #expect(try FleetVectors.expected(result, vector["expectedJoinedRows"]!))
                #expect(result.staleSources == [side == "identity" ? .identity : .residence])
            } catch let actual as ManagementCallError {
                #expect(vector["previousCompleteRows"] == nil)
                let expected = vector["expectedError"] as! [String: String]
                #expect(actual.message == expected["message"])
            }
        }
    }

    @Test func coldUnchangedRefusesAndNextRequestHasNoToken() throws {
        var cache = AgentFleetJoinCache()
        #expect(cache.request(for: .identity).isEmpty)
        #expect(cache.request(for: .residence).isEmpty)
        #expect(throws: AgentFleetInvalidResponse.self) {
            try cache.update(identity: .success(FleetVectors.unchanged(.identity)),
                             residence: .success(FleetVectors.unchanged(.residence)))
        }
        #expect(cache.request(for: .identity).isEmpty)
        #expect(cache.request(for: .residence).isEmpty)
        #expect(cache.snapshot == nil)
    }

    @Test func fullEmptyAnswersReplaceBothPayloadsAndRows() throws {
        var cache = AgentFleetJoinCache()
        _ = try FleetVectors.update(&cache, vector: FleetVectors.success())
        let result = try cache.update(
            identity: .success(FleetTestReplies.half([], method: FedOperation.agentFleetIdentity.rawValue)),
            residence: .success(FleetTestReplies.half([], method: FedOperation.fleetStatus.rawValue)))
        #expect(result.rows.isEmpty)
        #expect(result.staleSources.isEmpty)
        #expect(cache.request(for: .identity)["token"] as? String == "identity-1")
        #expect(cache.request(for: .residence)["token"] as? String == "core-1")
    }

    @Test func malformedFullHalfNeverReplacesItsValidatorOrTheJoin() throws {
        var cache = AgentFleetJoinCache()
        let good = try FleetVectors.update(&cache, vector: FleetVectors.success())
        let token = cache.request(for: .residence)["token"] as? String
        #expect(throws: AgentFleetInvalidResponse.self) {
            try cache.update(identity: .success(FleetVectors.unchanged(.identity)),
                residence: .success(Data(#"{"token":"bad","unchanged":false,"agents":[{"agentId":"x"}]}"#.utf8)))
        }
        #expect(cache.snapshot?.rows == good.rows)
        #expect(cache.request(for: .residence)["token"] as? String == token)
    }

    @Test func avatarVersionIsOptionalAndOpenVocabularyIsPreserved() throws {
        let identity = Data(#"{"incarnation":"i","generation":1,"token":"t","unchanged":false,"agents":[{"agentId":"a","displayName":"A","tag":"t","role":"future.role","labels":["Work"],"avatar":{"fingerprint":"fp","type":"future.type"}}]}"#.utf8)
        let core = Data(#"{"token":"c","unchanged":false,"agents":[{"agentId":"a","residence":{"harness":"future","state":"future.state"},"pendingAskCount":0}]}"#.utf8)
        var cache = AgentFleetJoinCache()
        let row = try #require(cache.update(identity: .success(identity), residence: .success(core)).rows.first)
        #expect(row.avatar?.version == nil)
        #expect(row.avatar?.fingerprint == "fp")
        #expect(row.avatar?.type == "future.type")
        #expect(row.role == "future.role")
        #expect(row.labels == ["Work"])
        #expect(row.pendingAskCount == 0)
        #expect(row.residence?.session == nil)
        #expect(row.residence?.state == "future.state")
    }
}

// Each suite exercises one invariant so a deliberate regression identifies
// exactly which guarantee failed, without unrelated assertions going red.
struct FleetResidencePresenceTests {
    @Test func absentResidenceIsNotNull() throws {
        var cache = AgentFleetJoinCache()
        let vector = try FleetVectors.success()
        let snapshot = try FleetVectors.update(&cache, vector: vector)
        #expect(try FleetVectors.expected(snapshot, vector["expectedJoinedRows"]!))
        #expect(snapshot.rows[0].state == .notRunning)
        #expect(snapshot.rows[1].state == .unknown)
    }
}

struct FleetDuplicateRefusalTests {
    @Test func duplicateOnEitherSideRefusesPublication() throws {
        for vector in try FleetVectors.object("join.json")["duplicates"] as! [[String: Any]] {
            for warm in [false, true] {
                var cache = AgentFleetJoinCache()
                if warm { _ = try FleetVectors.update(&cache, vector: FleetVectors.success()) }
                let previous = cache.snapshot?.rows
                do {
                    _ = try FleetVectors.update(&cache, vector: vector)
                    Issue.record("duplicate published")
                } catch let error as AgentFleetInvalidResponse {
                    let expected = vector["expectedError"] as! [String: String]
                    #expect(error.message == expected["message"])
                }
                #expect(cache.snapshot?.rows == previous)
            }
        }
    }
}

struct FleetUnchangedRetentionTests {
    @Test func unchangedKeepsPreviousFullArrays() throws {
        var cache = AgentFleetJoinCache()
        let vector = try FleetVectors.success()
        _ = try FleetVectors.update(&cache, vector: vector)
        #expect(cache.request(for: .identity)["token"] as? String == (vector["identityReply"] as! [String: Any])["token"] as? String)
        #expect(cache.request(for: .residence)["token"] as? String == (vector["coreReply"] as! [String: Any])["token"] as? String)
        let snapshot = try cache.update(identity: .success(FleetVectors.unchanged(.identity)),
                                        residence: .success(FleetVectors.unchanged(.residence)))
        #expect(try FleetVectors.expected(snapshot, vector["expectedJoinedRows"]!))
        #expect(snapshot.staleSources.isEmpty)
    }
}

struct FleetRefusalRetentionTests {
    /// The refused half keeps its last answer, and the other one goes on.
    @Test func aRefusedHalfKeepsItsLastAnswer() throws {
        for source in [AgentFleetSnapshot.Source.identity, .residence] {
            var cache = AgentFleetJoinCache()
            let vector = try FleetVectors.success()
            let prior = try FleetVectors.update(&cache, vector: vector)
            let error = ManagementCallError(message: "storage refusal", code: "storage_error")
            let result = try cache.update(
                identity: source == .identity ? .failure(error) : .success(FleetVectors.unchanged(.identity)),
                residence: source == .residence ? .failure(error) : .success(FleetTestReplies.half([], method: FedOperation.fleetStatus.rawValue)))
            #expect(result.rows.map(\.agentId) == prior.rows.map(\.agentId))
            #expect(source == .identity ? result.rows.allSatisfy { !$0.residenceIsKnown } : result.rows == prior.rows)
            #expect(result.staleSources == [source])
        }
    }
}

struct EntorhinalAvatarReadTests {
    @Test func servedPresentAvatarsResolveWithAndWithoutVersionAndStayWarm() async throws {
        let client = try FleetVectors.avatarClient("all_present")
        let loader = AgentFleetAvatarLoader(client: client)
        let rows = try await loader.fetch()
        #expect(rows.count == 4)
        #expect(await client.avatarCallCount() == 1)
        let result = try FleetVectors.avatarRecord("all_present")["result"] as! [String: Any]
        let expectedAvatars = result["avatars"] as! [[String: Any]]
        for (id, fingerprint, prefix, version) in [
            ("agent_0000000000000001", "b4c04a5d931e65a48e022b8943678d55", "aaaa", 2 as Int?),
            ("agent_0000000000000002", "7e979f241829d1e4bbf22b7fbdb419d4", "bbbb", nil),
        ] {
            let row = try #require(rows.first { $0.agent.agentId == id })
            let avatar = try #require(row.resolvedAvatar)
            #expect(avatar.agentId == id)
            #expect(avatar.fingerprint == fingerprint)
            #expect(avatar.genome.hasPrefix(prefix))
            #expect(avatar.genome == expectedAvatars.first { $0["agentId"] as? String == id }?["genome"] as? String)
            #expect(avatar.type == "creature.classic")
            #expect(avatar.version == version)
            #expect(row.agent.avatar?.fingerprint == fingerprint)
            #expect(row.agent.avatar?.version == version)
        }
        let versioned = try #require(rows.first { $0.agent.agentId == "agent_0000000000000001" }?.resolvedAvatar)
        let renderer = await AvatarRenderer()
        let request = AvatarRenderer.Request(avatar: versioned, size: CGSize(width: 40, height: 40), scale: 3)
        await renderer.prepare([request])
        #expect(await renderer.image(request) != nil)
        let warm = try await loader.fetch()
        #expect(warm.map(\.resolvedAvatar) == rows.map(\.resolvedAvatar))
        #expect(await client.avatarCallCount() == 1)
    }

    @Test func servedUnsetAvatarIsOmittedAndNeverScheduledOrResolved() async throws {
        let agents = try FleetVectors.servedRows()
        let unset = try #require(agents.first { $0.agentId == "agent_0000000000000003" })
        #expect(unset.avatar == nil)
        var cache = AgentAvatarGenomeCache()
        #expect(try cache.readRequestsForMissingAvatars(in: [unset]).isEmpty)
        let client = try FleetVectors.avatarClient("some_missing")
        let request = try FleetVectors.avatarRequest("some_missing")
        #expect(request.agentIds.contains(unset.agentId))
        let reply = try await client.agentAvatarRead(request)
        #expect(!reply.avatars.contains { $0.agentId == unset.agentId })
        cache.store(reply, for: agents)
        #expect(cache.resolvedAvatar(for: unset) == nil)
    }

    @Test func servedInvalidSizeIsRejectedLocallyAndAsAProducerRefusal() async throws {
        let record = try FleetVectors.avatarRecord("invalid_size")
        let request = record["request"] as! [String: Any]
        let ids = request["agentIds"] as! [String]
        #expect(ids.count == 65)
        #expect(throws: AgentAvatarReadRequest.ValidationError.invalidAgentIDCount(65)) {
            try AgentAvatarReadRequest(agentIds: ids)
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(AgentAvatarReadRequest.self, from: FleetVectors.data(request))
        }
        let client = try FleetVectors.avatarClient("invalid_size")
        do {
            _ = try await client.call(method: FedOperation.agentAvatarRead.rawValue, params: ["agentIds": ids])
            Issue.record("oversized avatar read decoded as success")
        } catch let error as ManagementCallError {
            #expect(error.code == "invalid_request")
            #expect(error.message.contains("agentIds must contain 1..=64 non-empty entries"))
        }
    }

    @Test func avatarRequestRequiresOneTo64NonEmptyIDs() throws {
        for ids in [[], [""], ["valid", ""]] as [[String]] {
            #expect(throws: AgentAvatarReadRequest.ValidationError.self) {
                try AgentAvatarReadRequest(agentIds: ids)
            }
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(AgentAvatarReadRequest.self, from: FleetVectors.data(["agentIds": ids]))
            }
        }
        #expect(try AgentAvatarReadRequest(agentIds: ["one"]).agentIds == ["one"])
        #expect(try AgentAvatarReadRequest(agentIds: Array(repeating: "valid", count: 64)).agentIds.count == 64)
    }
}

struct EntorhinalSparseAvatarReadTests {
    @Test func servedSomeMissingAvatarsMatchAgentIDNeverPosition() async throws {
        let agents = try FleetVectors.servedRows()
        let request = try FleetVectors.avatarRequest("some_missing")
        #expect(request.agentIds == ["agent_0000000000000001", "agent_0000000000000003",
                                     "agent_0000000000000099", "agent_0000000000000002"])
        let reply = try await FleetVectors.avatarClient("some_missing").agentAvatarRead(request)
        #expect(reply.avatars.map(\.agentId) == ["agent_0000000000000001", "agent_0000000000000002"])
        let requestedAgents = request.agentIds.compactMap { id in agents.first { $0.agentId == id } }
        // The unset row leaves a gap, and fleet rows may be regrouped before a
        // reply arrives. Neither request order nor current fleet order is a key.
        for order in [requestedAgents, Array(requestedAgents.reversed())] {
            var cache = AgentAvatarGenomeCache()
            cache.store(reply, for: order)
            for (id, prefix, version) in [("agent_0000000000000001", "aaaa", 2 as Int?),
                                          ("agent_0000000000000002", "bbbb", nil)] {
                let agent = try #require(agents.first { $0.agentId == id })
                let resolved = try #require(cache.resolvedAvatar(for: agent))
                #expect(resolved.agentId == id)
                #expect(resolved.fingerprint == agent.avatar?.fingerprint)
                #expect(resolved.genome.hasPrefix(prefix))
                #expect(resolved.version == version)
            }
            let unset = try #require(agents.first { $0.agentId == "agent_0000000000000003" })
            #expect(cache.resolvedAvatar(for: unset) == nil)
            #expect(!reply.avatars.contains { $0.agentId == "agent_0000000000000099" })
            #expect(try cache.readRequestsForMissingAvatars(in: agents).isEmpty)
        }
    }
}

private actor FleetAvatarServedClient: ManagementClient {
    private let identity: Data
    private let residence: Data
    private let avatar: Data
    private let agentIDs: [String]
    private var avatarCalls = 0

    init(identity: Data, residence: Data, avatar: Data, agentIDs: [String]) {
        self.identity = identity
        self.residence = residence
        self.avatar = avatar
        self.agentIDs = agentIDs
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body: Data
        switch method {
        case FedOperation.agentFleetIdentity.rawValue: body = identity
        case FedOperation.fleetStatus.rawValue: body = residence
        case FedOperation.agentAvatarRead.rawValue:
            #expect(params["agentIds"] as? [String] == agentIDs)
            #expect(params.count == 1)
            avatarCalls += 1
            body = avatar
        default: throw ManagementCallError(message: "unexpected operation \(method)")
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    func avatarCallCount() -> Int { avatarCalls }
}
