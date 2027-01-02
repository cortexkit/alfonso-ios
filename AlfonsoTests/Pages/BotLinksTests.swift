import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct BotLinksTests {
    private struct Replay: Decodable, ApprovalPayload {
        let page: BotLinks.Drawn
        let chat: BotLinks.Drawn
        let github: BotLinks.Drawn
        let setup: BotLinks.Drawn
        let question: BotLinks.Press
        let press: BotLinks.Press
        let after: BotLinks.Outcome
    }

    private func fixture(_ path: String) throws -> Data {
        try Data(contentsOf: TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/bot_links/\(path)"))
    }

    @Test func recordedRepliesDecodeAndAgreeWithTheLiveHandle() throws {
        let replay = try Bridge.decoder().decode(Replay.self, from: fixture("replies.json"))
        let file = try #require(JSONSerialization.jsonObject(with: fixture("bot-links-v1/operations.json")) as? [String: Any])
        let samples = try #require(file["samples"] as? [[String: Any]])
        func body(_ name: String) throws -> String {
            let reply = try #require(samples.first { $0["name"] as? String == name }?["reply"] as? [String: Any])
            let object = try #require(reply["body"])
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fonso = BotLinks.Fonso(id: "agent_clio", name: "Clio", computer: .init(id: "birch", name: "studio"))
        let bots = try BotLinks(fonso, languages: ["en"], zone: .gmt)
        let githubFixture = try #require(JSONSerialization.jsonObject(with: fixture("github-bot-state-v1/ready.json")) as? [String: Any])
        let githubReply = try #require(githubFixture["reply"] as? [String: Any])
        let githubBody = try #require(githubReply["body"])
        let github = String(decoding: try JSONSerialization.data(withJSONObject: githubBody), as: UTF8.self)
        try bots.said(github: .body(text: github), chats: .body(text: body("all_states_and_roles")))
        #expect(try bots.draw(.page, now: now) == replay.page)
        #expect(try bots.draw(.github, now: now) == replay.github)
        #expect(try bots.draw(.setup(service: .slack), now: now) == replay.setup)
        let chat = try bots.draw(.chat(id: "cb_000000000001"), now: now)
        #expect(chat == replay.chat)
        guard case .chat(let chat) = chat else { Issue.record("Expected the Telegram bot"); return }
        let question = try bots.press(chat.remove.number)
        #expect(question == replay.question)
        guard case .ask(let question) = question else { Issue.record("Expected a removal question"); return }
        let press = try bots.press(question.yes.number)
        #expect(press == replay.press)
        guard case .send(let send) = press else { Issue.record("Expected a removal request"); return }
        #expect(try bots.answered(send.number, .body(text: body("remove_telegram")), at: 1_000) == replay.after)
        #expect(try bots.press(question.yes.number) == nil)
        #expect(try bots.answered(send.number, .lost, at: 1_000) == nil)
    }

    @Test func unknownCodesKeepTheRestOfTheReply() throws {
        let pageData = Data(#"""
        {"page":{"title":{"language":"en","pieces":[]},"rows":[{"key":{"chat":{"id":"kept"}},"place":"future_place",
          "needs_person":true,"name":{"language":"en","pieces":[]},"says":{"language":"en","pieces":[]}}],
          "offers":[],"trouble":[],"below":{"language":"en","pieces":[]},"count":1,"is_reading":false}}
        """#.utf8)
        let setupData = Data(#"""
        {"setup":{"service":"telegram","title":{"language":"en","pieces":[]},"steps":[{"standing":"future_standing",
          "title":{"language":"en","pieces":[]},"fields":[],"button":{"number":5,"look":"future_look","checks":true,
          "label":{"language":"en","pieces":[]}}}],"is_done":false}}
        """#.utf8)
        let afterData = Data(#"""
        {"then":"future_then","sentences":[{"language":"en","pieces":[]}],"beside":9}
        """#.utf8)
        let decoder = Bridge.decoder()
        guard case .page(let page) = try decoder.decode(BotLinks.Drawn.self, from: pageData),
              case .setup(let setup) = try decoder.decode(BotLinks.Drawn.self, from: setupData),
              case .after(let after) = try decoder.decode(BotLinks.Outcome.self, from: afterData) else {
            Issue.record("Expected the drawings and outcome to survive"); return
        }
        #expect(page.rows.first?.place == .other("future_place"))
        #expect(page.rows.first?.key == .chat(id: "kept"))
        #expect(page.rows.first?.needsPerson == true)
        #expect(setup.steps.first?.standing == .other("future_standing"))
        #expect(setup.steps.first?.button?.look == .other("future_look"))
        #expect(setup.steps.first?.button?.number == 5)
        #expect(setup.steps.first?.button?.checks == true)
        #expect(after.then == .other("future_then"))
        #expect(after.beside == 9)
        #expect(after.sentences.count == 1)
    }
}
