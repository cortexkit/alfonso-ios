import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct SimpleAskCardTests {
    @Test func askRecordAndStateFillTheSameReservedLine() async throws {
        let question = String(repeating: "May I publish these release notes after reviewing the changes? ", count: 5)
        let call = call(["question": question, "options": ["Publish", "Hold"]])
        var opened: String?
        let (row, card, scope, records, asks) = try makeRow(call) { opened = $0 }
        let originalHeight = card.frame.height
        let originalWidth = card.frame.width
        #expect(card.accessibilityLabel?.hasSuffix("Checking…") == true)
        #expect(card.accessibilityActivate() == false)
        let title = try #require(views(card).compactMap { $0 as? UILabel }.first { $0.text == question })
        #expect(title.numberOfLines == 4 && title.lineBreakMode == .byTruncatingTail)

        let id = "ask_1111111111111111"
        records.restore(ToolDisplayCache(records: ["ask-key": #"{"askId":"ask_1111111111111111"}"#]))
        #expect(await ChatScreenSupport.eventually { card.accessibilityTraits.contains(.button) })
        asks.applyLiveRecord(try ask(id: id, question: question, answered: false))
        #expect(await ChatScreenSupport.eventually { card.accessibilityLabel?.hasSuffix("Waiting for your answer.") == true })
        let beforeAnswer = card.frame
        asks.applyLiveRecord(try ask(id: id, question: question, answered: true))
        #expect(await ChatScreenSupport.eventually { card.accessibilityLabel?.hasSuffix("You answered · Publish.") == true })
        row.layoutIfNeeded()
        #expect(card.frame == beforeAnswer && card.frame.height == originalHeight && card.frame.width == originalWidth)
        #expect(card.accessibilityHint == "Double-tap to open.")
        #expect(card.accessibilityActivate())
        #expect(opened == id)
        #expect(scope.transcriptAskEngine === asks)
    }

    @Test func failedCallAndRecordMissingTheAskIDAreNotTappable() throws {
        var failed = call(["question": "Publish the release notes?"])
        failed.isError = true
        let (_, card, _, records, _) = try makeRow(failed)
        #expect(card.accessibilityLabel?.hasSuffix("This ask wasn't filed.") == true)
        #expect(!card.accessibilityTraits.contains(.button) && !card.accessibilityActivate())
        records.restore(ToolDisplayCache(records: ["ask-key": #"{"action":"create"}"#]))
        #expect(records.transcriptAskRecord(for: call(["question": "Publish?"])) == .notFiled)
    }

    /// A question to the person has its card also at a level that hides the
    /// Fonso's calls. A call that only changes an ask is hidden with the others.
    @Test func onlyACallThatAsksHasACard() async throws {
        let rows = await ChatListSample.drawing([
            .call("ask", message: 4, part: 0, input: ["question": "Publish?"]),
            .call("ask", message: 4, part: 1, input: ["action": "dismiss", "question": "Not a new question"]),
            .call("ask", message: 4, part: 2,
                  input: ["action": "create", "form": ["title": "Release checklist",
                      "questions": [[:], [:], [:]]] as [String: Any]]),
        ], values: ChatTranscriptFixture.messagesOnly).rows
        let questions = rows.compactMap { entry -> TranscriptAskQuestion? in
            if case .ask(_, _, let question) = entry { return question }
            return nil
        }
        #expect(rows.count == 3 && rows.last == ChatFoldApplier.nowLine(""))
        #expect(questions.map(\.text) == ["Publish?", "Release checklist"])
        #expect(questions.last?.formDetail == "3 questions")
    }

    /// What the Fonso writes into the thread of an ask is for the person, so it reads like a message, once the computer says that it's there.
    @Test func wordsOnAnAskReadLikeAMessage() async throws {
        let input: [String: Any] = ["action": "append", "id": "ask_1111111111111111", "text": "Here is the **smaller** banner."]
        func rows(_ input: [String: Any], state: String? = nil, _ facts: [String: Any] = ["ask": true]) async -> [AlfonChatEntry] {
            await ChatListSample.drawing([.call("ask", message: 4, input: input, state: state, facts)]).rows
        }
        func words(_ rows: [AlfonChatEntry]) -> [TranscriptSpokenMessage] {
            rows.compactMap { if case .message(_, let words) = $0 { words } else { nil } }
        }
        let shown = words(await rows(input))
        #expect(shown.map(\.text) == ["Here is the **smaller** banner."] && shown.first?.askID == "ask_1111111111111111")
        #expect(words(await rows(input, [:])).isEmpty, "the computer didn't mark it")
        for state in ["running", "failed", "unanswered"] {
            #expect(words(await rows(input, state: state)).isEmpty, "\(state)")
        }
        #expect(words(await rows(input, ["ask": true, "inputTruncatedFields": ["text"]])).isEmpty)
        #expect(words(await rows(input.merging(["text": " "]) { $1 })).isEmpty)
        #expect(words(await rows(["action": "read", "id": "ask_1111111111111111"])).isEmpty)
    }

    @Test func theLineAboveWordsOnAnAskNamesTheQuestionAndOpensIt() async throws {
        let id = "ask_1111111111111111"
        let rows = await ChatListSample.drawing([.call("ask", message: 4, input: ["action": "append", "id": id,
            "text": "Orange stays readable next to the red of a full hour. Both are in the picture on the ask, one below the other."],
            ["ask": true])]).rows
        let entry = try #require(rows.first { if case .message = $0 { true } else { false } })
        for (style, suffix) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let client = ChatListComputer()
            let scope = ChatLinkScope(client: client)
            let asks = AskListViewModel(clients: [client])
            var opened: String?
            scope.transcriptAskEngine = asks
            scope.openTranscriptAsk = { opened = $0 }
            let row = TranscriptRowView()
            row.render(entry: entry, linkScope: scope, onSelectCall: { _ in })
            let height = TranscriptRowView.height(entry: entry, width: 402)
            row.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            row.layoutIfNeeded()
            let line = try #require(views(row).compactMap { $0 as? TranscriptOnAskLine }.first)
            #expect(line.accessibilityLabel == "On an ask")
            asks.applyLiveRecord(try ask(id: id, question: "Which color should pickup times that are nearly full have?", answered: false))
            #expect(await ChatScreenSupport.eventually {
                line.accessibilityLabel == "On the ask: Which color should pickup times that are nearly full have?"
            })
            row.layoutIfNeeded()
            let needed = row.systemLayoutSizeFitting(CGSize(width: 402, height: UIView.layoutFittingCompressedSize.height),
                                                     withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(needed - height) <= 1, "drawn \(needed), measured \(height)")
            #expect(line.frame.height == TranscriptOnAskLine.height)
            #expect(line.accessibilityActivate() && opened == id)
            try capture(row, style: style, name: "on-ask-\(suffix)")
        }
    }

    @Test func cardUsesTheStoredTerminalOutcomeAndOnlyLabelsOfferedOptions() throws {
        let question = "Publish?"
        let id = "ask_1111111111111111"
        let (_, card, _, _, _) = try makeRow(call(["question": question]))
        let cases: [([String: Any], String)] = [
            (["answeredAt": 2000, "answer": "Publish"], "You answered · Publish"),
            (["answeredAt": 2000, "answer": "A free text answer"], "You answered"),
            (["canceledAt": 2000, "resolution": "dismissed"], "Dismissed"),
            (["canceledAt": 2000, "resolution": "execution_completed"], "Cancelled"),
            (["autoProceededAt": 2000, "answer": "Publish"], "No answer · went ahead with Publish"),
            (["autoProceededAt": 2000, "answerKind": "form"], "No answer · went ahead with the recommended answers"),
            (["state": "custom_settled"], "custom_settled"),
            (["state": "answered"], "Resolved"),
        ]
        for (fields, expected) in cases {
            let object: [String: Any] = ["requestID": id, "askedAt": 1000, "question": question,
                                         "options": [["label": "Publish"]]]
            let record = try JSONDecoder().decode(AskRequest.self,
                from: JSONSerialization.data(withJSONObject: object.merging(fields) { _, new in new }))
            card.apply(.filed(id), ask: record)
            #expect(card.accessibilityLabel == "Ask: Publish? \(expected).")
            // An ask that is over heads its card "Asked you", as the desktop does.
            #expect(card.subviews.contains { ($0 as? UILabel)?.text == "Asked you" }, "\(expected)")
            card.apply(.filed(id), ask: record, isOpen: true)
            #expect(card.subviews.contains { ($0 as? UILabel)?.text == "Asks you" })
        }
    }

    @Test func aNullAskRecordClosesTheCardAndDisablesItsRoute() async throws {
        let question = "Publish?"
        let id = "ask_1111111111111111"
        let client = ChatListComputer()
        client.answer(.askGet, "null")
        let (_, card, _, records, asks) = try makeRow(call(["question": question]), client: client)
        records.restore(ToolDisplayCache(records: ["ask-key": #"{"askId":"ask_1111111111111111"}"#]))
        #expect(await ChatScreenSupport.eventually { card.accessibilityLabel == "Ask: Publish? Closed." })
        #expect(asks.closedTranscriptAsks.contains(id))
        #expect(!card.accessibilityTraits.contains(.button) && !card.accessibilityActivate())
    }

    /// The recorded question went to Ada. The card says so from the call's own
    /// record, reads the question, and opens it without asking for an answer.
    @Test func aQuestionForAnotherFonsoSaysWhoAnswersIt() async throws {
        let record = try String(contentsOf: AskRecipientSamples.folder.url.appendingPathComponent("record-open.json"), encoding: .utf8)
        let client = ChatListComputer()
        client.answer(.askGet) { _ in try AskRecipientSamples.reply("get-open") }
        var opened: String?
        let (_, card, scope, records, asks) = try makeRow(call(["question": "Should I continue?"]), client: client) { opened = $0 }
        defer { withExtendedLifetime((scope, asks)) {} }
        records.restore(ToolDisplayCache(records: ["ask-key": record]))
        #expect(await ChatScreenSupport.eventually {
            card.accessibilityLabel == "Ask to Ada: Should I continue? Waiting for Ada to answer."
        }, "\(card.accessibilityLabel ?? "")")
        #expect(card.accessibilityActivate() && opened == "ask_hire")

        // A card drawn later reads the question again, which Ada has answered.
        client.answer(.askGet) { _ in try AskRecipientSamples.reply("get-answered") }
        let (_, later, laterScope, laterRecords, laterAsks) = try makeRow(call(["question": "Should I continue?"]), client: client)
        defer { withExtendedLifetime((laterScope, laterAsks)) {} }
        laterRecords.restore(ToolDisplayCache(records: ["ask-key": record]))
        #expect(await ChatScreenSupport.eventually {
            later.accessibilityLabel == "Ask to Ada: Should I continue? Ada answered · Continue."
        }, "\(later.accessibilityLabel ?? "")")

        // An older computer answers that there is no such question to read.
        client.answer(.askGet, "null")
        let (_, unread, unreadScope, unreadRecords, unreadAsks) = try makeRow(call(["question": "Should I continue?"]), client: client)
        defer { withExtendedLifetime((unreadScope, unreadAsks)) {} }
        unreadRecords.restore(ToolDisplayCache(records: ["ask-key": record]))
        #expect(await ChatScreenSupport.eventually {
            unread.accessibilityLabel == "Ask to another Fonso: Should I continue? The other Fonso answers it, not you."
        }, "\(unread.accessibilityLabel ?? "")")
    }

    @Test func captureAskAndMixedChatScreens() async throws {
        let id = "ask_1111111111111111"
        let question = "Publish the release notes?"
        let entry = call(["question": question, "options": ["Publish", "Hold"]])
        let form = call(["action": "create", "form": ["title": "Choose the release details", "questions": [[:], [:], [:]]]])
        var failed = entry
        failed.isError = true
        for (style, suffix) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            for (name, sample, record) in [("waiting", entry, try ask(id: id, question: question, answered: false)),
                                           ("answered", entry, try ask(id: id, question: question, answered: true)),
                                           ("form", form, try ask(id: id, question: question, answered: false)),
                                           ("failed", failed, nil)] as [(String, AgentToolCall, AskRequest?)] {
                let (row, card, _, _, _) = try makeRow(sample)
                if let record { card.apply(.filed(id), ask: record, isOpen: record.isPending) }
                try capture(row, style: style, name: "\(name)-\(suffix)")
            }
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { context in
                UIColor.systemTeal.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 14, height: 14))
            }
            for (name, answered) in [("other-waiting", false), ("other-answered", true)] {
                let (row, card, _, _, _) = try makeRow(entry)
                card.apply(.filed(id), ask: try ask(id: id, question: question, answered: answered),
                           recipient: .init(id: "agent_ada", name: "Ada", answerer: "Ada", creature: picture))
                try capture(row, style: style, name: "\(name)-\(suffix)")
            }
            let entries = await ChatListSample.drawing(try recordedDialogue(), values: ChatTranscriptFixture.messagesOnly).rows
            let paper = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 1))
            var y: CGFloat = 10
            for entry in entries {
                let row = TranscriptRowView()
                row.render(entry: entry, onSelectCall: { _ in })
                let height = TranscriptRowView.height(entry: entry, width: 402)
                row.frame = CGRect(x: 0, y: y, width: 402, height: height)
                paper.addSubview(row)
                let cards = views(row).compactMap { $0 as? TranscriptAskCard }
                for card in cards {
                    let answered = card.accessibilityLabel?.contains("Make the banner narrower?") == true
                    let record = try ask(id: id, question: question, answered: answered, answer: "Make it narrower")
                    card.apply(.filed(id), ask: record, isOpen: !answered)
                }
                y += height
            }
            paper.frame.size.height = y + 10
            #expect(views(paper).contains { $0 is WakeAskAnswerCard })
            try capture(paper, style: style, name: "simple-chat-\(suffix)")
        }
    }

    private func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }

    /// A recorded chat with a message, a `say`, an ask and its answer.
    private func recordedDialogue() throws -> [ChatListSample] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-draft-11/every-kind-simple.json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(recording["entries"] as? [[String: Any]]).map(ChatListSample.init)
    }

    private func call(_ input: [String: Any], index: Int = 0) -> AgentToolCall {
        var call = AgentToolCall(name: "ask", argumentsJSON: "", argumentsTruncated: false, outputBytes: nil, index: index)
        call.input = ToolCallJSON.encode(input)
        call.callKey = "ask-key"
        call.partIndex = index
        return call
    }

    private func ask(id: String, question: String, answered: Bool, answer: String = "Publish") throws -> AskRequest {
        var fields: [String: Any] = ["requestID": id, "askedAt": 1000, "question": question, "state": "pending",
                                     "options": [["label": "Publish"], ["label": "Make it narrower"]]]
        if answered {
            fields["answeredAt"] = 2000
            fields["answer"] = answer
            fields["state"] = "answered"
        }
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func makeRow(_ call: AgentToolCall, client: ChatListComputer = ChatListComputer(),
                         open: @escaping (String) -> Void = { _ in }) throws
        -> (TranscriptRowView, TranscriptAskCard, ChatLinkScope, ToolDisplayStore, AskListViewModel) {
        let question = try #require(TranscriptAskQuestion(call))
        let scope = ChatLinkScope(client: client)
        let records = ToolDisplayStore(client: client, harness: "broca", session: "alfonso:head")
        let asks = AskListViewModel(clients: [client])
        scope.transcriptToolDisplay = records
        scope.transcriptAskEngine = asks
        scope.openTranscriptAsk = open
        let entry = AlfonChatEntry.ask(.init(ordinal: 1, role: "assistant", text: "", blockSummaries: []), call, question)
        let row = TranscriptRowView()
        row.render(entry: entry, linkScope: scope, onSelectCall: { _ in })
        row.frame = CGRect(x: 0, y: 0, width: 402, height: TranscriptRowView.height(entry: entry, width: 402))
        row.layoutIfNeeded()
        let card = try #require(views(row).compactMap { $0 as? TranscriptAskCard }.first)
        return (row, card, scope, records, asks)
    }

    private func capture(_ view: UIView, style: UIUserInterfaceStyle, name: String) throws {
        let window = UIWindow(frame: view.bounds)
        window.overrideUserInterfaceStyle = style
        window.addSubview(view)
        view.backgroundColor = AgentPagePalette.UIColors.paper
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { window.layer.render(in: $0.cgContext) }
        let data = try #require(image.pngData())
        if let directory = try TestRenders.folder("simple-stream") {
            try data.write(to: directory.appendingPathComponent(name + ".png"))
        }
    }
}
