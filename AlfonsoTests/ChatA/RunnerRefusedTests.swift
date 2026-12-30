import CryptoKit
import Foundation
import Network
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum RunnerRefusedSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-runner-refused-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func failure(_ name: String) throws -> FedFailure {
        struct Refusal: Decodable {
            let code: String
            let message: String
            let detail: FedJSONValue?
        }
        let refusal = try JSONDecoder().decode(Refusal.self, from: data(name))
        return .moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail)
    }
}

@MainActor
@Suite(.serialized)
struct RunnerRefusedTests {
    @Test func accountWaitSamplesArePinned() throws {
        let sums = try AccountWaitSamples.data("SHA256SUMS")
        #expect(RunnerRefusedSamples.digest(sums) == "5757ee61ba49cc79a4be9517d20463f3d15eee0e1c000f832428064114bde7b8")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 17)
        var names: Set<String> = ["README.md", "SHA256SUMS"]
        for line in lines {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            names.insert(name)
            #expect(RunnerRefusedSamples.digest(try AccountWaitSamples.data(name)) == String(parts[0]))
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: AccountWaitSamples.folder.path)) == names)
    }

    @Test func everySampleIsPinned() throws {
        let sums = try RunnerRefusedSamples.data("SHA256SUMS")
        #expect(RunnerRefusedSamples.digest(sums) == "27be2819cbaabdf29df5bebe69c289449e428429aee2386b3af3cd52e5ccf03e")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 21)
        var names: Set<String> = ["README.md", "SHA256SUMS"]
        for line in lines {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            names.insert(name)
            #expect(RunnerRefusedSamples.digest(try RunnerRefusedSamples.data(name)) == String(parts[0]))
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: RunnerRefusedSamples.folder.path)) == names)
    }
}

/// Replays a captured refusal through the ERROR-frame decoder.
private actor RunnerRefusedPeer: FedSessionByteTransport {
    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var helloAnswered = false
    private var refusal: Data?
    private var ids: [String] = []

    init(refusal: Data) { self.refusal = refusal }
    func messageIDs() -> [String] { ids }
    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    func connect() async throws -> FedManagementClient {
        let profile = try FedPeerProfile(
            peerIdentity: "recovering-peer", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(
                candidateID: "recovering-lan", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: RunnerRefusedDialFactory(peer: self))
        try await session.connect()
        return try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "recovering-peer"),
            account: FedSettings(), dialOverride: { session })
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
                {"modules":[{"module_id":"occipital","management":{"operations":[
                {"name":"session.enqueue_user_message","kind":"mutate"}]}}]}
                """.utf8))
        case .call:
            let head = try JSONSerialization.jsonObject(with: request.body) as! [String: Any]
            let params = head["params"] as! [String: Any]
            if let id = params["clientMessageId"] as? String { ids.append(id) }
            let refused = refusal != nil
            let body = try refusal ?? RunnerRefusedSamples.data("03-send-again-same-id.json")
            refusal = nil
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

private struct RunnerRefusedDialFactory: FedCandidateDialFactory {
    let peer: RunnerRefusedPeer
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}

@MainActor
extension RunnerRefusedTests {
    @Test(arguments: ["04-selection-final.json", "08-unknown-routing-code-final.json"])
    func v2FinalSamplesStayRefusedThroughTheProductionSendDecoder(_ sample: String) async throws {
        let peer = RunnerRefusedPeer(refusal: try AccountWaitSamples.data(sample))
        let manager = try await peer.connect()
        await manager.reach()
        let computer = try #require(manager.computerID)
        let rig = SendingRig()
        rig.computers.follow([manager])
        let chat = SendingRules.Address(computer: computer, harness: "opencode", session: "s")
        let letter = SendingRules.Letter(id: OutboxDriver.newID(), to: .chat(chat: chat, mode: .steer),
            text: "A final refusal must stay manual", files: [], written: TurnedClock.begin)
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        let message = try #require(rig.driver.message(letter.id))
        let trouble = try #require(message.trouble())
        #expect(trouble.isStopped && !trouble.mayHaveArrived)
        #expect(trouble.offers(.edit) && trouble.offers(.delete) && !trouble.offers(.tryNow))
        let raw = try JSONDecoder().decode([String: FedJSONValue].self, from: AccountWaitSamples.data(sample))
        if case let .string(peerSentence)? = raw["message"], !peerSentence.isEmpty {
            #expect(!trouble.line.contains(peerSentence))
        }
        rig.clock.turn(by: 60_000)
        await WatchTestSupport.settle()
        #expect(await peer.messageIDs() == [letter.id])
        await manager.disconnect()
    }
}
