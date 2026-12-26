import Foundation
import SubcChatAskSupport

private struct ReviewListReply: Decodable { let reviews: [ReviewSummary] }

/// One page of an agent's reviews, newest created first. `nextCursor` is nil
/// on the last page.
struct ReviewListPage: Decodable, Equatable, Sendable {
    let reviews: [ReviewSummary]
    let nextCursor: String?
}

struct ReviewRoundRequest: Codable, Equatable, Sendable {
    struct Reply: Codable, Equatable, Sendable {
        let note: String
        let text: String
    }

    struct State: Codable, Equatable, Sendable {
        let note: String
        let state: String
        let reason: String?

        init(note: String, state: ReviewNoteState, reason: String? = nil) {
            self.note = note
            self.state = state.rawValue
            self.reason = reason
        }

        var noteState: ReviewNoteState? { ReviewNoteState(rawValue: state) }
    }

    let review: String
    let sendId: String
    let version: String?
    let notes: [ReviewNoteDraft]?
    let replies: [Reply]?
    let states: [State]?
}

/// A replay uses the same request construction as the first attempt.
enum ReviewRequests {
    static func submission(_ submission: ReviewSubmission) throws -> (method: String, params: [String: any Sendable]) {
        switch submission.target {
        case let .create(agent, subject):
            var params: [String: any Sendable] = [
                "notes": try submission.notes.map { try ReviewWire.params($0) }, "sendId": submission.sendId,
            ]
            if subject.kind == .artifact {
                // Prefrontal sends an attachment's notes to the agent of the question
                // it is on, so the request names the question and no agent.
                // The question says which review the notes go into, since one
                // attachment can be on several questions, so the phone never
                // sends a request without it.
                guard let ask = subject.ask, !ask.isEmpty else { throw ReviewRequestError.attachmentWithoutAsk }
            } else {
                params["agent"] = agent
            }
            params["subject"] = try ReviewWire.params(subject)
            return (FedOperation.reviewCreate.rawValue, params)
        case let .round(review, version):
            if !submission.notes.isEmpty, version == nil { throw ReviewRequestError.roundWithoutVersion }
            let replies = submission.edits?.replies.map { ReviewRoundRequest.Reply(note: $0.note, text: $0.text) } ?? []
            let states = submission.edits?.states ?? []
            let request = ReviewRoundRequest(review: review, sendId: submission.sendId,
                                             version: submission.notes.isEmpty ? nil : version,
                                             notes: submission.notes.isEmpty ? nil : submission.notes,
                                             replies: replies.isEmpty ? nil : replies, states: states.isEmpty ? nil : states)
            return (FedOperation.reviewRound.rawValue, try ReviewWire.params(request))
        }
    }

    static func get(review: String) -> [String: any Sendable] { ["review": review] }

    /// The reviews of the stored artifact `artifact`, newest first: only those
    /// opened from the question `ask` when it's given, since prefrontal narrows the
    /// list by a subject's `ask` itself, otherwise those from every question.
    /// A continuation sends the same filter with the cursor the previous page
    /// returned, which is opaque.
    static func list(artifact: String, ask: String? = nil, cursor: String? = nil) -> [String: any Sendable] {
        var subject: [String: any Sendable] = ["kind": "artifact", "artifact": artifact]
        if let ask { subject["ask"] = ask }
        var params: [String: any Sendable] = ["subject": subject]
        if let cursor { params["cursor"] = cursor }
        return params
    }

    /// Computer identity comes from the holding route, not the file's version.
    static func list(path: String, agent: String? = nil, open: Bool? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["subject": ["kind": "file", "path": path]]
        if let agent { params["agent"] = agent }
        if let open { params["open"] = open }
        return params
    }

    /// Every review with `agent`, open or closed. A cursor is bound to the
    /// filters it was returned under, so a continuation sends the same agent
    /// and no other filter.
    static func list(agent: String, limit: Int, cursor: String? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["agent": agent, "limit": limit]
        if let cursor { params["cursor"] = cursor }
        return params
    }

    static func watch(review: String, cursor: String? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["review": review]
        if let cursor { params["cursor"] = cursor }
        return params
    }

    static func diff(review: String, round: Int, fileCursor: String? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["review": review, "round": round]
        if let fileCursor { params["fileCursor"] = fileCursor }
        return params
    }

}

extension ManagementClient {
    func reviewSend(_ submission: ReviewSubmission, computer: String) async throws -> ReviewRoundReceipt {
        let request = try ReviewRequests.submission(submission)
        let data = try await reviewReply(method: request.method, params: request.params, computer: computer)
        do { return try JSONDecoder().decode(ReviewRoundReceipt.self, from: data) }
        catch { throw ReviewReplyUnreadable(underlying: error) }
    }

    func reviewCreate(computer: String, agent: String, subject: ReviewSubject, notes: [ReviewNoteDraft],
                      sendId: String) async throws -> ReviewRoundReceipt {
        try await reviewSend(ReviewSubmission(target: .create(agent: agent, subject: subject), notes: notes, sendId: sendId),
                             computer: computer)
    }

    func reviewRound(at location: ReviewLocation, version: String, notes: [ReviewNoteDraft],
                     sendId: String) async throws -> ReviewRoundReceipt {
        try await reviewSend(ReviewSubmission(target: .round(review: location.review, version: version), notes: notes, sendId: sendId),
                             computer: location.computer)
    }

    func reviewGet(at location: ReviewLocation) async throws -> DocumentReview {
        try await reviewCall(DocumentReview.self, method: FedOperation.reviewGet.rawValue,
                             params: ReviewRequests.get(review: location.review), computer: location.computer)
    }

    /// Preserve prefrontal's newest-first order across sha256 versions of the same path.
    func reviewList(computer: String, path: String, agent: String? = nil, open: Bool? = nil) async throws -> [ReviewSummary] {
        return try await reviewCall(ReviewListReply.self, method: FedOperation.reviewList.rawValue,
                                    params: ReviewRequests.list(path: path, agent: agent, open: open), computer: computer).reviews
    }

    /// One page of the reviews of the stored artifact `artifact`: those from
    /// the question `ask` when it's given, otherwise from every question it is
    /// on.
    func reviewListPage(
        computer: String, artifact: String, ask: String? = nil, cursor: String? = nil
    ) async throws -> ReviewListPage {
        try await reviewCall(ReviewListPage.self, method: FedOperation.reviewList.rawValue,
                             params: ReviewRequests.list(artifact: artifact, ask: ask, cursor: cursor), computer: computer)
    }

    /// One page of every review with `agent` on this client's computer.
    /// Refusals are thrown as they came, with their code
    /// (`Error.managementCode`), since the caller decides by code whether the
    /// computer offers the list at all.
    func reviewListPage(agent: String, limit: Int, cursor: String? = nil) async throws -> ReviewListPage {
        let data = try await call(method: FedOperation.reviewList.rawValue,
                                  params: ReviewRequests.list(agent: agent, limit: limit, cursor: cursor))
        return try JSONDecoder().decode(ReviewListPage.self, from: data)
    }

    func reviewWatch(at location: ReviewLocation, cursor: String? = nil) async throws -> ReviewWatchPage {
        try await reviewCall(ReviewWatchPage.self, method: FedOperation.reviewWatch.rawValue,
                             params: ReviewRequests.watch(review: location.review, cursor: cursor), computer: location.computer)
    }

    func reviewDiff(at location: ReviewLocation, round: Int, fileCursor: String? = nil) async throws -> ReviewDiffPage {
        try await reviewCall(ReviewDiffPage.self, method: FedOperation.reviewDiff.rawValue,
                             params: ReviewRequests.diff(review: location.review, round: round, fileCursor: fileCursor),
                             computer: location.computer)
    }

    private func reviewCall<T: Decodable>(_ type: T.Type, method: String, params: [String: any Sendable],
                                         computer: String) async throws -> T {
        try JSONDecoder().decode(type, from: await reviewReply(method: method, params: params, computer: computer))
    }

    /// The result of a review call, or its refusal thrown with its code.
    private func reviewReply(method: String, params: [String: any Sendable], computer: String) async throws -> Data {
        // This client only speaks for its own computer, so a call meant for
        // another one is never sent, even after the review's Fonso moved here.
        // Only the round sender (`ReviewRoundOutbox`) follows a Fonso, and only
        // once the computer it moved from has refused the round.
        guard computerID == computer else {
            throw UndispatchedCallError(ManagementCallError(message: "This client does not reach the computer holding the review."))
        }
        let mutations = [FedOperation.reviewCreate, .reviewRound, .askPersistAnswer]
        do {
            return try await mutations.contains(where: { $0.rawValue == method })
                ? callRetryingStoreBusy(method: method, params: params, cadence: .seconds(5))
                : call(method: method, params: params)
        }
        catch {
            if error.storeBusyRetryDelay != nil { throw error }
            if let code = error.managementCode {
                let detail = error.managementDetail
                throw ReviewCallRefused(refusal: ReviewRefusal(code: code, detail: detail), message: error.reasonSentence,
                                        index: ReviewRoundRefusalIndex(detail))
            }
            throw error
        }
    }
}

/// The computer answered a round with a result this app can't read. A refusal
/// comes as an error instead, so the round is taken to have arrived.
struct ReviewReplyUnreadable: LocalizedError {
    let underlying: any Error
    var errorDescription: String? { underlying.reasonSentence }
}

enum ReviewRequestError: Error, Equatable {
    /// An attachment review named no question. Never sent, so prefrontal never
    /// chooses among the questions the attachment is on.
    case attachmentWithoutAsk
    case roundWithoutVersion
}

enum ReviewAsk {
    static func reviewID(in ask: AskRequest) -> String? {
        ask.review
    }
}

/// Codable request models omit absent optionals. Convert recursively to the
/// management seam's Sendable JSON graph without unsafe Foundation casts.
enum ReviewWire {
    static func params<T: Encodable>(_ value: T) throws -> [String: any Sendable] {
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        guard case let .object(object) = json else { throw ReviewReadError.wrongReview }
        return object.mapValues(sendable)
    }

    private static func sendable(_ value: JSONValue) -> any Sendable {
        switch value {
        case let .string(value): value
        case let .number(value): value
        case let .bool(value): value
        case let .array(values): values.map(sendable)
        case let .object(values): values.mapValues(sendable)
        case .null: NSNull()
        }
    }
}
