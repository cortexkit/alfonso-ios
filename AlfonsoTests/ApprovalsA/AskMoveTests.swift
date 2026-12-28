import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a person's change of a question does while the Fonso that asked moves
/// to another computer, and right after. The question moves along with the
/// same id and revision; the old computer then answers as if it never had it.
@Suite @MainActor struct AskMoveTests {
    enum Change: String, CaseIterable, Sendable {
        case answer, form, clarification, dismissal, parking

        /// Settles the question when a computer takes it.
        var settles: Bool { self == .answer || self == .form || self == .dismissal }
        var takesPhotos: Bool { self == .answer || self == .form || self == .clarification }
        var id: String { self == .form ? "ask_form_v1_kinds" : "ask_move" }
        var undone: String {
            switch self {
            case .answer, .form: "your answer wasn't recorded"
            case .clarification: "your question wasn't sent"
            case .dismissal: "this wasn't dismissed"
            case .parking: "this wasn't parked"
            }
        }
    }

    private static let minute: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)]

    // MARK: During the move

    @Test(arguments: Change.allCases)
    func aChangeDuringAMoveIsSentAgainUntilItIsTaken(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        await studio.freeze(times: 2)
        let waits = WaitLog()
        let model = Self.model([studio], waits: waits)
        await model.refresh()

        try await Self.make(change, with: model)

        #expect(await waits.all == [.seconds(2), .seconds(4)])
        #expect(await studio.tries == 3)
        #expect(await studio.taken.count == 1)
        #expect(!model.status(for: change.id).isFailure)
        #expect(model.asks.isEmpty == change.settles)
    }

    @Test(arguments: Change.allCases)
    func aMoveThatOutlastsTheTriesSaysSoAndKeepsEverything(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        await studio.freeze(times: .max)
        let waits = WaitLog()
        let model = Self.model([studio], waits: waits)
        await model.refresh()
        let ask = try #require(model.asks.first)
        let photos = Self.addPhotos(change, to: model)
        model.preserveDraft(for: ask, clarification: "Which branch?", answer: "Yes, on Friday")
        let draft = model.preservedDraft(requestID: change.id)
        #expect(draft != nil)

        try await Self.make(change, with: model)

        #expect(await waits.all == Self.minute)
        #expect(await studio.taken.isEmpty)
        #expect(model.status(for: change.id) == .failed(
            "Lark is moving to another computer, so \(change.undone). Try again once the move is done."))
        #expect(model.isOpen(ask) && model.canAnswer(ask))
        #expect(model.asks.map(\.requestID) == [change.id])
        #expect(model.preservedDraft(requestID: change.id) == draft)
        #expect(Self.heldPhotos(change, in: model) == photos)
        if change == .form { #expect(model.formDrafts[change.id] != nil) }
    }

    @Test func aFonsoThePhoneCantNameIsStillAFonso() async throws {
        let studio = MoveComputer("studio", records: [try Self.record(.answer)])
        await studio.freeze(times: .max)
        let model = Self.model([studio])
        model.fonsoName = { _ in nil }
        await model.refresh()
        try await Self.make(.answer, with: model)
        #expect(model.status(for: Change.answer.id).message
            == "The Fonso is moving to another computer, so your answer wasn't recorded. Try again once the move is done.")
    }

    /// A review round has an outbox of its own that waits for the move, so it
    /// must hear of the refusal at the first try.
    @Test func aReviewRoundIsNotTriedAgainBelowItsOutbox() async throws {
        let url = ReviewVectors.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewDraftStore(url: url)
        try store.save(ReviewNoteDraft(kind: .comment, text: "body"), for: ReviewVectors.key)
        let computer = MovingReviewComputer()
        let outbox = ReviewRoundOutbox(store: store, resolve: { _ in computer })
        guard case .waiting = try await outbox.send(ReviewVectors.key, target: ReviewVectors.target) else {
            Issue.record("the round didn't wait for the move")
            return
        }
        #expect(await computer.calls == 1)
    }

    @Test func onlyACallerThatAsksForItWaitsForAMove() async {
        var calls = 0
        await #expect(throws: (any Error).self) {
            try await StoreBusyRetry.run(sleep: { _ in Issue.record("it waited for the move") }) {
                calls += 1
                throw MoveComputer.moving(.askPersistAnswer)
            }
        }
        #expect(calls == 1)
        #expect(MoveComputer.moving(.askPersistAnswer).storeBusyRetryDelay == nil)
        #expect(!FedFailure.moduleError(code: "agent_move_frozen").isFonsoMoving, "nothing says that prefrontal answered")
    }

    // MARK: After the move

    /// The question is read where it is now, and the same change goes there
    /// once. A file belongs to the computer that takes the answer, so the
    /// photos are uploaded to that one too.
    @Test(arguments: Change.allCases)
    func aChangeFollowsItsQuestionToTheNewComputer(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm"), spare = MoveComputer("spare")
        await spare.setAnswering(false)
        let model = Self.model([studio, spare, vm])
        await model.refresh()
        let ask = try #require(model.asks.first)
        Self.addPhotos(change, to: model)
        await studio.forget(change.id)
        await vm.hold(try Self.record(change))

        try await Self.make(change, with: model)

        #expect(await studio.taken.isEmpty)
        let taken = await vm.taken
        #expect(taken.count == 1)
        #expect(!model.status(for: change.id).isFailure)
        #expect(model.asks.isEmpty == change.settles)
        #expect(model.isOpen(ask) != change.settles)
        if change.takesPhotos {
            #expect(taken.first?.contains("vm-upload-1") == true, "the photo wasn't uploaded to the new computer")
            #expect(Self.heldPhotos(change, in: model).isEmpty)
        }
        let notice: String? = switch change {
        case .answer: "Answer sent."
        case .form: "Answers sent."
        case .dismissal: "Ask dismissed."
        case .clarification, .parking: nil
        }
        #expect(model.actionNotice?.text == notice)
        // Its files and later changes belong to the new computer, and a link
        // from an old alert opens it from there, without asking the old one.
        #expect(model.linkComputer(for: change.id) == 2)
        #expect(model.attachmentClient(for: change.id).computerID == "vm")
        if change != .dismissal {
            let asked = await studio.gets
            guard case .found = await model.openRecord(requestID: change.id) else {
                Issue.record("the link didn't open the question")
                return
            }
            #expect(await studio.gets == asked)
        }
    }

    @Test(arguments: Change.allCases)
    func aRevisedQuestionIsShownAndNothingIsSent(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        await model.refresh()
        let ask = try #require(model.asks.first)
        await studio.forget(change.id)
        await vm.hold(try Self.record(change, revision: 2))

        try await Self.make(change, with: model)

        #expect(await studio.taken.isEmpty)
        #expect(await vm.taken.isEmpty)
        let shown = model.currentRecord(opened: ask, detail: nil)
        #expect(shown.revision == 2)
        #expect(model.isOpen(shown))
        #expect(model.actionNotice?.text == AskListViewModel.askRevisedText)
        #expect(!model.status(for: change.id).isFailure)
    }

    @Test(arguments: Change.allCases)
    func aQuestionClosedOnTheNewComputerShowsHowItEnded(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        await model.refresh()
        let ask = try #require(model.asks.first)
        await studio.forget(change.id)
        await vm.hold(try Self.record(change, answer: "No"))

        try await Self.make(change, with: model)

        #expect(await vm.taken.isEmpty)
        #expect(model.asks.isEmpty)
        let shown = model.currentRecord(opened: ask, detail: nil)
        #expect(!shown.isPending && !model.isOpen(ask))
    }

    /// Nothing says that the question is gone while a computer that may have
    /// it can't be read.
    @Test(arguments: Change.allCases)
    func aNewComputerThatCantBeReachedLeavesTheQuestionOpen(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm"), spare = MoveComputer("spare")
        let model = Self.model([studio, spare, vm])
        await model.refresh()
        let ask = try #require(model.asks.first)
        let photos = Self.addPhotos(change, to: model)
        model.preserveDraft(for: ask, clarification: "Which branch?", answer: "Yes, on Friday")
        await studio.forget(change.id)
        await vm.hold(try Self.record(change))
        await vm.setAnswering(false)

        try await Self.make(change, with: model)

        let undone = change.undone.prefix(1).uppercased() + change.undone.dropFirst()
        #expect(model.status(for: change.id) == .failed(
            "Lark may have moved to a computer that can't be reached right now. \(undone)."))
        #expect(model.isOpen(ask) && model.canAnswer(ask))
        #expect(!model.isLocallyCompleted(change.id))
        #expect(model.preservedDraft(requestID: change.id) != nil)
        #expect(Self.heldPhotos(change, in: model) == photos)

        await vm.setAnswering(true)
        await model.refresh()
        #expect(model.asks.map(\.requestID) == [change.id])
        #expect(model.asks.first.map(model.isOpen) == true)
    }

    /// A worker's question stays on its computer when the Fonso moves. A
    /// "not found" from there can be older than what it has now, so it is
    /// read once more before the question is called gone.
    @Test(arguments: Change.allCases)
    func aQuestionThatStayedOnItsComputerIsNotCalledGone(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm")
        await studio.deny(times: 1)
        let model = Self.model([studio, vm])
        await model.refresh()

        try await Self.make(change, with: model)

        #expect(await studio.tries == 2)
        #expect(await studio.taken.count == 1)
        #expect(await vm.tries == 0)
        #expect(!model.status(for: change.id).isFailure)
        #expect(model.asks.isEmpty == change.settles)
    }

    @Test(arguments: Change.allCases)
    func aQuestionItsComputerStillHasIsNeverSettledAsGone(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm")
        await studio.deny(times: .max)
        let model = Self.model([studio, vm])
        await model.refresh()
        let ask = try #require(model.asks.first)

        try await Self.make(change, with: model)
        await model.refresh()

        #expect(await studio.tries == 2)
        #expect(model.isOpen(ask) && model.canAnswer(ask))
        #expect(model.asks.map(\.requestID) == [change.id])
        #expect(model.status(for: change.id).isFailure)
    }

    /// With one paired computer there is nowhere else to look.
    @Test func oneComputerReadsNothingMore() async throws {
        let studio = MoveComputer("studio", records: [try Self.record(.clarification)])
        let model = Self.model([studio])
        await model.refresh()
        await studio.forget(Change.clarification.id)
        try await Self.make(.clarification, with: model)
        #expect(await studio.gets == 0)
        #expect(model.status(for: Change.clarification.id).message == "The computer refused the question.")
    }

    // MARK: Lost replies

    /// The old computer took the call and said that the question is gone, but
    /// the reply was lost, and so was the new computer's. Each outcome is
    /// asked of the computer that got that call.
    @Test func aLostReplyIsReadFromTheComputerThatGotTheAnswer() async throws {
        let studio = MoveComputer("studio", records: [try Self.record(.answer)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        await model.refresh()
        await studio.forget(Change.answer.id)
        await vm.hold(try Self.record(.answer))
        await studio.loseNextReply()
        await vm.loseNextReply()

        try await Self.make(.answer, with: model)

        #expect(await studio.lookups == ["studio-effect"])
        #expect(await vm.lookups == ["vm-effect"])
        #expect(await vm.taken.count == 1)
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(!model.isAwaitingOutcome(Change.answer.id))
    }

    /// An answer that was saved before the move goes along with its question.
    @Test func anAnswerSavedJustBeforeTheMoveIsFoundOnTheNewComputer() async throws {
        let studio = MoveComputer("studio", records: [try Self.record(.answer)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        await model.refresh()
        await studio.forget(Change.answer.id)
        await studio.loseNextReply(outcomeKept: false)
        await vm.hold(try Self.record(.answer, answer: "Yes"))

        try await Self.make(.answer, with: model)

        #expect(await vm.taken.isEmpty)
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(!model.isOpen(try Self.decoded(.answer)))
    }

    /// The question moved, and somebody answered it there in the same words.
    /// The photo was never sent to that computer.
    @Test func theSameWordsOnTheNewComputerSayThatThePhotoStayedBehind() async throws {
        let studio = MoveComputer("studio", records: [try Self.record(.answer)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        await model.refresh()
        Self.addPhotos(.answer, to: model)
        await studio.forget(Change.answer.id)
        await vm.hold(try Self.record(.answer, answer: "Yes"))

        try await Self.make(.answer, with: model)

        #expect(await vm.taken.isEmpty)
        #expect(model.actionNotice?.text
            == "Already answered — showing the recorded answer. Your photo didn't go with it.")
        #expect(Self.heldPhotos(.answer, in: model).isEmpty)
    }

    // MARK: Gone, and back

    /// The computer that said a question is gone may list it for a moment
    /// longer. Another computer's list means that it lives there now.
    @Test(arguments: [Change.answer, .form, .dismissal])
    func aQuestionSettledAsGoneComesBackFromAnotherComputer(_ change: Change) async throws {
        let studio = MoveComputer("studio", records: [try Self.record(change)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        var listed: [String] = []
        model.onListChange = { page in listed = page.asks.map(\.requestID) }
        await model.refresh()
        let ask = try #require(model.asks.first)
        await studio.forget(change.id)
        try await Self.make(change, with: model)
        #expect(!model.isOpen(ask))
        #expect(model.asks.isEmpty)

        await studio.hold(try Self.record(change))
        await model.refresh()
        #expect(model.asks.isEmpty, "the computer that said it's gone brought it back")

        await studio.forget(change.id)
        await vm.hold(try Self.record(change))
        await model.refresh()
        #expect(model.asks.map(\.requestID) == [change.id])
        #expect(listed == [change.id])
        #expect(model.isOpen(ask) && model.canAnswer(ask))
        #expect(model.actionNotice == nil)

        try await Self.make(change, with: model)
        #expect(await vm.taken.count == 1)
        #expect(await studio.taken.isEmpty)
    }

    /// The live pipeline read a question on every computer and found none,
    /// between its leaving one and its arrival on the other.
    @Test func aQuestionThePipelineFoundNowhereComesBackToo() async throws {
        let studio = MoveComputer("studio", records: [try Self.record(.answer)])
        let vm = MoveComputer("vm")
        let model = Self.model([studio, vm])
        await model.refresh()
        await studio.forget(Change.answer.id)
        model.applyLiveResolution(requestID: Change.answer.id, record: try await model.lookUpRecord(requestID: Change.answer.id))
        #expect(!model.isOpen(try Self.decoded(.answer)))
        await vm.hold(try Self.record(.answer))
        await model.refresh()
        #expect(model.asks.first.map(model.isOpen) == true)
    }

    @Test(arguments: [Change.answer, .form, .dismissal], [0, 1])
    func aQuestionTheReaderSettledStaysAway(_ change: Change, listedBy computer: Int) async throws {
        let computers = [MoveComputer("studio", records: [try Self.record(change)]), MoveComputer("vm")]
        let model = Self.model(computers)
        await model.refresh()
        let ask = try #require(model.asks.first)
        try await Self.make(change, with: model)
        #expect(await computers[0].taken.count == 1)

        await computers[computer].hold(try Self.record(change))
        await model.refresh()
        #expect(model.asks.isEmpty)
        #expect(!model.isOpen(ask))
        // Its being gone afterwards doesn't undo that it was settled here.
        model.applyLiveResolution(requestID: change.id, record: nil)
        await computers[1].hold(try Self.record(change))
        await model.refresh()
        #expect(model.asks.isEmpty)
    }

    // MARK: Helpers

    private static func model(_ computers: [MoveComputer], waits: WaitLog = WaitLog()) -> AskListViewModel {
        let model = AskListViewModel(clients: computers, changeSleep: { await waits.add($0) })
        model.fonsoName = { _ in "Lark" }
        return model
    }

    /// Makes the change the way the page does, with both taps where it takes two.
    private static func make(_ change: Change, with model: AskListViewModel) async throws {
        let id = change.id
        let ask = try model.liveRecord(for: id) ?? decoded(change)
        switch change {
        case .answer:
            _ = await model.submitConfirmedAnswer("Yes", requestID: id)
        case .form:
            model.syncFormDraft(with: ask)
            _ = await model.submitForm(ask)
            _ = await model.submitForm(ask)
        case .clarification:
            await model.refreshClarificationAvailability(requestID: id)
            _ = await model.requestClarification(requestID: id, requestText: "Which branch?", atMs: 1_500)
        case .dismissal:
            await model.refreshDismissAvailability(requestID: id)
            for _ in 0..<2 {
                _ = await model.dismissAsk(requestID: id, askerSessionID: ask.askerSessionID, expectedRevision: ask.revision ?? 1)
            }
        case .parking:
            await model.refreshParkingAvailability(requestID: id)
            _ = await model.changeParking(.park(note: "Later"), for: ask)
        }
    }

    @discardableResult
    private static func addPhotos(_ change: Change, to model: AskListViewModel) -> [MessageAttachment] {
        guard change.takesPhotos else { return [] }
        let photos = [MessageAttachment(mime: "image/png", filename: "first.png", data: Data([1, 2, 3, 4]))]
        model.setPhotos(photos, requestID: change.id, clarification: change == .clarification)
        return photos
    }

    private static func heldPhotos(_ change: Change, in model: AskListViewModel) -> [MessageAttachment] {
        (change == .clarification ? model.clarificationPhotos : model.answerPhotos)[change.id] ?? []
    }

    private static func record(_ change: Change, revision: Int = 1, answer: String? = nil) throws -> Data {
        var fields: [String: Any]
        if change == .form {
            fields = try AskFormVectors.object("records.json")["kinds_get"] as! [String: Any]
        } else {
            fields = [
                "requestID": change.id, "question": "Ship it?", "askedAt": 1_000, "askerSessionID": "ses_lark",
                "options": [["label": "Yes"], ["label": "No"]], "answerPhotos": true,
            ]
        }
        fields["revision"] = revision
        if let answer {
            fields["answeredAt"] = 2_000
            if change != .form { fields["answer"] = answer }
        }
        return try JSONSerialization.data(withJSONObject: fields)
    }

    private static func decoded(_ change: Change) throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: record(change))
    }
}

private actor WaitLog {
    private(set) var all: [Duration] = []
    func add(_ wait: Duration) { all.append(wait) }
}

/// One paired computer's prefrontal, as far as a question that moves goes: it
/// lists and serves what it holds, takes changes of it, and answers for a
/// question it doesn't hold as the real one does after a move.
private actor MoveComputer: ManagementClient {
    nonisolated let computerID: String?
    private let name: String
    private var records: [String: Data] = [:]
    private var answering = true
    private var frozen = 0
    private var denials = 0
    private var losesReply = false
    private var keepsOutcome = true
    private var outcome: Result<Data, any Error>?
    private var uploads = 0
    /// Every try of a change, whatever came of it.
    private(set) var tries = 0
    /// The parameters of every change it recorded, as JSON text.
    private(set) var taken: [String] = []
    private(set) var gets = 0
    private(set) var lookups: [String] = []

    init(_ name: String, records: [Data] = []) {
        self.name = name
        computerID = name
        for record in records { self.records[Self.id(of: record)] = record }
    }

    static func moving(_ operation: FedOperation) -> any Error {
        FedManagementClient.moduleSource(for: operation.rawValue).attributing(
            FedFailure.moduleError(code: "agent_move_frozen", message: "text no page may show"))
    }

    private static func id(of record: Data) -> String {
        (try! JSONSerialization.jsonObject(with: record) as! [String: Any])["requestID"] as! String
    }

    func hold(_ record: Data) { records[Self.id(of: record)] = record }
    func forget(_ id: String) { records[id] = nil }
    func setAnswering(_ answers: Bool) { answering = answers }
    func freeze(times: Int) { frozen = times }
    /// Says that a question is gone while it still holds it.
    func deny(times: Int) { denials = times }
    /// `outcomeKept` false: the transport can't say any more what came of the
    /// call, only that nothing is in flight.
    func loseNextReply(outcomeKept: Bool = true) { (losesReply, keepsOutcome) = (true, outcomeKept) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard answering else { throw ManagementCallError(message: "unreachable") }
        switch FedOperation(rawValue: method) {
        case .askListPendingForUser:
            let open = records.values.filter { !String(decoding: $0, as: UTF8.self).contains("\"answeredAt\"") }
            return Data("{\"asks\":[\(open.map { String(decoding: $0, as: UTF8.self) }.joined(separator: ","))]}".utf8)
        case .askGet:
            gets += 1
            return records[params["requestID"] as? String ?? ""] ?? Data("null".utf8)
        case .attachmentBegin:
            uploads += 1
            return try json(["attachmentId": "\(name)-upload-\(uploads)", "chunkBytes": 1_024, "maxBytes": 1_000_000,
                             "expiresAt": 4_000_000_000_000])
        case .attachmentAppend:
            return try json(["landedOffset": params["offset"] as? Int ?? 0])
        case .attachmentStatus:
            return try json(["landedOffsets": [0]])
        case .attachmentCommit:
            return try json(["committed": true])
        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let effect = "\(name)-effect"
        do {
            guard answering else { throw ManagementCallError(message: "unreachable") }
            tries += 1
            let operation = try #require(FedOperation(rawValue: method))
            if frozen > 0 {
                frozen -= 1
                throw Self.moving(operation)
            }
            let reply = Result { try change(operation, params) }
            if losesReply {
                losesReply = false
                outcome = keepsOutcome ? reply : .failure(FedFailure.indeterminateMutation)
                throw ManagementCallError(message: "the connection closed")
            }
            return ManagementTrackedReply(body: try reply.get(), effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append(effect)
        return try (outcome ?? .failure(FedSettledOutcomeError.unknownEffect)).get()
    }

    private func change(_ operation: FedOperation, _ params: [String: any Sendable]) throws -> Data {
        let id = (params["requestID"] ?? params["id"]) as? String ?? ""
        let fails = operation == .askRequestClarification || operation == .askKeepForLater
        let denied = denials > 0
        if denied { denials -= 1 }
        guard let held = records[id], !denied else {
            guard fails else { return try json(["ok": false, "code": "not_found"]) }
            throw FedManagementClient.moduleSource(for: operation.rawValue).attributing(
                FedFailure.moduleError(code: "ask_not_found", message: "text no page may show"))
        }
        taken.append(String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self))
        switch operation {
        case .askRequestClarification:
            return try json(["requestID": id, "thread": [
                ["who": "user", "text": params["requestText"] as? String ?? "", "atMs": params["atMs"] as? Int64 ?? 0],
            ]])
        case .askKeepForLater:
            return try json(["id": id, "kept_for_later": ["at_ms": 1_500, "note": params["note"] as? String ?? ""]])
        case .askResolveUserAskChecked:
            records[id] = nil
            return try json(["ok": true])
        default:
            var record = try JSONSerialization.jsonObject(with: held) as! [String: Any]
            record["answeredAt"] = 2_000
            if let answer = params["answer"] as? String { record["answer"] = answer }
            records[id] = try JSONSerialization.data(withJSONObject: record)
            return try json(["ok": true, "request": record])
        }
    }

    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
}

/// The computer of a review whose Fonso is moving. It says so only a few
/// times, so that a caller retrying it by mistake ends.
private actor MovingReviewComputer: ManagementClient {
    nonisolated let computerID: String? = ReviewVectors.computer
    private(set) var calls = 0

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls += 1
        guard calls < 3 else { throw ManagementCallError(message: "tried again") }
        throw MoveComputer.moving(.reviewRound)
    }
}
