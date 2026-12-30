import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// "Send again" on a message that another device of the person's has sent, and that never reached the Fonso. This phone has neither its files
/// nor, for sure, all of its words, so the computer sends its own copy, and only once.
@MainActor
struct ChatRetryTests {
    private static let retry = "session.retry_unsent"
    private static let chat = SendingRules.Address(computer: "studio", harness: "opencode2", session: "ses_1")
    private static let model = SendingRules.RetryModel(provider: "sample", model: "green")

    /// The recorded entries of a message with a photo and of one with only words, both refused because the account was used up.
    private static func recorded() throws -> [ChatListEntry] {
        let url = SignedSample.fixtures.appendingPathComponent("refused-files-012-pretag/refused.json")
        let entries = try BatchFixtures.object(Data(contentsOf: url))["entries"] as? [[String: Any]]
        return try #require(entries).compactMap(ChatListEntry.init)
    }

    @MainActor private final class Page {
        let rig = SendingRig()
        let own: ChatOwnMessages
        var entries: [ChatListEntry]
        var notes: [ChatOwnMessages.Note] = []
        private var opening = 0

        init() async throws {
            entries = try ChatRetryTests.recorded()
            own = ChatOwnMessages(outbox: rig.driver, store: .scratch(), chat: ChatRetryTests.chat, fonso: "mila")
            own.onNote = { [unowned self] in notes.append($0) }
            own.open()
            await rig.driver.start()
        }

        /// The computer opens the list, as it does once for each connection.
        func opensList(offers model: SendingRules.RetryModel? = ChatRetryTests.model) {
            opening += 1
            tellsList(offers: model)
        }

        func tellsList(offers model: SendingRules.RetryModel? = ChatRetryTests.model) {
            own.list(.init(entries: entries, givesBack: true, retryModel: model, isSure: true, opening: opening))
        }

        func offersAgain(_ id: String = "photo") -> Bool { own.buttons(of: id).contains { $0.command == .sendAgain } }
        var asked: [PretendSendingComputer.Asked] { rig.studio.asked(ChatRetryTests.retry) }
    }

    @Test func theComputerSendsItsOwnCopyOnce() async throws {
        let page = try await Page()
        defer { page.own.close() }
        page.rig.studio.answers(Self.retry, .acceptedLater)
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.offersAgain() && page.offersAgain("plain") })
        #expect(!page.own.buttons(of: "photo").contains { $0.command == .edit }, "its photo is only on the computer")

        var answered = 0
        for _ in 0 ..< 2 {
            Task {
                await page.own.carryOut(.sendAgain, on: "photo")
                answered += 1
            }
        }
        try #require(await page.rig.eventually { page.asked.count == 1 })
        #expect(page.own.isSentAgain("photo") && page.own.buttons(of: "photo").isEmpty)
        #expect(page.own.messages.isEmpty, "this phone makes no message of its own from the little it knows")
        let request = try #require(page.asked.first)
        #expect(request.service == "occipital")
        let members = try #require(JSONSerialization.jsonObject(with: request.params) as? [String: String])
        #expect(Set(members.keys) == ["session", "harness", "previousClientMessageId", "clientMessageId"])
        #expect(members["previousClientMessageId"] == "photo")
        page.rig.studio.letGo()
        #expect(await page.rig.eventually { answered == 2 })
        await WatchTestSupport.settle()
        #expect(page.asked.count == 1)
        #expect(page.rig.studio.asked("session.enqueue_user_message").isEmpty && page.rig.studio.asked("session.chat_take_back").isEmpty)
    }

    @Test func itSaysWhenTheComputerDoesNotHaveAllOfIt() async throws {
        let page = try await Page()
        defer { page.own.close() }
        page.rig.studio.answers(Self.retry, .refused("retry_incomplete"))
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.offersAgain() })
        await page.own.carryOut(.sendAgain, on: "photo")
        #expect(page.notes == [.isIncomplete])
        #expect(await page.rig.eventually { !page.own.isSentAgain("photo") })
        #expect(page.asked.count == 1)
    }

    /// Whatever the computer has answered in the recordings, the request names only the two messages, and one that is repeated after a
    /// lost answer names the same two.
    @Test(arguments: ["02-missing", "04-stale", "05-file-only", "06-claimed", "07-lost-receipt"])
    func aRecordedReplySettlesIt(_ name: String) async throws {
        func recorded(_ file: String) throws -> [String: Any] {
            try BatchFixtures.object(Data(contentsOf: SignedSample.fixtures.appendingPathComponent("chat-retry-unsent-v2-pretag/\(file).json")))
        }
        let page = try await Page()
        defer { page.own.close() }
        let reply = try recorded(name), code = reply["code"] as? String
        let answer: PretendSendingComputer.Answer = if let code { .refused(code) } else {
            .recorded(receipt: String(decoding: try JSONSerialization.data(withJSONObject: #require(reply["result"])), as: UTF8.self))
        }
        if name == "07-lost-receipt" { page.rig.studio.answers(Self.retry, .lost, answer) } else { page.rig.studio.answers(Self.retry, answer) }
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.offersAgain() })
        var isAnswered = false
        Task {
            await page.own.carryOut(.sendAgain, on: "photo")
            isAnswered = true
        }
        #expect(await page.rig.eventually {
            page.rig.clock.turn(by: 500)
            return isAnswered
        })
        #expect(page.asked.count == (name == "07-lost-receipt" ? 2 : 1) && Set(page.asked.map(\.params)).count == 1)
        let first = try #require(page.asked.first)
        let sent = try #require(try JSONSerialization.jsonObject(with: first.params) as? [String: Any])
        let request = try #require(try recorded(name + ".request")["params"] as? [String: Any])
        #expect(Set(sent.keys) == Set(request.keys))
        #expect(page.notes == (code == "retry_incomplete" ? [.isIncomplete] : []))
        if code == "retry_incomplete" { #expect(!page.own.isSentAgain("photo") && !page.own.hidden.contains("photo"), "the original stays") }
        #expect(page.own.messages.isEmpty)
        #expect(page.rig.studio.asked("session.enqueue_user_message").isEmpty && page.rig.studio.asked("session.chat_take_back").isEmpty)
    }

    /// Its computer has no copy of a message that the runner refused before taking it, so only the person can send it, with Edit.
    @Test func aMessageRefusedBeforeItWasTakenIsNotOfferedAgain() async throws {
        let page = try await Page()
        defer { page.own.close() }
        let url = SignedSample.fixtures.appendingPathComponent("chat-retry-before-acceptance-v1-pretag/before.json")
        let entries = try BatchFixtures.object(Data(contentsOf: url))["entries"] as? [[String: Any]]
        page.entries = try #require(entries).compactMap(ChatListEntry.init)
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.own.buttons(of: "first").contains { $0.command == .edit } })
        await WatchTestSupport.settle()
        #expect(!page.offersAgain("first"))
    }

    @Test func withoutTheOfferNothingIsSent() async throws {
        let page = try await Page()
        defer { page.own.close() }
        page.rig.studio.comes()
        page.opensList(offers: nil)
        await WatchTestSupport.settle()
        #expect(!page.offersAgain())
        #expect(page.own.buttons(of: "plain").contains { $0.command == .edit })
        await page.own.carryOut(.sendAgain, on: "photo")
        await WatchTestSupport.settle()
        #expect(page.asked.isEmpty)
    }

    /// What the computer said over the last connection may not be true any more.
    @Test func aNewConnectionHasToOfferItAnew() async throws {
        let page = try await Page()
        defer { page.own.close() }
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.offersAgain() })
        page.rig.studio.comes(.init(serial: 2, wakesSleeping: true, pieceBytes: 100, photos: nil))
        #expect(await page.rig.eventually { !page.offersAgain() })
        page.tellsList()
        await WatchTestSupport.settle()
        #expect(!page.offersAgain())
        page.opensList()
        #expect(await page.rig.eventually { page.offersAgain() })
    }

    /// The same connection can do something else now, and the list goes on.
    @Test func theOfferOutlastsAChangeOfTheConnection() async throws {
        let page = try await Page()
        defer { page.own.close() }
        page.rig.studio.answers(Self.retry, .accepted)
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.offersAgain() })
        page.rig.studio.comes(.init(serial: 1, wakesSleeping: true, pieceBytes: 900, photos: nil))
        await WatchTestSupport.settle()
        #expect(page.offersAgain())
        await page.own.carryOut(.sendAgain, on: "photo")
        #expect(await page.rig.eventually { page.asked.count == 1 })
    }

    /// The chat's list has the new message before the computer's answer is here.
    @Test func bothIdsRestWhileTheAnswerIsOnItsWay() async throws {
        let page = try await Page()
        defer { page.own.close() }
        page.rig.studio.answers(Self.retry, .acceptedLater)
        page.rig.studio.comes()
        page.opensList()
        try #require(await page.rig.eventually { page.offersAgain() })
        var isAnswered = false
        Task {
            await page.own.carryOut(.sendAgain, on: "photo")
            isAnswered = true
        }
        try #require(await page.rig.eventually { page.asked.count == 1 })
        let new = try #require(page.asked.first?["clientMessageId"] as? String)
        page.entries.append(try #require(ChatListEntry(ChatListSample.waiting("Describe the picture.", id: new).raw)))
        page.tellsList()
        #expect(page.own.hidden.contains("photo") && !page.own.hidden.contains(new))
        #expect(page.own.buttons(of: new).isEmpty && page.own.buttons(of: "photo").isEmpty)
        page.rig.studio.letGo()
        #expect(await page.rig.eventually { isAnswered })
    }

    @Test func aRequestThatMayNotLeaveIsNeverHandedOver() async throws {
        let rig = SendingRig()
        rig.studio.comes()
        try #require(await rig.eventually { rig.computers.client("studio") != nil })
        let calls = SendingCalls(client: { [computers = rig.computers] id in await computers.client(id) })
        let end = await calls.run(.init(computer: "studio", service: "occipital", operation: Self.retry, params: Data("{}".utf8)), veto: { .notOffered })
        #expect(end == .didNotRun(.notOffered))
        #expect(rig.studio.asked.isEmpty)
    }

    /// Only the choices that the person has made go along, never a default of the maker.
    @Test func theStateOfTheChatNamesTheModel() {
        func model(_ content: [String: Any]) -> SendingRules.RetryModel? { ChatListState(["content": content]).retryModel }
        let chosen: [String: Any] = ["provider": "sample", "model": "green", "defaultVariant": "low"]
        #expect(model(["sender": ["retryUnsent": true], "model": chosen, "serviceTier": "fast"])
            == .init(provider: "sample", model: "green", serviceTier: "fast"))
        #expect(model(["sender": ["retryUnsent": false], "model": chosen]) == nil)
        #expect(model(["sender": ["takeBack": true], "model": chosen]) == nil)
        #expect(model(["sender": ["retryUnsent": true]]) == nil)
    }
}
