import Foundation
import CryptoKit
import Network
import SignedKit
import SubcFed
import Testing
@testable import Alfonso

/// A real SubcFed session whose peer returns the corpus reply as an ERROR frame.
actor StoreBusyPeer: FedSessionByteTransport {
    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var helloAnswered = false
    private var refusals: [Data]
    private var ids: [String] = []
    private var bodies: [Data] = []

    init(refusals: [Data]) { self.refusals = refusals }

    static func sampleReply() throws -> Data {
        let path = TestFolders.fixtures
            .appendingPathComponent("desktop-operator-v1/refused-store-busy.json")
        let sample = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
        return try JSONSerialization.data(withJSONObject: sample["reply"]!)
    }

    func messageIDs() -> [String] { ids }
    func callBodies() -> [Data] { bodies }
    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    /// The phone's client for this computer. Its first connection attempt waits
    /// until `reached` returns.
    func connect(reached: @escaping @Sendable () async -> Void = {},
                 backgroundTime: ChangeBackgroundTime = .live) async throws -> FedManagementClient {
        let profile = try FedPeerProfile(
            peerIdentity: "busy-peer", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(
                candidateID: "busy-lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: StoreBusyDialFactory(peer: self))
        try await session.connect()
        return try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "busy-peer"),
            account: FedSettings(), dialOverride: { await reached(); return session }, backgroundTime: backgroundTime)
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
                {"modules":[
                {"module_id":"prefrontal","management":{"operations":[{"name":"ask.persist_answer","kind":"mutate"}]}},
                {"module_id":"occipital","management":{"operations":[{"name":"session.enqueue_user_message","kind":"mutate"}]}},
                {"module_id":"claustrum","management":{"operations":[{"name":"secret.approve","kind":"mutate"}]}},
                {"module_id":"cingulate","management":{"operations":[{"name":"consent.answer","kind":"mutate"}]}},
                {"module_id":"insula","management":{"operations":[{"name":"usage.use_saved_reset","kind":"mutate"}]}},
                {"module_id":"basal","management":{"operations":[{"name":"flow.uninstall","kind":"mutate"}]}}
                ]}
                """.utf8))
        case .call:
            bodies.append(request.body)
            let head = try JSONSerialization.jsonObject(with: request.body) as! [String: Any]
            let params = head["params"] as! [String: Any]
            if let id = params["clientMessageId"] as? String { ids.append(id) }
            let refused = !refusals.isEmpty
            let body = refused ? refusals.removeFirst() : Data(#"{"result":{"ok":true}}"#.utf8)
            reply = FedFrame(type: "call_frame", fields: [
                "effect": request.header["effect"]!, "k": .string(refused ? "error" : "response"),
                "binary": .boolean(false), "last": .boolean(true),
            ], body: body)
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(
            reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}

private struct StoreBusyDialFactory: FedCandidateDialFactory {
    let peer: StoreBusyPeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}
