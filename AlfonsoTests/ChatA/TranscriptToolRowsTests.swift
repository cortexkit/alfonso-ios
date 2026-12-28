import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor
struct TranscriptToolRowsTests {
    @Test func revealWithUnchangedDesignKeepsThePreparedRows() async throws {
        let entry = AlfonChatEntry.turn(try toolMessage("unchanged", ordinal: 1))
        let probe = ToolRowProbe()
        let rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        let rig = Rig(entries: [entry], cache: try ToolRowSamples.cache(), rows: rows)
        await rig.start()
        let original = try rig.preparedRow(at: 0)
        rig.clearReports()
        rig.controller.rememberToolRowsBeforeHiding()

        let needsRefresh = rig.controller.reopenToolRows()
        if needsRefresh { await rig.reveal() }

        #expect(!needsRefresh)
        #expect(await probe.count == 1)
        #expect(try rig.preparedRow(at: 0) == original)
        #expect(rig.measured.isEmpty)
    }

    @Test func revealAfterAViewChangesPreparesTheNewDesign() async throws {
        let message = try toolMessage("changed", ordinal: 1)
        let entry = AlfonChatEntry.turn(message)
        let probe = ToolRowProbe()
        let rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        var cache = try ToolRowSamples.cache()
        var revised = cache
        try ToolRowSamples.replaceTemplate(&revised, call: message.toolCalls[0]) {
            $0["source"] = ToolRowSamples.tallerRow
        }
        cache.templates = revised.templates
        let rig = Rig(entries: [entry], cache: cache, rows: rows)
        await rig.start()
        let previous = try rig.preparedRow(at: 0)
        rig.clearReports()
        rig.controller.rememberToolRowsBeforeHiding()

        rig.display.restore(revised)

        try #require(rig.controller.reopenToolRows())
        await rig.reveal()
        let changed = try rig.preparedRow(at: 0)
        #expect(await probe.count == 2)
        #expect(changed.presentationID != previous.presentationID)
        #expect(changed.measurement.height != previous.measurement.height)
        try rig.expectExactHeight(at: 0)
    }

    @Test func callsSharingATemplateAdmitItOnce() async throws {
        let entries = try (0..<6).map { AlfonChatEntry.turn(try toolMessage("call-\($0)", ordinal: Int64($0))) }
        let rig = Rig(entries: entries, cache: try ToolRowSamples.cache())
        var admissions = 0
        rig.display.didAdmitTemplateForTesting = { admissions += 1 }
        await rig.start()
        let cell = try rig.cell(at: entries.count - 1)
        #expect(ToolRowSamples.descendants(cell, ToolTemplateRowView.self).count == 1)
        #expect(admissions == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_TOOL_ROWS_BENCHMARK"] == "1"))
    func releaseRecordsAndPageRevealBenchmark() async throws {
        for viewChanged in [false, true] { try await measureRecordsAndReveal(viewChanged: viewChanged) }
    }

    private func measureRecordsAndReveal(viewChanged: Bool) async throws {
        var cache = try ToolRowSamples.cache()
        let watchFixture = ToolRowSamples.folder.deletingLastPathComponent()
            .appendingPathComponent("phone-reader-notice-records-aft-v1/09-template-bash_watch-row")
        let watchRequest = try ToolDisplayWire.object(Data(contentsOf: watchFixture.appendingPathExtension("request.json")))
        let watchDigest = try #require((watchRequest["params"] as? [String: Any])?["digest"] as? String)
        let watchReply = try FedManagementClient.decodeReply(
            body: Data(contentsOf: watchFixture.appendingPathExtension("json")), method: FedOperation.displayTemplate.rawValue)
        try cache.insertTemplate(watchReply, digest: watchDigest)
        let watchPin = "benchmark-watch"
        cache.views[watchPin] = try #require(ToolDisplayView.decode(["row": watchDigest]))

        let sample = try ToolRowSamples.message()
        let sampleCall = try #require(sample.toolCalls.first)
        var calls: [AgentToolCall] = []
        let entries = (0..<300).map { turn -> AlfonChatEntry in
            var message = sample
            message.ordinal = Int64(turn)
            message.messageID = "turn-\(turn)"
            message.blockSummaries = Array(repeating: sampleCall.name, count: 5)
            message.toolCalls = (0..<5).map { index in
                var call = sampleCall
                call.index = index
                call.callKey = "call-\(turn)-\(index)"
                if index.isMultiple(of: 2) { call.schemaPin = watchPin }
                return call
            }
            calls.append(contentsOf: message.toolCalls)
            return .turn(message)
        }

        let display = ToolRowSamples.display(cache)
        display.updateShownCalls(calls, freshDraw: true)
        let record = ToolCallRecord(["record": ["stored": true]])
        let records = Dictionary(uniqueKeysWithValues: calls.compactMap(\.callKey).map { ($0, record) })
        let recordsWallStart = CACurrentMediaTime()
        let recordsCPUStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        display.receive(records: records)
        let recordsCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - recordsCPUStart
        let recordsWall = CACurrentMediaTime() - recordsWallStart
        #expect(display.cache.records.count == calls.count)

        let rig = Rig(entries: entries, cache: cache)
        await rig.start()
        let last = try rig.cell(at: entries.count - 1)
        try #require(ToolRowSamples.descendants(last, ToolTemplateRowView.self).count == 5)
        rig.controller.rememberToolRowsBeforeHiding()
        if viewChanged {
            let originalPin = try #require(sampleCall.schemaPin)
            cache.views[watchPin] = try #require(cache.views[originalPin])
            rig.display.restore(cache)
        }
        // CPU time excludes suspensions spent waiting on the fake transport or template worker.
        let revealWallStart = CACurrentMediaTime()
        let revealCPUStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let refresh = rig.controller.reopenToolRows()
        if refresh { await rig.reveal() }
        let revealCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - revealCPUStart
        let revealWall = CACurrentMediaTime() - revealWallStart
        #expect(refresh == viewChanged)
        print(String(format: "TOOL_ROWS_BENCH view_changed=%d turns=%d calls=%d records_main_ms=%.3f records_wall_ms=%.3f reveal_main_ms=%.3f reveal_wall_ms=%.3f",
                     viewChanged ? 1 : 0, entries.count, calls.count, Double(recordsCPU) / 1e6, recordsWall * 1e3,
                     Double(revealCPU) / 1e6, revealWall * 1e3))
    }

    @Test(arguments: ["current", "missing", "retired", "evaluation error", "measurement error"])
    func storedCallsUseOnlyUsableCurrentCatalogRows(_ mode: String) async throws {
        let message = try toolMessage("stored", ordinal: 1)
        let entry = AlfonChatEntry.turn(message)
        var cache = try ToolRowSamples.cache()
        switch mode {
        case "missing": cache.templates.removeAll()
        case "retired":
            try ToolRowSamples.replaceTemplate(&cache, call: message.toolCalls[0]) {
                $0["catalog"] = ["version": "1.1", "digest": "sha256:" + ToolRowSamples.retiredDigest]
            }
        case "evaluation error":
            try ToolRowSamples.replaceTemplate(&cache, call: message.toolCalls[0]) {
                $0["source"] = "<NotACatalogComponent />"
            }
        default: break
        }
        let rows = mode == "measurement error" ? ToolRowStore(prepare: { _, _, _, _ in nil }) : ToolRowStore()
        let rig = Rig(entries: [entry], cache: cache, rows: rows)
        await rig.start()
        let cell = try rig.cell(at: 0)
        if mode == "current" {
            #expect(ToolRowSamples.descendants(cell, ToolTemplateRowView.self).count == 1)
            #expect(ToolRowSamples.descendants(cell, ToolChipView.self).isEmpty)
        } else {
            #expect(ToolRowSamples.descendants(cell, ToolTemplateRowView.self).isEmpty)
            #expect(ToolRowSamples.descendants(cell, ToolChipView.self).map { $0.call?.callKey } == ["stored"])
        }
        try rig.expectExactHeight(at: 0)
    }

    @Test(arguments: [false, true])
    func mixedTurnKeepsCallOrderHolesAndChipPacking(_ grouped: Bool) async throws {
        var message = try toolMessage("first", ordinal: 1)
        let first = message.toolCalls[0]
        var chipOne = first; chipOne.index = 1; chipOne.callKey = "second"; chipOne.schemaPin = nil
        chipOne.argumentsJSON = "{}"; chipOne.input = nil
        var chipTwo = chipOne; chipTwo.index = 3; chipTwo.callKey = "third"
        var last = first; last.index = 4; last.callKey = "fourth"
        message.blockSummaries = ["bash", "bash", "read", "bash", "bash"]
        message.toolCalls = [first, chipOne, chipTwo, last]
        let baselineChips = ToolCallRowsLayout.localCalls(message.toolCalls, range: 1..<4)
        var entries = [AlfonChatEntry.turn(message)]
        if grouped {
            var earlier = message
            earlier.ordinal = 0
            earlier.messageID = "earlier"
            earlier.blockSummaries = Array(message.blockSummaries.prefix(2))
            earlier.toolCalls = [first, chipOne]
            message.blockSummaries = Array(message.blockSummaries.dropFirst(2))
            chipTwo.index -= 2
            last.index -= 2
            message.toolCalls = [chipTwo, last]
            entries = [.turn(earlier), .turn(message)]
        }
        let rig = Rig(entries: entries, cache: try ToolRowSamples.cache())
        var selected: [String] = []
        rig.controller.onSelectCall = { if let key = $0.callKey { selected.append(key) } }
        await rig.start()
        if grouped {
            var keys: [String?] = []
            for index in entries.indices {
                let cell = try rig.cell(at: index)
                let rows = try #require(ToolRowSamples.descendants(cell, ToolCallRowsView.self).first)
                try rig.expectExactHeight(at: index)
                for segment in rows.segmentViews {
                    if let template = segment as? ToolTemplateRowView { template.sendActions(for: .touchUpInside) }
                    if let chips = segment as? ToolChipFlowView {
                        keys += chips.chips.map { $0.call?.callKey }
                        #expect(chips.chips.allSatisfy { $0.frame.maxY <= chips.bounds.height })
                        for chip in chips.chips {
                            if chip.call == nil { #expect(!chip.isUserInteractionEnabled) }
                            chip.sendActions(for: .touchUpInside)
                        }
                    }
                }
            }
            #expect(keys == ["second", nil, "third"])
            #expect(selected == ["first", "second", "third", "fourth"])
            return
        }
        let cell = try rig.cell(at: 0)
        let mixed = try #require(ToolRowSamples.descendants(cell, ToolCallRowsView.self).first)
        #expect(mixed.segmentViews.count == 3)
        let leading = try #require(mixed.segmentViews.first as? ToolTemplateRowView)
        let chips = try #require(mixed.segmentViews.dropFirst().first as? ToolChipFlowView)
        let trailing = try #require(mixed.segmentViews.last as? ToolTemplateRowView)
        #expect(chips.chips.map { $0.call?.callKey } == ["second", nil, "third"])
        #expect(!chips.chips[1].isUserInteractionEnabled)
        #expect(chips.frame.height == ToolChipFlowView.height(names: ["bash", "read", "bash"],
            calls: baselineChips, width: chips.bounds.width))
        let positions = chips.chips.map { $0.convert($0.bounds, to: chips).minY }
        #expect(Set(positions).count == 1)
        leading.sendActions(for: .touchUpInside)
        chips.chips.forEach { $0.sendActions(for: .touchUpInside) }
        trailing.sendActions(for: .touchUpInside)
        #expect(selected == ["first", "second", "third", "fourth"])
        try rig.expectExactHeight(at: 0)
    }

    @Test(arguments: [false, true])
    func lateRecordAndCompletionFillOnlyTheirRealisedCall(_ fails: Bool) async throws {
        var message = try toolMessage("one", ordinal: 1)
        var two = message.toolCalls[0]; two.index = 1; two.callKey = "two"
        message.blockSummaries = ["bash", "bash"]
        message.toolCalls.append(two)
        var cache = try recordSlotCache(for: message.toolCalls[0])
        let probe = ToolRowProbe(mode: fails ? .failure : .normal)
        let rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        let entry = AlfonChatEntry.turn(message)
        let rig = Rig(entries: [entry], cache: cache, rows: rows)
        await rig.start()
        let before = try rig.cell(at: 0)
        let views = ToolRowSamples.descendants(before, ToolTemplateRowView.self)
        try #require(views.count == 2)
        let slots = ToolRowSamples.descendants(views[0], ToolSlotView.self)
        try #require(slots.count == 2)
        #expect(slots.allSatisfy { $0.look != .filled })
        let other = views[1].prepared
        let frame = before.frame
        rig.clearReports()

        cache.records["one"] = #"{"stored":true}"#
        rig.display.restore(cache)
        try #require(await WatchTestSupport.eventually { rig.reconfigured == [[entry.id]] })
        #expect(await probe.count == 3)
        #expect(await probe.allOffMain)
        #expect(rig.measured.isEmpty)
        #expect(try rig.cell(at: 0) === before)
        #expect(before.frame == frame)
        #expect(views[0].prepared.timing.fillFailed == fails)
        #expect(slots[0].look == (fails ? .notKept : .filled))
        #expect(slots[1].look != .filled)
        #expect(views[1].prepared == other)
        if !fails {
            rig.clearReports()
            cache.completions["one"] = #"{"done":true}"#
            rig.display.restore(cache)
            try #require(await WatchTestSupport.eventually { rig.reconfigured == [[entry.id]] })
            #expect(await probe.count == 4)
            #expect(rig.measured.isEmpty)
            #expect(before.frame == frame)
            #expect(slots[1].look == .filled)
            #expect(views[1].prepared == other)
        }
        try rig.expectExactHeight(at: 0)
    }

    @Test func extrasUseTheSameLineBelowATemplateOnlyWhenEnabled() async throws {
        var message = try toolMessage("details", ordinal: 1)
        message.toolCalls[0].phase = .answered
        message.toolCalls[0].startedAtMs = 1_000
        message.toolCalls[0].finishedAtMs = 2_000
        message.toolCalls[0].partKey = "details-call"
        let rig = Rig(entries: [.turn(message)], cache: try ToolRowSamples.cache())
        await rig.start()
        let without = try rig.cell(at: 0)
        let initialHeight = without.frame.height
        #expect(ToolRowSamples.descendants(without, ToolDetailsLineView.self).isEmpty)
        let details = ToolContextDetailsStore()
        let messageID = try #require(message.messageID)
        let item = ToolContextStatesReply.Item(kind: "tool", partRef: .init(partKey: "details-call"),
                                              state: "stamped", tokens: 42)
        details.apply(.init(state: "ready", version: "1", messages: [.init(messageID: messageID, items: [item])]),
                      requested: [messageID])
        rig.details = details
        rig.draw()
        let with = try rig.cell(at: 0)
        let template = try #require(ToolRowSamples.descendants(with, ToolTemplateRowView.self).first)
        let line = try #require(ToolRowSamples.descendants(with, ToolDetailsLineView.self).first)
        #expect(line.frame.minY == template.frame.maxY)
        #expect(line.frame.height == ToolDetailsLineView.reservedHeight)
        #expect(with.frame.height == initialHeight + ToolDetailsLineView.reservedHeight)
        #expect(ToolRowSamples.descendants(line, UILabel.self).contains { !$0.isHidden && $0.text == "1 s · 42 tokens" })
        #expect(ToolRowSamples.descendants(line, UILabel.self).contains { !$0.isHidden && $0.text == "Stamped" && $0.superview?.isHidden == false })
        try rig.expectExactHeight(at: 0)
        rig.details = nil
        rig.draw()
        #expect(try rig.cell(at: 0).frame.height == initialHeight)
        #expect(try ToolRowSamples.descendants(rig.cell(at: 0), ToolDetailsLineView.self).isEmpty)
    }

    @Test func aRecordFillsAnOffscreenToolRowWithoutChangingItsHeight() async throws {
        let target = try toolMessage("offscreen", ordinal: 1)
        var cache = try recordSlotCache(for: target.toolCalls[0])
        let first = AlfonChatEntry.turn(target)
        let latter = (2...20).map { ordinal in
            var turn = target
            turn.ordinal = Int64(ordinal)
            turn.messageID = "plain-\(ordinal)"
            turn.toolCalls = []
            turn.blockSummaries = []
            turn.text = "The following reply keeps the first row above the viewport."
            return AlfonChatEntry.turn(turn)
        }
        let client = ToolDisplayFake()
        let probe = ToolRowProbe()
        let rows = ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) })
        let rig = Rig(entries: [first] + latter, cache: cache, rows: rows, client: client)
        await rig.start()
        rig.scroll(to: 0)
        let unfilled = try #require(ToolRowSamples.descendants(rig.cell(at: 0), ToolSlotView.self).first)
        try #require(unfilled.look != .filled)
        let height = try #require(rig.height(at: 0))
        rig.collection.positionAtNewest()
        rig.collection.layoutIfNeeded()
        try #require(!rig.collection.indexPathsForVisibleItems.contains(IndexPath(item: 0, section: 0)))
        await rig.controller.checkToolRecords(rig.display)
        rig.clearReports()

        rig.display.setOnScreen(true)
        defer { rig.display.setOnScreen(false) }
        let revision = rig.display.recordRevision
        rig.display.receive(records: ["offscreen": ToolCallRecord(["record": ["stored": true]])])
        try #require(rig.display.changedRecordKeys(since: revision) == ["offscreen"])
        try #require(await WatchTestSupport.eventually { rig.reconfigured.contains([first.id]) })
        #expect(rig.reconfigured.allSatisfy { $0.isSubset(of: [first.id]) })

        rig.scroll(to: 0)
        let row = try #require(ToolRowSamples.descendants(rig.cell(at: 0), ToolTemplateRowView.self).first)
        let slot = try #require(ToolRowSamples.descendants(row, ToolSlotView.self).first)
        #expect(slot.look == .filled)
        #expect(rig.height(at: 0) == height)
        #expect(rig.measured.isEmpty)
    }
}

extension TranscriptToolRowsTests {
    @Test func unchangedReopenDoesNotCheckAnyToolViewJSON() async throws {
        let entries = try (1...24).map { AlfonChatEntry.turn(try toolMessage("reopen-\($0)", ordinal: Int64($0))) }
        var cache = try ToolRowSamples.cache()
        cache.views = cache.views.mapValues { _ in ToolDisplayView(json: #"{"page":"page-only"}"#, revision: 1) }
        let rows = ToolRowStore()
        var decodes = 0
        rows.didDecodePreparationViewForTesting = { _ in decodes += 1 }
        let rig = Rig(entries: entries, cache: cache, rows: rows)
        await rig.start()
        await rig.controller.checkToolRecords(rig.display)
        try #require(decodes >= entries.count)
        try #require(!rig.collection.indexPathsForVisibleItems.contains(IndexPath(item: 0, section: 0)))
        decodes = 0

        rig.controller.rememberToolRowsBeforeHiding()
        #expect(!rig.controller.reopenToolRows())
        // Both appearing and receiving an unchanged newest read refresh the same window.
        await rig.reveal()
        await rig.reveal()
        #expect(decodes == 0)
    }

    @Test func revealingAnOlderRowOnlyChecksTheNewToolRow() async throws {
        let older = AlfonChatEntry.turn(try toolMessage("paged", ordinal: 1))
        let tail = try (2...25).map { ordinal in
            var turn = try toolMessage("held-\(ordinal)", ordinal: Int64(ordinal))
            turn.toolCalls[0].schemaPin = "page-only"
            return AlfonChatEntry.turn(turn)
        }
        var cache = try ToolRowSamples.cache()
        cache.views["page-only"] = ToolDisplayView(json: #"{"page":"page-only"}"#, revision: 1)
        let rows = ToolRowStore()
        var checkedKeys: [String?] = []
        rows.didDecodePreparationViewForTesting = { checkedKeys.append($0) }
        let rig = Rig(entries: tail, cache: cache, rows: rows)
        await rig.start()
        await rig.controller.checkToolRecords(rig.display)
        checkedKeys.removeAll()
        // Growing the render window exposes a row with an unexamined tool call.
        rig.replaceEntries([older] + tail)
        await rig.reveal()
        #expect(rig.controller.drawnEntriesForTesting.first == older)
        #expect(Set(checkedKeys) == ["paged"])
        rig.scroll(to: 0)
        try rig.expectExactHeight(at: 0)
        _ = try rig.preparedRow(at: 0)
    }

    @Test(arguments: [false, true])
    func aRecordReceivedWhileUndrawnFillsTheInsertedPresentation(firstPaint: Bool) async throws {
        let target = try toolMessage("undrawn", ordinal: 1)
        let first = AlfonChatEntry.turn(target)
        let following = (2...8).map { index in
            AlfonChatEntry.turn(AgentTranscriptMessage(ordinal: Int64(index), role: "assistant",
                messageID: "following-\(index)", text: "A later reply.", blockSummaries: [], files: []))
        }
        let entries = [first] + following
        let client = ToolDisplayFake()
        let probe = ToolRowProbe()
        let rig = Rig(entries: entries, cache: try recordSlotCache(for: target.toolCalls[0]),
                      rows: ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) }), client: client)

        @MainActor func receiveWhileUndrawn() async {
            #expect(!rig.controller.drawnEntriesForTesting.contains(first))
            await rig.controller.checkToolRecords(rig.display)
            let revision = rig.display.recordRevision
            rig.display.receive(records: ["undrawn": ToolCallRecord(["record": ["stored": true]])])
            #expect(rig.display.changedRecordKeys(since: revision) == ["undrawn"])
            await rig.controller.checkToolRecords(rig.display)
        }

        if firstPaint {
            var pauses = 0
            rig.collection.layoutIfNeeded()
            rig.display.setOnScreen(true)
            rig.controller.gradualPause = { _ in
                pauses += 1
                await receiveWhileUndrawn()
            }
            await rig.controller.prepareHeightsGradually(for: entries, width: rig.width)
            #expect(pauses == 1)
            rig.controller.gradualPause = { _ in }
        } else {
            await rig.start()
            rig.scroll(to: 0)
            let slot = try #require(ToolRowSamples.descendants(rig.cell(at: 0), ToolSlotView.self).first)
            try #require(slot.look != .filled)
            rig.display.setOnScreen(true)
            // While revealing more words from a stored turn, the screen can
            // remove its row but still receives records for the stored call.
            rig.replaceEntries(following)
            await rig.reveal()
            await receiveWhileUndrawn()
            rig.replaceEntries(entries)
        }
        defer { rig.display.setOnScreen(false) }
        try #require(!rig.controller.needsToolRowPreparation(entries, width: rig.width))
        await rig.reveal()
        let height = try #require(rig.height(at: 0))
        await rig.controller.checkToolRecords(rig.display)
        await rig.pendingDrawing?.value
        rig.scroll(to: 0)
        let slot = try #require(ToolRowSamples.descendants(rig.cell(at: 0), ToolSlotView.self).first)
        #expect(slot.look == .filled)
        #expect(rig.height(at: 0) == height)
    }

    @Test func aTranscriptFinishUpdatesTimingWithoutANewRecord() async throws {
        var target = try toolMessage("finishing", ordinal: 1)
        target.toolCalls[0].finishedAtMs = nil
        let other = try toolMessage("unrelated", ordinal: 2)
        let client = ToolDisplayFake()
        let probe = ToolRowProbe()
        let rig = Rig(entries: [.turn(target), .turn(other)], cache: try recordSlotCache(for: target.toolCalls[0]),
            rows: ToolRowStore(prepare: { await probe.prepare($0, $1, $2, $3) }), client: client)
        await rig.start()
        rig.scroll(to: 0)
        let original = try rig.preparedRow(at: 0)
        let height = try #require(rig.height(at: 0))
        #expect(original.timing.finishedAtMs == nil)
        await rig.controller.checkToolRecords(rig.display)

        let finish: Int64 = 1_000
        target.toolCalls[0].finishedAtMs = finish
        rig.replaceEntries([.turn(target), .turn(other)])
        try #require(!rig.controller.needsToolRowPreparation(rig.entries, width: rig.width))
        rig.draw()
        rig.display.setOnScreen(true)
        defer { rig.display.setOnScreen(false) }
        rig.display.receive(records: ["unrelated": ToolCallRecord(["record": ["stored": true]])])
        await rig.controller.checkToolRecords(rig.display)
        await rig.pendingDrawing?.value
        rig.scroll(to: 0)
        let finished = try rig.preparedRow(at: 0)
        #expect(finished.timing.finishedAtMs == Double(finish))
        #expect(finished.presentationID == original.presentationID)
        #expect(rig.height(at: 0) == height)
    }

    private func recordSlotCache(for call: AgentToolCall) throws -> ToolDisplayCache {
        var cache = try ToolRowSamples.cache()
        try ToolRowSamples.replaceTemplate(&cache, call: call) {
            $0["source"] = ToolRowSamples.recordAndCompletion
        }
        return cache
    }

    @Test(arguments: [false, true])
    func aLateChangeIn300EntriesOnlyUpdatesItsEntry(_ isRefill: Bool) async throws {
        let held = AlfonChatEntry.turn(try toolMessage("visible", ordinal: 299))
        let target = AlfonChatEntry.turn(try toolMessage("target", ordinal: 150))
        let entries = (0..<300).map { index in
            switch index {
            case 150: target
            case 299 where !isRefill: held
            default: AlfonChatEntry.turn(AgentTranscriptMessage(ordinal: Int64(index), role: "assistant",
                messageID: "turn-\(index)", text: "# Message \(index)\n\nA **Markdown** paragraph.",
                blockSummaries: [], files: []))
            }
        }
        var cache = try ToolRowSamples.cache()
        let rig = Rig(entries: entries, cache: isRefill ? cache : ToolDisplayCache())
        await rig.start()
        #expect(rig.measured.count == 300)
        #expect(Set(rig.measured) == Set(entries.map(\.id)))
        if isRefill { rig.scroll(to: 150) }
        let shownIndex = isRefill ? 150 : 299
        let shown = try rig.cell(at: shownIndex)
        let shownHeight = shown.frame.height
        let shownReuseIdentifier = shown.reuseIdentifier
        let before = rig.height(at: 150)
        if !isRefill { #expect(rig.collection.cellForItem(at: IndexPath(item: 150, section: 0)) == nil) }
        rig.clearReports()

        if isRefill { cache.records["target"] = "{\"exitCode\":0}" }
        rig.display.restore(cache)
        let expectedReloads: [Set<String>] = isRefill ? [[]] : [[target.id]]
        let expectedReconfigurations: [Set<String>] = isRefill ? [[target.id]] : [[]]
        try #require(await WatchTestSupport.eventually {
            rig.reloaded == expectedReloads && rig.reconfigured == expectedReconfigurations
        })
        #expect(rig.measured == (isRefill ? [] : [target.id]))
        #expect(rig.height(at: shownIndex) == shownHeight)
        if isRefill {
            #expect(rig.height(at: 150) == before)
        } else {
            #expect(ToolRowSamples.descendants(shown, ToolTemplateRowView.self).isEmpty)
            #expect(rig.height(at: 150) != before)
            rig.scroll(to: 150)
            let preparedCell = try rig.cell(at: 150)
            #expect(ToolRowSamples.descendants(preparedCell, ToolTemplateRowView.self).count == 1)
            #expect(preparedCell.reuseIdentifier != shownReuseIdentifier)
            try rig.expectExactHeight(at: 150)
        }
        rig.draw()
        await WatchTestSupport.settle()
        #expect(rig.reloaded == expectedReloads)
        #expect(rig.reconfigured == expectedReconfigurations)
        #expect(rig.measured == (isRefill ? [] : [target.id]))
    }

    @Test func scrollingToAnEntryWhileItsTemplatePreparesKeepsItsChip() async throws {
        let target = AlfonChatEntry.turn(try toolMessage("mid-flight", ordinal: 20))
        let entries = (0..<40).map { index in
            if index == 20 { return target }
            return AlfonChatEntry.turn(.init(ordinal: Int64(index), role: "assistant", messageID: "plain-\(index)",
                text: "Stored turn \(index)", blockSummaries: [], files: []))
        }
        let gate = PreparationGate()
        let rows = ToolRowStore(prepare: { template, input, width, textSize in
            await gate.pause()
            return await ToolRowPreparer.shared.prepare(template: template, input: input, width: width, textSize: textSize)
        })
        let rig = Rig(entries: entries, cache: ToolDisplayCache(), rows: rows)
        await rig.start()
        let height = rig.height(at: 20)
        #expect(rig.collection.cellForItem(at: IndexPath(item: 20, section: 0)) == nil)
        rig.clearReports()
        rig.display.restore(try ToolRowSamples.cache())
        let paused = await WatchTestSupport.eventually { await gate.isPaused }
        if paused { rig.scroll(to: 20) }
        await gate.release()
        try #require(paused)
        await rig.pendingDrawing?.value
        let cell = try rig.cell(at: 20)
        #expect(ToolRowSamples.descendants(cell, ToolTemplateRowView.self).isEmpty)
        #expect(ToolRowSamples.descendants(cell, ToolChipView.self).count == 1)
        #expect(rig.height(at: 20) == height)
        #expect(rig.measured.isEmpty)
        #expect(rig.reloaded.isEmpty)
        #expect(rig.reconfigured.isEmpty)
    }

    @Test func aNewRevisionKeepsTheDisplayedRowUntilTheWidthChanges() async throws {
        let target = try toolMessage("newer", ordinal: 20)
        let displayed = AlfonChatEntry.turn(try toolMessage("held", ordinal: 39))
        let entries = (0..<40).map { index -> AlfonChatEntry in
            if index == 20 { return .turn(target) }
            if index == 39 { return displayed }
            return .turn(.init(ordinal: Int64(index), role: "assistant", messageID: "revision-\(index)",
                               text: "Stored turn \(index)", blockSummaries: [], files: []))
        }
        var cache = try ToolRowSamples.cache()
        let rig = Rig(entries: entries, cache: cache)
        await rig.start()
        let current = try rig.cell(at: 39)
        let original = try #require(ToolRowSamples.descendants(current, ToolTemplateRowView.self).first)
        let oldModel = original.prepared
        let oldHeight = current.frame.height
        rig.clearReports()

        try ToolRowSamples.replaceTemplate(&cache, call: target.toolCalls[0]) {
            $0["source"] = ToolRowSamples.tallerRow
        }
        let pin = try #require(target.toolCalls[0].schemaPin)
        var view = try #require(cache.views[pin].flatMap { ToolCallJSON.decode($0.json) as? [String: Any] })
        view["templateRevision"] = 2
        cache.views[pin] = ToolDisplayView.decode(view)
        rig.display.restore(cache)
        try #require(await WatchTestSupport.eventually { rig.reconfigured == [[AlfonChatEntry.turn(target).id]] })
        #expect(original.prepared == oldModel)
        #expect(current.frame.height == oldHeight)
        #expect(rig.height(at: 20) != oldHeight)

        await rig.resize(to: 334)
        let resized = try rig.cell(at: 39)
        let replacement = try #require(ToolRowSamples.descendants(resized, ToolTemplateRowView.self).first)
        #expect(replacement.prepared.presentationID != oldModel.presentationID)
        #expect(resized.frame.height == rig.height(at: 20))
        try rig.expectExactHeight(at: 39)
    }

    private func toolMessage(_ key: String, ordinal: Int64) throws -> AgentTranscriptMessage {
        var message = try ToolRowSamples.message()
        message.ordinal = ordinal
        message.messageID = "message-\(key)"
        message.toolCalls[0].callKey = key
        return message
    }

    private actor PreparationGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false
        var isPaused: Bool { continuation != nil }

        func pause() async {
            guard !released else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor private final class Rig {
        let controller: TranscriptCollectionController
        let collection: TranscriptCollectionView
        let display: ToolDisplayStore
        private(set) var entries: [AlfonChatEntry]
        private var revision = 1
        private(set) var width: CGFloat = 402
        var details: ToolContextDetailsStore?
        var measured: [String] = []
        var reconfigured: [Set<String>] = []
        var reloaded: [Set<String>] = []
        var pendingDrawing: Task<Void, Never>?

        init(entries: [AlfonChatEntry], cache: ToolDisplayCache, rows: ToolRowStore = ToolRowStore(),
             client: ToolDisplayFake = ToolDisplayFake()) {
            self.entries = entries
            display = ToolRowSamples.display(cache, client: client)
            display.updateShownCalls(entries.flatMap { entry in
                switch entry {
                case let .turn(message): return message.toolCalls
                default: return []
                }
            })
            let layout = TranscriptExactFlowLayout()
            layout.estimatedItemSize = .zero
            collection = TranscriptCollectionView(frame: CGRect(x: 0, y: 0, width: 402, height: 250), collectionViewLayout: layout)
            controller = TranscriptCollectionController()
            collection.delegate = controller
            controller.install(on: collection)
            collection.prepareHeightsForWidth = { [weak controller] in controller?.prepareHeights(for: $0) }
            controller.installToolDisplay(display, rows: rows) { [weak self] in self?.requestDraw() }
            controller.didMeasureToolTranscriptEntryForTesting = { [weak self] in self?.measured.append($0) }
            controller.didReconfigureTranscriptEntriesForTesting = { [weak self] in self?.reconfigured.append($0) }
            controller.didReloadTranscriptEntriesForTesting = { [weak self] in self?.reloaded.append($0) }
        }

        func start() async {
            await prepareAndDraw()
            collection.positionAtNewest()
            collection.layoutIfNeeded()
        }

        func reveal() async { await prepareAndDraw() }

        private func requestDraw() {
            guard pendingDrawing == nil else { return }
            pendingDrawing = Task { [weak self] in
                await self?.prepareAndDraw()
                self?.pendingDrawing = nil
            }
        }

        private func prepareAndDraw() async {
            if controller.needsToolRowPreparation(entries, width: width, version: version) {
                await controller.prepareToolRows(entries, width: width)
            }
            draw()
        }

        private var version: ChatDrawVersion {
            ChatDrawVersion(number: entries.count * 1_000 + revision)
        }

        func draw() {
            controller.update(entries: entries, version: version,
                              topInset: 0, bottomInset: 0, scrollToNewestRequest: 0, toolDetails: details)
            collection.layoutIfNeeded()
        }

        func replaceEntries(_ entries: [AlfonChatEntry]) {
            self.entries = entries
            revision += 1
        }

        func clearReports() {
            measured.removeAll()
            reconfigured.removeAll()
            reloaded.removeAll()
        }

        func scroll(to index: Int) {
            // As the app's own scroll to a row does, this drops the row the
            // last update kept in place.
            collection.clearPreservedAnchor()
            collection.sticksToBottom = false
            collection.scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredVertically, animated: false)
            collection.layoutIfNeeded()
        }

        func resize(to width: CGFloat) async {
            self.width = width
            collection.frame.size.width = width
            collection.layoutIfNeeded()
            _ = await controller.prepareToolRowsAfterWidthChange(width: width)
            draw()
        }

        func height(at index: Int) -> CGFloat? {
            collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame.height
        }

        func cell(at index: Int) throws -> TranscriptRowCell {
            collection.layoutIfNeeded()
            let cell = try #require(collection.cellForItem(at: IndexPath(item: index, section: 0)) as? TranscriptRowCell)
            cell.layoutIfNeeded()
            return cell
        }

        func preparedRow(at index: Int) throws -> ToolRowPrepared {
            try #require(ToolRowSamples.descendants(cell(at: index), ToolTemplateRowView.self).first).prepared
        }

        func expectExactHeight(at index: Int) throws {
            let cell = try cell(at: index)
            let row = try #require(ToolRowSamples.descendants(cell, TranscriptRowView.self).first)
            let realised = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(ceil(realised) - cell.frame.height) < 0.5)
        }
    }
}

extension TranscriptToolRowsTests {
    @Test(arguments: [false, true])
    func peerTemplateAndReceivedCardHideTogetherWhenNoticesAreOff(_ usesHalfOf: Bool) async throws {
        let paired = try pairedTool("peer_send", key: "peer-row", kind: usesHalfOf ? "peer_message" : nil)
        let wake = try pairedWake(kind: "peer_message")
        let entries = ChatTranscriptFixture.foldedRows(of: [paired.message, wake])
        try #require(entries.count == 3, "\(entries.map(\.id))")
        #expect(ChatTranscriptFixture.calls(in: entries).map(\.callKey) == ["peer-row"])
        // The message that arrived draws as an arrivals box: its caption, then
        // a row for the message.
        guard case .fold(let caption) = entries[1], caption.style == .caption else { Issue.record("\(entries[1].id)"); return }
        #expect(caption.title.hasPrefix("Woken on ") && caption.title.hasSuffix(" \u{b7} 1 item"), "\(caption.title)")
        let rig = Rig(entries: entries, cache: paired.cache)
        await rig.start()
        #expect(ToolRowSamples.descendants(try rig.cell(at: 2), ChatArrivalLineView.self).count == 1)

        var hidden = ChatTranscriptFixture.everything
        hidden.kinds["arrivals"]?.show = false
        hidden.kinds["sent"]?.show = false
        #expect(ChatTranscriptFixture.foldedRows(of: [paired.message, wake], values: hidden).isEmpty)
    }

    /// The entry itself says that its call still runs: what it holds says so
    /// only by leaving out how the call ended.
    @Test func aCallThatStillRunsShowsThatItDoes() throws {
        func trailing(_ state: String?) throws -> ChatFoldLine.Trailing? {
            let sample = ChatListSample.call("bash", message: 1, input: ["command": "make"], state: state)
            let entry = try #require(ChatListEntry(sample.raw))
            guard case .fold(let line)? = ChatTranscriptFixture.foldedRows(of: [entry]).first else { return nil }
            return line.trailing
        }
        #expect(try trailing("running") == .running)
        #expect(try trailing(nil) == nil)
    }

    @Test(arguments: [false, true])
    func anAskKeepsItsCardAndItsAnswerAtLevelsWithAndWithoutWork(_ usesHalfOf: Bool) async throws {
        var paired = try pairedTool("ask", key: "ask-row", kind: usesHalfOf ? "ask_answer" : nil)
        let question = "Continue?"
        var arguments = ToolCallJSON.decode(paired.message.toolCalls[0].argumentsJSON) as? [String: Any] ?? [:]
        arguments["action"] = "create"
        arguments["question"] = question
        paired.message.toolCalls[0].argumentsJSON = try #require(ToolCallJSON.encode(arguments))
        let wake = try pairedWake(kind: "ask_answer")
        var withoutNotices = ChatTranscriptFixture.everything
        withoutNotices.kinds["arrivals"]?.show = false
        for values in [withoutNotices, ChatTranscriptFixture.level("conversation")] {
            let entries = ChatTranscriptFixture.foldedRows(of: [paired.message, wake], values: values)
            #expect(entries.count == 2)
            let toolIndex = try #require(entries.firstIndex { entry in
                switch entry {
                case .ask(_, let call, let ask):
                    return call.callKey == "ask-row" && ask.text == question
                default: return false
                }
            })
            let wakeIndex = toolIndex == 0 ? 1 : 0
            let rig = Rig(entries: entries, cache: paired.cache)
            await rig.start()
            let toolCell = try rig.cell(at: toolIndex)
            #expect(ToolRowSamples.descendants(toolCell, ToolChipView.self).isEmpty)
            #expect(ToolRowSamples.descendants(try rig.cell(at: wakeIndex), WakeAskAnswerCard.self).count == 1)
            #expect(ToolRowSamples.descendants(toolCell, TranscriptAskCard.self).count == 1)
            #expect(ToolRowSamples.descendants(toolCell, ToolTemplateRowView.self).isEmpty)
            try rig.expectExactHeight(at: toolIndex)
        }
    }

    private func pairedTool(
        _ name: String, key: String, kind: String?
    ) throws -> (message: AgentTranscriptMessage, cache: ToolDisplayCache, halves: [String: ToolViewHalf]) {
        var message = try toolMessage(key, ordinal: 1)
        message.blockSummaries = [name]
        message.toolCalls[0].name = name
        var cache = try ToolRowSamples.cache()
        let pin = try #require(message.toolCalls[0].schemaPin)
        var object = try #require(ToolCallJSON.decode(cache.views[pin]?.json ?? "") as? [String: Any])
        if let kind { object["halfOf"] = ["kind": kind] }
        cache.views[pin] = ToolDisplayView.decode(object)
        var halves: [String: ToolViewHalf] = [:]
        if let half = cache.views[pin]?.halfOf { halves[pin] = half }
        return (message, cache, halves)
    }

    private func pairedWake(kind: String) throws -> AgentTranscriptMessage {
        let refs = kind == "peer_message"
            ? #"{"id":"pm_test"}"#
            : #"{"ask":"ask_test","question":"Continue?","answer":{"option":"Yes"},"by":"person"}"#
        let participants = kind == "peer_message"
            ? #" ,"from":{"agent_id":"agent_other"},"to":{"agent_id":"agent_this"}"#
            : ""
        let item = try JSONDecoder().decode(SessionWakeRecord.Item.self, from: Data("""
            {"kind":"\(kind)","refs":\(refs)\(participants),"at":1000,"excerpt":"Received"}
            """.utf8))
        return AgentTranscriptMessage(ordinal: 2, role: "user", messageID: "wake-\(kind)",
            notice: .init(sender: "prefrontal-core", deliveredAs: "idle_start"),
            wakeResolution: .init(record: .init(items: [item], omittedItems: nil)),
            text: "An older-style notice.", blockSummaries: [])
    }
}
