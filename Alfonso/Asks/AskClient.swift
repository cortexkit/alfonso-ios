import Foundation
import SubcChatAskSupport
import SubcFed

private struct AskClarificationReply: Decodable {
    let thread: [AskThreadEntry]
}

/// How one ask attachment is addressed on the wire.
///
/// Two shapes share the `attachments` key: an inline attachment is addressed by
/// its ordinal, which is also the join key thread entries use, while a CAS
/// artifact pointer is addressed by its id. They are deliberately NOT unified
/// into one ordinal — minting an index for a pointer would put it in the space
/// `attachmentIndexes` joins against, so a pointer and a later inline attachment
/// could both claim 0 and a thread entry would resolve to the wrong evidence.
enum AskAttachmentRef: Hashable, Sendable {
    case inline(Int)
    case artifact(String)

    /// Nil when the producer sent neither identity: the row is still rendered,
    /// but there is nothing to fetch and the UI says so rather than guessing.
    init?(_ attachment: AskAttachment) {
        if let index = attachment.index { self = .inline(index) }
        else if let artifactID = attachment.artifactID, !artifactID.isEmpty {
            self = .artifact(artifactID)
        } else { return nil }
    }

    /// The parameters that fetch this attachment's bytes.
    var params: [String: any Sendable] {
        switch self {
        case let .inline(index): return ["index": index]
        case let .artifact(artifactID): return ["artifactID": artifactID]
        }
    }
}

/// One ask row this build could not read.
///
/// Kept as a value rather than dropped, because an ask that vanishes silently is
/// worse than one that says it is unreadable: the reader has no way to learn that
/// something is waiting on them. The identity is salvaged from the raw row when it
/// carries one, so the row can name WHICH ask and a person can go find it.
struct UnreadableAskRow: Equatable, Sendable, Identifiable {
    let requestID: String?
    /// The asking session, when the row carried it.
    ///
    /// Salvaged so the notice can appear under the alfonso the ask belongs to,
    /// where the reader is already looking, rather than as a fleet-level count
    /// they must go hunting from. A failure is usually in one nested field, so
    /// the identifying ones are typically intact.
    let askerSessionID: String?
    /// The lead agent a worker's ask names, when the row carried it, so the
    /// notice appears under that agent, where a readable worker ask would.
    var headAgentID: String? = nil
    /// The ask's own words, when present: enough to recognise what is waiting.
    let question: String?
    /// The decode failure, kept for diagnosis. The reader is only told that
    /// the ask can't be read here.
    let reason: String
    var id: String { requestID ?? reason }
}

/// A pending-ask read: the rows this build understood, and the ones it did not.
///
/// The two travel together because a caller deciding what to show needs both in
/// the same breath — rendering the readable rows while staying silent about the
/// rest is the failure this type exists to prevent.
// AskRequest is not Sendable. The background decoder transfers a fresh page
// to its caller rather than sharing its rows across actors.
struct AskListPage: Equatable {
    var asks: [AskRequest]
    var unreadable: [UnreadableAskRow]

    /// The nonisolated async boundary keeps row decoding off the UI actor.
    /// No reference to the freshly decoded rows stays on the decoding executor.
    nonisolated static func decodeOffMain(
        reply data: Data, willDecode: (@Sendable () -> Void)? = nil
    ) async throws -> sending AskListPage {
        willDecode?()
        return try decode(reply: data)
    }

    /// The page an `ask.list_pending_for_user` reply carries, from the reply's
    /// bytes. `ManagementClient.pendingAsks()` decodes through this, and so does
    /// `AskListViewModel` when it reads several computers at once, so every
    /// computer's list is decoded by the same rules.
    ///
    /// Decoded ROW BY ROW rather than as one array. A producer may add a field,
    /// spell one differently, or serve a shape an older build never modelled;
    /// when the whole array is decoded at once, any one of those costs the
    /// reader every ask with nothing on screen to say why. One unreadable row
    /// now costs exactly that row, and the row is still reported.
    static func decode(reply data: Data) throws -> AskListPage {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        // Replies wrap the rows in a keyed object (`{"asks": [...]}`); an older
        // reply shape is the bare array. Both are accepted.
        let rows: Any = (raw as? [String: Any]).flatMap { $0["asks"] } ?? raw
        // A reply that is not an array at all still throws: that is the
        // transport or the operation being wrong, not one row, and pretending
        // it is an empty list would hide a broken read behind "no asks".
        guard let rows = rows as? [Any] else {
            throw ManagementCallError(message: "ask list reply was not an array")
        }
        let decoder = JSONDecoder()
        var asks: [AskRequest] = []
        var unreadable: [UnreadableAskRow] = []
        for row in rows {
            do {
                let data = try JSONSerialization.data(withJSONObject: row)
                asks.append(try decoder.decode(AskRequest.self, from: data))
            } catch {
                unreadable.append(salvagedRow(from: row, reason: error.reasonSentence))
            }
        }
        return AskListPage(asks: asks, unreadable: unreadable)
    }

    /// What can still be read off a row the model refused.
    ///
    /// Reads the raw object directly rather than through a model, since the
    /// reason this row is here is that the model refused it. Each key is
    /// accepted in several spellings (`requestID`, `requestId`, `request_id`):
    /// `FedManagementClient` converts live reply keys to camelCase, but a row
    /// that reaches this decoder without that conversion keeps its original
    /// spelling, and a salvage that missed it would lose the very row it
    /// exists to report.
    private static func salvagedRow(from row: Any, reason: String) -> UnreadableAskRow {
        let object = row as? [String: Any]
        func text(_ keys: [String]) -> String? {
            guard let object else { return nil }
            for key in keys {
                if let value = object[key] as? String, !value.isEmpty { return value }
            }
            return nil
        }
        return UnreadableAskRow(
            requestID: text(["requestID", "requestId", "request_id"]),
            askerSessionID: text(["askerSessionID", "askerSessionId", "asker_session_id"]),
            headAgentID: text(["headAgentId", "headAgentID", "head_agent_id"]),
            question: text(["question"]),
            reason: reason)
    }
}

/// Parts of an ask that a computer sends only if the app names them in its request. An older computer doesn't know the
/// name, passes over it and answers without that part.
enum AskReadFeatures {
    /// The computer's name for each change that a proposed Fonso comes with.
    static let hireChangeTitles = "hire-change-titles"
    /// Lets the person read a question that a Fonso asked another Fonso, which
    /// the reply then names as its `recipient` (`AskRecipient`). Without it, or
    /// on an older computer, such a question reads as if there were none.
    static let withRecipient = "with_recipient"
    /// For the list and its watch.
    static var params: [String: any Sendable] { ["clientFeatures": [hireChangeTitles]] }
    /// For one question.
    static func params(requestID: String) -> [String: any Sendable] {
        params.merging(["requestID": requestID, withRecipient: true]) { $1 }
    }
}

/// The ask operations of the Asks surface, expressed over the raw call seam.
/// Mirrors the macOS AskViewModel worker: list → detail → answer → refresh.
extension ManagementClient {
    /// Fleet-wide pending asks. Intentionally unfiltered by recipient or session,
    /// matching the reference client. Decoded row by row (`AskListPage.decode`).
    func pendingAsks() async throws -> AskListPage {
        try AskListPage.decode(reply: try await call(
            method: FedOperation.askListPendingForUser.rawValue, params: AskReadFeatures.params))
    }

    /// One ask by identity; nil when the server reports it gone. Whether it
    /// lies with another Fonso, only `askWithHireDecision` tells.
    func ask(requestID: String) async throws -> AskRequest? {
        let raw = try await callValue(
            method: FedOperation.askGet.rawValue, params: AskReadFeatures.params(requestID: requestID))
        if raw is NSNull { return nil }
        return try Self.decodeValue(AskRequest.self, from: raw)
    }

    /// One ask with the parts of the reply that `AskRequest` has no fields for:
    /// a hire proposal, and the Fonso that it lies with.
    func askWithHireDecision(requestID: String) async throws -> HireDecisionRead? {
        let raw = try await callValue(method: FedOperation.askGet.rawValue, params: AskReadFeatures.params(requestID: requestID))
        if raw is NSNull { return nil }
        return try Self.decodeValue(HireDecisionRead.self, from: raw)
    }

    /// Submits an answer and parses the documented reply shapes. Conflicts and
    /// cancellations surface as outcomes, not thrown errors.
    ///
    /// Sent as a tracked call: a failed call throws `ManagementTrackedCallError`,
    /// which carries the transport's effect id when the transport assigned
    /// one, so a lost reply can then be read later with `settledMutation` and
    /// `AskReplies.answerOutcome` instead of being guessed at or sent again.
    func persistAnswer(
        requestID: String, expectedRevision: Int, answer: String, photos: [MessageAttachment] = [], answeredAt: Int64? = nil,
        replyText: String? = nil,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> AskPersistAnswerOutcome {
        let references = try await AskPhotos.upload(photos, client: self)
        var params: [String: any Sendable] = [
            "requestID": requestID, "expectedRevision": expectedRevision, "answer": answer,
        ]
        if let answeredAt { params["answeredAt"] = answeredAt }
        if let replyText { params["reply"] = replyText }
        if !references.isEmpty { params["attachments"] = references.map(\.params) }
        let reply = try await callAskChange(
            method: FedOperation.askPersistAnswer.rawValue,
            params: params, sleep: sleep)
        try AskPhotos.checkReply(reply.body, hasPhotos: !photos.isEmpty)
        return try AskReplies.answerOutcome(reply.body)
    }

    /// Answers the current round of a form ask: one value per question, keyed
    /// by question id, with `expectedRevision`, the revision of the form the
    /// person saw. Sent as a tracked call, as `persistAnswer` is, and its
    /// reply read by `AskReplies.formOutcome`.
    func persistFormAnswers(
        requestID: String, expectedRevision: Int, answers: [String: AskFormAnswerValue],
        photos: [MessageAttachment] = [],
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> AskPersistAnswerOutcome {
        let references = try await AskPhotos.upload(photos, client: self)
        var params: [String: any Sendable] = [
            "requestID": requestID,
            "answers": answers.mapValues(\.param),
            "expectedRevision": expectedRevision,
        ]
        if !references.isEmpty { params["attachments"] = references.map(\.params) }
        let reply = try await callAskChange(
            method: FedOperation.askPersistAnswer.rawValue,
            params: params, sleep: sleep)
        try AskPhotos.checkReply(reply.body, hasPhotos: !photos.isEmpty)
        return try AskReplies.formOutcome(reply.body)
    }

    /// Fetches the bytes for one evidence attachment after the reader explicitly
    /// opens it. Digests stay on the polled list path; only this detail action
    /// carries the attachment payload.
    ///
    /// The artifact arm is a ranged read: one call returns at most one page
    /// and names where the next begins. `offset` asks for that next page; the
    /// inline arm has no pages and ignores it, so it is only sent when non-zero.
    func askAttachmentContent(
        requestID: String, ref: AskAttachmentRef, offset: Int = 0
    ) async throws -> AskAttachmentPayload {
        var params: [String: any Sendable] = ["requestID": requestID, AskReadFeatures.withRecipient: true]
        params.merge(ref.params) { _, new in new }
        if offset > 0 { params["offset"] = offset }
        let raw = try await callValue(
            method: FedOperation.askAttachmentContent.rawValue, params: params)
        return try Self.decodeValue(AskAttachmentPayload.self, from: raw)
    }

    /// Appends a reader question to an ask's clarification thread without
    /// answering or resolving the ask. The daemon returns the complete ordered
    /// thread, so callers can update their displayed copy without an extra read.
    func requestAskClarification(
        requestID: String,
        requestText: String,
        atMs: Int64? = nil,
        photos: [MessageAttachment] = [],
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> [AskThreadEntry] {
        let references = try await AskPhotos.upload(photos, client: self)
        var params: [String: any Sendable] = [
            "requestID": requestID,
            "requestText": requestText,
        ]
        if let atMs { params["atMs"] = atMs }
        if !references.isEmpty { params["attachments"] = references.map(\.params) }
        let reply = try await callAskChange(
            method: FedOperation.askRequestClarification.rawValue, params: params, sleep: sleep)
        try AskPhotos.checkReply(reply.body, hasPhotos: !photos.isEmpty)
        return try AskReplies.clarification(reply.body)
    }

    /// Dismisses a pending ask without answering it.
    ///
    /// Uses the resolve op rather than the blunt cancel: this one refuses when
    /// the ask was already answered and is scoped to the agent that asked, so a
    /// dismissal cannot erase an answer someone gave in the meantime or reach
    /// an ask belonging to a different session.
    ///
    /// `askerSessionID` is required by the daemon and is the ask's own field:
    /// passing the wrong one reads as not-found rather than dismissing the
    /// wrong record.
    ///
    /// Sent as a tracked call, as `persistAnswer` is, and its reply read by
    /// `AskReplies.dismissOutcome`.
    ///
    /// `expectedRevision` is the revision of the question the person saw (1
    /// for a question with no `revision`). The computer dismisses only that
    /// revision: if the agent changed the question since, nothing is
    /// dismissed and the reply carries the current question, thrown as
    /// `AskRevised`. A computer that doesn't offer the checked operation
    /// refuses it, and the phone then disables Dismiss rather than falling back
    /// to the unchecked one.
    func dismissAsk(requestID: String, askerSessionID: String, expectedRevision: Int,
                    sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> AskDismissOutcome {
        let reply = try await callAskChange(
            method: FedOperation.askResolveUserAskChecked.rawValue,
            params: [
                "requestID": requestID,
                "askerSessionID": askerSessionID,
                "resolution": "dismissed from the phone",
                "expectedRevision": expectedRevision,
            ], sleep: sleep)
        return try AskReplies.dismissOutcome(reply.body)
    }

    /// `revision` is the one the person saw, for a computer that checks it.
    func changeAskParking(requestID: String, change: AskParkingChange, revision: Int? = nil,
                          sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> AskParkingReply {
        var params = change.params
        params["id"] = requestID
        if let revision { params["revision"] = revision }
        let reply = try await callAskChange(method: FedOperation.askKeepForLater.rawValue, params: params, sleep: sleep)
        return try AskReplies.parking(reply.body, requestID: requestID)
    }
}

/// Reads the replies of ask mutations. Used both for a reply that
/// came back and for one the transport recorded after the connection lost it
/// (`ManagementClient.settledMutation`), so the two are read by the same rules.
enum AskReplies {
    static func parking(_ data: Data, requestID: String) throws -> AskParkingReply {
        let reply = try JSONDecoder().decode(AskParkingReply.self, from: data)
        guard reply.id == requestID else { throw ManagementCallError(message: "Ask parking reply named another ask") }
        return reply
    }

    static func clarification(_ data: Data) throws -> [AskThreadEntry] {
        try JSONDecoder().decode(AskClarificationReply.self, from: data).thread
    }

    /// Reads an `ask.persist_answer` reply to a one-question answer. A refusal
    /// because the chosen option was removed is thrown as
    /// `AskOptionRemovedError`.
    static func answerOutcome(_ data: Data) throws -> AskPersistAnswerOutcome {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try checkRevision(raw)
        if let reply = raw as? [String: Any], reply["ok"] as? Bool == false,
           reply["code"] as? String == "has_reports" {
            throw ManagementCallError(message: "The Fonso wasn't retired.", code: "has_reports",
                detail: ManagementCallError.decodeDetail(reply["detail"]))
        }
        if let reply = raw as? [String: Any],
           reply["ok"] as? Bool == false,
           reply["code"] as? String == "option_removed",
           let request = reply["request"] {
            let data = try JSONSerialization.data(withJSONObject: request)
            _ = try JSONDecoder().decode(AskRequest.self, from: data)
            throw AskOptionRemovedError(requestData: data)
        }
        return try AskPersistAnswerReplyParser.parse(raw)
    }

    /// Reads an `ask.persist_answer` reply to a form's answers. A refusal
    /// naming the answers prefrontal won't take is thrown as
    /// `AskFormAnswersRefused`, and a form that changed since it was read as
    /// `AskRevised`. Every other reply parses like a one-question answer.
    static func formOutcome(_ data: Data) throws -> AskPersistAnswerOutcome {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try checkRevision(raw)
        if let reply = raw as? [String: Any], reply["ok"] as? Bool == false,
           reply["code"] as? String == "invalid_answers" {
            throw AskFormAnswersRefused(reply: reply)
        }
        return try AskPersistAnswerReplyParser.parse(raw)
    }

    /// Older computers use `conflict` for revisions as well as recorded answers.
    /// Only a still-open record means the question changed, never its error text.
    private static func checkRevision(_ raw: Any, codes: Set<String> = ["ask_revised", "conflict"]) throws {
        guard let reply = raw as? [String: Any], reply["ok"] as? Bool == false,
              let code = reply["code"] as? String, codes.contains(code),
              let request = reply["request"] else { return }
        let data = try JSONSerialization.data(withJSONObject: request)
        let record = try JSONDecoder().decode(AskRequest.self, from: data)
        if record.isPending { throw AskRevised(requestData: data) }
    }

    /// Reads an `ask.resolve_user_ask_checked` reply (`AskDismissReplyParser`).
    /// A refusal because the question changed since it was shown is thrown as
    /// `AskRevised`; the checked operation names that only `ask_revised`.
    static func dismissOutcome(_ data: Data) throws -> AskDismissOutcome {
        let raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try checkRevision(raw, codes: ["ask_revised"])
        return AskDismissReplyParser.parse(raw)
    }
}

/// The server refused an answer because its option was removed. Unlike a
/// transport failure, this means the ask is still open. Store the reply's
/// current request as bytes so the error can cross concurrency boundaries.
struct AskOptionRemovedError: Error {
    let requestData: Data
}
