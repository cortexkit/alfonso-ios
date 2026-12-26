import Foundation
import Testing
import UIKit
@testable import Alfonso

/// A chat that went from OpenCode to Claude Code and back, as Chat Views, the
/// computer's chat service, serves it. Each harness gives the messages names of its own, and the older ones come
/// from a closed part of the chat, so this is where a page could overlap the
/// next one or leave a gap.
@MainActor
@Suite(.serialized)
struct ChatListSwitchedChatTests {
    private typealias Support = ChatScreenSupport

    /// The answers for one view: the newest entries, each page before them back to the beginning, then the whole chat at once.
    private struct Recording {
        let pages: [Data]
        let whole: [ChatListSample]

        init(_ file: String, view: String) throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/chat-list-switched-v2/\(file).json")
            let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let answers = try #require(raw[view] as? [[String: Any]]).map { try #require($0["answer"] as? [String: Any]) }
            let last = try #require(answers.firstIndex {
                ($0["stretches"] as? [[String: Any]])?.contains { $0["from"] == nil } == true
            })
            pages = try answers[...last].map { try JSONSerialization.data(withJSONObject: $0) }
            whole = try #require(answers[last + 1]["entries"] as? [[String: Any]]).map(ChatListSample.init)
        }
    }

    /// Paged back over both switches, the chat is one run that holds every entry once, in the order of the whole chat.
    @Test(arguments: ["1-before", "2-switched", "3-back"], ["full", "simple"])
    func thePagesOfASwitchedChatMakeOneRun(_ file: String, _ name: String) throws {
        let recording = try Recording(file, view: name), view = try #require(ChatListFollower.View(rawValue: name))
        #expect(recording.pages.count > 1, "one page proves nothing")
        let chat = try ChatListFollower()
        var asks: [ChatListFollower.Ask] = []
        for event in [ChatListFollower.Event.shows(view, between: nil), .connection(true), .watch(true)] {
            asks += try chat.handle(event, nowMs: 0).asks
        }
        let watch = try #require(asks.first { $0.isWatch }).id
        asks = try chat.handle(.notice(watch), body: recording.pages[0], nowMs: 1).asks.filter { !$0.isWatch }
        for (index, page) in recording.pages.enumerated().dropFirst() {
            #expect(chat.runs.map(\.from).allSatisfy { $0 != nil }, "it isn't at the beginning yet")
            if asks.isEmpty, let first = chat.entries.first?.id {
                asks = try chat.handle(.shows(view, between: .init(first: first, last: first)), nowMs: UInt64(2 * index)).asks
            }
            let ask = try #require(asks.first, "nobody asks for page \(index)")
            asks = try chat.handle(.answer(ask.id), body: page, nowMs: UInt64(2 * index + 1)).asks
        }
        #expect(chat.entries == ChatListSample.read(recording.whole))
        #expect(Set(chat.entries.map(\.id)).count == chat.entries.count)
        #expect(chat.runs == [.init(count: chat.entries.count, from: nil, before: nil, entriesAbove: nil)])
    }

    /// The same chat on the real screen, scrolled to its beginning.
    @Test(arguments: ["everything", "conversation"])
    func theScreenReadsASwitchedChatToItsBeginning(_ level: String) async throws {
        let values = ChatTranscriptFixture.level(level)
        let recording = try Recording("3-back", view: values.showsNoWork ? "simple" : "full")
        let wanted = await ChatListSample.drawing(recording.whole, values: values).rows.map(\.id)
        let screen = try Support.makeScreen(client: ChatListComputer(recording.whole, atOnce: 12), values: values)
        defer { screen.window.isHidden = true }
        try #require(await Support.eventually { screen.controller.drawnRows.count > 3 })
        try draw(screen, "\(level)-end")
        var seen = Set<String>()
        for step in 0..<80 {
            let rows = screen.controller.drawnRows.map(\.id)
            #expect(Set(rows).count == rows.count, "a row stands twice")
            #expect(rows.filter(Set(wanted).contains) == wanted.filter(Set(rows).contains), "the rows aren't in the chat's order")
            seen.formUnion(rows)
            if seen.isSuperset(of: wanted) { break }
            if step == 8 { try draw(screen, "\(level)-middle") }
            try Support.drag(screen, by: -500)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(seen.isSuperset(of: wanted), "missing: \(wanted.filter { !seen.contains($0) })")
        try draw(screen, "\(level)-beginning")
    }

    private func draw(_ screen: Support.Screen, _ name: String) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        screen.window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: screen.window.bounds).image { _ in
            screen.window.drawHierarchy(in: screen.window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent("switched-\(name).png"))
    }
}
