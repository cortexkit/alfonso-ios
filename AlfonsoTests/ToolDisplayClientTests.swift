import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ToolDisplaySamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-tool-display-v12")
    static func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file)) }
    static func reply(_ file: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(file + ".json"), method: operation.rawValue)
    }
    /// The template digest the sample set's own `display.template` request
    /// asks for, so the cache tests follow the set rather than a copied hash.
    static func templateDigest() throws -> String {
        let request = try JSONSerialization.jsonObject(with: data("04-template.request.json")) as? [String: Any]
        let params = request?["params"] as? [String: Any]
        return try #require(params?["digest"] as? String)
    }
    static func calls() throws -> [AgentToolCall] {
        let data = try reply("01-page-with-call-keys", .sessionTranscriptPage)
        return AgentTranscriptDecoder.decode(try ToolDisplayWire.object(data)).messages.flatMap(\.toolCalls)
    }

    /// The edit and the held command are in the first read. The command
    /// finishes in a separate read that returns only that call.
    static func completedCalls() throws -> ToolCallRecordsReply {
        var cache = ToolDisplayCache()
        for sample in ["05-records", "13-records-after-completion"] {
            let response = try ToolDisplayWire.object(reply(sample, .recordedObjects))
            cache.mergeRecords(.decode(response), requested: ["ck_ls", "ck_edit"])
        }
        return cache.recordsReply
    }
}

actor ToolDisplayFake: ManagementClient {
    struct Request: Sendable {
        let operation: String
        let params: [String: any Sendable]
        let bytes: Data
    }
    /// Serves the chat itself. Its calls aren't among `requests`, which are
    /// the ones about tools.
    private let chat: ChatListComputer?
    var requests: [Request] = []
    var responses: [String: [Data]] = [:]
    var holdNextDetail = false
    var detailReadHeld = false
    private var heldDetailRead: CheckedContinuation<Void, Never>?

    init(chat: ChatListComputer? = nil) { self.chat = chat }

    private static let chatMethods = [FedOperation.sessionChatWatch.rawValue, FedOperation.sessionChatRead.rawValue]

    func holdDetail() { holdNextDetail = true }
    func releaseDetail() { heldDetailRead?.resume(); heldDetailRead = nil; detailReadHeld = false }

    func enqueue(_ file: String, for operation: FedOperation) throws {
        responses[operation.rawValue, default: []].append(try ToolDisplaySamples.data(file + ".json"))
    }

    func enqueueBody(_ body: String, for operation: FedOperation) {
        responses[operation.rawValue, default: []].append(Data(body.utf8))
    }

    func record(_ method: String, _ params: [String: any Sendable]) throws {
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        let bytes = Data("{\"method\":\"\(method)\",\"params\":".utf8) + (try wire.jsonData()) + Data("}".utf8)
        requests.append(Request(operation: method, params: params, bytes: bytes))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let chat, Self.chatMethods.contains(method) { return try await chat.call(method: method, params: params) }
        try record(method, params)
        if var queue = responses[method], !queue.isEmpty {
            let data = queue.removeFirst()
            responses[method] = queue
            if method == FedOperation.sessionToolDetail.rawValue, holdNextDetail {
                holdNextDetail = false
                detailReadHeld = true
                await withCheckedContinuation { heldDetailRead = $0 }
            }
            return try FedManagementClient.decodeReply(body: data, method: method)
        }
        return Data("{}".utf8)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        if let chat, Self.chatMethods.contains(method) { return try await chat.watch(method: method, params: params) }
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
    }

    func count(_ operation: FedOperation) -> Int { requests.filter { $0.operation == operation.rawValue }.count }
}

@MainActor struct ToolDisplayClientTests {
    @Test func recordsAndDetailsAreReadFromTheSamples() async throws {
        func records(_ sample: String) throws -> ToolCallRecordsReply {
            .decode(try ToolDisplayWire.object(ToolDisplaySamples.reply(sample, .recordedObjects)))
        }
        let first = try records("05-records")
        #expect(first.calls["ck_edit"]?.hasDetail == true)
        let held = try #require(first.calls["ck_ls"])
        #expect(held.completion == nil && !held.hasDetail)
        #expect(held.record?.contains("held") == true)
        let finished = try records("13-records-after-completion")
        #expect(finished.calls["ck_ls"]?.completion?.contains("exitCode") == true)
        #expect(finished.calls["ck_ls"]?.record == held.record)
        #expect(finished.calls["ck_ls"]?.hasDetail == false)
        let client = ToolDisplayFake()
        try await client.enqueue("06-detail", for: .sessionToolDetail)
        let detail = try await client.toolDetail("ck_edit", harness: "opencode2", session: "ses_head")
        #expect(detail.callKey == "ck_edit")
        #expect(detail.detail?.contains("diff") == true)
    }

    @Test func everyRequestEqualsTheSampleBytesAfterRealWireParams() async throws {
        let client = ToolDisplayFake()
        let calls = try ToolDisplaySamples.calls()
        let pagePins = calls.compactMap(\.schemaPin)
        let newPin = "tp1:new:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc:1"
        let pins = Array(pagePins.prefix(3)) + [newPin] + Array(pagePins.suffix(1))
        _ = try await client.toolDisplayViews(pins)
        _ = try await client.toolDisplayViews(Array(pins.prefix(2)), held: [pins[0]: 1])
        _ = try await client.toolDisplayTemplate(ToolDisplaySamples.templateDigest())
        _ = try await client.toolDetail("ck_edit", harness: "opencode2", session: "ses_head")
        let requests = await client.requests
        let samples = ["02-views", "03-views-held", "04-template", "06-detail"]
        for (request, sample) in zip(requests, samples) {
            #expect(request.bytes == (try ToolDisplaySamples.data(sample + ".request.json")), "\(sample) request bytes differ")
            #expect(FedManagementClient.moduleOverrides[request.operation] == "occipital")
            #expect(FedManagementClient.identityFreeOperations.contains(request.operation))
        }
        #expect(requests.count == samples.count)
    }

    @Test func theRecordedLiveCommandSelectsItsOwnView() async throws {
        let client = ToolDisplayFake()
        try await ToolLiveSamples.enqueue("02-views", for: .displayViews, on: client)
        let calls = try ToolLiveSamples.messages().flatMap(\.toolCalls)
        try #require(calls.count == 1 && calls.first?.callKey == "ck_test")
        let pin = try #require(calls.first?.schemaPin)
        let data = try await client.toolDisplayViews([pin])
        var cache = ToolDisplayCache()
        #expect(try cache.mergeViews(data, requested: [pin]).isEmpty)
        let view = try #require(cache.views[pin])
        #expect(view.provider == "aft" && view.revision == 1)
        #expect(view.row != nil && view.page != nil)
        let sent = await client.requests
        try #require(sent.count == 1)
        #expect(sent[0].bytes == (try ToolLiveSamples.data("02-views.request")))
        for operation in sent.map(\.operation) {
            #expect(FedManagementClient.moduleOverrides[operation] == "occipital")
            #expect(FedManagementClient.identityFreeOperations.contains(operation))
        }
    }

    @Test func noKeyedPinnedCallsMeansNoRead() async throws {
        let client = ToolDisplayFake()
        let store = ToolDisplayStore(client: client, harness: "opencode2", session: "ses_head")
        var call = try #require(ToolDisplaySamples.calls().first)
        call.callKey = nil
        store.updateShownCalls([call], freshDraw: true)
        store.setOnScreen(true)
        await store.refresh()
        #expect(await store.detail(for: call) == nil)
        await WatchTestSupport.settle()
        #expect(await client.requests.isEmpty)
        call.callKey = "ck_ls"; call.schemaPin = nil
        store.updateShownCalls([call])
        await store.refresh()
        await WatchTestSupport.settle()
        #expect(await client.requests.isEmpty)
        store.setOnScreen(false)
    }

    @Test func sampleRefusalsAreReadByCodeAndWaitForAFreshDraw() async throws {
        let client = ToolDisplayFake()
        let calls = try ToolDisplaySamples.calls()
        let store = ToolDisplayStore(client: client, harness: "opencode2", session: "ses_head")
        store.updateShownCalls(calls, freshDraw: true); store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        try await client.enqueue("10-views-too-many-pins", for: .displayViews)
        await store.refresh()
        #expect(store.refusedPins == Set(calls.compactMap(\.schemaPin)))
        await store.refresh()
        #expect(await client.count(.displayViews) == 1)
        store.updateShownCalls(calls, freshDraw: true)
        try await client.enqueue("02-views", for: .displayViews)
        try await client.enqueue("11-template-not-found", for: .displayTemplate)
        await store.refresh()
        #expect(store.missingTemplates.contains(try ToolDisplaySamples.templateDigest()))
        store.updateShownCalls(calls, freshDraw: true)
        #expect(store.missingTemplates.isEmpty)
    }

    @Test func unavailableAndUnknownCodesNeverImmediatelyRetry() async throws {
        for code in ["not_granted", "unknown_operation", "new_code"] {
            let client = ToolDisplayFake()
            let calls = try ToolDisplaySamples.calls()
            let store = ToolDisplayStore(client: client, harness: "opencode2", session: "ses_head")
            store.updateShownCalls(calls, freshDraw: true); store.setOnScreen(true)
            await client.enqueueBody("{\"code\":\"\(code)\",\"message\":\"wording is irrelevant\"}", for: .displayViews)
            await store.refresh()
            #expect(await client.count(.displayViews) == 1)
            #expect(store.unavailableOperations.contains(.displayViews) == (code != "new_code"))
            await store.refresh()
            await store.refresh()
            #expect(await client.count(.displayViews) == 1)
            store.updateShownCalls(calls, freshDraw: true)
            #expect(store.unavailableOperations.isEmpty)
            store.setOnScreen(false)
        }
    }
}
