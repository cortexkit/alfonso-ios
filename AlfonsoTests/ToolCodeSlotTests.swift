import Testing
import UIKit
@testable import Alfonso

@Suite @MainActor
struct ToolCodeSlotTests {
    @Test(arguments: [1, 2, 3])
    func oneToThreePaddedMonoLinesKeepTheirSizeInEveryState(_ count: Int) async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine)
        let children = (1...count).map { #"<ToolText font="mono" size="small" maxLines={1} text="line \#($0)" />"# }
        let source = ([#"<ToolHeader icon="terminal" title="Command" />"#,
                       #"<Slot width="fill" box="code" lines={\#(count)} needs={view.record}>"#] + children + ["</Slot>"])
            .joined(separator: "\n")
        let template = ToolRowTemplate(digest: "test", source: Data(source.utf8), dialect: "1.0")
        let lineHeight = RichTextStyleTable.lineHeight(for: .monoFootnote)
        let expected = CGSize(width: 200, height: 20 + CGFloat(count) * lineHeight)
        let interior = CGRect(x: 10, y: 10, width: 180, height: CGFloat(count) * lineHeight)

        for waiting in [true, false] {
            let measured = try #require(await preparer.prepare(template: template,
                input: .init(input: "{}", inputTruncatedFields: [], view: waiting ? "{}" : #"{"record":{"present":true}}"#,
                             nowMs: 0, zone: "UTC"), width: 200, textSize: RichTextStyleTable.contentSizeCategory))
            try #require(measured.nodes.map { $0.node["c"]?.string } == ["ToolHeader", "Slot"])
            #expect(measured.nodes[1].frame.height == expected.height)
            #expect(measured.nodes[1].frame.maxY == measured.height)
            var context = ToolComponentContext()
            context.timing = ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000)
            context.nowMs = { 1_001 }
            context.reduceMotion = { true }
            let row = render(measured, width: 200, context: context)
            let slot = try #require(ToolRowSamples.descendants(row, ToolSlotView.self).first)
            slot.layoutIfNeeded()
            #expect(slot.bounds.size == expected)
            #expect(slot.look == (waiting ? .loading : .filled))
            let loading = try #require(slot.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
            #expect(loading.frame == interior)
            #expect(loading.isHidden == !waiting)
            let path = try #require((loading.mask as? CAShapeLayer)?.path)
            var bars = 0
            path.applyWithBlock { if $0.pointee.type == .moveToPoint { bars += 1 } }
            #expect(bars == count)
            let labels = ToolRowSamples.descendants(slot, RichTextView.self)
            #expect(labels.count == (waiting ? 0 : count))
            for (index, label) in labels.enumerated() {
                #expect(label.spec.style == .monoFootnote)
                #expect(label.measurement.lineCount == 1)
                #expect(label.convert(label.bounds, to: slot) == CGRect(x: 10, y: 10 + CGFloat(index) * lineHeight,
                                                                         width: 180, height: lineHeight))
            }
            if !waiting {
                let content = try #require(slot.subviews.first)
                #expect(content.frame == interior)
                #expect(content.clipsToBounds)
                context.timing.fillFailed = true
                slot.update(waiting: false, context: context, content: content)
                #expect(slot.look == .notKept)
                #expect(content.isHidden)
                #expect(loading.isHidden)
                #expect(slot.bounds.size == expected)
            }

            #expect(slot.layer.cornerRadius == 6)
            let reply = AgentCodeBlockScrollView(code: "line", pointSize: 15, lineSpacing: 0)
            let background = try #require(slot.backgroundColor)
            let replyBackground = try #require(reply.backgroundColor)
            let light = UITraitCollection(userInterfaceStyle: .light)
            let dark = UITraitCollection(userInterfaceStyle: .dark)
            #expect(background.resolvedColor(with: light) == replyBackground.resolvedColor(with: light))
            #expect(background.resolvedColor(with: dark) == replyBackground.resolvedColor(with: dark))
            #expect(background.resolvedColor(with: light) != background.resolvedColor(with: dark))
        }
    }

    @Test(arguments: ["edit-row-header", "bash-row-preview", "bash-row", "bash-row-narrow"])
    func evaluatedRowsKeepTheCatalogHeightsAndTrailingWidths(_ name: String) async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.setMetricsProvider { OccipitalFixedMetrics() }
        let preparer = ToolRowPreparer(engine: engine)
        var heights: [CGFloat] = []
        for state in ["waiting", "filled"] {
            let input = try EngineFixtures.vector("template-\(name)-\(state).json").toolTemplate()
            let vector = try EngineFixtures.vector("measure-tree-\(name)-\(state).json")
            guard case .text(let response) = vector.response else { throw EngineFixtures.Failure.invalidVector(name) }
            let recorded = try #require(response.flatMap(RichJSON.parse))
            let height = try #require(recorded["height"]?["known"]?.string.flatMap(Double.init))
            let width = try #require(recorded["key"]?["width"]?.string.flatMap(Double.init))
            let boxes = try #require(recorded["boxes"]?.array)
            let measured = try #require(await preparer.prepare(template: .init(digest: "vector", source: input.source,
                                                                               dialect: input.executionDialect),
                input: .init(input: input.input, inputTruncatedFields: input.truncatedFields, view: input.view,
                             nowMs: input.nowMs, zone: input.zone), width: width, textSize: "normal"))
            let row = render(measured, width: width)
            #expect(measured.height == CGFloat(height))
            #expect(row.intrinsicContentSize.height == CGFloat(height))
            #expect(row.subviews.last?.frame.maxY == CGFloat(height))
            let slots = ToolRowSamples.descendants(row, ToolSlotView.self)
            let paths = name == "bash-row-preview" ? ["/0/0", "/1"] : ["/0/0"]
            try #require(slots.count == paths.count)
            for (slot, path) in zip(slots, paths) {
                let expected = try #require(boxes.first { $0["path"]?.string == path })
                #expect(Double(slot.bounds.width) == expected["width"]?.string.flatMap(Double.init))
                #expect(Double(slot.bounds.height) == expected["height"]?.string.flatMap(Double.init))
            }
            if name == "bash-row-preview", state == "filled" {
                let code = try #require(slots.last)
                let lines = ToolRowSamples.descendants(code, RichTextView.self).map(\.spec)
                #expect(lines.map(\.style) == [.monoFootnote, .monoFootnote])
                #expect(lines.map(\.tone) == [RichTone.neutral.ink, RichTone.danger.ink])
            }
            heights.append(measured.height)
        }
        #expect(heights.first == heights.last)
    }

    private func render(_ measured: ToolRowMeasurement, width: CGFloat,
                        context: ToolComponentContext = .init()) -> ToolTemplateRowView {
        let row = ToolTemplateRowView(prepared: .init(measurement: measured, timing: context.timing),
                                      context: context, action: {})
        row.frame = CGRect(x: 0, y: 0, width: width, height: measured.height)
        row.layoutIfNeeded()
        return row
    }
}


extension ToolCodeSlotTests {
    @Test func pinnedCompletionTailDrawsThreeLinesInTheirDeclaredTones() async throws {
        let page = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(
            try tailReply("01-page", .sessionTranscriptPage)))
        let call = try #require(page.messages.flatMap(\.toolCalls).first)
        let pin = try #require(call.schemaPin)
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(try tailReply("02-views", .displayViews), requested: [pin])
        let view = try #require(cache.views[pin])
        let document = try #require(ToolCallJSON.decode(view.json) as? [String: Any])
        let schema = try #require(document["recordSchema"] as? [String: Any])
        #expect(schema["completion_fields"] as? [String: String] == ["tail": "text_lines"])

        let records = ToolCallRecordsReply.decode(try ToolDisplayWire.object(
            try tailReply("03-records", .recordedObjects)))
        #expect(records.calls["ck_test"]?.record == nil)
        cache.mergeRecords(records, requested: ["ck_test"])
        let input = try #require(ToolCallTemplateInput.row(for: call, records: cache.recordsReply,
                                                           nowMs: ToolRowSamples.now, zone: "UTC"))
        let source = """
            <ToolHeader icon="terminal" title="Tests" />
            <Slot width="fill" lines={3} box="code" needs={view.completion}>
            {Each(view.completion.tail, "line", <ToolText font="mono" size="small" maxLines={1} tone={line.tone ?? "neutral"} text={line.text} />)}
            </Slot>

            """
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let measured = try #require(await ToolRowPreparer(engine: engine).prepare(
            template: .init(digest: "tail-test", source: Data(source.utf8), dialect: "1.0"),
            input: input, width: 320, textSize: RichTextStyleTable.contentSizeCategory))
        let row = ToolTemplateRowView(prepared: .init(measurement: measured, timing: .init()),
                                      context: .init(), action: {})
        row.frame = CGRect(x: 0, y: 0, width: 320, height: measured.height)
        row.layoutIfNeeded()
        let slot = try #require(ToolRowSamples.descendants(row, ToolSlotView.self).first)
        #expect(slot.look == .filled)
        let lines = ToolRowSamples.descendants(slot, RichTextView.self).map(\.spec)
        #expect(lines.map(\.text) == [
            "running 12 tests",
            "test result: ok. 12 passed; 0 failed",
            "warning: 1 test took over 60 s",
        ])
        #expect(lines.map(\.tone) == [RichTone.neutral.ink, RichTone.muted.ink, RichTone.danger.ink])
        #expect(lines.map(\.style) == [.monoFootnote, .monoFootnote, .monoFootnote])
        #expect(lines.allSatisfy { $0.maxLines == 1 })
        #expect(slot.bounds.height == 20 + 3 * RichTextStyleTable.lineHeight(for: .monoFootnote))
        #expect(slot.convert(slot.bounds, to: row).maxY == measured.height)
    }

    private func tailReply(_ name: String, _ operation: FedOperation) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-tool-tail-v7")
        let body = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        return try FedManagementClient.decodeReply(body: body, method: operation.rawValue)
    }
}
