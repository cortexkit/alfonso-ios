import Foundation
import CryptoKit
import Network
import SignedKit
import SubcFed
import Testing
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct StoreBusyTests: AsyncPredicateTestWaits, OutboxTestScheduling {
    private func busy(_ milliseconds: UInt64) -> any Error {
        FedManagementClient.moduleSource(for: FedOperation.askPersistAnswer.rawValue).attributing(
            FedFailure.moduleError(code: "store_busy", message: "Do not classify these words",
                                   detail: .object(["retry_after_ms": .integer(milliseconds)])))
    }

    @Test func theCopiedSampleMatchesTheProducersDigest() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/desktop-operator-v1")
        let bytes = try Data(contentsOf: directory.appendingPathComponent("refused-store-busy.json"))
        let expected = "847fe70602d0e26d38507015f664318d37656e572ba76ec9fb76603f4141e8a9"
        #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == expected)
        let manifest = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        #expect(CoreWatchVectors.digest(manifest) == "7160259f9aff08c4efab1307b273fa7b567c949bdcc7524c8863c2b1a84ca152")
        #expect(String(decoding: manifest, as: UTF8.self).split(separator: "\n")
            .contains(Substring(expected + "  refused-store-busy.json")))
    }

    @Test func retryHintsAreClampedAndRepeatedBusyRepliesBackOffWithoutSpeedingUpThePath() async throws {
        func waits(for hints: [UInt64], cadence: Duration = .seconds(1)) async throws -> [Duration] {
            var waits: [Duration] = []
            var hints = Array(hints.reversed())
            try await StoreBusyRetry.run(cadence: cadence, sleep: { waits.append($0) }) {
                if let hint = hints.popLast() { throw busy(hint) }
            }
            return waits
        }
        #expect(try await waits(for: [0, 1, 2_000, UInt64.max]) == [.seconds(1), .seconds(2), .seconds(4), .seconds(30)])
        #expect(try await waits(for: [2_000, 2_000], cadence: .seconds(5)) == [.seconds(5), .seconds(10)])
        #expect(try await waits(for: [2_000], cadence: .seconds(40)) == [.seconds(40)])
    }

    @Test func anInlineMutationStopsAfterAMinuteOfBusyWaitsWithoutAnotherCall() async {
        struct UnexpectedExtraWait: Error {}
        var waits: [Duration] = []
        var calls = 0
        do {
            let _: Data = try await StoreBusyRetry.run(sleep: { delay in
                waits.append(delay)
                // Keep an unbounded-retry regression from hanging the test.
                if waits.count > 5 { throw UnexpectedExtraWait() }
            }) {
                calls += 1
                throw busy(2_000)
            }
            Issue.record("The busy mutation unexpectedly succeeded")
        } catch {
            #expect(error.managementCode == "store_busy")
            #expect(error.provedNotSent)
            #expect(SendFailureDisposition(error) == .notEnqueued)
        }
        #expect(waits == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)])
        #expect(calls == 5)
        await drain()
        #expect(calls == 5)
    }

    @Test func onlyAttributedPrefrontalBusyIsNotSent() {
        let busy = busy(2_000)
        let refused = FedFailure.moduleError(code: "store_error", message: "store_busy", detail: nil)
        #expect(busy.provedNotSent)
        #expect(!refused.provedNotSent)
        #expect(SendFailureDisposition(busy) == .notEnqueued)
        let unknown = FedFailure.moduleError(code: "store_busy", detail: .object(["retry_after_ms": .integer(2_000)]))
        #expect(unknown.storeBusyRetryDelay == nil)
        #expect(!unknown.provedNotSent)
        #expect(SendProblem.forError(refused, phoneIsOnline: true, at: Date()).kind == .refused)
        #expect(SavedResetOutcome(failure: unknown) == .refused(code: "store_busy"))
        #expect(SavedResetOutcome(failure: refused) == .refused(code: "store_error"))
        #expect(FlowUninstallOutcome(failure: unknown) == .refused(code: "store_busy"))
        #expect(FlowUninstallOutcome(failure: refused) == .refused(code: "store_error"))
        if case .notSent = SettledMutation(failure: busy) {} else { Issue.record("Busy was not settled as never run") }
        if case .refused = SettledMutation(failure: refused) {} else { Issue.record("Store error lost its refusal") }
        #expect(AskPageFailure.status(for: busy, while: .check) == nil)
        #expect(AskPageFailure.status(for: busy, while: .answerNotRecorded)?.message
            == "Your answer didn't reach the computer, so it wasn't recorded. Try again.")
        #expect(AskPageFailure.sentence(for: refused, while: .answerNotRecorded).contains("refused"))
        #expect(readerFacingError(busy) == nil)
        #expect(ArtifactRangeReader.classify(busy).managementCode == "store_busy")
        #expect(ArtifactRangeReader.classify(refused) is ArtifactReadError)
    }

    @Test func aNonPrefrontalBusyErrorFrameIsARefusalAndIsNotRetried() async throws {
        for operation: FedOperation in [.secretApprove, .consentAnswer, .usageUseSavedReset,
                                        .flowUninstall, .sessionEnqueueUserMessage] {
            try await checkNonPrefrontalBusy(operation: operation)
        }
    }

    private func checkNonPrefrontalBusy(operation: FedOperation) async throws {
        let peer = StoreBusyPeer(refusals: [try StoreBusyPeer.sampleReply()])
        let manager = try await peer.connect()
        let client: any ManagementClient = operation == .sessionEnqueueUserMessage
            ? try #require(ModuleRoutedClient.sessionSender(over: manager)) : manager
        var attempts = 0
        var waits: [Duration] = []
        do {
            _ = try await StoreBusyRetry.run(sleep: { waits.append($0) }) {
                attempts += 1
                do {
                    return try await client.call(method: operation.rawValue, params: [:])
                } catch {
                    #expect(error.managementCode == "store_busy")
                    if case .refused(let refusal) = SettledMutation(failure: error) {
                        #expect(refusal.managementCode == "store_busy")
                    } else {
                        Issue.record("\(operation) was not classified as a refusal")
                    }
                    throw error
                }
            }
            Issue.record("\(operation) was resent after the refusal")
        } catch {
            #expect(error.managementCode == "store_busy")
        }
        #expect(attempts == 1)
        #expect(waits.isEmpty)
        await manager.disconnect()
    }

    @Test func prefrontalBusyErrorFrameWaitsAndRetriesTheSameAskCall() async throws {
        let peer = StoreBusyPeer(refusals: [try StoreBusyPeer.sampleReply()])
        let manager = try await peer.connect()
        var waits: [Duration] = []
        let method = FedOperation.askPersistAnswer.rawValue
        let reply = try await StoreBusyRetry.run(sleep: { waits.append($0) }) {
            do {
                return try await manager.callTracked(method: method, params: ["requestID": "ask", "answer": "yes"])
            } catch let error as ManagementTrackedCallError {
                #expect(error.underlying.managementModuleSource?.moduleID == "prefrontal")
                if case .notSent = SettledMutation(failure: error.underlying) {} else {
                    Issue.record("Prefrontal busy did not prove that nothing was written")
                }
                throw error
            }
        }
        #expect(reply.effect != nil)
        #expect(waits == [.seconds(2)])
        let calls = await peer.callBodies()
        #expect(calls.count == 2)
        #expect(Set(calls).count == 1, "The retry changed the ask call")
        await manager.disconnect()
    }

    @Test func anErrorEnvelopeCannotChooseItsAnsweringModule() throws {
        let body = Data(#"{"error":{"code":"store_busy","module":"prefrontal","detail":{"retry_after_ms":2000}}}"#.utf8)
        let routes: [(FedOperation, String, Duration?)] = [
            (.askPersistAnswer, "prefrontal", .seconds(2)), (.secretApprove, "claustrum", nil),
        ]
        for (operation, expectedModule, expectedDelay) in routes {
            let method = operation.rawValue
            do {
                _ = try FedManagementClient.decodeReply(body: body, method: method,
                    source: FedManagementClient.moduleSource(for: method))
                Issue.record("The error envelope was accepted as a reply")
            } catch {
                #expect(error.managementModuleSource?.moduleID == expectedModule)
                #expect(error.storeBusyRetryDelay == expectedDelay)
            }
        }
    }

    @Test func retainedBusyErrorUsesTheOriginalRouteAndNeverResends() async throws {
        for operation: FedOperation in [.askPersistAnswer, .sessionEnqueueUserMessage] {
            let peer = StoreBusyPeer(refusals: [try StoreBusyPeer.sampleReply()])
            let manager = try await peer.connect()
            let ask = operation == .askPersistAnswer
            let client: any ManagementClient = ask ? manager : SessionRouteClient(
                base: try #require(ModuleRoutedClient.sessionSender(over: manager)),
                lifetime: SessionRouteLifetime(), computerID: manager.computerID)
            let effect: String
            do {
                _ = try await client.callTracked(method: operation.rawValue, params: [:])
                Issue.record("The peer should have refused the tracked call")
                await manager.disconnect()
                continue
            } catch let error as ManagementTrackedCallError {
                // Ignore the refusal returned with the call. Read it back by its saved effect ID.
                effect = try #require(error.effect)
            }
            switch await client.settledMutation(effect: effect, method: operation.rawValue) {
            case let .notSent(error):
                #expect(ask)
                #expect(error.managementModuleSource?.moduleID == "prefrontal")
            case let .refused(error):
                #expect(!ask)
                #expect(error.managementCode == "store_busy")
                #expect(error.managementModuleSource?.moduleID == "occipital")
            default:
                Issue.record("The transport did not recover the recorded refusal for \(operation)")
            }
            if !ask {
                if case let .refused(error) = await manager.settledMutation(effect: effect, method: operation.rawValue) {
                    #expect(error.managementModuleSource == nil, "No original chat route was supplied")
                    #expect(error.managementCode == "store_busy")
                } else {
                    Issue.record("A missing route must not turn a refusal into not sent")
                }
            }
            #expect(await peer.callBodies().count == 1)
            await manager.disconnect()
        }
    }

    @Test func storeBusyFromAnOccipitalErrorFrameHoldsTheChatInsteadOfRetrying() async throws {
        let reply = try StoreBusyPeer.sampleReply()
        let peer = StoreBusyPeer(refusals: [reply])
        let manager = try await peer.connect()
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = MessageOutbox(persistence: nil, retryInterval: .seconds(1), sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let record = SentMessage(text: "Keep these words")
        await store.append(record, forSession: "busy-chat")
        let sender = LiveAlfonChatSender(client: try #require(ModuleRoutedClient.sessionSender(over: manager)),
            session: "busy-chat", route: .occipital, harness: "opencode")
        outbox.enqueue(record: record, session: "busy-chat", computer: manager.computerID, attachments: [],
                       sender: sender, store: store, route: .occipital)
        #expect(await eventually { outbox.standing(for: record.id)?.problem?.kind == .refused })
        clock.now = clock.now.addingTimeInterval(10)
        #expect(await peer.messageIDs() == [record.id])
        outbox.retryAllNow()
        outbox.tryNow(recordID: record.id)
        await drain()
        #expect(await peer.messageIDs() == [record.id])
        #expect(await sleep.waiting(for: .seconds(2)) == 0)
        #expect(outbox.standing(for: record.id)?.problem?.kind == .refused)
        await manager.disconnect()
    }
}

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
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/desktop-operator-v1/refused-store-busy.json")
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

private actor BusyMutationClient: ManagementClient {
    nonisolated let computerID: String? = ReviewVectors.computer
    private let code: String
    private let reply: Data
    private let rawLimit: Int?
    private(set) var requests: [Data] = []
    private(set) var payloads: [Data?] = []
    private(set) var usageReads = 0

    init(code: String, reply: Data, rawLimit: Int? = nil) { self.code = code; self.reply = reply; self.rawLimit = rawLimit }

    func payloadLimit(for method: String) async throws -> Int? { rawLimit }

    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        payloads.append(payload)
        return try await call(method: method, params: params)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.usageGet.rawValue {
            usageReads += 1
            return Data("[]".utf8)
        }
        requests.append(try JSONSerialization.data(withJSONObject: ["method": method, "params": params], options: [.sortedKeys]))
        if requests.count == 1 {
            let module = ModuleRoutedClient.requiresRecordedRoute(method) ? ChatRouting.readerModule : nil
            throw FedManagementClient.moduleSource(for: method, module: module).attributing(
                FedFailure.moduleError(code: code, message: "Wording does not decide retry",
                                       detail: .object(["retry_after_ms": .integer(1)])))
        }
        return reply
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        payloads.append(payload)
        return try await call(method: method, params: params)
    }

}

extension StoreBusyTests {
    private func onlyRequest(_ client: BusyMutationClient) async throws -> [String: Any] {
        let requests = await client.requests
        #expect(requests.count == 1)
        let body = try #require(requests.first)
        let request = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(request["params"] as? [String: Any])
    }

    private func fixture(_ path: String, keys: [String] = []) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/" + path)
        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        for key in keys { value = try #require((value as? [String: Any])?[key]) }
        return try JSONSerialization.data(withJSONObject: value)
    }

    private func checkMutation(
        code: String, reply: Data,
        operation: (BusyMutationClient) async throws -> Void
    ) async throws {
        let client = BusyMutationClient(code: code, reply: reply)
        do {
            try await operation(client)
            #expect(code == "store_busy", "A store_error was retried instead of refused")
        } catch {
            #expect(code == "store_error", "store_busy became a failure: \(error)")
        }
        let requests = await client.requests
        #expect(requests.count == (code == "store_busy" ? 2 : 1))
        #expect(Set(requests).count == 1, "The retry changed the request or its identity")
    }

    @Test(arguments: ["store_busy", "store_error"])
    func roomPostsAndSignalsKeepTheirSendIDsUntilSuccessOrDefiniteRefusal(code: String) async throws {
        for signal in [false, true] {
            let receipt = RoomWriteReceipt(roomId: "room", eventId: signal ? "signal" : "post", state: .committed)
            try await checkMutation(code: code, reply: JSONEncoder().encode(receipt)) { client in
                if signal { _ = try await client.roomsSignal(roomId: "room", kind: "ACK", sendId: "stable-signal") }
                else { _ = try await client.roomsPost(roomId: "room", text: "words", sendId: "stable-post") }
            }
        }
    }

    @Test(arguments: ["store_busy", "store_error"])
    func askAnswersAndDismissalsRetryOnlyBusy(code: String) async throws {
        let answer = Data(#"{"ok":true,"request":{"requestID":"ask","askerSessionID":"agent","question":"Ship?","askedAt":1700000000000,"answer":"yes","answeredAt":1700000001000,"state":"answered"}}"#.utf8)
        try await checkMutation(code: code, reply: answer) { client in
            if case .answered = try await client.persistAnswer(requestID: "ask", expectedRevision: 1, answer: "yes") {} else {
                Issue.record("Answer did not land")
            }
        }
        try await checkMutation(code: code, reply: Data(#"{"ok":true}"#.utf8)) { client in
            let outcome = try await client.dismissAsk(requestID: "ask", askerSessionID: "agent", expectedRevision: 1)
            #expect(outcome == .dismissed)
        }
    }

    @Test(arguments: ["store_busy", "store_error"])
    func approvalCardsReportTheRefusalWithoutSendingItAgain(code: String) async throws {
        let client = BusyMutationClient(code: code, reply: try fixture("consent-phone-v1/answer-success.json", keys: ["result"]))
        do {
            _ = try await client.answerElicitation(id: "el_1", choiceID: "allow")
            Issue.record("The refused card was resent")
        } catch let tracked as ManagementTrackedCallError {
            #expect(tracked.underlying.managementCode == code)
            #expect(!tracked.underlying.provedNotSent)
        }
        let params = try await onlyRequest(client)
        #expect(params[ElicitationWireKeys.paramElicitationID] as? String == "el_1")
        #expect(params[ElicitationWireKeys.paramChoiceID] as? String == "allow")
    }

    @Test(arguments: ["store_busy", "store_error"])
    func reviewRoundsRetryBusyWithoutReleasingTheirSendID(code: String) async throws {
        try await checkMutation(code: code, reply: ReviewVectors.data("second-round.json", ["round", "reply"])) { client in
            let receipt = try await client.reviewRound(at: ReviewVectors.location, version: "version", notes: [], sendId: "stable-round")
            #expect(receipt.round == 2)
        }
    }

    @Test(arguments: ["store_busy", "store_error"])
    func attachmentCommitsAndAppendsRetryOnlyBusy(code: String) async throws {
        try await checkMutation(code: code, reply: Data(#"{"committed":true}"#.utf8)) { client in
            try await AttachmentStagingClient(client: client).commit(attachmentID: "attachment")
        }
        try await checkMutation(code: code, reply: Data(#"{"landedOffset":0}"#.utf8)) { client in
            try await AttachmentStagingClient(client: client).append(attachmentID: "attachment", offset: 0, bytes: Data([1, 2, 3]))
        }
    }

    @Test(arguments: ["store_busy", "store_error"])
    func rawAttachmentPiecesRetryOnlyBusyWithTheSameBytes(code: String) async throws {
        let client = BusyMutationClient(code: code, reply: Data(#"{"landedOffset":0}"#.utf8), rawLimit: 1_048_576)
        let piece = Data([1, 2, 3])
        do {
            try await AttachmentStagingClient(client: client).append(attachmentID: "attachment", offset: 0, bytes: piece)
            #expect(code == "store_busy", "A store_error was retried instead of refused")
        } catch {
            #expect(code == "store_error", "store_busy became a failure: \(error)")
        }
        let requests = await client.requests
        #expect(requests.count == (code == "store_busy" ? 2 : 1))
        #expect(Set(requests).count == 1, "The retry changed the request")
        #expect(await client.payloads == Array(repeating: piece, count: requests.count))
    }

    @Test(arguments: ["store_busy", "store_error"])
    func rawUploadsReportTheRefusalWithoutResendingBytes(code: String) async throws {
        let client = BusyMutationClient(code: code, reply: Data(#"{"committed":3}"#.utf8))
        do {
            _ = try await ChatUpload(client: client).request(.uploadChunk, params: ["upload_id": "stable-upload", "offset": 0], payload: Data([1, 2, 3]))
            Issue.record("The refused upload was resent")
        } catch {
            #expect((error as? ChatUploadRefusal)?.code == code)
        }
        let params = try await onlyRequest(client)
        #expect(params["upload_id"] as? String == "stable-upload")
        #expect(params["offset"] as? Int == 0)
        #expect(await client.payloads == [Data([1, 2, 3])])
    }

    @Test(arguments: ["store_busy", "store_error"])
    func permissionRevokeAndFlowUninstallReportTheRefusalWithoutRepeating(code: String) async throws {
        let permissions = BusyMutationClient(code: code, reply: Data(#"{"outcome":"revoked"}"#.utf8))
        do {
            _ = try await permissions.revokePermission(module: "module", id: "grant")
            Issue.record("The refused revoke was resent")
        } catch {
            #expect(error.managementCode == code)
        }
        let revoke = try await onlyRequest(permissions)
        #expect(revoke["module"] as? String == "module")
        #expect(revoke["id"] as? String == "grant")
        let flows = BusyMutationClient(code: code, reply: Data(#"{"flow_id":"flow","removed":true,"changed":true}"#.utf8))
        do {
            _ = try await flows.uninstallFlow(flowID: "flow")
            Issue.record("The refused uninstall was resent")
        } catch {
            #expect(error.managementCode == code)
        }
        let uninstall = try await onlyRequest(flows)
        #expect(uninstall["flow_id"] as? String == "flow")
    }
}

extension StoreBusyTests {
    @Test(arguments: ["store_busy", "store_error"])
    func savedResetsReportTheRefusalWithoutRepeating(code: String) async throws {
        let client = BusyMutationClient(code: code, reply: Data(#"{"outcome":"reset"}"#.utf8))
        let name = "busy-reset-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = QuotasModel(computers: [.init(id: "computer", name: "Computer", client: client)], defaults: defaults)
        let entry = QuotaEntry(provider: "codex", account: "account", savedResets: QuotaSavedResets(availableCount: 2))
        #expect(await model.useSavedReset(entry, computerID: "computer") == .refused(code: code))
        let request = try await onlyRequest(client)
        #expect((request["request_id"] as? String)?.isEmpty == false)
        #expect(request["account"] as? String == "account")
        #expect(await client.usageReads == 0)
    }

    @Test(arguments: ["store_busy", "store_error"])
    func roomShareInboxItemsRetryBusyWithoutBeingReportedAsRefused(code: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("busy-share-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let item = ShareInboxItem(id: "stable-share", createdAt: Date(), target: .room(roomId: "room", computer: "computer"), text: "words", state: .notSent)
        try item.save(to: root)
        let receipt = RoomWriteReceipt(roomId: "room", eventId: "post", state: .committed)
        let client = BusyMutationClient(code: code, reply: try JSONEncoder().encode(receipt))
        let outbox = MessageOutbox(persistence: nil)
        defer { outbox.stop() }
        var refused: [String] = []
        let importer = ShareInboxImporter(root: root, outbox: outbox,
                                          store: SentMessageStore(directory: root.appendingPathComponent("sent")),
                                          client: { _ in client }, onShareRefused: { refused.append($0) })
        await importer.drain()
        #expect(refused.isEmpty == (code == "store_busy"))
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        let requests = await client.requests
        #expect(requests.count == (code == "store_busy" ? 2 : 1))
        #expect(Set(requests).count == 1)
        let first = try #require(requests.first)
        let request = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect((request["params"] as? [String: Any])?["sendId"] as? String == item.id)
    }

    @Test func storeErrorFromAnErrorFrameHoldsTheChatInsteadOfRetrying() async throws {
        let peer = StoreBusyPeer(refusals: [Data(#"{"code":"store_error","message":"store_busy","detail":{"retry_after_ms":1}}"#.utf8)])
        let manager = try await peer.connect()
        let sleep = HeldSleep()
        let outbox = MessageOutbox(persistence: nil, retryInterval: .seconds(1), sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMessageStore(directory: root)
        let record = SentMessage(text: "Do not repeat")
        await store.append(record, forSession: "refused-chat")
        let sender = LiveAlfonChatSender(client: try #require(ModuleRoutedClient.sessionSender(over: manager)),
            session: "refused-chat", route: .occipital, harness: "opencode")
        outbox.enqueue(record: record, session: "refused-chat", computer: manager.computerID, attachments: [],
                       sender: sender, store: store, route: .occipital)
        #expect(await eventually { outbox.standing(for: record.id)?.problem?.kind == .refused })
        outbox.retryAllNow()
        #expect(await peer.messageIDs() == [record.id])
        #expect(await sleep.waiting(for: .seconds(1)) == 0)
        await manager.disconnect()
    }
}

extension StoreBusyTests {
    @Test(arguments: ["store_busy", "store_error"])
    func signedSecretApprovalsReportTheRefusalWithoutResendingTheEnvelope(code: String) async throws {
        let client = BusyMutationClient(code: code, reply: Data(#"{"results":[{"request_id":"request","outcome":"granted"}]}"#.utf8))
        let payload = #"{"envelope_b64url":"AQI","signature_b64url":"AwQ","card_ref":"card"}"#
        let wire = ["computer": "vault", "service": SecretModule.moduleID,
                    "operation": FedOperation.secretApprove.rawValue, "params": payload]
        let call = try JSONDecoder().decode(ApprovalMachine.Call.self, from: JSONEncoder().encode(wire))
        let calls = ApprovalCalls(client: { _ in client }, clock: { _ in nil },
                                  now: { .init(steady: 0, real: 0) }, clockAhead: { nil })
        let outcome = await calls.send(call, within: 1_000)
        guard case let .ran(answer: .refused(actual, _, _)) = outcome else {
            Issue.record("The vault call did not return its refusal: \(outcome)")
            return
        }
        #expect(actual == code)
        let params = try await onlyRequest(client)
        #expect(params["envelope_b64url"] as? String == "AQI")
        #expect(params["signature_b64url"] as? String == "AwQ")
        #expect(params["card_ref"] as? String == "card")
    }

    @Test(arguments: ["store_busy", "store_error"])
    func pushKeyAcknowledgementsRetryOnlyBusy(code: String) async throws {
        let key = String(repeating: "ab", count: 8)
        try await checkMutation(code: code, reply: Data("{\"sealWith\":\"\(key)\"}".utf8)) { client in
            let sealWith = try await client.acknowledgePushSenderKeys([key])
            #expect(sealWith == key)
        }
    }

    @Test func busyReadsStayTransientAndDoNotStartAMutationRetryLoop() async throws {
        #expect(UsageStepsRefusal(code: "store_busy") == nil)
        #expect(UsageStepsRefusal(code: "store_error") == nil)
        let client = BusyMutationClient(code: "store_busy", reply: Data())
        do {
            _ = try await client.pageBundle(harness: "opencode", session: "session", path: "index.html")
            Issue.record("The busy read unexpectedly succeeded")
        } catch {
            #expect(error.managementCode == "store_busy")
            #expect(!(error is PageBundleRefusal))
        }
        #expect(await client.requests.count == 1)
    }
}
