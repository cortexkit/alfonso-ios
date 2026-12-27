import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

actor SealedSecurityClient: ManagementClient {
    private var card: Data
    private var list = ConsentFixture.list([])
    private let reply: Data
    private var busyRemaining: Int
    private let retryAfterMs: UInt64
    private(set) var requests: [Data] = []

    init(card: Data, busy: Int = 0, retryAfterMs: UInt64 = 1_000) throws {
        self.card = card
        busyRemaining = busy
        self.retryAfterMs = retryAfterMs
        var answered = try #require(JSONSerialization.jsonObject(with: card) as? [String: Any])
        answered["state"] = "answered"
        answered["answeredChoiceId"] = "allow_once"
        answered["input_supplied"] = true
        reply = ConsentFixture.data(["ok": true, "elicitation": answered])
    }

    /// What the computer says of the request from now on.
    func serve(_ card: Data) { self.card = card }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == "consent.get" { return card }
        if method == "consent.list_pending" { return list }
        return try await callTracked(method: method, params: params).body
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        requests.append(try #require(SecretCanonicalJSON.encode(params)))
        if busyRemaining > 0 {
            busyRemaining -= 1
            let source = FedManagementClient.moduleSource(for: method)
            throw ManagementTrackedCallError(effect: nil, underlying: source.attributing(FedFailure.moduleError(
                code: "store_busy", message: "untrusted server wording",
                detail: .object(["retry_after_ms": .integer(retryAfterMs)]))))
        }
        return ManagementTrackedReply(body: reply, effect: nil)
    }
}

/// A real SubcFed connection records whether a consent frame left the phone.
actor SealedDispatchPeer: FedSessionByteTransport {
    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var helloAnswered = false
    private(set) var answerFrames = 0

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    func session() async throws -> SubcFedClient {
        let profile = try FedPeerProfile(
            peerIdentity: "sealed-test-peer", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(
                candidateID: "sealed-lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let client = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: SealedDispatchDialFactory(peer: self))
        try await client.connect()
        return client
    }

    func send(_ bytes: Data) async throws {
        try await wire.send(bytes)
        let request = try FedFrameCodec.decode(bytes, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered = true
            reply = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: Data("""
                {"modules":[{"module_id":"cingulate","management":{"operations":[
                {"name":"consent.answer","kind":"mutate"},{"name":"consent.get","kind":"query"}]}}]}
                """.utf8))
        case .call:
            let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            let params = try #require(body["params"] as? [String: Any])
            if params["inputs"] != nil { answerFrames += 1 }
            let effect = try #require(request.header["effect"])
            reply = FedFrame(type: "call_frame", fields: [
                "effect": effect, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: Data(#"{"result":{"ok":true}}"#.utf8))
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(
            reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}

private struct SealedDispatchDialFactory: FedCandidateDialFactory {
    let peer: SealedDispatchPeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}
