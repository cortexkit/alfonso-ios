import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A chat was replaced by the one of a backup while messages were on their way. Nobody knows whether their Fonso had them, and one that runs a second
/// time could run a command twice. So the phone says that, and never offers to send them again. Chat Views' own recordings.
@MainActor @Suite(.serialized)
struct RestoredChatSendTests {
    private static func cases() throws -> [(name: String, case: [String: Any])] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Fixtures/chat-restore-outcomes-v1/sends.json"))
        let steps = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        let all = steps.flatMap { step, chats in chats.compactMap { chat, one in (one as? [String: Any]).map { ("\(step) \(chat)", $0) } } }
        try #require(all.count == 11)
        return all
    }

    @Test func aDirectAnswerLeavesOnlyDelete() async throws {
        for (name, one) in try Self.cases() {
            let direct = try #require(one["direct"] as? [String: Any], "\(name)")
            let detail = try JSONSerialization.data(withJSONObject: try #require(direct["detail"]))
            let rig = SendingRig(), enqueue = FedOperation.sessionEnqueueUserMessage.rawValue
            rig.studio.answers(enqueue, .refused(try #require(direct["code"] as? String), detail: String(decoding: detail, as: UTF8.self)))
            rig.studio.comes()
            let letter = SendingRig.letter("Water the plants")
            _ = await rig.driver.send(letter, from: .init())
            try #require(await rig.eventually { rig.driver.message(letter.id)?.trouble()?.mayHaveArrived == true }, "\(name)")
            let trouble = try #require(rig.driver.message(letter.id)?.trouble())
            #expect(trouble.title == "May not have arrived" && trouble.buttons.map(\.command) == [.delete], "\(name): \(trouble)")

            await rig.endAndOpenAgain()
            rig.clock.turn(by: 86_400_000)
            await WatchTestSupport.settle()
            #expect(rig.studio.asked(enqueue).count == 1, "\(name)")
            #expect(rig.driver.message(letter.id)?.trouble()?.buttons.map(\.command) == [.delete], "\(name)")
        }
    }

    /// The computer had them already, and its list says that nobody knows how they ended.
    @Test func aMessageInTheListCannotBeSentAgain() async throws {
        let rig = SendingRig()
        await rig.driver.start()
        for (name, one) in try Self.cases() {
            for way in ["queued", "held"] {
                let recorded = try #require((one[way] as? [String: Any])?["entries"] as? [[String: Any]], "\(name) \(way)")
                let entries = ChatListSample.read(recorded.map { ChatListSample($0) }), entry = try #require(entries.first)
                let own = ChatOwnMessages(outbox: rig.driver, store: .scratch(),
                                          chat: .init(computer: "studio", harness: "opencode2", session: "ses_1"), fonso: "mila")
                own.open()
                own.list(.init(entries: entries, givesBack: true, retryModel: .init(provider: "sample", model: "green"), isSure: true, opening: 1))
                #expect(entry.state == .unknown, "\(name) \(way)")
                let trouble = try #require(own.trouble(of: entry), "\(name) \(way)")
                #expect(trouble.line == "May not have arrived" && trouble.isStopped && trouble.mayHaveArrived, "\(name) \(way): \(trouble)")
                #expect(!trouble.offers(.sendAgain) && !trouble.offers(.edit) && !own.buttons(of: entry.name).contains { $0.command == .sendAgain })
            }
        }
    }
}
