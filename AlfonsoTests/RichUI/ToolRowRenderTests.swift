import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite @MainActor
struct ToolRowRenderTests {
    @Test func sampleBashRowsRenderLoadingFilledAndNotKeptInLightAndDark() async throws {
        let client = ToolDisplayFake()
        await client.enqueueBody(String(decoding: try ToolRowSamples.data("02-views"), as: UTF8.self), for: .displayViews)
        await client.enqueueBody(String(decoding: try ToolRowSamples.data("04-template"), as: UTF8.self), for: .displayTemplate)
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        let call = message.toolCalls[0]
        let display = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        display.updateShownCalls(message.toolCalls); display.setOnScreen(true)
        defer { display.setOnScreen(false) }
        await display.refresh()
        display.receive(records: ToolCallRecordsReply.decode(
            try ToolDisplayWire.object(ToolDisplaySamples.reply("13-records-after-completion", .recordedObjects))).calls)
        let filledCache = display.cache
        var loadingCache = filledCache
        loadingCache.records.removeAll(); loadingCache.completions.removeAll()
        display.restore(loadingCache)
        let rows = ToolRowStore(); rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let loading = try #require(rows.rows(for: entry, width: 320)[0])
        display.restore(filledCache)
        #expect(await rows.fillChangedRecords(display: display))
        let filled = try #require(rows.rows(for: entry, width: 320)[0])
        #expect(!filled.timing.fillFailed)
        #expect(loading.measurement.height == filled.measurement.height)
        let finished = Double(try #require(call.finishedAtMs))
        for style: UIUserInterfaceStyle in [.light, .dark] {
            var images: [Data] = []
            for (name, prepared, time, look) in [
                ("loading", loading, finished + 1, ToolSlotTiming.Look.loading),
                ("filled", filled, finished + 1, ToolSlotTiming.Look.filled),
                ("not-kept", loading, finished + 5_000, ToolSlotTiming.Look.notKept),
            ] {
                var context = ToolComponentContext()
                context.timing = prepared.timing; context.nowMs = { time }; context.reduceMotion = { true }
                let row = ToolTemplateRowView(prepared: prepared, context: context, action: {})
                row.overrideUserInterfaceStyle = style
                row.frame = CGRect(x: 0, y: 0, width: 320, height: prepared.measurement.height)
                row.layoutIfNeeded()
                #expect(row.frame.height == loading.measurement.height)
                let slot = try #require(ToolRowSamples.descendants(row, ToolSlotView.self).first)
                #expect(slot.bounds.width > 0)
                #expect(slot.look == look, "\(style) \(name)")
                let frame = slot.convert(slot.bounds, to: row)
                #expect(row.bounds.intersection(frame).width >= slot.bounds.width - 0.5, "The sample Slot must be visible: \(frame)")
                let image = UIGraphicsImageRenderer(size: row.bounds.size).image { renderer in
                    AgentPagePalette.UIColors.paper.setFill(); renderer.fill(row.bounds)
                    row.layer.render(in: renderer.cgContext)
                }
                let bytes = try #require(image.pngData())
                #expect(bytes.count > 100)
                images.append(bytes)
            }
            #expect(Set(images).count == 3)
        }
        #expect(await client.count(.displayViews) == 1)
        #expect(await client.count(.displayTemplate) == 2) // Row and uncached page.
    }

    @Test func sampleBashWarmCacheEvaluationAndMeasuringTimings() async throws {
        let message = try ToolRowSamples.message(), call = message.toolCalls[0]
        let cache = try ToolRowSamples.cache(), view = try #require(cache.views[call.schemaPin!])
        let digest = try #require(view.row)
        let template = try #require(ToolRowTemplate.admit(json: cache.templates[digest]!, digest: digest,
            version: PushAppDelegate.richUIVersion))
        let input = try #require(ToolCallTemplateInput.row(for: call, nowMs: ToolRowSamples.now, zone: "UTC"))
        let preparer = ToolRowPreparer()
        _ = await preparer.prepare(template: template, input: input, width: 320, textSize: "large")
        var evaluation: [Double] = [], measuring: [Double] = []
        for _ in 0..<100 {
            let result = try #require(await preparer.prepare(template: template, input: input, width: 320, textSize: "large"))
            evaluation.append(result.evaluationMs); measuring.append(result.measuringMs)
        }
        evaluation.sort(); measuring.sort()
        print("TOOL_ROW_TIMINGS tool=bash samples=01-page-with-call-keys.json,02-views.json,04-template.json simulator=\(UIDevice.current.name) iOS=\(UIDevice.current.systemVersion) iterations=100 evaluation_median_ms=\(evaluation[49]) evaluation_p95_ms=\(evaluation[94]) measuring_median_ms=\(measuring[49]) measuring_p95_ms=\(measuring[94])")
        #expect(evaluation.count == 100 && measuring.count == 100)
    }
}

extension ToolRowRenderTests {
    @Test(arguments: [
        #"<Badge tone="success" text="Done" />"#,
        #"<Styled tone="danger">Failed</Styled>"#,
        "<Card appearance=\"card\">\n<TextContent text=\"Nested\" />\n</Card>",
        #"<TextContent text="Small text" size="small" maxLines={2} />"#,
        #"<TextContent text="Large text" size="large" />"#,
        #"<InlineCode code="git status" />"#,
        #"<Stat label="Files" value={12} caption="Updated" tone="success" />"#,
        #"<Stat label="Size" value="12 KB" />"#,
        #"<Progress value={42} label="Writing" tone="success" />"#,
        #"<Progress />"#,
        #"<Divider />"#,
        "<Slot width=\"short\" lines={2}>\n<TextContent text=\"Inner Slot\" />\n</Slot>",
        #"<Agent id="unknown-agent" />"#,
        #"<Model id="unknown-model" />"#,
    ])
    func everyRowComponentDrawsBeforeAndAfterARecordFill(_ component: String) async throws {
        _ = try await assertRowFills("""
            <Slot width="fill" lines={3}>
            <Card appearance="clear" direction="column" gap="xs">
            \(component)
            <Slot width="fill" lines={3} needs={view.record}>
            \(component)
            </Slot>
            </Card>
            </Slot>

            """)
    }

    @Test(arguments: [
        "Words <Styled tone=\"success\">+12</Styled> and <Styled tone=\"danger\">−3</Styled>.",
        "Words <Badge tone=\"success\" text=\"Done\" /> and <InlineCode code=\"pwd\" />.",
        "Words **bold**, *italic*, `code` and <Styled tone=\"danger\">**red** `code`</Styled>.",
        "<Badge text=\"One\" /> <Badge text=\"Two\" /> <Badge text=\"Three\" /> <Styled tone=\"success\">done</Styled>.",
        "Words <Agent id=\"unknown-agent\" /> <Model id=\"unknown-model\" />.",
    ])
    func mixedProseDrawsInPreviewsCardsAndNestedSlots(_ prose: String) async throws {
        for source in [
            prose + "\n\n<Slot width=\"short\" needs={view.record}>\n<Badge text=\"Done\" />\n</Slot>\n\n",
            "<Card appearance=\"card\" direction=\"column\">\n\(prose)\n<Slot width=\"short\" needs={view.record}>\n<Badge text=\"Done\" />\n</Slot>\n</Card>\n\n",
            "<Card appearance=\"clear\" direction=\"row\">\n\(prose)\n<Slot width=\"short\" needs={view.record}>\n<Badge text=\"Done\" />\n</Slot>\n</Card>\n\n",
            "<Slot width=\"fill\" lines={1} needs={view.record}>\n\(prose)\n</Slot>\n\n",
            "<Slot width=\"fill\" lines={3} needs={view.record}>\n<Card appearance=\"clear\">\n\(prose)\n</Card>\n</Slot>\n\n",
        ] {
            let filled = try await assertRowFills("<Slot width=\"fill\" lines={3}>\n\(source)\n</Slot>")
            #expect(allNodes(filled.measurement.nodes).contains { $0.prose != nil })
        }
    }

    @Test func oneLineSlotUsesReplyTextKitTonesAttachmentsAndTailEllipsis() async throws {
        let filled = try await assertRowFills("""
            <Slot width="short" lines={1} needs={view.record}>
            · <Styled tone="success">+12</Styled> <Styled tone="danger">−3</Styled> <Badge text="Done" /> <InlineCode code="pwd" /> \(String(repeating: "long text ", count: 40))
            </Slot>

            """)
        let node = try #require(allNodes(filled.measurement.nodes).first { $0.prose != nil })
        let prose = try #require(node.prose)
        let view = ToolRowProseView(prose: prose, box: node.box.size)
        view.layoutIfNeeded()
        let text = try #require(ToolRowSamples.descendants(view, SelectableMarkdownTextView.self).first)
        #expect(text.textContainer.maximumNumberOfLines == 1)
        #expect(text.textContainer.lineBreakMode == .byTruncatingTail)
        #expect(text.attributedText.string.contains("+12 −3"))
        #expect(!text.attributedText.string.contains(RichReplyMarkdown.sentinel(0)))
        let range = (text.attributedText.string as NSString).range(of: "+12")
        let color = try #require(text.attributedText.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor)
        #expect(color.resolvedColor(with: .init(userInterfaceStyle: .light)) == RichTone.success.ink.resolvedColor(with: .init(userInterfaceStyle: .light)))
        text.layoutManager.ensureLayout(for: text.textContainer)
        let truncated = text.layoutManager.truncatedGlyphRange(inLineFragmentForGlyphAt: 0)
        #expect(truncated.location != NSNotFound, "The last visible line must contain an ellipsis, not a clipped wrap")
        #expect(node.box.size.height <= filled.measurement.height)
    }

    @Test func statProgressAndDividerUseCatalogPropsInsideLibraryBoxes() async throws {
        let filled = try await assertRowFills("""
            <Slot width="fill" lines={3} needs={view.record}>
            <Stat label="Files" value={12.5} caption="Updated" tone="success" />
            <Progress value={150} label="Writing" tone="danger" />
            <Divider />
            </Slot>

            """)
        let nodes = allNodes(filled.measurement.nodes)
        let stat = ToolRowLeafView(measured: try #require(nodes.first { $0.node["c"]?.string == "Stat" }))
        let texts = ToolRowSamples.descendants(stat, RichTextView.self)
        #expect(texts.map(\.spec.text) == ["Files", "12.5", "Updated"])
        #expect(texts.map(\.spec.style) == [.footnote, .title2, .caption1])
        #expect(texts.allSatisfy { $0.spec.maxLines == 1 })
        #expect(texts.last?.frame.maxY == stat.bounds.height)
        let progress = ToolRowLeafView(measured: try #require(nodes.first { $0.node["c"]?.string == "Progress" }))
        #expect(progress.progressFraction == 1)
        #expect(progress.subviews.last?.frame.maxY == progress.bounds.height)
        let divider = ToolRowLeafView(measured: try #require(nodes.first { $0.node["c"]?.string == "Divider" }))
        #expect(divider.subviews.first?.frame.height == 1)
        #expect(divider.subviews.first?.frame.midY == divider.bounds.midY)
    }

    private func allNodes(_ nodes: [ToolRowNode]) -> [ToolRowNode] {
        nodes.flatMap { [$0] + allNodes($0.children) }
    }

    @Test func mixedProseSlotFillsWithoutChangingItsDrawnHeight() async throws {
        _ = try await assertRowFills("""
            <Slot width="fill" lines={1}>
            <Card appearance="clear" direction="row" gap="xs">
            <Slot width="long" lines={1} needs={view.record}>
            · <Styled tone="success">+12</Styled> <Styled tone="danger">−3</Styled>
            </Slot>
            </Card>
            </Slot>

            """)
    }

    private func assertRowFills(_ preview: String) async throws -> ToolRowPrepared {
        let source = "<ToolHeader icon=\"terminal\" title=\"Command\" />\n\n" + preview
        let message = try ToolRowSamples.message(), entry = AlfonChatEntry.turn(message)
        var cache = try ToolRowSamples.cache()
        try ToolRowSamples.replaceTemplate(&cache, call: message.toolCalls[0]) { $0["source"] = source }
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine)
        let display = ToolRowSamples.display(cache)
        let rows = ToolRowStore(prepare: { await preparer.prepare(template: $0, input: $1, width: $2, textSize: $3) })
        rows.beginDraw(0)
        await rows.prepare([entry], width: 320, display: display)
        let waiting = try #require(rows.rows(for: entry, width: 320)[0], "\(source)")
        try #require(waiting.measurement.nodes.map { $0.node["c"]?.string } == ["ToolHeader", "Slot"])
        #expect(allNodes(waiting.measurement.nodes).contains { $0.node["p"]?["waiting"] == .bool(true) })
        cache.records[message.toolCalls[0].callKey!] = "{\"exitCode\":0}"
        display.restore(cache)
        #expect(await rows.fillChangedRecords(display: display))
        let filled = try #require(rows.rows(for: entry, width: 320)[0])
        try #require(!filled.timing.fillFailed, "The production preparer must place the filled Slot content")
        #expect(!allNodes(filled.measurement.nodes).contains { $0.node["p"]?["waiting"] == .bool(true) })
        #expect(filled.measurement.height == waiting.measurement.height)
        for prepared in [waiting, filled] {
            let row = ToolTemplateRowView(prepared: prepared, context: ToolComponentContext(), action: {})
            row.frame = CGRect(x: 0, y: 0, width: 320, height: prepared.measurement.height)
            row.layoutIfNeeded()
            let drawn = row.systemLayoutSizeFitting(CGSize(width: 320, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(drawn == prepared.measurement.height)
            let image = UIGraphicsImageRenderer(size: row.bounds.size).image { row.layer.render(in: $0.cgContext) }
            #expect(image.size.height == prepared.measurement.height)
        }
        return filled
    }
}
