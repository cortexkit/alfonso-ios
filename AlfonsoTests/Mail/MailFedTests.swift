import Foundation
import Network
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Runs the production tracked path over the transport, not just the driver's hands.
@MainActor
struct MailFedTests {
    @Test func aSessionThatClosesBeforeWritingMailDoesNotStartAnotherDial() async throws {
        let rig = try await TrackRig()
        defer { Task { await rig.manager.disconnect() } }
        await rig.manager.setBeforeTrackedSendForTesting { session in await session.disconnect() }
        let answer = await rig.commit()
        #expect(answer == .notSent)
        #expect(rig.dials.withLock { $0 } == 1)
        #expect(await rig.first.commits == 0)
        #expect(await rig.second.commits == 0)
    }

    @Test func aLostAnswerFromARealTrackedWriteIsNotNeverSentAndIsNotReplayed() async throws {
        let rig = try await TrackRig(loseAnswer: true)
        defer { Task { await rig.manager.disconnect() } }
        // The library looks for the answer on a new connection first, and gives up when its time for that is over. This computer never comes back.
        let time = Task {
            while !Task.isCancelled {
                if await rig.first.commits > 0 { rig.clock.advance(byMilliseconds: 1_000) }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { time.cancel() }
        let answer = await rig.commit()
        #expect(answer == .mayHaveArrived)
        #expect(rig.dials.withLock { $0 } == 1)
        #expect(await rig.first.commits == 1)
        #expect(await rig.second.commits == 0)
    }

    private struct TrackRig {
        let manager: FedManagementClient
        let first: TrackPeer
        let second: TrackPeer
        let serial: UInt64
        let params: [String: any Sendable]
        let dials: LockedValue<Int>
        let clock = FedFakeClock()

        init(loseAnswer: Bool = false) async throws {
            let body = try MailSamples.registry("commit-active")
            let first = TrackPeer(body: body, loseAnswer: loseAnswer)
            let second = TrackPeer(body: body, loseAnswer: false)
            let one = try await Self.session(first, clock: clock)
            let two = try await Self.session(second, clock: FedFakeClock())
            let dials = LockedValue(0)
            let manager = try FedManagementClient(computer: .init(peerPublicKeyHex: MailSamples.key, name: "Birch"),
                                                  account: FedSettings(), dialOverride: {
                dials.withLock { $0 += 1; return $0 == 1 } ? one : two
            })
            _ = try await manager.ensureClientForTesting()
            serial = try #require(manager.presenceSessionSerial())
            self.manager = manager
            self.first = first
            self.second = second
            self.dials = dials
            let recording = TestFolders.repository.appending(path: "Packages/SignedKit/bridge/fixtures/mail-page/mail-assignments-v1-lift/commit-active.json")
            let sample = try #require(RuleManagement.object(String(contentsOf: recording, encoding: .utf8)))
            let request = try #require(sample["request"] as? [String: any Sendable])
            params = try #require(request["params"] as? [String: any Sendable])
        }

        func commit() async -> MailPage.Answer {
            do {
                let answer = try await manager.callTracked(method: .mailCommit, params: params, module: "entorhinal", mailSession: serial) { $0 }
                return MailWire.answer(answer.body)
            } catch { return MailWire.answer(error) }
        }

        private static func session(_ peer: TrackPeer, clock: FedFakeClock) async throws -> SubcFedClient {
            let profile = try FedPeerProfile(peerIdentity: "mail-test", responderStaticPublicKey: Data(repeating: 7, count: 32),
                                            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
                                            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.10", port: 7700))])
            let network = FedObservedNetworkSnapshot(subnets: [try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24)])
            let session = SubcFedClient(profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
                                       stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: clock,
                                       dialFactory: TrackDial(peer: peer))
            try await session.connect()
            return session
        }
    }

    private struct TrackDial: FedCandidateDialFactory {
        let peer: TrackPeer
        func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
            let transport = try await GreetedTransport(to: peer)
            let engine = FedSessionEngine(deps: .init(transport: transport, store: context.stateStore, clock: context.clock,
                                                     localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
                                                     helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
            return FedDialedSession(engine: engine, transport: transport)
        }
    }

    private actor TrackPeer: FedSessionByteTransport {
        let wire = FedLoopbackByteTransport()
        let body: Data
        let loseAnswer: Bool
        let features: Set<String> = ["mgmt-v1", "effects-v1"]
        var greeted = false
        private(set) var commits = 0

        init(body: Data, loseAnswer: Bool) { self.body = body; self.loseAnswer = loseAnswer }

        func receive() async throws -> Data { try await wire.receive() }
        func close() async { await wire.close() }
        func send(_ bytes: Data) async throws {
            try await wire.send(bytes)
            let request = try FedFrameCodec.decode(bytes, negotiationComplete: greeted, negotiatedFeatures: features)
            let response: FedFrame
            switch request.knownType {
            case .hello:
                greeted = true
                response = FedHelloCodec.buildLocalHello(policy: try FedHelloPolicy(features: features.sorted()),
                    incarnation: "00000000-0000-4000-8000-0000000000aa", ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                    connectionAttemptID: String(repeating: "f", count: 32))
            case .catalog:
                response = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: try JSONSerialization.data(withJSONObject: [
                    "modules": [["module_id": "entorhinal", "management": ["operations": [["name": FedOperation.mailCommit.rawValue, "kind": "mutate"]]]]],
                ]))
            case .call:
                let fields = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
                try #require(fields["method"] as? String == FedOperation.mailCommit.rawValue)
                commits += 1
                if loseAnswer { await wire.close(); return }
                response = FedFrame(type: "call_frame", fields: ["effect": try #require(request.header["effect"]), "k": .string("response"),
                                    "binary": .boolean(false), "last": .boolean(true)], body: body)
            default: return
            }
            await wire.enqueueInbound(try FedFrameCodec.encode(response, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
        }
    }
}
