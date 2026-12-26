import Foundation
import Testing
import UIKit
@testable import Alfonso

@Suite(.serialized) @MainActor
struct ToolTemplatePreviewTests {
    @Test(arguments: [UIContentSizeCategory.large.rawValue, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue])
    func naturalCatalogRowFitsItsLabelAtDefaultAndLargestTextSize(_ category: String) async throws {
        let engine = OccipitalEngine.shared
        let previous = await engine.swapMetricsForTesting(.init(make: { OccipitalFixedMetrics() }))
        do {
            let (entry, prepared) = try await ToolTemplatePreview.prepareCatalogRow("edit-row-natural", tool: "edit")
            let size = UIContentSizeCategory(rawValue: category)
            _ = try ToolTemplatePreview.draw(entry: entry, prepared: prepared, style: .light, contentSizeCategory: size) { row in
                try #require(row.traitCollection.preferredContentSizeCategory == size)
                try ToolTemplatePreview.requireNaturalLabelAndFollowingPath(in: row)
            }
        } catch {
            await engine.swapMetricsForTesting(previous)
            throw error
        }
        await engine.swapMetricsForTesting(previous)
    }

    @Test func exportCatalogRowPNGs() async throws {
        guard let path = ToolTemplatePreview.environment("TOOL_CATALOG_PREVIEW_OUT"), !path.isEmpty else { return }
        try await ToolTemplatePreview.exportCatalogRows(output: URL(fileURLWithPath: path, isDirectory: true))
    }

    @Test func exportToolTemplatePNGs() async throws {
        guard let input = ToolTemplatePreview.environment("TOOL_PREVIEW_INPUT"), !input.isEmpty else { return }
        let output = try #require(ToolTemplatePreview.environment("TOOL_PREVIEW_OUT"),
            "Set TOOL_PREVIEW_OUT to the PNG output directory")
        try await ToolTemplatePreview.export(input: URL(fileURLWithPath: input),
            output: URL(fileURLWithPath: output, isDirectory: true))
    }

    @Test func folderSelectionRequiresExactlyOneCheckerFile() throws {
        let one = URL(fileURLWithPath: "/templates/bash/samples.json")
        #expect(try ToolTemplatePreview.select([one]) == one)
        #expect(throws: ToolTemplatePreview.Failure.self) { try ToolTemplatePreview.select([]) }
        #expect(throws: ToolTemplatePreview.Failure.self) { try ToolTemplatePreview.select([one, one]) }
    }

    @Test func checkerFixturePreservesPinnedTemplateLongInputAndRecords() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/tool-template-preview")
        let document = try ToolTemplatePreview.load(folder)
        let pinned = try ToolRowSamples.cache()
        let call = try #require(ToolRowSamples.message().toolCalls.first)
        let pin = try #require(call.schemaPin)
        let rowDigest = try #require(pinned.views[pin]?.row)
        #expect(ToolCallJSON.encode(document.row) == pinned.templates[rowDigest])
        let sample = try #require(document.samples.first)
        let input = try #require(sample["input"] as? [String: Any])
        #expect(ToolCallJSON.encode(input) == call.input)
        #expect((input["command"] as? String)?.count ?? 0 > 1_000)
        let message = try ToolTemplatePreview.message(input: input, name: document.name,
            pin: "tp1:preview", index: 1, now: 2_000)
        let decoded = try #require(message.toolCalls.first)
        let key = try #require(decoded.callKey)
        let waiting = try #require(ToolCallTemplateInput.row(for: decoded))
        let waitingView = try #require(ToolCallJSON.decode(waiting.view) as? [String: Any])
        #expect(waitingView["record"] is NSNull)
        #expect(waitingView["completion"] is NSNull)
        let reply = ToolCallRecordsReply.decode(["calls": [key: sample]])
        let filled = try #require(ToolCallTemplateInput.row(for: decoded, records: reply))
        let filledView = try #require(ToolCallJSON.decode(filled.view) as? [String: Any])
        #expect((filledView["record"] as? [String: Any])?["outcome"] as? String == "held")
        #expect((filledView["completion"] as? [String: Any])?["exitCode"] as? Int == 0)
        #expect(filled.input == waiting.input)
    }
}

/// Hosts the tool row renderer in the transcript's insets without opening a chat.
@MainActor
final class ToolRowPreviewTranscriptView: UIView {
    init(entry: AlfonChatEntry, width: CGFloat, prepared: [Int: ToolRowPrepared], onSelect: @escaping (AgentToolCall) -> Void) {
        let (names, calls) = Self.tools(entry)
        let flow = ToolCallRowsView(names: names, calls: calls, rows: prepared, context: .init(), onSelect: onSelect)
        super.init(frame: .zero)
        let horizontal = TranscriptRowView.horizontalPadding, vertical = TranscriptRowView.verticalPadding
        flow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(flow)
        NSLayoutConstraint.activate([
            flow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontal),
            flow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontal),
            flow.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            flow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical),
            flow.heightAnchor.constraint(equalToConstant: flow.height(for: width - 2 * horizontal)),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(entry: AlfonChatEntry, width: CGFloat, store: ToolRowStore) -> CGFloat {
        let (names, calls) = tools(entry)
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        let prepared = store.rows(for: entry, width: contentWidth)
        return ToolCallRowsLayout.height(names: names, calls: calls, rows: prepared, width: contentWidth)
            + 2 * TranscriptRowView.verticalPadding
    }

    private static func tools(_ entry: AlfonChatEntry) -> ([String], [AgentToolCall]) {
        switch entry {
        case .turn(let message): (message.blockSummaries, message.toolCalls)
        default: ([], [])
        }
    }
}

/// Runs checker samples through the call decoders, row store and renderer.
@MainActor
private enum ToolTemplatePreview {
    static let width: CGFloat = 402
    static var contentWidth: CGFloat { width - TranscriptRowView.horizontalPadding * 2 }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    struct Document {
        let name: String
        let row: [String: Any]
        let recordSchema: [String: Any]
        let samples: [[String: Any]]
    }

    struct Tile {
        let label: String
        let light: UIImage
        let dark: UIImage
    }

    static func environment(_ name: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        return env[name] ?? env["TEST_RUNNER_" + name]
    }

    static func select(_ candidates: [URL]) throws -> URL {
        guard candidates.count == 1, let file = candidates.first else {
            throw Failure("Expected exactly one occipital-check JSON file in the template folder; found \(candidates.count). Pass a sample file explicitly when the folder has several.")
        }
        return file
    }

    static func load(_ input: URL) throws -> Document {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: input.path, isDirectory: &directory) else {
            throw Failure("Preview input does not exist: \(input.path)")
        }
        let file: URL
        if directory.boolValue {
            let candidates = try FileManager.default.contentsOfDirectory(at: input,
                includingPropertiesForKeys: nil).filter { url in
                guard url.pathExtension == "json", let data = try? Data(contentsOf: url),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                return object["input_schema"] != nil && object["view"] != nil
            }.sorted { $0.path < $1.path }
            file = try select(candidates)
        } else { file = input }
        let object = try ToolDisplayWire.object(Data(contentsOf: file))
        guard object["input_schema"] is [String: Any],
              let view = object["view"] as? [String: Any],
              let recordSchema = view["record_schema"] as? [String: Any],
              let template = view["template"] as? [String: Any],
              let row = template["row"] as? [String: Any],
              let samples = object["samples"] as? [[String: Any]], !samples.isEmpty else {
            throw Failure("\(file.path): expected input_schema, view.record_schema, view.template.row and a nonempty samples array (occipital-check format)")
        }
        if let reads = view["reads"], (reads as? [Any])?.isEmpty != true {
            throw Failure("\(file.path): tool views must not declare reads")
        }
        for (index, sample) in samples.enumerated() {
            guard sample["input"] is [String: Any] else {
                throw Failure("\(file.path): sample \(index + 1) input must be an object")
            }
            for key in ["record", "completion"] where sample[key] != nil {
                guard sample[key] is [String: Any] else {
                    throw Failure("\(file.path): sample \(index + 1) \(key) must be an object when present")
                }
            }
        }
        print("TOOL_PREVIEW_INPUT \(file.path)")
        if template["page"] != nil || object["page"] != nil {
            print("TOOL_PREVIEW_NOTE Checker input exports rows only. Pass an FFI vector directory to preview both rows and pages.")
        }
        let name = (recordSchema["name"] as? String ?? file.deletingPathExtension().lastPathComponent)
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        return Document(name: name, row: row, recordSchema: recordSchema, samples: samples)
    }

    static func message(input: [String: Any], name: String, pin: String, index: Int,
                        now: UInt64, running: Bool = false, output: String? = nil) throws -> AgentTranscriptMessage {
        let arguments = try #require(ToolCallJSON.encode(input))
        var call: [String: Any] = [
            "name": name, "callId": "preview-\(index)", "callKey": "preview-\(index)",
            "schemaPin": pin, "input": input, "arguments": arguments, "argumentsTruncated": false,
            "phase": running ? "running" : "answered", "startedAtMs": now - 1_500,
            "isError": false, "outputBytes": output?.utf8.count ?? 2_048,
        ]
        if !running { call["finishedAtMs"] = now }
        if let output { call["content"] = output }
        return try #require(AgentTranscriptDecoder.decode(["messages": [[
            "role": "assistant", "messageId": "preview-\(index)", "ordinal": index,
            "blockSummaries": [name], "toolCalls": [call],
        ]]]).messages.first)
    }

    static func export(input: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: input.appendingPathComponent("version.json").path) {
            try await exportVectors(input: input, output: output)
        } else {
            try await exportChecker(input: input, output: output)
        }
    }

    static func exportChecker(input: URL, output: URL) async throws {
        let document = try load(input)
        let json = try #require(ToolCallJSON.encode(document.row))
        let digest = ToolDisplayCache.digest(json)
        _ = try #require(ToolRowTemplate.admit(json: json, digest: digest, version: PushAppDelegate.richUIVersion),
            "The phone refused view.template.row (check profile, catalog, dialect and reads)")
        let pin = "tp1:preview:\(digest):1"
        var base = ToolDisplayCache()
        _ = try base.mergeViews(JSONSerialization.data(withJSONObject: ["views": [pin: [
            "row": digest, "recordSchema": document.recordSchema,
        ]]]), requested: [pin])
        try base.insertTemplate(JSONSerialization.data(withJSONObject: ["template": document.row]), digest: digest)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var tiles: [Tile] = []
        for (offset, sample) in document.samples.enumerated() {
            let index = offset + 1
            let now = UInt64(Date().timeIntervalSince1970 * 1_000)
            let input = try #require(sample["input"] as? [String: Any])
            let message = try message(input: input, name: document.name, pin: pin, index: index, now: now)
            let entry = AlfonChatEntry.turn(message)
            let callKey = try #require(message.toolCalls.first?.callKey)
            let display = ToolDisplayStore(client: ToolDisplayFake(), harness: "preview", session: "preview")
            // Keep the record-free snapshot in the loading window while PNGs are drawn.
            var cache = base; cache.loadingWindowMs = 60_000
            display.restore(cache)
            let rows = ToolRowStore(); rows.zone = "UTC"; rows.textSize = "large"; rows.beginDraw(0)
            await rows.prepare([entry], width: contentWidth, display: display)
            let empty = try #require(rows.rows(for: entry, width: contentWidth)[0],
                "sample \(index): row evaluation or measurement failed; check the template's Slot rules")
            var states: [(String, ToolRowPrepared)] = [("without-record", empty)]
            if sample["record"] != nil {
                let reply = ToolCallRecordsReply.decode(["calls": [callKey: sample]])
                cache.mergeRecords(reply, requested: [callKey]); display.restore(cache)
                _ = await rows.fillChangedRecords(display: display)
                let filled = try #require(rows.rows(for: entry, width: contentWidth)[0])
                try #require(!filled.timing.fillFailed, "sample \(index): record fill failed or changed row height")
                states.append(("with-record", filled))
            }
            for (state, prepared) in states {
                var images: [UIImage] = []
                for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
                    let image = try draw(entry: entry, prepared: prepared, style: style)
                    let filename = "\(document.name)-sample-\(String(format: "%03d", index))-\(state)-\(appearance).png"
                    try save(image, to: output.appendingPathComponent(filename))
                    images.append(image)
                }
                try #require(images[0].pngData() != images[1].pngData(), "Light and dark renders must differ")
                let summary = String((ToolCallJSON.encode(input) ?? "").prefix(100))
                tiles.append(Tile(label: "Sample \(index) · \(state)\n\(summary)", light: images[0], dark: images[1]))
            }
        }
        try save(contactSheet(tiles), to: output.appendingPathComponent("\(document.name)-contact-sheet.png"))
    }

    static func draw(entry: AlfonChatEntry, prepared: ToolRowPrepared, style: UIUserInterfaceStyle,
                     contentSizeCategory: UIContentSizeCategory = .large,
                     inspect: (UIView) throws -> Void = { _ in }) throws -> UIImage {
        let row = ToolRowPreviewTranscriptView(entry: entry, width: width, prepared: [0: prepared], onSelect: { _ in })
        // Transcript cells inherit paper from the chat; a standalone snapshot
        // needs an explicit background so drawHierarchy does not flatten it to black.
        row.backgroundColor = AgentPagePalette.UIColors.paper
        let height = ceil(prepared.measurement.height + TranscriptRowView.verticalPadding * 2)
        row.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let image = try snapshot(row, style: style, contentSizeCategory: contentSizeCategory) {
            try #require(!ToolRowSamples.descendants(row, ToolTemplateRowView.self).isEmpty,
                "The transcript drew a fallback chip instead of the prepared template")
            try inspect(row)
        }
        try requirePaperCorner(image, traits: UITraitCollection(userInterfaceStyle: style))
        return image
    }

    static func snapshot(_ subject: UIView, style: UIUserInterfaceStyle, child: UIViewController? = nil,
                         contentSizeCategory: UIContentSizeCategory = .large,
                         inspect: () throws -> Void) throws -> UIImage {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        let frame = subject.frame
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(frame.height, 600))
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        if let child { controller.addChild(child) }
        controller.view.addSubview(subject)
        child?.didMove(toParent: controller)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.frame = window.bounds
        subject.autoresizingMask = []
        subject.frame = frame
        controller.view.setNeedsLayout()
        subject.setNeedsLayout()
        window.layoutIfNeeded(); controller.view.layoutIfNeeded(); subject.layoutIfNeeded()
        try inspect()
        var image: UIImage!
        var hierarchyDrawn = false
        subject.traitCollection.performAsCurrent {
            let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
            image = UIGraphicsImageRenderer(bounds: subject.bounds, format: format).image { context in
                AgentPagePalette.UIColors.paper.setFill(); context.fill(subject.bounds)
                hierarchyDrawn = subject.drawHierarchy(in: subject.bounds, afterScreenUpdates: true)
            }
        }
        try #require(hierarchyDrawn, "The attached preview hierarchy could not be drawn")
        try #require(image.cgImage?.width == 1_206, "Previews must be 402 pt at scale 3")
        return image
    }

    static func requirePaperCorner(_ image: UIImage, traits: UITraitCollection) throws {
        let corner = try #require(image.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { storage in
            let context = try #require(CGContext(data: storage.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        AgentPagePalette.UIColors.paper.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        for (actual, expected) in zip(bytes.prefix(3), [red, green, blue]) {
            try #require(abs(CGFloat(actual) / 255 - expected) < 0.02,
                "The preview PNG must retain the chat's paper background")
        }
    }

    static func contactSheet(_ tiles: [Tile]) -> UIImage {
        let labelHeight: CGFloat = 68
        let height = tiles.reduce(CGFloat.zero) { $0 + labelHeight + max($1.light.size.height, $1.dark.size.height) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width * 2, height: height), format: format).image { context in
            var y: CGFloat = 0
            for tile in tiles {
                let rowHeight = max(tile.light.size.height, tile.dark.size.height)
                for (column, image, style) in [(0, tile.light, UIUserInterfaceStyle.light), (1, tile.dark, .dark)] {
                    UITraitCollection(userInterfaceStyle: style).performAsCurrent {
                        let x = CGFloat(column) * width
                        AgentPagePalette.UIColors.paper.setFill()
                        context.fill(CGRect(x: x, y: y, width: width, height: labelHeight + rowHeight))
                        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
                        let label = (column == 0 ? "Light · " : "Dark · ") + tile.label
                        (label as NSString).draw(in: CGRect(x: x + 16, y: y + 8, width: width - 32, height: labelHeight - 16),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 12),
                                .foregroundColor: AgentPagePalette.UIColors.ink, .paragraphStyle: paragraph])
                        image.draw(at: CGPoint(x: x, y: y + labelHeight))
                    }
                }
                y += labelHeight + rowHeight
            }
        }
    }

    static func save(_ image: UIImage, to url: URL) throws {
        let data = try #require(image.pngData())
        try data.write(to: url, options: .atomic)
        print("TOOL_PREVIEW_PNG \(url.path)")
    }
}

private extension ToolTemplatePreview {
    static func prepareCatalogRow(_ name: String, tool: String) async throws -> (AlfonChatEntry, ToolRowPrepared) {
        let vector = try EngineFixtures.vector("template-\(name)-filled.json")
        let request = try vector.toolTemplate()
        let input = try #require(ToolCallJSON.decode(request.input) as? [String: Any])
        let call = try message(input: input, name: tool, pin: "tp1:preview", index: 1, now: 2_000)
        let measured = try #require(await ToolRowPreparer.shared.prepare(
            template: .init(digest: name, source: request.source, dialect: request.executionDialect),
            input: .init(input: request.input, inputTruncatedFields: request.truncatedFields,
                         view: request.view, nowMs: 0, zone: "UTC"),
            width: contentWidth, textSize: RichTextStyleTable.contentSizeCategory), "The library refused \(name)")
        return (.turn(call), .init(measurement: measured, timing: .init()))
    }

    static func requireNaturalLabelAndFollowingPath(in row: UIView) throws {
        let texts = ToolRowSamples.descendants(row, RichTextView.self).filter { $0.superview is ToolRowLeafView }
        let label = try #require(texts.first { $0.spec.text == "edit" })
        let container = try #require(label.superview?.superview)
        let path = try #require(texts.first { $0.superview?.superview === container && $0.spec.text == "Sources/App/Chat/SendProblem.swift" })
        try #require(label.spec.typography == .tool && label.spec.typography.bodyPointSize == 16)
        let wordWidth = RichTextMeasurer(typography: .tool).tw(label.spec.text, style: label.spec.style)
        try #require(label.bounds.width >= wordWidth, "The natural box must fit the entire word in its own style")
        try #require(label.spec.maxLines == 1 && label.measurement.lineCount == 1 && !label.measurement.isTruncated)
        try #require(path.convert(path.bounds, to: row).minX > label.convert(label.bounds, to: row).maxX)
    }

    static func exportCatalogRows(output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, tool, failed) in [("bash-row-one-line", "bash", true), ("edit-row-natural", "edit", false)] {
            let (entry, prepared) = try await prepareCatalogRow(name, tool: tool)
            try renderPair(name, output: output) { style in
                try draw(entry: entry, prepared: prepared, style: style) { row in
                    if failed {
                        let header = try #require(ToolRowSamples.descendants(row, ToolHeaderView.self).first)
                        let icon = try #require(header.subviews.compactMap { $0 as? UIImageView }.first)
                        try #require(icon.tintColor == RichTone.danger.ink)
                    } else {
                        try requireNaturalLabelAndFollowingPath(in: row)
                    }
                }
            }
        }
    }

    struct VectorCase {
        let source: String
        let dialect: String
        let input: [String: Any]
        let view: [String: Any]

        init(_ name: String, in folder: URL) throws {
            let url = folder.appendingPathComponent("template-\(name).json")
            let vector = try JSONDecoder().decode(EngineFixtures.Vector.self, from: Data(contentsOf: url))
            try #require(vector.entry == "occ_template_evaluate" && vector.status == 0, "Expected a successful template vector at \(url.path)")
            let request = try vector.toolTemplate()
            source = try #require(String(data: request.source, encoding: .utf8))
            dialect = request.executionDialect
            input = try #require(ToolCallJSON.decode(request.input) as? [String: Any])
            view = try #require(ToolCallJSON.decode(request.view) as? [String: Any])
        }

        func template(_ profile: String, source override: String? = nil) throws -> [String: Any] {
            let catalog = try #require(PushAppDelegate.richUIVersion?.toolCatalog)
            return [
                "schema": "occipital.template/1", "profile": profile, "executionDialect": dialect, "reads": [],
                "catalog": ["version": catalog.version, "digest": "sha256:\(catalog.digest)"], "source": override ?? source,
            ]
        }
    }

    struct RowCase {
        let vector: VectorCase
        let state: String
        let note: String
        var record: [String: Any]? = nil
        var source: String? = nil
        var running = false
        var text: String? = nil
    }

    static func exportVectors(input folder: URL, output: URL) async throws {
        let editWaiting = try VectorCase("edit-row-header-waiting", in: folder)
        let editFilled = try VectorCase("edit-row-header-filled", in: folder)
        let editPage = try VectorCase("edit-page-diff", in: folder)
        let bashRunning = try VectorCase("bash-row-preview-waiting", in: folder)
        let bashFailed = try VectorCase("bash-row-preview-filled", in: folder)
        let bashSuccess: [String: Any] = ["exitCode": 0, "tail": [
            ["text": "Running SendMovedTests"], ["text": "All tests passed", "tone": "muted"],
            ["text": "** TEST SUCCEEDED **"],
        ]]
        let editRecord = try #require(editFilled.view["record"] as? [String: Any])
        let failedRecord = try #require(bashFailed.view["record"] as? [String: Any])
        let rows: [(String, [RowCase])] = [
            ("edit", [
                RowCase(vector: editWaiting, state: "waiting", note: "`template-edit-row-header-waiting.json`."),
                RowCase(vector: editFilled, state: "filled", note: "`template-edit-row-header-filled.json`.",
                        record: editRecord, text: "+19 −2"),
                RowCase(vector: editFilled, state: "no-match", note: "Preview-only no-match record and badge branch on the pinned edit row.",
                        record: ["noMatch": true], source: try editNoMatchSource(editFilled.source), text: "No match"),
            ]),
            ("bash", [
                RowCase(vector: bashRunning, state: "running",
                        note: "`template-bash-row-preview-waiting.json`, with a running call and no record.", running: true),
                RowCase(vector: bashFailed, state: "exit-0", note: "Pinned bash row with a preview-only successful exit record and output tail.",
                        record: bashSuccess, text: "Exit 0"),
                RowCase(vector: bashFailed, state: "exit-65", note: "`template-bash-row-preview-filled.json`.",
                        record: failedRecord, text: "Exit 65"),
            ]),
        ]
        var index: [(String, String)] = []
        for (tool, states) in rows {
            var heights: Set<CGFloat> = []
            for state in states {
                let stem = "row-\(tool)-\(state.state)"
                heights.insert(try await exportRow(state, tool: tool, stem: stem, output: output))
                index.append((stem, state.note))
            }
            try #require(heights.count == 1, "\(tool) row height must stay the same across states")
        }
        let editStem = "page-edit-diff-marks-overflow"
        try await exportPage(editPage, detail: editDiffDetail(editPage), tool: "edit", stem: editStem, output: output)
        index.append((editStem, "`template-edit-page-diff.json` with preview-only marks and extra lines. The page is scrolled to the numbered changes and actual overflow notice."))
        let runningStem = "page-bash-running"
        try await exportPage(bashRunning, source: bashPageSource, running: true, tool: "bash", stem: runningStem, output: output)
        index.append((runningStem, "Preview-only page using the pinned bash input and the app’s Shells link."))
        let tail = try #require(failedRecord["tail"] as? [[String: Any]])
        let bashOutput = try tail.map { try #require($0["text"] as? String) }.joined(separator: "\n")
        let endedStem = "page-bash-ended"
        try await exportPage(bashFailed, source: bashPageSource, callOutput: bashOutput, tool: "bash", stem: endedStem, output: output)
        index.append((endedStem, "Same preview-only page, with output from the pinned exit-65 row and no Shells link."))

        let lines = index.map { stem, note in
            "- `\(stem)`: [Light](\(stem)-light.png) · [Dark](\(stem)-dark.png) — \(note)"
        }
        let markdown = (["# Tool template previews", "", "Rendered at 402 pt (3×) from `\(folder.lastPathComponent)`.", ""]
            + lines + [""]).joined(separator: "\n")
        try markdown.write(to: output.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    }

    static func editNoMatchSource(_ source: String) throws -> String {
        let badge = try #require(source.split(separator: "\n").first { $0.hasPrefix("<Badge ") })
        let branch = #"{view.record.noMatch == true ? <Badge tone="danger" text="No match" /> : \#(badge)}"#
        return source.replacingOccurrences(of: badge, with: branch)
    }

    static let bashPageSource = #"""
        <ToolText font="serif" size="large" text="Command" />
        <ToolText font="mono" text={input.command} />
        {view.output == null ? null : <ToolText font="serif" size="large" text="Output" />}
        {view.output == null ? null : <ToolText font="mono" text={view.output} />}
        """#

    static func editDiffDetail(_ vector: VectorCase) throws -> [String: Any] {
        let detail = try #require(vector.view["detail"] as? [String: Any])
        var hunks = try #require(detail["hunks"] as? [[String: Any]])
        var numbered = try #require(hunks.first?["lines"] as? [[String: Any]])
        let added = try #require(numbered.firstIndex { $0["kind"] as? String == "add" })
        let text = try #require(numbered[added]["text"] as? String)
        let mark = try #require(text.range(of: "await"))
        numbered[added]["marks"] = [["start": text[..<mark.lowerBound].unicodeScalars.count,
                                    "end": text[..<mark.upperBound].unicodeScalars.count]]
        hunks[0]["lines"] = numbered
        let last = hunks.count - 1
        var final = try #require(hunks[last]["lines"] as? [[String: Any]])
        let count = try hunks.reduce(0) { sum, hunk in sum + (try #require(hunk["lines"] as? [[String: Any]])).count }
        try #require(count <= 2_000, "Expected a Diff vector with at most 2,000 lines before adding overflow")
        // Keep the original hunks near the cap so one viewport can show both the marked change and the overflow line.
        let context = ["kind": "context", "text": "// Unchanged context"]
        let leading = ["lines": Array(repeating: context, count: 2_000 - count)]
        final += Array(repeating: context, count: 3)
        hunks[last]["lines"] = final
        return ["hunks": [leading] + hunks]
    }
}

private extension ToolTemplatePreview {
    static func exportRow(_ state: RowCase, tool: String, stem: String, output: URL) async throws -> CGFloat {
        let template = try state.vector.template("tool_row", source: state.source)
        let digest = ToolDisplayCache.digest(try #require(ToolCallJSON.encode(template)))
        let pin = "tp1:preview:\(digest):1"
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(JSONSerialization.data(withJSONObject: ["views": [pin: [
            "row": digest, "recordSchema": ["name": tool, "revision": 1, "fields": [:]],
        ]]]), requested: [pin])
        try cache.insertTemplate(JSONSerialization.data(withJSONObject: ["template": template]), digest: digest)
        cache.loadingWindowMs = 60_000
        let now = UInt64(Date().timeIntervalSince1970 * 1_000)
        let message = try message(input: state.vector.input, name: tool, pin: pin, index: 1, now: now, running: state.running)
        let entry = AlfonChatEntry.turn(message)
        let display = ToolDisplayStore(client: ToolDisplayFake(), harness: "preview", session: "preview")
        display.restore(cache)
        let rows = ToolRowStore(); rows.zone = "UTC"; rows.textSize = "large"; rows.beginDraw(0)
        await rows.prepare([entry], width: contentWidth, display: display)
        if let record = state.record {
            let key = try #require(message.toolCalls.first?.callKey)
            let reply = ToolCallRecordsReply.decode(["calls": [key: ["record": record]]])
            cache.mergeRecords(reply, requested: [key]); display.restore(cache)
            _ = await rows.fillChangedRecords(display: display)
        }
        let prepared = try #require(rows.rows(for: entry, width: contentWidth)[0], "\(stem): template fell back to a chip")
        try #require(!prepared.timing.fillFailed, "\(stem): Slot fill failed or changed row height")
        try renderPair(stem, output: output) { style in
            try draw(entry: entry, prepared: prepared, style: style) { row in
                let slots = ToolRowSamples.descendants(row, ToolSlotView.self)
                try #require(slots.count == (tool == "edit" ? 1 : 2))
                let look: ToolSlotTiming.Look = state.record != nil ? .filled : (state.running ? .notKept : .loading)
                try #require(slots.allSatisfy { $0.look == look }, "\(stem): unexpected Slot state")
                if let expectedText = state.text {
                    let rich = ToolRowSamples.descendants(row, RichTextView.self).map(\.spec.text)
                    let labels = ToolRowSamples.descendants(row, UILabel.self).compactMap(\.text)
                    try #require((rich + labels).contains(expectedText), "\(stem): missing \(expectedText)")
                }
            }
        }
        return prepared.measurement.height
    }

    static func exportPage(_ vector: VectorCase, detail: [String: Any]? = nil, source: String? = nil,
                           running: Bool = false, callOutput: String? = nil, tool: String,
                           stem: String, output: URL) async throws {
        let json = try #require(ToolCallJSON.encode(try vector.template("tool_page", source: source)))
        let digest = ToolDisplayCache.digest(json)
        let template = try #require(ToolRowTemplate.admit(json: json, digest: digest,
            version: PushAppDelegate.richUIVersion, profile: .page))
        let message = try message(input: vector.input, name: tool, pin: "tp1:preview:\(digest):1", index: 1,
                                  now: 2_000, running: running, output: callOutput)
        let call = try #require(message.toolCalls.first)
        let key = try #require(call.callKey)
        let detailReply = detail.map { ToolCallDetailReply.decode(["detail": $0], callKey: key) }
        let input = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, detail: detailReply, nowMs: 2_000, zone: "UTC"))
        let pageWidth = width - 40
        // The overflow fixture evaluates thousands of lines on a simulator shared with other runs.
        let preparer = ToolRowPreparer(budget: .seconds(5))
        guard case .content(let measurement)? = await preparer.preparePage(
            template: template, input: input, width: pageWidth, textSize: "large") else {
            throw Failure("\(stem): page evaluation or measurement failed")
        }
        try renderPair(stem, output: output) { style in
            let page = ToolPageViewController(call: call, wholeCall: call, records: .init(), measurement: measurement,
                context: .init(), contentWidth: pageWidth, display: nil,
                loadWholeCall: { nil }, loadDetail: { nil }, prepare: { _, _, _, _, _ in nil },
                openShells: tool == "bash" ? {} : nil)
            let navigation = UINavigationController(rootViewController: page)
            let view = try #require(navigation.view)
            view.frame = CGRect(x: 0, y: 0, width: width, height: 320)
            return try snapshot(view, style: style, child: navigation) {
                try #require(page.shellsLink.isHidden == !running, "\(stem): unexpected Shells link state")
                if detail != nil {
                    try positionDiff(page)
                } else if let callOutput {
                    let texts = ToolRowSamples.descendants(page.view, RichTextView.self).map(\.spec.text)
                    try #require(texts.contains(callOutput), "\(stem): ended page is missing its output (draws: \(texts))")
                }
            }
        }
    }

    static func positionDiff(_ page: ToolPageViewController) throws {
        page.view.layoutIfNeeded()
        let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
        try #require(scroll.bounds.height > 0, "The Diff page has no viewport (page: \(page.view.frame), safe area: \(page.view.safeAreaLayoutGuide.layoutFrame), scroll: \(scroll.frame))")
        let diff = try #require(ToolRowSamples.descendants(scroll, ToolDiffView.self).first)
        let lastHunk = try #require(diff.subviews.compactMap { $0 as? UIScrollView }.last)
        let bottom = lastHunk.convert(lastHunk.bounds, to: scroll).maxY
        scroll.contentOffset.y = max(-scroll.adjustedContentInset.top, bottom + 20 - scroll.bounds.height)
        scroll.layoutIfNeeded()
        let visible = ToolRowSamples.descendants(diff, UILabel.self).filter {
            scroll.bounds.contains($0.convert($0.bounds, to: scroll))
        }
        try #require(visible.filter { $0.text == "12" && $0.textAlignment == .right }.count == 2,
                     "The Diff snapshot must contain both line-number columns")
        try #require(visible.contains { $0.text == "3 more lines not shown" }, "The Diff snapshot must contain the overflow line")
        let marked = try #require(visible.first { $0.text?.contains(".await") == true }?.attributedText)
        let mark = (marked.string as NSString).range(of: "await")
        try #require(mark.location != NSNotFound)
        try #require(marked.attribute(.backgroundColor, at: mark.location, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.amberWash,
                     "The added line must show its mark")
    }

    static func renderPair(_ stem: String, output: URL, draw: (UIUserInterfaceStyle) throws -> UIImage) throws {
        let light = try draw(.light), dark = try draw(.dark)
        try #require(light.pngData() != dark.pngData(), "\(stem): light and dark previews must differ")
        try save(light, to: output.appendingPathComponent("\(stem)-light.png"))
        try save(dark, to: output.appendingPathComponent("\(stem)-dark.png"))
    }
}
