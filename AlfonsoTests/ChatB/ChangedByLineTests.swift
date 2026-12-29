import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// A message of the person's that installed modules changed before the model
/// got it, from the recording of Chat Views (the computer's chat service).
@MainActor
@Suite(.serialized)
struct ChangedByLineTests {
    private typealias Support = ChatScreenSupport

    private static func recording(_ view: String) throws -> [ChatListSample] {
        let url = TestFolders.fixtures.appendingPathComponent("chat-list-changed-by-v1/\(view).json")
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require(raw["entries"] as? [[String: Any]]).map(ChatListSample.init)
    }

    @Test(arguments: [("full", "everything"), ("simple", "conversation")])
    func theModulesStandUnderTheMessageTheyChanged(_ view: String, _ level: String) async throws {
        let rows = await ChatListSample.drawing(try Self.recording(view), values: ChatTranscriptFixture.level(level)).rows
        let own = rows.compactMap { row -> AgentTranscriptMessage? in
            if case .turn(let turn) = row, turn.isOwnMessage { turn } else { nil }
        }
        #expect(own.map(\.changedBy) == [["hide-phones"], ["hide-phones", "translate"], []])
        #expect(own.first?.text == "Please call [phone].")

        for message in own {
            for width in [CGFloat(320), 402] {
                let promised = TranscriptRowView.height(entry: .turn(message), width: width)
                let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
                row.render(entry: .turn(message)) { _ in }
                row.layoutIfNeeded()
                row.layoutIfNeeded()
                let drawn = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                #expect(abs(promised - drawn) < 0.5)
                #expect(Self.lines(in: row) == (message.changedBy.isEmpty ? [] : [ChangedByLineView.text(message.changedBy)]))
            }
        }
    }

    @Test(arguments: [
        (["hide-phones"], "Changed by Hide phones"),
        (["hide-phones", "translate"], "Changed by Hide phones and Translate"),
        (["hide-phones", "translate", "magic-context"], "Changed by Hide phones, Translate, and Context and Memory Manager"),
    ])
    func theLineNamesEveryModule(_ modules: [String], _ text: String) {
        #expect(ChangedByLineView.text(modules) == text)
    }

    /// Draws the chat that the picture for the approval shows.
    @Test func theLineOnTheScreen() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        func person(_ text: String, _ number: Int, _ modules: [String]) -> ChatListSample {
            var sample = ChatListSample.person(text, message: number)
            if !modules.isEmpty { sample.content["changedBy"] = modules }
            return sample
        }
        let chat = [
            person("Is the ferry office open today?", 1, []),
            ChatListSample.passage("Yes, until six. You can call ahead to keep a place for the bicycle.", message: 2),
            person("Please write to the office and leave them my number: [phone].", 3, ["hide-phones"]),
            ChatListSample.passage("I’ve written to them. They answer within the hour.", message: 4),
            person("Say guten Morgen to them from me, too. If they need me, it’s [phone].", 5, ["hide-phones", "translate"]),
        ]
        for dark in [false, true] {
            let screen = try Support.makeScreen(client: ChatListComputer(chat), values: ChatTranscriptFixture.level("conversation"))
            defer { screen.window.isHidden = true }
            screen.window.overrideUserInterfaceStyle = dark ? .dark : .light
            try #require(await Support.eventually { screen.controller.drawnRows.count >= 5 })
            try await Task.sleep(for: .milliseconds(400))
            screen.window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: screen.window.bounds).image { _ in
                screen.window.drawHierarchy(in: screen.window.bounds, afterScreenUpdates: true)
            }
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path)
                .appendingPathComponent("changed-by-\(dark ? "dark" : "light").png"))
        }
    }

    private static func lines(in view: UIView) -> [String] {
        if let line = view as? ChangedByLineView { return line.subviews.compactMap { ($0 as? UILabel)?.text } }
        return view.subviews.flatMap(lines)
    }
}
