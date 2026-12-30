import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct ChatHistorySearchRenderTests {
    final class Pages: HomePageProviding {
        let chat: AlfonChatViewController
        init(client: any ManagementClient) {
            chat = AlfonChatViewController(agentLabel: "Alfonso", session: "search-render",
                client: client, harness: "pi", levelWiring: .fixture(),
                store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                outbox: .scratch())
        }
        func chatController(for agentID: String) -> UIViewController { chat }
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
    }

    @Test func lightAndDarkReviewScreens() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(try ChatSearchSamples.reply("session_data.read/token-breakdown-provider.json"))])
        client.script(.sessionTranscriptPage, [.reply(Data(#"{"messages":[{"ordinal":1,"messageId":"one","role":"assistant","text":"The chat is ready to search."}]}"#.utf8))])
        let pages = Pages(client: client)
        await pages.chat.searchAvailability.read(client: client, runner: "pi", harness: "pi", session: "search-render")
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        home.setFleet([DockItem(agentID: "a", displayName: "Alfonso", avatar: nil, waitingCount: 0, isBlocking: false)], focusedID: "a", mainAgentID: "a")
        #expect(home.searchButton.isHidden)
        home.revealChat(animated: false)

        let searchClient = MagicContextFakeClient()
        var response = try #require(ChatSearchSamples.object("mc-app-read-samples-v2/context.search/hits.json")["response"] as? [String: Any])
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        response["hits"] = [
            ["message_id": "m1", "role": "assistant", "at_ms": now - 3_600_000,
             "snippet": "I kept the lighthouse notes beside the harbour sketches.", "match_ranges": [[11, 21]]],
            ["message_id": "m2", "role": "user", "at_ms": now - 86_400_000,
             "snippet": "Can we keep the lighthouse a little warmer in the evening?", "match_ranges": [[16, 26]]],
        ].map { hit -> [String: Any] in
            var hit = hit
            hit["session"] = ["runner": "pi", "harness": "pi", "session": "s"]
            hit["source"] = "message"
            return hit
        }
        searchClient.script(.contextSearch, [.reply(try JSONSerialization.data(withJSONObject: response))])
        let search = ChatHistorySearch(client: searchClient, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
        await search.search("lighthouse")
        let hit = try #require(search.hits.first)
        let fullText = "I kept the lighthouse notes beside the harbour sketches.\n\nThe tower can stay a warm cream, with a soft amber glow through its windows. A narrow path curves down toward the water.\n\nFor the evening scene, the light sweeps across the harbour without hiding the small boats near the shore."
        let emptyClient = MagicContextFakeClient()
        emptyClient.script(.contextSearch, [.reply(try ChatSearchSamples.reply("context.search/no-hits.json"))])
        let empty = ChatHistorySearch(client: emptyClient, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
        await empty.search("unmatched")
        var gaps: [ChatHistorySearch] = []
        for (name, session) in [("hits", "s-hits"), ("no-hits", "s-hits")] {
            let url = TestFolders.fixtures.appendingPathComponent("mc-app-read-search-messages-lost-v1-pretag/\(name).json")
            let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let lost = MagicContextFakeClient()
            lost.script(.contextSearch, [.reply(try JSONSerialization.data(withJSONObject: #require(sample["response"])))])
            let search = ChatHistorySearch(client: lost, runner: "thalamus-harness", harness: "opencode2", session: session, availability: ChatSearchAvailability())
            await search.search("lantern")
            gaps.append(search)
        }

        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try await draw(home, name: "magnifier-\(suffix)", style: style)
            #expect(!home.searchButton.isHidden)
            try checkSearchChrome(home)
            home.setAttention(count: 2, showsBell: true)
            home.view.layoutIfNeeded()
            try checkSearchChrome(home)
            home.setFleet([DockItem(agentID: "a", displayName: "Alfonso the Thoughtful", avatar: nil, waitingCount: 0, isBlocking: false)], focusedID: "a", mainAgentID: "a")
            try await draw(home, name: "magnifier-long-name-bell-\(suffix)", style: style)
            try checkSearchChrome(home)
            home.setAttention(count: 0, showsBell: false)
            home.setFleet([DockItem(agentID: "a", displayName: "Alfonso", avatar: nil, waitingCount: 0, isBlocking: false)], focusedID: "a", mainAgentID: "a")
            try await draw(ChatHistorySearchScreen(search: search, agentName: "Alfonso", openNewest: {}, initialQuery: "lighthouse"),
                           name: "results-\(suffix)", style: style)
            try await draw(ChatHistorySearchScreen(search: empty, agentName: "Alfonso", openNewest: {}, initialQuery: "unmatched"),
                           name: "no-results-\(suffix)", style: style)
            for (search, name) in zip(gaps, ["results-gap", "no-results-gap"]) {
                try await draw(ChatHistorySearchScreen(search: search, agentName: "Alfonso", openNewest: {}, initialQuery: "lantern"),
                               name: "\(name)-\(suffix)", style: style)
            }
        }
        pages.chat.searchAvailability.hideUnmanaged()
        #expect(home.searchButton.isHidden)
        withExtendedLifetime(pages) {}
    }

    private func checkSearchChrome(_ home: HomeViewController) throws {
        let group = try #require(home.searchButton.superview)
        let gear = try #require(group.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Chat detail" })
        // A hidden button leaves the capsule (`TitleRowCapsuleButton`), so the
        // bell shares the search button's capsule only while it shows.
        #expect(home.showsBell ? group === home.bellButton.superview : home.bellButton.superview == nil)
        #expect(home.searchButton.frame.width == 44 && home.searchButton.frame.height == 44)
        if home.showsBell {
            #expect(home.searchButton.frame.maxX == home.bellButton.frame.minX)
            #expect(home.bellButton.frame.maxX == gear.frame.minX)
        } else { #expect(home.searchButton.frame.maxX == gear.frame.minX) }
        let title = home.agentTitleButton.convert(home.agentTitleButton.bounds, to: home.view)
        let controls = group.convert(group.bounds, to: home.view)
        let centredX = (home.view.bounds.width - title.width) / 2
        #expect(abs(title.minX - max(68, min(centredX, controls.minX - 8 - title.width))) < 0.5)
        #expect(title.maxX + 8 <= controls.minX)
        #expect(home.agentTitleButton.configuration?.titleLineBreakMode == .byTruncatingMiddle)
    }

    private func draw(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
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
        try data.write(to: directory.appendingPathComponent("search-\(name).png"), options: .atomic)
    }
}
