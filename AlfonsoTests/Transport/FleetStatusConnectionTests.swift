import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private struct FleetStatusWireFixture {
    let session: SubcFedClient
    let manager: FedManagementClient
    let peer: FleetStatusWirePeer

    static func connected(
        includesFleetStatus: Bool = true, boardBurst: Bool = false,
        beforeDial: @escaping @Sendable () throws -> Void = {}
    ) async throws -> Self {
        let peer = FleetStatusWirePeer(includesFleetStatus: includesFleetStatus, boardBurst: boardBurst)
        let profile = try FedPeerProfile(
            peerIdentity: "fleet-status-test", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: FleetStatusDialFactory(peer: peer))
        try await session.connect()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "fleet-status-test"),
            account: FedSettings(), dialOverride: { try beforeDial(); return session })
        return Self(session: session, manager: manager, peer: peer)
    }
}

/// Counts calls from any task: the dial override and the send hook run
/// outside the test's own task.
private final class SessionDialCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}

private struct FleetStatusDialFactory: FedCandidateDialFactory {
    let peer: FleetStatusWirePeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}

private actor FleetStatusWirePeer: FedSessionByteTransport {
    static let unclassifiedMethod = "fixture.unclassified"

    struct Request: Sendable {
        let method: String
        let module: String?
        let body: Data
    }
    let wire = FedLoopbackByteTransport()
    let includesFleetStatus: Bool
    let boardBurst: Bool
    let features: Set<String> = ["mgmt-v1", "effects-v1", "subscribe-v1"]
    var helloAnswered = false
    private(set) var requests: [Request] = []
    private var pendingBoards: [FedFrame] = []
    private(set) var boardsStarted = 0
    private(set) var boardsFinished = 0
    private(set) var peakBoardReads = 0
    private(set) var boardsFinishedWhenAskStarted: Int?

    init(includesFleetStatus: Bool, boardBurst: Bool) {
        self.includesFleetStatus = includesFleetStatus
        self.boardBurst = boardBurst
    }

    func releaseBoard() async throws {
        let response = try #require(pendingBoards.first)
        pendingBoards.removeFirst()
        boardsFinished += 1
        await wire.enqueueInbound(try FedFrameCodec.encode(response, negotiationComplete: true, negotiatedFeatures: features))
    }

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func send(_ data: Data) async throws {
        try await wire.send(data)
        let request = try FedFrameCodec.decode(data, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        let module: String?
        if case let .string(value) = request.header["module"] { module = value } else { module = nil }
        if request.header["type"] == .string("subscribe") {
            let method: String
            if case let .string(value) = request.header["op"] { method = value } else { method = "" }
            requests.append(Request(method: method, module: module, body: request.body))
            let id = try #require(request.header["id"])
            for frame in [FedFrame(type: "open", fields: ["id": id]),
                          FedFrame(type: "end", fields: ["id": id, "reason": .string("unsubscribed")])] {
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
                incarnation: "00000000-0000-4000-8000-0000000000aa", ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
            var fields = hello.header.dictionary
            fields["max_subscriptions"] = .integer(16)
            response = FedFrame(header: FedJSONObject(fields))
        case .catalog:
            let operations: [[String: Any]] = boardBurst ? [
                ["name": FedOperation.boardState.rawValue, "kind": "query"],
                ["name": FedOperation.askGet.rawValue, "kind": "query"],
                ["name": FedOperation.reviewRound.rawValue, "kind": "mutate"],
                ["name": Self.unclassifiedMethod, "kind": "query"],
            ] : includesFleetStatus ? [
                ["name": FedOperation.fleetStatus.rawValue, "kind": "query"],
                ["name": FedOperation.fleetStatusWatch.rawValue, "kind": "query", "delivery": "watch"],
            ] : [["name": FedOperation.roomsListForUser.rawValue, "kind": "query"]]
            response = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body:
                try JSONSerialization.data(withJSONObject: ["modules": [
                    ["module_id": "prefrontal", "management": ["operations": operations]],
                    ["module_id": "entorhinal", "management": ["operations": [
                        ["name": FedOperation.agentFleetIdentity.rawValue, "kind": "query"],
                    ]]],
                ]]))
        case .call:
            let head = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            let method = try #require(head["method"] as? String)
            let params = try #require(head["params"] as? [String: Any])
            requests.append(Request(method: method, module: module, body: request.body))
            if boardBurst {
                response = FedFrame(type: "call_frame", fields: [
                    "effect": try #require(request.header["effect"]), "k": .string("response"),
                    "binary": .boolean(false), "last": .boolean(true),
                ], body: Data(#"{"result":{}}"#.utf8))
                if method == FedOperation.boardState.rawValue {
                    boardsStarted += 1
                    pendingBoards.append(response)
                    peakBoardReads = max(peakBoardReads, pendingBoards.count)
                    return
                }
                if method == FedOperation.askGet.rawValue { boardsFinishedWhenAskStarted = boardsFinished }
                break
            }
            let served = try FleetStatusSamples.object(method == FedOperation.agentFleetIdentity.rawValue ? "entorhinal-served" : "core-served")
            let key = params["unexpected"] != nil ? "invalid_request" : (params["token"] != nil ? "unchanged" : "full")
            response = FedFrame(type: "call_frame", fields: [
                "effect": try #require(request.header["effect"]), "k": .string("response"),
                "binary": .boolean(false), "last": .boolean(true),
            ], body: try FleetStatusSamples.data(served[key]!))
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(response, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}

struct FedManagementClientModuleTests {
    @Test @MainActor func foregroundAskPassesFortyBackgroundBoards() async throws {
        let fixture = try await FleetStatusWireFixture.connected(boardBurst: true)
        // Different boards must occupy different queue entries.
        let boards = (1...40).map { id in
            Task {
                try await ManagementReadPriority.withBackground {
                    try await fixture.manager.call(method: FedOperation.boardState.rawValue, params: ["agentId": "board-\(id)"])
                }
            }
        }
        defer {
            boards.forEach { $0.cancel() }
            Task { await fixture.manager.disconnect() }
        }
        try #require(await reaches { await fixture.peer.boardsStarted >= 2 })
        let ask = Task {
            try await fixture.manager.call(method: FedOperation.askGet.rawValue, params: ["requestID": "shown-ask"])
        }
        defer { ask.cancel() }
        // Hold both board replies until the ask is on the wire. A shared gate
        // would deadlock here, and no board has finished (much less the third).
        try #require(await reaches { await fixture.peer.boardsFinishedWhenAskStarted != nil })
        #expect(await fixture.peer.boardsFinishedWhenAskStarted == 0)
        _ = try await ask.value
        for index in 1...40 {
            try #require(await reaches { await fixture.peer.boardsStarted >= min(index + 1, 40) })
            try await fixture.peer.releaseBoard()
        }
        for board in boards { _ = try await board.value }
        #expect(await fixture.peer.boardsFinished == 40)
        #expect(await fixture.peer.peakBoardReads == 2)
    }

    @Test(arguments: [FedOperation.reviewRound.rawValue, FleetStatusWirePeer.unclassifiedMethod])
    @MainActor func backgroundPlainCallsOutsideReadVocabularyBypassTheQueue(_ method: String) async throws {
        let fixture = try await FleetStatusWireFixture.connected(boardBurst: true)
        let boards = ManagementReadPriority.withBackground {
            (1...2).map { id in
                Task {
                    try await fixture.manager.call(method: FedOperation.boardState.rawValue, params: ["agentId": "board-\(id)"])
                }
            }
        }
        defer {
            boards.forEach { $0.cancel() }
            Task { await fixture.manager.disconnect() }
        }
        try #require(await reaches { await fixture.peer.boardsStarted == 2 })

        // A callback can start a Task without resetting the background scope.
        // Both identical calls must reach the wire while the read slots are full.
        let calls = ManagementReadPriority.withBackground {
            (1...2).map { _ in
                Task {
                    try await fixture.manager.call(method: method, params: ["reviewId": "shown-review"])
                }
            }
        }
        defer { calls.forEach { $0.cancel() } }
        #expect(await reaches { await fixture.peer.requests.filter { $0.method == method }.count >= 2 })
        #expect(await fixture.peer.boardsFinished == 0)

        // Also count the final frames: a regressed scheduler could wait for a
        // slot and then send just one write, returning that reply to both callers.
        for _ in boards { try await fixture.peer.releaseBoard() }
        for board in boards { _ = try await board.value }
        for call in calls { _ = try await call.value }
        let sent = await fixture.peer.requests.filter { $0.method == method }
        try #require(sent.count == 2)
        #expect(sent[0].body == sent[1].body)
    }

    @MainActor private func reaches(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    @Test func defaultCallsAndOperationLookupsUsePrefrontal() async throws {
        let fixture = try await FleetStatusWireFixture.connected()
        #expect(await fixture.manager.isOperationAvailable("fleet.status"))
        #expect(await fixture.manager.isOperationAvailable("rooms.post") == false)
        _ = try await fixture.manager.call(method: "fleet.status", params: [:])
        _ = try await fixture.manager.call(method: "fleet.status", params: [:], module: "prefrontal")
        _ = try await fixture.manager.callTracked(method: "fleet.status", params: [:])
        let watch = try await fixture.manager.watch(method: "fleet.status_watch", params: [:])
        await watch.cancel()
        #expect(await fixture.peer.requests.count == 4)
        #expect(await fixture.peer.requests.allSatisfy { $0.module == "prefrontal" })
        await fixture.manager.disconnect()
    }

    /// The session a mutation was about to use closes first, as when the
    /// phone's connection drops the moment Face ID finishes. Nothing was sent,
    /// so the call goes once more on a fresh session and reaches the computer
    /// exactly once.
    @Test func aMutationWhoseSessionClosesBeforeSendingGoesOnceOnAFreshSession() async throws {
        let (manager, first, second, dials) = try await managerClosingSessionsBeforeSend(1)
        let method = FedOperation.reviewRound.rawValue
        let reply = try await manager.callTracked(method: method, params: ["reviewId": "r1"])
        #expect(reply.effect != nil)
        #expect(await first.peer.requests.filter { $0.method == method }.isEmpty)
        #expect(await second.peer.requests.filter { $0.method == method }.count == 1)
        #expect(dials.count == 2)
        await manager.disconnect()
    }

    /// The fresh session closes before sending too. Neither session carried a
    /// call frame, so the failure must still prove the call was never sent:
    /// without that proof a caller has to treat the person's action as
    /// possibly delivered. The resend limit still holds, so there is no third dial.
    @Test func aMutationWhoseSessionsBothCloseBeforeSendingFailsAsNeverSent() async throws {
        let (manager, first, second, dials) = try await managerClosingSessionsBeforeSend(2)
        let error = await #expect(throws: ManagementTrackedCallError.self) {
            try await manager.callTracked(method: FedOperation.reviewRound.rawValue, params: ["reviewId": "r1"])
        }
        #expect(error?.effect == nil)
        let undispatched = try #require(error?.underlying as? UndispatchedCallError)
        #expect(undispatched.underlying as? FedFailure == .disconnected)
        #expect(await first.peer.requests.isEmpty)
        #expect(await second.peer.requests.isEmpty)
        #expect(dials.count == 2)
        await manager.disconnect()
    }

    /// A manager whose first dial returns one session and every later dial a
    /// second, closing the first `closes` sessions just before a tracked send.
    private func managerClosingSessionsBeforeSend(_ closes: Int) async throws
        -> (FedManagementClient, FleetStatusWireFixture, FleetStatusWireFixture, SessionDialCounter) {
        let first = try await FleetStatusWireFixture.connected(boardBurst: true)
        let second = try await FleetStatusWireFixture.connected(boardBurst: true)
        let dials = SessionDialCounter()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "fleet-status-test"),
            account: FedSettings(), dialOverride: { dials.next() == 1 ? first.session : second.session })
        let sends = SessionDialCounter()
        await manager.setBeforeTrackedSendForTesting { fed in
            if sends.next() <= closes { await fed.disconnect() }
        }
        return (manager, first, second, dials)
    }

    @Test func aFreshClientCallsPrefrontalWithoutAFleetStatusProbe() async throws {
        // A profile can serve the requested operation without exposing fleet status.
        let fixture = try await FleetStatusWireFixture.connected(includesFleetStatus: false)
        _ = try await fixture.manager.call(method: "rooms.list_for_user", params: [:])
        let requests = await fixture.peer.requests
        #expect(requests.map(\.method) == ["rooms.list_for_user"])
        #expect(requests.map(\.module) == ["prefrontal"])
        await fixture.manager.disconnect()
    }
}

@MainActor struct FleetStatusConnectionTests {
    @Test func repeatedAnswersAdvanceEvidenceWithoutMoreObserverEvents() async throws {
        let fixture = try await FleetStatusWireFixture.connected(boardBurst: true)
        defer { Task { await fixture.manager.disconnect() } }
        _ = try await fixture.manager.ensureClientForTesting()
        await fixture.manager.reportSessionLossForTesting()
        let changes = await fixture.manager.reachabilityChanges()
        var events = 0
        let observer = Task { for await _ in changes { events += 1 } }
        defer { observer.cancel() }
        try #require(await WatchTestSupport.eventually { events == 1 })

        let method = FedOperation.askGet.rawValue
        _ = try await fixture.manager.call(method: method, params: [:])
        try #require(await WatchTestSupport.eventually { events == 2 })
        let firstAnswer = try #require(fixture.manager.reachabilitySnapshot.lastAnswer)
        #expect(fixture.manager.reachabilitySnapshot.state == .answered)

        let held = ReadTestSleeper()
        let fleet = ComputerReadBatch<Void>(count: 1)
        fleet.start(read: { _ in
            try await held.sleep(.seconds(1))
            throw ManagementCallError(message: "scripted earlier fleet failure")
        }, receive: { _, _ in })
        defer { Task { await held.release() } }
        try #require(await WatchTestSupport.eventually { await held.waiting })

        _ = try await fixture.manager.call(method: method, params: [:])
        let latest = try #require(fixture.manager.reachabilitySnapshot.lastAnswer)
        #expect(latest > firstAnswer)
        await held.release()
        await fleet.wait()
        #expect(fleet.isUnreachable(0, after: firstAnswer))
        #expect(!fleet.isUnreachable(0, after: latest))
        #expect(events == 2, "positive evidence in the same state must not publish another event")

        observer.cancel()
        await observer.value
        try #require(await WatchTestSupport.eventually { await fixture.manager.reachabilityObserverCountForTesting == 0 })
    }

    @Test func theFirstReadySessionClearsNotAnsweringWithoutAnotherFleetRead() async throws {
        final class DialSwitch: Sendable { let reachable = LockedValue(false) }
        let dial = DialSwitch()
        let fixture = try await FleetStatusWireFixture.connected(boardBurst: true, beforeDial: {
            guard dial.reachable.withLock({ $0 }) else { throw ManagementCallError(message: "scripted failed dial") }
        })
        defer { Task { await fixture.manager.disconnect() } }
        let home = HomeShellLiveCoordinator(client: fixture.manager, fleetCache: nil)
        #expect(await home.pollOnce() == false)
        guard case .notAnswering? = home.computersList.computers.first?.state else {
            Issue.record("failed dial did not mark the computer not answering")
            return
        }
        #expect(home.attentionList.problems.count == 1)
        #expect(await fixture.peer.requests.isEmpty)

        dial.reachable.withLock { $0 = true }
        _ = try await fixture.manager.call(method: FedOperation.askGet.rawValue, params: ["requestID": "shown-ask"])
        try #require(await WatchTestSupport.eventually { home.computersList.computers.first?.state == .answering })
        #expect(home.attentionList.problems.isEmpty)
        #expect(await fixture.peer.requests.map(\.method) == [FedOperation.askGet.rawValue])

        // A later failed fleet poll still isn't evidence against the ready session.
        #expect(await home.pollOnce() == false)
        #expect(home.computersList.computers.first?.state == .answering)
        #expect(home.attentionList.problems.isEmpty)
    }

    @Test func aMissingStatusOperationDoesNotServeTheFleetViewOrSendAStatusCall() async throws {
        let fixture = try await FleetStatusWireFixture.connected(includesFleetStatus: false)
        let store = AgentFleetStore(client: fixture.manager)
        do {
            _ = try await store.fetch()
            Issue.record("a computer without fleet status served the fleet view")
        } catch {
            #expect(error as? FedFailure == .catalogTargetUnavailable)
        }
        #expect(store.snapshot == nil)
        #expect(await fixture.peer.requests.map(\.method) == [FedOperation.agentFleetIdentity.rawValue])
        await fixture.manager.disconnect()
    }

    @Test func statusRequestSamplesMatchTheirProducerManifest() throws {
        let directory = FleetStatusSamples.fixtures.appendingPathComponent("fleet-status-v1")
        let manifest = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        #expect(CoreWatchVectors.digest(manifest) == "dbacbd2a996a558a4cd5258e7d19a68b1292c5b408952f61af7325aef79f352b")
        let rows = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(rows.count == 13)
        var files = Set<String>()
        for row in rows {
            let fields = row.split(whereSeparator: \.isWhitespace)
            #expect(fields.count == 2)
            let file = String(try #require(fields.last))
            files.insert(file)
            let bytes = try Data(contentsOf: directory.appendingPathComponent(file))
            #expect(CoreWatchVectors.digest(bytes) == String(fields[0]))
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == files.union(["SHA256SUMS", "README.md"]))
    }

    @Test func statusRequestSamplesTraverseTheProductionConnection() async throws {
        let fixture = try await FleetStatusWireFixture.connected()
        for name in ["full", "unchanged", "invalid"] {
            let bytes = try Data(contentsOf: FleetStatusSamples.fixtures.appendingPathComponent("fleet-status-v1/request.fleet-status-\(name).json"))
            let request = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let method = try #require(request["method"] as? String)
            let object = try #require(request["params"] as? [String: Any])
            var params: [String: any Sendable] = [:]
            if let token = object["token"] as? String { params["token"] = token }
            if let unexpected = object["unexpected"] as? Bool { params["unexpected"] = unexpected }
            do {
                let result = try await fixture.manager.call(method: method, params: params)
                #expect(name != "invalid")
                let decoded = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: result)
                #expect(decoded.unchanged == (name == "unchanged"))
            } catch {
                #expect(name == "invalid")
                let expectedBytes = try Data(contentsOf: FleetStatusSamples.fixtures.appendingPathComponent("fleet-status-v1/expect.fleet-status-invalid.json"))
                let expected = try #require(JSONSerialization.jsonObject(with: expectedBytes) as? [String: String])
                #expect(error.managementCode == expected["code"])
            }
            let sent = try #require(await fixture.peer.requests.last)
            #expect(try FleetStatusSamples.canonical(sent.body) == FleetStatusSamples.canonical(bytes))
        }
        await fixture.manager.disconnect()
    }

    @Test func recordedRequestsTraverseTheRealConnectionWithoutIdentity() async throws {
        let fixture = try await FleetStatusWireFixture.connected()
        for (name, params) in [("full", [:]), ("unchanged", ["token": "ece4b0dd8da49ef5:1"])] {
            let result = try await fixture.manager.call(method: FedOperation.fleetStatus.rawValue, params: params)
            let decoded = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: result)
            #expect(decoded.unchanged == (name == "unchanged"))
            let sent = try #require(await fixture.peer.requests.last)
            let expected = try Data(contentsOf: FleetStatusSamples.fixtures.appendingPathComponent("fleet-two-call-v3/request.fleet-status-\(name).json"))
            if name == "unchanged" {
                // The token request sample is pretty-printed; Fed sends the
                // same JSON object compactly, without changing its fields.
                #expect(try FleetStatusSamples.canonical(sent.body) == FleetStatusSamples.canonical(expected))
            } else {
                #expect(sent.body + Data("\n".utf8) == expected)
            }
            #expect(sent.module == "prefrontal")
        }
        do {
            _ = try await fixture.manager.call(method: FedOperation.fleetStatus.rawValue, params: ["unexpected": true])
            Issue.record("invalid fleet request was accepted")
        } catch {
            #expect(error.managementCode == "invalid_request")
        }
        let invalid = try #require(await fixture.peer.requests.last)
        let expected = try Data(contentsOf: FleetStatusSamples.fixtures.appendingPathComponent("fleet-two-call-v3/request.fleet-status-invalid.json"))
        #expect(invalid.body + Data("\n".utf8) == expected)
        for params: [String: any Sendable] in [[:], ["cursor": "epoch:7"]] {
            let watch = try await fixture.manager.watch(method: FedOperation.fleetStatusWatch.rawValue, params: params)
            let sent = try #require(await fixture.peer.requests.last)
            #expect(sent.method == FedOperation.fleetStatusWatch.rawValue)
            #expect(sent.module == "prefrontal")
            #expect(sent.body == (params.isEmpty ? Data("{}".utf8) : Data(#"{"cursor":"epoch:7"}"#.utf8)))
            await watch.cancel()
        }
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.fleetStatus.rawValue))
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.fleetStatusWatch.rawValue))
        await fixture.manager.disconnect()
    }
}
