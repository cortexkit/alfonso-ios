import Foundation
import Network
import Testing
import UIKit
@testable import Alfonso
@testable import SubcFed

private struct ProofPeerTransport: FedSessionByteTransport {
    let wire: FedLoopbackByteTransport
    let connection: Int
    let peer: ProofLoopbackPeer

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func send(_ data: Data) async throws { try await peer.receiveFromClient(data, connection: connection, wire: wire) }
}

private struct ProofDialFactory: FedCandidateDialFactory {
    let peer: ProofLoopbackPeer
    let wire: FedLoopbackByteTransport
    let connection: Int

    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = ProofPeerTransport(wire: wire, connection: connection, peer: peer)
        let greeted = try await GreetedTransport(to: transport)
        let engine = FedSessionEngine(deps: .init(
            transport: greeted, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: greeted)
    }
}

/// In-memory peer speaking hello, catalog and calls, with a separate connection
/// and per-session answers so tests can dial, drop and dial again. It offers no
/// agent list until `offerFleet`, and then only to sessions that begin later.
actor ProofLoopbackPeer {
    struct ProofCall: Equatable, Sendable {
        let connection: Int
        let module: String?
        let method: String
        let paramsEmpty: Bool
    }

    private struct Connection {
        let wire: FedLoopbackByteTransport
        var helloAnswered = false
        var callIndex = 0
    }

    private let offersOwnProof: Bool
    private let byConnection: [Int: [Data]]
    private let fallback: Data
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var connections: [Int: Connection] = [:]
    private var proofCalls: [ProofCall] = []
    private var offersFleet = false
    private var served: [String: (module: String, reply: Data)] = [:]
    private var gone = 0

    init(offersOwnProof: Bool, byConnection: [Int: [Data]], fallback: Data) {
        self.offersOwnProof = offersOwnProof
        self.byConnection = byConnection
        self.fallback = fallback
    }

    func proofCallList() -> [ProofCall] { proofCalls }
    func offerFleet() { offersFleet = true }
    /// Offers this read to the sessions that begin later, always with this answer.
    func serve(_ operation: FedOperation, of module: String, reply: Data) { served[operation.rawValue] = (module, reply) }

    /// Ends the newest session with this code, and says nothing more on it.
    func sayGoodbye(_ code: String) async throws {
        guard let id = connections.keys.max(), let connection = connections.removeValue(forKey: id) else { return }
        gone += 1
        let bye = FedFrame(type: "bye", fields: ["code": .string(code)], body: Data())
        await connection.wire.enqueueInbound(
            try FedFrameCodec.encode(bye, negotiationComplete: true, negotiatedFeatures: features))
    }

    private func registerConnection() -> (Int, FedLoopbackByteTransport) {
        let id = connections.count + gone + 1
        let wire = FedLoopbackByteTransport()
        connections[id] = Connection(wire: wire)
        return (id, wire)
    }

    nonisolated func openSession() async throws -> SubcFedClient {
        let (id, wire) = await registerConnection()
        let profile = try FedPeerProfile(
            peerIdentity: "own-proof-loopback", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan-proof", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network },
            dialFactory: ProofDialFactory(peer: self, wire: wire, connection: id))
        try await session.connect()
        return session
    }

    func receiveFromClient(_ bytes: Data, connection: Int, wire: FedLoopbackByteTransport) async throws {
        guard var state = connections[connection] else { return }
        let request = try FedFrameCodec.decode(
            bytes, negotiationComplete: state.helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            state.helloAnswered = true
            connections[connection] = state
            reply = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            let operations: [[String: Any]] = offersOwnProof
                ? [["name": FedOperation.ownProofRead.rawValue, "kind": "query"]]
                : [["name": FedOperation.presenceRequestStatus.rawValue, "kind": "query"]]
            var modules: [[String: Any]] = [["module_id": "callosum", "management": ["operations": operations]]]
            if offersFleet {
                for (module, method) in [("entorhinal", FedOperation.agentFleetIdentity), ("prefrontal", .fleetStatus)] {
                    modules.append(["module_id": module, "management": [
                        "operations": [["name": method.rawValue, "kind": "query"]],
                    ]])
                }
            }
            for (module, methods) in Dictionary(grouping: served.keys, by: { served[$0]!.module }) {
                modules.append(["module_id": module, "management": ["operations": methods.map { ["name": $0, "kind": "query"] }]])
            }
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)],
                body: try JSONSerialization.data(withJSONObject: ["modules": modules]))
        case .call:
            guard let object = try JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let method = object["method"] as? String,
                  let params = object["params"] as? [String: Any],
                  let effectField = request.header["effect"] else { return }
            if method == FedOperation.ownProofRead.rawValue {
                let moduleName: String?
                if case let .string(text)? = request.header["module"] { moduleName = text } else { moduleName = nil }
                proofCalls.append(ProofCall(connection: connection, module: moduleName,
                    method: method, paramsEmpty: params.isEmpty))
            }
            let body: Data
            if let answer = served[method] {
                body = answer.reply
            } else if method == FedOperation.agentFleetIdentity.rawValue || method == FedOperation.fleetStatus.rawValue {
                let served = try FleetStatusSamples.object(
                    method == FedOperation.agentFleetIdentity.rawValue ? "entorhinal-served" : "core-served")
                body = try FleetStatusSamples.data(served[params["token"] == nil ? "full" : "unchanged"]!)
            } else {
                let list = byConnection[connection] ?? []
                body = list.indices.contains(state.callIndex) ? list[state.callIndex] : fallback
                state.callIndex += 1
                connections[connection] = state
            }
            reply = FedFrame(type: "call_frame", fields: [
                "effect": effectField, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: body)
        default:
            return
        }
        let encoded = try FedFrameCodec.encode(
            reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features)
        await wire.enqueueInbound(encoded)
    }
}
