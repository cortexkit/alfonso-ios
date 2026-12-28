import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The rules of a form's answers on the phone, on prefrontal's served forms: what
/// starts preset, what may be sent and in which shape, and what happens to the
/// person's choices when the agent changes the form.
struct AskFormDraftTests {
    private func kinds() throws -> AskRequest { try AskFormVectors.record("kinds_get") }

    private func number(_ draft: AskFormDraft, _ id: String) -> Double? {
        guard case let .number(text)? = draft.values[id] else { return nil }
        return AskForm.number(from: text)
    }

    @Test func aFormStartsFromItsRecommendedAnswers() throws {
        let draft = try #require(AskFormDraft(ask: kinds()))
        #expect(draft.round == 1)
        #expect(draft.revision == 1)
        #expect(draft.values["route"] == .choice("project"))
        #expect(draft.values["platforms"] == .choices(["ios", "mac"]))
        #expect(draft.values["codename"] == .text("Harbor"))
        #expect(draft.values["notes"] == .text(""))
        #expect(number(draft, "retry_window") == 15)
        #expect(number(draft, "rollout") == 0.5)
        #expect(draft.touched.isEmpty)
    }

    /// Sending the untouched form sends every recommendation explicitly, with a
    /// list of options in the order the question lists them.
    @Test func theStartingAnswersAreSentOnePerQuestion() throws {
        let ask = try kinds()
        var draft = try #require(AskFormDraft(ask: ask))
        let round = try #require(AskForm.currentRound(of: ask))
        #expect(draft.wireAnswers(for: round) == [
            "route": .string("project"),
            "platforms": .strings(["ios", "mac"]),
            "codename": .string("Harbor"),
            "notes": .string(""),
            "retry_window": .number(15),
            "rollout": .number(0.5),
        ])
        draft.values["platforms"] = .choices(["web", "ios"])
        #expect(draft.wireAnswers(for: round)?["platforms"] == .strings(["ios", "web"]))
    }

    @Test func numbersOutsideTheirRangeOrStepsAreHeldBack() throws {
        let ask = try kinds()
        var draft = try #require(AskFormDraft(ask: ask))
        let round = try #require(AskForm.currentRound(of: ask))
        let retry = try #require(round.questions.first { $0.id == "retry_window" })
        let rollout = try #require(round.questions.first { $0.id == "rollout" })

        draft.values["retry_window"] = .number("65")
        #expect(draft.problem(for: retry) == .outOfRange(min: 5, max: 60))
        draft.values["retry_window"] = .number("7.5")
        #expect(draft.problem(for: retry) == .notWhole)
        draft.values["retry_window"] = .number("7")
        #expect(draft.problem(for: retry) == .offStep(step: 5, from: 5))
        draft.values["retry_window"] = .number("ten")
        #expect(draft.problem(for: retry) == .notANumber)
        #expect(draft.wireAnswers(for: round) == nil)
        draft.values["retry_window"] = .number("20")
        #expect(draft.problem(for: retry) == nil)

        draft.values["rollout"] = .number("0.3")
        #expect(draft.problem(for: rollout) == .offStep(step: 0.25, from: 0))
        draft.values["rollout"] = .number("0.75")
        #expect(draft.problem(for: rollout) == nil)
        #expect(draft.wireAnswers(for: round)?["rollout"] == .number(0.75))
    }

    @Test func textLongerThanItsLimitIsHeldBack() throws {
        let ask = try kinds()
        var draft = try #require(AskFormDraft(ask: ask))
        let round = try #require(AskForm.currentRound(of: ask))
        let codename = try #require(round.questions.first { $0.id == "codename" })
        let notes = try #require(round.questions.first { $0.id == "notes" })

        draft.values["codename"] = .text(String(repeating: "a", count: 200))
        #expect(draft.problem(for: codename) == nil)
        draft.values["codename"] = .text(String(repeating: "a", count: 201))
        #expect(draft.problem(for: codename) == .tooLong(limit: 200))
        draft.values["notes"] = .text(String(repeating: "b", count: 2_001))
        #expect(draft.problem(for: notes) == .tooLong(limit: 2_000))
        #expect(draft.wireAnswers(for: round) == nil)
    }

    /// A recommendation that isn't one of the options leaves the question
    /// unanswered until the person chooses; the form can't be sent until then.
    @Test func aChoiceWithoutAValidRecommendationMustBeMade() throws {
        let ask = try AskFormVectors.record("kinds_get") { raw in
            var rounds = raw["rounds"] as! [[String: Any]]
            var questions = rounds[0]["questions"] as! [[String: Any]]
            questions[0]["recommended"] = "gone"
            rounds[0]["questions"] = questions
            raw["rounds"] = rounds
        }
        let draft = try #require(AskFormDraft(ask: ask))
        let round = try #require(AskForm.currentRound(of: ask))
        #expect(draft.values["route"] == .choice(nil))
        #expect(draft.problem(for: round.questions[0]) == .chooseOne)
        #expect(draft.wireAnswers(for: round) == nil)
    }

    /// A question of a kind this build doesn't know gets no value, so the
    /// phone never sends one and prefrontal applies the recommendation.
    @Test func aQuestionOfAnUnknownKindIsLeftToItsRecommendation() throws {
        let ask = try AskFormVectors.record("unknown_kind_get")
        let draft = try #require(AskFormDraft(ask: ask))
        let round = try #require(AskForm.currentRound(of: ask))
        #expect(draft.values.keys.sorted() == ["note"])
        #expect(draft.wireAnswers(for: round) == ["note": .string("")])
    }

    /// When the agent revises the form, what the person changed is kept, a
    /// removed option is dropped, and an untouched question follows its new
    /// recommendation.
    @Test func aRevisedFormKeepsTheAnswersThePersonChanged() throws {
        var draft = try #require(AskFormDraft(ask: kinds()))
        draft.values["codename"] = .text("Atlas")
        draft.values["platforms"] = .choices(["web", "mac"])
        draft.touched = ["codename", "platforms"]
        let revised = try AskFormVectors.record("kinds_get") { raw in
            raw["revision"] = 2
            var rounds = raw["rounds"] as! [[String: Any]]
            var questions = rounds[0]["questions"] as! [[String: Any]]
            questions[1]["options"] = [["id": "ios", "label": "Ship on iOS"], ["id": "mac", "label": "Ship on Mac"]]
            questions[4]["recommended"] = 30
            rounds[0]["questions"] = questions
            raw["rounds"] = rounds
        }
        let carried = try #require(draft.carried(onto: revised))
        #expect(carried.revision == 2)
        #expect(carried.values["codename"] == .text("Atlas"))
        #expect(carried.values["platforms"] == .choices(["mac"]))
        #expect(number(carried, "retry_window") == 30)
        #expect(carried.values["route"] == .choice("project"))
        #expect(carried.touched == ["codename", "platforms"])
    }

    /// A chosen option the agent removed is not swapped for another: the
    /// question waits for the person to choose again.
    @Test func aRemovedChoiceIsChosenAgain() throws {
        var draft = try #require(AskFormDraft(ask: kinds()))
        draft.values["route"] = .choice("admin")
        draft.touched = ["route"]
        let revised = try AskFormVectors.record("kinds_get") { raw in
            raw["revision"] = 2
            var rounds = raw["rounds"] as! [[String: Any]]
            var questions = rounds[0]["questions"] as! [[String: Any]]
            questions[0]["options"] = [["id": "project", "label": "Use the project route"]]
            rounds[0]["questions"] = questions
            raw["rounds"] = rounds
        }
        let carried = try #require(draft.carried(onto: revised))
        #expect(carried.values["route"] == .choice(nil))
    }

    /// A new round brings new questions, each starting from its
    /// recommendation.
    @Test func aNewRoundStartsFromItsRecommendations() throws {
        let open = try AskFormVectors.record("two_round_open_get")
        let firstRound = try AskFormVectors.record("two_round_open_get") { raw in
            raw["round"] = 1
            raw["revision"] = 1
            var rounds = raw["rounds"] as! [[String: Any]]
            rounds[0]["answers"] = nil
            raw["rounds"] = [rounds[0]]
        }
        var draft = try #require(AskFormDraft(ask: firstRound))
        draft.values["codename"] = .text("Lighthouse")
        draft.touched = ["codename"]
        let carried = try #require(draft.carried(onto: open))
        #expect(carried.round == 2)
        #expect(carried.values["launch_day"] == .choice("monday"))
        #expect(number(carried, "beta_seats") == 100)
        #expect(carried.values["codename"] == nil)
        #expect(AskForm.earlierRounds(of: open).map(\.round) == [1])
    }

    @Test func steppingStaysOnTheStepsAndInsideTheRange() throws {
        let round = try #require(AskForm.currentRound(of: kinds()))
        let retry = try #require(round.questions.first { $0.id == "retry_window" })
        let rollout = try #require(round.questions.first { $0.id == "rollout" })
        #expect(AskForm.stepped(15, by: 1, for: retry) == 20)
        #expect(AskForm.stepped(15, by: -1, for: retry) == 10)
        #expect(AskForm.stepped(60, by: 1, for: retry) == 60)
        #expect(AskForm.stepped(5, by: -1, for: retry) == 5)
        #expect(AskForm.stepped(nil, by: 1, for: retry) == 20)
        #expect(AskForm.stepped(0.5, by: 1, for: rollout) == 0.75)
        #expect(AskForm.stepped(1, by: 1, for: rollout) == 1)
    }

    @Test func typedNumbersReadWithEitherDecimalMark() {
        let us = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        #expect(AskForm.number(from: "1.5", locale: us) == 1.5)
        #expect(AskForm.number(from: "1,5", locale: us) == 1.5)
        #expect(AskForm.number(from: "1,5", locale: de) == 1.5)
        #expect(AskForm.number(from: "1.5", locale: de) == 1.5)
        #expect(AskForm.number(from: " 20 ", locale: us) == 20)
        #expect(AskForm.number(from: "", locale: us) == nil)
        #expect(AskForm.number(from: "1,000.5", locale: us) == nil)
        #expect(AskForm.number(from: "abc", locale: us) == nil)
    }

    @Test func recordedAnswersReadInTheQuestionsOwnWords() throws {
        let ask = try AskFormVectors.record("answered_get")
        let round = try #require(ask.rounds?.first)
        func text(_ id: String) throws -> String {
            let question = try #require(round.questions.first { $0.id == id })
            let answer = try #require(round.answers?[id])
            return AskForm.answerText(answer.value, for: question)
        }
        #expect(try text("route") == "Split the route\nbetween two owners")
        #expect(try text("platforms") == "None")
        #expect(try text("retry_window") == "15 minutes")
        #expect(try text("codename") == "Harbor\nsecond line")

        let unknown = try AskFormVectors.record("unknown_kind_answered_get")
        let unknownRound = try #require(unknown.rounds?.first)
        let shade = try #require(unknownRound.questions.first { $0.id == "shade" })
        let shadeAnswer = try #require(unknownRound.answers?["shade"])
        #expect(AskForm.answerText(shadeAnswer.value, for: shade) == ##"{"hex":"#336699"}"##)
    }

    /// After a lost reply, the recorded answers count as the phone's own only
    /// if each one sent was recorded with the same value as the person's.
    @Test func recordedAnswersMatchOnlyWhatThePhoneSent() throws {
        let answered = try AskFormVectors.record("answered_get")
        let recorded = answered.rounds?.first?.answers
        let sent: [String: AskFormAnswerValue] = [
            "route": .string("split"), "codename": .string("Harbor\nsecond line"), "platforms": .strings([]),
        ]
        #expect(AskFormAnswerValue.recorded(recorded, match: sent))
        #expect(AskFormAnswerValue.recorded(recorded, match: ["route": .string("admin")]) == false)
        // Recorded as the recommendation, not as the person's answer.
        #expect(AskFormAnswerValue.recorded(recorded, match: ["retry_window": .number(15)]) == false)
    }
}
