import Testing
import UIKit
@testable import Alfonso

@Suite @MainActor
struct ToolRowLayoutTests {
    private func fallback(call editCall: (inout AgentToolCall) -> Void = { _ in },
                          cache editCache: (inout ToolDisplayCache, AgentToolCall) throws -> Void = { _, _ in },
                          prepare: ToolRowStore.Prepare? = nil) async throws {
        var message = try ToolRowSamples.message()
        editCall(&message.toolCalls[0])
        let call = message.toolCalls[0]
        var cache = try ToolRowSamples.cache()
        try editCache(&cache, call)
        let display = ToolRowSamples.display(cache)
        let rows = prepare.map { ToolRowStore(prepare: $0) } ?? ToolRowStore()
        rows.beginDraw(0)
        await rows.prepare([.turn(message)], width: 320, display: display)
        #expect(rows.rows(for: .turn(message), width: 320).isEmpty)
        #expect(ToolRowPreviewTranscriptView.height(entry: .turn(message), width: 352, store: rows)
            == TranscriptRowView.height(entry: .turn(message), width: 352))
    }

    @Test func noSchemaPinIsAChip() async throws { try await fallback(call: { $0.schemaPin = nil }) }
    @Test func noInputIsAChip() async throws { try await fallback(call: { $0.input = nil }) }
    @Test func unknownViewIsAChip() async throws {
        try await refusedView("unknown")
    }
    @Test func unavailableViewIsAChip() async throws {
        try await refusedView("unavailable")
    }

    private func refusedView(_ status: String) async throws {
        let message = try ToolRowSamples.message(), client = ToolDisplayFake()
        let pin = message.toolCalls[0].schemaPin!
        await client.enqueueBody("{\"result\":{\"views\":{\"\(pin)\":\"\(status)\"}}}", for: .displayViews)
        let display = ToolRowSamples.display(try ToolRowSamples.cache(), client: client)
        display.updateShownCalls(message.toolCalls); display.setOnScreen(true)
        defer { display.setOnScreen(false) }
        await display.refresh()
        #expect(display.cache.views[pin] != nil)
        #expect(display.view(for: pin) == nil)
        let rows = ToolRowStore(); rows.beginDraw(0)
        await rows.prepare([.turn(message)], width: 320, display: display)
        #expect(rows.rows(for: .turn(message), width: 320).isEmpty)
    }
    @Test func pageWithoutRowIsAChip() async throws {
        try await fallback(cache: { cache, call in
            var view = try #require(ToolCallJSON.decode(cache.views[call.schemaPin!]!.json) as? [String: Any])
            view.removeValue(forKey: "row")
            #expect(view["page"] != nil)
            cache.views[call.schemaPin!] = ToolDisplayView.decode(view)
        })
    }
    @Test func noRowDigestIsAChip() async throws {
        try await fallback(cache: { cache, call in cache.views[call.schemaPin!] = ToolDisplayView.decode([:]) })
    }
    @Test func uncachedTemplateIsAChip() async throws { try await fallback(cache: { cache, _ in cache.templates.removeAll() }) }
    @Test func wrongSchemaIsAChip() async throws { try await rejectedDocument { $0["schema"] = "future" } }
    @Test func wrongCatalogIsAChip() async throws { try await rejectedDocument {
        $0["catalog"] = ["version": "1.2", "digest": "sha256:" + (PushAppDelegate.richUIVersion?.toolCatalog?.digest ?? "")]
    } }
    @Test func wrongToolCatalogDigestIsAChip() async throws {
        try await rejectedDocument { $0["catalog"] = ["version": "1.1", "digest": "sha256:wrong"] }
    }
    @Test func retiredToolCatalogDigestIsAChip() async throws {
        try await rejectedDocument { $0["catalog"] = ["version": "1.1", "digest": "sha256:" + ToolRowSamples.retiredDigest] }
    }
    @Test func missingToolCatalogDescriptorRejectsServedTemplates() throws {
        let descriptor = try JSONDecoder().decode(OccipitalVersionDescriptor.self, from: Data("""
            {"executionDialect":"1.0","catalog":{"version":"1.0","digest":"reply","layout":"1.0","aliases":[]}}
            """.utf8))
        #expect(descriptor.toolCatalog == nil)
        let cache = try ToolRowSamples.cache()
        for (digest, json) in cache.templates {
            #expect(ToolRowTemplate.admit(json: json, digest: digest, version: descriptor) == nil)
        }
    }
    @Test func realLibraryAdmitsServedTemplatesAndKeepsTheCatalogsSeparate() throws {
        let text = try #require(PushAppDelegate.richUIVersionText)
        let descriptor = try JSONDecoder().decode(OccipitalVersionDescriptor.self, from: Data(text.utf8))
        let toolCatalog = try #require(descriptor.toolCatalog)
        #expect(toolCatalog.version == "1.1")
        #expect(toolCatalog.aliases.isEmpty)
        #expect(toolCatalog.digest == "91c70fc8da7937f8c1acfa4d7b41c0ac4a716fde3a224d14124b65bcaaedc0e1")
        #expect(toolCatalog.layout == "1")
        #expect(descriptor.catalog.version == "1.0")
        #expect(descriptor.catalog.acceptsReplyDigest(ToolRowSamples.replyDigest))
        #expect(!descriptor.catalog.acceptsReplyDigest(toolCatalog.digest))
        let cache = try ToolRowSamples.cache()
        #expect(cache.templates.count == 1)
        for (digest, json) in cache.templates {
            #expect(ToolRowTemplate.admit(json: json, digest: digest, version: descriptor) != nil)
        }
    }
    @Test func wrongProfileIsAChip() async throws { try await rejectedDocument { $0["profile"] = "tool_page" } }
    @Test func unknownDialectIsAChip() async throws { try await rejectedDocument { $0["executionDialect"] = "99.0" } }
    @Test func nonemptyReadsAreAChip() async throws { try await rejectedDocument { $0["reads"] = ["session.tool_detail"] } }
    @Test func nonemptySitesAreAChip() async throws { try await rejectedDocument { $0["sites"] = ["https://example.org"] } }
    @Test func replyCatalogAliasCannotAdmitAToolRow() async throws {
        try await rejectedDocument { $0["catalog"] = ["version": "1.0", "digest": "sha256:beb0904e8b402916d84d7609a8b06db30ac308f692dcc048db2dc1138cd0c986"] }
        try await rejectedDocument { $0["catalog"] = ["version": "1.0", "digest": "sha256:" + ToolRowSamples.replyDigest] }
    }
    @Test func mismatchedCanonicalDigestIsAChip() async throws {
        try await fallback(cache: { cache, call in cache.templates[cache.views[call.schemaPin!]!.row!] = "{}" })
    }
    @Test func rejectedEvaluationIsAChip() async throws { try await rejectedDocument { $0["source"] = "<NotACatalogComponent />" } }
    @Test func nonUsableEvaluationOutcomeIsAChip() async throws {
        let response = OccipitalExecution(calls: [.init(status: .ok,
            response: "{\"outcome\":\"held\",\"tree\":{\"m\":\"root\",\"k\":[]}}")])
        #expect(ToolRowPreparer.usableTree(response) == nil)
        try await fallback(prepare: { _, _, _, _ in
            guard ToolRowPreparer.usableTree(response) != nil else { return nil }
            Issue.record("A held evaluation must never reach measuring")
            return nil
        })
    }
    @Test func failedMeasuringIsAChip() async throws { try await fallback(prepare: { _, _, _, _ in nil }) }
    @Test func missedEngineBudgetIsAChip() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        let preparer = ToolRowPreparer(engine: engine, budget: .nanoseconds(1))
        try await fallback(prepare: { template, input, width, textSize in
            await preparer.prepare(template: template, input: input, width: width, textSize: textSize)
        })
    }

    @Test func aCallWithoutAKeyDrawsRichWithNeedsNotKeptAndMakesNoReads() async throws {
        var message = try ToolRowSamples.message()
        message.toolCalls[0].callKey = nil
        let client = ToolDisplayFake(), display = ToolRowSamples.display(try ToolRowSamples.cache(), client: client)
        display.updateShownCalls(message.toolCalls); display.setOnScreen(true)
        defer { display.setOnScreen(false) }
        await display.refresh()
        let rows = ToolRowStore(); rows.beginDraw(0)
        await rows.prepare([.turn(message)], width: 320, display: display)
        let prepared = try #require(rows.rows(for: .turn(message), width: 320)[0])
        #expect(prepared.timing.notKept)
        #expect(prepared.timing.look(waiting: true, nowMs: 0) == .notKept)
        #expect(await client.requests.isEmpty)
    }

    @Test func measurementKeysSeparateEverySpecifiedInput() {
        let key = ToolRowMeasureKey(digest: "d", input: "{}", truncatedFields: [], zone: "UTC", width: 320, textSize: "large")
        var keys = [key]
        var changed = key; changed.digest = "e"; keys.append(changed)
        changed = key; changed.input = "{\"a\":1}"; keys.append(changed)
        changed = key; changed.truncatedFields = ["/a"]; keys.append(changed)
        changed = key; changed.zone = "Europe/Madrid"; keys.append(changed)
        changed = key; changed.width = 280; keys.append(changed)
        changed = key; changed.textSize = "extraLarge"; keys.append(changed)
        #expect(Set(keys).count == 7)
    }

    @Test func aRecordFillIn300EntriesMeasuresNothingAndReportsOnlyItsEntry() async throws {
        try await assertTargetedHeightUpdate(refill: true)
    }

    @Test func aNewlyPreparedRowIn300EntriesRemeasuresOnlyItsEntry() async throws {
        try await assertTargetedHeightUpdate(refill: false)
    }

    private func assertTargetedHeightUpdate(refill: Bool) async throws {
        let message = try ToolRowSamples.message(), toolEntry = AlfonChatEntry.turn(message)
        let entries: [AlfonChatEntry] = (0..<300).map { index in
            if index == 150 { return toolEntry }
            return .turn(AgentTranscriptMessage(ordinal: Int64(index), role: "assistant",
                messageID: "prose-\(index)", text: "# Message \(index)\n\nA **Markdown** paragraph.",
                blockSummaries: [], files: []))
        }
        let display = ToolRowSamples.display(try ToolRowSamples.cache())
        let rows = ToolRowStore()
        rows.beginDraw(0)
        if refill { await rows.prepare(entries, width: 320, display: display) }
        _ = rows.takeUnreported(in: entries)
        let heights = TranscriptRowHeightCache()
        var measured: [String] = []
        func measureHeights() {
            heights.prepare(entries: entries, width: 352) { entry, width in
                measured.append(entry.id)
                return entry.id == toolEntry.id
                    ? ToolRowPreviewTranscriptView.height(entry: entry, width: width, store: rows)
                    : TranscriptRowView.height(entry: entry, width: width)
            }
        }
        measureHeights()
        #expect(measured.count == 300)
        #expect(Set(measured) == Set(entries.map(\.id)))
        measured.removeAll()

        if refill {
            var cache = display.cache
            cache.records[message.toolCalls[0].callKey!] = "{\"exitCode\":0}"
            display.restore(cache)
            #expect(await rows.fillChangedRecords(display: display))
        } else {
            await rows.prepare(entries, width: 320, display: display)
            #expect(rows.rows(for: toolEntry, width: 320).count == 1)
        }
        let changes = rows.takeUnreported(in: entries)
        #expect(changes.remeasured == (refill ? [] : [toolEntry.id]))
        #expect(changes.refilled == (refill ? [toolEntry.id] : []))
        #expect(changes.remeasured.union(changes.refilled) == [toolEntry.id])
        heights.invalidate(ids: Array(changes.remeasured))
        measureHeights()
        #expect(measured == (refill ? [] : [toolEntry.id]))

        let drained = rows.takeUnreported(in: entries)
        #expect(drained.remeasured.isEmpty && drained.refilled.isEmpty)
        measureHeights()
        #expect(measured == (refill ? [] : [toolEntry.id]))
    }

    @Test func changeReportsFollowCurrentToolRunGroupingAndDrainOnce() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        var older = message
        older.messageID = "older"; older.toolCalls = []; older.blockSummaries = ["read"]
        let run: [AlfonChatEntry] = [.turn(older), entry]
        let rows = ToolRowStore(), display = ToolRowSamples.display(try ToolRowSamples.cache())
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let prepared = rows.takeUnreported(in: run)
        #expect(prepared.remeasured == [entry.id] && prepared.refilled.isEmpty)
        let drained = rows.takeUnreported(in: run)
        #expect(drained.remeasured.isEmpty && drained.refilled.isEmpty)
        rows.textSize = "extraLarge"
        await rows.prepare(run, width: 320, display: display)
        let resized = rows.takeUnreported(in: run)
        #expect(resized.remeasured == [entry.id] && resized.refilled.isEmpty)
        rows.textSize = "large"
        await rows.prepare(run, width: 280, display: display)
        _ = rows.takeUnreported(in: run)
        #expect(!rows.needsPreparation(run, width: 320, display: display))
        let cachedSize = rows.takeUnreported(in: run)
        #expect(cachedSize.remeasured == [entry.id] && cachedSize.refilled.isEmpty)
        rows.beginDraw(1)
        let reset = rows.takeUnreported(in: [entry])
        #expect(reset.remeasured == [entry.id] && reset.refilled.isEmpty)
    }

    private func rejectedDocument(_ edit: (inout [String: Any]) -> Void) async throws {
        try await fallback(cache: { cache, call in try ToolRowSamples.replaceTemplate(&cache, call: call, edit: edit) })
    }

    @Test func mixedRunKeepsHeightPositionsAndCallKeyIsolation() async throws {
        let original = try #require(ToolRowSamples.message().toolCalls.first)
        let page = AgentTranscriptDecoder.decode(["messages": [
            ["role": "assistant", "messageId": "first", "ordinal": 0,
             "blockSummaries": ["unnamed", "bash"], "toolCalls": [
                [:], ["name": "bash", "schemaPin": original.schemaPin!, "input": ["command": "pwd"],
                      "callKey": "one", "arguments": "{}", "argumentsTruncated": false]]],
            ["role": "assistant", "messageId": "second", "ordinal": 1,
             "blockSummaries": ["read", "read"], "toolCalls": [
                ["name": "read", "arguments": "{}", "argumentsTruncated": false, "callKey": "two"],
                ["name": "read", "arguments": "{}", "argumentsTruncated": false, "callKey": "three"]]]
        ]])
        var combined = try #require(page.messages.first)
        let later = try #require(page.messages.last)
        let nextPosition = combined.blockSummaries.count
        combined.blockSummaries += later.blockSummaries
        combined.toolCalls += later.toolCalls.map { original in
            var call = original
            call.index += nextPosition
            return call
        }
        let entry = AlfonChatEntry.turn(combined)
        #expect(combined.toolCalls.map(\.index) == [1, 2, 3])
        let display = ToolRowSamples.display(try ToolRowSamples.cache())
        let rows = ToolRowStore(); rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let prepared = rows.rows(for: entry, width: 320)
        #expect(Set(prepared.keys) == [1])
        let promised = ToolRowPreviewTranscriptView.height(entry: entry, width: 352, store: rows)
        var selected: [Int] = []
        let view = ToolRowPreviewTranscriptView(entry: entry, width: 352, prepared: prepared) { selected.append($0.index) }
        view.frame = CGRect(x: 0, y: 0, width: 352, height: promised)
        view.layoutIfNeeded()
        let realised = view.systemLayoutSizeFitting(CGSize(width: 352, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(realised - promised) <= 0.5, "promised \(promised), realised \(realised)")
        let flow = try #require(ToolRowSamples.descendants(view, ToolCallRowsView.self).first)
        flow.layoutIfNeeded()
        #expect(flow.segmentViews.count == 3)
        #expect((flow.segmentViews.first as? ToolChipFlowView)?.chips.first?.call == nil)
        let rich = try #require(flow.segmentViews[1] as? ToolTemplateRowView)
        rich.sendActions(for: .touchUpInside)
        let last = try #require(flow.segmentViews.last as? ToolChipFlowView)
        last.chips.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(selected == [1, 2, 3])
        var cache = display.cache
        cache.records["unknown"] = "{\"exitCode\":0}"
        display.restore(cache)
        #expect(await rows.fillChangedRecords(display: display) == false)
        cache.records["one"] = "{\"exitCode\":0}"
        display.restore(cache)
        #expect(await rows.fillChangedRecords(display: display))
        #expect(ToolRowPreviewTranscriptView.height(entry: entry, width: 352, store: rows) == promised)
        #expect(rows.rows(for: entry, width: 320)[1]?.timing.fillFailed == false)
    }

    @Test func identicalRichCallsNeverShareTheirFilledTree() async throws {
        var message = try ToolRowSamples.message()
        message.blockSummaries = ["bash", "bash"]
        var second = message.toolCalls[0]; second.index = 1; second.callKey = "another"
        message.toolCalls.append(second)
        var cache = try ToolRowSamples.cache()
        cache.records[message.toolCalls[0].callKey!] = "{\"exitCode\":0}"
        let display = ToolRowSamples.display(cache), rows = ToolRowStore()
        rows.beginDraw(0)
        await rows.prepare([.turn(message)], width: 320, display: display)
        let result = rows.rows(for: .turn(message), width: 320)
        #expect(result.count == 2)
        #expect(result[0]?.measurement.nodes != result[1]?.measurement.nodes)
        cache.records["another"] = "{\"exitCode\":1}"
        display.restore(cache)
        let first = result[0]
        #expect(await rows.fillChangedRecords(display: display))
        #expect(rows.rows(for: .turn(message), width: 320)[0] == first)
        #expect(rows.rows(for: .turn(message), width: 320)[1]?.timing.fillFailed == false)
    }

    @Test func recordObservationFillsOffMainWithoutAHeightChangeOrNewRead() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let client = ToolDisplayFake(), display = ToolRowSamples.display(try ToolRowSamples.cache(), client: client)
        let probe = ToolRowProbe(), rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let height = ToolRowPreviewTranscriptView.height(entry: entry, width: 352, store: rows)
        var fills = 0
        rows.observeRecords(display: display) { fills += 1 }
        var cache = display.cache
        cache.records[message.toolCalls[0].callKey!] = "{\"exitCode\":0}"
        display.restore(cache)
        #expect(await WatchTestSupport.eventually { fills == 1 })
        #expect(ToolRowPreviewTranscriptView.height(entry: entry, width: 352, store: rows) == height)
        #expect(await probe.count == 2)
        #expect(await probe.allOffMain)
        try ToolRowSamples.replaceTemplate(&cache, call: message.toolCalls[0]) { $0["source"] = ToolRowSamples.tallerRow }
        display.restore(cache)
        await WatchTestSupport.settle()
        #expect(fills == 1)
        #expect(await probe.count == 2)
        #expect(await client.requests.isEmpty)
    }

    @Test func insertionFreezesChipsAndRevisionsAcrossReuseRefreshAndSizeChanges() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(ToolDisplayCache()), rows = ToolRowStore()
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        var cache = try ToolRowSamples.cache()
        display.restore(cache)
        await rows.prepare([entry], width: 280, display: display)
        #expect(rows.rows(for: entry, width: 280).isEmpty)
        rows.beginDraw(1)
        await rows.prepare([entry], width: 320, display: display)
        let old = try #require(rows.rows(for: entry, width: 320)[0])
        try ToolRowSamples.replaceTemplate(&cache, call: message.toolCalls[0]) { document in
            document["source"] = ToolRowSamples.tallerRow
        }
        let pin = message.toolCalls[0].schemaPin!
        var answer = try #require(ToolCallJSON.decode(cache.views[pin]!.json) as? [String: Any])
        answer["templateRevision"] = 2
        cache.views[pin] = ToolDisplayView.decode(answer)
        display.restore(cache)
        await rows.prepare([entry], width: 280, display: display)
        #expect(rows.rows(for: entry, width: 280)[0]?.measurement.height == old.measurement.height)
        rows.textSize = "extraLarge"
        await rows.prepare([entry], width: 280, display: display)
        #expect(rows.rows(for: entry, width: 280)[0]?.measurement.height == old.measurement.height)
        var inserted = message; inserted.messageID = "later"
        await rows.prepare([.turn(inserted)], width: 280, display: display)
        let fresh = try #require(rows.rows(for: .turn(inserted), width: 280)[0])
        #expect(fresh.measurement.height > old.measurement.height)
        rows.beginDraw(2)
        await rows.prepare([entry], width: 280, display: display)
        let reopened = try #require(rows.rows(for: entry, width: 280)[0])
        #expect(reopened.measurement.height == fresh.measurement.height)
    }

    @Test func liveToStoredStaysAChipUntilAFreshDraw() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(try ToolRowSamples.cache()), rows = ToolRowStore()
        rows.beginDraw(0); rows.keepLivePresentation(messageID: message.messageID)
        await rows.prepare([entry], width: 320, display: display)
        #expect(rows.rows(for: entry, width: 320).isEmpty)
        rows.beginDraw(1)
        await rows.prepare([entry], width: 320, display: display)
        #expect(rows.rows(for: entry, width: 320).count == 1)
    }

    @Test func failedWidthMeasurementUsesAChipWithoutAdoptingANewerTemplate() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(try ToolRowSamples.cache())
        let rows = ToolRowStore(prepare: { template, input, width, textSize in
            guard width == 320 else { return nil }
            return await ToolRowPreparer.shared.prepare(template: template, input: input, width: width, textSize: textSize)
        })
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        #expect(rows.rows(for: entry, width: 320).count == 1)
        await rows.prepare([entry], width: 280, display: display)
        #expect(rows.rows(for: entry, width: 280).isEmpty)
        #expect(!rows.needsPreparation([entry], width: 280, display: display))
    }

    @Test func injectedFillFailureKeepsTheFrameAndPoisonsTheNextFreshDraw() async throws { try await failedFill(.failure) }
    @Test func nonconformingFilledHeightKeepsTheFrameAndPoisonsTheNextFreshDraw() async throws { try await failedFill(.differentHeight) }
    @Test func missedFillBudgetKeepsTheFrameAndPoisonsTheNextFreshDraw() async throws { try await failedFill(.budget) }

    private func failedFill(_ mode: ToolRowProbe.Mode) async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(try ToolRowSamples.cache()), probe = ToolRowProbe(mode: mode)
        display.updateShownCalls(message.toolCalls)
        let rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let before = try #require(rows.rows(for: entry, width: 320)[0])
        var cache = display.cache
        cache.records[message.toolCalls[0].callKey!] = "{\"exitCode\":0}"
        display.restore(cache)
        #expect(await rows.fillChangedRecords(display: display))
        let after = try #require(rows.rows(for: entry, width: 320)[0])
        #expect(after.measurement.height == before.measurement.height)
        #expect(after.timing.fillFailed)
        #expect(display.cache.failedRowInputs?.count == 1)
        #expect(display.cache.templates.count == 1)
        rows.beginDraw(1)
        await rows.prepare([entry], width: 320, display: display)
        #expect(rows.rows(for: entry, width: 320).isEmpty)
        let reopened = ToolRowSamples.display(display.cache)
        let fresh = ToolRowStore(); fresh.beginDraw(0)
        await fresh.prepare([entry], width: 320, display: reopened)
        #expect(fresh.rows(for: entry, width: 320).isEmpty)
    }

    @Test func aRecordWithSchemaFieldFillsAtInsertionWithoutChangingHeight() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        var cache = try ToolRowSamples.cache()
        let call = message.toolCalls[0], pin = call.schemaPin!
        var view = try #require(ToolCallJSON.decode(cache.views[pin]!.json) as? [String: Any])
        var schema = try #require(view["recordSchema"] as? [String: Any])
        var fields = try #require(schema["fields"] as? [String: Any])
        fields["schema"] = "code"; schema["fields"] = fields; view["recordSchema"] = schema
        cache.views[pin] = ToolDisplayView.decode(view)
        let display = ToolRowSamples.display(cache), rows = ToolRowStore()
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let waiting = try #require(rows.rows(for: entry, width: 320)[0])
        cache.records[call.callKey!] = #"{"exitCode":0,"schema":"v2"}"#
        display.restore(cache)
        let fresh = ToolRowStore(); fresh.beginDraw(0)
        await fresh.prepare([entry], width: 320, display: display)
        let filled = try #require(fresh.rows(for: entry, width: 320)[0])
        #expect(!filled.timing.fillFailed)
        #expect(filled.measurement.height == waiting.measurement.height)
        #expect(filled.measurement.nodes != waiting.measurement.nodes)
    }
    @Test func aLateRecordWithSchemaFieldFillsWithoutChangingHeight() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(try ToolRowSamples.cache()), rows = ToolRowStore()
        display.updateShownCalls(message.toolCalls)
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let waiting = try #require(rows.rows(for: entry, width: 320)[0])
        var cache = display.cache
        cache.records[message.toolCalls[0].callKey!] = #"{"exitCode":0,"schema":"v2"}"#
        display.restore(cache)
        #expect(await rows.fillChangedRecords(display: display))
        let row = try #require(rows.rows(for: entry, width: 320)[0])
        #expect(!row.timing.fillFailed && row.measurement.height == waiting.measurement.height)
        #expect(row.measurement.nodes != waiting.measurement.nodes)
        rows.beginDraw(1)
        await rows.prepare([entry], width: 320, display: display)
        let fresh = try #require(rows.rows(for: entry, width: 320)[0])
        #expect(!fresh.timing.fillFailed && fresh.measurement.height == waiting.measurement.height)
        #expect(fresh.measurement.nodes == row.measurement.nodes)
    }

    @Test func aSchemaFieldRefillsTheStagedPresentationAtTheSameHeight() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(try ToolRowSamples.cache()), rows = ToolRowStore()
        let initial = await rows.prepareEntry(entry, width: 320, previous: nil, preservingCallsIn: nil,
                                              waitForNewPins: false, display: display)
        let waiting = try #require(rows.rows(for: entry, presentation: initial)[0])
        var cache = display.cache
        cache.records[message.toolCalls[0].callKey!] = #"{"exitCode":0,"schema":"v2"}"#
        display.restore(cache)
        let filled = try #require(await rows.refillEntry(entry, width: 320, previous: initial,
                                                         records: cache.recordsReply, display: display))
        let row = try #require(rows.rows(for: entry, presentation: filled)[0])
        #expect(!row.timing.fillFailed)
        #expect(row.measurement.height == waiting.measurement.height)
        #expect(row.measurement.nodes != waiting.measurement.nodes)
    }

    @Test func aStartRecordAloneRefillsAPreparedRowAtTheSameFrames() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let call = message.toolCalls[0], key = try #require(call.callKey)
        var cache = try ToolRowSamples.cache()
        try ToolRowSamples.replaceTemplate(&cache, call: call) { $0["source"] = """
            <ToolHeader icon="terminal" title="Command" />
            <Slot width="short" needs={view.start}>
            <Badge text="Started" />
            </Slot>

            """ }
        let display = ToolRowSamples.display(cache), rows = ToolRowStore()
        let initial = await rows.prepareEntry(entry, width: 320, previous: nil, preservingCallsIn: nil,
                                              waitForNewPins: false, display: display)
        let waiting = try #require(rows.rows(for: entry, presentation: initial)[0])
        try #require(waiting.measurement.nodes.map { $0.node["c"]?.string } == ["ToolHeader", "Slot"])
        #expect(waiting.measurement.nodes.last?.node["p"]?["waiting"] == .bool(true))
        cache.starts[key] = #"{"description":"Run the module tests"}"#
        display.restore(cache)
        let filled = try #require(await rows.refillEntry(entry, width: 320, previous: initial,
                                                         records: display.cache.recordsReply, display: display))
        let row = try #require(rows.rows(for: entry, presentation: filled)[0])
        #expect(!row.timing.fillFailed)
        #expect(row.measurement.nodes.count == waiting.measurement.nodes.count)
        #expect(row.measurement.nodes.map(\.frame) == waiting.measurement.nodes.map(\.frame))
        #expect(row.measurement.height == waiting.measurement.height)
        let slot = try #require(row.measurement.nodes.last)
        #expect(slot.node["p"]?["waiting"] != .bool(true))
        #expect(slot.children.first?.node["p"]?["text"]?.string == "Started")
        // Nothing else changed, so a second pass has nothing to refill.
        #expect(await rows.refillEntry(entry, width: 320, previous: filled,
                                       records: display.cache.recordsReply, display: display) == nil)
    }

    @Test func undeclaredRecordFieldDoesNotChangeTheDrawnRowOrHeight() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        var cache = try ToolRowSamples.cache()
        let key = message.toolCalls[0].callKey!
        cache.records[key] = #"{"exitCode":0}"#
        let display = ToolRowSamples.display(cache), rows = ToolRowStore()
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let original = try #require(rows.rows(for: entry, width: 320)[0])
        cache.records[key] = #"{"exitCode":0,"futureField":"extra"}"#
        display.restore(cache)
        let fresh = ToolRowStore(); fresh.beginDraw(0)
        await fresh.prepare([entry], width: 320, display: display)
        let extended = try #require(fresh.rows(for: entry, width: 320)[0])
        #expect(!extended.timing.fillFailed)
        #expect(extended.measurement.height == original.measurement.height)
        #expect(extended.measurement.nodes == original.measurement.nodes)
    }

    @Test func recordFirstCompletionLaterNeverChangesHeight() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let call = message.toolCalls[0], key = call.callKey!
        var cache = try ToolRowSamples.cache()
        try ToolRowSamples.replaceTemplate(&cache, call: call) { $0["source"] = """
            <ToolHeader icon="terminal" title="Command" />
            <Slot width="short" needs={view.completion}>
            <Badge text="Done" />
            </Slot>

            """ }
        cache.records[key] = "{\"outcome\":\"held\"}"
        let display = ToolRowSamples.display(cache), rows = ToolRowStore()
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let before = try #require(rows.rows(for: entry, width: 320)[0])
        try #require(before.measurement.nodes.map { $0.node["c"]?.string } == ["ToolHeader", "Slot"])
        let waiting = before.measurement.nodes.last?.node["p"]?["waiting"]
        #expect(waiting == .bool(true))
        var completed = display.cache; completed.completions[key] = "{\"exitCode\":0}"
        display.restore(completed)
        #expect(await rows.fillChangedRecords(display: display))
        let after = try #require(rows.rows(for: entry, width: 320)[0])
        #expect(after.measurement.height == before.measurement.height)
        #expect(after.timing.fillFailed == false)
        let filled = try #require(after.measurement.nodes.last)
        #expect(filled.node["c"]?.string == "Slot" && filled.node["p"]?["waiting"] != .bool(true))
        #expect(filled.children.first?.node["p"]?["text"]?.string == "Done")
    }

    @Test func noTimerOrViewNoticeReevaluatesRowsAndMeasurementKeysIncludeAllInputs() async throws {
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let display = ToolRowSamples.display(try ToolRowSamples.cache()), probe = ToolRowProbe()
        let rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        rows.zone = "UTC"
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        #expect(await probe.count == 1)
        await rows.prepare([entry], width: 320, display: display)
        #expect(await rows.fillChangedRecords(display: display) == false)
        try await Task.sleep(for: .milliseconds(30))
        #expect(await probe.count == 1)
        rows.zone = "Europe/Madrid"
        await rows.prepare([entry], width: 320, display: display)
        rows.textSize = "extraLarge"
        await rows.prepare([entry], width: 320, display: display)
        await rows.prepare([entry], width: 280, display: display)
        #expect(await probe.count == 4)
        #expect(await probe.allOffMain)
    }

    @Test func libraryToolRowGeometry() async throws {
        let result = await OccipitalEngine.shared.prepare(.toolTemplate(.init(
            source: Data("""
                <ToolHeader icon="terminal" title={input.command}>
                <Slot width="short" needs={view.record}>
                <Badge text="Done" />
                </Slot>
                </ToolHeader>

                """.utf8),
            profile: .row, input: #"{"command":"pwd"}"#, nowMs: 0, zone: "UTC")))
        let response = try #require(result.calls.first?.response)
        let evaluated = try #require(RichJSON.parse(response)?["tree"])
        let header = try #require(evaluated["k"]?.array?.first)
        #expect(header["c"]?.string == "ToolHeader" && header["p"]?["title"]?.string == "pwd")
        let tree = RichReplyStore.json(evaluated)
        let measured = await OccipitalEngine.shared.prepare(.measureTree(tree: tree,
            layout: #"{"width":"320","content_size_category":"normal","network":"unknown","placement":"row"}"#))
        let layout = try #require(measured.calls.first?.response.flatMap(RichJSON.parse))
        let boxes = try #require(layout["boxes"]?.array)
        #expect(Set(boxes.compactMap { $0["path"]?.string }) == ["/0", "/0/0"])
        let rowHeight = try #require(layout["height"]?["known"]?.string)
        #expect(Double(rowHeight).map { $0 > 0 } == true)
        #expect(boxes.first { $0["path"]?.string == "/0" }?["height"]?.string == rowHeight)
        #expect(result.legacyReason == nil)
        #expect(measured.legacyReason == nil)
    }
}

@MainActor
enum ToolRowSamples {
    static let tallerRow = """
        <ToolHeader icon="terminal" title="Command" />
        <Slot width="fill" lines={3} needs={view.record}>
        <ToolText text="Saved" />
        </Slot>
        """

    static let recordAndCompletion = """
        <ToolHeader icon="terminal" title="Command">
        <Slot width="short" needs={view.record}>
        <Badge text="Saved" />
        </Slot>
        </ToolHeader>
        <Slot width="fill" needs={view.completion}>
        <Badge text="Done" />
        </Slot>
        """

    static let now: UInt64 = 1_793_500_010_000
    nonisolated static let retiredDigest = "6e3239281ade150b0935a2ca239ead0f7f922ab0fdeeffc470a19fc0fbf3ddb0"
    nonisolated static let replyDigest = "a6ea6f5d65a8e71f9794c1a19da76730fe3c83eb22387d3d2aeaa0d9fc440963"
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-tool-display-v12")
    static func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file + ".json")) }
    static func reply(_ file: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(file), method: operation.rawValue)
    }
    static func message() throws -> AgentTranscriptMessage {
        var message = try #require(AgentTranscriptDecoder.decode(ToolDisplayWire.object(
            reply("01-page-with-call-keys", .sessionTranscriptPage))).messages.first)
        message.text = ""; message.reasoning = []
        message.blockSummaries = ["bash"]
        message.toolCalls = [try #require(message.toolCalls.first)]
        return message
    }

    static func cache() throws -> ToolDisplayCache {
        var cache = ToolDisplayCache()
        let call = try #require(message().toolCalls.first)
        _ = try cache.mergeViews(reply("02-views", .displayViews), requested: [call.schemaPin!])
        try cache.insertTemplate(reply("04-template", .displayTemplate), digest: cache.views[call.schemaPin!]!.row!)
        cache.loadingWindowMs = 5_000
        return cache
    }

    static func display(_ cache: ToolDisplayCache, client: ToolDisplayFake = ToolDisplayFake()) -> ToolDisplayStore {
        let display = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        display.restore(cache)
        return display
    }

    static func replaceTemplate(_ cache: inout ToolDisplayCache, call: AgentToolCall, edit: (inout [String: Any]) -> Void) throws {
        let pin = try #require(call.schemaPin), view = try #require(cache.views[pin])
        var document = try #require(ToolCallJSON.decode(cache.templates[view.row!]!) as? [String: Any])
        edit(&document)
        let json = try #require(ToolCallJSON.encode(document)), digest = ToolDisplayCache.digest(json)
        cache.templates[digest] = json
        var answer = try #require(ToolCallJSON.decode(view.json) as? [String: Any])
        answer["row"] = digest
        cache.views[pin] = ToolDisplayView.decode(answer)
    }

    static func descendants<T: UIView>(_ view: UIView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
    }
}

actor ToolRowProbe {
    enum Mode: Sendable { case normal, failure, differentHeight, budget }
    let mode: Mode
    private(set) var count = 0
    private(set) var allOffMain = true
    init(mode: Mode = .normal) { self.mode = mode }
    func prepare(_ template: ToolRowTemplate, _ input: ToolCallTemplateInput, _ width: CGFloat, _ textSize: String) async -> ToolRowMeasurement? {
        count += 1; allOffMain = allOffMain && !Thread.isMainThread
        let filled = RichJSON.parse(input.view)?["record"] != .null
        if filled, mode == .failure { return nil }
        if filled, mode == .budget {
            return await ToolRowPreparer(engine: .isolatedForTesting(), budget: .nanoseconds(1))
                .prepare(template: template, input: input, width: width, textSize: textSize)
        }
        var result = await ToolRowPreparer.shared.prepare(template: template, input: input, width: width, textSize: textSize)
        if filled, mode == .differentHeight { result?.height += 12 }
        return result
    }
}

extension ToolRowLayoutTests {
    @Test func currentToolCatalogAdmitsNarrowAndRefusesUnknownDigests() throws {
        let catalog = try #require(PushAppDelegate.richUIVersion?.toolCatalog)
        let source = try EngineFixtures.vector("template-bash-row-narrow-waiting.json").bytes("src")
        #expect(try admittedRow(source: source, catalogDigest: catalog.digest) != nil)
        #expect(try admittedRow(source: source, catalogDigest: String(repeating: "0", count: 64)) == nil)
        #expect(try admittedRow(source: source, catalogDigest: ToolRowSamples.retiredDigest) == nil)
    }

    @Test func narrowWaitingAndFilledVectorsReplayThroughEngineAndProductionRowPreparer() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.setMetricsProvider { OccipitalFixedMetrics() }
        let preparer = ToolRowPreparer(engine: engine)
        let catalog = try #require(PushAppDelegate.richUIVersion?.toolCatalog)
        var firstHeight: CGFloat?
        for state in ["waiting", "filled"] {
            let vector = try EngineFixtures.vector("template-bash-row-narrow-\(state).json")
            let request = try vector.toolTemplate()
            let evaluated = await engine.prepare(.toolTemplate(request))
            guard case .text(let expectedTree) = vector.response else { throw EngineFixtures.Failure.invalidVector(state) }
            #expect(evaluated.legacyReason == nil)
            #expect(evaluated.calls.first?.response == expectedTree)

            let measureVector = try EngineFixtures.vector("measure-tree-bash-row-narrow-\(state).json")
            let measured = await engine.prepare(try measureVector.operation())
            guard case .text(let expectedMeasure) = measureVector.response else { throw EngineFixtures.Failure.invalidVector(state) }
            #expect(measured.legacyReason == nil)
            #expect(measured.calls.first?.response == expectedMeasure)
            let geometry = try #require(expectedMeasure.flatMap(RichJSON.parse))
            let expectedHeight = CGFloat(try #require(geometry["height"]?["known"]?.string.flatMap(Double.init)))
            let template = try #require(try admittedRow(source: request.source, catalogDigest: catalog.digest))
            let input = ToolCallTemplateInput(input: request.input, inputTruncatedFields: request.truncatedFields,
                view: request.view, nowMs: request.nowMs, zone: request.zone)
            let prepared = try #require(await preparer.prepare(template: template, input: input, width: 200, textSize: "large"))
            #expect(prepared.height == expectedHeight)
            if let firstHeight { #expect(prepared.height == firstHeight) } else { firstHeight = prepared.height }
            let children = try #require(prepared.nodes.first?.children)
            let slots = children.filter { $0.node["c"]?.string == "Slot" }
            try #require(slots.count == 1)
            #expect(slots[0].box.size == CGSize(width: 8, height: 20))
            let header = try #require(prepared.nodes.first?.header)
            #expect(header.slot.maxX == 200)
            #expect(header.title.maxX <= header.slot.minX)
            #expect(slots.allSatisfy { ($0.node["p"]?["waiting"] == .bool(true)) == (state == "waiting") })
            #expect(slots.allSatisfy { $0.children.isEmpty == (state == "waiting") })

            let row = ToolTemplateRowView(prepared: .init(measurement: prepared, timing: .init()), context: .init(), action: {})
            row.frame = CGRect(x: 0, y: 0, width: 200, height: prepared.height)
            row.layoutIfNeeded()
            let title = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first?
                .subviews.compactMap { $0 as? RichTextView }.first)
            #expect(title.measurement.isTruncated)
            #expect(row.systemLayoutSizeFitting(CGSize(width: 200, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height == expectedHeight)
        }
    }

    private func admittedRow(source: Data, catalogDigest: String) throws -> ToolRowTemplate? {
        let cache = try ToolRowSamples.cache()
        let original = try #require(cache.templates.values.first)
        var document = try #require(ToolCallJSON.decode(original) as? [String: Any])
        document["source"] = String(decoding: source, as: UTF8.self)
        document["catalog"] = ["version": "1.1", "digest": "sha256:" + catalogDigest]
        let json = try #require(ToolCallJSON.encode(document))
        return ToolRowTemplate.admit(json: json, digest: ToolDisplayCache.digest(json), version: PushAppDelegate.richUIVersion)
    }
}

/// The tool catalog's alignment rule for a Card row: each child sits by the
/// row's `align` within its line, and a Slot's shorter content sits the same
/// way inside the Slot's box. Boxes never change size.
@Suite @MainActor
struct ToolRowAlignTests {
    private static func node(_ component: String, height: CGFloat, children: [ToolRowNode] = []) -> ToolRowNode {
        let size = CGSize(width: 40, height: height)
        return ToolRowNode(node: .object([("c", .string(component))]), frame: CGRect(origin: .zero, size: size),
                           box: RichMeasuredBox(size: size, state: .ready), children: children)
    }

    /// A 24 pt row: a 24 pt label beside a 24 pt Slot holding 16 pt of text.
    private static func row() -> [ToolRowNode] {
        [node("TextContent", height: 24), node("Slot", height: 24, children: [node("TextContent", height: 16)])]
    }

    @Test func centreSitsShorterSlotContentInTheMiddle() {
        var children = Self.row()
        ToolRowPreparer.alignRow(&children, align: "center")
        #expect(children[1].children[0].frame.origin.y == 4)
        #expect(children[1].box.size.height == 24)
    }

    @Test func endSitsShorterSlotContentAtTheBottom() {
        var children = Self.row()
        ToolRowPreparer.alignRow(&children, align: "end")
        #expect(children[1].children[0].frame.origin.y == 8)
    }

    @Test func startAndNoAlignKeepContentAtTheTop() {
        for align in ["start", nil] as [String?] {
            var children = Self.row()
            ToolRowPreparer.alignRow(&children, align: align)
            #expect(children[1].children[0].frame.origin.y == 0)
        }
    }

    @Test func centreSitsAShorterChildInTheMiddleOfItsLine() {
        var children = [Self.node("TextContent", height: 24), Self.node("Badge", height: 18)]
        ToolRowPreparer.alignRow(&children, align: "center")
        #expect(children[0].frame.origin.y == 0)
        #expect(children[1].frame.origin.y == 3)
    }
}
