import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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
