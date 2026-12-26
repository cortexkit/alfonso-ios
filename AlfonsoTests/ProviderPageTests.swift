import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized) struct ProviderPageTests {
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-provider-views-v1")

    private func sample(_ file: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
    }

    private func body(_ file: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: sample(file), method: operation.rawValue)
    }

    private func flattened(_ nodes: [ToolRowNode]) -> [ToolRowNode] {
        nodes.flatMap { [$0] + flattened($0.children) }
    }

    @Test func eachRecordedCallUsesOnlyItsOwnPinAndAvailableDetail() async throws {
        let page = try ToolDisplayWire.object(body("01-page", .sessionTranscriptPage))
        let calls = AgentTranscriptDecoder.decode(page).messages.flatMap(\.toolCalls)
        let records = ToolCallRecordsReply.decode(try ToolDisplayWire.object(body("03-records", .recordedObjects)))
        let requests = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("05-") && $0.hasSuffix(".request.json") }
        let requested = try ToolDisplayWire.object(sample("02-views.request"))
        let params = try #require(requested["params"] as? [String: Any])
        let pins = try #require(params["pins"] as? [String])
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(body("02-views", .displayViews), requested: Set(pins))
        try #require(cache.views.count == 10)
        for request in requests {
            let file = String(request.dropLast(".request.json".count))
            let object = try ToolDisplayWire.object(sample(file + ".request"))
            let params = try #require(object["params"] as? [String: String])
            try cache.insertTemplate(body(file, .displayTemplate), digest: #require(params["digest"]))
        }
        try #require(cache.templates.count == 18)
        let display = ToolRowSamples.display(cache)
        let size = RichTextStyleTable.contentSizeCategory
        let preparer = ToolRowPreparer.shared
        try #require(calls.count == 15)
        var pages = Set<String>(), details = Set<String>(), edits = Set<String>()
        for call in calls {
            let key = try #require(call.callKey)
            if key == "read-30-lines" {
                #expect(call.schemaPin == nil && records.calls[key] == nil)
                #expect(ToolCallTemplateInput.row(for: call, records: records) == nil)
                continue
            }
            let pin = try #require(call.schemaPin)
            let view = try #require(cache.views[pin])
            let rowDigest = try #require(view.row)
            let pageDigest = try #require(view.page)
            let row = try #require(display.admittedTemplate(for: rowDigest))
            let template = try #require(display.admittedTemplate(for: pageDigest, profile: .page))
            let record = try #require(records.calls[key])
            var detail: ToolCallDetailReply?
            if record.hasDetail {
                let file = "04-detail-" + key
                let request = try ToolDisplayWire.object(sample(file + ".request"))
                let params = try #require(request["params"] as? [String: String])
                try #require(params["callKey"] == key)
                let object = try ToolDisplayWire.object(body(file, .sessionToolDetail))
                detail = ToolCallDetailReply.decode(object, callKey: key)
                try #require(detail?.detail != nil)
                details.insert(key)
            }
            let summary = try #require(ToolCallTemplateInput.row(for: call, records: records))
            let measured = try #require(await preparer.prepare(template: row, input: summary, width: 320, textSize: size), "\(key)")
            #expect(measured.height > 0 && !measured.nodes.isEmpty)
            let input = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, records: records, detail: detail))
            guard case .content(let body) = await preparer.preparePage(template: template, input: input, width: 320, textSize: size)
            else { Issue.record("No page for \(key)"); continue }
            #expect(body.height > 0 && !body.nodes.isEmpty)
            if key.hasPrefix("edit-hashline-") {
                try checkHashline(key, row: measured, page: body)
                try showPair(key, call: call, records: records, row: measured, page: body)
                edits.insert(key)
            }
            pages.insert(key)
        }
        #expect(pages.count == 14 && pages == Set(records.calls.keys))
        #expect(details.count == 9)
        #expect(edits == ["edit-hashline-move", "edit-hashline-put", "edit-hashline-patch"])
    }

    private func showPair(_ name: String, call: AgentToolCall, records: ToolCallRecordsReply,
                          row: ToolRowMeasurement, page: ToolRowMeasurement) throws {
        guard let folder = try TestRenders.folder("provider-pairs") else { return }
        let panel = ToolPageViewController(call: call, wholeCall: call, records: records, measurement: page,
            context: .init(), contentWidth: 320, display: nil, loadWholeCall: { nil }, loadDetail: { nil },
            prepare: { _, _, _, _, _ in nil }, openShells: nil)
        let line = ToolTemplateRowView(prepared: .init(measurement: row, timing: .init()), context: .init(), action: {})
        let top = row.height + 32
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 360, height: top + page.height + 128))
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = AgentPagePalette.UIColors.paper
        line.frame = CGRect(x: 20, y: 12, width: 320, height: row.height)
        canvas.addSubview(line)
        panel.view.frame = CGRect(x: 0, y: top, width: 360, height: canvas.bounds.height - top)
        canvas.addSubview(panel.view)
        canvas.layoutIfNeeded()
        let data = UIGraphicsImageRenderer(bounds: canvas.bounds).pngData { canvas.layer.render(in: $0.cgContext) }
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private func checkHashline(_ key: String, row: ToolRowMeasurement, page: ToolRowMeasurement) throws {
        let summary = flattened(row.nodes).map(\.node)
        let header = try #require(summary.first { $0["c"]?.string == "ToolHeader" })
        let title = try #require(header["p"]?["title"]?.string)
        let badges = summary.compactMap { $0["p"]?["text"]?.string }
        let nodes = flattened(page.nodes).map(\.node)
        let text = nodes.compactMap { $0["p"]?["text"]?.string }
        let changes = nodes.filter { $0["c"]?.string == "Diff" }.flatMap { $0["p"]?["hunks"]?.array ?? [] }
        switch key {
        case "edit-hashline-move":
            #expect(title == "after.txt" && badges.contains("rename"))
            #expect(text.contains("rename from before.txt") && text.contains("rename to after.txt"))
            #expect(changes.isEmpty)
        case "edit-hashline-put":
            #expect(title == "before.txt" && badges.contains("+1") && badges.contains("−1"))
            #expect(changes.count == 1)
        case "edit-hashline-patch":
            #expect(title == "2 files" && badges.contains("+0") && badges.contains("−2"))
            #expect(text.contains("before.txt") && text.contains("other.txt"))
            #expect(changes.count == 2)
        default: Issue.record("Unknown edit case \(key)")
        }
    }

    @Test(arguments: ["browser_use-finished", "browser_use-refused", "computer_use-finished", "computer_use-refused"])
    func lineBreaksBetweenFactsKeepTheActionPlaceAndOutcome(_ sample: String) async throws {
        let page = try ToolDisplayWire.object(body("01-page", .sessionTranscriptPage))
        let calls = AgentTranscriptDecoder.decode(page).messages.flatMap(\.toolCalls)
        let key = "synthetic-runner:" + sample
        let call = try #require(calls.first { $0.callKey == key })
        let pin = try #require(call.schemaPin)
        let records = ToolCallRecordsReply.decode(try ToolDisplayWire.object(body("03-records", .recordedObjects)))
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(body("02-views", .displayViews), requested: [pin])
        let view = try #require(cache.views[pin])
        let rowDigest = try #require(view.row)
        let pageDigest = try #require(view.page)
        for (profile, digest) in [("row", rowDigest), ("page", pageDigest)] {
            try cache.insertTemplate(body("05-template-\(call.name)-\(profile)-1", .displayTemplate), digest: digest)
        }
        let display = ToolRowSamples.display(cache)
        let row = try #require(display.admittedTemplate(for: rowDigest))
        let template = try #require(display.admittedTemplate(for: pageDigest, profile: .page))
        let prepare = ToolRowPreparer.shared
        let size = RichTextStyleTable.contentSizeCategory
        let summary = try #require(ToolCallTemplateInput.row(for: call, records: records))
        let measured = try #require(await prepare.prepare(template: row, input: summary, width: 320, textSize: size))
        let header = try #require(flattened(measured.nodes).first { $0.node["c"]?.string == "ToolHeader" })
        let refused = sample.hasSuffix("-refused")
        #expect((header.node["p"]?["failed"] == .bool(true)) == refused)

        let input = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, records: records))
        guard case .content(let body) = await prepare.preparePage(template: template, input: input, width: 320, textSize: size)
        else { Issue.record("No page for \(sample)"); return }
        let facts = try #require(flattened(body.nodes).first { $0.node["c"]?.string == "Facts" })
        let children = try #require(facts.node["k"]?.array)
        // OccipitalKit drops breaks between components. Check the phone also
        // measures the fields correctly if the tree includes a break.
        let fields = children.filter { $0["c"]?.string == "Fact" }
        #expect(fields.count == children.count)
        try #require(fields.count >= 3)
        let line = RichJSON.object([("m", .string("softbreak")), ("k", .array([]))])
        let spaced = [fields[0]] + fields.dropFirst().flatMap { [line, $0] }
        func measure(_ items: [RichJSON]) -> ToolPageBlock {
            let node = RichJSON.object([("c", .string("Facts")), ("k", .array(items))])
            return ToolPageBlock.measure(.facts, node: node, path: "/0", width: 320, page: .init())
        }
        #expect(measure(fields) == measure(spaced))
        let controller = ToolPageViewController(call: call, wholeCall: call, records: records, measurement: body,
            context: .init(), contentWidth: 320, display: nil, loadWholeCall: { nil }, loadDetail: { nil },
            prepare: { _, _, _, _, _ in nil }, openShells: nil)
        controller.view.frame = CGRect(x: 0, y: 0, width: 360, height: 740)
        controller.view.layoutIfNeeded()
        func lines(_ view: UIView) -> [String] {
            if let text = view as? RichTextView { return [text.spec.text] }
            return view.subviews.flatMap { lines($0) }
        }
        let text = lines(controller.view)
        try showPair(sample, call: call, records: records, row: measured, page: body)
        let did = try #require(text.firstIndex(of: "Did"))
        let place = try #require(text.firstIndex(of: "In"))
        let ended = try #require(text.firstIndex(of: "Ended"))
        try #require(did + 1 < place && place + 1 < ended && ended + 1 < text.count)
        #expect(refused ? text[ended + 1] == "Refused" : text[ended + 1].hasPrefix("Done, after "))
        #expect(!text.joined().contains("SYNTHETIC_PRIVATE"))
    }
}
