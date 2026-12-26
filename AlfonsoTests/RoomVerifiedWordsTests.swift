import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct RoomVerifiedWordsTests {
    @Test func taggedSamplesKeepTheirPublishedBytes() throws {
        let expected = [
            "rooms-read.json": "22408177f13fadd1f08e7c87c0a9f2b0ebb84ce4ccde456600c618ef212d6a5a",
            "rooms-read-for-user.json": "e67a91aa680f77b8bbf0751ab3d9b748b5519fb3ea53b9ec84ee769aad17a251",
            "rooms-posts-watch.json": "db5eacf6f2e31a7f570e971c9bef4052405ce6bf9ec52e5c3bc140ec7e9462f9",
            "rooms-read-clarification.json": "20b487fe9f0977316e378fd9417b3bde3fdaa7e533a74f54ea367dc397cab843",
        ]
        let manifest = try String(contentsOf: VerifiedWordsSamples.root.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let rows = manifest.split(whereSeparator: \.isNewline)
        #expect(rows.count == expected.count)
        for row in rows {
            let parts = row.split(separator: " ")
            let name = String(try #require(parts.last))
            #expect(String(parts[0]) == expected[name])
            let data = try Data(contentsOf: VerifiedWordsSamples.root.appendingPathComponent(name))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == expected[name], "\(name) changed")
        }
    }

    @Test func allThreeReadsDecodeTheExactWordsThroughTheRoomClient() async throws {
        for name in VerifiedWordsSamples.files {
            let client = VerifiedWordsClient(reply: try VerifiedWordsSamples.reply(name))
            let read = try await client.roomsRead(roomId: "rm_verified_words", sinceSeq: 3)
            #expect(read.events.map(\.seq) == [4, 5, 6])
            let askWords = try #require(read.events[0].body?.verifiedWords)
            #expect(askWords.count == 1)
            guard case let .ask(ask) = try #require(askWords.first) else {
                Issue.record("The first post lost its ask citation")
                continue
            }
            #expect(ask.askID == "ask-room-fixture")
            #expect(ask.question == "Ship the reviewed patch?")
            #expect(ask.answer == "Ship only the reviewed patch.")
            #expect(ask.answeredAt == 1_700_000_001_000)
            #expect(ask.channel == "phone")
            #expect(ask.options.map(\.label) == ["Ship reviewed patch", "Wait"])
            #expect(ask.options[0].description == "Keep the scope narrow")
            #expect(ask.options[0].recommended == true)
            let messageWords = try #require(read.events[1].body?.verifiedWords)
            #expect(messageWords == [.userMessage(.init(messageID: "app-message-fixture", partIndex: 1,
                text: "Please keep the rollout small.\nLeave <scope> unchanged."))])
            #expect(read.events[2].body?.verifiedWords == nil)
            #expect(read.events[2].body?.text == "Ordinary progress update.")
        }
    }

    @Test func clarificationSampleReplaysBothExactQuotesInDeliveredOrder() async throws {
        let read = try await VerifiedWordsClient(reply: VerifiedWordsSamples.reply("rooms-read-clarification.json"))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 6)
        #expect(read.events.map(\.seq) == [7])
        let words = try #require(read.events.first?.body?.verifiedWords)
        #expect(words == [
            .clarification(.init(askID: "ask-room-clarification", question: "Which checks should run?",
                text: "Which environment?\nKeep <scope> unchanged.", clarifiedAt: 1_700_000_003_000)),
            .clarification(.init(askID: "ask-room-clarification", question: "Which checks should run?",
                text: "Which version?", clarifiedAt: 1_700_000_005_000)),
        ])
        try #require(words.count == 2)
        #expect(words.map(\.askID) == ["ask-room-clarification", "ask-room-clarification"])
        #expect(words[0].accessibilityLabel(personName: "Robin") ==
            "Robin clarified: Which environment?\nKeep <scope> unchanged. Question: Which checks should run?")
        #expect(words[1].accessibilityLabel(personName: "Robin") ==
            "Robin clarified: Which version? Question: Which checks should run?")
    }

    @Test func clarificationsRoundTripWithCamelCasedPhoneKeys() async throws {
        let read = try await VerifiedWordsClient(reply: VerifiedWordsSamples.reply("rooms-read-clarification.json"))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 6)
        let encoded = try JSONEncoder().encode(read.events)
        let decoded = try JSONDecoder().decode([RoomEvent].self, from: encoded)
        #expect(decoded.first?.body?.verifiedWords == read.events.first?.body?.verifiedWords)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        let body = try #require(json.first?["body"] as? [String: Any])
        let entries = try #require(body["verifiedWords"] as? [[String: Any]])
        #expect(entries.count == 2)
        let first = try #require(entries.first)
        #expect(first["kind"] as? String == "ask_clarification")
        #expect(first["askId"] as? String == "ask-room-clarification")
        #expect(first["clarifiedAt"] as? Double == 1_700_000_003_000)
        #expect(first["text"] as? String == "Which environment?\nKeep <scope> unchanged.")
        #expect(first["ask_id"] == nil)
        #expect(first["clarified_at"] == nil)
    }

    @Test func clarificationChannelsUseTheAnswerChannelRuleWithoutCallingThemAnswers() async throws {
        for (channel, suffix) in [(nil, ""), ("phone", " on the phone"),
                                  ("desktop_app", " on the desktop app"), ("apps", " in the app"),
                                  ("future_channel", "")] as [(String?, String)] {
            var result = try VerifiedWordsSamples.result("rooms-read-clarification.json")
            var events = try #require(result["events"] as? [[String: Any]])
            var body = try #require(events[0]["body"] as? [String: Any])
            var entry = try #require((body["verifiedWords"] as? [[String: Any]])?.last)
            entry["channel"] = channel
            body["verifiedWords"] = [entry]
            events[0]["body"] = body
            result["events"] = events
            let read = try await VerifiedWordsClient(reply: JSONSerialization.data(withJSONObject: result))
                .roomsRead(roomId: "rm_verified_words", sinceSeq: 6)
            let words = try #require(read.events.first?.body?.verifiedWords?.first)
            guard case let .clarification(decoded) = words else {
                Issue.record("Clarification was dropped")
                continue
            }
            #expect(decoded.channel == channel)
            #expect(words.attribution(personName: "Robin") == "Robin clarified\(suffix)")
            #expect(words.accessibilityLabel(personName: "Robin") ==
                "Robin clarified\(suffix): Which version? Question: Which checks should run?")
            let cached = try JSONDecoder().decode(RoomVerifiedWords.self, from: JSONEncoder().encode(words))
            #expect(cached == words)
        }
    }

    @Test func mixedAnswersAndClarificationsKeepTheirOrderAroundUnknownAndMalformedEntries() async throws {
        var result = try VerifiedWordsSamples.result("rooms-read-for-user.json")
        var events = try #require(result["events"] as? [[String: Any]])
        var body = try #require(events[0]["body"] as? [String: Any])
        let answer = try #require((body["verifiedWords"] as? [[String: Any]])?.first)
        let later = try VerifiedWordsSamples.result("rooms-read-clarification.json")
        let laterEvents = try #require(later["events"] as? [[String: Any]])
        let laterBody = try #require(laterEvents.first?["body"] as? [String: Any])
        let clarifications = try #require(laterBody["verifiedWords"] as? [[String: Any]])
        body["verifiedWords"] = [answer, ["kind": "future_kind", "text": "Unknown"], clarifications[0],
            ["kind": "ask_clarification", "askId": "broken", "text": 12], clarifications[1]]
        events[0]["body"] = body
        result["events"] = events
        let read = try await VerifiedWordsClient(reply: JSONSerialization.data(withJSONObject: result))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 3)
        let words = try #require(read.events.first?.body?.verifiedWords)
        #expect(words.count == 3)
        guard words.count == 3 else { return }
        #expect(words[0].attribution(personName: "Robin") == "Robin answered on the phone")
        #expect(words[1] == .clarification(.init(askID: "ask-room-clarification", question: "Which checks should run?",
            text: "Which environment?\nKeep <scope> unchanged.", clarifiedAt: 1_700_000_003_000)))
        #expect(words[2] == .clarification(.init(askID: "ask-room-clarification", question: "Which checks should run?",
            text: "Which version?", clarifiedAt: 1_700_000_005_000)))
        #expect(read.events.count == 3)
        #expect(read.events.first?.body?.text == "The user approved the reviewed patch.")
    }

    @Test func clarificationCardsOpenTheAskOnlyWhenNavigationIsAvailable() async throws {
        let read = try await VerifiedWordsClient(reply: VerifiedWordsSamples.reply("rooms-read-clarification.json"))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 6)
        let person = RoomAuthor(name: "Robin", creature: nil, tint: .neutral, isSelf: true)
        let words = try #require(read.events.first?.body?.verifiedWords)
        var opened: [String] = []
        let action = OpenAskAction(perform: { opened.append($0) })
        for entry in words {
            let card = RoomRowDrawing.verified(.init(words: entry, person: person, opensAsks: true), width: 336)
            let view = RoomRowView.make(card, traits: UITraitCollection()) { if case let .ask(id) = $0 { action(id) } }
            let button = try #require(view.subviews.compactMap { $0 as? UIButton }.first)
            button.sendActions(for: .touchUpInside)
            #expect(RoomRowDrawing.verified(.init(words: entry, person: person, opensAsks: false), width: 336).action == nil)
        }
        #expect(opened == ["ask-room-clarification", "ask-room-clarification"])
        let empty = RoomVerifiedWords.clarification(.init(askID: "", question: "Question?", text: "Clarify.", clarifiedAt: 1))
        #expect(RoomRowDrawing.verified(.init(words: empty, person: person, opensAsks: true), width: 336).action == nil)
    }

    @Test func unknownAndMalformedEntriesDropOnlyThemselves() async throws {
        var result = try VerifiedWordsSamples.result("rooms-read-for-user.json")
        var events = try #require(result["events"] as? [[String: Any]])
        var body = try #require(events[0]["body"] as? [String: Any])
        let ask = try #require((body["verifiedWords"] as? [[String: Any]])?.first)
        body["verifiedWords"] = [
            ["kind": "future_kind", "text": "not yet understood"],
            ["kind": "ask", "askId": "broken", "answer": 12],
            NSNull(), "not an entry", ask,
            ["kind": "user_message", "messageId": "ok", "partIndex": 0, "text": "Still here."],
        ] as [Any]
        events[0]["body"] = body
        result["events"] = events
        let client = VerifiedWordsClient(reply: try JSONSerialization.data(withJSONObject: result))
        let read = try await client.roomsRead(roomId: "rm_verified_words", sinceSeq: 3)
        #expect(read.events.count == 3)
        #expect(read.events[0].body?.text == "The user approved the reviewed patch.")
        let words = try #require(read.events[0].body?.verifiedWords)
        #expect(words.count == 2)
        #expect(words[0].askID == "ask-room-fixture")
        #expect(words[1] == .userMessage(.init(messageID: "ok", partIndex: 0, text: "Still here.")))
    }

    @Test func channelsStayStringsAndOnlyKnownChannelsAreNamed() async throws {
        for (channel, suffix) in [(nil, ""), ("phone", " on the phone"),
                                  ("desktop_app", " on the desktop app"), ("apps", " in the app"),
                                  ("future_channel", "")] as [(String?, String)] {
            var result = try VerifiedWordsSamples.result("rooms-read-for-user.json")
            var events = try #require(result["events"] as? [[String: Any]])
            var body = try #require(events[0]["body"] as? [String: Any])
            var ask = try #require((body["verifiedWords"] as? [[String: Any]])?.first)
            ask["channel"] = channel
            body["verifiedWords"] = [ask]
            events[0]["body"] = body
            result["events"] = events
            let client = VerifiedWordsClient(reply: try JSONSerialization.data(withJSONObject: result))
            let read = try await client.roomsRead(roomId: "rm_verified_words", sinceSeq: 3)
            let words = try #require(read.events[0].body?.verifiedWords?.first)
            guard case let .ask(decoded) = words else { Issue.record("Ask was dropped"); continue }
            #expect(decoded.channel == channel)
            #expect(words.attribution(personName: "Robin") == "Robin answered\(suffix)")
            #expect(words.accessibilityLabel(personName: "Robin") ==
                "Robin answered\(suffix): Ship only the reviewed patch. Question: Ship the reviewed patch?")
        }
    }

    @Test func cachedWordsRoundTripWithThePhonesKeys() async throws {
        let read = try await VerifiedWordsClient(reply: VerifiedWordsSamples.reply("rooms-read-for-user.json"))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 3)
        let encoded = try JSONEncoder().encode(read.events)
        let decoded = try JSONDecoder().decode([RoomEvent].self, from: encoded)
        #expect(decoded.map { $0.body?.verifiedWords } == read.events.map { $0.body?.verifiedWords })
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        let body = try #require(json[0]["body"] as? [String: Any])
        let ask = try #require((body["verifiedWords"] as? [[String: Any]])?.first)
        #expect(ask["askId"] as? String == "ask-room-fixture")
        #expect(ask["answeredAt"] as? Double == 1_700_000_001_000)
    }

    @Test func quotationsUseTheRoomsStoredPersonNameAndOwnPostColour() async throws {
        let model = RoomsViewModel(clients: [VerifiedWordsClient(reply: try VerifiedWordsSamples.reply("rooms-read-for-user.json"))],
            computerKeys: ["words-computer"], creatures: AgentCreatureDirectory())
        await model.openRoom("rm_verified_words")
        #expect(model.verifiedWordsAuthor.name == "User")
        #expect(model.verifiedWordsAuthor.tint == model.author(.init(kind: "member", harness: "ck-operator", sessionId: "operator")).tint)
        let words = try #require(model.events[1].body?.verifiedWords?.first)
        #expect(words.askID == nil)
        #expect(words.accessibilityLabel(personName: "Robin") ==
            "Robin wrote: Please keep the rollout small.\nLeave <scope> unchanged.")
    }

    @Test func onlyAskCardsWithAnOpenActionAreButtons() async throws {
        let read = try await VerifiedWordsClient(reply: VerifiedWordsSamples.reply("rooms-read-for-user.json"))
            .roomsRead(roomId: "rm_verified_words", sinceSeq: 3)
        let ask = try #require(read.events[0].body?.verifiedWords?.first)
        let message = try #require(read.events[1].body?.verifiedWords?.first)
        let person = RoomAuthor(name: "Robin", creature: nil, tint: .neutral, isSelf: true)
        var opened: String?
        let action = OpenAskAction(perform: { opened = $0 })
        let card = RoomRowDrawing.verified(.init(words: ask, person: person, opensAsks: true), width: 336)
        let view = RoomRowView.make(card, traits: UITraitCollection()) { if case let .ask(id) = $0 { action(id) } }
        let button = try #require(view.subviews.compactMap { $0 as? UIButton }.first)
        button.sendActions(for: .touchUpInside)
        #expect(opened == "ask-room-fixture")
        #expect(RoomRowDrawing.verified(.init(words: ask, person: person, opensAsks: false), width: 336).action == nil)
        #expect(RoomRowDrawing.verified(.init(words: message, person: person, opensAsks: true), width: 336).action == nil)
    }
}

enum VerifiedWordsSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/room-verified-words-v1")
    static let files = ["rooms-read.json", "rooms-read-for-user.json", "rooms-posts-watch.json"]

    static func result(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: reply(name)) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(name))) as? [String: Any])
        let request = try #require(sample["request"] as? [String: Any])
        let method = try #require(request["method"] as? String)
        if let notices = sample["notices"] as? [[String: Any]] {
            #expect(method == FedOperation.roomsPostsWatch.rawValue)
            let notice = try JSONSerialization.data(withJSONObject: #require(notices.first))
            return FedManagementWatch.normalised(notice,
                verbatim: FedManagementClient.verbatimReplyOperations.contains(method))
        }
        // The phone never calls rooms.read, so it has no FedOperation case; replay the fixture's recorded method.
        #expect(method == (name == "rooms-read-for-user.json" ? FedOperation.roomsReadForUser.rawValue : "rooms.read"))
        let envelope = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        return try FedManagementClient.decodeReply(body: envelope, method: method)
    }
}

final class VerifiedWordsClient: ManagementClient, @unchecked Sendable {
    let reply: Data
    init(reply: Data) { self.reply = reply }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.roomsListForUser.rawValue { return Data(#"{"rooms":[]}"#.utf8) }
        return reply
    }
}
