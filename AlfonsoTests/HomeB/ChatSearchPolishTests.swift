import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct ChatSearchPolishTests {
    private static let route = DetailsRoute(
        computerKey: nil, harness: "opencode2", session: "search-polish", runner: "thalamus-harness",
        agentName: "OC2TEST", tint: .neutral)

    private static let reply = "`src/trigger.rs` was not found.\n\n**Next step:** check the module path before trying again."

    /// The found reply below work that a hit's page leaves out.
    private static func chat() -> ChatListComputer {
        ChatListComputer([
            .person("Can you find the trigger?", message: 2, id: "question"), .call("read", message: 3),
            .thinking("Checking the path.", message: 4), .passage(" \n ", message: 5), .passage(reply, message: 6),
            .passage("What came later", message: 7), .chat(isWorking: false),
        ])
    }

    @Test func snippetStripsInlineMarkdownWithoutMovingUnicodeMatches() {
        let hit = ChatHistorySearchTestsHelpers.hit(
            snippet: "é 🐈 `src/trigger.rs` was **not found**; [details](https://example.com)",
            ranges: [[13, 20], [31, 40]])
        let text = ChatSearchResultRow.highlighted(hit)
        #expect(text.string == "é 🐈 src/trigger.rs was not found; details")
        var highlighted: [String] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { highlighted.append((text.string as NSString).substring(with: range)) }
        }
        #expect(highlighted == ["trigger", "not found"])
    }

    @Test func emptyStepsSectionHasZeroHeight() {
        let card = SessionStepsCard(steps: [], reasons: [:])
        let size = card.sizeThatFits(CGSize(width: 366, height: 1_000))
        #expect(size.height == 0)
    }

    private final class Pages: HomePageProviding {
        let chat: AlfonChatViewController
        init(client: MagicContextFakeClient) {
            chat = AlfonChatViewController(agentLabel: "OC2TEST", session: "search-polish",
                client: client, harness: "pi", levelWiring: .fixture(),
                store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                outbox: .scratch())
        }
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { chat }
    }

    private func titleHome(name: String) async throws -> (HomeViewController, Pages) {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(try ChatSearchSamples.reply("session_data.read/token-breakdown-provider.json"))])
        client.script(.sessionTranscriptPage, [.reply(Data(#"{"messages":[{"ordinal":1,"messageId":"one","role":"assistant","text":"The chat is ready to search."}]}"#.utf8))])
        let pages = Pages(client: client)
        await pages.chat.searchAvailability.read(client: client, runner: "pi", harness: "pi", session: "search-polish")
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        home.setFleet([DockItem(agentID: "a", displayName: name, avatar: nil, waitingCount: 0, isBlocking: false)],
                      focusedID: "a", mainAgentID: "a")
        home.revealChat(animated: false)
        home.setAttention(count: 1, showsBell: true)
        home.view.layoutIfNeeded()
        return (home, pages)
    }

    @Test func sevenLetterTitleFitsWithThreeRightButtonsBeforeTruncating() async throws {
        let (home, pages) = try await titleHome(name: "OC2TEST")
        defer { withExtendedLifetime(pages) {} }
        let button = home.agentTitleButton
        let label = try #require(button.titleLabel)
        let natural = ("OC2TEST" as NSString).size(withAttributes: [.font: label.font!]).width
        #expect(button.frame.width >= ceil(natural) + 32)
        let group = try #require(home.searchButton.superview)
        #expect(group.subviews.compactMap { $0 as? UIButton }.filter { !$0.isHidden }.count == 3)
        let controls = group.convert(group.bounds, to: home.view)
        #expect(button.frame.minX >= 68)
        #expect(button.frame.maxX + 8 <= controls.minX)
        #expect(button.frame.midX < home.view.bounds.midX)
        #expect(button.frame.height == 44)

        home.setFleet([DockItem(agentID: "a", displayName: "A", avatar: nil, waitingCount: 0, isBlocking: false)],
                      focusedID: "a", mainAgentID: "a")
        home.view.layoutIfNeeded()
        #expect(button.frame.midX == home.view.bounds.midX)
    }

    @Test func readViewUsesMarkdownAndNoRowWideHighlight() throws {
        let root = TestFolders.repository
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Chat/ChatSearchRows.swift"), encoding: .utf8)
        #expect(source.contains("Content(rows: reader.rows"))
        #expect(source.contains("body.render(text: message.text)"))
        #expect(source.contains("fill: message.isFromUser ? PaperPalette.bubble : PaperPalette.card"))
        #expect(source.contains("selected ? .init(width: 2, color: AgentPagePalette.UIColors.ink.withAlphaComponent(0.5)) : .hairline"))
        let details = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent("Alfonso/SessionDiagnostics/DetailsScreen.swift"))
        #expect(details.contains("if !content.steps.isEmpty {\n                gap(22)\n                section(\"Steps\")"))
    }

    @Test func lightAndDarkPolishRenders() async throws {
        let searchClient = MagicContextFakeClient()
        searchClient.script(.contextSearch, [.reply(try JSONSerialization.data(withJSONObject: ["hits": [[
            "session": ["runner": "thalamus-harness", "harness": "opencode2", "session": "search-polish"],
            "message_id": "hit", "role": "assistant", "source": "message",
            "snippet": "`src/trigger.rs` was **not found**.", "match_ranges": [[5, 12]],
        ]]]))])
        let search = ChatHistorySearch(client: searchClient, runner: "thalamus-harness", harness: "opencode2",
                                       session: "search-polish", availability: ChatSearchAvailability())
        await search.search("trigger")
        #expect(search.hits.count == 1)

        let detailsClient = MagicContextFakeClient()
        detailsClient.script(.usageCacheSteps, [.reply(Data(#"{"harness":"opencode2","session":"search-polish","steps":[],"earlier_steps":false,"undated_steps":0}"#.utf8))])
        detailsClient.script(.usageStepsRead, [.reply(Data(#"{"rows":[],"next":null,"through":"c0000110"}"#.utf8))])
        detailsClient.script(.sessionDataRead, [.reply(try ChatSearchSamples.reply("session_data.read/token-breakdown-unmanaged.json"))])
        let steps = SessionCacheSteps(client: detailsClient, harness: "opencode2", session: "search-polish",
                                      sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        let context = SessionContextReads(client: detailsClient, runner: "thalamus-harness", harness: "opencode2", session: "search-polish")
        let following = Task { await steps.run() }
        let reading = Task { await context.run() }
        defer { following.cancel(); reading.cancel() }
        for _ in 0..<400 {
            if steps.state == .ready && context.breakdown != .loading { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(steps.state == .ready && steps.steps.isEmpty)
        #expect(context.breakdown != .loading)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let reader = ChatSearchAnchorReader(client: Self.chat(), harness: "opencode2", session: "search-polish", messageID: "m6")
            try await draw(ChatSearchAnchorScreen(reader: reader, agentName: "OC2TEST", openNewest: {}),
                           name: "read-view-\(suffix)", style: style) { reader.rows.count == 3 }
            #expect(reader.rows.map(\.message.text) == ["Can you find the trigger?", Self.reply, "What came later"])
            try await draw(ChatHistorySearchScreen(search: search, agentName: "OC2TEST", openNewest: {}, initialQuery: "trigger"),
                           name: "snippet-\(suffix)", style: style)
            try await draw(DetailsScreen(route: Self.route, steps: steps, context: context),
                           name: "empty-steps-\(suffix)", style: style)
            let (home, pages) = try await titleHome(name: "OC2TEST")
            try await draw(home, name: "title-\(suffix)", style: style)
            withExtendedLifetime(pages) {}
        }
    }

    private func draw(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle,
                      once isReady: @MainActor () -> Bool = { true }) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        _ = await WatchTestSupport.eventually(isReady)
        try await Task.sleep(for: .seconds(1))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000)
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
