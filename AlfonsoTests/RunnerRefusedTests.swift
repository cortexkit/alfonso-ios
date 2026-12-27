import CryptoKit
import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso

enum CapacityWaitSamples {
    static func data(_ name: String) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-capacity-wait-v1")
        return try Data(contentsOf: folder.appendingPathComponent(name))
    }
}

enum AccountWaitSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-account-wait-v2")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }
}

private enum RunnerRefusedSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-runner-refused-v1")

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
struct RunnerRefusedTests: AsyncPredicateTestWaits, OutboxTestScheduling {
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

    @Test func accountWaitSamplesExplainTheWaitAndResendNoEarlierThanPromised() async throws {
        let samples: [(Data, TimeInterval, String)] = [
            (try AccountWaitSamples.data("01-limit-retry-and-reset.json"), 120,
             "The Fonso's account is at its usage limit. This message goes out at "),
            (try AccountWaitSamples.data("02-limit-reset-only.json"), 90,
             "The Fonso's account is at its usage limit. This message goes out at "),
            (try AccountWaitSamples.data("03-selection-retry.json"), 30,
             "No account is free yet. This message goes out at "),
            (try CapacityWaitSamples.data("05-send-refused.json"), 30,
             "The Fonso's account is busy with other replies. This message goes out at "),
        ]
        for (data, seconds, sentence) in samples {
            let peer = RunnerRefusedPeer(refusal: data)
            let manager = try await peer.connect()
            let routed = try #require(ModuleRoutedClient.sessionSender(over: manager))
            let sleep = HeldSleep()
            let clock = OutboxTestClock()
            let refusedAt = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: clock.now))
            clock.now = refusedAt
            let outbox = makeOutbox(sleep, clock)
            defer { outbox.stop() }
            struct SendRequest: Decodable { let clientMessageId: String; let text: String }
            let request = try JSONDecoder().decode(SendRequest.self, from: RunnerRefusedSamples.data("01-send.request.json"))
            let record = SentMessage(id: request.clientMessageId, text: request.text)
            let directory = AccountWaitSamples.folder.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("target/scratch/account-wait-\(UUID())")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = SentMessageStore(directory: directory)
            await store.append(record, forSession: "recovering")
            outbox.enqueue(record: record, session: "recovering", computer: manager.computerID, attachments: [],
                           sender: LiveAlfonChatSender(client: routed, session: "recovering", route: .occipital, harness: "opencode"),
                           store: store, route: .occipital)
            let delay = Duration.seconds(seconds)
            #expect(await eventually { await sleep.waiting(for: delay) == 1 })
            clock.now = refusedAt.addingTimeInterval(seconds - 1)
            let problem = try #require(outbox.visibleProblem(for: record.id))
            let clockFormat = DateFormatter()
            clockFormat.timeStyle = .short
            let expectedTime = clockFormat.string(from: refusedAt.addingTimeInterval(seconds))
            #expect(problem.kind == .waiting)
            #expect(problem.title == "Waiting for an account")
            #expect(problem.explanation == sentence + expectedTime + " if this chat is open then, or when you open it later.")
            #expect(problem.since == refusedAt)
            #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
            outbox.retryAllNow()
            outbox.tryNow(recordID: record.id)
            await drain()
            #expect(await peer.messageIDs() == [record.id])
            #expect(await sleep.waiting(for: delay) == 1)
            clock.now = refusedAt.addingTimeInterval(seconds)
            await sleep.end(delay)
            #expect(await eventually { !outbox.holds(recordID: record.id) })
            #expect(await peer.messageIDs() == [record.id, record.id])
            #expect(await store.messages(forSession: "recovering").first?.deliveredAt != nil)
            await manager.disconnect()
        }
    }

    @Test func everySampleIsPinned() throws {
        let sums = try RunnerRefusedSamples.data("SHA256SUMS")
        #expect(RunnerRefusedSamples.digest(sums) == "818e5324d2ae023d520fdda42992be0448579d4b708a18b6c22ba77b07fa5eca")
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

    @Test func transientRunnerRefusalRetriesTheSameMessageAfterThirtySeconds() async throws {
        let peer = RunnerRefusedPeer(refusal: try RunnerRefusedSamples.data("06-runner-refused-transient.synthetic.json"))
        let manager = try await peer.connect()
        let routed = try #require(ModuleRoutedClient.sessionSender(over: manager))
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        struct SendRequest: Decodable { let clientMessageId: String; let text: String }
        let request = try JSONDecoder().decode(SendRequest.self, from: RunnerRefusedSamples.data("01-send.request.json"))
        let record = SentMessage(id: request.clientMessageId, text: request.text)
        let directory = RunnerRefusedSamples.folder.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("target/scratch/runner-refused-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory)
        await store.append(record, forSession: "recovering")
        outbox.enqueue(record: record, session: "recovering", computer: manager.computerID, attachments: [],
                       sender: LiveAlfonChatSender(client: routed, session: "recovering", route: .occipital, harness: "opencode"),
                       store: store, route: .occipital)
        #expect(await eventually {
            await sleep.waiting(for: .seconds(30)) == 1 || outbox.visibleProblem(for: record.id)?.kind == .refused
        })
        clock.now = clock.now.addingTimeInterval(29)
        #expect(outbox.visibleProblem(for: record.id)?.kind == .waiting)
        guard outbox.visibleProblem(for: record.id)?.kind == .waiting else {
            await manager.disconnect()
            return
        }
        #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
        #expect(await sleep.waiting(for: .seconds(30)) == 1)
        outbox.retryAllNow()
        await drain()
        #expect(await peer.messageIDs() == [record.id])
        clock.now = clock.now.addingTimeInterval(1)
        await sleep.end(.seconds(30))
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await peer.messageIDs() == [record.id, record.id])
        #expect(await store.messages(forSession: "recovering").first?.deliveredAt != nil)
        await manager.disconnect()
    }

    @Test func theNamedWaitNeverShortensThirtySecondsAndLongerWaitsAreHonoured() async throws {
        let short = try RunnerRefusedSamples.failure("07-runner-refused-transient-wait.synthetic.json")
        let long = FedFailure.moduleError(code: "runner_refused", message: "Unrelated words", detail: .object([
            "class": .string("transient"), "retryAfterMs": .integer(75_000),
        ]))
        for (error, delay) in [(short, Duration.seconds(30)), (long, .seconds(75))] {
            let sleep = HeldSleep()
            let clock = OutboxTestClock()
            let outbox = makeOutbox(sleep, clock)
            defer { outbox.stop() }
            let script = ScriptedSender([.failure(error), .failure(error), .outcome(.delivered)])
            let record = enqueue(outbox, script: script)
            for attempt in 1...2 {
                #expect(await eventually { await sleep.waiting(for: delay) == 1 })
                clock.now = clock.now.addingTimeInterval(1.5)
                outbox.retryAllNow()
                outbox.tryNow(recordID: record.id)
                await drain()
                #expect(await script.clientMessageIDs == Array(repeating: record.id, count: attempt))
                #expect(await sleep.waiting(for: .milliseconds(1_500)) == 0)
                #expect(outbox.visibleProblem(for: record.id)?.kind != .refused)
                await sleep.end(delay)
            }
            #expect(await eventually { !outbox.holds(recordID: record.id) })
            #expect(await script.clientMessageIDs == [record.id, record.id, record.id])
        }
    }

    @Test func finalAndUnclearRefusalsStayHeldAsNotAccepted() async throws {
        let final = try RunnerRefusedSamples.failure("08-runner-refused-final.synthetic.json")
        let unclear: [FedFailure] = [
            .moduleError(code: "runner_refused", message: "transient session recovery did not finish", detail: nil),
            .moduleError(code: "runner_refused", message: "transient", detail: .object([:])),
            .moduleError(code: "runner_refused", message: "transient", detail: .object(["class": .string("unknown")])),
            .moduleError(code: "other_refusal", message: "transient", detail: .object(["class": .string("transient")])),
        ]
        for error in [final] + unclear {
            let sleep = HeldSleep()
            let clock = OutboxTestClock()
            let outbox = makeOutbox(sleep, clock)
            defer { outbox.stop() }
            let script = ScriptedSender([.failure(error)])
            let record = enqueue(outbox, script: script)
            #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })
            #expect(outbox.visibleProblem(for: record.id)?.title == "Couldn't be sent")
            #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
            await drain()
            #expect(await script.clientMessageIDs == [record.id])
            #expect(await sleep.waiting(for: .seconds(30)) == 0)
        }
    }

    @Test func aTransientRefusalCanLaterBeRefusedFinally() async throws {
        let script = ScriptedSender([
            .failure(try RunnerRefusedSamples.failure("06-runner-refused-transient.synthetic.json")),
            .failure(try RunnerRefusedSamples.failure("08-runner-refused-final.synthetic.json")),
        ])
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, OutboxTestClock())
        defer { outbox.stop() }
        let record = enqueue(outbox, script: script)
        #expect(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        await sleep.end(.seconds(30))
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })
        #expect(outbox.visibleProblem(for: record.id)?.title == "Couldn't be sent")
        #expect(await script.clientMessageIDs == [record.id, record.id])
    }

        @Test func unprovenRoutesAndUploadsDoNotGainTheRunnerRetryRule() async throws {
        let transient = try RunnerRefusedSamples.failure("06-runner-refused-transient.synthetic.json")
        #expect(transient.transientRunnerRefusal(on: nil) == nil)
        #expect(SendProblem.forError(transient, phoneIsOnline: true, at: Date(), route: nil).kind == .refused)
        let upload = AttachmentUploadError.rejected("runner_refused")
        #expect(upload.transientRunnerRefusal(on: .occipital) == nil)
    }

    private func makeOutbox(_ sleep: HeldSleep, _ clock: OutboxTestClock) -> MessageOutbox {
        MessageOutbox(sleep: { await sleep.sleep($0) }, now: { clock.now })
    }

    private func enqueue(_ outbox: MessageOutbox, script: ScriptedSender, route: SessionRoute = .occipital) -> SentMessage {
        let record = SentMessage(text: "Keep these words")
        let store = SentMessageStore(directory: RunnerRefusedSamples.folder.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("target/scratch/runner-refused-\(UUID())"))
        outbox.enqueue(record: record, session: "recovering", computer: nil, attachments: [],
                       sender: RunnerTestSender(route: route, base: script), store: store, route: route)
        return record
    }
}

extension SendProblemTests {
    @Test func anUnknownRunnerCodeKeepsTheComputerNotReadyWording() {
        let error = FedFailure.moduleError(code: "runner_refused", message: "Do not show this server text", detail: .object([
            "class": .string("transient"), "runnerCode": .string("a_future_account_wait"),
            "retryAfterMs": .integer(120_000),
        ]))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Desk", route: .occipital)
        #expect(problem.kind == .waiting)
        #expect(problem.title == "Desk isn't ready")
        #expect(problem.explanation == "A service on Desk is starting or busy. The message sends when it's ready.")
    }

    @Test func anAccountWaitUsesTheMinimumDelayAndIncludesTheDayAcrossMidnight() throws {
        let calendar = Calendar.current
        let refusedAt = try #require(calendar.date(bySettingHour: 23, minute: 59, second: 45, of: Date()))
        let error = FedFailure.moduleError(code: "runner_refused", message: "Do not show this server text", detail: .object([
            "class": .string("transient"), "runnerCode": .string("account_limit_exhausted"),
            "retryAfterMs": .integer(1_000),
        ]))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: refusedAt, route: .occipital)
        let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: refusedAt))
        let retryAt = try #require(calendar.date(bySettingHour: 0, minute: 0, second: 15, of: nextDay))
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        #expect(problem.title == "Waiting for an account")
        #expect(problem.explanation == "The Fonso's account is at its usage limit. This message goes out at \(formatter.string(from: retryAt)) if this chat is open then, or when you open it later.")
        #expect(problem.since == refusedAt)
        #expect(SendProblem.forError(error, phoneIsOnline: true, at: refusedAt, route: nil).kind == .refused)
    }
}

private struct RunnerTestSender: AlfonChatSender {
    let route: SessionRoute
    let base: ScriptedSender
    func resolvedSender() async -> ResolvedChatSender? { ResolvedChatSender(route: route, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await base.send(text, attachments, clientMessageID: clientMessageID)
    }
}

/// Replays a captured refusal through SubcFed's ERROR-frame decoder, then
/// answers the resend with Thalamus's duplicate receipt.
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
        let routed = try #require(ModuleRoutedClient.sessionSender(over: manager))
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, OutboxTestClock())
        defer { outbox.stop() }
        let record = SentMessage(text: "A final refusal must stay manual")
        outbox.enqueue(record: record, session: "s", computer: manager.computerID, attachments: [],
            sender: LiveAlfonChatSender(client: routed, session: "s", route: .occipital, harness: "opencode"),
            store: SentMessageStore(directory: AccountWaitSamples.folder.deletingLastPathComponent()
                .appendingPathComponent("../../target/scratch/final-\(UUID())")), route: .occipital)
        #expect(await eventually { outbox.standing(for: record.id)?.problem?.kind == .refused })
        #expect(outbox.standing(for: record.id)?.problem?.title == "Couldn't be sent")
        await drain()
        #expect(await peer.messageIDs() == [record.id])
        #expect(await sleep.requested.isEmpty)
        await manager.disconnect()
    }
}

/// Refuses every try, half a second after it was sent.
private actor LateRefusingSender: AlfonChatSender {
    private let clock: OutboxTestClock
    private let refusal: FedFailure
    private(set) var tries = 0

    init(clock: OutboxTestClock, refusal: FedFailure) {
        self.clock = clock
        self.refusal = refusal
    }

    func resolvedSender() async -> ResolvedChatSender? { ResolvedChatSender(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        tries += 1
        await MainActor.run { clock.now += 0.5 }
        throw refusal
    }
}

/// Where the outbox finds a Fonso's chat, which a test can move.
@MainActor
private final class FonsoPlace {
    var destination: MessageOutbox.AgentDestination
    init(_ destination: MessageOutbox.AgentDestination) { self.destination = destination }
}

/// A message the runner refuses for now is tried for 10 minutes, then held for
/// the reader. No screen of the chat is open in any of these tests.
@MainActor
@Suite(.serialized)
struct RunnerRefusalWaitTests: AsyncPredicateTestWaits, OutboxTestScheduling {
    private let session = "waiting"
    private let unreachable = UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))

    nonisolated private static func refusal(
        _ code: String = "fetch_unavailable", cause: String? = nil, retryAfterMs: UInt64? = nil
    ) -> FedFailure {
        var detail: [String: FedJSONValue] = ["class": .string("transient"), "runnerCode": .string(code)]
        if let cause { detail["cause"] = .string(cause) }
        if let retryAfterMs { detail["retryAfterMs"] = .integer(retryAfterMs) }
        return .moduleError(code: "runner_refused", message: "Do not show this server text", detail: .object(FedJSONObject(detail)))
    }

    /// Noon, so no end falls on the next day, where the sentence adds the date.
    private func noonClock() throws -> (OutboxTestClock, Date) {
        let clock = OutboxTestClock()
        let noon = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: clock.now))
        clock.now = noon
        return (clock, noon)
    }

    private func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func makeOutbox(
        _ sleep: HeldSleep, _ clock: OutboxTestClock
    ) -> MessageOutbox {
        MessageOutbox(retryInterval: .seconds(5),
                      sleep: { await sleep.sleep($0) }, now: { clock.now })
    }

    private func store() -> SentMessageStore {
        SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("refusal-wait-\(UUID())"))
    }

    private func send(_ text: String = "Keep these words", on outbox: MessageOutbox, sender: any AlfonChatSender) -> SentMessage {
        let record = SentMessage(text: text)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [],
                       sender: sender, store: store(), route: .occipital)
        return record
    }

    /// Ends one wait of the outbox after exactly the time it asked for.
    private func pass(_ seconds: TimeInterval, _ sleep: HeldSleep, _ clock: OutboxTestClock) async throws {
        try #require(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 }, "no wait of \(seconds) s")
        clock.now += seconds
        await sleep.end(.seconds(seconds))
    }

    @Test(arguments: [
        ("account_limit_exhausted", "Waiting for an account",
         "The Fonso's account is at its usage limit. The app keeps trying to send this message until ",
         "The Fonso's account is at its usage limit."),
        ("concurrency_full", "Waiting for an account",
         "The Fonso's account is busy with other replies. The app keeps trying to send this message until ",
         "The Fonso's account was busy with other replies."),
        ("account_selection_refused", "Waiting for an account",
         "No account can take this message yet. The app keeps trying to send it until ",
         "No account could take this message."),
        ("fetch_unavailable", "The computer isn't ready",
         "A service on the computer is starting or busy. The app keeps trying to send this message until ",
         "A service on the computer was starting or busy."),
    ])
    func triesEndAtTenMinutesWithoutAnotherTry(_ code: String, title: String, waiting: String, ended: String) async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender(Array(repeating: .failure(Self.refusal(code)), count: 40))
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        for _ in 1...19 { try await pass(30, sleep, clock) }
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        #expect(clock.now == start.addingTimeInterval(570))
        #expect(await script.clientMessageIDs.count == 20)
        let problem = try #require(outbox.visibleProblem(for: record.id))
        #expect(problem.kind == .waiting && problem.title == title)
        #expect(problem.explanation == waiting + time(start.addingTimeInterval(600)) + ".")

        try await pass(30, sleep, clock)
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .triesEnded })
        await drain()
        #expect(await script.clientMessageIDs == Array(repeating: record.id, count: 20), "a try was made at the end")
        let held = try #require(outbox.visibleProblem(for: record.id)).namingAgent("Cedar")
        #expect(held.title == "Didn't reach Cedar" && held.explanation == ended)
        #expect(SendProblemCard.ActionKind.offered(
            for: held.kind, sendingAgainAllowed: outbox.allowsSendingAgain(recordID: record.id)) == [.sendAgain, .delete])
    }

    /// The wait is cut short at the end, and a sleep that ends early doesn't
    /// turn into one more try.
    @Test func theLastWaitStopsAtTheEnd() async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender(Array(repeating: .failure(Self.refusal()), count: 5))
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += 590
        await sleep.end(.seconds(30))
        try #require(await eventually { await sleep.waiting(for: .seconds(10)) == 1 })
        clock.now += 9
        await sleep.end(.seconds(10))
        try await pass(1, sleep, clock)
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .triesEnded })
        #expect(await script.clientMessageIDs.count == 2)
    }

    /// Refusals arrive a little after each try, so the last one before the end
    /// names a time just past it. That must not start another 10 minutes.
    @Test func refusalsThatKeepNamingAShortWaitStillEnd() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = LateRefusingSender(clock: clock, refusal: Self.refusal("concurrency_full", retryAfterMs: 30_000))
        let record = send(on: outbox, sender: sender)
        for _ in 1...20 { try await pass(30, sleep, clock) }
        // The first refusal, at 0.5 s, named 30.5 s: the tries end at 630.5 s.
        try #require(await eventually { await sleep.waiting(for: .seconds(20)) == 1 })
        #expect(clock.now == start.addingTimeInterval(610.5))
        let problem = try #require(outbox.visibleProblem(for: record.id))
        #expect(problem.explanation == "The Fonso's account is busy with other replies. "
                + "The app keeps trying to send this message until \(time(start.addingTimeInterval(630.5))).")
        #expect(problem.waitsForNamedTime == true)
        try await pass(20, sleep, clock)
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .triesEnded })
        await drain()
        #expect(await sender.tries == 21)
    }

    @Test func onlyANamedWaitLongerThanTheLimitMovesTheEnd() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func refused(_ milliseconds: UInt64?) throws -> RunnerRefusal {
            try #require(Self.refusal(retryAfterMs: milliseconds).transientRunnerRefusal(on: .occipital))
        }
        for (named, end) in [(nil, 600), (75_000, 675), (1_500, 630)] as [(UInt64?, TimeInterval)] {
            let first = try refused(named)
            #expect(RunnerRefusalWait(first, at: start).end == start.addingTimeInterval(end))
        }

        var wait = try RunnerRefusalWait(refused(nil), at: start)
        try wait.note(refused(nil), at: start.addingTimeInterval(30))
        try wait.note(refused(600_000), at: start.addingTimeInterval(60))
        #expect(wait.end == start.addingTimeInterval(600))
        try wait.note(refused(700_000), at: start.addingTimeInterval(90))
        #expect(wait.end == start.addingTimeInterval(90 + 700 + 600))
        // Longer than the limit, but the time it names comes before the end.
        try wait.note(refused(601_000), at: start.addingTimeInterval(120))
        #expect(wait.end == start.addingTimeInterval(90 + 700 + 600))
    }

    @Test func aLongNamedWaitMovesTheEndAndShowsItsOwnTime() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([
            .failure(Self.refusal("account_limit_exhausted")),
            .failure(Self.refusal("account_limit_exhausted", retryAfterMs: 700_000)),
            .failure(Self.refusal("account_limit_exhausted")),
        ])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        try await pass(30, sleep, clock)
        try #require(await eventually { await sleep.waiting(for: .seconds(700)) == 1 })
        #expect(outbox.visibleProblem(for: record.id)?.explanation
                == "The Fonso's account is at its usage limit. This message goes out at \(time(start.addingTimeInterval(730))) if this chat is open then, or when you open it later.")
        try await pass(700, sleep, clock)
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        #expect(outbox.visibleProblem(for: record.id)?.explanation == "The Fonso's account is at its usage limit. "
                + "The app keeps trying to send this message until \(time(start.addingTimeInterval(1_330))).")
    }

    @Test func tryNowSendsAtOnceAndLeavesTheEndWhereItWas() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.failure(Self.refusal()), .failure(Self.refusal())])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += 120
        outbox.retryAllNow()
        outbox.networkPathChanged(satisfied: true)
        await drain()
        #expect(await script.clientMessageIDs == [record.id], "a wake shortened the wait")

        outbox.tryNow(recordID: record.id)
        #expect(await eventually {
            let tries = await script.clientMessageIDs.count
            let waits = await sleep.waiting(for: .seconds(30))
            return tries == 2 && waits == 1
        })
        #expect(await eventually {
            outbox.visibleProblem(for: record.id)?.explanation.hasSuffix(" until \(time(start.addingTimeInterval(600))).") == true
        })
    }

    /// The old model's usage limit says nothing about another model: the message goes at once, and tries on a new end.
    @Test func anotherModelForTheFonsoEndsANamedWait() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([
            .failure(Self.refusal("account_limit_exhausted", retryAfterMs: 18_000_000)), .failure(Self.refusal()),
        ])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        outbox.nextModel(is: SessionNextSendModel(provider: "anthropic", model: "claude", variant: nil), in: session)
        try #require(await eventually { await sleep.waiting(for: .seconds(18_000)) == 1 })
        clock.now += 60
        outbox.nextModel(is: SessionNextSendModel(provider: "anthropic", model: "claude", variant: "high"), in: session)
        outbox.nextModel(is: SessionNextSendModel(provider: "openai", model: "gpt", variant: nil), in: "another chat")
        await drain()
        #expect(await script.clientMessageIDs == [record.id], "the same model, or another chat's, shortened the wait")

        outbox.nextModel(is: SessionNextSendModel(provider: "openai", model: "gpt", variant: nil), in: session)
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        #expect(await script.clientMessageIDs == [record.id, record.id])
        #expect(outbox.visibleProblem(for: record.id)?.explanation.hasSuffix(" until \(time(start.addingTimeInterval(660))).") == true)
    }

    @Test(arguments: [
        ("run_paused", "auth_required", "Waiting for the Fonso's last reply", "The Fonso's last reply is paused until you sign in again.", "the reply goes on"),
        ("run_paused", "account_limit", "Waiting for the Fonso's last reply", "The Fonso's last reply is paused until its account has room.", "the reply goes on"),
        ("run_paused", "a_later_cause", "Waiting for the Fonso's last reply", "The Fonso's last reply is paused.", "the reply goes on"),
        ("store_unavailable", "key_unavailable", "Waiting for the Credential Vault", "It's locked or still starting on Studio.", "the vault is ready"),
    ])
    func aMessageNamesWhatItWaitsFor(_ code: String, _ cause: String, _ title: String, _ reason: String, _ end: String) throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let problem = SendProblem.forError(Self.refusal(code, cause: cause), phoneIsOnline: true, at: now, computerName: "Studio")
        #expect(problem.title == title && problem.kind == .waiting)
        #expect(problem.explanation == "\(reason) This message goes out when \(end) and Alfonso is open.")
    }

    /// Ten minutes end the tries of a busy service, but not the wait for a vault that somebody opens in the evening. What holds
    /// the message back after that gets ten minutes of its own.
    @Test(arguments: [("store_unavailable", "key_unavailable"), ("run_paused", "auth_required"), ("session_restoring", "restoring")])
    func aMessageWaitsAsLongAsTheVaultTheBackupOrAPausedReply(_ code: String, _ cause: String) async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let long: ScriptedSender.Answer = .failure(Self.refusal(code, cause: cause))
        let script = ScriptedSender([long, long, .failure(Self.refusal()), .failure(Self.refusal())])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        for (tries, passed) in [(1, 6 * 3_600), (2, 30), (3, 600)] {
            try #require(await eventually {
                let sent = await script.clientMessageIDs.count
                let waits = await sleep.waiting(for: .seconds(30))
                return sent == tries && waits == 1
            }, "try \(tries): \(String(describing: outbox.visibleProblem(for: record.id)))")
            // The first seconds of a wait show nothing.
            clock.now += SendProblem.alertDelay
            #expect(outbox.visibleProblem(for: record.id)?.kind == .waiting)
            clock.now += TimeInterval(passed) - SendProblem.alertDelay
            await sleep.end(.seconds(30))
        }
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .triesEnded })
        #expect(await script.clientMessageIDs == [record.id, record.id, record.id])
    }

    @Test func aNamedWaitOffersOnlyDelete() async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.failure(Self.refusal(retryAfterMs: 120_000))])
        let first = send("first", on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        let second = send("second", on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        try #require(await eventually { await sleep.waiting(for: .seconds(120)) == 1 })
        clock.now += SendProblem.alertDelay
        for record in [first, second] {
            let problem = try #require(outbox.visibleProblem(for: record.id))
            #expect(problem.explanation == "A service on the computer is starting or busy. The message sends when it's ready.")
            #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: false,
                                                       canTryNow: problem.waitsForNamedTime != true) == [.delete])
        }
    }

    @Test func aTryThatCannotReachTheComputerSuspendsTheEnd() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([
            .failure(Self.refusal()), .failure(unreachable), .failure(unreachable), .failure(Self.refusal()),
        ])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        try await pass(30, sleep, clock)
        try #require(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        clock.now = start.addingTimeInterval(700)
        await sleep.end(.seconds(5))
        try #require(await eventually {
            let tries = await script.clientMessageIDs.count
            let waits = await sleep.waiting(for: .seconds(5))
            return tries == 3 && waits == 1
        }, "the end counted while the computer couldn't be reached")
        let problem = try #require(outbox.visibleProblem(for: record.id))
        #expect(problem.title == "Can't reach the computer")
        #expect(problem.explanation == "Your phone can't connect to the computer right now. It keeps trying, and the message sends when it gets through.")

        await sleep.end(.seconds(5))
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .triesEnded },
                "the first end didn't count again")
        await drain()
        #expect(await script.clientMessageIDs.count == 4)
    }

    @Test func sendAgainKeepsTheMessageIDAndStartsAnotherTenMinutes() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.failure(Self.refusal()), .failure(Self.refusal())])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += 600
        await sleep.end(.seconds(30))
        try #require(await eventually { outbox.visibleProblem(for: record.id)?.kind == .triesEnded })

        clock.now += 60
        outbox.sendAgain(recordID: record.id)
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += SendProblem.alertDelay
        #expect(outbox.visibleProblem(for: record.id)?.explanation == "A service on the computer is starting or busy. "
                + "The app keeps trying to send this message until \(time(start.addingTimeInterval(1_260))).")
        await sleep.end(.seconds(30))
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await script.clientMessageIDs == [record.id, record.id, record.id])
    }

    @Test func theNextMessageGoesOnAndDropsTheFirstOnesProblem() async throws {
        let (clock, start) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.failure(Self.refusal("catalog_withdrawn")), .failure(Self.refusal())])
        let sender = RunnerTestSender(route: .occipital, base: script)
        let first = send("first", on: outbox, sender: sender)
        let second = send("second", on: outbox, sender: sender)
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += SendProblem.alertDelay
        #expect(outbox.visibleProblem(for: second.id)?.title == "Waiting for the AI model list")

        clock.now = start.addingTimeInterval(600)
        await sleep.end(.seconds(30))
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        #expect(await script.sent == ["first", "second"])
        #expect(outbox.visibleProblem(for: first.id)?.kind == .triesEnded)
        clock.now += SendProblem.alertDelay
        #expect(outbox.visibleProblem(for: second.id)?.title == "The computer isn't ready")
        #expect(outbox.visibleProblem(for: second.id)?.explanation
            .hasSuffix(" until \(time(start.addingTimeInterval(1_200))).") == true)
    }

    /// The outbox can't say that such a message didn't reach the Fonso, so it
    /// goes on trying it, under the same id and without an end.
    @Test(arguments: [false, true])
    func aMessageThatMayHaveArrivedIsNeverSaidNotToHaveReachedTheFonso(refusedFirst: Bool) async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let refused = ScriptedSender.Answer.failure(Self.refusal("catalog_withdrawn"))
        let script = ScriptedSender((refusedFirst ? [refused] : []) + [.failure(FedFailure.disconnected), refused, refused])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: script))
        if refusedFirst { try await pass(30, sleep, clock) }
        try await pass(5, sleep, clock)
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += 3_600
        await sleep.end(.seconds(30))
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        let problem = try #require(outbox.visibleProblem(for: record.id))
        #expect(problem.kind == .waiting)
        #expect(problem.title == "The computer isn't ready")
        #expect(problem.explanation == "A service on the computer is starting or busy. The message sends when it's ready.")
        await sleep.end(.seconds(30))
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await script.clientMessageIDs.allSatisfy { $0 == record.id })
    }

    // MARK: When the refused message leaves the line

    /// A named wait of two hours, and one of the outbox's own.
    nonisolated private static let waits: [(UInt64?, TimeInterval)] = [(7_200_000, 7_200), (nil, 30)]

    @Test(arguments: waits)
    func deletingTheRefusedMessageSendsTheNextAtOnce(named: UInt64?, seconds: TimeInterval) async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.failure(Self.refusal(retryAfterMs: named))])
        let sender = RunnerTestSender(route: .occipital, base: script)
        let first = send("first", on: outbox, sender: sender)
        try #require(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 })
        let second = send("second", on: outbox, sender: sender)
        await drain()
        #expect(await script.sent == ["first"], "a new message ended the wait of the one before it")

        #expect(await outbox.delete(recordID: first.id))
        #expect(await eventually { !outbox.holds(recordID: second.id) }, "the next message sat out a deleted one's wait")
        #expect(await script.clientMessageIDs == [first.id, second.id])
    }

    /// A refused message can be edited while it also waits for its Fonso's move.
    @Test(arguments: waits)
    func editingTheRefusedMessageSendsTheNextAtOnce(named: UInt64?, seconds: TimeInterval) async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.outcome(.agentMoving), .failure(Self.refusal(retryAfterMs: named))])
        let sender = RunnerTestSender(route: .occipital, base: script)
        let session = session
        outbox.followAgentChats(
            resolve: { _, _ in MessageOutbox.AgentDestination(session: session, computer: nil, sender: sender) },
            refreshLocation: { _ in })
        let store = store()
        let first = SentMessage(text: "first")
        let second = SentMessage(text: "second")
        func enqueue(_ record: SentMessage) {
            outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender,
                           store: store, route: .occipital, agentID: "agent")
        }
        // A new message ends the short wait for a move, so the second one comes only after the refusal.
        enqueue(first)
        try await pass(5, sleep, clock)
        try #require(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 })
        enqueue(second)
        await drain()

        let content = try #require(await outbox.takeForEditing(recordID: first.id))
        #expect(content.text == "first")
        #expect(await eventually { !outbox.holds(recordID: second.id) }, "the next message sat out an edited one's wait")
        #expect(await script.clientMessageIDs == [first.id, first.id, second.id])
    }

    @Test(arguments: waits)
    func deletingTheNextMessageKeepsTheRefusedOneWaiting(named: UInt64?, seconds: TimeInterval) async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let script = ScriptedSender([.failure(Self.refusal(retryAfterMs: named))])
        let sender = RunnerTestSender(route: .occipital, base: script)
        let first = send("first", on: outbox, sender: sender)
        let second = send("second", on: outbox, sender: sender)
        try #require(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 })
        #expect(await outbox.delete(recordID: second.id))
        await drain()
        #expect(await sleep.waiting(for: .seconds(seconds)) == 1)
        #expect(await script.clientMessageIDs == [first.id])
    }

    @Test(arguments: waits)
    func movingToAnotherComputerEndsTheWaitOfTheOneThatRefused(named: UInt64?, seconds: TimeInterval) async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let refusing = ScriptedSender([.failure(Self.refusal(retryAfterMs: named))])
        let taking = ScriptedSender([])
        let record = send(on: outbox, sender: RunnerTestSender(route: .occipital, base: refusing))
        try #require(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 })
        outbox.register(sender: RunnerTestSender(route: .occipital, base: taking), session: session,
                        computer: "other", route: .occipital)
        await drain()
        #expect(await taking.clientMessageIDs.isEmpty)

        outbox.conversation(session, runsOn: "other")
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await refusing.clientMessageIDs == [record.id])
        #expect(await taking.clientMessageIDs == [record.id])
    }

    @Test func movingToAnotherChatEndsTheWaitButOtherNewsOfTheFonsoDoesNot() async throws {
        let (clock, _) = try noonClock()
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let refusing = ScriptedSender([.outcome(.agentMoving), .failure(Self.refusal(retryAfterMs: 7_200_000))])
        let taking = ScriptedSender([])
        let place = FonsoPlace(.init(session: session, computer: nil,
                                     sender: RunnerTestSender(route: .occipital, base: refusing)))
        outbox.followAgentChats(resolve: { _, _ in place.destination }, refreshLocation: { _ in })
        let record = SentMessage(text: "Keep these words")
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [],
                       sender: place.destination.sender, store: store(), route: .occipital, agentID: "agent")
        try await pass(5, sleep, clock)
        try #require(await eventually { await sleep.waiting(for: .seconds(7_200)) == 1 })
        outbox.agentChatChanged("agent")
        await drain()
        #expect(await sleep.waiting(for: .seconds(7_200)) == 1)
        #expect(await refusing.clientMessageIDs == [record.id, record.id])

        place.destination = .init(session: "new chat", computer: nil,
                                  sender: RunnerTestSender(route: .occipital, base: taking))
        outbox.agentChatChanged("agent")
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await taking.clientMessageIDs == [record.id])
        #expect(await refusing.clientMessageIDs == [record.id, record.id])
    }

    // MARK: Across a restart

    private func persistence() -> (OutboxPersistence, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("refusal-wait-disk-\(UUID())")
        return (OutboxPersistence(directory: directory), directory)
    }

    @Test func aRestartKeepsTheEnd() async throws {
        let (clock, start) = try noonClock()
        let (disk, directory) = persistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = SentMessage(text: "Keep these words")
        let firstSleep = HeldSleep()
        let firstRun = MessageOutbox(persistence: disk,
                                     sleep: { await firstSleep.sleep($0) }, now: { clock.now })
        firstRun.enqueue(record: record, session: session, computer: nil, attachments: [],
                         sender: RunnerTestSender(route: .occipital, base: ScriptedSender([.failure(Self.refusal())])),
                         store: store(), route: .occipital)
        try #require(await eventually { await firstSleep.waiting(for: .seconds(30)) == 1 })
        await firstRun.flushPersistenceForTesting()
        firstRun.stop()

        clock.now = start.addingTimeInterval(580)
        let script = ScriptedSender(Array(repeating: .failure(Self.refusal()), count: 5))
        let sender = RunnerTestSender(route: .occipital, base: script)
        let sleep = HeldSleep()
        let secondRun = makeOutbox(sleep, clock)
        defer { secondRun.stop() }
        await secondRun.start(persistence: disk, store: store()) { _, _ in sender }
        try await pass(20, sleep, clock)
        #expect(await eventually { secondRun.visibleProblem(for: record.id)?.kind == .triesEnded })
        #expect(await script.clientMessageIDs == [record.id])

        await secondRun.flushPersistenceForTesting()
        let thirdRun = makeOutbox(HeldSleep(), clock)
        defer { thirdRun.stop() }
        await thirdRun.start(persistence: disk, store: store()) { _, _ in sender }
        #expect(thirdRun.visibleProblem(for: record.id)?.kind == .triesEnded)
        #expect(thirdRun.allowsSendingAgain(recordID: record.id))
        #expect(await script.clientMessageIDs == [record.id])
    }

    /// A message whose last try never reached the computer has no end, so it
    /// is tried on the next start however long the app was closed.
    @Test(arguments: [false, true])
    func anEndThatPassedWhileTheAppWasClosedHoldsTheMessageUntried(couldNotReachComputer: Bool) async throws {
        let (clock, start) = try noonClock()
        let (disk, directory) = persistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let refusal = try #require(Self.refusal("catalog_withdrawn", cause: "trust_record_unreadable")
            .transientRunnerRefusal(on: .occipital))
        var wait = RunnerRefusalWait(refusal, at: start)
        wait.suspended = couldNotReachComputer
        await disk.save(OutboxPersistence.Stored(
            recordID: "closed", session: session, text: "Keep these words", createdAt: start, attachments: [],
            phase: .pending, problem: nil, mayHaveArrived: false, route: .occipital, lastAttemptRoute: .occipital,
            refusalWait: wait), attachments: [])
        clock.now = start.addingTimeInterval(601)
        let script = ScriptedSender([])
        let outbox = makeOutbox(HeldSleep(), clock)
        defer { outbox.stop() }
        await outbox.start(persistence: disk, computerName: { _ in "Studio" }, store: store()) { _, _ in
            RunnerTestSender(route: .occipital, base: script)
        }
        if couldNotReachComputer {
            #expect(await eventually { !outbox.holds(recordID: "closed") })
            #expect(await script.clientMessageIDs == ["closed"])
        } else {
            #expect(await eventually { outbox.visibleProblem(for: "closed")?.kind == .triesEnded })
            await drain()
            #expect(outbox.visibleProblem(for: "closed")?.explanation == "Studio couldn't check the list of AI models.")
            #expect(await script.clientMessageIDs.isEmpty)
        }
    }

    /// Files from builds without an end don't say when the first refusal came.
    @Test func aMessageSavedWithoutAnEndCountsFromTheNextRefusal() async throws {
        let (clock, start) = try noonClock()
        let (disk, directory) = persistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        await disk.save(OutboxPersistence.Stored(
            recordID: "older", session: session, text: "Keep these words", createdAt: start.addingTimeInterval(-7_200),
            attachments: [], phase: .pending, problem: nil, mayHaveArrived: false, route: .occipital,
            lastAttemptRoute: .occipital), attachments: [])
        let sleep = HeldSleep()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = RunnerTestSender(route: .occipital, base: ScriptedSender([.failure(Self.refusal())]))
        await outbox.start(persistence: disk, store: store()) { _, _ in sender }
        try #require(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        clock.now += SendProblem.alertDelay
        #expect(outbox.visibleProblem(for: "older")?.explanation
            .hasSuffix(" until \(time(start.addingTimeInterval(600))).") == true)
    }
}
