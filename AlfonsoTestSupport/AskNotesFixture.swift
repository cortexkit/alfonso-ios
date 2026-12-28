import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A computer that takes notes and answers. It applies a round once per send
/// id, as prefrontal does, and keeps what it was asked in the order it was.
actor NotesComputer: ManagementClient {
    enum Fault: Sendable {
        /// The request never leaves the phone.
        case offline
        /// The computer does what was asked, but its reply is lost.
        case losesReply
        /// The computer does what was asked and answers with a result this app
        /// can't read.
        case garblesReply
        /// The computer does what was asked, but its reply leaves out which
        /// notes it saved.
        case omitsNotes
        case refuses(String)
    }

    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    private struct Opening: Decodable {
        let subject: ReviewSubject
        let notes: [ReviewNoteDraft]
        let sendId: String
    }

    nonisolated let computerID: String? = HarbourWalk.computer
    private(set) var calls: [Call] = []
    private(set) var reviews: [DocumentReview]
    /// How many notes, answers and marks the computer had when each answer to
    /// the question arrived.
    private(set) var itemsBeforeAnswer: [Int] = []
    private(set) var items = 0
    private var receipts: [String: ReviewRoundReceipt] = [:]
    private var record: Data
    private let answerReply: Data?
    private var faults: [String: Fault] = [:]
    /// Documents whose first round never leaves the phone.
    private var unreachable: Set<String> = []
    private var held: Set<String> = []
    private var offline = false
    private let unavailable: Set<String>

    init(ask record: Data = Data("null".utf8), reviews: [DocumentReview] = [], answerReply: Data? = nil,
         unavailable: Set<FedOperation> = []) {
        self.record = record
        self.reviews = reviews
        self.answerReply = answerReply
        self.unavailable = Set(unavailable.map(\.rawValue))
    }

    var rounds: Int { receipts.count }
    func setOffline(_ offline: Bool) { self.offline = offline }
    func fail(_ operation: FedOperation, _ fault: Fault?) { faults[operation.rawValue] = fault }
    /// Keeps the replies to `operation` back until it's let go again.
    func hold(_ operation: FedOperation) { held.insert(operation.rawValue) }
    func letGo(_ operation: FedOperation) { held.remove(operation.rawValue) }
    func loseContact(over artifact: String) { unreachable.insert(artifact) }
    func methods(_ operations: FedOperation...) -> [String] {
        let wanted = Set(operations.map(\.rawValue))
        return calls.map(\.method).filter(wanted.contains)
    }

    func isOperationAvailable(_ method: String) async -> Bool { !unavailable.contains(method) }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        while held.contains(method) { try await Task.sleep(for: .milliseconds(2)) }
        if offline { throw UndispatchedCallError(ManagementCallError(message: "The computer is asleep.")) }
        let fault = faults[method]
        switch fault {
        case .offline: throw UndispatchedCallError(ManagementCallError(message: "The computer is asleep."))
        case let .refuses(code): throw FedFailure.moduleError(code: code, message: "Not shown to a person.", detail: nil)
        case .losesReply, .garblesReply, .omitsNotes, nil: break
        }
        let reply = try answer(method, data: JSONSerialization.data(withJSONObject: params), params: params)
        if case .losesReply = fault { throw URLError(.networkConnectionLost) }
        if case .garblesReply = fault { return Data(#"{"saved":true}"#.utf8) }
        if case .omitsNotes = fault {
            let receipt = try JSONDecoder().decode(ReviewRoundReceipt.self, from: reply)
            return try JSONEncoder().encode(ReviewRoundReceipt(review: receipt.review, round: receipt.round, clientNoteIds: [:], replayed: false))
        }
        return reply
    }

    private func answer(_ method: String, data: Data, params: [String: any Sendable]) throws -> Data {
        switch method {
        case FedOperation.reviewList.rawValue:
            let subject = params["subject"] as? [String: any Sendable] ?? [:]
            let own = reviews.filter {
                if let artifact = subject["artifact"] as? String {
                    return $0.subject.artifact == artifact && $0.subject.ask == subject["ask"] as? String
                }
                return $0.subject.path == subject["path"] as? String
            }
            let rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(own.map(HarbourWalk.summary)))
            return try JSONSerialization.data(withJSONObject: ["reviews": rows, "nextCursor": NSNull()])
        case FedOperation.reviewGet.rawValue:
            return try JSONEncoder().encode(reviews.first { $0.id == params["review"] as? String })
        case FedOperation.reviewWatch.rawValue:
            return try JSONEncoder().encode(ReviewWatchPage(review: params["review"] as? String ?? "", cursor: "c", events: [], more: false))
        case FedOperation.reviewCreate.rawValue:
            let opening = try JSONDecoder().decode(Opening.self, from: data)
            if let artifact = opening.subject.artifact, unreachable.contains(artifact) {
                throw UndispatchedCallError(ManagementCallError(message: "The computer is asleep."))
            }
            if let known = receipts[opening.sendId] { return try JSONEncoder().encode(replayed(known)) }
            let review = DocumentReview(
                id: "review-\(reviews.count + 1)", agentId: HarbourWalk.agent.agentID, askId: nil, subject: opening.subject,
                openedBy: HarbourWalk.user, createdAtMs: .milliseconds(1_000), updatedAtMs: .milliseconds(1_000),
                rounds: [], notes: [])
            reviews.append(review)
            return try take(opening.notes, replies: [], states: [], version: opening.subject.sha256, into: review.id, sendID: opening.sendId)
        case FedOperation.reviewRound.rawValue:
            let round = try JSONDecoder().decode(ReviewRoundRequest.self, from: data)
            if let known = receipts[round.sendId] { return try JSONEncoder().encode(replayed(known)) }
            return try take(round.notes ?? [], replies: round.replies ?? [], states: round.states ?? [], version: round.version,
                            into: round.review, sendID: round.sendId)
        case FedOperation.askGet.rawValue: return record
        case FedOperation.askListPendingForUser.rawValue: return Data("[]".utf8)
        case FedOperation.askPersistAnswer.rawValue:
            itemsBeforeAnswer.append(items)
            if let answerReply { return answerReply }
            var ask = try JSONSerialization.jsonObject(with: record) as? [String: Any] ?? [:]
            ask["answeredAt"] = 1_797_000_100_000
            ask["answer"] = params["answer"] as? String
            record = try JSONSerialization.data(withJSONObject: ask)
            return try JSONSerialization.data(withJSONObject: ["ok": true, "request": ask])
        default: throw ManagementCallError(message: "\(method) is not served here")
        }
    }

    private func replayed(_ receipt: ReviewRoundReceipt) -> ReviewRoundReceipt {
        ReviewRoundReceipt(review: receipt.review, round: receipt.round, clientNoteIds: receipt.clientNoteIds, replayed: true)
    }

    private func take(_ drafts: [ReviewNoteDraft], replies: [ReviewRoundRequest.Reply], states: [ReviewRoundRequest.State],
                      version: String?, into id: String, sendID: String) throws -> Data {
        guard let index = reviews.firstIndex(where: { $0.id == id }) else {
            throw FedFailure.moduleError(code: "review_not_found", message: "Not shown to a person.", detail: nil)
        }
        var review = reviews[index]
        var ids: [String: String] = [:]
        let number = review.rounds.count + 1
        if let version {
            review.rounds.append(ReviewRound(number: number, version: version, sender: HarbourWalk.user, createdAtMs: .milliseconds(2_000),
                                             sendId: sendID, hasSnapshot: false, delivery: nil))
        }
        for draft in drafts {
            let note = "n\(review.notes.count + 1)"
            ids[draft.clientNoteId] = note
            review.notes.append(ReviewNote(
                id: note, clientNoteId: draft.clientNoteId, round: number, author: HarbourWalk.user, kind: draft.kind,
                anchor: draft.anchor, text: draft.text ?? "", replacement: draft.replacement, severity: nil, attachments: [],
                state: .open, createdAtMs: .milliseconds(2_000), replies: []))
        }
        items += drafts.count + replies.count + states.count
        reviews[index] = review
        let receipt = ReviewRoundReceipt(review: review, round: drafts.isEmpty ? nil : number, clientNoteIds: ids, replayed: false)
        receipts[sendID] = receipt
        return try JSONEncoder().encode(receipt)
    }
}

/// An invented question with two documents, and notes on them.
enum HarbourWalk {
    static let computer = "home-pc"
    static let agent = ReviewTarget(agentID: "agent-juniper", agentName: "Juniper")
    static let user = ReviewAuthor(kind: "user", id: nil)
    static let ask = "harbour-handout"
    static let handout = "artifact-handout"
    static let leaflet = "artifact-leaflet"
    static let removed = "Bicycles must be walked through the boatyard arch."
    static let text = """
        # Harbour Walk

        A gentle loop round the old harbour, with boats, sea air and a wide view from the wall.

        ## Two ways round

        - The lower path runs beside the water to the boat sheds.
        - The upper path follows the cliff garden above the harbour and rejoins the quay at the old gate.

        ## Ramp and rail

        A ramp of 8 m with a rail leads down to the landing stage, wide enough for prams and wheelchairs. The rail is on the harbour side.

        ## Lookout and opening hours

        The stone lookout looks back over the masts towards the headland. The gate opens from 8:00 to 20:00 from April to October, and from 9:00 to 16:30 in winter. Entry is free.
        """
    static let page = """
        <!doctype html>
        <title>Harbour Walk</title>
        <section class="leaflet">
          <h1>Harbour Walk</h1>
          <p>Two paths round the old harbour.</p>
          <h2>Two ways round</h2>
          <ul>
          <li>Lower path by the water to the sheds</li>
          <li>The upper path has no steps and
          rejoins the quay at the old gate.</li>
          </ul>
        </section>
        """

    static func sha(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func summary(_ review: DocumentReview) -> ReviewSummary {
        ReviewSummary(id: review.id, agentId: review.agentId, askId: nil, subject: review.subject, createdAtMs: review.createdAtMs,
                      updatedAtMs: review.updatedAtMs, rounds: review.rounds.count, notes: review.notes.count,
                      openNotes: review.notes.filter { $0.state == .open }.count)
    }

    static func anchor(_ quote: String, in text: String = text) throws -> ReviewAnchor {
        let match = try #require(text.range(of: quote), "\(quote) isn't in the text")
        let start = text[..<match.lowerBound].utf8.count
        return try ReviewAnchor(file: MarkdownAnchor.make(file: text, byteRange: start..<(start + quote.utf8.count)))
    }

    static func note(_ id: String, _ kind: ReviewNoteKind = .comment, on quote: String, in text: String = text, _ words: String,
                     state: ReviewNoteState = .open, replies: [(ReviewAuthor, String)] = []) throws -> ReviewNote {
        ReviewNote(id: id, clientNoteId: nil, round: 1, author: user, kind: kind, anchor: try anchor(quote, in: text), text: words,
                   replacement: nil, severity: nil, attachments: [], state: state, createdAtMs: .milliseconds(1_000),
                   replies: replies.enumerated().map { ReviewReply(id: "\(id)-\($0)", author: $1.0, text: $1.1, createdAtMs: .milliseconds(1_500)) })
    }

    static func review(_ notes: [ReviewNote], subject: ReviewSubject) -> DocumentReview {
        let version = subject.sha256 ?? ""
        return DocumentReview(id: "review-1", agentId: agent.agentID, askId: nil, subject: subject, openedBy: user,
                              createdAtMs: .milliseconds(1_000), updatedAtMs: .milliseconds(1_000),
                              rounds: [ReviewRound(number: 1, version: version, sender: user, createdAtMs: .milliseconds(1_000),
                                                   sendId: "earlier", hasSnapshot: false, delivery: nil)], notes: notes)
    }

    /// The question as the computer serves it.
    static func record(options: Bool = true, documents: [String] = [handout, leaflet], revision: Int = 1,
                       handoutBefore: [String] = []) throws -> Data {
        var ask: [String: Any] = [
            "requestID": Self.ask, "question": "Can the handout go to the printer like this?", "askedAt": 1_797_000_000_000,
            "askerSessionID": "ses_juniper_walk", "revision": revision,
            "attachments": documents.map { id -> [String: Any] in
                var attachment: [String: Any] = [
                    "artifactId": id, "kind": "file", "title": id == handout ? "handout.md" : "leaflet.html",
                    "mime": id == handout ? "text/markdown" : "text/html", "byteCount": id == handout ? 637 : 539]
                if id == handout, !handoutBefore.isEmpty { attachment["earlier"] = handoutBefore.map { ["artifactId": $0] } }
                return attachment
            },
        ]
        if options {
            ask["options"] = [["label": "Approve", "description": "Juniper sends it to the printer now."],
                              ["label": "Request changes", "description": "Juniper changes it and asks again."]]
        }
        return try JSONSerialization.data(withJSONObject: ask)
    }

    static func decoded(_ record: Data) throws -> AskRequest { try JSONDecoder().decode(AskRequest.self, from: record) }

    static func key(_ artifact: String, ask: String = ask) -> ReviewDraftKey {
        ReviewDraftKey(computer: computer, subject: .artifact(artifact: artifact, sha256: version(of: artifact), ask: ask))
    }

    static func version(of artifact: String) -> String { sha(artifact == handout ? text : page) }
}

/// The review files of one phone, which stay when the app is closed.
@MainActor
struct NotesPhone {
    let folder = ReviewVectors.temporaryURL("drafts.json").deletingLastPathComponent()

    /// The review stores as a new start of the app opens them.
    func start(_ computer: NotesComputer) throws -> ReviewServices {
        let services = ReviewServices(drafts: try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json")),
                                      reads: try ReviewReadStore(url: folder.appendingPathComponent("reads.json")))
        services.start { $0 == HarbourWalk.computer ? computer : nil }
        return services
    }

    /// Saves notes as their reader does, then leaves the app.
    func write(_ notes: [ReviewNoteDraft], on artifact: String, ask: String = HarbourWalk.ask) throws {
        let store = try ReviewDraftStore(url: folder.appendingPathComponent("drafts.json"))
        for note in notes { try store.save(note, for: HarbourWalk.key(artifact, ask: ask)) }
        try store.finishWriting()
    }

    /// The ask engine of a new start of the app, holding the question.
    func engine(_ computer: NotesComputer, ask: AskRequest) throws -> AskListViewModel {
        let engine = AskListViewModel(client: computer, askDrafts: AskDraftStore(directory: folder.appendingPathComponent("asks")))
        engine.reviews = try start(computer)
        engine.applyLiveRecord(ask)
        return engine
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}
