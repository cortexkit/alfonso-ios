import Testing
import UIKit
@testable import Alfonso

/// A call of every tool that the shared library describes, with what it
/// answered for it. All three apps draw the same samples.
@MainActor
@Suite(.serialized)
struct CallViewSampleTests {
    nonisolated static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/call-view-pretag")
    /// The library leaves these to the module's page, or has nothing to say yet.
    nonisolated static let notDescribed: Set<String> = ["page-of-the-module.json", "plain-nothing-held.json", "read-still-being-read.json"]
    nonisolated static let tools: [String] = ["", "more/"].flatMap { sub in
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(sub).path)) ?? [])
            .filter { $0.hasSuffix(".json") && !notDescribed.contains($0) }.map { sub + $0.dropLast(5) }.sorted()
    }

    private func sample(_ tool: String) throws -> (call: RichJSON, view: CallView) {
        let text = try String(contentsOf: Self.folder.appendingPathComponent("\(tool).json"), encoding: .utf8)
        let sample = try #require(RichJSON.parse(text))
        return (try #require(sample["call"]), try #require(sample["shown"].flatMap(CallView.init(shown:))))
    }

    @Test func thereIsASampleOfEachTool() {
        #expect(Self.tools.count >= 46)
    }

    /// The library in this app answers each sample's call as the sample says.
    @Test(arguments: tools + ["more/plain-nothing-held", "more/read-still-being-read", "more/page-of-the-module"])
    func theLibraryAnswersAsTheSampleSays(_ tool: String) async throws {
        let text = try String(contentsOf: Self.folder.appendingPathComponent("\(tool).json"), encoding: .utf8)
        let sample = try #require(ToolCallJSON.decode(text) as? [String: Any])
        let call = try #require(sample["call"].flatMap(ToolCallJSON.encode))
        let answer = try #require(await CallViewReader.shared.shown(call).flatMap(ToolCallJSON.decode) as? NSDictionary)
        #expect(answer == sample["shown"] as? NSDictionary)
    }

    /// Every part of every sample draws something, inside its own block, and
    /// no word that the library gave is left out.
    @Test(arguments: tools)
    func everyPartOfASampleIsDrawn(_ tool: String) throws {
        let (_, view) = try sample(tool)
        for width in [320.0, 362, 700] as [CGFloat] {
            var page = ToolPageLayout()
            page.expanded = Set((0..<40).map { "/parts/\($0)" })
            let blocks = view.blocks(width: width, page: page, open: view.opens)
            let parts = try #require(view.json["parts"]?.array)
            let drawn = blocks.map(\.part)
            for part in parts { #expect(drawn.contains(part), "\(part["kind"]?.string ?? "?") draws nothing") }
            for (part, block) in blocks {
                #expect(block.elements.allSatisfy { $0.frame.minX >= 0 && $0.frame.minY >= 0 && $0.frame.maxY <= block.height + 0.5
                    && $0.frame.maxX <= width + 1.5 }, "\(part["kind"]?.string ?? "head") leaves its block")
            }
        }
    }

    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("call-samples") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for tool in Self.tools {
            let (_, view) = try sample(tool)
            var context = ToolComponentContext()
            context.profile = .page
            context.workItemAction = { _ in {} }
            let measured = await ToolRowPreparer.shared.prepare(view, width: 362, page: context.pageLayout(category: .large))
            let title = UILabel(frame: CGRect(x: 20, y: 12, width: 362, height: 30))
            title.text = view.title
            title.font = .systemFont(ofSize: 20, weight: .semibold)
            let sheet = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: measured.height + 76))
            sheet.backgroundColor = AgentPagePalette.UIColors.paper
            sheet.addSubview(title)
            for (index, node) in measured.nodes.enumerated() {
                let block = ToolTemplateRowView.make(node, context: context, path: [index])
                block.frame = node.frame.offsetBy(dx: 20, dy: 56)
                sheet.addSubview(block)
            }
            let window = UIWindow(windowScene: scene)
            window.frame = sheet.bounds
            window.addSubview(sheet)
            window.isHidden = false
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(120))
            let picture = UIGraphicsImageRenderer(bounds: sheet.bounds).image { _ in
                sheet.drawHierarchy(in: sheet.bounds, afterScreenUpdates: true)
            }
            try picture.pngData()?.write(to: folder.appendingPathComponent(tool.replacingOccurrences(of: "/", with: "-") + ".png"))
        }
    }
}
