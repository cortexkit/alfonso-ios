import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

enum OwnAnswerVectors {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/desktop-operator-v1")

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            root.appendingPathComponent("\(name).json"))) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        let raw = try #require(sample(name)["reply"])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: raw), method: FedOperation.askPersistAnswer.rawValue)
    }

    static func answered(_ kind: String) throws -> AskRequest {
        let outcome = try AskReplies.formOutcome(reply("ask-persist-answer-form-\(kind)-own"))
        guard case let .answered(ask, _) = outcome else { throw ManagementCallError(message: "not answered") }
        return ask
    }

    static func open(_ kind: String) throws -> AskRequest {
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(answered(kind))) as? [String: Any])
        for key in ["answer", "answeredAt", "answeredAtMs", "answeredBy"] { raw[key] = nil }
        var rounds = try #require(raw["rounds"] as? [[String: Any]])
        rounds[0]["answers"] = nil
        raw["rounds"] = rounds
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    static func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

@Suite @MainActor
struct AskFormOwnAnswerTests {
    @Test func productionWireCasesEncodeTheExactSampleRequests() async throws {
        let cases: [(String, AskFormAnswerValue)] = [
            ("single", .own(" Ship the web build alone this week ")),
            ("multi", .choices([.option("b"), .own(" Only the internal beta group "), .option("a")])),
        ]
        for (kind, value) in cases {
            let name = "ask-persist-answer-form-\(kind)-own"
            let ask = try OwnAnswerVectors.answered(kind)
            let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [.json(try OwnAnswerVectors.reply(name))])
            _ = try await client.persistFormAnswers(requestID: ask.requestID, expectedRevision: 1, answers: ["pick": value])
            var params = try #require(await client.sentParams.first)
            // Use the sample request's fixed timestamp for this comparison.
            params["answeredAt"] = 2000
            let actual: [String: Any] = ["method": FedOperation.askPersistAnswer.rawValue, "params": params]
            let expected = try #require(OwnAnswerVectors.sample(name)["request"])
            #expect(try OwnAnswerVectors.canonical(actual) == OwnAnswerVectors.canonical(expected))
        }
    }

    @Test func draftsTrimAndSendOptionsInListedOrderWithOwnLast() throws {
        for kind in ["single", "multi"] {
            let ask = try OwnAnswerVectors.open(kind)
            let round = try #require(ask.rounds?.first)
            var draft = try #require(AskFormDraft(ask: ask))
            let text = kind == "single" ? "Ship the web build alone this week" : "Only the internal beta group"
            draft.values["pick"] = kind == "single" ? .own(" \n\(text) \n") : .choicesWithOwn(["b", "a"], " \n\(text) \n")
            let sent = try #require(draft.wireAnswers(for: round))
            let expected: AskFormAnswerValue = kind == "single" ? .own(text)
                : .choices([.option("a"), .option("b"), .own(text)])
            #expect(sent == ["pick": expected])
            let stored = try OwnAnswerVectors.answered(kind).rounds?.first?.answers
            #expect(AskFormAnswerValue.recorded(stored, match: sent))
            #expect(!AskFormAnswerValue.recorded(stored, match: ["pick": .own("Different words")]))
        }
    }

    @Test func ownAnswersValidateTrimmedUnicodeScalarLengthAndNeverUseTheDefault() throws {
        for kind in ["single", "multi"] {
            let ask = try OwnAnswerVectors.open(kind)
            let round = try #require(ask.rounds?.first)
            let question = try #require(round.questions.first)
            var draft = try #require(AskFormDraft(ask: ask))
            for (text, expected) in [(" \n\t", AskForm.Problem.ownAnswerEmpty),
                                     (String(repeating: "e\u{301}", count: 101), .ownAnswerTooLong)] {
                draft.values["pick"] = kind == "single" ? .own(text) : .choicesWithOwn(["a"], text)
                #expect(draft.problem(for: question) == expected)
                #expect(draft.wireAnswers(for: round) == nil)
            }
            let boundary = " \n" + String(repeating: "e\u{301}", count: 100) + " \n"
            draft.values["pick"] = kind == "single" ? .own(boundary) : .choicesWithOwn([], boundary)
            #expect(draft.problem(for: question) == nil)
            #expect(draft.wireAnswers(for: round)?["pick"] != .string("a"))
        }
    }

    @Test func answeredRoundsShowThePersonsWordsNotJSONOrOptionIDs() throws {
        let single = try OwnAnswerVectors.answered("single")
        let multi = try OwnAnswerVectors.answered("multi")
        for (ask, expected) in [
            (single, "Your answer: “Ship the web build alone this week”"),
            (multi, "A, B. Your answer: “Only the internal beta group”"),
        ] {
            let round = try #require(ask.rounds?.first)
            let value = try #require(round.answers?["pick"]?.value)
            let question = try #require(round.questions.first)
            #expect(AskForm.answerText(value, for: question) == expected)
        }
    }
}

@Suite @MainActor
struct AskFormOwnRefusalTests {
    @Test func eachServedRefusalStaysOnItsQuestionAndNeverShowsACode() async throws {
        let cases = [
            ("empty", "Write your answer, or pick an option."),
            ("too-long", "Keep it to 200 characters."),
            ("repeated", "Only one answer of your own."),
            ("non-string", "The computer can't take an answer of your own yet. Pick an option."),
            ("extra-key", "The computer can't take an answer of your own yet. Pick an option."),
        ]
        for (suffix, expected) in cases {
            let ask = try OwnAnswerVectors.open("single")
            let data = try OwnAnswerVectors.reply("refused-form-own-answer-\(suffix)")
            let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [.json(data)])
            let model = AskListViewModel(client: client)
            model.syncFormDraft(with: ask)
            model.setFormValue(.own("A valid local draft"), question: "pick", requestID: ask.requestID)
            _ = await model.submitForm(ask)
            _ = await model.submitForm(ask)
            let question = try #require(ask.rounds?.first?.questions.first)
            let problem = try #require(model.formProblem(for: question, requestID: ask.requestID))
            #expect(problem.text(for: question) == expected)
            #expect(model.formRefusals[ask.requestID]?.keys.sorted() == ["pick"])
            #expect(await client.getCalls == 0, "a choice wrong_type should not reload and erase the refusal")
            #expect(!problem.text(for: question).contains("own_answer_"))
            #expect(!problem.text(for: question).contains("wrong_type"))
            if suffix == "extra-key" {
                #expect(problem.text(for: question, computer: "Studio")
                        == "Studio can't take an answer of your own yet. Pick an option.")
            }
        }
    }

    @Test func theRefusalNamesTheComputerThatServedTheAsk() async throws {
        let ask = try OwnAnswerVectors.open("single")
        let empty = FormTestClient(record: Data("null".utf8), replies: [])
        let serving = FormTestClient(record: try JSONEncoder().encode(ask), replies: [])
        let model = AskListViewModel(clients: [empty, serving])
        _ = await model.openRecord(requestID: ask.requestID)
        let name = try #require(model.computerName(for: ask.requestID, in: ["Travel", " Studio "]))
        let question = try #require(ask.rounds?.first?.questions.first)
        let problem = AskForm.Problem(coreReason: "wrong_type", question: question)
        #expect(problem.text(for: question, computer: name)
                == "Studio can't take an answer of your own yet. Pick an option.")
        #expect(model.computerName(for: ask.requestID, in: ["Travel"]) == nil)
        #expect(model.computerName(for: ask.requestID, in: ["Travel", " \n"]) == nil)
    }

    @Test func typedWordsSurviveSwitchingToOptionsAndARevision() throws {
        for kind in ["single", "multi"] {
            let ask = try OwnAnswerVectors.open(kind)
            let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [])
            let model = AskListViewModel(client: client)
            model.syncFormDraft(with: ask)
            model.setFormValue(kind == "single" ? .own("My words") : .choicesWithOwn(["a", "b"], "My words"),
                               question: "pick", requestID: ask.requestID)
            let draft = try #require(model.formDrafts[ask.requestID])
            var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ask)) as? [String: Any])
            raw["revision"] = 2
            var rounds = try #require(raw["rounds"] as? [[String: Any]])
            var questions = try #require(rounds[0]["questions"] as? [[String: Any]])
            questions[0]["options"] = [["id": "a", "label": "A"]]
            rounds[0]["questions"] = questions
            raw["rounds"] = rounds
            let revised = try JSONDecoder().decode(AskRequest.self, from: OwnAnswerVectors.canonical(raw))
            let carried = try #require(draft.carried(onto: revised))
            #expect(carried.values["pick"] == (kind == "single" ? .own("My words") : .choicesWithOwn(["a"], "My words")))
            model.setFormValue(kind == "single" ? .choice("a") : .choices(["a"]), question: "pick", requestID: ask.requestID)
            #expect(model.formDrafts[ask.requestID]?.ownTexts["pick"] == "My words")
        }
    }

    @Test func changedDesktopListsAndLegacyAnswerStillDecode() throws {
        for name in ["ask-list-pending-for-user", "ask-list-without-residence"] {
            let sample = try OwnAnswerVectors.sample(name)
            let reply = try #require(sample["reply"])
            let data = try FedManagementClient.decodeReply(body: OwnAnswerVectors.canonical(reply),
                                                           method: FedOperation.askListPendingForUser.rawValue)
            let page = try AskListPage.decode(reply: data)
            #expect(page.unreadable.isEmpty)
            #expect(page.asks.count == (name == "ask-list-pending-for-user" ? 4 : 1))
            if name == "ask-list-pending-for-user" {
                #expect(page.asks.first { $0.requestID == "ask-desk-choice" }?.deliver == "desktop")
                #expect(page.asks.filter { $0.requestID != "ask-desk-choice" }.allSatisfy { $0.deliver == "phone" })
            } else {
                #expect(page.asks.first?.deliver == "phone")
            }
        }
        let outcome = try AskReplies.formOutcome(OwnAnswerVectors.reply("ask-persist-answer-single-choice"))
        guard case let .answered(ask, _) = outcome else { Issue.record("legacy answer did not decode"); return }
        #expect(ask.answerKind == "single")
        #expect(ask.answer == "Deploy")
        #expect(ask.deliver == "desktop")
    }
}

@Suite @MainActor
struct AskFormOwnReconcileTests {
    @Test func aLostReplyRecognizesTheStoredOwnAnswer() async throws {
        for kind in ["single", "multi"] {
            let ask = try OwnAnswerVectors.open(kind)
            let stored = try OwnAnswerVectors.answered(kind)
            let client = FormTestClient(record: try JSONEncoder().encode(stored), replies: [.transportFailure])
            let model = AskListViewModel(client: client)
            model.syncFormDraft(with: ask)
            model.setFormValue(kind == "single" ? .own(" Ship the web build alone this week ")
                : .choicesWithOwn(["b", "a"], " Only the internal beta group "), question: "pick", requestID: ask.requestID)
            _ = await model.submitForm(ask)
            let result = await model.submitForm(ask)
            #expect(result?.requestID == ask.requestID)
            #expect(model.actionNotice?.text == "Answers sent.")
            #expect(model.formDrafts[ask.requestID] == nil)
            #expect(await client.sentParams.count == 1)
        }
    }
}
