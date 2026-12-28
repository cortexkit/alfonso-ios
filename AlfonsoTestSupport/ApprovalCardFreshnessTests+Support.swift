import Foundation
import Testing
@testable import Alfonso

/// One paired computer's consent module whose calls a test can hold at the
/// computer and release one at a time, so a read can be made to answer after
/// a read that started later. A held list or detail read returns what the
/// computer had when it was asked; a held answer waits before the store's
/// dispatch check runs, as a write waiting to leave does.
actor GatedCardComputer: ManagementClient {
    enum GetReply: Sendable {
        /// These bytes, exactly, whether or not they read as a card.
        case bytes(Data)
        /// The call fails without an answer, as when the computer is offline.
        case offline
    }

    enum AnswerReply: Sendable {
        case refused(code: String)
        case afterDispatch(Data)
        case retained(Data)
        case rejected(Data)
        case notSent
        case offline
    }

    nonisolated let computerID: String?
    private var listed: [Data]
    private var revision = 1
    private var getReplies: [GetReply] = []
    private var openingCard: (id: String, data: Data)?
    private var answerReplies: [AnswerReply] = []
    private var retained: Data?
    private var pages: [Data] = []
    private(set) var details = 0
    private(set) var revisions: [String?] = []
    private var holds: [String: Int] = [:]
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Answers blocked before they were sent.
    private(set) var vetoes = 0
    /// The choice of every answer that reached the computer.
    private(set) var answers: [String] = []

    init(cards: [Data] = [], computerID: String? = nil) {
        listed = cards
        self.computerID = computerID
    }

    /// Serves a changed list: these cards, under a new revision.
    func list(_ cards: [Data]) {
        listed = cards
        revision += 1
    }

    func queueGet(_ reply: GetReply) { getReplies.append(reply) }
    /// In the place of every scripted read.
    func answerEveryGet(with card: Data) { getReplies = Array(repeating: .bytes(card), count: 20) }
    func serveWhenOpened(id: String, card: Data) { openingCard = (id, card) }
    func queuePage(_ page: Data) { pages.append(page) }
    func queueAnswer(_ reply: AnswerReply) { answerReplies.append(reply) }

    /// Holds the next call of `operation` until `open(_:)`.
    func hold(_ operation: FedOperation) { holds[operation.rawValue, default: 0] += 1 }

    /// How many calls of `operation` are waiting at the computer.
    func held(_ operation: FedOperation) -> Int { waiting[operation.rawValue]?.count ?? 0 }

    /// Releases the oldest held call of `operation`.
    func open(_ operation: FedOperation) {
        guard var queue = waiting[operation.rawValue], !queue.isEmpty else { return }
        let next = queue.removeFirst()
        waiting[operation.rawValue] = queue
        next.resume()
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method.hasPrefix("consent.")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.consentGet.rawValue, let openingCard,
           params[ElicitationWireKeys.paramElicitationID] as? String == openingCard.id {
            // Opening checks its current card before the test's scripted reads can race an answer.
            self.openingCard = nil
            return openingCard.data
        }
        let reply = respond(method, params)
        await gate(method)
        return try reply.get()
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        let holdReply: Bool
        if case .afterDispatch = answerReplies.first { holdReply = true } else { holdReply = false }
        if !holdReply { await gate(method) }
        guard dispatchAllowed?() != false else {
            vetoes += 1
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        if case .notSent = answerReplies.first {
            answerReplies.removeFirst()
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(URLError(.notConnectedToInternet)))
        }
        answers.append(params[ElicitationWireKeys.paramChoiceID] as? String ?? "")
        if case let .retained(body) = answerReplies.first {
            answerReplies.removeFirst()
            retained = body
            throw ManagementTrackedCallError(effect: "retained", underlying: URLError(.timedOut))
        }
        do {
            let body = try respond(method, params).get()
            if holdReply { await gate(method) }
            return ManagementTrackedReply(body: body, effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try #require(effect == "retained" && method == FedOperation.consentAnswer.rawValue)
        return try #require(retained)
    }

    private func gate(_ method: String) async {
        guard let count = holds[method], count > 0 else { return }
        holds[method] = count - 1
        await withCheckedContinuation { waiting[method, default: []].append($0) }
    }

    private func respond(_ method: String, _ params: [String: any Sendable]) -> Result<Data, any Error> {
        switch method {
        case FedOperation.consentListPending.rawValue:
            revisions.append(params["if_revision"] as? String)
            if !pages.isEmpty { return .success(pages.removeFirst()) }
            let token = "r\(revision)"
            if params["if_revision"] as? String == token {
                return .success(ConsentFixture.data(["revision": token, "unchanged": true]))
            }
            let rows = listed.compactMap { try? JSONSerialization.jsonObject(with: $0) }
            return .success(ConsentFixture.data([ElicitationWireKeys.listRows: rows, "revision": token]))
        case FedOperation.consentGet.rawValue:
            details += 1
            guard !getReplies.isEmpty else {
                return .failure(ManagementCallError(message: "No such card", code: "elicitation_not_found"))
            }
            switch getReplies.removeFirst() {
            case let .bytes(data): return .success(data)
            case .offline: return .failure(URLError(.timedOut))
            }
        case FedOperation.consentAnswer.rawValue:
            guard !answerReplies.isEmpty else { return .failure(ManagementCallError(message: "answer not scripted")) }
            switch answerReplies.removeFirst() {
            case let .refused(code): return .failure(ManagementCallError(message: "refused", code: code))
            case let .afterDispatch(body), let .rejected(body): return .success(body)
            case .notSent, .retained: return .failure(ManagementCallError(message: "Unexpected untracked answer"))
            case .offline: return .failure(URLError(.timedOut))
            }
        default:
            return .failure(ManagementCallError(message: "\(method): not scripted"))
        }
    }
}
