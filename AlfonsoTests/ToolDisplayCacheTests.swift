import CryptoKit
import Foundation
import Testing
@testable import Alfonso

@MainActor struct ToolDisplayCacheTests {
    @Test func plainAutomationsCallsKeepTheirRecordsAndOnlyTheHeldProgramGainsACompletion() throws {
        let folder = ToolDisplaySamples.folder.deletingLastPathComponent().appendingPathComponent("phone-reader-basal-tool-views-v3")
        func data(_ name: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        }
        func reply(_ name: String, _ operation: FedOperation) throws -> Data {
            try FedManagementClient.decodeReply(body: data(name), method: operation.rawValue)
        }
        let page = try ToolDisplayWire.object(reply("01-page", .sessionTranscriptPage))
        let calls = AgentTranscriptDecoder.decode(page).messages.flatMap(\.toolCalls)
        let keys = Set(calls.compactMap(\.callKey))
        try #require(calls.count == 8 && keys == ["flow-list", "flow-enable", "program-failed", "program-ok", "program-held",
                                                  "program-large", "result-read", "result-missing"])
        let request = try ToolDisplayWire.object(data("02-views.request"))
        let params = try #require(request["params"] as? [String: Any])
        let pins = Set(try #require(params["pins"] as? [String]))
        var cache = ToolDisplayCache()
        let missing = try cache.mergeViews(reply("02-views", .displayViews), requested: pins)
        try #require(missing.isEmpty && cache.views.count == 3)
        #expect(cache.views.values.allSatisfy { $0.provider == "basal" && $0.row == nil && $0.page == nil })
        #expect(cache.retaining(calls).views.count == 2)

        func records(_ name: String) throws -> ToolCallRecordsReply {
            try ToolCallRecordsReply.decode(ToolDisplayWire.object(reply(name, .recordedObjects)))
        }
        cache.mergeRecords(try records("03-records"), requested: keys)
        try #require(Set(cache.records.keys) == keys && cache.completions.isEmpty)
        let first = cache.records
        let held = try #require(first["program-held"].flatMap(ToolCallJSON.decode) as? [String: Any])
        #expect(held["outcome"] as? String == "held")
        cache.mergeRecords(try records("04-records-held-completion"), requested: ["program-held"])
        let kept = cache.retaining(calls)
        #expect(kept.records == first && kept.completions.count == 1)
        let done = try #require(kept.completions["program-held"].flatMap(ToolCallJSON.decode) as? [String: Any])
        #expect(done["outcome"] as? String == "error" && done["error_code"] as? String == "cancelled")
        #expect(done["heldMs"] as? Int == 1000)
    }

    @Test func aStartStandsUntilTheRecordComes() throws {
        let running = ToolCallRecordsReply.decode(try ToolLiveSamples.reply("05-records-running", .recordedObjects))
        let ended = ToolCallRecordsReply.decode(try ToolLiveSamples.reply("09-records-ended", .recordedObjects))
        var cache = ToolDisplayCache()
        cache.mergeRecords(running, requested: ["ck_other"])
        #expect(cache.starts.isEmpty)
        cache.mergeRecords(running, requested: ["ck_test"])
        #expect(cache.starts == ["ck_test": #"{"description":"Run the module tests"}"#] && cache.records.isEmpty)
        #expect(cache.recordsReply(for: "ck_test").calls["ck_test"]?.start == cache.starts["ck_test"])
        #expect(cache.recordsReply(for: ["ck_test"]) == cache.recordsReply(for: "ck_test"))
        #expect(cache.retaining(pins: [], keys: ["ck_other"]).starts.isEmpty)

        cache.mergeRecords(ended, requested: ["ck_test"])
        let record = try #require(cache.records["ck_test"])
        #expect(cache.starts.isEmpty)
        cache.mergeRecords(running, requested: ["ck_test"])
        #expect(cache.starts.isEmpty && cache.records["ck_test"] == record)
    }

    @Test func liveDesignRevisionIgnoresRecordsAndUnchangedViews() async throws {
        let call = try #require(ToolRowSamples.message().toolCalls.first)
        let pin = try #require(call.schemaPin)
        let key = try #require(call.callKey)
        let client = ToolDisplayFake()
        let store = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        store.updateShownCalls([call], freshDraw: true)
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }

        let initial = store.designRevision
        try await client.enqueue("02-views", for: .displayViews)
        try await client.enqueue("04-template", for: .displayTemplate)
        await store.refresh()
        let digest = try #require(store.view(for: pin)?.row)
        try #require(store.template(for: digest) != nil)
        #expect(store.designRevision > initial)
        let afterDesign = store.designRevision

        try await client.enqueue("02-views", for: .displayViews)
        await store.refresh()
        store.receive(records: [key: ToolCallRecord(["record": ["kept": true], "completion": ["exitCode": 0]])])
        #expect(store.cache.records[key] != nil)
        #expect(store.cache.completions[key] != nil)
        #expect(store.designRevision == afterDesign)

        await client.enqueueBody(#"{"code":"invalid_params","message":"refused"}"#, for: .displayViews)
        await store.refresh()
        #expect(store.view(for: pin) == nil)
        #expect(store.designRevision > afterDesign)
    }

    @Test func aFreshDrawRestoresPairingForAFormerlyRefusedPin() async throws {
        let call = try #require(ToolRowSamples.message().toolCalls.first)
        let pin = try #require(call.schemaPin)
        let client = ToolDisplayFake()
        let store = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        var cache = ToolDisplayCache()
        cache.views[pin] = try #require(ToolDisplayView.decode(["halfOf": ["kind": "peer_message"]]))
        store.restore(cache)
        store.updateShownCalls([call], freshDraw: true)
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        try #require(store.viewHalves[pin] == .peerMessage)

        await client.enqueueBody(#"{"code":"invalid_params","message":"refused"}"#, for: .displayViews)
        await store.refresh()
        try #require(store.view(for: pin) == nil)
        try #require(store.viewHalves[pin] == nil)
        store.updateShownCalls([])
        let refusedDesign = store.designRevision
        store.updateShownCalls([call], freshDraw: true)
        #expect(store.view(for: pin) != nil)
        #expect(store.viewHalves[pin] == .peerMessage)
        #expect(store.designRevision > refusedDesign)
    }

    @Test func restoringACacheWithoutAHeldTemplateChangesTheDesign() throws {
        let cache = try ToolRowSamples.cache()
        let store = ToolRowSamples.display(cache)
        let digest = try #require(cache.templates.keys.first)
        try #require(store.template(for: digest) != nil)
        let original = store.designRevision
        var trimmed = cache
        trimmed.templates.removeValue(forKey: digest)
        store.restore(trimmed)
        #expect(store.template(for: digest) == nil)
        #expect(store.designRevision > original)
    }

    @Test func digestMatchesTheOriginalLowercaseHexEncoding() throws {
        let cache = try ToolRowSamples.cache()
        let pinnedDigest = try ToolDisplaySamples.templateDigest()
        let template = try #require(cache.templates[pinnedDigest])
        for value in ["", "hello", "{\"name\":\"café 🐈\"}\n", template] {
            let bytes = SHA256.hash(data: Data(value.utf8))
            let original = "sha256:" + bytes.map { String(format: "%02x", $0) }.joined()
            #expect(ToolDisplayCache.digest(value).utf8.elementsEqual(original.utf8))
        }
        #expect(ToolDisplayCache.digest(template) == pinnedDigest)
    }

    @Test func aDetailCanComeAfterTheCompletion() throws {
        let store = ToolDisplayStore(client: ToolDisplayFake(), harness: "opencode2", session: "ses_head")
        var record: [String: Any] = ["record": ["outcome": "held"], "completion": ["exitCode": 0], "detail": false]
        store.receive(records: ["ck_ls": ToolCallRecord(record)])
        let finished = try #require(store.cache.recordsReply.calls["ck_ls"])
        try #require(finished.record != nil && finished.completion != nil && !finished.hasDetail)
        record["detail"] = true
        store.receive(records: ["ck_ls": ToolCallRecord(record)])
        let updated = try #require(store.cache.recordsReply.calls["ck_ls"])
        #expect(updated.hasDetail)
        #expect(updated.record == finished.record && updated.completion == finished.completion)
    }

    @Test func switchingToConversationBeforeTheFirstReadKeepsTheFullRefreshPending() async throws {
        let client = ToolDisplayFake()
        let call = try #require(ToolDisplaySamples.calls().first)
        let pin = try #require(call.schemaPin)
        let store = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        var saved = ToolDisplayCache()
        saved.views[pin] = try #require(ToolDisplayView.decode(["provider": "aft", "templateRevision": 0]))
        store.restore(saved)
        store.updateShownCalls([call], freshDraw: true)
        store.refreshForFreshDraw()
        store.setOnScreen(true)
        store.setOnScreen(false)
        await WatchTestSupport.settle()
        #expect(await client.count(.displayViews) == 0)
        try await client.enqueue("02-views", for: .displayViews)
        try await client.enqueue("04-template", for: .displayTemplate)
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        let digest = try ToolDisplaySamples.templateDigest()
        #expect(await ChatScreenSupport.eventually { store.template(for: digest) != nil })
        #expect(store.view(for: pin)?.row == digest)
        #expect(await client.count(.displayViews) == 1)
    }

    /// The maker of a tool can change how its calls are drawn while the phone
    /// is away, so a chat that opens again asks for the views it holds.
    @Test func aChatThatOpensAgainRechecksAViewThatGainedItsTemplates() async throws {
        let client = ToolDisplayFake()
        let call = try #require(ToolDisplaySamples.calls().first)
        let pin = try #require(call.schemaPin)
        let store = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        var saved = ToolDisplayCache()
        saved.views[pin] = try #require(ToolDisplayView.decode(["provider": "aft", "templateRevision": 0]))
        store.restore(saved)
        store.updateShownCalls([call])
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        #expect(store.view(for: pin)?.row == nil)

        try await client.enqueue("02-views", for: .displayViews)
        try await client.enqueue("04-template", for: .displayTemplate)
        store.refreshForFreshDraw()
        let digest = try ToolDisplaySamples.templateDigest()
        #expect(await ChatScreenSupport.eventually { store.template(for: digest) != nil })
        let reads = await client.requests.filter { $0.operation == FedOperation.displayViews.rawValue }
        #expect(reads.count == 1)
        #expect(reads.last?.params["held"] as? [String: Int64] == [pin: 0])
        #expect(store.view(for: pin)?.row == digest)
        #expect(store.view(for: pin)?.page != nil)
        #expect(store.view(for: pin)?.revision == 1)
    }

    @Test func pinHintsCanLearnAPreviouslyUnknownView() async throws {
        let client = ToolDisplayFake()
        let call = try #require(ToolDisplaySamples.calls().first)
        let pin = try #require(call.schemaPin)
        let store = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        store.updateShownCalls([call]); store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        await client.enqueueBody("{\"result\":{\"views\":{\"\(pin)\":\"unknown\"}}}", for: .displayViews)
        await store.refresh()
        #expect(store.view(for: pin) == nil)
        try await client.enqueue("02-views", for: .displayViews)
        await store.refresh()
        #expect(store.view(for: pin)?.revision == 1)
    }
    @Test func heldAndOutOfOrderViewsKeepTheNewestRevisionAndAbsentMeansZero() throws {
        var cache = ToolDisplayCache()
        let calls = try ToolDisplaySamples.calls()
        let pins = Set(calls.compactMap(\.schemaPin))
        _ = try cache.mergeViews(ToolDisplaySamples.reply("02-views", .displayViews), requested: pins)
        let bash = try #require(calls.first?.schemaPin)
        let edit = try #require(calls.dropFirst().first?.schemaPin)
        #expect(cache.views[bash]?.revision == 1)
        #expect(cache.views[edit]?.revision == 0)
        let newest = Data("{\"views\":{\"\(bash)\":{\"templateRevision\":9,\"row\":\"newest\"}}}".utf8)
        _ = try cache.mergeViews(newest, requested: [bash])
        _ = try cache.mergeViews(ToolDisplaySamples.reply("02-views", .displayViews), requested: pins)
        _ = try cache.mergeViews(ToolDisplaySamples.reply("03-views-held", .displayViews), requested: [bash, edit])
        #expect(cache.views[bash]?.revision == 9)
        #expect(cache.views[bash]?.row == "newest")
        _ = try cache.mergeViews(Data("{\"views\":{\"new\":{\"row\":\"zero\"}}}".utf8), requested: ["new"])
        #expect(cache.views["new"]?.revision == 0)
    }

    @Test func templatesAreCachedOnlyAfterThePublishedCanonicalHashMatches() throws {
        var cache = ToolDisplayCache()
        let digest = try ToolDisplaySamples.templateDigest()
        let reply = try ToolDisplaySamples.reply("04-template", .displayTemplate)
        try cache.insertTemplate(reply, digest: digest)
        #expect(cache.templates[digest] != nil)
        #expect(throws: ManagementCallError.self) { try cache.insertTemplate(reply, digest: "sha256:wrong") }
        #expect(cache.templates.count == 1)
        var tampered = try ToolDisplayWire.object(reply)
        var template = try #require(tampered["template"] as? [String: Any])
        template["source"] = "changed"
        tampered["template"] = template
        #expect(throws: ManagementCallError.self) {
            try cache.insertTemplate(JSONSerialization.data(withJSONObject: tampered), digest: digest)
        }
        #expect(cache.templates[digest] != nil)
    }

    @Test func recordAndCompletionHalvesAreFinalAndUnknownKeysFillNothing() throws {
        var cache = ToolDisplayCache()
        let sample = try ToolDisplaySamples.completedCalls()
        try #require(sample.calls["ck_ls"]?.completion != nil)
        cache.mergeRecords(sample, requested: ["ck_ls", "ck_edit", "ck_read", "ck_two", "ck_missing"])
        #expect(cache.records["ck_ls"] != nil)
        let before = cache
        cache.mergeRecords(.init(calls: [
            "ck_ls": .init(record: "{\"wrong\":true}", completion: "{\"wrong\":true}", hasDetail: false),
            "unknown": .init(record: "{}", completion: "{}", hasDetail: false),
        ]), requested: ["ck_ls"])
        #expect(cache.records["ck_ls"] == before.records["ck_ls"])
        #expect(cache.completions["ck_ls"] == before.completions["ck_ls"])
        #expect(cache.records["unknown"] == nil)
        #expect(cache.records["ck_missing"] == nil)
        #expect(cache.completions["ck_missing"] == nil)
        var split = ToolDisplayCache()
        split.mergeRecords(.init(calls: ["k": .init(record: "{}", completion: nil, hasDetail: false)]), requested: ["k"])
        split.mergeRecords(.init(calls: ["k": .init(record: "{\"changed\":true}", completion: "{}", hasDetail: false)]), requested: ["k"])
        #expect(split.records["k"] == "{}")
        #expect(split.completions["k"] == "{}")
    }

    @Test func manyViewsAreReadInBatches() async throws {
        let client = ToolDisplayFake()
        let call = try #require(ToolDisplaySamples.calls().first)
        let calls = (0..<205).map { index in
            var copy = call
            copy.callKey = "key_\(index)"
            copy.schemaPin = "pin_\(index)"
            return copy
        }
        let store = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        store.updateShownCalls(calls, freshDraw: true)
        store.setOnScreen(true)
        defer { store.setOnScreen(false) }
        await store.refresh()
        let requests = await client.requests
        #expect(requests.map { ($0.params["pins"] as? [String])?.count } == [64, 64, 64, 13])
    }

    @Test func aStoreKeepsWhatTheChatsEntriesSayOfACall() {
        let store = ToolDisplayStore(client: ToolDisplayFake(), harness: "opencode", session: "ses_head")
        store.receive(records: ["key_0": ToolCallRecord(["record": ["kept": 1]])])
        #expect(store.cache.records["key_0"] == #"{"kept":1}"#)
        let before = store.recordRevision
        store.receive(records: ["key_0": ToolCallRecord(["record": ["kept": 1]])])
        #expect(store.recordRevision == before, "the same record again is no change")
        store.receive(records: ["key_0": ToolCallRecord(["record": ["kept": 2], "completion": ["final": true]])])
        #expect(store.cache.records["key_0"] == #"{"kept":2}"#, "what the computer holds replaces what is held here")
        #expect(store.cache.completions["key_0"] == #"{"final":true}"#)
        #expect(store.changedRecordKeys(since: before) == ["key_0"])
    }

    @Test func templatesOfNoShownCallAreDropped() throws {
        var cache = ToolDisplayCache()
        let digest = try ToolDisplaySamples.templateDigest()
        try cache.insertTemplate(ToolDisplaySamples.reply("04-template", .displayTemplate), digest: digest)
        #expect(cache.retaining([]).templates.isEmpty)
    }
}

extension ToolDisplayCacheTests {
    @Test func pinnedViewHalvesDecodeKnownKindsAndIgnoreNonNoticeFamilies() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-view-halves-v1")
        let body = try Data(contentsOf: folder.appendingPathComponent("01-views.json"))
        let data = try FedManagementClient.decodeReply(body: body, method: FedOperation.displayViews.rawValue)
        let object = try ToolDisplayWire.object(data)
        let views = try #require(object["views"] as? [String: Any])
        var cache = ToolDisplayCache()
        #expect(try cache.mergeViews(data, requested: Set(views.keys)).isEmpty)
        #expect(cache.views.count == 6)
        func pin(_ name: String) -> String {
            "tp1:\(name):ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff:1"
        }
        #expect(cache.views[pin("peer")]?.halfOf == .peerMessage)
        #expect(cache.views[pin("ask")]?.halfOf == .askAnswer)
        #expect(cache.views[pin("noted")]?.halfOf == .notice(family: "example_family"))
        #expect(cache.views[pin("future")]?.halfOf == .ordinary)
        #expect(cache.views[pin("family")]?.halfOf == .peerMessage)
        #expect(cache.views[pin("plain")]?.halfOf == nil)
    }
}
