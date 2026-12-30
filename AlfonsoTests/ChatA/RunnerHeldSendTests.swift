import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct RunnerHeldSendTests {
    private func sample(_ name: String) throws -> (id: String, data: [String: Any]) {
        let file = TestFolders.fixtures.appendingPathComponent("phone-reader-send-awaits-v2/\(name).json")
        let reply = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let data = try #require((result["queuedSends"] as? [[String: Any]])?.first)
        return (try #require(data["clientMessageId"] as? String), data)
    }

    @Test(arguments: [CGFloat(170), 320, 402])
    func aRunnerRestartOnlyChangesTheWaitingRowHeight(_ width: CGFloat) async throws {
        let held = try sample("02-page-restarting")
        let heldAt = try #require(held.data["acceptedAtMs"] as? Int)
        let computer = ChatListComputer([
            .person("Some other words", message: 1, id: "another"),
            .waiting("Please check", id: held.id, sentAtMs: heldAt, held.data),
            .chat(isWorking: false),
        ])
        let screen = try ChatScreenSupport.makeScreen(client: computer, width: width)
        defer { screen.window.isHidden = true; screen.window.rootViewController = nil }
        let chat = screen.controller
        func heldRow() -> AlfonChatEntry? {
            chat.drawnRows.first { if case let .heldSend(message, _) = $0 { message.id == held.id } else { false } }
        }
        try #require(await ChatScreenSupport.eventually { heldRow() != nil })
        let before = try #require(heldRow())
        #expect(chat.drawnRows.contains { $0.id == "s:another" && $0.replyTurn?.text == "Some other words" })
        if case let .heldSend(_, presentation) = before {
            #expect(presentation.text.localizedCaseInsensitiveContains("restart"))
            #expect(!presentation.canSendAgain && !presentation.isStopped)
        }
        let started = try sample("03-page-started")
        #expect(started.id == held.id)
        computer.put(.waiting("Please check", id: held.id, sentAtMs: heldAt, started.data))
        try #require(await ChatScreenSupport.eventually { heldRow() == nil })
        let after = try #require(chat.drawnRows.first { $0.id == before.id })
        #expect(TranscriptRowView.height(entry: before, width: width) > TranscriptRowView.height(entry: after, width: width))
    }
}
