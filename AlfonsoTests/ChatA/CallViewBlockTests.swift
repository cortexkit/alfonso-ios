import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The page of a call that its tool's module sent no page for, drawn from the
/// parts that the library shared with the other apps gives.
@MainActor
@Suite(.serialized)
struct CallViewBlockTests {
    private static let submitted = #"""
    {"show":"view","view":{
      "head":{"icon":"work","title":"Submitted the result","outcome":{"label":"Completed","tone":"muted","running":false}},
      "parts":[
        {"kind":"facts","facts":[{"text":"Confidence 92"},{"text":"No commit"}]},
        {"kind":"caption","label":"Notes","facts":["3 notes"]},
        {"kind":"words","text":"Report: `docs/audits/unnecessary-tests.md`. It contains 13 findings and estimates 128–141 fewer lines in the default suites if all recommendations are taken."},
        {"kind":"words","text":"1. The quiet regression can likely skip 53,760 unrelated sample rows without losing its assertion."},
        {"kind":"words","text":"2. Keep the 14 outcome cases, but run the common failure path only **once per exit status** to avoid 11 full fake deploys."},
        {"kind":"caption","label":"Changed files","facts":[]},
        {"kind":"rows","rows":[{"label":"unnecessary-tests.md","detail":"docs/audits"}]},
        {"kind":"caption","label":"Least confident","facts":[]},
        {"kind":"words","text":"docs/audits/unnecessary-tests.md · The history test carries a second read meter\n\nThe shared meter executes `run()` directly where the local meter executes `all()`; confirm identical metadata in a focused run after the release."}
      ]}}
    """#

    private static let parts = #"""
    {"show":"view","view":{
      "head":{"icon":"search","title":"Who calls it","beside":"src/orders.rs","outcome":{"label":"Failed","tone":"danger","running":false}},
      "action":{"label":"Open the work","opens":{"kind":"work","id":"wi_0123456789abcdef"}},
      "parts":[
        {"kind":"parties","from":{"name":"Ada","agent":"agent_ada"},"to":[{"name":"Birch"}],"note":"Low urgency: waits until Birch is free"},
        {"kind":"table","refusal":{"title":"The computer refused it","detail":"The folder is outside the project."},
         "rows":[{"name":"Symbol","text":"place_order"},{"name":"File","text":"src/orders.rs","code":"rs"}]},
        {"kind":"state","state":"running","words":"Running since 17:26."},
        {"kind":"hint","style":"info","text":"The list ends here because the search reached its limit."},
        {"kind":"lines","path":"src/orders.rs","first":41,"lines":["fn place_order(cart: &Cart) {","    charge(cart);","}"],"more":"120 more lines"},
        {"kind":"matches","files":[{"path":"src/cart.rs","lines":[{"number":7,"text":"use crate::place_order;","spans":[[11,22]]}]}]},
        {"kind":"sourceMatches","sources":[{"icon":"message","name":"Message 120","detail":"24 December","lines":[{"text":"The order goes out once the card has been charged.","spans":[]}]}]},
        {"kind":"changes","changes":[{"path":"src/orders.rs","hunks":[{"title":"","numbered":true,"plain":[],
          "lines":[{"change":"same","old":41,"new":41,"text":"fn place_order(cart: &Cart) {"},
                   {"change":"removed","old":42,"text":"    charge(cart);"},{"change":"added","new":42,"text":"    charge(cart)?;","marks":[[16,17]]}]}]}]},
        {"kind":"caption","label":"Output","facts":["60 lines"],"copies":"OUTPUT"},
        {"kind":"output","text":"OUTPUT","fold":{"head":17,"tail":7},"format":"literal"},
        {"kind":"hologram","plain":"A part of a later library."}
      ]}}
    """#

    private func view(_ text: String) throws -> CallView {
        let output = (1...60).map { "line \($0)" }.joined(separator: "\\n")
        let json = try #require(RichJSON.parse(text.replacingOccurrences(of: "OUTPUT", with: output)))
        return try #require(CallView(shown: json))
    }

    private func words(_ blocks: [(part: RichJSON, block: ToolPageBlock)]) -> [String] {
        blocks.flatMap { $0.block.elements }.compactMap { placed in
            switch placed.element {
            case .text(let spec): spec.text
            case .markdown(let text): text
            case .source(let source): source.text
            default: nil
            }
        }
    }

    @Test func aSubmittedResultReadsAsAReport() async throws {
        let view = try view(Self.submitted)
        #expect(view.title == "Submitted the result")
        let shown = words(view.blocks(width: 362, page: .init(), open: []))
        #expect(shown.contains("Confidence 92 · No commit") && shown.contains("Completed"))
        #expect(shown.contains { $0.hasPrefix("1. The quiet regression") })
        #expect(!shown.contains { $0.contains("{") || $0.contains("\"") }, "raw arguments on the page")
        try await draw(view, as: "submit_result")
    }

    @Test func everyKindOfPartHasItsWords() async throws {
        let view = try view(Self.parts)
        let blocks = view.blocks(width: 362, page: .init(), open: ["wi_0123456789abcdef"])
        // The head, eleven parts and the button.
        #expect(blocks.count == 13)
        #expect(blocks.allSatisfy { $0.block.height > 0 })
        let shown = words(blocks)
        for expected in ["Failed", "Birch", "place_order", "Running since 17:26.", "120 more lines", "Message 120",
                         "A part of a later library.", "36 more lines"] {
            #expect(shown.contains(expected), "\(expected)")
        }
        // Nothing overlaps: each element stands inside its block.
        for (part, block) in blocks {
            #expect(block.elements.allSatisfy { $0.frame.minY >= 0 && $0.frame.maxY <= block.height + 0.5 && $0.frame.maxX <= 362.5 },
                    "\(part["kind"]?.string ?? "head")")
        }
        #expect(view.blocks(width: 362, page: .init(), open: []).count == 12, "a button that opens nothing here")
        try await draw(view, as: "parts")
    }

    @Test func aFoldedOutputOpensUp() throws {
        let view = try view(Self.parts)
        var page = ToolPageLayout()
        let folded = words(view.blocks(width: 362, page: page, open: []))
        #expect(!folded.contains { $0.contains("line 30") })
        page.expanded = ["/parts/9"]
        #expect(words(view.blocks(width: 362, page: page, open: [])).contains { $0.contains("line 30") })
    }

    /// The library gets the whole call, what the tool's module recorded of it and the names
    /// that this phone knows, and the sheet shows its page under its heading.
    @Test func aCallWithoutItsModulesPageOpensAsTheLibraryDescribesIt() async throws {
        var row = AgentToolCall(name: "submit_result", argumentsJSON: #"{"confidence":92"#, argumentsTruncated: true, outputBytes: 2, index: 0)
        row.callKey = "key-1"
        row.messageOrdinal = 4
        var whole = row
        whole.argumentsJSON = #"{"confidence":92,"notes":["All done."]}"#
        whole.argumentsTruncated = false
        whole.output = "ok"
        let client = ToolDisplayFake()
        let chat = AlfonChatViewController(agentLabel: "Birch", session: "ses", sender: LiveAlfonChatSender(client: client, session: "ses"),
            client: client, harness: "broca", levelWiring: .fixture(), copies: .scratch, isForeground: { false })
        chat.toolPageWholeCall = { _ in whole }
        var asked: CallViewInput?
        chat.callViewShown = { asked = $0; return Self.submitted }
        var opened: ToolCallDetailViewController?
        chat.toolPagePresent = { if case .sheet(let page) = $0 { opened = page } }

        await chat.openToolCall(row)
        let page = try #require(opened)
        page.loadViewIfNeeded()
        for _ in 0..<100 where page.title != "Submitted the result" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.title == "Submitted the result")
        let input = try #require((asked?.json).flatMap(ToolCallJSON.decode) as? [String: Any])
        #expect((input["input"] as? [String: Any])?["text"] as? String == whole.argumentsJSON)
        #expect((input["input"] as? [String: Any])?["shortened"] as? Bool == false)
        #expect(input["tool"] as? String == "submit_result" && input["status"] as? String == "completed")
    }

    @Test func theLibraryHearsHowACallStands() throws {
        var call = AgentToolCall(name: "peer_send", argumentsJSON: "{}", argumentsTruncated: false, outputBytes: nil, index: 0)
        call.callKey = "key"
        call.startedAtMs = 1_000
        func read(_ call: AgentToolCall, running: Bool = false) throws -> [String: Any] {
            let records = ToolCallRecordsReply(calls: ["key": .init(record: #"{"outcome":"held"}"#, completion: nil, hasDetail: false)])
            let zone = try #require(TimeZone(secondsFromGMT: 3_600))
            let input = try #require(CallViewInput(call: call, whole: nil, records: records, isRunning: running,
                author: (id: "agent_ada", name: "Ada"), names: ["agent_birch": "Birch"],
                now: Date(timeIntervalSince1970: 100), zone: zone))
            return try #require(ToolCallJSON.decode(input.json) as? [String: Any])
        }
        let running = try read(call, running: true)
        #expect(running["runs"] as? Bool == true && running["status"] == nil && running["output"] == nil)
        #expect(running["zone"] as? [String: Int] == ["now": 60, "at": 60] && running["now"] as? Int == 100_000)
        #expect(running["authorId"] as? String == "agent_ada" && (running["names"] as? [String: String])?["agent_birch"] == "Birch")
        #expect((running["record"] as? [String: Any])?["outcome"] as? String == "held")

        call.output = "no such Fonso"
        call.resultIsError = true
        let failed = try read(call)
        #expect(failed["isError"] as? Bool == true && failed["status"] == nil)
        call.resultIsError = nil
        call.unanswered = "interrupted"
        #expect(try read(call)["unanswered"] as? String == "interrupted")
    }

    private func draw(_ view: CallView, as name: String) async throws {
        guard let folder = try TestRenders.folder("call-views") else { return }
        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            var context = ToolComponentContext()
            context.profile = .page
            context.workItemAction = { _ in {} }
            let measured = await ToolRowPreparer.shared.prepare(view, width: 362, page: context.pageLayout(category: .large))
            let sheet = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: measured.height + 40))
            sheet.overrideUserInterfaceStyle = style
            sheet.backgroundColor = AgentPagePalette.UIColors.paper
            for (index, node) in measured.nodes.enumerated() {
                let block = ToolTemplateRowView.make(node, context: context, path: [index])
                block.frame = node.frame.offsetBy(dx: 20, dy: 20)
                sheet.addSubview(block)
            }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = sheet.bounds
            window.overrideUserInterfaceStyle = style
            window.addSubview(sheet)
            window.isHidden = false
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(300))
            let picture = UIGraphicsImageRenderer(bounds: sheet.bounds).image { _ in
                sheet.drawHierarchy(in: sheet.bounds, afterScreenUpdates: true)
            }
            try picture.pngData()?.write(to: folder.appendingPathComponent("\(name)-\(appearance).png"))
        }
    }
}
