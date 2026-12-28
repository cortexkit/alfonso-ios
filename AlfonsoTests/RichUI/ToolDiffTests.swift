import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite @MainActor
struct ToolDiffTests {
    @Test func diffHeadShortensTheFolderBeforeTheNameAndKeepsBothCounts() throws {
        let diff = ToolDiff(parsedHunks: [
            .init(hasGutter: false, lines: [.init(kind: .add, text: "new", marks: [])]),
        ])
        let head = ToolDiffHeadView(path: "a/very/long/folder/with/many/segments/sample.rs", diff: diff)
        let labels = head.subviews.compactMap { $0 as? UILabel }
        let name = try #require(labels.first { $0.text == "sample.rs" })
        let folder = try #require(labels.first { $0.text == "a/very/long/folder/with/many/segments" })
        let counts = labels.filter { $0.text == "+1" || $0.text == "−0" }
        #expect(counts.count == 2)
        for width in [CGFloat(210), 94] {
            head.frame.size = CGSize(width: width, height: RichLayout.lineHeight(.subheadline))
            head.layoutIfNeeded()
            if width == 210 {
                #expect(folder.frame.width > 0 && folder.frame.width < folder.intrinsicContentSize.width)
                #expect(name.frame.width >= name.intrinsicContentSize.width)
            } else {
                #expect(folder.frame.width == 0)
                #expect(name.frame.width < name.intrinsicContentSize.width)
            }
            for count in counts {
                #expect(count.frame.width >= count.intrinsicContentSize.width)
                #expect(head.bounds.contains(count.frame))
            }
        }
        #expect(folder.lineBreakMode == .byTruncatingMiddle)
        #expect(name.lineBreakMode == .byTruncatingTail)
    }

    @Test func pinnedPageViewsAndEditDetailDecode() async throws {
        let calls = try ToolDisplaySamples.calls()
        let bash = try #require(calls.first { $0.name == "bash" })
        let edit = try #require(calls.first { $0.name == "edit" })
        let bashPin = try #require(bash.schemaPin)
        let editPin = try #require(edit.schemaPin)
        let requested = Set([bashPin, editPin])
        let fixture = try ToolDisplaySamples.data("02-views.json")
        let pinned = try #require(RichJSON.parse(String(decoding: fixture, as: UTF8.self))?["result"]?["views"])
        let bashPage = try #require(pinned[bashPin]?["page"]?.string)
        let editPage = try #require(pinned[editPin]?["page"]?.string)
        var cache = ToolDisplayCache()
        let views = try ToolDisplaySamples.reply("02-views", .displayViews)
        #expect(try cache.mergeViews(views, requested: requested).isEmpty)
        #expect(cache.views[bashPin]?.page == bashPage)
        #expect(cache.views[editPin]?.page == editPage)
        let held = try ToolDisplaySamples.reply("03-views-held", .displayViews)
        let before = cache.views
        #expect(try cache.mergeViews(held, requested: requested).isEmpty)
        #expect(cache.views == before)

        let client = ToolDisplayFake()
        try await client.enqueue("06-detail", for: .sessionToolDetail)
        let key = try #require(edit.callKey)
        let reply = try await client.toolDetail(key, harness: "opencode2", session: "ses_head")
        let detail = try #require(reply.detail.flatMap(RichJSON.parse))
        #expect(reply.callKey == "ck_edit")
        #expect(detail["diff"]?.string == "@@ -1 +1 @@\n-a\n+b\n")
    }

    @Test func evaluatedPageDrawsHunkTitlesNumberColumnsKindsAndScalarMarks() async throws {
        let request = OccipitalToolTemplateRequest(
            source: Data("<Diff hunks={view.detail.hunks} />".utf8), profile: .page, executionDialect: "1.0",
            input: "{}", truncatedFields: [], view: #"""
                {"detail":{"hunks":[
                  {"title":"Change 1","oldStart":9,"newStart":99,"lines":[
                    {"kind":"context","text":"same"},
                    {"kind":"delete","text":"old"},
                    {"kind":"add","text":"a😀é added line is long enough to scroll sideways","marks":[{"start":1,"end":2}]}]},
                  {"title":"Change 2","oldStart":44,"lines":[{"kind":"plain","text":"no numbers"}]}
                ]}}
                """#, nowMs: 0, zone: "UTC")
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let evaluated = await engine.prepare(.toolTemplate(request))
        let tree = try #require(ToolRowPreparer.usableTree(evaluated))
        let node = try #require(tree["k"]?.array?.first)
        try #require(node["c"]?.string == "Diff" && node["e"] == nil, "\(evaluated.calls.first?.response ?? "No response")")
        let layout = #"{"width":"198","content_size_category":"normal","network":"yes","placement":"page"}"#
        let result = await engine.prepare(.measureTree(tree: ToolRowPreparer.json(tree), layout: layout))
        let box = try #require(result.calls.first?.response.flatMap(RichComponentMeasure.box(from:)))
        var context = ToolComponentContext()
        #expect(RichComponentViews.makeTool(node: node, box: box, context: context) == nil)
        context.profile = .page
        let view = try #require(RichComponentViews.makeTool(node: node, box: box, context: context) as? ToolDiffView)
        let titles = view.subviews.compactMap { $0 as? RichTextView }
        let scrolls = view.subviews.compactMap { $0 as? UIScrollView }
        try #require(titles.count == 2 && scrolls.count == 2)
        #expect(titles.map(\.spec.text) == ["Change 1", "Change 2"])
        #expect(titles.allSatisfy { $0.spec.style == .caption1 })
        #expect(scrolls[0].frame.minY == titles[0].frame.maxY + 2)
        #expect(titles[1].frame.minY == scrolls[0].frame.maxY + 8)
        #expect(scrolls[1].frame.minY == titles[1].frame.maxY + 2)
        #expect(scrolls[1].frame.maxY == box.size.height)
        #expect(scrolls[0].contentSize.width > scrolls[0].bounds.width)
        #expect(scrolls[0].contentSize.height == scrolls[0].bounds.height)

        let rows = lineRows(scrolls[0])
        try #require(rows.count == 3)
        let columns = rows.map { $0.subviews.compactMap { $0 as? UILabel } }
        try #require(columns.allSatisfy { $0.count == 4 })
        #expect(columns.map { $0.prefix(3).map { $0.text ?? "" } } == [["", "9", "99"], ["−", "10", ""], ["+", "", "100"]])
        for column in columns {
            for number in column[1...2] {
                #expect(number.textAlignment == .right)
                #expect(number.font == RichTextStyleTable.font(for: .monoFootnote))
                #expect(number.textColor == AgentPagePalette.UIColors.inkSoft)
            }
            #expect(column[3].font == UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
            #expect(column[3].numberOfLines == 1)
            #expect(column[3].lineBreakMode == .byClipping)
        }
        let plain = lineRows(scrolls[1]).flatMap { $0.subviews.compactMap { $0 as? UILabel } }
        #expect(plain.map(\.text) == ["no numbers"])
        #expect(plain.first?.frame.minX == 0)
        let deleted = try #require(columns[1][3].attributedText)
        #expect(deleted.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.inkSoft)
        #expect(deleted.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        let added = try #require(columns[2][3].attributedText)
        var mark = NSRange()
        let wash = added.attribute(.backgroundColor, at: 1, effectiveRange: &mark) as? UIColor
        #expect(wash == AgentPagePalette.UIColors.amberWash)
        #expect(mark == NSRange(location: 1, length: 2))
        #expect(added.attribute(.backgroundColor, at: 3, effectiveRange: nil) == nil)

        for style: UIUserInterfaceStyle in [.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let red = AgentPagePalette.UIColors.brick.resolvedColor(with: traits).withAlphaComponent(0.10)
            let green = AgentPagePalette.UIColors.moss.resolvedColor(with: traits).withAlphaComponent(0.14)
            #expect(rows[0].backgroundColor == nil)
            #expect(rows[1].backgroundColor?.resolvedColor(with: traits) == red)
            #expect(rows[2].backgroundColor?.resolvedColor(with: traits) == green)
        }
    }

    @Test func pinnedEditPageDiffEvaluatesMeasuresAndDrawsAtRecordedSize() async throws {
        let template = try EngineFixtures.vector("template-edit-page-diff.json")
        let measurement = try EngineFixtures.vector("measure-tree-edit-page-diff.json")
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.setMetricsProvider { OccipitalFixedMetrics() }

        let evaluated = await engine.prepare(.toolTemplate(try template.toolTemplate()))
        guard case .text(let expectedTree) = template.response else {
            throw EngineFixtures.Failure.invalidVector("template-edit-page-diff")
        }
        #expect(evaluated.calls.first?.response == expectedTree)
        let tree = try #require(ToolRowPreparer.usableTree(evaluated))
        let layout = try measurement.string("layout_json")
        #expect(layout == #"{"width":"320","content_size_category":"normal","network":"yes","placement":"page"}"#)
        let measured = await engine.prepare(.measureTree(tree: ToolRowPreparer.json(tree), layout: layout))
        guard case .text(let expectedMeasurement) = measurement.response else {
            throw EngineFixtures.Failure.invalidVector("measure-tree-edit-page-diff")
        }
        #expect(measured.calls.first?.response == expectedMeasurement)
        let box = try #require(measured.calls.first?.response.flatMap(RichComponentMeasure.box(from:)))
        #expect(box.size == CGSize(width: 320, height: 150))

        var context = ToolComponentContext()
        context.profile = .page
        let node = try #require(tree["k"]?.array?.first)
        let view = try #require(RichComponentViews.makeTool(node: node, box: box, context: context) as? ToolDiffView)
        #expect(view.bounds.size == box.size)
        #expect(view.subviews.compactMap { $0 as? UIScrollView }.count == 2)
    }

    @Test func diffGapsMatchTheLibraryWithNonHunksBetweenDrawnHunks() async throws {
        let hunk = record([("lines", .array([record([("kind", .string("plain")), ("text", .string("line"))])]))])
        let node = RichJSON.object([("c", .string("Diff")), ("k", .array([])),
            ("p", .object([("hunks", .array([hunk, .string("not a hunk"), hunk, .null]))]))])
        let tree = RichJSON.object([("m", .string("root")), ("k", .array([node]))])
        let engine = OccipitalEngine.isolatedForTesting()
        await engine.useRichTextMetrics(typography: .tool)
        let layout = #"{"width":"198","content_size_category":"normal","network":"yes","placement":"page"}"#
        let result = await engine.prepare(.measureTree(tree: ToolRowPreparer.json(tree), layout: layout))
        let box = try #require(result.calls.first?.response.flatMap(RichComponentMeasure.box(from:)))
        var context = ToolComponentContext()
        context.profile = .page
        let view = try #require(RichComponentViews.makeTool(node: node, box: box, context: context) as? ToolDiffView)
        let scrolls = view.subviews.compactMap { $0 as? UIScrollView }
        try #require(scrolls.count == 2)
        #expect(scrolls[0].frame.minY == 0)
        #expect(scrolls[1].frame.minY - scrolls[0].frame.maxY == RichLayout.gapM)
        #expect(scrolls[1].frame.maxY == box.size.height)
    }

    @Test func aToolDiffKeepsGraphemesAndMarksPastFourKiB() throws {
        let d = String(repeating: "a", count: 4_088)
        let whole = "😀" + d + "e\u{301}" + "z!"
        let fits = String(repeating: "b", count: 4_096)
        let first = record([("kind", .string("add")), ("text", .string(whole)), ("marks", .array([
            record([("start", .number("0")), ("end", .number("1"))]),
            record([("start", .number("4088")), ("end", .number("4099"))]),
            record([("start", .number("4089")), ("end", .number("4099"))]),
        ]))])
        let second = record([("text", .string(fits))])
        let diff = ToolDiff(hunks: [record([("lines", .array([first, second]))])])
        let hunk = try #require(diff.hunks.first)
        #expect(hunk.lines[0].text == whole)
        #expect(hunk.lines[0].text.utf8.count == 4_097)
        #expect(hunk.lines[0].marks == [NSRange(location: 0, length: 2), NSRange(location: 4_089, length: 5),
                                        NSRange(location: 4_090, length: 4)])
        #expect(hunk.lines[1].text == fits)
        #expect(hunk.omitted == 0)
        // A separate preview of a shared patch still has its own byte budget.
        let patch = "--- a/one\n+++ b/one\n@@ -1,0 +1 @@\n+\(whole)\n"
        let files = [TranscriptSpokenDiffPatch.File(path: "one", from: nil, binary: false, added: 1, removed: 0)]
        let preview = try #require(TranscriptSpokenDiffPatch.hunks(in: patch, files: files)["one"]?.first?.lines.first)
        #expect(preview.text == "😀" + d + "…")
        #expect(preview.text.utf8.count == 4_095)
    }

    @Test func scrollingALongLineOnlyMountsTheVisibleTextAndKeepsTheLastMark() throws {
        let body = String(repeating: "a", count: 32_768) + "e\u{301}🙂 LAST"
        let last = (body as NSString).range(of: "LAST")
        let diff = ToolDiff(parsedHunks: [
            .init(hasGutter: false, lines: [.init(kind: .add, text: body, marks: [last])]),
        ])
        let view = ToolDiffView(width: 260, diff: diff)
        let source = ToolPageSource([.init(text: body, marks: [last])])
        let file = ToolPageSourceView(size: .init(width: 260, height: source.height), source: source)
        for scroll in [try #require(view.subviews.first as? UIScrollView), file] {
            func labels(_ view: UIView) -> [UILabel] {
                if let label = view as? UILabel { return [label] }
                return view.subviews.flatMap { labels($0) }
            }
            scroll.setNeedsLayout()
            scroll.layoutIfNeeded()
            try #require(scroll.contentSize.width > 200_000)
            let initial = labels(scroll)
            #expect(initial.contains { $0.text?.hasPrefix("aaa") == true })
            #expect(initial.allSatisfy { $0.frame.width < 4_096 && $0.text?.contains("LAST") != true })
            scroll.setContentOffset(CGPoint(x: scroll.contentSize.width - scroll.bounds.width, y: 0), animated: false)
            scroll.layoutIfNeeded()
            let drawn = labels(scroll)
            let end = try #require(drawn.first { $0.text?.hasSuffix("LAST") == true })
            #expect(drawn.count < 8 && drawn.allSatisfy { $0.frame.width < 4_096 })
            #expect(scroll.bounds.intersects(end.convert(end.bounds, to: scroll)))
            let ink = try #require(end.attributedText)
            #expect(ink.attribute(.backgroundColor, at: ink.length - 1, effectiveRange: nil) != nil)
            #expect(ink.attribute(.backgroundColor, at: ink.length - 5, effectiveRange: nil) == nil)
        }
    }

    @Test func fileDiffScrollsAllHunksInOneFixedHeightBox() throws {
        let first = String(repeating: "a", count: 120) + " FIRST END"
        let second = String(repeating: "b", count: 120) + " SECOND END"
        let diff = ToolDiff(parsedHunks: [first, second].enumerated().map { index, text in
            .init(title: "Change \(index + 1)", hasGutter: true,
                  lines: [.init(kind: .add, text: text, old: nil, new: index + 1, marks: [])])
        })
        let view = ToolDiffView(width: 220, diff: diff)
        let scrolls = view.subviews.compactMap { $0 as? UIScrollView }
        try #require(scrolls.count == 1)
        let scroll = try #require(scrolls.first)
        #expect(scroll.isScrollEnabled)
        #expect(scroll.contentSize.height == view.measuredSize.height)
        #expect(view.measuredSize.height == 2 * (RichLayout.lineHeight(.caption1) + RichLayout.gapXS
            + 2 * RichLayout.codePad + RichLayout.lineHeight(.mono)) + RichLayout.gapM)
        let end = scroll.contentSize.width - scroll.bounds.width
        try #require(end > 0)
        let textLabels = lineRows(scroll).compactMap { $0.subviews.last as? UILabel }
        #expect(textLabels.map(\.text) == [first, second])
        #expect(textLabels.allSatisfy { $0.convert($0.bounds, to: view).maxX > view.bounds.maxX })
        scroll.setContentOffset(CGPoint(x: end, y: 0), animated: false)
        #expect(textLabels.allSatisfy { view.bounds.minX < $0.convert($0.bounds, to: view).maxX
            && $0.convert($0.bounds, to: view).maxX <= view.bounds.maxX })
    }

    @Test(arguments: [CGFloat(260), 740])
    func aChangeSetShowsOneOverflowCountAcrossAllFiles(_ width: CGFloat) throws {
        func file(_ path: String, _ count: Int) -> RichJSON {
            let line = record([("kind", .string("context")), ("text", .string("line"))])
            let hunk = record([("lines", .array(Array(repeating: line, count: count)))])
            return record([("path", .string(path)), ("hunks", .array([hunk]))])
        }
        var plan = ToolPageBlock.Plan(width: width)
        plan.files([file("one", 1_998), file("two", 4), file("three", 3)])
        var counts: [Int] = [], lengths: [Int] = []
        for item in plan.parts {
            switch item.element {
            case .diff(let diff):
                for hunk in diff.hunks {
                    lengths.append(hunk.lines.count)
                    if hunk.omitted > 0 { counts.append(hunk.omitted) }
                }
            case .text(let spec): #expect(!spec.text.contains("lines not shown"))
            default: break
            }
        }
        #expect(lengths == (width > 600 ? [1_998, 1_998, 2, 2] : [1_998, 2]))
        #expect(counts == [5])
    }

    @Test func overflowLineCountsEveryOmittedLineAcrossHunks() throws {
        let line = record([("kind", .string("context")), ("text", .string("line"))])
        func hunk(_ count: Int) -> RichJSON { record([("lines", .array(Array(repeating: line, count: count)))]) }
        let diff = ToolDiff(hunks: [hunk(1_998), hunk(4), hunk(3)])
        #expect(diff.hunks.map { $0.lines.count } == [1_998, 2])
        #expect(diff.hunks.map(\.omitted) == [0, 5])
        let pitch = RichTextStyleTable.lineHeight(for: .mono)
        let expected = CGSize(width: 200, height: 2_001 * pitch + 40 + 8)
        let view = ToolDiffView(box: expected, diff: diff)
        let scrolls = view.subviews.compactMap { $0 as? UIScrollView }
        #expect(scrolls.map { lineRows($0).count } == [1_998, 3])
        let last = try #require(scrolls.last)
        let overflow = try #require(lineRows(last).last?.subviews.first as? UILabel)
        #expect(overflow.text == "5 more lines not shown")
        #expect(overflow.textColor == AgentPagePalette.UIColors.inkSoft)
        #expect(last.frame.maxY == expected.height)
    }

    private func lineRows(_ scroll: UIScrollView) -> [UIView] {
        scroll.subviews.filter { $0.subviews.contains { $0 is UILabel } }
    }

    private func record(_ members: [(key: String, value: RichJSON)]) -> RichJSON {
        .object([("record", .object(members))])
    }
}
