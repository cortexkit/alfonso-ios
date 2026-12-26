import AvatarKit
import Foundation
import Observation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct PeerWakeTests {
    private typealias Sample = ChatListSample

    @Test func pinnedAskAnswerWakeDoesNotDrawAPlainCard() throws {
        let path = PeerWakeFixture.directory.appendingPathComponent("Fixtures/phone-reader-wake-ask-answer-v1/02-wake-records.json")
        let reply = try SessionWakeRecordsReply.decode(Data(contentsOf: path))
        let record = try #require(reply.messages["msg_1"])
        let row = Self.row(.turn(wake("msg_1", record: record)))
        #expect(!Self.descendants(row).contains { $0 is TranscriptNoticeRowView })
    }

    @Test func pinnedAskAnswerCardsShowExactWordingAndOpenTheirOwnAsk() throws {
        let pageData = try FedManagementClient.decodeReply(body: PeerWakeFixture.answers("01-page"), method: "session.transcript_page")
        let page = AgentTranscriptDecoder.decode(try PeerWakeFixture.object(pageData))
        var turn = try #require(page.messages.first { $0.messageID == "msg_1" })
        turn.wakeResolution = .init(record: try askAnswerRecord())
        let cards = Self.descendants(Self.row(.turn(turn))).compactMap { $0 as? WakeAskAnswerCard }
        let expected = [
            ("No answer · went ahead with Skip the optional review", "Should the optional review run?", "ask_review"),
            ("You wrote · June highlights", "What heading should the report use?", "ask_heading"),
            ("You answered 1 of 2 questions", "Report preferences", "ask_preferences"),
            ("You answered 2 of 2 follow-up questions", "Report preferences", "ask_preferences"),
        ]
        #expect(cards.count == expected.count)
        let previous = ChatLinks.shared.openAsk
        let waiting = ChatLinks.shared.waitingAsks
        defer {
            ChatLinks.shared.openAsk = previous
            ChatLinks.shared.setWaitingAsks(waiting)
        }
        ChatLinks.shared.setWaitingAsks([])
        var opened: [String] = []
        ChatLinks.shared.openAsk = { opened.append($0) }
        for (card, (headline, question, _)) in zip(cards, expected) {
            #expect(card.subviews.compactMap { ($0 as? UILabel)?.text } == [headline, question])
            #expect(card.accessibilityLabel == "\(headline), \(question)")
            #expect(card.accessibilityHint == "Opens the ask.")
            #expect(card.accessibilityTraits.contains(.button))
            card.sendActions(for: .touchUpInside)
        }
        #expect(opened == expected.map { $0.2 })
        let first = try #require(cards.first)
        #expect(first.accessibilityActivate())
        #expect(opened.last == "ask_review")
    }

    @Test func otherAskAnswerWordingsAndFormBoundaries() throws {
        for (answer, by, round, expected) in [
            (#"{"option":"Keep it"}"#, "person", "", "You answered · Keep it"),
            (#"{"text":"Not used in the title"}"#, "default", "", "No answer · the default applied"),
            (#"{"form":{"answered":0,"total":1}}"#, "default", #", "round":3"#, "No answer · went ahead with the recommended answers"),
            (#"{"form":{"answered":0,"total":1}}"#, "person", #", "round":1"#, "You answered 0 of 1 questions"),
        ] {
            let item = try wakeItem(refs: """
                {"ask":"ask_example","question":"A question","answer":\(answer),"by":"\(by)"\(round)}
                """)
            let card = WakeAskAnswerCard(answer: try #require(item.askAnswer))
            #expect(card.subviews.compactMap { ($0 as? UILabel)?.text }.first == expected)
        }
    }

    @Test func unreadableAskAnswersKeepThePlainWake() throws {
        let valid = ["ask": #""ask_example""#, "question": #""A question""#,
                     "answer": #"{"option":"Keep it"}"#, "by": #""person""#]
        let invalid: [(String, String?)] = [
            ("ask", nil), ("ask", #""example""#), ("ask", "10"),
            ("question", nil), ("question", #""""#), ("question", "true"),
            ("by", nil), ("by", #""other""#), ("by", "true"),
            ("answer", nil), ("answer", #""Keep it""#), ("answer", "{}"),
            ("answer", #"{"option":"Keep it","text":"Words"}"#),
            ("answer", #"{"option":"Keep it","form":{"answered":1,"total":1}}"#),
            ("answer", #"{"option":"Keep it","text":null}"#),
            ("answer", #"{"option":""}"#), ("answer", #"{"text":""}"#),
            ("answer", #"{"form":{}}"#), ("answer", #"{"form":{"answered":0}}"#),
            ("answer", #"{"form":{"answered":0,"total":0}}"#),
            ("answer", #"{"form":{"answered":0,"total":-1}}"#),
            ("answer", #"{"form":{"answered":-1,"total":1}}"#),
            ("answer", #"{"form":{"answered":2,"total":1}}"#),
            ("answer", #"{"form":{"answered":0.5,"total":1}}"#),
        ]
        let readable = try #require(askAnswerRecord().items.first)
        for (field, replacement) in invalid {
            var refs = valid
            refs[field] = replacement
            let json = "{" + refs.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "}"
            let item = try wakeItem(refs: json)
            let turn = wake("invalid", record: .init(items: [item], omittedItems: nil))
            let views = Self.descendants(Self.row(.turn(turn)))
            #expect(views.contains { $0 is TranscriptNoticeRowView }, "\(field): \(replacement ?? "absent")")
            #expect(!views.contains { $0 is WakeAskAnswerCard }, "\(field): \(replacement ?? "absent")")
            let mixed = wake("mixed", record: .init(items: [item, readable], omittedItems: nil))
            let mixedViews = Self.descendants(Self.row(.turn(mixed)))
            #expect(mixedViews.contains { $0 is TranscriptNoticeRowView }, "\(field): \(replacement ?? "absent")")
            #expect(mixedViews.filter { $0 is WakeAskAnswerCard }.count == 1, "\(field): \(replacement ?? "absent")")
        }
    }

    @Test func askAnswerWakeOrderingFallbackAndVisibility() async throws {
        let answers = try askAnswerRecord().items
        let peers = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let peer = try #require(peers.messages["msg_1"]?.items.first { $0.kind == "peer_message" })
        let mixed = [answers[0], peer, answers[1]]
        let unreadable = try wakeItem(refs: "{}")
        let unknown = try wakeItem(kind: "future_kind", refs: "{}")
        let legacy = try wakeItem(kind: "notice", refs: #"{"family":"user_answer"}"#)
        func kinds(_ turn: AgentTranscriptMessage) -> [String] {
            Self.descendants(Self.row(.turn(turn))).compactMap {
                if let ask = $0 as? WakeAskAnswerCard { return ask.accessibilityLabel }
                if $0 is ReceivedPeerMessageCard { return "peer" }
                if $0 is TranscriptNoticeRowView { return "plain" }
                return nil
            }
        }
        let first = "No answer · went ahead with Skip the optional review, Should the optional review run?"
        let second = "You wrote · June highlights, What heading should the report use?"
        var noNotices = ChatTranscriptFixture.everything
        noNotices.kinds["arrivals"]?.show = false
        for record in [SessionWakeRecord(items: mixed, omittedItems: nil),
                       .init(items: mixed, omittedItems: 1)]
            + [unreadable, unknown, legacy].map({ .init(items: mixed + [$0], omittedItems: nil) }) {
            let turn = wake("mixed-answers", record: record)
            let fallback = record.items.count > mixed.count || record.omittedItems != nil
            #expect(kinds(turn) == [first, "peer", second] + (fallback ? ["plain"] : []))
            // A level without arrivals keeps the person's own answers.
            let rows = await Sample.drawing([try arrival(record, message: 1, answers: true)], values: noNotices).rows
            #expect(rows.compactMap(\.replyTurn).map(kinds) == [[first, second]])
        }
    }

    @Test func longAskAnswerCardDrawingMatchesMeasuredRowAtBothTextSizes() throws {
        let long = String(repeating: "long words that cannot fit into one line ", count: 20)
        let item = try wakeItem(refs: """
            {"ask":"ask_long","question":"\(long)","answer":{"text":"\(long)"},"by":"person"}
            """)
        let entry = AlfonChatEntry.turn(wake("long", record: .init(items: [item], omittedItems: nil)))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            window.traitOverrides.preferredContentSizeCategory = category
            window.updateTraitsIfNeeded()
            let row = Self.row(entry)
            controller.view.addSubview(row)
            defer { row.removeFromSuperview() }
            row.updateTraitsIfNeeded()
            row.layoutIfNeeded()
            let card = try #require(Self.descendants(row).compactMap { $0 as? WakeAskAnswerCard }.first)
            #expect(card.traitCollection.preferredContentSizeCategory == category)
            let labels = card.subviews.compactMap { $0 as? UILabel }
            #expect(labels.count == 2)
            for label in labels {
                #expect(label.numberOfLines == 1 && label.lineBreakMode == .byTruncatingTail)
                let width = ((label.text ?? "") as NSString).size(withAttributes: [.font: label.font as Any]).width
                #expect(width > label.bounds.width)
                #expect(label.bounds.height >= label.font.lineHeight)
            }
            let renderedBottom = row.convert(card.bounds, from: card).maxY
            #expect(abs(renderedBottom + TranscriptRowView.verticalPadding - row.bounds.height) < 1)
            let question = try #require(labels.last)
            #expect(abs(question.frame.maxY + 10 - card.bounds.height) < 1)
        }
    }

    private func askAnswerRecord() throws -> SessionWakeRecord {
        let reply = try SessionWakeRecordsReply.decode(PeerWakeFixture.answers("02-wake-records"))
        return try #require(reply.messages["msg_1"])
    }

    private func wakeItem(kind: String = "ask_answer", refs: String) throws -> SessionWakeRecord.Item {
        let json = """
            {"kind":"\(kind)","refs":\(refs),"at":1000,"excerpt":"Wake text"}
            """
        return try JSONDecoder().decode(SessionWakeRecord.Item.self, from: Data(json.utf8))
    }

    @Test func lightAndDarkAskAnswerChatAt402Points() async throws {
        let answers = try askAnswerRecord().items
        let peers = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let peer = try #require(peers.messages["msg_3"]?.items.first { $0.kind == "peer_message" })
        let sender = try #require(peer.from)
        let faces = try await Self.faces()
        AgentCreatureDirectory.shared.update([
            .init(agentID: sender.id, name: "BROCA", harness: "opencode2", session: "peer", creature: faces["agent_b"]),
        ])
        defer { AgentCreatureDirectory.shared.update([]) }
        let computer = ChatListComputer([
            .person("Can you put together the June report?", message: 1),
            .passage("A few preferences would help me finish the report.", message: 2),
            try arrival(.init(items: answers + [peer], omittedItems: nil), message: 3, answers: true),
            .passage("Thanks, I’ll use those answers for the report.", message: 4), .chat(isWorking: false),
        ])
        let path = try TestRenders.folder("ask-answer-card")

        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let (window, chat) = try mount(computer, style: style)
            defer { window.isHidden = true; window.rootViewController = nil }

            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                let views = Self.descendants(chat.view)
                return views.filter { $0 is WakeAskAnswerCard }.count == 4
                    && views.filter { $0 is ChatArrivalLineView }.count == 1
            })
            #expect(window.bounds.width == 402)
            #expect(!Self.descendants(chat.view).contains { $0 is TranscriptNoticeRowView })
            try Self.capture(window, at: path?.appendingPathComponent("chat-\(appearance).png"))
        }
    }

    @Test func lightAndDarkTypedWakeChatAt402Points() async throws {
        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let sender = try #require(records.messages["msg_1"]?.items.first?.from)
        let faces = try await Self.faces()
        AgentCreatureDirectory.shared.update([
            .init(agentID: sender.id, name: "BROCA", harness: "opencode2", session: "peer", creature: faces["agent_b"]),
        ])
        defer { AgentCreatureDirectory.shared.update([]) }
        let computer = ChatListComputer([
            .person("How is the release coming along?", message: 1), try arrival(records.messages["msg_1"], message: 2),
            .passage("The release candidate is tagged. I’m reviewing the cache change before it merges.", message: 3),
            .chat(isWorking: false),
        ])
        let directory = try TestRenders.folder("wake-cards")

        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let (window, chat) = try mount(computer, style: style) { chat in
                chat.linkScope.wakeRoomTitle = { $0 == "rm_example" ? "Release" : nil }
                chat.linkScope.openWakeRoom = { _ in }
                chat.linkScope.openWakeWorkItem = { _ in }
            }
            defer { window.isHidden = true; window.rootViewController = nil }

            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                let views = Self.descendants(chat.view)
                // The wake's seven items, each an arrival in one box.
                return views.filter { $0 is ChatArrivalLineView }.count == 7
            })
            #expect(window.bounds.width == 402)
            let views = Self.descendants(chat.view)
            #expect(!views.contains { $0 is TranscriptNoticeRowView })
            let cards = views.compactMap { $0 as? ChatArrivalLineView }
            #expect(cards.contains { $0.accessibilityLabel?.hasPrefix("Rooms, Release, 5 posts ") == true })
            for card in cards {
                #expect(window.bounds.contains(window.convert(card.bounds, from: card)))
            }
            try Self.capture(window, at: directory?.appendingPathComponent("chat-\(appearance).png"))
        }
    }

    @Test func captureChatCardFillInBothAppearances() async throws {
        let item = try JSONDecoder().decode(SessionWakeRecord.Item.self, from: Data(#"""
            {"kind":"room_post","refs":{"room":"rm_example","first_seq":1,"last_seq":2},
             "at":1000,"excerpt":"The revised layout is ready for a second look."}
            """#.utf8))
        var room = wake("room", record: .init(items: [item], omittedItems: nil))
        room.ordinal = 2
        let own = AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "own",
            text: "Can you show me the latest pass?", blockSummaries: [])
        let marked = AgentTranscriptMessage(ordinal: 3, role: "assistant", messageID: "marked",
            speaksFor: .init(agentId: "agent_b"),
            text: "I checked both sizes. The smaller header keeps the first reply in view.", blockSummaries: [])
        let askTurn = AgentTranscriptMessage(ordinal: 4, role: "assistant", messageID: "ask",
            text: "", blockSummaries: [])
        let call = AgentToolCall(name: "ask", argumentsJSON: #"{"question":"Should I use the smaller header?"}"#,
            argumentsTruncated: false, outputBytes: nil, index: 0)
        let question = try #require(TranscriptAskQuestion(call))
        let reply = AgentTranscriptMessage(ordinal: 5, role: "assistant", messageID: "reply",
            text: "The smaller header leaves more room for the cards. I can keep that spacing for the next pass.",
            blockSummaries: [])
        let entries: [AlfonChatEntry] = [.turn(own), .turn(room), .turn(marked), .ask(askTurn, call, question), .turn(reply)]
        let faces = try await Self.faces()
        AgentCreatureDirectory.shared.update([
            .init(agentID: "agent_b", name: "Mira", harness: "opencode2", session: "peer", creature: faces["agent_b"]),
        ])
        defer { AgentCreatureDirectory.shared.update([]) }
        let directory = try TestRenders.folder("chat-card-fill")

        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let (window, chat) = try mount(ChatListComputer(), style: style) { chat in
                chat.linkScope.wakeRoomTitle = { $0 == "rm_example" ? "Design Studio" : nil }
            }
            defer { window.isHidden = true; window.rootViewController = nil }
            #expect(await WatchTestSupport.eventually { chat.list.hasAnswered })
            window.layoutIfNeeded()
            // Show both the detailed wake and the Simple ask together for comparison.
            chat.emptyStateView.isHidden = true
            chat.collectionView.isHidden = false
            chat.collectionController.update(entries: entries, version: ChatDrawVersion(number: entries.count * 1_000),
                topInset: chat.collectionView.contentInset.top,
                bottomInset: chat.collectionView.contentInset.bottom - TranscriptCollectionMetrics.edgePadding,
                scrollToNewestRequest: 0)
            window.layoutIfNeeded()
            let views = Self.descendants(chat.view)
            let roomCard = try #require(views.compactMap { $0 as? WakeNoticeCard }.first {
                $0.accessibilityLabel?.hasPrefix("In Design Studio · 2 posts") == true
            })
            let markedRow = try #require(views.compactMap { $0 as? MarkedMessageRowView }.first)
            let askCard = try #require(views.compactMap { $0 as? TranscriptAskCard }.first)
            askCard.apply(.filed("ask_preview"), isOpen: true)
            #expect(window.bounds.width == 402)
            for view in [roomCard, markedRow, askCard] {
                #expect(window.bounds.contains(window.convert(view.bounds, from: view)))
            }
            try Self.capture(window, at: directory?.appendingPathComponent("app-\(appearance).png"))
        }
    }

    @Test func speaksForWakeDrawsReceivedCardWithoutChangingWorkerMessages() throws {
        let bytes = try FedManagementClient.decodeReply(body: PeerWakeFixture.wake("01-page"), method: "session.transcript_page")
        var fields = try PeerWakeFixture.object(bytes)
        var rawTurns = try #require(fields["messages"] as? [[String: Any]])
        let index = try #require(rawTurns.firstIndex { $0["messageId"] as? String == "msg_1" })
        // Derive a peer-attributed wake from the pinned notice until Prefrontal tags a sample with speaksFor.
        try #require(rawTurns[index].removeValue(forKey: "notice") != nil)
        rawTurns[index]["speaksFor"] = ["agentId": "agent_7b6a5f4e3d2c1b0a"]
        fields["messages"] = rawTurns
        let page = AgentTranscriptDecoder.decode(fields)

        let marksPath = PeerWakeFixture.directory.appendingPathComponent("Fixtures/phone-reader-notices-v2/01-page-marks.json")
        let marks = try FedManagementClient.decodeReply(body: Data(contentsOf: marksPath), method: "session.transcript_page")
        let brief = try #require(AgentTranscriptDecoder.decode(PeerWakeFixture.object(marks)).messages.first {
            $0.messageID == "msg_brief"
        })
        var steer = brief
        steer.messageID = "msg_steer"
        steer.text = "Recheck the timeout before merging."

        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let emptyRecord = SessionWakeRecord(items: [], omittedItems: nil)
        let record = try #require(records.messages["msg_1"])
        var peer = try #require(page.messages.first { $0.messageID == "msg_1" })
        peer.wakeResolution = .init(record: record)
        #expect(peer.notice == nil)
        #expect(peer.speaksFor?.agentId == "agent_7b6a5f4e3d2c1b0a")

        let links = ChatLinkScope(client: ChatListComputer())
        var opened: [ReceivedPeerMessage] = []
        links.openPeerThread = { opened.append($0) }
        let row = Self.row(.turn(peer), linkScope: links)
        let views = Self.descendants(row)
        let card = try #require(views.compactMap { $0 as? ReceivedPeerMessageCard }.first)
        let excerpt = try #require(Self.descendants(card).compactMap { $0 as? UILabel }.first { $0.numberOfLines == 3 })
        #expect(excerpt.attributedText?.string == "Can you review the store change before I merge it?")
        card.sendActions(for: .touchUpInside)
        #expect(opened.map(\.id) == ["pm_0123456789abcdef"])
        #expect(opened.map(\.sender.id) == ["agent_7b6a5f4e3d2c1b0a"])
        #expect(!views.contains { $0 is MarkedMessageRowView || $0 is TranscriptNoticeRowView })
        let notices = views.compactMap { $0 as? WakeNoticeCard }
        #expect(notices.count == 6)
        let last = try #require(notices.last)
        #expect(abs(row.convert(last.bounds, from: last).maxY + TranscriptRowView.verticalPadding - row.bounds.height) < 1)
        let received = try #require(opened.first)
        #expect(abs(card.bounds.height - ReceivedPeerMessageCard.height(for: received, width: card.bounds.width)) < 1)

        var partial = peer
        partial.wakeResolution = .init(record: .init(items: record.items, omittedItems: 1))
        let partialRow = Self.row(.turn(partial))
        let partialViews = Self.descendants(partialRow)
        #expect(partialViews.contains { $0 is ReceivedPeerMessageCard })
        let fallback = try #require(partialViews.compactMap { $0 as? MarkedMessageRowView }.first)
        #expect(abs(partialRow.convert(fallback.bounds, from: fallback).maxY + TranscriptRowView.verticalPadding - partialRow.bounds.height) < 1)

        for (before, resolution) in [(brief, SessionWakeResolution(record: nil)), (steer, .init(record: emptyRecord))] {
            var after = before
            after.wakeResolution = resolution
            let original = Self.row(.turn(before))
            let updated = Self.row(.turn(after))
            let originalMark = try #require(Self.descendants(original).compactMap { $0 as? MarkedMessageRowView }.first)
            let updatedMark = try #require(Self.descendants(updated).compactMap { $0 as? MarkedMessageRowView }.first)
            #expect(updatedMark.accessibilityLabel == originalMark.accessibilityLabel)
            #expect(updated.bounds.height == original.bounds.height)
            #expect(after.showingOnlyWakeAskAnswers == before.showingOnlyWakeAskAnswers)
        }
        #expect(peer.showingOnlyWakeAskAnswers == nil)
    }

    @Test func allReadableItemsInPinnedWakeReplaceThePlainCard() throws {
        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let record = try #require(records.messages["msg_1"])
        let row = Self.row(.turn(wake("msg_1", record: record)))
        #expect(!Self.descendants(row).contains { $0 is TranscriptNoticeRowView })
    }

    @Test func drawnWakeKindsAndHeightsMatchAtChatWidth() throws {
        let value = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let mixed = try #require(value.messages["msg_1"])
        let peer = try #require(mixed.items.first { $0.kind == "peer_message" })
        let unknown = try JSONDecoder().decode(SessionWakeRecord.Item.self, from:
            Data(#"{"kind":"future_kind","refs":{"some_future_ref":1},"at":1000,"excerpt":"A future notice"}"#.utf8))
        let legacyAnswer = try JSONDecoder().decode(SessionWakeRecord.Item.self, from:
            Data(#"{"kind":"notice","refs":{"family":"user_answer","title":"Your answer"},"at":1000,"excerpt":"The user answered the question."}"#.utf8))
        let omitted = try #require(value.messages["msg_3"])
        let standaloneKinds = mixed.items.filter { $0.kind != "peer_message" }.map {
            (SessionWakeRecord(items: [$0], omittedItems: nil), 0, 1, 0)
        }
        for (record, expectedPeer, expectedTyped, expectedPlain) in [
            (SessionWakeRecord(items: [peer], omittedItems: nil), 1, 0, 0), (mixed, 1, 6, 0),
            (SessionWakeRecord(items: [peer, peer], omittedItems: nil), 2, 0, 0),
            (SessionWakeRecord(items: [unknown], omittedItems: nil), 0, 0, 1),
            (SessionWakeRecord(items: [legacyAnswer], omittedItems: nil), 0, 1, 0),
            (omitted, 1, 1, 1), (nil, 0, 0, 1),
        ] + standaloneKinds {
            let entry = AlfonChatEntry.turn(wake("wake", record: record))
            let row = Self.row(entry)
            let views = Self.descendants(row)
            let cards = views.filter { $0 is ReceivedPeerMessageCard }
            let typed = views.filter { $0 is WakeNoticeCard }
            let notices = views.filter { $0 is TranscriptNoticeRowView }
            #expect(cards.count == expectedPeer)
            #expect(typed.count == expectedTyped)
            #expect(notices.count == expectedPlain)
            let last = try #require((cards + typed + notices).map { row.convert($0.bounds, from: $0).maxY }.max())
            #expect(abs(last + TranscriptRowView.verticalPadding - row.bounds.height) < 1)
        }
    }

    @Test func aLevelWithoutArrivalsKeepsOnlyThePersonsWords() async throws {
        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let entries: [Sample] = [
            try arrival(records.messages["msg_1"], message: 1), try arrival(records.messages["msg_4"], message: 2),
            .call("peer_send", message: 3), .person("A reader's own words", message: 4),
        ]
        let full = await Sample.drawing(entries).rows
        #expect(ChatTranscriptFixture.calls(in: full).map(\.name) == ["peer_send"])
        // A wake with a record stands in an arrivals box of its own; one with
        // no record is a plain notice line, as the desktop draws it.
        let boxes = full.filter { entry in
            if case .fold(let line) = entry { line.style == .boxTop && line.id.contains(":arrival:m1") } else { false }
        }
        #expect(boxes.count == 1)
        #expect(full.contains { entry in
            if case .fold(let line) = entry { line.style == .ride && line.id.hasPrefix("e:arrival:m2") } else { false }
        })
        #expect(full.contains { entry in
            if case .fold(let line) = entry { line.arrival != nil } else { false }
        })
        var hidden = ChatTranscriptFixture.everything
        hidden.kinds["arrivals"]?.show = false
        hidden.kinds["sent"]?.show = false
        let own = await Sample.drawing(entries, values: hidden).rows
        #expect(own.compactMap(\.replyTurn).map(\.text) == ["A reader's own words"])
        #expect(own.count == 2 && own.last == ChatFoldApplier.nowLine(""))
    }

    @Test func pinnedNoticeCardsHaveExactOrderedWordingAndRoutes() throws {
        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let record = try #require(records.messages["msg_1"])
        let links = ChatLinkScope(client: FixtureManagementClient())
        var rooms: [RoomRoute] = []
        var work: [String] = []
        links.openWakeRoom = { rooms.append($0) }
        links.openWakeWorkItem = { work.append($0) }
        var turn = wake("msg_1", record: record)
        turn.wakeRoomTitles = ["rm_example": "Release"]
        let views = Self.descendants(Self.row(.turn(turn), linkScope: links))
        let cards = views.compactMap { $0 as? WakeNoticeCard }
        let titles = ["In Release · 5 posts", "A worker asks", "A worker finished",
                      "Sidekick answered", "Approval card", "Design review finished"]
        let hints = ["Opens the room.", nil, "Opens the work item.", nil, nil, nil]
        let excerpts = record.items.dropFirst().map(\.excerpt)
        #expect(views.first { $0 is ReceivedPeerMessageCard || $0 is WakeNoticeCard } is ReceivedPeerMessageCard)
        #expect(cards.count == titles.count)
        for (index, card) in cards.enumerated() where index < titles.count {
            #expect(card.subviews.compactMap { ($0 as? UILabel)?.text } == [titles[index], excerpts[index]])
            #expect(card.accessibilityLabel == "\(titles[index]), \(excerpts[index])")
            #expect(card.accessibilityHint == hints[index])
            #expect(card.accessibilityTraits.contains(.button) == (hints[index] != nil))
            #expect(card.accessibilityActivate() == (hints[index] != nil))
        }
        #expect(rooms == [RoomRoute(roomID: "rm_example", postSeq: 40)])
        #expect(work == ["wi_example"])

        var single = wake("msg_3", record: records.messages["msg_3"])
        single.wakeRoomTitles = turn.wakeRoomTitles
        let noOpener = try #require(Self.descendants(Self.row(.turn(single))).compactMap { $0 as? WakeNoticeCard }.first)
        #expect(noOpener.subviews.compactMap { ($0 as? UILabel)?.text } == ["In Release", "Build is green."])
        #expect(noOpener.accessibilityHint == nil)
        #expect(!noOpener.accessibilityTraits.contains(.button))
        #expect(!noOpener.accessibilityActivate())
    }

    @Test func aCampaignStepHasOneDestinationAcrossToolPagesAndWakeRows() throws {
        let id = "wi:ct_wg_campaign:0:s1v"
        var opened: [String] = []
        var context = ToolComponentContext()
        context.workItemAction = { item in { opened.append(item) } }
        #expect(AppPageTarget(id: id) == .workItem(id: id))
        let action = try #require(context.itemAction(id: id))
        action()
        #expect(opened == [id])
        for invalid in ["wi_", "wi:ct_", "wi:ct_job:0", "wi:ct_job::e", "wi:ct_job:0:", "ct_job"] {
            let item = try wakeItem(kind: "work_result", refs: #"{"item":"\#(invalid)"}"#)
            #expect(item.card == nil)
            #expect(ChatArrival.arrived(item, id: "arrival", addressee: "Head")?.opens == nil)
            #expect(AppPageTarget(id: invalid) == nil)
            #expect(context.itemAction(id: invalid) == nil)
        }
    }

    @Test func campaignResultOpensTheSameWorkItemFromTheCardAndArrival() throws {
        for id in ["wi:ct_wg_campaign:0:s1", "wi:ct_wg_campaign:1:s1v", "wi:ct_wg_campaign:2:ec"] {
            let item = try wakeItem(kind: "work_result", refs: #"{"item":"\#(id)"}"#)
            let arrival = try #require(ChatArrival.arrived(item, id: "arrival", addressee: "Head"))
            #expect(arrival.opens == .workItem(id))

            var opened: [String] = []
            let links = ChatLinkScope(client: FixtureManagementClient())
            links.openWakeWorkItem = { opened.append($0) }
            let turn = wake("campaign", record: .init(items: [item], omittedItems: nil))
            let views = Self.descendants(Self.row(.turn(turn), linkScope: links))
            let card = try #require(views.compactMap { $0 as? WakeNoticeCard }.first)
            #expect(!views.contains { $0 is TranscriptNoticeRowView })
            #expect(card.accessibilityActivate())
            #expect(opened == [id])
        }
    }

    @Test func unreadableNoticeRefsKeepPlainCardBesideReadableItems() throws {
        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let readable = try #require(records.messages["msg_6"]?.items.first)
        let malformed = [
            ("room_post", [#"{}"#, #"{"room":"","first_seq":1,"last_seq":1}"#,
                           #"{"room":1,"first_seq":1,"last_seq":1}"#,
                           #"{"room":"r","first_seq":1}"#, #"{"room":"r","last_seq":1}"#,
                           #"{"room":"r","first_seq":0,"last_seq":1}"#,
                           #"{"room":"r","first_seq":-1,"last_seq":1}"#,
                           #"{"room":"r","first_seq":1,"last_seq":0}"#,
                           #"{"room":"r","first_seq":2,"last_seq":1}"#,
                           #"{"room":"r","first_seq":1.5,"last_seq":2}"#,
                           #"{"room":"r","first_seq":1,"last_seq":"2"}"#]),
            ("worker_question", [#"{}"#, #"{"ask":""}"#, #"{"ask":"wrong"}"#, #"{"ask":1}"#]),
            ("work_result", [#"{}"#, #"{"item":""}"#, #"{"item":"wrong"}"#, #"{"item":1}"#]),
            ("sidekick_answer", [#"{}"#, #"{"id":""}"#, #"{"id":1}"#]),
            ("approval_card", [#"{}"#, #"{"id":""}"#, #"{"id":1}"#]),
            ("notice", [#"{}"#, #"{"title":""}"#, #"{"title":1}"#, "null", "[]"]),
            ("future_kind", ["{}", "null"]),
        ]
        for (kind, variants) in malformed {
            for refs in variants {
                let item = try wakeItem(kind: kind, refs: refs)
                let record = SessionWakeRecord(items: [item, readable], omittedItems: nil)
                let views = Self.descendants(Self.row(.turn(wake("mixed", record: record))))
                let cards = views.compactMap { $0 as? WakeNoticeCard }
                #expect(cards.map(\.accessibilityLabel) == ["Sidekick answered, \(readable.excerpt)"], "\(kind): \(refs)")
                #expect(views.filter { $0 is TranscriptNoticeRowView }.count == 1, "\(kind): \(refs)")
            }
        }
    }

    @Test func typedWakeNoticesFollowTheNoticeSwitchEvenWithoutPeerMessages() async throws {
        let reply = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let record = try #require(reply.messages["msg_1"])
        var hidden = ChatTranscriptFixture.everything
        hidden.kinds["arrivals"]?.show = false
        for item in record.items.dropFirst() {
            for omitted in [nil, 1] {
                let entry = try arrival(.init(items: [item], omittedItems: omitted), message: 1)
                #expect(await Sample.drawing([entry]).rows.contains { row in
                    if case .fold(let line) = row { line.arrival != nil } else { false }
                })
                #expect(await Sample.drawing([entry], values: hidden).rows.isEmpty)
            }
        }
    }

    @Observable final class RoomList {
        var titles: [String: String] = [:]
    }

    @Test func roomTitleArrivesWithoutChangingTheDrawnRowHeight() async throws {
        let rooms = RoomList()
        let wakeRecord = try #require(SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records")).messages["msg_3"])
        let computer = ChatListComputer([
            .person("How is the build?", message: 1), try arrival(wakeRecord, message: 2),
            .passage("It's green.", message: 3), .chat(isWorking: false),
        ])
        let (window, chat) = try mount(computer, style: .light) { chat in
            chat.linkScope.wakeRoomTitle = { rooms.titles[$0] }
        }
        defer { window.isHidden = true; window.rootViewController = nil }

        func card() -> ChatArrivalLineView? {
            window.layoutIfNeeded()
            return Self.descendants(chat.view).compactMap { $0 as? ChatArrivalLineView }
                .first { $0.accessibilityLabel?.hasPrefix("Rooms") == true }
        }
        func cell(holding card: ChatArrivalLineView) -> UICollectionViewCell? {
            chat.collectionView.visibleCells.first { card.isDescendant(of: $0) }
        }
        try #require(await WatchTestSupport.eventually { card()?.accessibilityLabel?.hasPrefix("Rooms, Build is green.") == true })
        let placeholder = try #require(card())
        let row = try #require(cell(holding: placeholder))
        let originalFrame = row.frame
        let cardHeight = placeholder.bounds.height
        #expect(cardHeight > 0)

        rooms.titles = ["rm_example": "Release"]
        try #require(await WatchTestSupport.eventually {
            card()?.accessibilityLabel?.hasPrefix("Rooms, Release, Build is green.") == true
        })
        let named = try #require(card())
        #expect(named.bounds.height == cardHeight)
        #expect(cell(holding: named) === row)
        #expect(row.frame == originalFrame)

        rooms.titles = ["rm_example": "Renamed"]
        chat.refreshScreen()
        #expect(card()?.accessibilityLabel?.hasPrefix("Rooms, Release, Build is green.") == true)
    }

    @Test func longWakeNoticesDrawTwoLinesAtBothTextSizes() throws {
        let long = String(repeating: "Words that do not all fit on one line. ", count: 12)
        let bytes = Data(#"{"kind":"notice","refs":{"title":"\#(long)"},"at":1000,"excerpt":"\#(long)"}"#.utf8)
        let item = try JSONDecoder().decode(SessionWakeRecord.Item.self, from: bytes)
        let entry = AlfonChatEntry.turn(wake("long", record: .init(items: [item], omittedItems: nil)))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            window.traitOverrides.preferredContentSizeCategory = category
            window.updateTraitsIfNeeded()
            let row = Self.row(entry)
            controller.view.addSubview(row)
            defer { row.removeFromSuperview() }
            row.updateTraitsIfNeeded()
            row.layoutIfNeeded()
            let card = try #require(Self.descendants(row).compactMap { $0 as? WakeNoticeCard }.first)
            #expect(card.traitCollection.preferredContentSizeCategory == category)
            #expect(card.bounds.height == WakeAskAnswerCard.height)
            let labels = card.subviews.compactMap { $0 as? UILabel }
            #expect(labels.count == 2)
            for label in labels {
                #expect(label.numberOfLines == 1 && label.lineBreakMode == .byTruncatingTail)
                #expect((long as NSString).size(withAttributes: [.font: label.font as Any]).width > label.bounds.width)
                #expect(label.bounds.height >= label.font.lineHeight)
            }
            let tile = try #require(card.subviews.compactMap { $0 as? UIImageView }.first)
            #expect(tile.bounds.size == CGSize(width: 24, height: 24))
            #expect(tile.image != nil)
            let renderedBottom = row.convert(card.bounds, from: card).maxY
            #expect(abs(renderedBottom + TranscriptRowView.verticalPadding - row.bounds.height) < 1)
            let excerpt = try #require(labels.last)
            #expect(abs(excerpt.frame.maxY + 10 - card.bounds.height) < 1)
        }
    }

    @Test func workWakeReadsOnceForTheAgentAndOpensTheHeldWorkItem() async throws {
        let reply = #"{"work":[{"id":"wi_example","kind":"mason","title":"Cache change","status":"completed"}],"timeline":{"events":[]}}"#
        let client = WorkWakeDetailsClient(reply: reply, hold: true)
        let model = AgentDetailsModel(agentID: "agent_head", client: client)
        var shown: [String] = []
        let toasts = ToastCenter()
        let opener = WakeWorkItemOpener(model: model, show: { shown.append($0.id) }, toast: { toasts.show($0) })
        let links = ChatLinkScope(client: client)
        links.openWakeWorkItem = opener.open
        let records = try SessionWakeRecordsReply.decode(PeerWakeFixture.wake("02-wake-records"))
        let turn = wake("msg_1", record: records.messages["msg_1"])
        let row = Self.row(.turn(turn), linkScope: links)
        let card = try #require(Self.descendants(row).compactMap { $0 as? WakeNoticeCard }
            .first { $0.accessibilityHint == "Opens the work item." })
        #expect(model.entry(id: "wi_example") == nil)
        card.sendActions(for: .touchUpInside)
        let started = await WatchTestSupport.eventually { await client.agents == ["agent_head"] }
        if !started { await client.release() }
        try #require(started)
        #expect(shown.isEmpty)
        card.sendActions(for: .touchUpInside)
        var detailsReadStarted = false
        let detailsRead = Task { detailsReadStarted = true; await model.refresh() }
        #expect(await WatchTestSupport.eventually { detailsReadStarted })
        await client.release()
        await detailsRead.value
        #expect(await WatchTestSupport.eventually { shown == ["wi_example"] })
        #expect(await client.agents == ["agent_head"])
        #expect(toasts.current == nil)
        card.sendActions(for: .touchUpInside)
        #expect(shown == ["wi_example", "wi_example"])
        #expect(await client.agents == ["agent_head"])
    }

    @Test func workWakeToastsWhenTheRefreshDoesNotFindTheItemOrFails() async throws {
        for (reply, expected) in [(#"{"timeline":{"events":[]}}"#, "This work item isn't listed anymore."),
                                  (nil, "Couldn't load the work item. Try again.")] {
            let client = WorkWakeDetailsClient(reply: reply)
            let model = AgentDetailsModel(agentID: "agent_head", client: client)
            var shown: [String] = []
            let toasts = ToastCenter()
            let opener = WakeWorkItemOpener(model: model, show: { shown.append($0.id) }, toast: { toasts.show($0) })
            opener.open("wi_example")
            #expect(await WatchTestSupport.eventually { toasts.current?.text == expected })
            #expect(shown.isEmpty)
            #expect(await client.agents == ["agent_head"])
        }
    }

    @Test func peerExcerptDrawsOnlyInlineFormattingAndLinkLabels() throws {
        let message = ReceivedPeerMessage(id: "pm_1", sender: .init(id: "a", displayName: "Ada"),
            recipient: .init(id: "b", displayName: nil), arrivedAt: 1_000,
            excerpt: "**strong** *emphasis* `code` [label](https://example.org)\n"
                + String(repeating: "a long line of ordinary text ", count: 14))
        let card = ReceivedPeerMessageCard(message: message)
        card.frame = CGRect(x: 0, y: 0, width: 370, height: ReceivedPeerMessageCard.height(for: message, width: 370))
        card.layoutIfNeeded()
        let label = try #require(Self.descendants(card).compactMap { $0 as? UILabel }.first { $0.numberOfLines == 3 })
        let runs = try #require(label.attributedText)
        #expect(runs.string.hasPrefix("strong emphasis code label"))
        #expect(!runs.string.contains("example.org"))
        let bold = runs.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let italic = runs.attribute(.font, at: 7, effectiveRange: nil) as? UIFont
        let mono = runs.attribute(.font, at: 16, effectiveRange: nil) as? UIFont
        #expect(bold?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        #expect(italic?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
        #expect(mono?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
        #expect(label.frame.height < 3 * 20)
    }

    @Test func lightAndDarkChatAndThreadAt402Points() async throws {
        let client = Self.threadComputer([
            .person("Can we land that small cleanup?", message: 1), .passage("I’ll check with BROCA first.", message: 2),
            .arrival("Model-facing wake text", message: 3, sender: "prefrontal-core", wake: ["items": [[
                "kind": "peer_message", "refs": ["id": "pm_02"], "from": ["agent_id": "agent_b"], "to": ["agent_id": "agent_a"],
                "at": 1_793_619_300_000,
                "excerpt": "Yes — the **checks passed** and `cacheKey` stays unchanged. I left a short note in the "
                    + "[review](https://example.org/review) with the two things I tested.",
            ] as [String: Any]]]),
            .arrival("The nightly report is ready.", message: 4, sender: "prefrontal-core", wake: ["items": [[
                "kind": "future_kind", "refs": ["family": "report"],
                "at": 1_793_619_600_000, "excerpt": "The nightly report is ready.",
            ] as [String: Any]]]),
            .passage("The change is ready to review.", message: 5), .chat(isWorking: false),
        ])
        let faces = try await Self.faces()
        AgentCreatureDirectory.shared.update([
            .init(agentID: "agent_b", name: "BROCA", harness: "opencode2", session: "peer", creature: faces["agent_b"]),
            .init(agentID: "agent_a", name: "CKIOS", harness: "opencode2", session: "own", creature: faces["agent_a"]),
        ])
        defer { AgentCreatureDirectory.shared.update([]) }
        let path = try TestRenders.folder("peer-wake-renders")

        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let chat = AlfonChatViewController(agentLabel: "CKIOS", session: "peer-render-\(UUID())",
                sender: ChatScreenSupport.SilentSender(), client: client, harness: "opencode2", levelWiring: .fixture(),
                copies: .scratch, isForeground: { true })
            let host = RootNavigationController(rootViewController: chat)
            host.setNavigationBarHidden(true, animated: false)
            var pushed: PeerThreadRoute?
            chat.pushPeerThread = { [weak host] route in
                pushed = route
                host?.pushViewController(PeerThreadPage(route: route, client: client, openAgent: {}), animated: true)
            }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            // The message arrives as a row of its own in an arrivals box, with
            // the sender's creature on it.
            var card: ChatArrivalLineView?
            for _ in 0..<100 {
                window.layoutIfNeeded()
                card = Self.descendants(chat.view).compactMap { $0 as? ChatArrivalLineView }.first
                if card != nil { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            let received = try #require(card)
            let creature = AgentCreatureDirectory.shared.entries.values.first?.creature
            #expect(creature != nil && Self.descendants(received).contains { ($0 as? UIImageView)?.image === creature })
            // The plain notice is an arrival too, in a box of its own.
            #expect(Self.descendants(chat.view).filter { $0 is ChatArrivalLineView }.count >= 2)
            try Self.capture(window, at: path?.appendingPathComponent("chat-\(appearance).png"))

            received.sendActions(for: .touchUpInside)
            for _ in 0..<100 {
                if client.threadReads > (appearance == "light" ? 0 : 1) { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            let route = try #require(pushed)
            #expect(route.agentID == "agent_a" && route.otherAgentID == "agent_b" && route.messageID == "pm_02")
            #expect(chat.presentedViewController == nil && host.presentedViewController == nil)
            let stack = host
            #expect(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return EdgeSwipeBackDelegate.allowsSwipe(in: stack)
                    && stack.interactivePopGestureRecognizer?.delegate === EdgeSwipeBackDelegate.shared
            })
            #expect(stack.viewControllers.count == 2)
            let pop = try #require(stack.interactivePopGestureRecognizer)
            #expect(pop.isEnabled && pop.delegate === EdgeSwipeBackDelegate.shared)
            #expect(EdgeSwipeBackDelegate.allowsSwipe(in: stack))
            let threadTiles = Self.descendants(window).compactMap { $0 as? CreatureImageView }
                .filter { $0.bounds.width == 28 }
            #expect(threadTiles.count == 3)
            for threadTile in threadTiles {
                Self.expectTile(threadTile, side: 28)
                let frame = window.convert(threadTile.bounds, from: threadTile)
                #expect(frame.minX >= 17.5 && frame.maxX <= 384.5)
            }
            try Self.capture(window, at: path?.appendingPathComponent("thread-\(appearance).png"))
        }
    }

    @Test func peerBubblesUseCreatureFillsAndHighlightOnlyAtInitialPlacement() throws {
        let root = PeerWakeFixture.directory.deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("Alfonso/Chat/PeerThreadPage.swift"), encoding: .utf8)
        let bubble = try #require(page.components(separatedBy: "final class PeerBubble").last)
        #expect(!bubble.contains(".stroke") && !bubble.contains("borderWidth"))
        #expect(bubble.contains("highlighted ? AgentPagePalette.UIColors.amberWash : restingColor"))
        #expect(bubble.contains("restingColor = PeerThreadPage.bubbleFill(tint: tint)"))
        #expect(page.contains("let tint = own ? content.ownTint : content.otherTint"))
        #expect(bubble.contains("if selected { accessibilityTraits.insert(.selected) }"))
        #expect(page.contains("""
            guard !didPlaceInitial, model.problem == nil else { return }
                        didPlaceInitial = true
                        initialPositionPending = true
                        if model.messages.contains(where: { $0.id == focus }) {
                            highlightingFocus = true
            """))
        #expect(page.contains("guard !Task.isCancelled else { return }"))
        #expect(page.contains("if !list.center(focus, at:"))
        #expect(page.contains("Task.sleep(for: .milliseconds(600))"))
        #expect(page.contains("UIView.animate(withDuration: 1.2, delay: 0, options: .curveEaseOut)"))
        #expect(page.components(separatedBy: "highlightingFocus = true").count == 2)
    }

    @Test func peerBubbleWashesFollowTheCreatureAndDoNotChangeHeight() throws {
        let own = CreatureTint(hue: 0.07, accentSaturation: 0.5)
        let other = CreatureTint(hue: 0.60, accentSaturation: 0.5)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            func resolved(_ color: UIColor) -> UIColor { color.resolvedColor(with: traits) }
            let ownFill = resolved(PeerThreadPage.bubbleFill(tint: own))
            let otherFill = resolved(PeerThreadPage.bubbleFill(tint: other))
            #expect(ownFill == own.washColor.resolvedColor(with: traits))
            #expect(otherFill == other.washColor.resolvedColor(with: traits))
            #expect(ownFill != otherFill)
            let fallback = resolved(AgentPagePalette.UIColors.bubble)
            #expect(resolved(PeerThreadPage.bubbleFill(tint: nil)) == fallback)
            #expect(resolved(PeerThreadPage.bubbleFill(tint: .neutral)) == fallback)
        }
        let route = PeerThreadRoute(computerKey: nil, agentID: "agent_a", otherAgentID: "agent_b",
            agentName: "ALF", otherName: "THALAMUS", messageID: "")
        let page = PeerThreadPage(route: route, client: nil, openAgent: {})
        let message = try JSONDecoder().decode(PeerThreadMessage.self, from: Data(#"{"id":"m","fromAgentId":"agent_a","toAgentId":"agent_b","body":"A message long enough to wrap onto another line in this conversation.","sentAt":1000,"read":true}"#.utf8))
        for side in [true, false] {
            let layout = BubbleLayout(message: message, width: 366, category: .large)
            let heights = [nil, own, other].map { tint in
                let bubble = PeerBubble(layout: layout, own: side, name: side ? page.ownName : page.otherName,
                                        creature: nil, tint: tint, selected: false, highlighted: false)
                bubble.frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
                bubble.layoutIfNeeded()
                return bubble.subviews.first?.frame.height ?? 0
            }
            #expect(heights[0] > 0)
            #expect(heights[0] == heights[1] && heights[1] == heights[2])
        }
    }

    @Test func peerBubbleFillUpdatesWhenTheCreatureArrives() async throws {
        AgentCreatureDirectory.shared.update([])
        defer { AgentCreatureDirectory.shared.update([]) }
        let route = PeerThreadRoute(computerKey: nil, agentID: "agent_a", otherAgentID: "agent_b",
            agentName: "ALF", otherName: "THALAMUS", messageID: "")
        let client = Self.threadComputer()
        let host = PeerThreadPage(route: route, client: client, openAgent: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return client.threadReads > 0 && Self.descendants(window).contains { $0 is CreatureImageView }
        })
        func pixel() -> Data {
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).pngData { context in
                context.cgContext.translateBy(x: -70, y: -180)
                window.layer.render(in: context.cgContext)
            }
        }
        let before = pixel()
        let faces = try await Self.faces()
        // The home screen hands the directory each creature together with the
        // tint it prepared from the creature's background colour.
        let tint = CreatureTint(lightBackground: .init(red: 0xD9, green: 0xEC, blue: 0xF7),
                                darkBackground: .init(red: 0x14, green: 0x2A, blue: 0x38), accentSaturation: 0.5)
        AgentCreatureDirectory.shared.update([
            .init(agentID: "agent_a", name: "ALF", harness: "opencode2", session: "own",
                  creature: faces["agent_a"], tint: tint),
        ])
        #expect(await WatchTestSupport.eventually { pixel() != before })
    }

    @Test func renderConversationHeaderAt402Points() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CONVERSATION_HEADER_RENDER_DIR"]
                ?? environment["TEST_RUNNER_CONVERSATION_HEADER_RENDER_DIR"], !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let faces = try await Self.faces()
        AgentCreatureDirectory.shared.update([
            .init(agentID: "agent_b", name: "THALAMUS", harness: "opencode2", session: "peer", creature: faces["agent_b"]),
            .init(agentID: "agent_a", name: "ALF", harness: "opencode2", session: "own", creature: faces["agent_a"]),
        ])
        defer { AgentCreatureDirectory.shared.update([]) }
        let route = PeerThreadRoute(computerKey: nil, agentID: "agent_a", otherAgentID: "agent_b",
            agentName: "ALF", otherName: "THALAMUS", messageID: "pm_02")
        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let client = Self.threadComputer()
            let host = PeerThreadPage(route: route, client: client, openAgent: {})
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            for _ in 0..<100 {
                window.layoutIfNeeded()
                if client.threadReads > 0,
                   Self.descendants(window).contains(where: { $0 is CreatureImageView }) { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(client.threadReads > 0)
            try await Task.sleep(for: .milliseconds(100))
            try Self.capture(window, at: directory.appendingPathComponent("conversation-highlight-\(appearance).png"))
            try await Task.sleep(for: .seconds(2))
            try Self.capture(window, at: directory.appendingPathComponent("conversation-settled-\(appearance).png"))
        }
    }

    /// A computer that also serves the messages between two Fonsos.
    private static func threadComputer(_ entries: [Sample] = [.chat(isWorking: false)]) -> ChatListComputer {
        let computer = ChatListComputer(entries)
        computer.answer(.peerThread, PeerWakeFixture.renderThread)
        return computer
    }

    /// The chat of `computer` in a window as wide as an iPhone Pro. `prepare`
    /// sets what the chat is given before it is shown.
    private func mount(_ computer: ChatListComputer, style: UIUserInterfaceStyle,
                       prepare: (AlfonChatViewController) -> Void = { _ in }) throws -> (UIWindow, AlfonChatViewController) {
        let chat = AlfonChatViewController(agentLabel: "CKIOS", session: UUID().uuidString,
            sender: ChatScreenSupport.SilentSender(), client: computer, harness: "opencode2", levelWiring: .fixture(),
            copies: .scratch, isForeground: { true })
        prepare(chat)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = chat
        window.makeKeyAndVisible()
        return (window, chat)
    }

    private static func expectTile(_ tile: CreatureImageView, side: CGFloat) {
        #expect(tile.bounds.size == CGSize(width: side, height: side))
        #expect(tile.clipsToBounds && tile.layer.cornerCurve == .continuous)
        #expect(abs(tile.layer.cornerRadius - side * 0.24) < 0.001)
    }

    private static func faces() async throws -> [String: UIImage] {
        let renderer = AvatarRenderer()
        var faces: [String: UIImage] = [:]
        for (id, seed) in [("agent_a", "123456789abcdef00fedcba987654321"),
                           ("agent_b", "9874ac90a64ce488cbf0ac1a21a3ce95")] {
            let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: "peer-wake-\(id)",
                genome: String(repeating: seed, count: 64), type: classicAvatarType, version: 2)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 64, height: 64), scale: 2)
            await renderer.prepare([request])
            faces[id] = try #require(renderer.image(request))
        }
        return faces
    }

    private static func capture(_ window: UIWindow, at url: URL?) throws {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { context in
            window.layer.render(in: context.cgContext)
        }
        if let url { try png.write(to: url) }
    }

    /// With no record, an inbox notice is read from its own words: one line
    /// for each of its parts, named as the desktop names them. Another
    /// notice is one line under its sender. The lines stand in the work box,
    /// as the desktop's notice lines do.
    @Test func noticesWithNoRecordReadTheirOwnWords() async throws {
        let inbox = """
            <system-reminder>
            Inbox: 2 notices (2 wake).

            ## Room posts
            #release-notes (rm_1)
              [#4] Maple: The build is out.

            ## Peer messages
            Juniper (pm_1): The colours are tagged.
            </system-reminder>
            """
        let other = "<system-reminder>\nThe flow finished.\nIt ran twice.\n</system-reminder>"
        let lines = await Sample.drawing([
            .arrival(inbox, message: 1, sender: "prefrontal-core"), .arrival(other, message: 2, sender: "prefrontal-core"),
        ]).rows.compactMap { entry -> ChatFoldLine? in
            if case .fold(let line) = entry, line.style == .ride { line } else { nil }
        }
        #expect(lines.map(\.title) == ["Rooms", "Messages", ModuleNames.name(for: "prefrontal-core")])
        #expect(lines.map(\.details) == [["#release-notes (rm_1)"], ["Juniper (pm_1): The colours are tagged."],
                                         ["The flow finished."]])
        #expect(lines.last?.whole == "The flow finished.\nIt ran twice.")
        let boxed = lines.map(\.boxed)
        #expect(boxed == [true, true, true])
    }

    /// What reached the Fonso with the wake `record`, as an entry of the chat.
    private func arrival(_ record: SessionWakeRecord?, message: Int, answers: Bool = false) throws -> Sample {
        let wake = try record.map { try PeerWakeFixture.object(JSONEncoder().encode($0)) }
        var entry = Sample.arrival("Model-facing wake text", message: message, sender: "prefrontal-core", wake: wake)
        if answers { entry.raw.merge(["kind": "askAnswer", "simple": true]) { $1 } }
        return entry
    }

    private func wake(_ id: String, record: SessionWakeRecord?) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: 1, role: "user", messageID: id,
            notice: .init(sender: "prefrontal-core", deliveredAs: "idle_start"),
            wakeResolution: .init(record: record), text: "An older-style notice.", blockSummaries: [])
    }

    private static func row(_ entry: AlfonChatEntry, linkScope: ChatLinkScope? = nil) -> TranscriptRowView {
        let width: CGFloat = 402
        let height = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        row.render(entry: entry, linkScope: linkScope) { _ in }
        row.layoutIfNeeded()
        return row
    }

    private static func descendants(_ root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }
}

@MainActor struct PeerThreadTests {
    @Test func taggedRepliesDecodeThroughTransportAndThreadReaders() throws {
        let newest = (1...7).reversed().map { "pm_0\($0)" }
        for (name, ids) in [("two-way", newest), ("first-page", Array(newest.prefix(5))), ("next-page", ["pm_02", "pm_01"]),
                            ("unknown-agent", [])] {
            let sample = try PeerWakeFixture.thread(name)
            let raw = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
            let data = try FedManagementClient.decodeReply(body: raw, method: "peer.thread")
            let page = try PeerThreadReply.decode(data)
            #expect(page.messages.map(\.id) == ids)
            #expect(page.messages.compactMap(\.urgencyLabel) == (name == "two-way" ? ["Urgent", "Low priority"] : name == "first-page" ? ["Urgent"]
                : name == "next-page" ? ["Low priority"] : []))
            #expect((page.next != nil) == (name == "first-page") && page.newer == nil)
            if name == "two-way" {
                #expect(page.messages.first { $0.id == "pm_03" }?.replyToId == "pm_02")
                #expect(page.messages.first { $0.id == "pm_03" }?.readAt == 2100)
            }
        }
        let refused = try PeerWakeFixture.thread("refused-non-operator")
        let raw = try JSONSerialization.data(withJSONObject: #require(refused["reply"]))
        do {
            _ = try FedManagementClient.decodeReply(body: raw, method: "peer.thread")
            Issue.record("The pinned refusal decoded as success")
        } catch {
            #expect(error.managementCode == "operator_carrier_required")
        }
    }

    @Test func pagingPassesTheOpaqueCursorAndPrependsOldestFirst() async throws {
        let client = PeerThreadFixtureClient(["first-page", "next-page"])
        let thread = PeerThreadModel(client: client, agent: "agent_a", other: "agent_b", limit: 5)
        await thread.load()
        #expect(thread.messages.map(\.id) == (3...7).map { "pm_0\($0)" } && thread.newer == nil)
        await thread.load()
        #expect(thread.messages.map(\.id) == (1...7).map { "pm_0\($0)" } && thread.next == nil)
        await thread.load()
        await thread.loadNewer()
        let requests = await client.requests
        try #require(requests.count == 2)
        // The recorded second page is shorter than the first, and this phone always asks for the same length.
        for (bytes, name) in zip(requests, ["first-page", "next-page"]) {
            var expected = try #require(PeerWakeFixture.thread(name)["request"] as? [String: Any])
            expected["params"] = try #require(expected["params"] as? [String: Any]).merging(["limit": 5]) { $1 }
            #expect(try NSDictionary(dictionary: PeerWakeFixture.object(bytes)) == NSDictionary(dictionary: expected), "\(name)")
        }
    }

    /// One read brings the tapped message with others on both sides, however far back it is. Older and newer ones follow from there.
    @Test func aTappedMessageOpensInTheMiddle() async throws {
        let client = PeerThreadFixtureClient(["around-page", "around-newer-page"])
        let thread = PeerThreadModel(client: client, agent: "agent_b", other: "agent_a", limit: 3)
        await thread.load(at: "pm_03")
        #expect(thread.messages.map(\.id) == ["pm_02", "pm_03", "pm_04"])
        #expect(thread.next != nil && thread.newer != nil)
        await thread.loadNewer()
        #expect(thread.messages.map(\.id) == ["pm_02", "pm_03", "pm_04", "pm_05", "pm_06"])
        let requests = await client.requests
        let sent = try requests.map { try #require(PeerWakeFixture.object($0)["params"] as? [String: Any]) }
        #expect(sent[0]["around"] as? String == "pm_03" && sent[0]["before"] == nil)
        #expect(sent[1]["after"] as? String == "WzEsImFnZW50X2EiLCJhZ2VudF9iIiwyMDAwLCJwbV8wNCIsImFmdGVyIl0" && sent[1]["around"] == nil)
    }

    /// The tapped message was thrown away since. The conversation opens at its end then.
    @Test(arguments: ["refused-discarded-around", "refused-unknown-around", "refused-around-outside-pair"])
    func aMessageThatIsGoneOpensTheConversationAtItsEnd(_ refusal: String) async throws {
        let client = PeerThreadFixtureClient([refusal, "first-page"])
        let thread = PeerThreadModel(client: client, agent: "agent_a", other: "agent_b", limit: 2)
        await thread.load(at: "pm_gone")
        #expect(thread.problem == nil && thread.messages.count == 5)
        let last = try #require(await client.requests.last)
        let params = try #require(PeerWakeFixture.object(last)["params"] as? [String: Any])
        #expect(params["around"] == nil)
    }

    @Test func aRefusedReadCanRetryAndStillOpenAtTheTappedMessage() async throws {
        let client = PeerThreadFixtureClient(["refused-non-operator", "around-page"])
        let thread = PeerThreadModel(client: client, agent: "agent_a", other: "agent_b", limit: 3)
        await thread.load(at: "pm_03")
        #expect(thread.problem == .refused)
        #expect(thread.messages.isEmpty)
        await thread.load(at: "pm_03")
        #expect(thread.problem == nil)
        #expect(thread.messages.map(\.id) == ["pm_02", "pm_03", "pm_04"])
        #expect(await client.requests.count == 2)
    }

    /// On the page, newer messages come by themselves as the reader nears the end of what is there.
    @Test func scrollingTowardTheEndBringsNewerMessages() async throws {
        let client = ChatListComputer()
        client.answer(.peerThread) { params in
            let after = params["after"] as? String
            let numbers = after == nil ? 21...40 : 41...60
            let messages = numbers.reversed().map { number in
                ["id": "pm_\(number)", "fromAgentId": number % 2 == 0 ? "agent_a" : "agent_b", "toAgentId": number % 2 == 0 ? "agent_b" : "agent_a",
                 "body": "Message \(number)", "sentAt": 1_793_619_000_000 + number, "read": true] as [String: Any]
            }
            var result: [String: Any] = ["messages": messages]
            if after == nil { result["newer"] = "cursor_40" }
            return try JSONSerialization.data(withJSONObject: result)
        }
        let route = PeerThreadRoute(computerKey: nil, agentID: "agent_a", otherAgentID: "agent_b",
                                    agentName: "ALF", otherName: "THALAMUS", messageID: "pm_30")
        let page = PeerThreadPage(route: route, client: client, openAgent: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func reads() -> [String?] {
            client.calls.filter { $0.method == FedOperation.peerThread.rawValue }.map { $0.members["after"] }
        }
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return page.didPlaceInitial && page.list.contentSize.height > 1_200
        })
        #expect(reads() == [nil], "one read, and nothing newer before it's needed")
        let shown = page.list.contentSize.height
        #expect(await WatchTestSupport.eventually {
            page.list.contentOffset.y += 40
            window.layoutIfNeeded()
            return page.list.contentSize.height > shown + 600
        })
        #expect(reads() == [nil, "cursor_40"])
    }
}

private actor PeerThreadFixtureClient: ManagementClient {
    private let replies: [String]
    private(set) var requests: [Data] = []

    init(_ replies: [String]) { self.replies = replies }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let index = requests.count
        requests.append(try PeerWakeFixture.request(method, params))
        guard replies.indices.contains(index) else { throw ManagementCallError(message: "Unexpected request") }
        let sample = try PeerWakeFixture.thread(replies[index])
        let raw = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        return try FedManagementClient.decodeReply(body: raw, method: method)
    }
}

private enum PeerWakeFixture {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    static func wake(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent("Fixtures/phone-reader-wake-records-v1/\(name).json"))
    }

    static func answers(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent("Fixtures/phone-reader-wake-ask-answer-v1/\(name).json"))
    }

    static func thread(_ name: String) throws -> [String: Any] {
        try object(Data(contentsOf: directory.appendingPathComponent("Fixtures/peer-thread-v2/\(name).json")))
    }

    static let renderThread = #"""
        {"messages":[
          {"id":"pm_03","fromAgentId":"agent_a","toAgentId":"agent_b","body":"Thanks. I’ll keep the cleanup narrow.","sentAt":1793619540000,"read":true},
          {"id":"pm_02","fromAgentId":"agent_b","toAgentId":"agent_a","body":"Yes — the **checks passed** and `cacheKey` stays unchanged. I left a short note in the [review](https://example.org/review) with the two things I tested.","sentAt":1793619300000,"read":true,"urgency":"urgent"},
          {"id":"pm_01","fromAgentId":"agent_a","toAgentId":"agent_b","body":"Can we land that small cleanup? I want to check the migration path first.","sentAt":1793618880000,"read":true}
        ]}
        """#

    static func object(_ data: Data) throws -> [String: Any] { try ToolDisplayWire.object(data) }

    static func request(_ method: String, _ params: [String: any Sendable]) throws -> Data {
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient",
            callerDirectory: "/ambient", method: method)
        return Data("{\"method\":\"\(method)\",\"params\":".utf8) + (try wire.jsonData()) + Data("}".utf8)
    }
}

private actor WorkWakeDetailsClient: ManagementClient {
    private let reply: String?
    private var hold: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var agents: [String] = []

    init(reply: String?, hold: Bool = false) {
        self.reply = reply
        self.hold = hold
    }

    func isOperationAvailable(_ method: String) async -> Bool { method == "agent.details" }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "agent.details", let agent = params["agentId"] as? String else {
            throw ManagementCallError(message: "Unexpected request")
        }
        agents.append(agent)
        if hold { await withCheckedContinuation { waiting.append($0) } }
        guard let reply else { throw ManagementCallError(message: "Could not read work") }
        return Data(reply.utf8)
    }

    func release() {
        hold = false
        for waiter in waiting { waiter.resume() }
        waiting.removeAll()
    }
}

private extension ChatListComputer {
    var threadReads: Int { calls.filter { $0.method == FedOperation.peerThread.rawValue }.count }
}
