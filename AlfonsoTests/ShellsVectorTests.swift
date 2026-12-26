import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// AFT's `shells/v1` samples, copied byte for byte from aft's tag
/// `shells-v1-samples-3` (pinned in project.yml, which checks every file
/// against the tag). The folder's README.md is the contract.
enum ShellsSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/shells-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> Any {
        try JSONSerialization.jsonObject(with: data(name))
    }

    static func bytes(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    /// One `shells.list` reply as the phone receives it: the Response
    /// envelope `{"result": …}` through the client's own reply decoder.
    static func listReply(_ reply: Any) throws -> ShellListReply {
        let body = try bytes(["result": reply])
        let result = try FedManagementClient.decodeReply(body: body, method: FedOperation.shellsList.rawValue)
        return try ShellsWire.decoder().decode(ShellListReply.self, from: result)
    }

    static func stopExchanges() throws -> [(taskID: String, request: NSDictionary, body: Data, reply: ShellStopReply)] {
        let file = try #require(try object("stop.json") as? [[String: Any]])
        return try file.map { exchange in
            #expect(exchange["method"] as? String == FedOperation.shellsStop.rawValue)
            let request = try #require(exchange["request"] as? NSDictionary)
            let envelope = try bytes(["result": try #require(exchange["reply"])])
            let body = try FedManagementClient.decodeReply(body: envelope, method: FedOperation.shellsStop.rawValue)
            return (try #require(request["task_id"] as? String), request, body, try ShellStopReply.read(body))
        }
    }

    /// One StreamData payload as a watch hands it on.
    static func notice(_ payload: Any, method: FedOperation) throws -> Data {
        FedManagementWatch.normalised(
            try bytes(payload), verbatim: FedManagementClient.verbatimReplyOperations.contains(method.rawValue))
    }

    static func watchNotices() throws -> [Data] {
        let file = try #require(try object("watch.json") as? [String: Any])
        let reply = try #require(file["reply"] as? [Any])
        return try reply.map { try notice($0, method: .shellsWatch) }
    }

    /// The StreamData payloads of one of the four `shells.output`
    /// subscriptions, as its watch hands them on.
    static func outputNotices(_ index: Int) throws -> [Data] {
        let file = try #require(try object("output.json") as? [[String: Any]])
        let reply = try #require(file[index]["reply"] as? [Any])
        return try reply.map { try notice($0, method: .shellsOutput) }
    }

    /// The four `shells.output` subscriptions: each request and its entries.
    static func outputs() throws -> [(request: [String: Any], entries: [ShellOutputEntry])] {
        let file = try #require(try object("output.json") as? [[String: Any]])
        return try file.map { subscription in
            let request = try #require(subscription["request"] as? [String: Any])
            let reply = try #require(subscription["reply"] as? [Any])
            let entries = try reply.map {
                try ShellsWire.decoder().decode(ShellOutputEntry.self, from: try notice($0, method: .shellsOutput))
            }
            return (request, entries)
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The request bodies, exactly as the phone sends them: the client's own
/// wire conversion, with nothing of this device added.
enum ShellsWireBody {
    static func object(_ method: FedOperation, _ params: [String: any Sendable]) throws -> NSDictionary {
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method.rawValue)
        return try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
    }

    /// `method body`, with the body's keys sorted.
    static func line(_ method: FedOperation, _ params: [String: any Sendable]) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: object(method, params), options: [.sortedKeys])
        return method.rawValue + " " + String(decoding: body, as: UTF8.self)
    }
}

@MainActor
struct ShellsVectorTests {
    // MARK: The pin

    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try ShellsSamples.data("SHA256SUMS")
        #expect(ShellsSamples.sha256(sums) == "ca40bd17cefe9ca3d21dcbec2eec85a6cc99da1b9b2472596a5f3b6ba55c8e19")
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            listed.insert(String(parts[1]))
            #expect(ShellsSamples.sha256(try ShellsSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) changed")
        }
        #expect(listed == ["list.json", "watch.json", "output.json", "errors.json", "stop.json",
                           "running-output.json", "running-watch.json"])
        let held = Set(try FileManager.default.contentsOfDirectory(atPath: ShellsSamples.folder.path))
        #expect(held == listed.union(["README.md", "SHA256SUMS"]))
    }

    // MARK: shells.list

    @Test func theListDecodesEveryRowThroughTheReplyDecoder() throws {
        let file = try #require(try ShellsSamples.object("list.json") as? [String: Any])
        let reply = try ShellsSamples.listReply(try #require(file["reply"]))
        #expect(reply.rows.count == 7)
        #expect(reply.rows.map(\.kind) == ["foreground", "background", "pty", "background", "background", "remote", "remote"])
        let first = reply.rows[0]
        #expect(first.taskId == "bash-0123456789abcdef")
        #expect(first.holder == ShellHolder(kind: "agent", agentId: "agent-alf", scopeRef: nil, executionId: nil, harness: nil))
        #expect(first.command == "TOKEN=<REDACTED_SECRET> cargo test")
        #expect(first.callId == "call-bash-0123456789abcdef")
        #expect(first.outputBytes == ShellOffsets(stdout: 95, stderr: 0))
        #expect(first.lastOutputAtMs == 1_800_000_000_250)
        let worker = reply.rows[1]
        #expect(worker.holder.kind == "worker" && worker.holder.executionId == "bg_worker_cedar")
        #expect(worker.holder.scopeRef == "scope:worker-cedar")
        // The 2 KiB truncated command.
        let long = reply.rows[3]
        #expect(long.commandTruncated == true && long.command.utf8.count == 2048)
        #expect(ShellsWording.commandLine(long).hasSuffix("…"))
        // The plain session no agent owns has no agent, so the phone drops it.
        let unattributed = reply.rows[4]
        #expect(unattributed.holder.kind == "unattributed" && unattributed.holder.harness == "opencode")
        #expect(unattributed.agentID == nil && unattributed.title == nil && unattributed.session == nil)
        // A remote job before the runner accepted it: no host, no output yet.
        let queued = reply.rows[6]
        #expect(queued.state == "queued" && queued.remote?.phase == "queued" && queued.remote?.host == nil)
        #expect(queued.lastOutputAtMs == nil)
        #expect(reply.rows[5].remote?.host == "ovh-1")
        var state = ShellListState()
        state.replace(with: reply.rows)
        #expect(state.rows.count == 6)
        #expect(state.rows["bash-5123456789abcdef"] == nil)
    }

    @Test func theErrorsDecodeAsRefusalsAndAnUnknownAgentAsAnEmptyList() throws {
        let file = try #require(try ShellsSamples.object("errors.json") as? [String: Any])
        for (key, code) in [("agent_scoped_route", "shells_operator_required"),
                            ("shell_not_found", "shell_not_found"), ("invalid_params", "invalid_params")] {
            let body = try ShellsSamples.bytes(try #require(file[key]))
            let error = #expect(throws: ManagementCallError.self) {
                _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.shellsList.rawValue)
            }
            #expect(error?.code == code)
        }
        let unknown = try ShellsSamples.listReply(try #require(file["unknown_agent"]))
        #expect(unknown.rows.isEmpty)
        #expect(unknown.unknownAgentIds == ["agent-never-seen"])
    }

    @Test func stopExchangesUseTheTrackedAFTRouteAndReadEveryReply() throws {
        let samples = try ShellsSamples.stopExchanges()
        try #require(samples.map(\.reply.result) == ["stopped", "already_finished", "stop_pending", "stop_unconfirmed", "not_found"])
        for sample in samples {
            #expect(try ShellsWireBody.object(.shellsStop, ShellsRequest.stop(taskID: sample.taskID)) == sample.request)
            #expect((sample.reply.row?.taskId ?? sample.reply.taskId) == sample.taskID)
        }
        #expect(FedOperation.shellsStop.isMutation)
        #expect(FedManagementClient.moduleOverrides[FedOperation.shellsStop.rawValue] == "aft")
        #expect(samples[0].reply.row?.endReason == "killed")
        #expect(samples[0].reply.row?.stoppedBy == "person")
        #expect(samples[0].reply.row?.endedAtMs == 1_800_000_001_000)
        #expect(samples[1].reply.row?.exit?.code == 0)
        #expect(samples[2].reply.row?.state == "running")
        #expect(samples[3].reply.row?.endReason == "lost")
        #expect(samples[4].reply.row == nil)
        let errors = try #require(try ShellsSamples.object("errors.json") as? [String: Any])
        let refusal = try ShellsSamples.bytes(try #require(errors["shells_read_only"]))
        let error = #expect(throws: ManagementCallError.self) {
            _ = try FedManagementClient.decodeReply(body: refusal, method: FedOperation.shellsStop.rawValue)
        }
        #expect(error?.code == "shells_read_only")
    }

    // MARK: shells.watch

    /// The split initial resync, a new row, queued to running, the end, the
    /// removal after 30 minutes, a status, and a lagged resync, applied in
    /// order through the tab's own notice path.
    @Test func theWatchAppliesResyncUpsertRemoveAndLagged() throws {
        let notices = try ShellsSamples.watchNotices()
        #expect(notices.count == 8)
        let model = ShellsTabModel(agentID: "agent-alf", client: ShellsStubClient())
        var rows: [String: ShellRow] { model.state.rows }

        // Part 0 of the split resync isn't the list yet.
        try model.apply(notice: notices[0])
        #expect(!model.state.hasList)
        #expect(rows.isEmpty)
        #expect(model.state.cursor == nil)
        try model.apply(notice: notices[1])
        #expect(model.state.hasList)
        #expect(Set(rows.keys) == [
            "bash-0123456789abcdef", "bash-1123456789abcdef", "bash-2123456789abcdef", "bash-3123456789abcdef",
        ])
        #expect(model.state.cursor == "watch-1")

        try model.apply(notice: notices[2])
        #expect(rows["bash-7123456789abcdef"]?.holder.kind == "worker")
        #expect(model.state.cursor == "watch-2")
        try model.apply(notice: notices[3])
        #expect(rows["bash-3123456789abcdef"]?.state == "running")
        #expect(rows["bash-3123456789abcdef"]?.remote?.phase == "running")
        try model.apply(notice: notices[4])
        let ended = try #require(rows["bash-3123456789abcdef"])
        #expect(ended.hasEnded && ended.revision == 3 && ended.exit?.code == 0 && ended.endReason == "exited")
        // An ended shell is drawn after the running ones.
        #expect(model.rows.last?.taskId == "bash-3123456789abcdef")
        try model.apply(notice: notices[5])
        #expect(rows["bash-3123456789abcdef"] == nil)
        #expect(rows.count == 4)
        try model.apply(notice: notices[6])
        #expect(model.state.cursor == "watch-6")
        #expect(rows.count == 4)

        // A lagged resync replaces the list.
        try model.apply(notice: notices[7])
        #expect(Set(rows.keys) == ["bash-0123456789abcdef"])
        #expect(model.state.cursor == "watch-7")
    }

    /// The watch is opened for one agent: `agent_ids` is always sent, and
    /// `include_workers` says which chip is chosen. The resume point is the
    /// opaque cursor, sent back as served.
    @Test func theRequestBodiesAreExact() throws {
        #expect(try ShellsWireBody.object(.shellsList, ShellsRequest.list(agentID: "agent-alf", filter: .thisAgent))
            == ["agent_ids": ["agent-alf"], "include_workers": false] as NSDictionary)
        #expect(try ShellsWireBody.object(.shellsList, ShellsRequest.list(agentID: "agent-alf", filter: .withWorkers, cursor: "page-2"))
            == ["agent_ids": ["agent-alf"], "include_workers": true, "cursor": "page-2"] as NSDictionary)
        #expect(try ShellsWireBody.object(.shellsWatch, ShellsRequest.watch(agentID: "agent-alf", filter: .thisAgent))
            == ["agent_ids": ["agent-alf"], "include_workers": false] as NSDictionary)
        #expect(try ShellsWireBody.object(.shellsWatch, ShellsRequest.watch(agentID: "agent-alf", filter: .withWorkers, cursor: "watch-7"))
            == ["agent_ids": ["agent-alf"], "include_workers": true, "cursor": "watch-7"] as NSDictionary)
        // The default backfill: the task and stripped colour, nothing else.
        #expect(try ShellsWireBody.object(.shellsOutput, ShellsRequest.output(taskID: "bash-2123456789abcdef"))
            == ["task_id": "bash-2123456789abcdef", "ansi": "strip"] as NSDictionary)
        // A resume names both streams' raw byte offsets, as the samples' own
        // stripped request does (without its 64-byte test chunk size).
        let sample = try ShellsSamples.outputs()[1].request.filter { $0.key != "max_chunk_bytes" }
        #expect(try ShellsWireBody.object(.shellsOutput, ShellsRequest.output(
            taskID: "bash-0123456789abcdef", from: ShellOffsets(stdout: 16, stderr: 0))) == sample as NSDictionary)
        #expect(FedManagementClient.moduleOverrides[FedOperation.shellsList.rawValue] == "aft")
        #expect(FedManagementClient.moduleOverrides[FedOperation.shellsWatch.rawValue] == "aft")
        #expect(FedManagementClient.moduleOverrides[FedOperation.shellsOutput.rawValue] == "aft")
    }

    // MARK: shells.output

    /// A euro sign ends the first chunk and a colour escape starts the next:
    /// offsets advance 16 → 80 → 95 by raw bytes, kept or stripped, and the
    /// text drawn has no escapes either way.
    @Test func outputOffsetsCountRawBytesAcrossChunks() throws {
        let outputs = try ShellsSamples.outputs()
        for (index, ansi) in [(0, "keep"), (1, "strip")] {
            let entries = outputs[index].entries
            guard case let .start(start) = entries[0] else { Issue.record("no start"); return }
            #expect(start.ansi == ansi && start.truncatedBefore == ShellOffsets(stdout: 16, stderr: 0))
            guard case let .chunk(first) = entries[1], case let .chunk(second) = entries[2] else {
                Issue.record("no chunks"); return
            }
            #expect(first.offset == 16 && first.endOffset == 80 && second.offset == 80 && second.endOffset == 95)
            #expect(first.text.hasSuffix("€") && first.text.utf8.count == 64)
            if ansi == "strip" {
                #expect(second.text == "green\n")
                #expect(!entries.contains { if case let .chunk(chunk) = $0 { chunk.text.contains("\u{1B}") } else { false } })
            } else {
                #expect(second.text.hasPrefix("\u{1B}[32m"))
            }
            var buffer = ShellOutputBuffer()
            for entry in entries { buffer.apply(entry) }
            #expect(buffer.received == ShellOffsets(stdout: 95, stderr: 0))
            #expect(buffer.resumePoint == ShellOffsets(stdout: 95, stderr: 0))
            #expect(buffer.lines.map(\.text) == [String(repeating: "a", count: 61) + "€green"])
            #expect(!buffer.text.contains("\u{1B}"))
            #expect(buffer.olderOutput == .notSent)
            #expect(buffer.ended?.exit?.code == 0)
            // The same chunks again, as a resubscribe might send, change nothing.
            let before = buffer
            for entry in entries.dropFirst().dropLast() { buffer.apply(entry) }
            #expect(buffer == before)
        }
    }

    @Test func aPTYDrawsItsScreen() throws {
        let pty = try ShellsSamples.outputs()[2]
        #expect(pty.request as NSDictionary == ["task_id": "bash-2123456789abcdef"] as NSDictionary)
        var buffer = ShellOutputBuffer()
        for entry in pty.entries { buffer.apply(entry) }
        let screen = try #require(buffer.screen)
        #expect(screen.rows == 2 && screen.cols == 20 && screen.lines == ["Tests passed"])
        #expect(screen.cursor == ShellScreen.Cursor(row: 1, col: 0))
        #expect(buffer.lines.map(\.text) == ["Tests passed"])
        #expect(buffer.ended?.isPTY == true)
    }

    /// The default backfill: the last 64 KiB in four 16 KiB chunks, after
    /// older output AFT didn't send.
    @Test func theDefaultBackfillArrivesInFourChunks() throws {
        let backfill = try ShellsSamples.outputs()[3]
        let chunks = backfill.entries.compactMap { entry -> ShellOutputChunk? in
            if case let .chunk(chunk) = entry { chunk } else { nil }
        }
        #expect(chunks.count == 4)
        #expect(chunks.allSatisfy { $0.endOffset - $0.offset == 16_384 && $0.text.utf8.count == 16_384 })
        var buffer = ShellOutputBuffer()
        for entry in backfill.entries { buffer.apply(entry) }
        #expect(buffer.received.stdout == 65_552)
        #expect(buffer.olderOutput == .notSent)
        #expect(buffer.lines.count == 32_768)
        #expect(buffer.lines.allSatisfy { $0.text == "o" })
        #expect(buffer.ended.map(ShellsWording.ending) == "Finished · exit 0 · 1 s")
    }

    /// Output AFT couldn't safely mask arrives as a marker in place of the
    /// text. It draws as one quiet withheld line, never as the marker, and the
    /// offsets still move past the withheld bytes.
    @Test func aWithheldChunkDrawsAsAQuietLine() throws {
        var buffer = ShellOutputBuffer()
        let withheld = try ShellsWire.decoder().decode(ShellOutputEntry.self, from: Data(#"""
            {"type":"chunk","stream":"stdout","offset":12,"end_offset":96,"text":"[output withheld: masking context unavailable]"}
            """#.utf8))
        buffer.apply(.chunk(ShellOutputChunk(stream: "stdout", offset: 0, endOffset: 12, text: "export KEY=")))
        buffer.apply(withheld)
        buffer.apply(.chunk(ShellOutputChunk(stream: "stdout", offset: 96, endOffset: 102, text: "done\n")))
        #expect(buffer.lines.map(\.withheld) == [false, true, false])
        #expect(buffer.lines.map(\.text) == ["export KEY=", "", "done"])
        #expect(!buffer.text.contains("masking context"))
        #expect(buffer.text == "export KEY=\nOutput withheld\ndone")
        #expect(buffer.received.stdout == 102)
    }
}

/// A computer serving the Shells operations from canned replies, recording
/// each request's body as the client would send it. Watches are refused
/// unless one is scripted.
actor ShellsStubClient: ManagementClient {
    private let available: Set<String>
    private var listReplies: [Data]
    private var outputReplies: [Data]
    private let detailsReply: Data?
    private let stopReply: (@Sendable () async throws -> Data)?
    private var watches: [[ManagementWatchEvent]]
    /// Each request as `method body`, its body as JSON with sorted keys.
    private(set) var requests: [String] = []

    init(available: Set<String> = Set(FedOperation.allCases.map(\.rawValue)),
         listReplies: [Data] = [], outputReplies: [Data] = [], detailsReply: Data? = nil,
         stopReply: (@Sendable () async throws -> Data)? = nil,
         watches: [[ManagementWatchEvent]] = []) {
        self.available = available
        self.listReplies = listReplies
        self.outputReplies = outputReplies
        self.detailsReply = detailsReply
        self.stopReply = stopReply
        self.watches = watches
    }

    func isOperationAvailable(_ method: String) async -> Bool { available.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append(try ShellsWireBody.line(operation, params))
        switch operation {
        case .shellsStop:
            if let stopReply { return try await stopReply() }
            throw ManagementCallError(message: "Stop is not scripted", code: "not_scripted")
        case .shellsList where !listReplies.isEmpty:
            return listReplies.count > 1 ? listReplies.removeFirst() : listReplies[0]
        case .shellsOutput where !outputReplies.isEmpty:
            return outputReplies.removeFirst()
        case .agentDetails:
            if let detailsReply { return detailsReply }
            throw ManagementCallError(message: "\(method) is not scripted", code: "not_scripted")
        default:
            throw ManagementCallError(message: "\(method) is not scripted", code: "not_scripted")
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append(try ShellsWireBody.line(operation, params))
        guard !watches.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        return ShellsStubWatch(events: watches.removeFirst())
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        throw ManagementCallError(message: "no uploads")
    }

    func uploadPayloadLimit() async throws -> Int { 0 }
}

/// A computer whose catalog lists only `available`.
typealias ShellsCatalogClient = ShellsStubClient

/// A scripted watch: its events, then the stream finishes.
struct ShellsStubWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>

    init(events: [ManagementWatchEvent]) {
        self.events = AsyncStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    func cancel() async {}
}
