import Foundation
import Network
import SubcFed
import SubcFedTestSupport
import Testing
@testable import Alfonso

/// A synthetic connected SDK provides real opaque catalog stamps to call tests.
/// It uses a byte loopback and in-memory keys and effects, never an external peer.
struct GeminiGateFixture: Sendable {
    enum Catalog: Sendable {
        case full, missingReport, confirmationRequired, reportConfirmationRequired, misclassifiedToken
        /// Only what a GPT-Live call uses, only what ends one, and all but
        /// the end.
        case gptLiveOnly, gptLiveEndOnly, gptLiveWithoutEnd
        /// Everything, and a token request takes the voice's language.
        case takingLanguage

        var operations: [[String: any Sendable]] {
            let token: [String: any Sendable] = ["name": "realtime.token", "kind": "query"]
            let watch: [String: any Sendable] = ["name": "realtime.watch", "kind": "query", "delivery": "watch"]
            let end: [String: any Sendable] = ["name": "realtime.call_ended", "kind": "mutate"]
            switch self {
            case .gptLiveOnly: return [token, watch, end]
            case .gptLiveEndOnly: return [end]
            case .gptLiveWithoutEnd: return [token, watch]
            default: break
            }
            let tokenKind = self == .misclassifiedToken ? "mutate" : "query"
            var tool: [String: any Sendable] = ["name": "realtime.tool_call", "kind": "mutate"]
            // SubcFed accepts `confirm` only as `true`: an entry carrying any
            // other value, `false` included, is dropped from the catalog. So the
            // mark is added only when confirmation is required, as a computer
            // sends it.
            if self == .confirmationRequired { tool["confirm"] = true }
            var entries: [[String: any Sendable]] = [
                ["name": "realtime.token", "kind": tokenKind],
                ["name": "realtime.watch", "kind": "query", "delivery": "watch"],
                ["name": "realtime.call_started", "kind": "mutate"],
                ["name": "realtime.call_ended", "kind": "mutate"],
                tool,
            ]
            if self != .missingReport {
                var report: [String: any Sendable] = ["name": "realtime.call_report", "kind": "mutate"]
                if self == .reportConfirmationRequired { report["confirm"] = true }
                entries.append(report)
            }
            return entries
        }
    }

    final class DialCounter: Sendable {
        private let value = LockedValue(0)
        var count: Int { value.withLock { $0 } }
        func record() { value.withLock { $0 += 1 } }
    }

    private final class Finished: Sendable {
        private let value = LockedValue(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    struct StillWaiting: Error {}

    let client: FedManagementClient
    let session: SubcFedClient
    let peer: GeminiGatePeer
    let store: PushSenderKeyStore
    let dials: DialCounter
    /// The session's clock. It moves only when a test moves it.
    let clock: FedFakeClock

    static func connected(catalog: Catalog = .full, effects: FedMemoryStateStore = FedMemoryStateStore()) async throws -> Self {
        let peer = GeminiGatePeer(catalog: catalog)
        let key = Data(repeating: 7, count: 32)
        let profile = try FedPeerProfile(
            peerIdentity: "gemini-gate-test", responderStaticPublicKey: key,
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "test", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let clock = FedFakeClock()
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: effects, observedNetwork: { network }, clock: clock,
            dialFactory: GeminiGateDialFactory(peer: peer))
        try await session.connect()
        var updates = await session.catalogUpdates().makeAsyncIterator()
        try #require(await updates.next()?.generation == 1)

        let namespace = "gemini-gate-test-\(UUID())"
        let store = PushSenderKeyStore(service: namespace, accessGroup: nil)
        let defaults = try #require(UserDefaults(suiteName: namespace))
        let link = PhoneLink(stateStoreNamespace: namespace, deletionGate: AccountDeletionGate(defaults: defaults))
        let dials = DialCounter()
        let client = try PushSenderKeyStore.$injected.withValue(store) {
            try FedManagementClient(
                computer: PairedComputer(peerPublicKeyHex: HexEncoding.encode(key), name: "Gate test"),
                account: FedSettings(), dialOverride: {
                    dials.record()
                    throw FedFailure.disconnected
                }, link: link)
        }
        try #require(await client.installClientForTesting(session))
        return Self(client: client, session: session, peer: peer, store: store, dials: dials, clock: clock)
    }

    /// Runs `work`, moving the session's clock forward a minute at a time
    /// while SubcFed is recovering a mutation whose reply was lost, so that
    /// recovery's bound, timed on this clock, can pass. The clock stays still
    /// otherwise: moving it earlier would end the live session on its stale
    /// timeout before the call is written. If `work` is still running after
    /// `seconds` of real time, the test fails and stops waiting for it
    /// instead of hanging.
    func runningTheRecoveryClock<T: Sendable>(seconds: Int = 10,
                                              _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let finished = Finished()
        let task = Task {
            defer { finished.set() }
            return try await work()
        }
        let giveUp = ContinuousClock.now + .seconds(seconds)
        while !finished.isSet {
            guard ContinuousClock.now < giveUp else {
                task.cancel()
                Issue.record("still waiting after \(seconds) seconds")
                throw StillWaiting()
            }
            if await session.recovery != nil { clock.advance(byMilliseconds: 60_000) }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try await task.value
    }

    func publish(generation: UInt64, catalog: Catalog) async throws {
        var updates = await session.catalogUpdates().makeAsyncIterator()
        _ = await updates.next()
        try await peer.publish(generation: generation, catalog: catalog)
        try #require(await updates.next()?.generation == generation)
    }

    func gate(_ proof: GeminiCatalogProof) -> GeminiGateState {
        let gate = GeminiGateState(pairingLifetime: client.pairingLifetime, deadline: .now + .seconds(60))
        gate.updateProof(proof, installedSerial: client.presenceSessionSerial())
        return gate
    }

    func call(_ operation: FedOperation, proof: GeminiCatalogProof, gate: GeminiGateState) async throws -> ManagementTrackedReply {
        try await client.callTracked(method: operation.rawValue, installedSerial: proof.serial,
            requireCatalog: proof.stamp, dispatchAllowed: gate.dispatchCheck(for: proof, on: client)) {
                switch operation {
                case .realtimeToken:
                    try GeminiCallWire.tokenParams(agentID: "test-agent", callID: "test-call", decisionID: "test-decision",
                                                   model: "gemini-live-1")
                case .realtimeToolCall:
                    try GeminiCallWire.toolCallParams(callID: "test-call", toolCallID: "test-tool", name: "ask",
                                                      arguments: FedJSONObject([:]), elapsedMs: 1)
                case .realtimeCallReport:
                    try GeminiCallWire.callReportParams(callID: "test-call", report: .init(seq: 1, usage: [], transcript: [], said: ["test-say"]))
                default:
                    try GeminiCallWire.callEndedParams(callID: "test-call")
                }
            }
    }
}

actor GeminiGatePeer: FedSessionByteTransport {
    struct Request: Sendable {
        let method: String
        let params: FedJSONObject
    }

    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1", "subscribe-v1"]
    private let catalog: GeminiGateFixture.Catalog
    private var helloAnswered = false
    private var beforeReply: (@Sendable () async throws -> Void)?
    private var replyOverride: Data?
    private var disconnectOnCall = false
    private(set) var requests: [Request] = []
    private(set) var watchOpens = 0
    private(set) var watchCancels = 0

    init(catalog: GeminiGateFixture.Catalog) { self.catalog = catalog }

    func setBeforeReply(_ work: @escaping @Sendable () async throws -> Void) { beforeReply = work }
    func setReply(_ body: Data) { replyOverride = body }
    func loseNextReply() { disconnectOnCall = true }

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    func publish(generation: UInt64, catalog: GeminiGateFixture.Catalog) async throws {
        let frame = FedFrame(type: "catalog", fields: ["generation": .integer(generation)], body:
            try JSONSerialization.data(withJSONObject: ["modules": [
                ["module_id": "colliculus", "management": ["operations": catalog.operations],
                 "provides": catalog == .takingLanguage ? ["realtime-languages/v1"] : []],
            ]]))
        try await enqueue(frame)
    }

    private func enqueue(_ frame: FedFrame, negotiated: Bool = true) async throws {
        await wire.enqueueInbound(try FedFrameCodec.encode(frame, negotiationComplete: negotiated, negotiatedFeatures: features))
    }

    func send(_ bytes: Data) async throws {
        try await wire.send(bytes)
        let frame = try FedFrameCodec.decode(bytes, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        switch frame.header["type"] {
        case .string("hello"):
            helloAnswered = true
            let hello = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
            var fields = hello.header.dictionary
            fields["max_subscriptions"] = .integer(16)
            try await enqueue(FedFrame(header: FedJSONObject(fields)), negotiated: false)
        case .string("catalog"):
            try await publish(generation: 1, catalog: catalog)
        case .string("call"):
            let body = try FedJSONObject(jsonData: frame.body)
            guard case let .string(method)? = body["method"], case let .object(params)? = body["params"] else {
                throw CallsStrictReply.malformed
            }
            requests.append(Request(method: method, params: params))
            if disconnectOnCall { await wire.close(); return }
            let effect = try #require(frame.header["effect"])
            let standardReply = switch method {
            case "realtime.call_report": #"{"result":{"acked_seq":1}}"#
            case "realtime.tool_call": #"{"result":{"result":"Synthetic result","is_error":false}}"#
            default: #"{"result":{"status":"ended"}}"#
            }
            try await respondAfterHook(FedFrame(type: "call_frame", fields: [
                "effect": effect, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: replyOverride ?? Data(standardReply.utf8)))
        case .string("subscribe"):
            watchOpens += 1
            let id = try #require(frame.header["id"])
            try await respondAfterHook(FedFrame(type: "open", fields: ["id": id]))
        case .string("unsubscribe"):
            watchCancels += 1
            let id = try #require(frame.header["id"])
            try await enqueue(FedFrame(type: "end", fields: ["id": id, "reason": .string("unsubscribed")]))
        default:
            break
        }
    }

    private func respondAfterHook(_ reply: FedFrame) async throws {
        let hook = beforeReply
        beforeReply = nil
        try await hook?()
        try await enqueue(reply)
    }
}

private struct GeminiGateDialFactory: FedCandidateDialFactory {
    let peer: GeminiGatePeer

    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}
