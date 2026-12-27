import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AgentQuietTests {
    @Test(arguments: ["person-hold", "restart-hold", "restart-clear", "person-clear", "three-layers-active"])
    func fullFleetRoutesQuietWithoutChangingTheRunningAgent(_ name: String) throws {
        let row = try Self.fleetRow(name)
        let expectedSleep: AgentQuiet.State? = ["person-hold", "restart-hold", "restart-clear"].contains(name)
            ? .person(nil) : nil
        #expect(row.quiet.sleep == expectedSleep)
        #expect(row.quiet.doNotDisturb == (name == "three-layers-active" ? .person(1_700_000_120_000) : nil))
        #expect(row.state == .running)
        #expect(AgentPagePresentation.stateLine(for: row, now: Date()).text == "Idle")
        let data = try JSONEncoder().encode(row)
        #expect(try JSONDecoder().decode(AgentFleetRow.self, from: data).quiet == row.quiet)
    }

    @Test func clearingIndefiniteAgentQuietLeavesIndefiniteFleetQuietVisible() async throws {
        let row = try Self.fleetRow("user-layers-indefinite")
        let clear = try FedManagementClient.decodeReply(body: Self.vector("clear-agent"), method: FedOperation.dndClear.rawValue)
        let client = QuietTestClient(tracked: .success(clear))
        let source = AgentPageSource(row: row, client: client, computerName: nil)
        source.writeQuiet = { change in
            let confirmation = try await client.changeAgentQuiet(change, agentID: row.id)
            return confirmation.layers(updating: row.quietLayers)
        }

        #expect(source.row.quiet.doNotDisturb == .person(nil))
        #expect(AgentQuietWords.detail(.doNotDisturb, state: source.row.quiet.doNotDisturb, name: "ALF")
                == "On until you turn it off")
        await source.changeQuiet(.end(.doNotDisturb))
        #expect(source.row.quiet.doNotDisturb == .fleet(nil))
        #expect(source.row.quiet.doNotDisturb?.canEnd == false)
        #expect(AgentQuietWords.detail(.doNotDisturb, state: source.row.quiet.doNotDisturb, name: "ALF")
                == "All Fonsos are quiet until Do not disturb is turned off.")
        #expect(source.quietNotices.isEmpty)
        let items = HomeFleetAssembler.assemble(rows: [source.row], pendingAsks: [], activeID: row.id,
                                                filter: FleetFilter(), face: { _ in nil }).dockItems
        #expect(items.map(\.quietMark) == [.doNotDisturb])
        #expect(await client.operations == [.dndClear])
    }

    @Test func unknownLayersAndClaimsNeverFailOrDraw() throws {
        let sample = try Self.vector("fleet-person-hold")
        let changed = String(decoding: sample, as: UTF8.self)
            .replacingOccurrences(of: "\"person\"", with: "\"new_claim\"")
        let unknownClaim = try Self.fleetRow(bytes: Data(changed.utf8))
        #expect(unknownClaim.quiet.sleep == nil)
        #expect(QuietMark(unknownClaim.quiet) == nil)
        let move = changed.replacingOccurrences(of: "new_claim", with: "move")
        #expect(try Self.fleetRow(bytes: Data(move.utf8)).quiet.sleep == nil)
        let future = String(decoding: sample, as: UTF8.self)
            .replacingOccurrences(of: "move_hold", with: "new_layer")
        let unknownLayer = try Self.fleetRow(bytes: Data(future.utf8))
        #expect(unknownLayer.quietLayers.first?.layer == "new_layer")
        #expect(QuietMark(unknownLayer.quiet) == nil)
        let restart = String(decoding: sample, as: UTF8.self)
            .replacingOccurrences(of: "\"person\"", with: "\"restart\"")
        #expect(try QuietMark(Self.fleetRow(bytes: Data(restart.utf8)).quiet) == .restartSleep)
    }

    @Test func watchSetsKeepsAndRemovesDNDLayers() throws {
        func watch(_ name: String) throws -> Data {
            try Self.fixture("phone-watch-v1/fleet.status_watch/\(name).json")
        }
        var reducer = FleetStatusWatch()
        _ = try reducer.apply(watch("dnd-set"))
        let partial = try #require(try reducer.apply(watch("dnd-partial-expiry"))?.first)
        #expect(AgentQuiet(partial.quietLayers ?? []).doNotDisturb == .person(1_700_000_120_000))
        let cleared = try #require(try reducer.apply(watch("dnd-clear"))?.first)
        #expect(cleared.quietLayers == nil)
        let move = try #require(try reducer.apply(watch("dnd-move-hold-set"))?.first(where: { $0.quietLayers != nil }))
        #expect(move.quietLayers?.first?.layer == "move_hold")
        #expect(QuietMark(AgentQuiet(move.quietLayers ?? [])) == nil)
    }

    @Test(arguments: ["set-agent", "set-agent-indefinite", "set-fleet", "clear-agent", "person-hold", "person-clear",
                      "restart-hold", "restart-clear"])
    func successfulWriteRepliesGoThroughTheProductionDecoder(_ name: String) async throws {
        let vector = try Self.vector(name)
        let request = try #require(try Self.object(vector)["request"] as? [String: Any])
        let operation = try #require((request["method"] as? String).flatMap(FedOperation.init(rawValue:)))
        let params = try #require(request["params"] as? [String: Any])
        let kind: AgentQuiet.Kind = (name.hasPrefix("person-") || name.hasPrefix("restart-")) ? .sleep : .doNotDisturb
        let change: AgentQuietChange = operation == .dndSet ? .set(kind, untilMs: params["until_ms"] as? Int64) : .end(kind)
        let body = try FedManagementClient.decodeReply(body: vector, method: operation.rawValue)
        let reply = try AgentQuietWriteReply.decode(body, for: change)
        #expect(reply.ok)
        if operation == .dndClear { #expect(reply.cleared == true) }
        if kind == .sleep {
            #expect(reply.held == (name != "person-clear"))
            #expect(reply.heldBy?.map(\.claim) == (name == "person-clear" ? [] : name == "restart-hold" ? ["person", "restart"] : ["person"]))
            if name == "restart-hold" { #expect(reply.heldBy?.last?.untilMs == 1_700_000_060_000) }
        }
        #expect(change.operation == operation)
        #expect(operation.isMutation)
        if name != "set-fleet", !name.hasPrefix("restart-") {
            let actual = try Self.object(JSONSerialization.data(withJSONObject: change.params(agentID: "agent_*")))
            #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: params))
        }
    }

    @Test(arguments: ["set-fleet-indefinite", "clear-fleet-indefinite"])
    func indefiniteFleetWriteSamplesUseTheOrdinaryQuietReplyShape(_ name: String) throws {
        // Fleet and agent writes share a reply shape, but the phone only sends agent writes.
        let change: AgentQuietChange = name == "set-fleet-indefinite" ? .set(.doNotDisturb, untilMs: nil) : .end(.doNotDisturb)
        let body = try FedManagementClient.decodeReply(body: Self.vector(name), method: change.operation.rawValue)
        let reply = try AgentQuietWriteReply.decode(body, for: change)
        #expect(reply.ok)
        #expect(reply.replacedUntilMs == (change.operation == .dndSet ? 1_700_000_060_000 : nil))
        #expect(reply.cleared == (change.operation == .dndClear ? true : nil))
    }

    @Test func wakeRemovesPersonSleepButKeepsTheMovesHold() async throws {
        let row = try Self.fleetRow("restart-hold")
        let wake = try FedManagementClient.decodeReply(body: Self.vector("person-wake-move-remains"), method: FedOperation.dndClear.rawValue)
        let client = QuietTestClient(tracked: .success(wake))
        let source = AgentPageSource(row: row, client: client, computerName: nil)
        source.writeQuiet = { change in
            let confirmation = try await client.changeAgentQuiet(change, agentID: row.id)
            return confirmation.layers(updating: row.quietLayers)
        }

        #expect(source.row.quiet.sleep == .person(nil))
        await source.changeQuiet(.end(.sleep))
        #expect(await client.operations == [.dndClear])
        #expect(source.row.quietLayers == [.init(layer: "move_hold", untilMs: nil,
                                                heldBy: [.init(claim: "move", untilMs: nil)])])
        #expect(source.row.quiet.sleep == nil)
        #expect(QuietMark(source.row.quiet) == nil)
        #expect(source.quietNotices.isEmpty)
    }

    @Test(arguments: [
        ("refused-until-not-in-future", "until_not_in_future", "Choose a time that hasn't passed yet."),
        ("refused-unknown-head", "unknown_head", "The computer couldn't find ALF."),
        ("refused-blank-agent", "invalid_request", "The computer couldn't use this choice."),
        ("refused-unknown-scope-kind", "invalid_request", "The computer couldn't use this choice."),
        ("refused-not-operator", "operator_required", "This phone doesn't have permission to change this."),
    ])
    func refusalsUsePhoneWordingByCode(_ sample: String, _ code: String, _ words: String) async throws {
        let record = try Self.object(Self.vector(sample))
        let error = try #require(record["reply"] as? [String: Any])
        let client = QuietTestClient(tracked: .failure(try Self.refusal(error)))
        do {
            _ = try await client.changeAgentQuiet(.end(.sleep), agentID: "agent_*")
            Issue.record("Expected the fixture's refusal")
        } catch {
            #expect(error.managementCode == code)
            #expect(AgentQuietWords.refusal(error, kind: .sleep, name: "ALF") == words)
        }
        #expect(await client.operations == [.dndClear])
    }

    @Test(arguments: [AgentQuietChange.set(.sleep, untilMs: nil), .end(.doNotDisturb)])
    func aFonsoOnTheMoveIsWorded(_ change: AgentQuietChange) async {
        for (code, words) in [
            ("agent_move_frozen", "ALF is moving to another computer. Try again once the move is done."),
            ("agent_move_released", "ALF has moved to another computer."),
        ] {
            let client = QuietTestClient(tracked: .failure(FedFailure.moduleError(code: code, message: "text no page may show")))
            do {
                _ = try await client.changeAgentQuiet(change, agentID: "agent_*")
                Issue.record("Expected the refusal")
            } catch {
                #expect(AgentQuietWords.refusal(error, kind: change.kind, name: "ALF") == words)
            }
            #expect(await client.operations == [change.operation])
        }
    }

    @Test(arguments: [
        ("refused-person-route-required", AgentQuiet.Kind.sleep, "Only a person's controls can change Sleep."),
        ("refused-user-dnd-person-route-required", AgentQuiet.Kind.doNotDisturb, "This phone doesn't have permission to change this."),
    ])
    func indefiniteWriteRefusalsUsePhoneCopyAndLeaveStateAlone(_ sample: String, _ kind: AgentQuiet.Kind, _ words: String) async throws {
        let record = try Self.object(Self.vector(sample))
        let frame = try #require(record["reply"] as? [String: Any])
        let refusal = try Self.refusal(frame, operation: .dndSet)
        #expect(refusal.managementCode == "person_route_required")
        let row = try Self.fleetRow("person-clear")
        let client = QuietTestClient(tracked: .failure(refusal))
        let source = AgentPageSource(row: row, client: client, computerName: nil)
        source.writeQuiet = { change in
            let confirmation = try await client.changeAgentQuiet(change, agentID: row.id)
            return confirmation.layers(updating: row.quietLayers)
        }

        await source.changeQuiet(.set(kind, untilMs: nil))
        #expect(source.row.quiet == row.quiet)
        #expect(source.quietNotices == [kind: words])
        #expect(await client.operations == [.dndSet])
    }

    @Test func lostReplyReadsFleetOnTheSameClientWithoutResending() async throws {
        let bytes = try Self.vector("fleet-person-hold")
        let body = try FedManagementClient.decodeReply(body: bytes, method: FedOperation.fleetStatus.rawValue)
        let client = QuietTestClient(tracked: .failure(URLError(.networkConnectionLost)), fleet: body)
        let change = AgentQuietChange.set(.sleep, untilMs: nil)
        let confirmation = try await client.changeAgentQuiet(change, agentID: "agent_*")
        #expect(AgentQuiet(confirmation.layers(updating: [])).sleep == .person(nil))
        #expect(await client.operations == [.dndSet, .fleetStatus])
    }

    @Test func lostReplyWithoutAMatchingRowDoesNotConfirm() async throws {
        let bytes = try Self.vector("fleet-person-clear")
        let body = try FedManagementClient.decodeReply(body: bytes, method: FedOperation.fleetStatus.rawValue)
        let client = QuietTestClient(tracked: .failure(URLError(.networkConnectionLost)), fleet: body)
        await #expect(throws: AgentQuietWriteProblem.unconfirmed) {
            _ = try await client.changeAgentQuiet(.set(.sleep, untilMs: nil), agentID: "agent_*")
        }
        #expect(await client.operations == [.dndSet, .fleetStatus])
    }

    @Test func choicesUseLocalMorningAndNeverWriteFleetScope() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 21)))
        let expected = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 8)))
        let morning = AgentQuietWords.Choice.morning.change(for: .sleep, now: now, calendar: calendar)
        #expect(morning == .set(.sleep, untilMs: Int64(expected.timeIntervalSince1970 * 1000)))
        #expect(AgentQuietWords.Choice.hour.change(for: .doNotDisturb, now: now, calendar: calendar)
                == .set(.doNotDisturb, untilMs: Int64(now.timeIntervalSince1970 * 1000) + 3_600_000))
        #expect(AgentQuietWords.choices(state: .fleet(1)) == [.hour, .morning, .indefinite])
        #expect(AgentQuietWords.choices(state: .agentSelf(1)) == [.hour, .morning, .indefinite])
        #expect(AgentQuietWords.choices(state: .person(nil)) == [.hour, .morning, .indefinite, .end])
        #expect((morning?.params(agentID: "ALF")["scope"] as? [String: String]) == ["kind": "agent_move", "agent_id": "ALF"])
    }

    /// With words, and as a photo alone.
    @Test(arguments: ["Hello ALF", ""], [false, true])
    func aMessageWaitsForWakeThenSendsEvenIfWakeIsRefused(_ text: String, _ refuse: Bool) async throws {
        let wake = try FedManagementClient.decodeReply(body: Self.vector("person-clear"), method: FedOperation.dndClear.rawValue)
        let error = try Self.refusal(["code": "operator_required", "message": "Never put this in the interface"])
        let client = QuietTestClient(tracked: refuse ? .failure(error) : .success(wake))
        let row = try Self.fleetRow("person-hold")
        let source = AgentPageSource(row: row, client: client, computerName: nil)
        let gate = WakeGate()
        source.writeQuiet = { change in
            await gate.waitForReply()
            let confirmation = try await client.changeAgentQuiet(change, agentID: row.id)
            return confirmation.layers(updating: row.quietLayers)
        }
        let sender = QuietTestSender(source: source)
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        outbox.wakeBeforeSend = { id, written in
            #expect(id == row.id && written == nil)
            await source.wakeBeforeSending()
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory)
        let message = SentMessage(text: text)
        let photos = text.isEmpty ? [MessageAttachment(mime: "image/png", filename: "image.png", data: Data([1]))] : []
        await store.append(message, forSession: "chat")
        outbox.enqueue(record: message, session: "chat", computer: nil, attachments: photos, sender: sender,
                       store: store, route: .occipital, agentID: row.id)
        try #require(await WatchTestSupport.eventually { gate.waiting })
        #expect(await sender.sent == [])
        #expect(source.row.quiet.sleep == .person(nil))
        gate.reply()
        try #require(await WatchTestSupport.eventually { await sender.sent.count == 1 })
        #expect(await client.operations == [.dndClear])
        #expect(await sender.sent == [text])
        #expect(await sender.sleepWhenSent == (refuse ? .person(nil) : nil))
        #expect(source.quietNotices[.sleep] == (refuse ? "This phone doesn't have permission to change this." : nil))
        #expect(source.quietNotices[.doNotDisturb] == nil)
    }

    /// A phone without a network at 21:00 sends its message at 23:00. A Sleep from 22:00 goes on; one that was there when the
    /// person wrote ends.
    @Test(arguments: [(-3600.0, false), (3600.0, true)])
    func aMessageThatWaitedEndsOnlyAnOlderSleep(_ writtenAfterTheSleep: TimeInterval, _ wakes: Bool) async throws {
        let asleep = try Self.fleetRow("person-hold")
        var awake = asleep
        awake.quietLayers = []
        let source = AgentPageSource(row: awake, client: QuietTestClient(), computerName: nil)
        var ended = 0
        source.writeQuiet = { _ in ended += 1; return [] }
        #expect(source.fellAsleepAt == nil)
        source.update(row: asleep, needsYou: nil, creature: nil)
        let began = try #require(source.fellAsleepAt)

        await source.wakeBeforeSending(messageFrom: began.addingTimeInterval(writtenAfterTheSleep))
        #expect(ended == (wakes ? 1 : 0))
        if !wakes {
            // A message that goes out right away always wakes the Fonso.
            await source.wakeBeforeSending()
            #expect(ended == 1)
        }
        #expect(source.fellAsleepAt == nil, "a Fonso that's awake has no Sleep to compare with")
    }

    /// Nobody knows how old a Sleep is that was there first, so the person's message ends it.
    @Test func aSleepThatWasThereFromTheStartEnds() async throws {
        let source = AgentPageSource(row: try Self.fleetRow("person-hold"), client: QuietTestClient(), computerName: nil)
        var ended = 0
        source.writeQuiet = { _ in ended += 1; return [] }
        await source.wakeBeforeSending(messageFrom: .distantPast)
        #expect(ended == 1)
    }

    static func fixture(_ path: String) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        return try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func vector(_ name: String) throws -> Data { try fixture("agent-dnd-v1/\(name).json") }

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func fleetRow(_ name: String) throws -> AgentFleetRow {
        try fleetRow(bytes: vector("fleet-\(name)"), bare: name == "three-layers-active")
    }

    private static func fleetRow(bytes: Data, bare: Bool = false) throws -> AgentFleetRow {
        let data = bare ? bytes : try FedManagementClient.decodeReply(body: bytes, method: FedOperation.fleetStatus.rawValue)
        let identity = Data(#"{"incarnation":"id","generation":1,"token":"id:1","unchanged":false,"agents":[{"agentId":"agent_*","displayName":"ALF","tag":"alf","labels":[],"role":"assistant"}]}"#.utf8)
        var cache = AgentFleetJoinCache()
        return try #require(cache.update(identity: .success(identity), residence: .success(data)).rows.first)
    }

    private static func refusal(_ frame: [String: Any], operation: FedOperation = .dndClear) throws -> any Error {
        let data = try JSONSerialization.data(withJSONObject: frame)
        do {
            _ = try FedManagementClient.decodeReply(body: data, method: operation.rawValue)
            throw CocoaError(.fileReadCorruptFile)
        } catch { return error }
    }
}

actor QuietTestClient: ManagementClient {
    private let tracked: Result<Data, any Error>
    private let fleet: Data?
    private(set) var operations: [FedOperation] = []

    init(tracked: Result<Data, any Error> = .failure(URLError(.unsupportedURL)), fleet: Data? = nil) {
        self.tracked = tracked
        self.fleet = fleet
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let operation = FedOperation(rawValue: method) { operations.append(operation) }
        if method == FedOperation.fleetStatus.rawValue, let fleet { return fleet }
        throw URLError(.unsupportedURL)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        if let operation = FedOperation(rawValue: method) { operations.append(operation) }
        do { return .init(body: try tracked.get(), effect: "effect") }
        catch { throw ManagementTrackedCallError(effect: "effect", underlying: error) }
    }
}

@MainActor private final class WakeGate {
    private var resume: CheckedContinuation<Void, Never>?
    var waiting: Bool { resume != nil }
    func waitForReply() async { await withCheckedContinuation { resume = $0 } }
    func reply() { resume?.resume(); resume = nil }
}

private actor QuietTestSender: AlfonChatSender {
    let source: AgentPageSource
    private(set) var sent: [String] = []
    private(set) var sleepWhenSent: AgentQuiet.State?

    init(source: AgentPageSource) { self.source = source }

    func availability() async -> AlfonChatAvailability { .available }

    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        sleepWhenSent = await source.row.quiet.sleep
        sent.append(message)
        return .delivered
    }
}
