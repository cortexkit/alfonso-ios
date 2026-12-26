#if DEBUG
import Foundation
import Network
import Security
import SubcFed
import Synchronization

/// A paired computer whose byte transport stays in the app process. The live
/// management client still selects modules, checks their catalogue and decodes replies.
@MainActor
enum RouteWalkComputer {
    nonisolated static let key = String(repeating: "07", count: 32)

    static func makeEnvironment() -> AppEnvironment {
        do {
            let computer = PairedComputer(peerPublicKeyHex: key, name: "Studio")
            let profile = try FedPeerProfile(
                peerIdentity: "route-walk", responderStaticPublicKey: Data(repeating: 7, count: 32),
                enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
                candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "fixture", host: "192.168.1.10", port: 9))])
            let network = FedObservedNetworkSnapshot(subnets: [
                try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
            ])
            let client = try FedManagementClient(computer: computer, account: FedSettings(), dialOverride: {
                let session = SubcFedClient(
                    profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
                    stateStore: FedMemoryStateStore(), observedNetwork: { network }, dialFactory: DialFactory())
                try await session.connect()
                return session
            })
            let environment = AppEnvironment(managementClient: client, transportDescription: "fixtures (route walk)",
                                  enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                  localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                                  pairingStateStore: InMemoryPairingStateStore(paired: true),
                                  computerClients: [.init(computer: computer, client: client)])
            let keyStore = SecretPhoneKeyStore(keychain: MemoryKeys(), maker: FixtureApprovalKeyMaker(),
                derivePublicKey: { try? SecretSoftwareSigner(seed: $0).publicKeyX963() })
            environment.routeWalkSecretSession = { fixtureClient in
                SecretVaultSession(client: fixtureClient, keyStore: keyStore, deviceFingerprint: { nil },
                                   pairedComputers: { [computer] })
            }
            return environment
        } catch {
            preconditionFailure("Could not construct the route-walk computer: \(error)")
        }
    }

    private final class MemoryKeys: SecretKeychain {
        private let values = Mutex<[String: Data]>([:])

        func read(service: String, account: String) throws(SecretFault) -> Data? {
            values.withLock { $0[service + "/" + account] }
        }

        func addIfAbsent(_ data: Data, service: String, account: String) -> OSStatus {
            values.withLock {
                let key = service + "/" + account
                guard $0[key] == nil else { return errSecDuplicateItem }
                $0[key] = data
                return errSecSuccess
            }
        }
    }

    private struct FixtureApprovalKeyMaker: SecretApprovalKeyMaker {
        func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
            let seed = Data(repeating: 7, count: 32)
            return (seed, try SecretSoftwareSigner(seed: seed).publicKeyX963())
        }

        func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner {
            ReadOnlyApprovalKey(publicKey: publicKey)
        }
    }

    private struct ReadOnlyApprovalKey: SecretApprovalSigner {
        let publicKey: Data
        func publicKeyX963() throws(SecretFault) -> Data { publicKey }
        func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
            throw .signingKeyUnavailable(.unavailableOnSimulator)
        }
    }

    private struct DialFactory: FedCandidateDialFactory {
        func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
            let peer = Peer()
            let engine = FedSessionEngine(deps: .init(
                transport: peer, store: context.stateStore, clock: context.clock,
                localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
                helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
            return FedDialedSession(engine: engine, transport: peer)
        }
    }

    private actor Peer: FedSessionByteTransport {
        private let wire = FedLoopbackByteTransport()
        private let features: Set<String> = ["mgmt-v1", "effects-v1", "subscribe-v1"]
        private var hasGreeted = false
        private var phoneHasGreeted = false
        private let replies = Replies()

        /// A computer greets first, right behind the handshake, and the phone answers.
        func receive() async throws -> Data {
            if !hasGreeted {
                hasGreeted = true
                var fields = FedHelloCodec.buildLocalHello(
                    policy: try FedHelloPolicy(features: features.sorted()),
                    incarnation: "00000000-0000-4000-8000-0000000000aa", ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                    connectionAttemptID: String(repeating: "f", count: 32)).header.dictionary
                fields["max_subscriptions"] = .integer(16)
                await wire.enqueueInbound(try FedFrameCodec.encode(FedFrame(header: FedJSONObject(fields)),
                                                                   negotiationComplete: false, negotiatedFeatures: features))
            }
            return try await wire.receive()
        }
        func close() async { await wire.close() }

        func send(_ bytes: Data) async throws {
            let frame = try FedFrameCodec.decode(bytes, negotiationComplete: phoneHasGreeted, negotiatedFeatures: features)
            if let answers = try Self.subscriptionAnswers(to: frame) {
                for answer in answers {
                    await wire.enqueueInbound(try FedFrameCodec.encode(answer, negotiationComplete: true, negotiatedFeatures: features))
                }
                return
            }
            let response: FedFrame
            switch frame.knownType {
            case .hello:
                phoneHasGreeted = true
                return
            case .catalog:
                response = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: try Replies.catalog())
            case .call:
                guard let object = try JSONSerialization.jsonObject(with: frame.body) as? [String: Any],
                      let method = object["method"] as? String, let effect = frame.header["effect"] else {
                    throw URLError(.cannotParseResponse)
                }
                let rawParams = object["params"] as? [String: Any] ?? [:]
                // The fixture reads use scalar params. Everything else is unneeded by these canned replies.
                let params: [String: any Sendable] = rawParams.compactMapValues { value in
                    if let text = value as? String { return text }
                    if let number = value as? Int { return number }
                    return nil
                }
                let body: Data
                do {
                    let reply = try await replies.call(method, params: params)
                    body = Data("{\"result\":".utf8) + reply + Data("}".utf8)
                } catch let error as ManagementCallError {
                    body = try JSONSerialization.data(withJSONObject: ["error": [
                        "code": error.code ?? "fixture", "message": error.message,
                    ]])
                } catch {
                    body = Data(#"{"error":{"code":"fixture","message":"No fixture reply"}}"#.utf8)
                }
                response = FedFrame(type: "call_frame", fields: ["effect": effect, "k": .string("response"),
                    "binary": .boolean(false), "last": .boolean(true)], body: body)
            default:
                return
            }
            await wire.enqueueInbound(try FedFrameCodec.encode(response, negotiationComplete: true, negotiatedFeatures: features))
        }

        /// The frames that answer the opening or the closing of a watch, or
        /// nil for a frame about something else.
        private static func subscriptionAnswers(to frame: FedFrame) throws -> [FedFrame]? {
            guard let id = frame.header["id"] else { return nil }
            switch frame.header["type"] {
            case .string("subscribe"):
                guard frame.header["op"] == .string(Replies.chatWatch.rawValue) else {
                    return [FedFrame(type: "end", fields: ["id": id, "reason": .string(ManagementWatchEnd.notExposed)])]
                }
                let params = try JSONSerialization.jsonObject(with: frame.body) as? [String: Any]
                return [FedFrame(type: "open", fields: ["id": id]),
                        FedFrame(type: "notice", fields: ["id": id],
                                 body: try ChatSideLaunchFixture.Client.list.opening(view: params?["view"] as? String))]
            case .string("unsubscribe"):
                return [FedFrame(type: "end", fields: ["id": id, "reason": .string(ManagementWatchEnd.unsubscribed)])]
            default:
                return nil
            }
        }
    }

    private struct Replies: Sendable {
        /// The one watch this computer serves, which opens with a chat.
        static let chatWatch = FedOperation.sessionChatWatch

        private let demo = FixtureManagementClient(liveDemo: true)
        private let consent = ElicitationFixtureClient()
        private let graph = WorkGraphFixtureComputer(.graph(count: 12))
        private let chat = ChatSideLaunchFixture.Client(state: .short)
        private let flows = MenuPagesLaunchFixture.Client(state: .flows, minimum: false)

        private static let operations: [FedOperation] = [
            .agentFleetIdentity, .fleetStatus, .agentSessions, .askListPendingForUser, .askGet, .artifactStat,
            .consentGet, .consentListPending, .roomsListForUser, .roomsReadForUser,
            .workGraph, chatWatch, .sessionDataRead, .usageCacheSteps, .usageStepsRead, .peerThread,
            .flowOverview, .usageGet, .secretHome, .secretPhoneKeysRegister, .secretList,
        ]

        static func catalog() throws -> Data {
            let modules = Dictionary(grouping: operations) { operation in
                if operation == chatWatch { return ModuleRoutedClient.sessionReaderModule }
                return FedManagementClient.moduleSource(for: operation.rawValue).moduleID
            }
            return try JSONSerialization.data(withJSONObject: ["modules": modules.map { module, methods in
                ["module_id": module, "management": ["operations": methods.map { operation in
                    var entry = ["name": operation.rawValue, "kind": operation == .secretPhoneKeysRegister ? "mutate" : "query"]
                    if operation == chatWatch { entry["delivery"] = "watch" }
                    return entry
                }]]
            }])
        }

        func call(_ method: String, params: [String: any Sendable]) async throws -> Data {
            switch FedOperation(rawValue: method) {
            case .consentGet, .consentListPending: return try await consent.call(method: method, params: params)
            case .workGraph: return try await graph.call(method: method, params: params)
            case .sessionDataRead, .usageCacheSteps, .usageStepsRead, .peerThread:
                return try await chat.call(method: method, params: params)
            case .flowOverview: return try await flows.call(method: method, params: params)
            case .usageGet:
                return Data(#"[{"provider":"codex","account":"reports@example.com","usage":{"primary":{"usedPercent":37.5,"windowKind":"five_hour"}}}]"#.utf8)
            case .secretHome:
                let member = SecretVaultMembers.memberID(computerID: RouteWalkComputer.key)
                return try JSONSerialization.data(withJSONObject: ["home": true, "home_member_id": member as Any])
            case .secretPhoneKeysRegister:
                return Data(#"{"status":"stored"}"#.utf8)
            case .secretList:
                return Data(#"{"secrets":[{"name":"Reports API","kind":"agent_api_key","incarnation":"01ARZ3NDEKTSV4RRFFQ69G5FAV","state":"active","host":"reports.example.com","location":"header:Authorization","grants":[]}]}"#.utf8)
            default:
                return try await demo.call(method: method, params: params)
            }
        }
    }
}
#endif
