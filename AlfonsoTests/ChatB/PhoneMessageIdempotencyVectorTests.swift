import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// Tests of how the phone reads the computer's replies about message ids: the
/// receipts for a first send and for a repeat, the refusal of an id reused for
/// different content, and the stored message that carries its id.
/// The records are what the computer's message service serves, published in
/// the prefrontal repository under the tag `phone-message-idempotency-v1`.
///
/// The fixture files are byte-exact copies of the served records. Each test
/// wraps a reply in the envelope it arrives in and reads it through the app's
/// own reply handling.
@MainActor
struct PhoneMessageIdempotencyVectorTests {
    private static let directory = TestFolders.fixtures
        .appendingPathComponent("phone-message-idempotency-v1")

    private static let digests = [
        "SHA256SUMS": "cc37dc431ed7cef475986c175e2e69e1d30b506a4adfa13377a0e75687036311",
        "first-enqueue.json": "3dcbb398f3bd02519afc8dc31862e66d87cb878ace50f10aa5d609766fe5aa80",
        "repeat.json": "793cf8be7d400e85244c19e8fffe0e976aed9b4078cf8eea416e8667481ec7af",
        "conflict.json": "17d7d6480daf94995b5248aafada3b73521e641d0b66e34285611ef6b62e78f5",
        "transcript-page.json": "a187c1ee9d007fd807af50ca4af4198ad5c8c8259e2845914a68c82bf064a9d7",
        "attachment-first-enqueue.json": "db5a07f1f2e86172f37a65c66a9b6ee61a70ccf49ce5af235b24cb0873a3d636",
        "attachment-repeat.json": "4f843612c96c1ebdc62d0d621086b3787ee7551bfdbd9741a8fc11c34fae9998",
        "attachment-conflict.json": "cd0a4b67e10702b9c8b23e4fd43ac1eff1afa72804603ad336827ad1222a6595",
    ]

    private static let phoneMessageID = "81da9e96-3e61-4e48-92d4-fbf1d7075710"

    private func record(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.directory.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A served reply as the app reads it: in the `{"result": …}` envelope a
    /// live reply arrives in, through `FedManagementClient.decodeReply`.
    private func servedReply(_ name: String) throws -> Any {
        let record = try record(name)
        let reply = try #require(record["reply"])
        let op = try #require(record["op"] as? String)
        let body = try JSONSerialization.data(withJSONObject: ["result": reply])
        return try JSONSerialization.jsonObject(
            with: FedManagementClient.decodeReply(body: body, method: op))
    }

    @Test func theRecordsMatchThePinnedDigests() throws {
        for (name, pinned) in Self.digests {
            let data = try Data(contentsOf: Self.directory.appendingPathComponent(name))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == pinned, "\(name) changed")
        }
    }

    /// Chat Views returns a receipt for both the first acceptance and the
    /// repeat, even for a message with a photo.
    @Test func bothChatViewsReceiptsReadAsDelivered() async throws {
        for name in [
            "first-enqueue.json", "repeat.json",
            "attachment-first-enqueue.json", "attachment-repeat.json",
        ] {
            let reply = try servedReply(name)
            let data = try JSONSerialization.data(withJSONObject: reply)
            let rig = SendingRig()
            rig.studio.answers(InstantSendTests.enqueue, .body(String(decoding: data, as: UTF8.self)))
            rig.studio.comes()
            let letter = SendingRig.letter("hello")
            try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
            #expect(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } },
                    "\(name) was not delivered")
            #expect((reply as? [String: Any])?["duplicate"] is Bool, "\(name) did not carry duplicate")
        }
    }

    /// The request names the message in the `clientMessageId` field, in the
    /// UUID form the phone mints.
    @Test func theRequestCarriesTheIDUnderTheServedName() throws {
        let request = try #require(try record("first-enqueue.json")["request"] as? [String: Any])
        #expect(request["clientMessageId"] as? String == Self.phoneMessageID)
        #expect(UUID(uuidString: Self.phoneMessageID) != nil,
                "the served id is not the UUID form the phone mints")
    }

    /// A refused reuse of an id becomes a refusal whose words tell the reader
    /// how to send the message, not the computer's own error text, which names
    /// the wire field.
    @Test func aConflictReadsAsARefusalInPlainWords() async throws {
        for name in ["conflict.json", "attachment-conflict.json"] {
            let record = try record(name)
            let refusal = try #require(record["refusal"])
            let op = try #require(record["op"] as? String)
            let body = try JSONSerialization.data(withJSONObject: ["error": refusal])
            do {
                _ = try FedManagementClient.decodeReply(body: body, method: op)
                Issue.record("\(name): a refusal decoded as a reply")
            } catch {
                guard case let .refused(code, _, _) = CallEnd(error) else {
                    Issue.record("\(name): the error lost its refusal disposition")
                    continue
                }
                let rig = SendingRig()
                rig.studio.answers(InstantSendTests.enqueue, .refused(code))
                rig.studio.comes()
                let letter = SendingRig.letter("changed")
                try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
                try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
                let problem = try #require(rig.driver.message(letter.id)?.trouble())
                #expect(problem.detail == "client_message_id_conflict")
                #expect(!problem.line.contains("clientMessageId"), "\(name)")
            }
        }
    }

    /// Only the confirmed phone turn carries the id; the earlier user turn,
    /// the wake digest and the agent's reply don't.
    @Test func onlyThePhonesTurnCarriesItsID() throws {
        let reply = try #require(try servedReply("transcript-page.json") as? [String: Any])
        let page = AgentTranscriptDecoder.decode(reply)
        let carrying = page.messages.filter { $0.clientMessageID != nil }
        #expect(carrying.map { $0.messageID } == ["phone-turn"])
        #expect(carrying.first?.clientMessageID == Self.phoneMessageID)
        #expect(page.messages.count == 4)
    }

    /// The phone draws its own record of a message until the chat's list has an
    /// entry with the message's id. The entry then stands in the same row, at
    /// its own place in the chat, even when the two clocks are an hour apart.
    /// The chat that is kept on the phone has the id too, so the message stands
    /// once as well when the chat is opened again without the computer.
    @Test func theStoredMessageTakesThePlaceOfThePhonesRecord() async throws {
        let reply = try #require(try servedReply("transcript-page.json") as? [String: Any])
        let turns = AgentTranscriptDecoder.decode(reply).messages.sorted { $0.ordinal < $1.ordinal }
        let session = "ses_1", copies = ChatListCopies.scratch
        let rig = SendingRig()
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: session))
        rig.studio.comes()

        let entries = ChatListSample.entries(turns)
        #expect(entries.map(\.id) == ["base", Self.phoneMessageID, "wake-turn", "assistant-turn#0"])
        let computer = ChatListComputer([entries[0], .chat(isWorking: false)])
        func open(_ client: ChatListComputer) throws -> ChatScreenSupport.Screen {
            rig.studio.chat = client
            return try ChatScreenSupport.makeScreen(client: rig.studio, session: session, fonso: "mila", outbox: rig.driver, copies: copies)
        }
        /// The person's messages and the answer, from the top down.
        func rows(_ screen: ChatScreenSupport.Screen) -> [String] {
            screen.controller.drawnRows.map(\.id).filter { $0.hasPrefix("s:") || $0.hasPrefix("e:passage:") }
        }
        let first = try open(computer)
        defer { first.window.isHidden = true }
        let own = AlfonChatEntry.sentID(Self.phoneMessageID)
        try #require(await ChatScreenSupport.eventually { rows(first) == ["s:base"] })
        let letter = SendingRig.letter("hello", id: Self.phoneMessageID)
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await ChatScreenSupport.eventually { rows(first) == ["s:base", own] })

        var frames: [[String]] = []
        first.controller.onTranscriptRedrawForTesting = { [weak controller = first.controller] in
            if let controller { frames.append(controller.drawnRows.map(\.id).filter { $0 == own }) }
        }
        computer.put(Array(entries.dropFirst()))
        let stored = ["s:base", own, "s:wake-turn", "e:passage:assistant-turn#0"]
        #expect(await ChatScreenSupport.eventually { rows(first) == stored }, "\(first.controller.drawnRows.map(\.id))")
        #expect(!frames.isEmpty && frames.allSatisfy { $0 == [own] }, "it's never gone and never there twice")

        first.controller.onTranscriptRedrawForTesting = nil
        let key = ChatListCopies.Key(computer: "studio", harness: ConversationHarness.chat, session: session)
        // The chat is written to disk again as it closes. An earlier copy may
        // lack the last messages.
        first.controller.invalidateSessionRoute()
        first.window.rootViewController = nil
        try #require(await WatchTestSupport.eventually(seconds: 20) {
            String(decoding: await copies.read(key), as: UTF8.self).contains("assistant-turn")
        })
        let silent = ChatListComputer([])
        silent.refuse("runner_unavailable")
        let second = try open(silent)
        defer { second.controller.invalidateSessionRoute(); second.window.isHidden = true }
        #expect(await ChatScreenSupport.eventually { rows(second) == stored })
    }
}
