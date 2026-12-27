import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Plays prefrontal and the phone's transport for one ask whose answer, form or
/// dismissal can lose its reply.
///
/// Every mutation goes through `callTracked`, which gives it an effect id as
/// SubcFed does (`fedeffect1:1:test` for the first, and so on) unless the
/// client is made with `tracksEffects: false`. A reply scripted `.lost`
/// throws with that effect id, and `settledOutcome` then answers with what
/// the test recorded for the id, so a test controls what the transport
/// knows about the lost call apart from what `ask.get` reads.
actor LostAnswerClient: ManagementClient {
    enum Reply: Sendable {
        /// The unwrapped result body.
        case json(Data)
        /// The connection closed before the reply came back.
        case lost
    }

    private var record: Data?
    private var replies: [String: [Reply]] = [:]
    private var settledOutcomes: [String: SecretFakeVault.Settled] = [:]
    private var effectCount = 0
    private let tracksEffects: Bool
    /// Every mutation sent, by method, in order.
    private(set) var sent: [String] = []
    /// The parameters of every mutation sent, in order.
    private(set) var sentParams: [[String: any Sendable]] = []
    /// Every effect id whose outcome was asked for, in order.
    private(set) var settledLookups: [String] = []
    private(set) var getCalls = 0
    private var uploads = 0

    /// `record` is the body `ask.get` serves; nil makes that read fail.
    init(record: Data?, tracksEffects: Bool = true) {
        self.record = record
        self.tracksEffects = tracksEffects
    }

    static func effect(_ number: Int) -> String { "fedeffect1:\(number):test" }

    func script(_ method: FedOperation, _ replies: Reply...) {
        self.replies[method.rawValue, default: []].append(contentsOf: replies)
    }

    func settle(_ effect: String, _ outcome: SecretFakeVault.Settled) { settledOutcomes[effect] = outcome }
    func setRecord(_ record: Data?) { self.record = record }
    func sentCount(_ method: FedOperation) -> Int { sent.filter { $0 == method.rawValue }.count }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        var effect: String?
        if tracksEffects {
            effectCount += 1
            effect = Self.effect(effectCount)
        }
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups.append(effect)
        switch settledOutcomes[effect] ?? .lookupFailed(.unknownEffect) {
        case let .body(text): return Data(text.utf8)
        case let .moduleError(code):
            throw FedManagementClient.moduleSource(for: method).attributing(FedFailure.moduleError(code: code))
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        case .indeterminate: throw FedFailure.indeterminateMutation
        case let .lookupFailed(error): throw error
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue:
            getCalls += 1
            guard let record else { throw ManagementCallError(message: "record read failed") }
            return record
        case FedOperation.askListPendingForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: ["asks": []])
        case FedOperation.askPersistAnswer.rawValue, FedOperation.askResolveUserAskChecked.rawValue:
            sent.append(method)
            sentParams.append(params)
            guard var queue = replies[method], !queue.isEmpty else {
                throw ManagementCallError(message: "\(method): no reply scripted")
            }
            let reply = queue.removeFirst()
            replies[method] = queue
            switch reply {
            case let .json(data): return data
            case .lost: throw ManagementCallError(message: "\(method): the connection closed")
            }
        case FedOperation.attachmentBegin.rawValue:
            uploads += 1
            return try JSONSerialization.data(withJSONObject: [
                "attachmentId": "upload-\(uploads)", "chunkBytes": 1_024, "maxBytes": 1_000_000, "expiresAt": 4_000_000_000_000,
            ])
        case FedOperation.attachmentAppend.rawValue:
            return try JSONSerialization.data(withJSONObject: ["landedOffset": params["offset"] as? Int ?? 0])
        case FedOperation.attachmentStatus.rawValue:
            return try JSONSerialization.data(withJSONObject: ["landedOffsets": [0]])
        case FedOperation.attachmentCommit.rawValue:
            return try JSONSerialization.data(withJSONObject: ["committed": true])
        default:
            throw ManagementCallError(message: "\(method): not served by LostAnswerClient")
        }
    }
}

/// One-question ask records and replies, spelled as prefrontal serves them.
enum LostAnswerFixture {
    static let requestID = "ask_lost"
    static let asker = "ses_asker"

    static func object(answer: String? = nil, dismissed: Bool = false) -> [String: Any] {
        var request: [String: Any] = [
            "requestID": requestID,
            "askerSessionID": asker,
            "question": "Ship the fix now?",
            "askedAt": Int64(1_700_000_000_000),
            "options": [["label": "Ship now"], ["label": "Hold"]],
        ]
        if let answer {
            request["answer"] = answer
            request["state"] = "answered"
            request["answeredAt"] = Int64(1_700_000_060_000)
        }
        if dismissed {
            request["state"] = "canceled"
            request["canceledAt"] = Int64(1_700_000_060_000)
        }
        return request
    }

    static func record(answer: String? = nil, dismissed: Bool = false) -> Data {
        try! JSONSerialization.data(withJSONObject: object(answer: answer, dismissed: dismissed))
    }

    static let photo = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data([1, 2, 3, 4]))

    /// A photo as a closed ask lists it (`Fixtures/ask-attachments-v1`): by an
    /// id the computer gave it, never by the id of its upload.
    static func recordedPhoto(title: String = "photo.jpg", mime: String = "image/jpeg", bytes: Int = 4) -> [String: Any] {
        ["artifactId": "art_answer", "title": title, "mime": mime, "byteCount": bytes, "kind": "file", "sealed": true]
    }

    static func answered(_ answer: String, photos: [[String: Any]]) -> Data {
        var record = object(answer: answer)
        if !photos.isEmpty { record["answerAttachments"] = photos }
        return try! JSONSerialization.data(withJSONObject: record)
    }

    static func pending() throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: record())
    }

    /// Prefrontal's reply to an answer it recorded.
    static func answeredReply(_ answer: String) -> String {
        let reply: [String: Any] = ["ok": true, "request": object(answer: answer)]
        return String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
    }
}

/// An answer whose reply was lost is decided from what the transport
/// recorded for the call, never from an `ask.get` that still reads pending
/// while the transport hasn't settled the call.
@Suite @MainActor struct AskLostAnswerTests {
    typealias F = LostAnswerFixture
    static let notRecorded = "Your answer didn't reach the computer, so it wasn't recorded. Try again."
    static let refused = "The computer refused the answer, so it wasn't recorded."

    /// Sends "Ship now", loses its reply, and has the transport answer the
    /// lookup with `outcome`.
    private func answerLosingTheReply(
        _ outcome: SecretFakeVault.Settled, record: Data? = F.record(), tracksEffects: Bool = true
    ) async -> (AskListViewModel, LostAnswerClient, AskRequest?) {
        let client = LostAnswerClient(record: record, tracksEffects: tracksEffects)
        await client.script(.askPersistAnswer, .lost)
        await client.settle(LostAnswerClient.effect(1), outcome)
        let model = AskListViewModel(client: client)
        let result = await model.submitConfirmedAnswer("Ship now", requestID: F.requestID)
        return (model, client, result)
    }

    /// The case that went wrong on a phone at 08:40:57Z on 27 Oct 2026: an
    /// answer's session reset before its reply came back, and the transport
    /// can't yet say whether the answer reached the computer: the lookup
    /// timed out or found the store closed, and asking later may settle it.
    /// `ask.get` still reads pending, which proves nothing while the call is
    /// unsettled, so the page must not say the answer wasn't recorded or offer
    /// to send it again.
    @Test(arguments: [FedSettledOutcomeError.timedOut, .storeClosed])
    func aLostAnswerTheTransportCantSettleYetStaysUnsettled(lookup: FedSettledOutcomeError) async throws {
        let client = LostAnswerClient(record: F.record())
        await client.script(.askPersistAnswer, .lost)
        await client.settle(LostAnswerClient.effect(1), .lookupFailed(lookup))
        let model = AskListViewModel(client: client)
        let pending = try F.pending()

        _ = await model.submitConfirmedAnswer("Ship now", requestID: F.requestID)

        #expect(model.status == .unsettled)
        #expect(model.status.isFailure == false)
        #expect(model.status.message?.contains("Try again") != true)
        #expect(model.isAwaitingOutcome(F.requestID))
        #expect(model.canAnswer(pending) == false, "the answer controls came back while the outcome is unknown")
        #expect(await client.sentCount(.askPersistAnswer) == 1)
    }

    /// A lookup that can never answer differently is final: the transport
    /// removed the outcome after the call settled, or didn't keep a result
    /// too large to store, so nothing remains in flight. A record still
    /// pending then means the answer wasn't saved, and it may be sent again.
    @Test(arguments: [FedSettledOutcomeError.unknownEffect, .resultNotRetained])
    func aLookupThatCanNeverAnswerWithThePendingRecordIsNotRecorded(lookup: FedSettledOutcomeError) async throws {
        let (model, client, _) = await answerLosingTheReply(.lookupFailed(lookup))
        #expect(model.status.message == Self.notRecorded)
        #expect(model.isAwaitingOutcome(F.requestID) == false)
        #expect(model.canAnswer(try F.pending()), "the answer controls stayed unavailable after a final lookup")
        #expect(await client.getCalls == 1)
    }

    /// The same final lookup with the record answered shows the recorded
    /// answer.
    @Test(arguments: [FedSettledOutcomeError.unknownEffect, .resultNotRetained])
    func aLookupThatCanNeverAnswerWithTheRecordAnsweredShowsIt(lookup: FedSettledOutcomeError) async throws {
        let (model, _, result) = await answerLosingTheReply(.lookupFailed(lookup), record: F.record(answer: "Ship now"))
        #expect(result?.answer == "Ship now")
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(model.status == .live)
        #expect(model.isAwaitingOutcome(F.requestID) == false)
    }

    /// Settled as possibly delivered is final: nothing more can land. A record
    /// still pending then means the answer wasn't saved, and it may be sent
    /// again.
    @Test func aFinalVerdictWithThePendingRecordIsNotRecorded() async throws {
        let (model, client, _) = await answerLosingTheReply(.indeterminate)
        #expect(model.status.message == Self.notRecorded)
        #expect(model.isAwaitingOutcome(F.requestID) == false)
        #expect(model.canAnswer(try F.pending()), "the answer controls stayed unavailable after a final verdict")
        #expect(await client.getCalls == 1)

        await client.script(.askPersistAnswer, .json(Data(F.answeredReply("Ship now").utf8)))
        _ = await model.submitConfirmedAnswer("Ship now", requestID: F.requestID)
        #expect(await client.sentCount(.askPersistAnswer) == 2, "the answer could not be sent again")
    }

    /// The reply the transport recorded is read as if it had come back.
    @Test func aRecordedReplyReadsAsSent() async throws {
        let (model, client, result) = await answerLosingTheReply(
            .body(F.answeredReply("Ship now")), record: F.record(answer: "Ship now"))
        #expect(result?.answer == "Ship now")
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(model.status.isFailure == false)
        #expect(model.canAnswer(try F.pending()) == false)
        #expect(await client.settledLookups == [LostAnswerClient.effect(1)])
        #expect(await client.sentCount(.askPersistAnswer) == 1)
    }

    /// A recorded `option_removed` reply is handled as a direct one.
    @Test func aRecordedOptionRemovedReadsAsADirectOne() async throws {
        let reply: [String: Any] = ["ok": false, "code": "option_removed", "request": F.object()]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
        let (model, _, _) = await answerLosingTheReply(.body(text))
        #expect(model.status == .failed(AskOptionRemovedError(requestData: Data()).errorDescription!))
        #expect(model.canAnswer(try F.pending()))
    }

    /// A recorded refusal: nothing was recorded, and it may be sent again.
    @Test func aRecordedRefusalIsNotRecorded() async throws {
        let (model, client, _) = await answerLosingTheReply(.moduleError("ask_closed_for_answers"))
        #expect(model.status.message == Self.refused)
        #expect(model.canAnswer(try F.pending()))
        #expect(await client.getCalls == 0)
    }

    /// A call the transport proved never reached the computer may be sent
    /// again, without reading the record.
    @Test func notSentIsNotRecorded() async throws {
        let (model, client, _) = await answerLosingTheReply(.notSent)
        #expect(model.status.message == Self.notRecorded)
        #expect(model.canAnswer(try F.pending()))
        #expect(await client.getCalls == 0)
    }

    /// A final verdict with the record answered shows the recorded answer.
    @Test func aFinalVerdictWithTheRecordAnsweredReadsAsSent() async throws {
        let (model, _, result) = await answerLosingTheReply(.indeterminate, record: F.record(answer: "Ship now"))
        #expect(result?.answer == "Ship now")
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(model.status == .live)
        #expect(model.isAwaitingOutcome(F.requestID) == false)
    }

    /// A failed lookup with the record answered elsewhere shows that answer.
    @Test func aFailedLookupWithTheRecordAnsweredShowsTheRecordedAnswer() async throws {
        let (model, _, result) = await answerLosingTheReply(
            .lookupFailed(.timedOut), record: F.record(answer: "Hold"))
        #expect(result?.answer == "Hold")
        #expect(model.actionNotice?.text == "Already answered — showing the recorded answer.")
        #expect(model.isAwaitingOutcome(F.requestID) == false)
    }

    /// A failed lookup and an unreadable record leave the outcome unknown.
    @Test func aFailedLookupAndAnUnreadableRecordStayUnsettled() async throws {
        let (model, _, _) = await answerLosingTheReply(.lookupFailed(.timedOut), record: nil)
        #expect(model.status == .unsettled)
        #expect(model.isAwaitingOutcome(F.requestID))
    }

    /// With no effect id there is nothing to read back: the record is read as
    /// it always was, and a pending one reads as not recorded.
    @Test func noEffectIDReadsTheRecordAsBefore() async throws {
        let (model, client, _) = await answerLosingTheReply(.indeterminate, tracksEffects: false)
        #expect(model.status.message == Self.notRecorded)
        #expect(await client.settledLookups.isEmpty)
        #expect(model.canAnswer(try F.pending()))
    }

    @Test func aRecordedStoreBusyAllowsAnotherAnswerWithoutReplayingTheOldDecision() async throws {
        let (model, client, result) = await answerLosingTheReply(.moduleError("store_busy"))
        #expect(result == nil)
        #expect(model.status.message == Self.notRecorded)
        #expect(model.canAnswer(try F.pending()))
        #expect(!model.isAwaitingOutcome(F.requestID))
        _ = await model.resolveAwaitedOutcome(requestID: F.requestID)
        #expect(await client.sentCount(.askPersistAnswer) == 1)
        #expect(await client.settledLookups == [LostAnswerClient.effect(1)])
    }

    /// While a lost answer's outcome is unknown and awaited in memory, it is
    /// never sent a second time, however often the person taps. (After a
    /// relaunch nothing is awaited: the page reads the record fresh.)
    @Test func aLostAnswerIsNeverSentTwice() async throws {
        let (model, client, _) = await answerLosingTheReply(.lookupFailed(.timedOut))
        await client.script(.askPersistAnswer, .json(Data(F.answeredReply("Ship now").utf8)))
        _ = await model.submitConfirmedAnswer("Ship now", requestID: F.requestID)
        _ = await model.submitConfirmedAnswer("Hold", requestID: F.requestID)
        model.armAnswer("Ship now", requestID: F.requestID, expectedRevision: 1)
        await model.dismissAsk(requestID: F.requestID, askerSessionID: F.asker, expectedRevision: 1)
        await model.dismissAsk(requestID: F.requestID, askerSessionID: F.asker, expectedRevision: 1)
        #expect(await client.sentCount(.askPersistAnswer) == 1)
        #expect(await client.sentCount(.askResolveUserAskChecked) == 0)
    }

    /// Showing the page again asks the transport again, and its recorded
    /// reply settles the answer without sending it again.
    @Test func showingThePageAgainResolvesAnUnsettledAnswer() async throws {
        let (model, client, _) = await answerLosingTheReply(.lookupFailed(.timedOut))
        #expect(model.isAwaitingOutcome(F.requestID))

        await client.settle(LostAnswerClient.effect(1), .body(F.answeredReply("Ship now")))
        await client.setRecord(F.record(answer: "Ship now"))
        _ = await model.loadDetail(requestID: F.requestID)

        #expect(model.isAwaitingOutcome(F.requestID) == false)
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(model.status == .live)
        #expect(await client.settledLookups == [LostAnswerClient.effect(1), LostAnswerClient.effect(1)])
        #expect(await client.sentCount(.askPersistAnswer) == 1)
    }

    /// Showing the page again while the transport still can't say keeps the
    /// answer unsettled.
    @Test func showingThePageAgainWhileStillUnknownStaysUnsettled() async throws {
        let (model, client, _) = await answerLosingTheReply(.lookupFailed(.timedOut))
        _ = await model.loadDetail(requestID: F.requestID)
        #expect(model.isAwaitingOutcome(F.requestID))
        #expect(model.status == .unsettled)
        #expect(await client.settledLookups.count == 2)
    }

    // MARK: Answers with photos

    /// Sends "Ship now" with `photos` and loses the reply. The transport can't
    /// say what became of it, so the record read afterwards decides.
    private func answerWithPhotosLosingTheReply(
        _ photos: [MessageAttachment], record: Data, tracksEffects: Bool
    ) async -> AskListViewModel {
        let client = LostAnswerClient(record: record, tracksEffects: tracksEffects)
        await client.script(.askPersistAnswer, .lost)
        await client.settle(LostAnswerClient.effect(1), .indeterminate)
        let model = AskListViewModel(client: client)
        model.setPhotos(photos, requestID: F.requestID)
        _ = await model.submitConfirmedAnswer("Ship now", requestID: F.requestID)
        #expect(await client.sentCount(.askPersistAnswer) == 1)
        return model
    }

    /// Somebody gave the same answer on another device, without the photo. The
    /// words alone would pass for this phone's answer.
    @Test(arguments: [true, false])
    func theSameWordsWithoutThePhotoAreNotTheSentAnswer(tracksEffects: Bool) async {
        let model = await answerWithPhotosLosingTheReply(
            [F.photo], record: F.answered("Ship now", photos: []), tracksEffects: tracksEffects)
        #expect(model.actionNotice?.text
            == "Already answered — showing the recorded answer. Your photo didn't go with it.")
        #expect(model.answerPhotos[F.requestID] == nil, "the photo stayed in the composer of a closed question")
        #expect(!model.isAwaitingOutcome(F.requestID))
    }

    @Test(arguments: [true, false])
    func theSameWordsWithOtherPhotosAreNotTheSentAnswer(tracksEffects: Bool) async {
        for recorded in [F.recordedPhoto(bytes: 5), F.recordedPhoto(title: "other.jpg"), F.recordedPhoto(mime: "image/png")] {
            let model = await answerWithPhotosLosingTheReply(
                [F.photo, F.photo], record: F.answered("Ship now", photos: [F.recordedPhoto(), recorded]),
                tracksEffects: tracksEffects)
            #expect(model.actionNotice?.text
                == "Already answered — showing the recorded answer. Your photos didn't go with it.")
        }
        let model = await answerWithPhotosLosingTheReply(
            [], record: F.answered("Ship now", photos: [F.recordedPhoto()]), tracksEffects: tracksEffects)
        #expect(model.actionNotice?.text == "Already answered — showing the recorded answer.")
    }

    @Test(arguments: [true, false])
    func theSameWordsWithTheSentPhotoReadAsSent(tracksEffects: Bool) async {
        let model = await answerWithPhotosLosingTheReply(
            [F.photo], record: F.answered("Ship now", photos: [F.recordedPhoto()]), tracksEffects: tracksEffects)
        #expect(model.actionNotice?.text == "Answer sent.")
        #expect(model.answerPhotos[F.requestID] == nil)
    }
}

/// A form's answers whose reply was lost, decided as a one-question answer is.
@Suite @MainActor struct AskLostFormTests {
    private static let requestID = "ask_form_v1_kinds"

    private static func kindsData(answered: Bool = false, photos: [[String: Any]] = []) throws -> Data {
        var raw = try AskFormVectors.object("records.json")["kinds_get"] as! [String: Any]
        if !photos.isEmpty { raw["answerAttachments"] = photos }
        if answered {
            raw["answeredAt"] = 2_000
            var rounds = raw["rounds"] as! [[String: Any]]
            rounds[0]["answers"] = [
                "route": ["source": "person", "value": "project"],
                "platforms": ["source": "person", "value": ["ios", "mac"]],
                "codename": ["source": "person", "value": "Harbor"],
                "notes": ["source": "person", "value": ""],
                "retry_window": ["source": "person", "value": 15.0],
                "rollout": ["source": "person", "value": 0.5],
            ]
            raw["rounds"] = rounds
        }
        return try JSONSerialization.data(withJSONObject: raw)
    }

    private static func replyText(_ key: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: AskFormVectors.reply(key)), as: UTF8.self)
    }

    /// Sends the untouched form, loses the reply, and has the transport answer
    /// the lookup with `outcome`.
    private func sendLosingTheReply(
        _ outcome: SecretFakeVault.Settled, answered: Bool = false, tracksEffects: Bool = true,
        photos: [MessageAttachment] = [], recordedPhotos: [[String: Any]] = []
    ) async throws -> (AskListViewModel, LostAnswerClient, AskRequest) {
        let ask = try AskFormVectors.record("kinds_get")
        let client = LostAnswerClient(
            record: try Self.kindsData(answered: answered, photos: recordedPhotos), tracksEffects: tracksEffects)
        await client.script(.askPersistAnswer, .lost)
        await client.settle(LostAnswerClient.effect(1), outcome)
        let model = AskListViewModel(client: client)
        model.syncFormDraft(with: ask)
        model.setPhotos(photos, requestID: Self.requestID)
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        #expect(await client.sentCount(.askPersistAnswer) == 1)
        return (model, client, ask)
    }

    @Test func aRecordedReplyReadsAsSent() async throws {
        let (model, _, ask) = try await sendLosingTheReply(.body(try Self.replyText("persist_answer_success")))
        #expect(model.actionNotice?.text == "Answers sent.")
        #expect(model.canAnswer(ask) == false)
        #expect(model.formDrafts[Self.requestID] == nil)
    }

    /// A recorded `invalid_answers` reply marks its questions, as a direct
    /// one does.
    @Test func aRecordedInvalidAnswersReplyMarksTheQuestions() async throws {
        var refusal = try AskFormVectors.reply("persist_answer_invalid_answers")
        refusal["errors"] = (refusal["errors"] as! [[String: Any]]).filter { $0["question_id"] as? String != "ghost" }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: refusal), as: UTF8.self)
        let (model, _, ask) = try await sendLosingTheReply(.body(text))
        #expect(model.status == .failed(AskListViewModel.formNeedsChangesText))
        #expect(model.canAnswer(ask))
    }

    @Test func aRecordedRefusalIsNotRecorded() async throws {
        let (model, _, ask) = try await sendLosingTheReply(.moduleError("ask_closed_for_answers"))
        #expect(model.status.message == AskLostAnswerTests.refused)
        #expect(model.canAnswer(ask))
    }

    @Test func notSentIsNotRecorded() async throws {
        let (model, client, ask) = try await sendLosingTheReply(.notSent)
        #expect(model.status.message == AskLostAnswerTests.notRecorded)
        #expect(model.canAnswer(ask))
        #expect(await client.getCalls == 0)
    }

    @Test func aFinalVerdictWithTheFormAnsweredReadsAsSent() async throws {
        let (model, _, ask) = try await sendLosingTheReply(.indeterminate, answered: true)
        #expect(model.actionNotice?.text == "Answers sent.")
        #expect(model.canAnswer(ask) == false)
    }

    @Test func aFinalVerdictWithTheFormPendingIsNotRecorded() async throws {
        let (model, _, ask) = try await sendLosingTheReply(.indeterminate)
        #expect(model.status.message == AskLostAnswerTests.notRecorded)
        #expect(model.canAnswer(ask))
    }

    @Test func aFailedLookupWithTheFormAnsweredReadsAsSent() async throws {
        let (model, _, _) = try await sendLosingTheReply(.lookupFailed(.timedOut), answered: true)
        #expect(model.actionNotice?.text == "Answers sent.")
        #expect(model.isAwaitingOutcome(Self.requestID) == false)
    }

    @Test func aFailedLookupWithTheFormPendingStaysUnsettled() async throws {
        let (model, client, ask) = try await sendLosingTheReply(.lookupFailed(.timedOut))
        #expect(model.status == .unsettled)
        #expect(model.canAnswer(ask) == false)
        _ = await model.submitForm(ask)
        _ = await model.submitForm(ask)
        #expect(await client.sentCount(.askPersistAnswer) == 1, "a lost form was sent a second time")
    }

    @Test func noEffectIDReadsTheFormAsBefore() async throws {
        let (model, client, ask) = try await sendLosingTheReply(.indeterminate, tracksEffects: false)
        #expect(model.status.message == AskLostAnswerTests.notRecorded)
        #expect(await client.settledLookups.isEmpty)
        #expect(model.canAnswer(ask))
    }

    // MARK: Forms with photos

    @Test(arguments: [true, false])
    func theSameFormAnswersWithoutThePhotoAreNotTheSentOnes(tracksEffects: Bool) async throws {
        let (model, _, _) = try await sendLosingTheReply(
            .indeterminate, answered: true, tracksEffects: tracksEffects, photos: [LostAnswerFixture.photo])
        #expect(model.actionNotice?.text
            == "Already answered. Showing the recorded answers. Your photo didn't go with them.")
        #expect(model.answerPhotos[Self.requestID] == nil, "the photo would show up in the next round's composer")
    }

    @Test(arguments: [true, false])
    func theSameFormAnswersWithTheSentPhotoReadAsSent(tracksEffects: Bool) async throws {
        let (model, _, _) = try await sendLosingTheReply(
            .indeterminate, answered: true, tracksEffects: tracksEffects, photos: [LostAnswerFixture.photo],
            recordedPhotos: [LostAnswerFixture.recordedPhoto()])
        #expect(model.actionNotice?.text == "Answers sent.")
        #expect(model.answerPhotos[Self.requestID] == nil)
    }

    /// Answers that weren't recorded keep their photo for another try. When
    /// somebody else answers and the Fonso adds a round, that photo doesn't
    /// belong to the questions asked then.
    @Test func aPhotoSentForOneRoundDoesNotReachTheNextRoundsComposer() async throws {
        let photo = LostAnswerFixture.photo
        let (model, _, ask) = try await sendLosingTheReply(.notSent, photos: [photo])
        model.applyLiveRecord(ask)
        #expect(model.answerPhotos[Self.requestID] == [photo])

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
        #expect(model.isOpen(followUp))
        #expect(model.answerPhotos[Self.requestID] == nil)
    }
}

/// A dismissal whose reply was lost, decided as an answer is.
@Suite @MainActor struct AskLostDismissalTests {
    typealias F = LostAnswerFixture
    static let notSent = "The dismissal wasn't sent: your phone couldn't reach the computer."
    static let unknown = "The connection dropped, so it's not known whether the ask was dismissed."

    private func dismissLosingTheReply(
        _ outcome: SecretFakeVault.Settled, record: Data? = F.record(), tracksEffects: Bool = true
    ) async -> (AskListViewModel, LostAnswerClient, Bool) {
        let client = LostAnswerClient(record: record, tracksEffects: tracksEffects)
        await client.script(.askResolveUserAskChecked, .lost)
        await client.settle(LostAnswerClient.effect(1), outcome)
        let model = AskListViewModel(client: client)
        await model.dismissAsk(requestID: F.requestID, askerSessionID: F.asker, expectedRevision: 1)
        let settled = await model.dismissAsk(requestID: F.requestID, askerSessionID: F.asker, expectedRevision: 1)
        return (model, client, settled)
    }

    @Test func aRecordedReplyReadsAsDismissed() async throws {
        let (model, _, settled) = await dismissLosingTheReply(.body(#"{"ok":true}"#))
        #expect(settled)
        #expect(model.actionNotice?.text == "Ask dismissed.")
    }

    @Test func aRecordedRefusalIsShownAsRefused() async throws {
        let (model, _, settled) = await dismissLosingTheReply(.moduleError("forbidden"))
        #expect(!settled)
        #expect(model.status.message == "The computer refused the dismissal.")
        #expect(model.isAwaitingOutcome(F.requestID) == false)
    }

    @Test func notSentMayBeDismissedAgain() async throws {
        let (model, client, _) = await dismissLosingTheReply(.notSent)
        #expect(model.status.message == Self.notSent)
        #expect(model.canAnswer(try F.pending()))
        #expect(await client.getCalls == 0)
    }

    @Test func aFinalVerdictWithTheAskDismissedReadsAsDismissed() async throws {
        let (model, _, settled) = await dismissLosingTheReply(.indeterminate, record: F.record(dismissed: true))
        #expect(settled)
        #expect(model.actionNotice?.text == "Ask dismissed.")
    }

    @Test func aFinalVerdictWithTheAskPendingIsNotDismissed() async throws {
        let (model, _, settled) = await dismissLosingTheReply(.indeterminate)
        #expect(!settled)
        #expect(model.status.message == Self.notSent)
        #expect(model.canAnswer(try F.pending()))
    }

    @Test func aFailedLookupWithTheAskAnsweredReadsAsAlreadyAnswered() async throws {
        let (model, _, settled) = await dismissLosingTheReply(.lookupFailed(.timedOut), record: F.record(answer: "Hold"))
        #expect(settled)
        #expect(model.actionNotice?.text == "Already answered — the answer stands.")
    }

    @Test func aFailedLookupWithTheAskPendingStaysUnknown() async throws {
        let (model, client, settled) = await dismissLosingTheReply(.lookupFailed(.timedOut))
        #expect(!settled)
        #expect(model.status.message == Self.unknown)
        #expect(model.isAwaitingOutcome(F.requestID))
        await model.dismissAsk(requestID: F.requestID, askerSessionID: F.asker, expectedRevision: 1)
        await model.dismissAsk(requestID: F.requestID, askerSessionID: F.asker, expectedRevision: 1)
        #expect(await client.sentCount(.askResolveUserAskChecked) == 1, "a lost dismissal was sent a second time")
    }

    @Test func noEffectIDReadsTheErrorAsBefore() async throws {
        let (model, client, settled) = await dismissLosingTheReply(.indeterminate, tracksEffects: false)
        #expect(!settled)
        #expect(model.status.message == Self.unknown)
        #expect(await client.settledLookups.isEmpty)
        #expect(model.isAwaitingOutcome(F.requestID) == false)
    }
}

/// Plays Cingulate and the phone's transport for one approval card whose
/// answer can lose its reply, as `LostAnswerClient` does for an ask.
actor LostCardClient: ManagementClient {
    enum Reply: Sendable {
        case json(Data)
        case lost
        case failure(ManagementCallError)
        case undispatched
    }

    /// What `consent.get` serves; nil reads as not found.
    private var card: Data?
    private var cardFails = false
    private var answers: [Reply] = []
    private var settledOutcomes: [String: SecretFakeVault.Settled] = [:]
    private var effectCount = 0
    private let tracksEffects: Bool
    private let throwsUndispatchedDirectly: Bool
    private(set) var answerCount = 0
    private(set) var readCount = 0
    private(set) var settledLookups: [String] = []

    init(card: Data?, tracksEffects: Bool = true, throwsUndispatchedDirectly: Bool = false) {
        self.card = card
        self.tracksEffects = tracksEffects
        self.throwsUndispatchedDirectly = throwsUndispatchedDirectly
    }

    func scriptAnswer(_ replies: Reply...) { answers.append(contentsOf: replies) }
    func settle(_ effect: String, _ outcome: SecretFakeVault.Settled) { settledOutcomes[effect] = outcome }
    func setCard(_ card: Data?) { self.card = card }
    func setCardFails(_ fails: Bool) { cardFails = fails }

    func isOperationAvailable(_ method: String) async -> Bool { method.hasPrefix("consent.") }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        var effect: String?
        if tracksEffects {
            effectCount += 1
            effect = LostAnswerClient.effect(effectCount)
        }
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: effect)
        } catch let error as UndispatchedCallError where throwsUndispatchedDirectly {
            throw error
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups.append(effect)
        switch settledOutcomes[effect] ?? .lookupFailed(.unknownEffect) {
        case let .body(text): return Data(text.utf8)
        case let .moduleError(code): throw FedFailure.moduleError(code: code)
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        case .indeterminate: throw FedFailure.indeterminateMutation
        case let .lookupFailed(error): throw error
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentListPending.rawValue:
            return ConsentFixture.list([ConsentFixture.record()])
        case FedOperation.consentGet.rawValue:
            readCount += 1
            if cardFails { throw ManagementCallError(message: "card read failed") }
            guard let card else { throw ManagementCallError(message: "No such card", code: "elicitation_not_found") }
            return card
        case FedOperation.consentAnswer.rawValue:
            answerCount += 1
            guard !answers.isEmpty else { throw ManagementCallError(message: "no answer scripted") }
            switch answers.removeFirst() {
            case let .json(data): return data
            case .lost: throw ManagementCallError(message: "consent.answer: the connection closed")
            case let .failure(error): throw error
            case .undispatched: throw UndispatchedCallError(ManagementCallError(message: "connection failed before sending"))
            }
        default:
            throw ManagementCallError(message: "\(method): not scripted")
        }
    }
}

/// An approval card's answer whose reply was lost, decided from what the
/// transport recorded for the call.
@Suite @MainActor struct ElicitationLostAnswerTests {
    typealias K = ElicitationWireKeys
    static let pendingCard = ConsentFixture.data(ConsentFixture.record())
    static let declinedCard = ConsentFixture.data(ConsentFixture.record(state: K.stateAnswered, answeredChoice: "deny"))
    private typealias Phone = ApprovalPageTests.Phone
    private typealias Rules = ApprovalPageTests.Rules

    /// A phone whose own readings of the card get no reply, so only what a test hands over reaches the rules.
    private func phone(_ card: Data) throws -> Phone {
        let phone = try Phone(card)
        phone.respondsToReadActions = false
        return phone
    }

    private func adapter(_ client: LostCardClient, for phone: Phone) -> ApprovalCalls {
        let now = phone.now
        return ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
    }

    private func answer(_ option: String, on phone: Phone, client: LostCardClient) async throws -> Rules.Answered {
        let before = phone.asked.count
        try phone.press(option)
        guard case let .answer(number, call, _, _, _)? = phone.asked.dropFirst(before).last else {
            Issue.record("No answer was sent"); throw CocoaError(.coderInvalidValue)
        }
        let end = await adapter(client, for: phone).answer(call, mayLeave: { true })
        phone.tell(.answered(number: number, end: end))
        return end
    }

    private func checkNoResend(_ phone: Phone, client: LostCardClient) async {
        #expect(await client.answerCount == 1)
        #expect(phone.asked.filter { if case .answer = $0 { true } else { false } }.count == 1)
    }
    private static var plainFlowInstall: Data {
        var card = ConsentFixture.record()
        card[K.kind] = K.kindFlowInstall
        card[K.target] = [K.targetKind: "flow", K.targetLabel: "Example flow"]
        // An automation that gets no secrets. Without this member, the card would count as damaged.
        card["flowInstall"] = [String: String]()
        return ConsentFixture.data(card)
    }

    @Test(arguments: [false, true])
    func aFlowInstallAnswerProvedNotSentRestoresButtonsWithoutReadback(throwsDirectly: Bool) async throws {
        let client = LostCardClient(card: Self.plainFlowInstall, tracksEffects: false, throwsUndispatchedDirectly: throwsDirectly)
        await client.scriptAnswer(.undispatched)
        let phone = try phone(Self.plainFlowInstall)
        phone.advance(1_000)
        guard case .notSent = try await answer("transfer:chrome", on: phone, client: client) else { Issue.record("The adapter lost the dispatch verdict"); return }
        await checkNoResend(phone, client: client)
        #expect(await client.readCount == 0)
        #expect(await client.settledLookups.isEmpty)
        guard case .notSent? = phone.page?.line, case .open? = phone.page?.state else {
            Issue.record("An unsent answer should leave an open page that says nothing was sent"); return
        }
    }

    @Test func reopeningAPendingCardAfterAnUnconfirmedAnswerShowsAppCopy() async throws {
        let client = LostCardClient(card: Self.plainFlowInstall, tracksEffects: false)
        await client.scriptAnswer(.lost)
        let phone = try phone(Self.plainFlowInstall)
        await client.setCardFails(true)
        guard case .notKnown(card: nil) = try await answer("deny", on: phone, client: client),
              case .unsure? = phone.page?.state else { Issue.record("An unreachable card should not settle"); return }
        #expect(phone.page?.options.isEmpty == true)
        let card = try #require(phone.page)
        phone.tell(.close)
        await client.setCardFails(false)
        let names = Rules.Names(computer: "Studio", vaults: [], computers: .init(thisComputer: .notKnown, thisVault: nil, ownNames: [], ownFonsos: []))
        phone.tell(.open(.init(computer: "studio", id: card.id, card: nil, names: names, ownDevice: nil)))
        guard case let .read(number, call)? = phone.asked.last else { Issue.record("Reopening did not ask for a fresh read"); return }
        phone.tell(.read(number: number, end: await adapter(client, for: phone).read(call)))
        guard case .open? = phone.page?.state else { Issue.record("The fresh reading did not open the pending card"); return }
        await checkNoResend(phone, client: client)
    }

    @Test func anUnrecognizedRefusalShowsAppCopyInsteadOfTheComputerMessage() async throws {
        let client = LostCardClient(card: Self.pendingCard)
        await client.scriptAnswer(.failure(ManagementCallError(message: "The computer's refusal text", code: "unrecognized_refusal")))
        let phone = try phone(Self.pendingCard)
        guard case let .refused(code, message) = try await answer("deny", on: phone, client: client) else { Issue.record("The adapter did not pass the refusal"); return }
        // The rules look for the name of a list in the computer's text. Nobody sees the text itself.
        #expect(code == "unrecognized_refusal" && message == "The computer's refusal text")
        let said = [phone.words?.state?.title, phone.words?.line].compactMap { $0 }.map { ApprovalText(now: phone.now).plain($0) }
        #expect(!said.isEmpty)
        #expect(!said.contains { $0.contains("The computer's refusal text") })
        await checkNoResend(phone, client: client)
    }

    /// Dispatches a decline once and feeds the adapter's result back to the open page.
    private func declineLosingTheReply(
        _ outcome: SecretFakeVault.Settled, card: Data? = pendingCard, tracksEffects: Bool = true
    ) async throws -> (Phone, LostCardClient, Rules.Answered) {
        let client = LostCardClient(card: card, tracksEffects: tracksEffects)
        await client.scriptAnswer(.lost)
        await client.settle(LostAnswerClient.effect(1), outcome)
        let phone = try phone(Self.pendingCard)
        let end = try await answer("deny", on: phone, client: client)
        await checkNoResend(phone, client: client)
        return (phone, client, end)
    }

    @Test func aRecordedReplyReadsAsAnswered() async throws {
        let (phone, client, end) = try await declineLosingTheReply(.body(
            String(decoding: ConsentFixture.answered("deny"), as: UTF8.self)))
        guard case .answered = end, case let .settled(receipt)? = phone.page?.state else {
            Issue.record("The effect's recorded reply did not settle the page"); return
        }
        #expect(receipt.by == .thisPhone)
        #expect(await client.readCount == 0)
        #expect(await client.settledLookups.count == 1)
    }

    @Test func aRecordedRefusalIsShownByItsCode() async throws {
        let (_, client, end) = try await declineLosingTheReply(.moduleError("elicitation_invalid_choice"))
        guard case .refused(code: "elicitation_invalid_choice", message: "") = end else {
            Issue.record("Recorded refusal did not keep its code"); return
        }
        #expect(await client.readCount == 0)
    }

    @Test func notSentMayBeAnsweredAgain() async throws {
        let (phone, client, end) = try await declineLosingTheReply(.notSent)
        guard case .notSent = end, case .open? = phone.page?.state else {
            Issue.record("A recorded veto should leave the page open"); return
        }
        #expect(await client.readCount == 0)
    }

    @Test func aLookupWithoutAReplyCanReadTheRecordedChoice() async throws {
        let (phone, client, end) = try await declineLosingTheReply(.indeterminate, card: Self.declinedCard)
        guard case .notKnown(card: .some) = end, case let .settled(receipt)? = phone.page?.state,
              case .declined = receipt.how else { Issue.record("The reread did not show the committed decline"); return }
        #expect(await client.readCount == 1)
    }

    /// The answer can still be on its way, so a card that waits says nothing yet.
    @Test func aLookupThatFindsNothingInTimeDoesNotReadTheCard() async throws {
        let (phone, client, end) = try await declineLosingTheReply(.lookupFailed(.timedOut))
        guard case .notKnown(card: nil) = end, case .unsure? = phone.page?.state else { Issue.record("The answer was taken for lost"); return }
        #expect(await client.readCount == 0)
        phone.receive(Self.declinedCard)
        guard case .settled? = phone.page?.state else { Issue.record("The card that came later did not settle the page"); return }
    }

    @Test(arguments: [SecretFakeVault.Settled.indeterminate, .lookupFailed(.unknownEffect), .lookupFailed(.resultNotRetained)])
    func anUnresolvedEffectLeavesItsVerdictToTheRules(_ outcome: SecretFakeVault.Settled) async throws {
        let (_, client, end) = try await declineLosingTheReply(outcome)
        guard case let .notKnown(card?) = end else { Issue.record("The adapter did not return the pending reading"); return }
        let record = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: card.card))
        #expect(record.isPending)
        #expect(await client.readCount == 1)
        #expect(await client.settledLookups.count == 1)
    }

    @Test func aFailedLookupAndAnUnreadableCardStaySettling() async throws {
        let client = LostCardClient(card: Self.pendingCard)
        await client.scriptAnswer(.lost)
        await client.settle(LostAnswerClient.effect(1), .lookupFailed(.timedOut))
        await client.setCardFails(true)
        let phone = try phone(Self.pendingCard)
        guard case .notKnown(card: nil) = try await answer("deny", on: phone, client: client),
              case .unsure? = phone.page?.state else { Issue.record("An unreachable card should not settle"); return }
        #expect(phone.page?.options.isEmpty == true)
        try phone.tap("deny")
        await checkNoResend(phone, client: client)
    }

    @Test func noEffectIDReadsTheCardAsBefore() async throws {
        let (_, client, end) = try await declineLosingTheReply(.indeterminate, tracksEffects: false)
        guard case .notKnown(card: .some) = end else { Issue.record("The adapter skipped the card reread"); return }
        #expect(await client.settledLookups.isEmpty)
        #expect(await client.readCount == 1)
    }

    @Test func anUnreachableReadWithoutAnEffectKeepsTheWarningAndGateUntilReadback() async throws {
        let client = LostCardClient(card: Self.pendingCard, tracksEffects: false)
        await client.scriptAnswer(.lost)
        let phone = try phone(Self.pendingCard)
        await client.setCardFails(true)
        guard case .notKnown(card: nil) = try await answer("deny", on: phone, client: client),
              case .unsure? = phone.page?.state else { Issue.record("An unreachable card should not settle"); return }
        #expect(phone.page?.options.isEmpty == true)
        try phone.tap("deny")
        await checkNoResend(phone, client: client)
        await client.setCardFails(false)
        phone.receive(Self.declinedCard)
        guard case .settled? = phone.page?.state else { Issue.record("The new reading did not settle the decline"); return }
        await checkNoResend(phone, client: client)
    }

    /// Opening the card again reads it without sending another answer.
    @Test func openingTheCardAgainResolvesAnUnsettledAnswer() async throws {
        let (phone, client, _) = try await declineLosingTheReply(.lookupFailed(.timedOut))
        let card = try #require(phone.page)
        phone.tell(.close)
        await client.setCard(Self.declinedCard)
        let names = Rules.Names(computer: "Studio", vaults: [], computers: .init(thisComputer: .notKnown, thisVault: nil, ownNames: [], ownFonsos: []))
        phone.tell(.open(.init(computer: "studio", id: card.id, card: nil, names: names, ownDevice: nil)))
        guard case let .read(number, call)? = phone.asked.last else { Issue.record("Reopening did not read the card"); return }
        phone.tell(.read(number: number, end: await adapter(client, for: phone).read(call)))
        guard case .settled? = phone.page?.state else { Issue.record("The authoritative reading did not settle the card"); return }
        #expect(await client.settledLookups.count == 1)
        await checkNoResend(phone, client: client)
    }

    /// A lost answer without an effect id stays awaited when the card read
    /// back is from an earlier round than the one answered: that copy says
    /// nothing about this answer. It isn't sent again, and a later read of
    /// the answered round settles it.
    @Test func aNoEffectAnswerReadBackFromAnEarlierRoundStaysAwaitedUntilItsRoundIsRead() async throws {
        func card(round: Int, state: String = K.statePending, answered: String? = nil) -> Data {
            var card = ConsentFixture.record(state: state, answeredChoice: answered)
            card["round"] = round
            return ConsentFixture.data(card)
        }
        let client = LostCardClient(card: card(round: 1), tracksEffects: false)
        await client.scriptAnswer(.lost)
        let phone = try phone(card(round: 2))
        guard case .notKnown(card: .some) = try await answer("deny", on: phone, client: client) else {
            Issue.record("The old round didn't reach the rules"); return
        }
        guard case .unsure? = phone.page?.state else { Issue.record("The old round settled the answer"); return }
        try phone.tap("deny")
        await checkNoResend(phone, client: client)
        phone.receive(card(round: 2, state: K.stateAnswered, answered: "deny"))
        guard case .settled? = phone.page?.state else { Issue.record("The current round did not settle"); return }
        await checkNoResend(phone, client: client)
    }
}
