import Foundation
import Network
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Which module each operation is addressed to.
///
/// A peer's exposure is granted per (module, operation), so an operation served
/// by a module other than the executive one must be addressed there. Getting it
/// wrong fails the catalog lookup LOCALLY — no call reaches the daemon, nothing
/// appears in the host's audit log, and the surface reports the operation as
/// unavailable while the grant is present and correct. That combination reads
/// like a missing permission, which is the one explanation the evidence rules
/// out.
struct ModuleRoutingTests {

    @Test func fleetIdentityRoutesToEntorhinalWhileResidenceStaysOnCore() {
        #expect(FedManagementClient.moduleOverrides[FedOperation.agentFleetIdentity.rawValue] == "entorhinal")
        #expect(FedManagementClient.moduleOverrides[FedOperation.fleetStatus.rawValue] == nil)
    }

    @Test func avatarReadRoutesOnlyToEntorhinal() {
        #expect(FedManagementClient.moduleOverrides[FedOperation.agentAvatarRead.rawValue] == "entorhinal")
    }

    @Test(arguments: [FedOperation.catalogInstalled, .catalogInstalledWatch, .projectKinds, .projectGetDomain])
    func catalogReadsRouteToEntorhinal(_ operation: FedOperation) {
        #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "entorhinal")
        #expect(!operation.isMutation)
        #expect(operation.schedulesAsRead == (operation != .catalogInstalledWatch))
    }

    @Test func catalogReviewRoutesAreIdentityFreeAndApplyAloneIsAWrite() {
        let operations: Set<FedOperation> = [
            .catalogReviewPrepare, .catalogReviewGet, .catalogReviewSource,
            .catalogReviewCompare, .catalogReviewPickedGrants, .catalogReviewApplyChecked, .catalogReviewStatus,
        ]
        #expect(Set(FedOperation.allCases.filter { $0.rawValue.hasPrefix("catalog.review_") }) == operations)
        #expect(CatalogComputerWire.verbatim == Set((operations + [.catalogInstalled, .catalogInstalledWatch, .catalogAutoUpdatesSet]).map(\.rawValue)))
        for operation in operations {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "entorhinal")
            #expect(CatalogComputerWire.identityFree.contains(operation.rawValue))
            #expect(operation.isMutation == (operation == .catalogReviewApplyChecked))
            #expect(operation.schedulesAsRead == (operation != .catalogReviewApplyChecked))
        }
    }

    @Test func keyDepositTravelsAsATrackedVaultMutationWithoutIdentityFields() async throws {
        #expect(FedOperation.keyDeposit.isMutation)
        #expect(!FedOperation.keyDeposit.schedulesAsRead)
        let peer = KeyDepositRoutePeer()
        let manager = try await peer.connect()
        let client = KeyDepositClient(management: manager)
        let target = try SecretDepositTarget(.init(memberID: "fed-computer:00000000000000000000000000000011", keys: [
            .init(state: "current", keyID: "0123456789abcdef", publicKey: Data(repeating: 3, count: 32)),
        ]))
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        let prepared = try SealedKey.prepare(target: target, provider: "openai", label: "work",
                                                     connectRef: "review:1", material: .apiKey("invented"), sender: sender)
        let result = await client.deposit(prepared, dispatchAllowed: { true })
        #expect(result == .saved(id: "receipt/Example"))
        #expect(await peer.calls == [.init(
            module: "claustrum", method: "key.deposit",
            keys: ["deposit_id", "member_id", "provider", "label", "connect_ref", "enc_b64url", "ciphertext_b64url"]
        )])

        let allowed = LockedValue(true)
        let next = try SealedKey.prepare(target: target, provider: "openai", label: nil, connectRef: "review:1",
                                                 material: .apiKey("invented"), sender: sender)
        await manager.setBeforeTrackedSendForTesting { _ in allowed.withLock { $0 = false } }
        let veto = await client.deposit(next, dispatchAllowed: { allowed.withLock { $0 } })
        #expect(veto == .notSent)
        #expect(await peer.calls.count == 1)
        await manager.disconnect()
    }

    @Test func keyDepositUnwrapsWithoutRenamingResultFields() throws {
        let body = Data(#"{"result":{"id":"example","incarnation":"fixture","extra_key":true}}"#.utf8)
        let unwrapped = try FedManagementClient.decodeReply(body: body, method: FedOperation.keyDeposit.rawValue)
        let fields = try #require(JSONSerialization.jsonObject(with: unwrapped) as? [String: Any])
        #expect(Set(fields.keys) == ["id", "incarnation", "extra_key"])
    }

    @Test(arguments: [FedOperation.projectSetDomain, .projectSetPack, .projectClearPack, .projectPackChangePreview])
    func projectSettingsRouteToEntorhinalWithCamelizedReplies(_ operation: FedOperation) {
        let method = operation.rawValue
        #expect(FedManagementClient.moduleOverrides[method] == "entorhinal")
        #expect(CatalogComputerWire.identityFree.contains(method))
        #expect(!CatalogComputerWire.verbatim.contains(method))
        #expect(!FedManagementClient.verbatimReplyOperations.contains(method))
        #expect(operation.isMutation == (operation != .projectPackChangePreview))
        #expect(operation.schedulesAsRead == (operation == .projectPackChangePreview))
    }

    /// The shared rules look for the keys that a computer gives its answer. With camelized keys they would miss parts of it without a word.
    /// The rules for folders aren't here: they know the camelized names.
    @Test func theSharedRulesReadAnswersWithTheKeysOfTheComputer() throws {
        let methods = [CatalogRules.Operation.installed, .autoUpdatesSet, .reviewPrepare, .reviewGet, .reviewStatus, .reviewApplyChecked,
                       .reviewPickedGrants, .reviewSource, .reviewCompare].map(\.wireName)
            + [AutomationReviewRules.Operation.status, .resume].map(\.wireName) + [HistoryRules.Operation.history, .delete].map(\.wireName)
            + [PermissionRules.Operation.listAll.wireName, FedOperation.restoreRead.rawValue, FedOperation.restoreTodoSet.rawValue]
        for method in methods {
            let answer = try FedManagementClient.decodeReply(body: Data(#"{"result":{"used_by":{"agent_id":"a"}}}"#.utf8), method: method)
            #expect(String(decoding: answer, as: UTF8.self).contains(#""used_by":{"agent_id":"a"}"#), "\(method)")
        }
        #expect(FedManagementClient.keepsServedKeys(CatalogRules.Operation.installedWatch.wireName))
    }

    /// An override exists only for an operation this app actually calls.
    ///
    /// A redirect whose operation has no caller is not harmless: it points at a
    /// module the peer may no longer be granted on, and it reads as current to
    /// whoever adds the first caller — who would then debug a grant that was
    /// withdrawn rather than a route that expired.
    ///
    /// Scans the app's own sources because the map cannot see its callers, and a
    /// unit test that only reads the map proves the entry is well-formed rather
    /// than warranted.
    @Test func everyOverrideNamesAnOperationTheAppCalls() throws {
        let root = TestFolders.repository
            .appendingPathComponent("Alfonso")
        let sources = FileManager.default
            .enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" } ?? []
        // The scan must reach real files, or every assertion below passes over
        // nothing.
        #expect(sources.count > 20, "the source scan found \(sources.count) files")
        let references = try FedOperationVocabularyTestsHelpers.references(in: sources)
        // These calls are dispatched by operation lists or by the shared rules, not by a dedicated call site.
        let ordered = Set([PermissionRules.Operation.listAll, .revoke].map(\.wireName) + [HistoryRules.Operation.history, .delete].map(\.wireName)
            + [FolderRules.Operation.enumerate, .approveRootConfirmed, .approveWorkspaceRootConfirmed].map(\.wireName)
            + [CatalogRules.Operation.installed, .installedWatch, .autoUpdatesSet, .reviewPrepare, .reviewGet, .reviewStatus, .reviewApplyChecked,
               .reviewPickedGrants, .reviewSource, .reviewCompare].map(\.wireName) + MailWire.registry.map(\.rawValue)
           + (BotLinksWire.changes + BotLinksWire.reads).map(\.rawValue))

        for (method, moduleID) in FedManagementClient.moduleOverrides {
            let operation = try #require(FedOperation.allCases.first { $0.rawValue == method })
            // Count vocabulary references: each routed operation must appear in
            // both the override map and a call site, rejecting stale overrides.
            #expect(references[String(describing: operation), default: 0] >= 2 || ordered.contains(method), """
                \(method) is routed to \(moduleID) and nothing calls it — remove \
                the override rather than leaving a route to a module this device \
                may no longer be granted on
                """)
        }
    }

    /// Operations the app calls are addressed to the executive module.
    ///
    /// Paired with the check above so neither passes vacuously: a map that
    /// redirected everything would satisfy that one and fail this.
    @Test func everyOtherOperationFallsThroughToTheExecutiveModule() {
        for method in [
            "ask.list_pending_for_user",
            "ask.persist_answer",
            "board.state",
            "rooms.list_for_user",
            "agent.details",
            "athena.list_consults",
        ] {
            #expect(FedManagementClient.moduleOverrides[method] == nil,
                    "\(method) is served by the executive module and must not be redirected")
        }
    }

    @Test func consentOperationsRouteToCingulate() {
        for operation in [FedOperation.consentListPending, .consentGet, .consentAnswer, .consentWatchPending, .consentPreviewOpen,
                          .consentPickedGrants, .consentHistory, .consentHistoryDelete] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "cingulate")
        }
    }

    @Test func consentRequestsNeverAcquireChatFields() throws {
        let operations = FedOperation.allCases.filter { CingulateWire.operations.contains($0.rawValue) }
        try #require(Set(operations) == [.consentListPending, .consentGet, .consentWatchPending, .consentAnswer, .consentPreviewOpen,
                                       .consentPickedGrants, .consentHistory, .consentHistoryDelete, .permissionsPrepare, .fleetRecordPublish])
        #expect(operations.count == CingulateWire.operations.count)
        #expect(FedOperation.allCases.allSatisfy { !$0.rawValue.hasPrefix("consent.") || operations.contains($0) })
        for operation in operations {
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
            var explicit: [String: any Sendable] = ["clientFeatures": ["option-group"]]
            switch operation {
            case .consentListPending:
                explicit["if_revision"] = "r1"
                explicit["continuation"] = ["next_key": "unchanged"]
            case .consentGet, .consentPreviewOpen:
                explicit["elicitationId"] = "el_example"
            case .consentPickedGrants:
                // The sections' keys and the options' ids are the filer's own words.
                explicit["elicitationId"] = "el_example"
                explicit["picksDigest"] = "picks-1"
                explicit["selections"] = ["some_section": ["some_option"]]
            case .consentAnswer:
                explicit["elicitationId"] = "el_example"
                explicit["choiceId"] = "allow"
                explicit["expectedRound"] = 2
                explicit["userPresence"] = "verified"
                explicit["previewChallenge"] = String(repeating: "ab", count: 32)
            case .permissionsPrepare:
                explicit["targets"] = [["id": "grant-1", "record_digest": String(repeating: "ab", count: 32)]]
            case .fleetRecordPublish:
                // The plugins' ids are keys here.
                explicit["subject_names"] = ["connection:gmail-1": "Gmail"]
            default: break
            }
            let body = try FedManagementClient.wireParams(explicit, harness: "unused", sessionID: "unused",
                                                          callerDirectory: "/unused", method: operation.rawValue).jsonData()
            let sent = try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
            #expect(sent == explicit as NSDictionary, "\(operation)")
        }
    }

    /// No override names the executive module, which is already the default.
    ///
    /// An override pointing there would be a redirect to where the call was
    /// going anyway — a no-op shaped like a routing decision, which reads as
    /// deliberate and does nothing.
    ///
    /// This does NOT check that the module exists or that this device is granted
    /// on it. A misspelled module name passes here and fails on the wire, so the
    /// spelling is only established by driving the call.
    @Test func noOverrideNamesTheExecutiveModule() {
        for (method, moduleID) in FedManagementClient.moduleOverrides {
            #expect(moduleID != FedManagementClient.moduleID,
                    "\(method) is redirected to \(moduleID), which is the default target anyway")
        }
    }
}

extension ModuleRoutingTests {
    @Test(arguments: [
        "session.chat_watch", "session.chat_read", "session.media", "session.transcript_page", "session.details",
        "session.enqueue_user_message", "session.stop",
    ])
    func anUngrantedChatOperationNeverFallsThroughToPrefrontal(_ method: String) async throws {
        let probe = ChatFallbackProbe()
        let reader = ModuleRoutedClient(base: probe, module: "occipital", operations: [])
        await #expect(throws: (any Error).self) { _ = try await reader.call(method: method, params: [:]) }
        await #expect(throws: (any Error).self) { _ = try await reader.callTracked(method: method, params: [:]) }
        await #expect(throws: (any Error).self) { _ = try await reader.watch(method: method, params: [:]) }
        #expect(await reader.isOperationAvailable(method) == false)
        #expect(await probe.calls.isEmpty)
    }

    @Test func aCallsDetailComesFromOccipital() async throws {
        let probe = ChatFallbackProbe()
        let reader = try #require(ModuleRoutedClient.sessionReader(over: probe))
        _ = try await reader.call(method: "session.tool_detail", params: ["session": "s"])
        #expect(await probe.calls == [.init(method: "session.tool_detail", module: "occipital")])
    }

    /// A call's page reads its detail through the chat's own route, from
    /// Occipital.
    @MainActor @Test func aBoundOccipitalHeadReadsACallsDetailFromOccipital() async throws {
        let probe = ChatFallbackProbe()
        let binding = SessionRouteBinding(computer: 0, harness: "broca", session: "s", route: .occipital)
        let reader = binding.reader(over: probe)
        #expect(await reader.isOperationAvailable("session.tool_detail"))
        _ = try await reader.call(method: "session.tool_detail", params: ["session": "s"])
        let calls = await probe.calls
        #expect(calls.map(\.method) == ["session.tool_detail", "session.tool_detail"])
        #expect(calls.allSatisfy { $0.module == "occipital" })
    }
}

private actor ChatFallbackProbe: ModuleRoutingClient {
    struct Call: Equatable, Sendable { let method: String; let module: String }
    private(set) var calls: [Call] = []
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await call(method: method, params: params,
            module: FedManagementClient.moduleOverrides[method] ?? FedManagementClient.moduleID)
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        calls.append(.init(method: method, module: module))
        return Data("{}".utf8)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        calls.append(.init(method: method, module: module))
        throw ManagementCallError(message: "No fixture watch")
    }
    func isOperationAvailable(_ method: String) async -> Bool {
        calls.append(.init(method: method, module: FedManagementClient.moduleID))
        return true
    }
    func isOperationAvailable(_ method: String, module: String) async -> Bool {
        calls.append(.init(method: method, module: module))
        return true
    }
}

private actor KeyDepositRoutePeer: FedSessionByteTransport {
    struct Call: Equatable, Sendable {
        let module: String?
        let method: String
        let keys: Set<String>
    }

    private struct InvalidCall: Error {}

    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1"]
    private var helloAnswered = false
    private(set) var calls: [Call] = []

    func connect() async throws -> FedManagementClient {
        let profile = try FedPeerProfile(
            peerIdentity: "deposit-route-fixture", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "fixture", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: FedFakeClock(),
            dialFactory: Dial(peer: self))
        try await session.connect()
        return try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "Fixture"),
            account: FedSettings(), dialOverride: { session }, connectionLog: ConnectionLog(process: .app, container: { nil }))
    }

    func send(_ bytes: Data) async throws {
        let request = try FedFrameCodec.decode(bytes, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered = true
            reply = FedHelloCodec.buildLocalHello(policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa", ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: Data(#"""
                {"modules":[{"module_id":"claustrum","management":{"operations":[{"name":"key.deposit","kind":"mutate"}]}}]}
                """#.utf8))
        case .call:
            guard let call = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let method = call["method"] as? String, let params = call["params"] as? [String: Any],
                  let effect = request.header["effect"] else { throw InvalidCall() }
            let module: String? = if case let .string(value) = request.header["module"] { value } else { nil }
            calls.append(.init(module: module, method: method, keys: Set(params.keys)))
            reply = FedFrame(type: "call_frame", fields: [
                "effect": effect, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: Data(#"{"result":{"id":"receipt/Example","incarnation":"0123456789abcdef0123456789abcdef"}}"#.utf8))
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(
            reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    private struct Dial: FedCandidateDialFactory {
        let peer: KeyDepositRoutePeer

        func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
            let transport = try await GreetedTransport(to: peer)
            let engine = FedSessionEngine(deps: .init(
                transport: transport, store: context.stateStore, clock: context.clock,
                localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
                helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
            return FedDialedSession(engine: engine, transport: transport)
        }
    }
}

extension ModuleRoutingTests {
    @Test(arguments: [FedOperation.projectApproveRootConfirmed, .workspaceApproveRootConfirmed])
    func confirmedFolderApprovalsAreTrackedIdentityFreeEntorhinalMutations(_ operation: FedOperation) {
        let method = operation.rawValue
        #expect(FedManagementClient.moduleOverrides[method] == "entorhinal")
        #expect(CatalogComputerWire.identityFree.contains(method))
        #expect(!CatalogComputerWire.verbatim.contains(method))
        #expect(!FedManagementClient.verbatimReplyOperations.contains(method))
        #expect(operation.isMutation)
        #expect(!operation.schedulesAsRead)
    }
}
