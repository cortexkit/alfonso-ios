import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Tool headers and text")
@MainActor
struct ToolHeaderTextTests {
    private let width: CGFloat = 200

    @Test(arguments: ["checklist", "worker", "reader", "stamp", "memory"])
    func newSignsReachTheDrawnHeader(_ name: String) async throws {
        let icon = try #require(ToolIcon(rawValue: name))
        try #require(UIImage(systemName: icon.symbol) != nil)
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let source = #"<ToolHeader icon="\#(name)" title="Check the request" />"#
        let measured = try #require(await ToolRowPreparer(engine: engine).prepare(
            template: .init(digest: name, source: Data(source.utf8), dialect: "1.0"),
            input: .init(input: "{}", inputTruncatedFields: [], view: "{}", nowMs: 0, zone: "UTC"),
            width: width, textSize: RichTextStyleTable.contentSizeCategory))
        let row = render(measured, width: width)
        let header = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first)
        let sign = try #require(header.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(sign.image != nil && !sign.isHidden && sign.bounds.width > 0)
        #expect(header.frame.height == measured.height)
        #expect(row.accessibilityLabel == "Check the request")
    }

    @Test func failedVectorRecolorsTheAlreadyDrawnHeaderWithoutChangingGeometry() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine)
        let waiting = try await catalogRow("bash-row-one-line-waiting", engine: engine, preparer: preparer)
        let filled = try await catalogRow("bash-row-one-line-filled", engine: engine, preparer: preparer)
        let row = render(waiting, width: width)
        let header = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first)
        let image = try #require(header.subviews.compactMap { $0 as? UIImageView }.first)
        let title = try #require(header.subviews.compactMap { $0 as? RichTextView }.first)
        let frames = header.subviews.map(\.frame)
        #expect(image.tintColor == AgentPagePalette.UIColors.inkSoft)
        #expect(row.accessibilityLabel == "Run the moved-send tests")

        let updated = try #require(waiting.fillingSlots(from: filled))
        row.updateSlots(.init(measurement: updated, timing: .init()), context: .init())
        #expect(image.tintColor == RichTone.danger.ink)
        #expect(row.accessibilityLabel == "Run the moved-send tests failed")
        #expect(title.accessibilityLabel == row.accessibilityLabel)
        #expect(header.subviews.map(\.frame) == frames)
        #expect(header.frame.height == filled.height)
        #expect(row.intrinsicContentSize.height == filled.height)
    }

    @Test func naturalVectorDrawsTheLabelAtItsOwnWidthAndKeepsTheLibraryHeight() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let measurement = try await catalogRow("edit-row-natural-filled", engine: engine,
            preparer: ToolRowPreparer(engine: engine))
        let row = render(measurement, width: width)
        let header = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first)
        let texts = ToolRowSamples.descendants(row, RichTextView.self).filter { !$0.isDescendant(of: header) }
        try #require(texts.count == 2)
        let label = texts[0], path = texts[1]
        #expect(label.spec.text == "edit")
        #expect(label.spec.maxLines == 1)
        #expect(label.measurement.lineCount == 1)
        #expect(label.frame.width == ceil(RichTextMeasurer(typography: .tool).tw("edit", style: .body)))
        #expect(path.frame.width == width - label.frame.width - RichLayout.gapS)
        #expect(path.convert(path.bounds, to: row).maxY == measurement.height)
        #expect(row.intrinsicContentSize.height == measurement.height)
    }

    private func catalogRow(_ name: String, engine: OccipitalEngine, preparer: ToolRowPreparer) async throws -> ToolRowMeasurement {
        let request = try EngineFixtures.vector("template-\(name).json").toolTemplate()
        let evaluated = await engine.prepare(.toolTemplate(request))
        let tree = try #require(ToolRowPreparer.usableTree(evaluated))
        let layout = "{\"width\":\"\(Int(width))\",\"content_size_category\":\"\(RichTextStyleTable.contentSizeCategory)\",\"network\":\"unknown\",\"placement\":\"row\"}"
        let result = await engine.prepare(.measureTree(tree: ToolRowPreparer.json(tree), layout: layout))
        let response = try #require(result.calls.first?.response)
        let libraryBox = try #require(RichComponentMeasure.box(from: response))
        let total = try #require(RichJSON.parse(response)?["height"]?["known"]?.string.flatMap(Double.init))
        let measured = try #require(await preparer.prepare(
            template: .init(digest: "vector", source: request.source, dialect: request.executionDialect),
            input: .init(input: request.input, inputTruncatedFields: request.truncatedFields,
                         view: request.view, nowMs: 0, zone: "UTC"),
            width: width, textSize: RichTextStyleTable.contentSizeCategory))
        #expect(measured.nodes.first?.frame.height == libraryBox.size.height)
        #expect(measured.height == CGFloat(total))
        return measured
    }

    @Test(arguments: ["edit-row-header", "bash-row-preview"])
    func vectorHeaderKeepsTheTrailingSlotAndDrawsOneLine(_ name: String) async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        var headerFrames: [CGRect] = []
        for state in ["waiting", "filled"] {
            let vector = try EngineFixtures.vector("template-\(name)-\(state).json")
            let request = try vector.toolTemplate()
            let measurement = try #require(await ToolRowPreparer(engine: engine).prepare(
                template: .init(digest: "vector", source: request.source, dialect: request.executionDialect),
                input: .init(input: request.input, inputTruncatedFields: request.truncatedFields,
                             view: request.view, nowMs: 0, zone: "UTC"),
                width: width, textSize: RichTextStyleTable.contentSizeCategory))
            let row = render(measurement, width: width)
            let header = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first)
            let slot = try #require(ToolRowSamples.descendants(header, ToolSlotView.self).first)
            let texts = header.subviews.compactMap { $0 as? RichTextView }
            let title = try #require(texts.first)
            let subtitle = try #require(texts.last)
            let icon = try #require(header.subviews.compactMap { $0 as? UIImageView }.first)
            let isPath = name == "edit-row-header"

            // The vectors use fixed fake text metrics (one point per digit).
            // Replay the same digit count using the phone's body font.
            let zeros = String(repeating: "0", count: isPath ? 12 : 8) as NSString
            let expectedSlotWidth = ceil(zeros.size(withAttributes: [.font: UIFont.systemFont(ofSize: 16)]).width)
            #expect(abs(slot.frame.width - expectedSlotWidth) <= 1)
            #expect(slot.frame.maxX == width)
            #expect(slot.frame.midY == header.bounds.midY)
            #expect(header.bounds.height == RichTextStyleTable.lineHeight(for: .headline, typography: .tool))
            #expect(title.frame.minX == icon.frame.maxX + 4)
            if isPath {
                #expect(abs(subtitle.frame.minX - title.frame.maxX - RichLayout.gapS) < 0.001)
                #expect(subtitle.frame.maxX <= slot.frame.minX)
            }
            let remaining = width - slot.frame.width - icon.frame.width - 4
            #expect(abs(subtitle.frame.width - (isPath ? 0.4 * remaining : 0)) < 0.001)
            #expect(title.measurement.lineCount == 1)
            if isPath {
                #expect(title.spec.text.hasPrefix("S"))
                #expect(title.spec.text.contains("…"))
                #expect(title.spec.text.hasSuffix("t"))
                #expect(!title.measurement.isTruncated, "The path already fits with its middle ellipsis")
                #expect(subtitle.measurement.lineCount == 1)
                #expect(subtitle.spec.lineBreakMode == .byTruncatingTail)
                #expect(subtitle.measurement.isTruncated)
            } else {
                #expect(title.spec.lineBreakMode == .byTruncatingTail)
                #expect(title.spec.text == "Run the moved-send tests")
                #expect(title.measurement.isTruncated)
            }
            headerFrames.append(header.frame)
            if state == "filled", !isPath {
                let exit = try #require(ToolRowSamples.descendants(slot, RichTextView.self).first)
                #expect(exit.spec.text == "Exit 65")
                #expect(exit.spec.tone == RichTone.danger.ink)
                let preview = try #require(ToolRowSamples.descendants(row, ToolSlotView.self).last)
                #expect(preview !== slot)
                let lines = ToolRowSamples.descendants(preview, RichTextView.self)
                #expect(lines.map(\.spec.text) == ["✘ Suite SendMovedTests failed", "** TEST FAILED **"])
                #expect(lines.map(\.spec.maxLines) == [1, 1])
            }
        }
        #expect(headerFrames.first == headerFrames.last)
    }

    @Test func editHeaderBadgeDrawsAtTheRowTrailingEdge() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let preparer = ToolRowPreparer(engine: engine)
        let width: CGFloat = 402

        func measure(_ state: String) async throws -> ToolRowMeasurement {
            let request = try EngineFixtures.vector("template-edit-row-header-\(state).json").toolTemplate()
            return try #require(await preparer.prepare(
                template: .init(digest: "vector", source: request.source, dialect: request.executionDialect),
                input: .init(input: request.input, inputTruncatedFields: request.truncatedFields,
                             view: request.view, nowMs: 0, zone: "UTC"),
                width: width, textSize: RichTextStyleTable.contentSizeCategory))
        }

        let waiting = try await measure("waiting")
        let filled = try await measure("filled")
        let updated = try #require(waiting.fillingSlots(from: filled))
        let waitingRow = render(waiting, width: width)
        waitingRow.updateSlots(.init(measurement: updated, timing: .init()), context: .init())
        for row in [render(filled, width: width), waitingRow] {
            let slot = try #require(ToolRowSamples.descendants(row, ToolSlotView.self).first)
            let badge = try #require(ToolRowSamples.descendants(slot, RichChipView.self).first)
            #expect(slot.look == .filled)
            #expect(badge.bounds.width < slot.bounds.width)
            #expect(abs(badge.convert(badge.bounds, to: row).maxX - row.bounds.maxX) < 0.001)
        }
    }

    @Test func shortHeaderTitleDrawsBesideTheSubtitleWithSpaceBeforeStatus() async throws {
        let measured = try await prepare("""
            <ToolHeader icon="edit" title="SendProblem.swift" subtitle="Alfonso/Chat" truncate="middle">
            <Slot width="short">
            <Badge tone="success" text="Done" />
            </Slot>
            </ToolHeader>
            """, width: 402)
        let row = render(measured, width: 402)
        let header = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first)
        let title = try #require(ToolRowSamples.descendants(header, RichTextView.self).first)
        let subtitle = try #require(ToolRowSamples.descendants(header, RichTextView.self).first { $0.spec.text == "Alfonso/Chat" })
        let slot = try #require(ToolRowSamples.descendants(header, ToolSlotView.self).first)
        #expect(title.spec.text == "SendProblem.swift")
        #expect(!title.measurement.isTruncated)
        #expect(abs(title.frame.width - title.measurement.width) < 0.01)
        #expect(abs(subtitle.frame.minX - title.frame.minX - title.measurement.usedRect.maxX - RichLayout.gapS) < 0.01)
        #expect(subtitle.frame.maxX + RichLayout.gapS < slot.frame.minX)
        #expect(header.frame.height == RichTextStyleTable.lineHeight(for: .headline, typography: .tool))
        #expect(row.intrinsicContentSize.height == measured.height)
    }

    @Test func onlyHeaderStatusTrailsShortTextAndGroupsCounts() async throws {
        let sources = [
            """
            <ToolHeader icon="edit" title="Edit">
            <Slot width="medium">
            <ToolText text="Partly applied" size="small" />
            </Slot>
            </ToolHeader>
            """,
            """
            <ToolHeader icon="edit" title="Write">
            <Slot width="medium">
            <Card appearance="clear" direction="row" gap="xs">
            <ToolText text="+19" width="natural" size="small" />
            <ToolText text="−2" width="natural" size="small" />
            </Card>
            </Slot>
            </ToolHeader>
            """,
            """
            <ToolHeader icon="edit" title="Preview">
            <Slot width="medium">
            <ToolText text="Partly **applied**" size="small" markdown={true} />
            </Slot>
            </ToolHeader>

            <Slot width="medium">
            <ToolText text="Ordinary" width="natural" size="small" />
            </Slot>
            """,
        ]
        var rows: [ToolTemplateRowView] = []
        for source in sources {
            let measured = try await prepare(source, width: 402)
            let row = render(measured, width: 402)
            #expect(row.intrinsicContentSize.height == measured.height)
            rows.append(row)
        }
        let slots = rows.flatMap { ToolRowSamples.descendants($0, ToolSlotView.self) }
        try #require(slots.count == 4)
        let status = try #require(ToolRowSamples.descendants(slots[0], RichTextView.self).first)
        let statusInk = status.convert(status.measurement.usedRect, to: rows[0])
        let counts = ToolRowSamples.descendants(slots[1], RichTextView.self)
        let added = try #require(counts.first { $0.spec.text == "+19" })
        let removed = try #require(counts.first { $0.spec.text == "−2" })
        let addedFrame = added.convert(added.bounds, to: rows[1])
        let removedFrame = removed.convert(removed.bounds, to: rows[1])
        let markdown = try #require(ToolRowSamples.descendants(slots[2], SelectableMarkdownTextView.self).first)
        markdown.layoutManager.ensureLayout(for: markdown.textContainer)
        let markdownInk = markdown.convert(markdown.layoutManager.usedRect(for: markdown.textContainer), to: rows[2])
        #expect(status.bounds.width > status.measurement.width + RichLayout.gapS)
        #expect(abs(statusInk.maxX - rows[0].bounds.maxX) < 1)
        #expect(abs(markdownInk.maxX - rows[2].bounds.maxX) < 1)
        #expect(abs(removedFrame.maxX - rows[1].bounds.maxX) < 0.01)
        #expect(abs(removedFrame.minX - addedFrame.maxX - RichLayout.gapXS) < 0.01)
        let ordinary = try #require(ToolRowSamples.descendants(slots[3], RichTextView.self).first)
        #expect(ordinary.bounds.width < slots[3].bounds.width)
        #expect(ordinary.convert(ordinary.bounds, to: slots[3]).minX == 0)
    }

    @Test(arguments: [
        ["edit", "pencil"], ["terminal", "terminal"], ["file", "doc.text"], ["search", "magnifyingglass"],
        ["message", "bubble.left"], ["question", "questionmark.bubble"], ["globe", "globe"],
        ["window", "rectangle.on.rectangle"], ["agent", "person.crop.circle"], ["task", "checklist"],
        ["tool", "wrench.and.screwdriver"], ["room", "bubble.left.and.bubble.right"],
        ["checklist", "list.bullet.clipboard"], ["worker", "person.2"], ["reader", "book"],
        ["stamp", "checkmark.seal"], ["memory", "brain"],
        ["not-a-catalog-icon", "wrench.and.screwdriver"],
    ])
    func iconsDrawTheClosedSymbolSetOrTool(_ entry: [String]) throws {
        let node = RichJSON.object([("c", .string("ToolHeader")), ("p", .object([("icon", .string(entry[0]))]))])
        let box = RichMeasuredBox(size: .init(width: 200, height: 20), state: .ready)
        let layout = ToolHeaderLayout(size: box.size, slot: .zero, props: node["p"])
        let measured = ToolRowNode(node: node, frame: .init(origin: .zero, size: box.size), box: box,
                                   children: [], header: layout)
        let view = ToolHeaderView(measured: measured, layout: layout, content: UIView())
        let image = try #require(view.subviews.first as? UIImageView)
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular, scale: .medium)
        let expected = try #require(UIImage(systemName: entry[1], withConfiguration: config))
        #expect(image.image == expected)
        let iconSide = RichLayout.lineHeight(.body, typography: .tool)
        #expect(image.bounds.size == .init(width: iconSide, height: iconSide))
        #expect(image.tintColor == AgentPagePalette.UIColors.inkSoft)
    }

    @Test func aShortSubtitleTakesItsNaturalWidthAndTheSlotWinsAtNarrowWidths() throws {
        let props = try #require(RichJSON.parse(#"{"title":"Edit","subtitle":"One"}"#))
        let layout = ToolHeaderLayout(size: .init(width: 200, height: 20), slot: .init(width: 50, height: 20), props: props)
        let natural = ("One" as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13)]).width
        #expect(abs(layout.subtitle.width - natural) < 0.001)
        #expect(layout.title.minX == layout.icon.maxX + RichLayout.gapS)
        #expect(abs(layout.subtitle.minX - layout.title.maxX - RichLayout.gapS) < 0.001)
        #expect(layout.subtitle.maxX < layout.slot.minX)

        let narrow = ToolHeaderLayout(size: .init(width: 65, height: 20), slot: .init(width: 50, height: 20), props: props)
        #expect(narrow.slot == CGRect(x: 15, y: 0, width: 50, height: 20))
        #expect(narrow.title.width == 0)
        #expect(narrow.subtitle.width == 0)
    }

    @Test(arguments: [
        ["body", "small"], ["body", "default"], ["body", "large"],
        ["mono", "small"], ["mono", "default"], ["serif", "default"], ["serif", "large"],
    ])
    func plainTextUsesTheCatalogStyleAndWorkerHeight(_ pair: [String]) async throws {
        let expected: [String: OccipitalTextStyle] = [
            "body small": .footnote, "body default": .body, "body large": .title3,
            "mono small": .monoFootnote, "mono default": .mono, "serif default": .serif, "serif large": .serifTitle3,
        ]
        let style = try #require(expected[pair.joined(separator: " ")])
        let source = #"<ToolText font="\#(pair[0])" size="\#(pair[1])" maxLines={2} text="\#(String(repeating: "long words ", count: 40))" />"#
        let measured = try await preview(source)
        let row = render(measured, width: width)
        let text = try #require(ToolRowSamples.descendants(row, RichTextView.self).first {
            $0.superview is ToolRowLeafView && $0.spec.text.hasPrefix("long words ")
        })
        #expect(measured.nodes[1].frame.height == 2 * RichTextStyleTable.lineHeight(for: style, typography: .tool))
        #expect(text.spec.style == style)
        #expect(text.spec.tone == RichTone.neutral.ink)
        #expect(text.measurement.lineCount == 2)
        #expect(text.measurement.isTruncated)
    }

    @Test func toolRowsKeepTheirSixteenPointBodyAndHeadline() async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let header = try await catalogRow("bash-row-one-line-waiting", engine: engine,
                                         preparer: ToolRowPreparer(engine: engine))
        let body = try await preview(#"<ToolText font="body" size="default" maxLines={1} text="Checked" />"#)
        let entries: [(ToolRowMeasurement, OccipitalTextStyle, UIFont.Weight)] = [
            (body, .body, .regular), (header, .headline, .semibold),
        ]
        for (measured, style, weight) in entries {
            let row = render(measured, width: width)
            let text = try #require(ToolRowSamples.descendants(row, RichTextView.self).first { $0.spec.style == style })
            let font = UIFont.systemFont(ofSize: 16, weight: weight)
            let lineHeight = ceil(font.lineHeight)
            #expect(RichTextStyleTable.attributes(for: text.spec)[.font] as? UIFont == font)
            #expect(measured.nodes.last?.frame.height == lineHeight)
            #expect(row.bounds.height == measured.nodes.last?.frame.maxY)
            #expect(text.bounds.height == lineHeight)
            #expect(text.measurement.height == lineHeight)
        }
    }

    @Test func markdownUsesReplyTextKitWithTheChosenFontToneAndEllipsis() async throws {
        // Backticks remove markup but preserve the ToolText point size. The
        // link label stays, without creating a tappable reply link.
        let source = #"<ToolText font="serif" size="large" tone="danger" markdown={true} maxLines={2} text="Body `code` ~~struck~~ [label](https://example.org) **bold** *italic* \#(String(repeating: "more words ", count: 40))" />"#
        let measured = try await preview(source)
        let row = render(measured, width: width)
        let view = try #require(ToolRowSamples.descendants(row, SelectableMarkdownTextView.self).first)
        let text = try #require(view.attributedText)
        #expect(text.string.hasPrefix("Body code struck label bold italic "))

        let baseFont = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let codeFont = try #require(text.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)
        #expect(baseFont == RichTextStyleTable.font(for: .serifTitle3))
        #expect(codeFont == .monospacedSystemFont(ofSize: 19, weight: .regular))
        #expect(text.attribute(.strikethroughStyle, at: 10, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        #expect(text.attribute(.link, at: 17, effectiveRange: nil) == nil)
        let emphasized: [(String, UIFontDescriptor.SymbolicTraits)] = [("bold", .traitBold), ("italic", .traitItalic)]
        for (word, trait) in emphasized {
            let range = (text.string as NSString).range(of: word)
            let font = try #require(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
            #expect(font.familyName == baseFont.familyName)
            #expect(font.fontDescriptor.symbolicTraits.contains(trait))
        }
        let all = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.foregroundColor, in: all) { value, _, _ in
            #expect(value as? UIColor == RichTone.danger.ink)
        }

        #expect(view.textContainer.maximumNumberOfLines == 2)
        #expect(view.textContainer.lineBreakMode == .byTruncatingTail)
        let previewHeight = measured.nodes[1].frame.height
        #expect(previewHeight == ceil(view.sizeThatFits(.init(width: width, height: .greatestFiniteMagnitude)).height))
        #expect(view.frame.height == previewHeight)

        let layout = view.layoutManager
        layout.ensureLayout(for: view.textContainer)
        var lineStarts: [Int] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: view.textContainer)) { _, _, _, range, _ in
            lineStarts.append(range.location)
        }
        #expect(lineStarts.count == 2)
        let last = try #require(lineStarts.last)
        #expect(layout.truncatedGlyphRange(inLineFragmentForGlyphAt: last).location != NSNotFound)
    }

    @Test func warningTextBadgeAndPageCalloutDrawAmber() async throws {
        let measured = try await preview("""
            <Slot width="fill" lines={3}>
            <Styled tone="warning">Styled warning</Styled>

            <ToolText tone="warning" text="Plain warning" />

            <ToolText tone="warning" markdown={true} text="Markdown `warning`" />

            <Card appearance="clear">
              <Badge tone="warning" text="Badge warning" />
            </Card>
            </Slot>
            """)
        let row = render(measured, width: width)
        let texts = ToolRowSamples.descendants(row, RichTextView.self)
        for label in ["Plain warning", "Badge warning"] {
            let text = try #require(texts.first { $0.spec.text == label })
            #expect(text.spec.tone == RichTone.warning.ink)
        }
        let prose = ToolRowSamples.descendants(row, SelectableMarkdownTextView.self)
        #expect(prose.count == 2)
        for view in prose {
            let text = try #require(view.attributedText)
            text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                #expect(value as? UIColor == RichTone.warning.ink)
            }
        }
        let page = try await prepare("""
            <Callout tone="warning" title="Warning" description="Check the change." />
            """, profile: .page)
        var context = ToolComponentContext()
        context.profile = .page
        let node = try #require(page.nodes.first)
        let callout = try #require(ToolTemplateRowView.make(node, context: context, path: [0]) as? RichCalloutView)
        callout.layoutIfNeeded()
        let icon = try #require(ToolRowSamples.descendants(callout, UIImageView.self).first)
        #expect(icon.tintColor == RichTone.warning.ink)
    }

    @Test func unsupportedImageSyntaxKeepsTheOriginalText() async throws {
        let input = "**Bold** ![alt](https://example.org/image.png) `code`"
        let measured = try await preview(#"<ToolText markdown={true} text="\#(input)" />"#)
        let row = render(measured, width: width)
        let view = try #require(ToolRowSamples.descendants(row, SelectableMarkdownTextView.self).first)
        #expect(view.attributedText.string == input)
    }

    private func preview(_ source: String) async throws -> ToolRowMeasurement {
        let measured = try await prepare("<ToolHeader icon=\"edit\" title=\"Edit\" />\n\n" + source)
        try #require(measured.nodes.count == 2)
        #expect(measured.nodes[0].header != nil)
        #expect(measured.nodes[1].frame.maxY == measured.height)
        return measured
    }

    private func prepare(_ source: String, width: CGFloat = 200,
                         profile: OccipitalToolTemplateProfile = .row) async throws -> ToolRowMeasurement {
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        return try #require(await ToolRowPreparer(engine: engine).prepare(
            template: .init(digest: "test", source: Data(source.utf8), dialect: "1.0"),
            input: .init(input: "{}", inputTruncatedFields: [], view: "{}", nowMs: 0, zone: "UTC"),
            width: width, textSize: RichTextStyleTable.contentSizeCategory, profile: profile), "\(source)")
    }

    private func render(_ measured: ToolRowMeasurement, width: CGFloat) -> ToolTemplateRowView {
        let row = ToolTemplateRowView(prepared: .init(measurement: measured, timing: .init()), context: .init(), action: {})
        row.frame = CGRect(x: 0, y: 0, width: width, height: measured.height)
        row.layoutIfNeeded()
        return row
    }
}
