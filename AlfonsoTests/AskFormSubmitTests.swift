import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Plays prefrontal for one form ask: serves its record and the pending list, keeps
/// every answer the phone sends, and answers each with the next scripted
/// reply.
actor FormTestClient: ManagementClient {
    enum Reply: Sendable {
        case json(Data)
        case delayed(Data, until: AsyncStream<Void>)
        case transportFailure
    }

    private var record: Data
    private var replies: [Reply]
    private(set) var sentParams: [[String: any Sendable]] = []
    private(set) var getCalls = 0

    init(record: Data, replies: [Reply]) {
        self.record = record
        self.replies = replies
    }

    func setRecord(_ record: Data) { self.record = record }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue:
            getCalls += 1
            return record
        case FedOperation.askListPendingForUser.rawValue:
            return Data("[".utf8) + record + Data("]".utf8)
        case FedOperation.askPersistAnswer.rawValue:
            sentParams.append(params)
            guard !replies.isEmpty else { throw ManagementCallError(message: "no reply scripted") }
            switch replies.removeFirst() {
            case let .json(data): return data
            case let .delayed(data, gate):
                for await _ in gate { break }
                return data
            case .transportFailure: throw ManagementCallError(message: "connection lost")
            }
        default:
            throw ManagementCallError(message: "\(method): not served by FormTestClient")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.askKeepForLater.rawValue
    }
}

@Suite @MainActor struct AskFormSubmitTests {
    private static let requestID = "ask_form_v1_kinds"

    private static func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private static func kindsData(editing edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var raw = try AskFormVectors.object("records.json")["kinds_get"] as! [String: Any]
        edit(&raw)
        return try data(raw)
    }

    /// The open form with every kind, its draft started, as the page leaves it
    /// when it first shows the form.
    private func open(replies: [FormTestClient.Reply]) throws -> (AskListViewModel, FormTestClient, AskRequest) {
        let ask = try AskFormVectors.record("kinds_get")
        let client = FormTestClient(record: try Self.kindsData(), replies: replies)
        let model = AskListViewModel(client: client)
        model.syncFormDraft(with: ask)
        return (model, client, ask)
    }

    private func question(_ id: String, of ask: AskRequest) throws -> AskFormQuestion {
        try #require(AskForm.currentRound(of: ask)?.questions.first { $0.id == id })
    }

    @Test func theFirstTapArmsTheFormAndTheSecondSendsEveryAnswer() async throws {
        let success = try Self.data(AskFormVectors.reply("persist_answer_success"))
        let (model, client, ask) = try open(replies: [.json(success)])

        #expect(await model.submitForm(ask) == nil)
        #expect(await client.sentParams.isEmpty)
        #expect(model.isFormArmed(requestID: Self.requestID))

        _ = await model.submitForm(ask)
        let params = try #require(await client.sentParams.first)
        #expect(await client.sentParams.count == 1)
        #expect(params["requestID"] as? String == Self.requestID)
        #expect(params["expectedRevision"] as? Int == 1)
        #expect(params["answer"] == nil)
        let answers = try #require(params["answers"] as? [String: any Sendable])
        #expect(answers.count == 6)
        #expect(answers["route"] as? String == "project")
        #expect(answers["platforms"] as? [String] == ["ios", "mac"])
        #expect(answers["codename"] as? String == "Harbor")
        #expect(answers["notes"] as? String == "")
        #expect(answers["retry_window"] as? Double == 15)
        #expect(answers["rollout"] as? Double == 0.5)

        #expect(model.canAnswer(ask) == false)
        #expect(model.formDrafts[Self.requestID] == nil)
        #expect(model.actionNotice?.text == "Answers sent.")
    }

    /// The agent adds a round to a form after it was answered here: the same
    /// ask comes back pending at a newer revision and round. It opens again
    /// with the new round's questions, the note about the earlier answers
    /// goes, and the copy that was answered stays closed.
    @Test func aFollowUpRoundReopensAFormAnsweredHere() async throws {
        let success = try Self.data(AskFormVectors.reply("persist_answer_success"))
        let (model, _, ask) = try open(replies: [.json(success)])
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        #expect(model.isOpen(ask) == false)
        #expect(model.isLocallyCompleted(Self.requestID))

        let followUp = try AskFormVectors.record("kinds_get") { raw in
            raw["revision"] = 2
            raw["round"] = 2
            var rounds = raw["rounds"] as! [[String: Any]]
            rounds.append(["round": 2, "questions": [
                ["id": "extra_note", "kind": "text", "title": "One more thing", "recommended": "Nothing"],
            ]])
            raw["rounds"] = rounds
        }
        model.applyLiveRecord(followUp)
        #expect(model.isOpen(followUp), "a follow-up round stayed closed because an earlier round was answered here")
        #expect(model.canAnswer(followUp))
        #expect(model.isLocallyCompleted(Self.requestID) == false)
        #expect(model.actionNotice == nil, "the note about the earlier answers stayed on the reopened form")
        model.syncFormDraft(with: followUp)
        #expect(model.formDrafts[Self.requestID]?.round == 2)
        #expect(model.formDrafts[Self.requestID]?.values == ["extra_note": .text("Nothing")])
        #expect(model.isOpen(ask) == false, "the answered round opened again")
    }

    /// There need not be an empty list between rounds. If the second round
    /// arrives first, a late answer to the first must not remove it. Reading
    /// the identical list again won't tell the bell to restore the row.
    @Test(arguments: [false, true])
    func theFollowUpListAndThePreviousReceiptCanArriveInEitherOrder(listFirst: Bool) async throws {
        let next = try AskFormVectors.record("two_round_open_get")
        let id = next.requestID
        let records = try AskFormVectors.object("records.json")
        let open = try #require(records["two_round_open_get"] as? [String: Any])
        let rounds = try #require(open["rounds"] as? [[String: Any]])
        var first = try #require(rounds.first)
        var previous = open
        previous["round"] = 1
        previous["revision"] = 1
        previous["revisions"] = nil
        previous["updatedAtMs"] = nil
        previous["rounds"] = [first]
        var answered = previous
        answered["answeredAt"] = 6_000
        answered["answeredAtMs"] = 6_000
        answered["answer"] = "Lighthouse"
        var success = try AskFormVectors.reply("persist_answer_success")
        success["request"] = answered
        first["answers"] = nil
        previous["rounds"] = [first]

        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let client = FormTestClient(record: try Self.data(previous), replies: [
            .delayed(try Self.data(success), until: gate.stream),
        ])
        let model = AskListViewModel(client: client)
        var visible: [AskRequest] = []
        model.onListChange = { visible = $0.asks }
        model.onAskSettled = { id in visible.removeAll { $0.requestID == id } }
        try #require(await model.refresh())
        let ask = try #require(model.asks.first)
        try #require(ask.requestID == id && ask.round == 1)
        model.syncFormDraft(with: ask)
        model.setFormValue(.text("Lighthouse"), question: "codename", requestID: id)
        _ = await model.submitForm(ask)
        let sending = Task { _ = await model.submitForm(ask) }
        try await readTestProgress { await client.sentParams.count == 1 }

        func deliverNextList() async throws {
            await client.setRecord(try Self.data(open))
            try #require(await model.refresh())
            try #require(model.asks.first?.round == 2)
            model.syncFormDraft(with: next)
            model.setFormValue(.choice("friday"), question: "launch_day", requestID: id)
        }
        if listFirst { try await deliverNextList() }
        gate.continuation.finish()
        await sending.value
        if !listFirst { try await deliverNextList() }
        try #require(await model.refresh())
        #expect(model.asks.map(\.round) == [2])
        #expect(visible.map(\.round) == [2])
        #expect(model.liveRecord(for: id)?.revision == 2)
        #expect(model.actionNotice == nil)
        #expect(model.formDrafts[id]?.values["launch_day"] == .choice("friday"))
        #expect(model.canAnswer(next))
        #expect(!model.isOpen(ask))
        #expect(!model.isLocallyCompleted(id))
        #expect(await client.sentParams.count == 1)
    }

    /// An ask learned settled while this phone held no copy of it stays closed
    /// for the session: with no settled copy to compare against, a later
    /// pending copy can't be told apart from a stale one.
    @Test func anAskSettledWithNoCopyHeldStaysClosed() throws {
        let model = AskListViewModel(client: FormTestClient(record: try Self.kindsData(), replies: []))
        model.applyLiveResolution(requestID: Self.requestID, record: nil)
        let later = try AskFormVectors.record("kinds_get") { $0["revision"] = 3 }
        model.applyLiveRecord(later)
        #expect(model.isOpen(later) == false)
    }

    /// Changing an answer after the first tap means the next tap arms the new
    /// answers rather than sending them.
    @Test func changingAnAnswerAfterArmingArmsAgain() async throws {
        let success = try Self.data(AskFormVectors.reply("persist_answer_success"))
        let (model, client, ask) = try open(replies: [.json(success)])
        _ = await model.submitForm(ask)
        model.setFormValue(.text("Atlas"), question: "codename", requestID: Self.requestID)
        #expect(model.isFormArmed(requestID: Self.requestID) == false)

        _ = await model.submitForm(ask)
        #expect(await client.sentParams.isEmpty)
        _ = await model.submitForm(ask)
        let answers = try #require(await client.sentParams.first?["answers"] as? [String: any Sendable])
        #expect(answers["codename"] as? String == "Atlas")
    }

    @Test func aFormWithAProblemIsNotSent() async throws {
        let (model, client, ask) = try open(replies: [])
        model.setFormValue(.number("61"), question: "retry_window", requestID: Self.requestID)
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        #expect(await client.sentParams.isEmpty)
        #expect(model.status == .failed(AskListViewModel.formNeedsChangesText))
        #expect(model.formProblem(for: try question("retry_window", of: ask), requestID: Self.requestID)
                == .outOfRange(min: 5, max: 60))
    }

    /// Prefrontal's refusal marks each question it names, and changing that answer
    /// clears the mark.
    @Test func coreRefusalsMarkTheirQuestions() async throws {
        var refusal = try AskFormVectors.reply("persist_answer_invalid_answers")
        refusal["errors"] = (refusal["errors"] as! [[String: Any]]).filter { $0["question_id"] as? String != "ghost" }
        let (model, client, ask) = try open(replies: [.json(try Self.data(refusal))])
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)

        let route = try question("route", of: ask)
        #expect(model.formProblem(for: route, requestID: Self.requestID) == .notAnOption)
        #expect(model.formProblem(for: try question("retry_window", of: ask), requestID: Self.requestID)
                == .offStep(step: 5, from: 5))
        #expect(model.status == .failed(AskListViewModel.formNeedsChangesText))
        #expect(model.canAnswer(ask))
        #expect(await client.getCalls == 0)

        model.setFormValue(.choice("admin"), question: "route", requestID: Self.requestID)
        #expect(model.formProblem(for: route, requestID: Self.requestID) == nil)
    }

    /// A refusal naming a question the phone's copy has but prefrontal's form no
    /// longer has means the form changed, so the form is read again.
    @Test func aRefusalOfAQuestionTheFormNoLongerHasReadsTheFormAgain() async throws {
        let refusal = try Self.data(AskFormVectors.reply("persist_answer_invalid_answers"))
        let (model, client, ask) = try open(replies: [.json(refusal)])
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        #expect(await client.getCalls == 1)
        #expect(model.status == .failed(AskListViewModel.formChangedText))
    }

    /// Prefrontal answers a form that changed after it was read with a conflict
    /// carrying the open form as it is now: the person's answers move onto its
    /// new revision with no further read, and nothing is settled.
    @Test func aFormThatChangedMovesTheAnswersOntoItsNewRevision() async throws {
        let current = try JSONSerialization.jsonObject(with: Self.kindsData { $0["revision"] = 2 })
        let changed = try Self.data([
            "ok": false, "code": "conflict", "request": current, "error": "The form changed.",
        ])
        let (model, client, ask) = try open(replies: [.json(changed)])
        model.setFormValue(.text("Atlas"), question: "codename", requestID: Self.requestID)
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)

        #expect(await client.getCalls == 0)
        #expect(model.status == .live)
        #expect(model.actionNotice?.text == "This question was updated. Please look at it again.")
        let draft = try #require(model.formDrafts[Self.requestID])
        #expect(draft.revision == 2)
        #expect(draft.values["codename"] == .text("Atlas"))
        #expect(model.canAnswer(ask))
    }

    /// The same conflict on a form already answered means the earlier answer
    /// stands: the form is settled and its draft let go.
    @Test func aConflictOnAnAnsweredFormSettlesIt() async throws {
        let conflict = try Self.data(AskFormVectors.reply("persist_answer_conflict"))
        let (model, _, ask) = try open(replies: [.json(conflict)])
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)

        #expect(model.canAnswer(ask) == false)
        #expect(model.formDrafts[Self.requestID] == nil)
        #expect(model.actionNotice?.text == "Already settled. Showing what was recorded.")
    }

    /// After a lost reply the form is read, and answers recorded as sent read
    /// as sent.
    @Test func aLostReplyRecordedAsSentReadsAsSent() async throws {
        let model = try await sendLosingTheReply(recordedAsSent: true)
        #expect(model.actionNotice?.text == "Answers sent.")
    }

    /// After a lost reply the form is read, and other recorded answers read as
    /// answers made elsewhere.
    @Test func aLostReplyRecordedOtherwiseReadsAsAnsweredElsewhere() async throws {
        let model = try await sendLosingTheReply(recordedAsSent: false)
        #expect(model.actionNotice?.text == "Already answered. Showing the recorded answers.")
    }

    /// Sends the untouched form, loses the reply, and has prefrontal's record show
    /// the form answered: with the phone's answers, or with another route.
    private func sendLosingTheReply(recordedAsSent: Bool) async throws -> AskListViewModel {
        let (model, client, ask) = try open(replies: [.transportFailure])
        await client.setRecord(try Self.kindsData { raw in
            raw["answeredAt"] = 2_000
            var rounds = raw["rounds"] as! [[String: Any]]
            rounds[0]["answers"] = [
                "route": ["source": "person", "value": recordedAsSent ? "project" : "admin"],
                "platforms": ["source": "person", "value": ["ios", "mac"]],
                "codename": ["source": "person", "value": "Harbor"],
                "notes": ["source": "person", "value": ""],
                "retry_window": ["source": "person", "value": 15.0],
                "rollout": ["source": "person", "value": 0.5],
            ]
            raw["rounds"] = rounds
        })
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        #expect(await client.sentParams.count == 1)
        #expect(model.canAnswer(ask) == false)
        return model
    }
}
