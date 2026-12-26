import Foundation

/// What one document's saved notes hold that the computer hasn't accepted yet.
struct ReviewUnsentNotes: Equatable, Sendable {
    let key: ReviewDraftKey
    /// The document the notes are on, at the version they were written on, or
    /// nil when the saved notes name only their review.
    var document: ReviewDraftKey.Subject?
    /// Everything that waits: notes, answers in a thread, and Done or Reopen
    /// marks. None waits in a round the computer answered, even if this app
    /// couldn't read or file the reply.
    let count: Int
    /// The notes that say nothing, which don't go with an answer.
    let empty: Int
    /// Where the round goes that was made from these notes, once a send has
    /// started. The same round is sent again until the computer answers.
    let round: ReviewSubmission.Target?
    /// The computer refused the round, so it won't take these notes as they are.
    let isRefused: Bool
    let refusal: ReviewRefusal?
    /// Whether the refusal named one note, answer or mark, which the reader
    /// marks.
    let marksAnItem: Bool

    init?(_ entry: ReviewDraftStore.Entry) {
        let edits = entry.edits
        // A round already made is sent as it was made.
        let sending = Set((entry.pending?.notes ?? entry.drafts.filter { !$0.isEmpty }).map(\.clientNoteId))
        count = entry.arrived == true ? 0 : sending.count + edits.replies.count + edits.states.count
        empty = entry.drafts.count { $0.isEmpty && !sending.contains($0.clientNoteId) }
        guard count + empty > 0 else { return nil }
        key = entry.key
        document = entry.document ?? Self.document(of: entry)
        round = entry.pending?.target
        isRefused = entry.pending != nil && entry.disposition == .refused
        refusal = entry.refusal
        marksAnItem = entry.itemIssue != nil
    }

    private static func document(of entry: ReviewDraftStore.Entry) -> ReviewDraftKey.Subject? {
        if case .artifact = entry.key.subject { return entry.key.subject }
        return entry.receipt.flatMap { document(of: $0.review) }
    }

    /// The attachment `review` is on, at the version its newest round was made
    /// on; nil for a review of anything else.
    static func document(of review: DocumentReview) -> ReviewDraftKey.Subject? {
        guard review.subject.kind == .artifact, let artifact = review.subject.artifact, let ask = review.subject.ask,
              let version = review.rounds.last?.version ?? review.subject.sha256 else { return nil }
        return .artifact(artifact: artifact, sha256: version, ask: ask)
    }

    /// Why the computer refused the round, in the reader's words.
    @MainActor var refusalSentence: String {
        if marksAnItem { return ReviewReaderModel.markedRefusalSentence }
        if refusal == .invalidSubject { return ReviewReaderModel.declinedSentence }
        return ReviewReaderModel.sentence(for: refusal)
    }
}

/// What waits in one document, word for word. Two are equal only while no
/// note, answer or mark was added, changed or removed; empty notes don't count.
struct ReviewWaitingWords: Equatable {
    var notes: [String: ReviewNoteDraft] = [:]
    var replies: [String: ReviewReplyDraft] = [:]
    var states: [String: ReviewRoundRequest.State] = [:]

    mutating func add(_ entry: ReviewDraftStore.Entry) {
        for note in entry.drafts where !note.isEmpty { notes[note.clientNoteId] = note }
        for reply in entry.edits.replies { replies[reply.id] = reply }
        for state in entry.edits.states { states[state.note] = state }
    }
}

extension ReviewServices {
    /// What waits in each attachment of the question `ask`, by artifact id. It
    /// stays equal when notes only move under their review as it's found.
    func waitingWords(computer: String, ask: String) -> [String: ReviewWaitingWords] {
        guard let drafts else { return [:] }
        return unsentNotes(computer: computer, ask: ask).reduce(into: [:]) { words, notes in
            guard notes.count > 0, case let .artifact(artifact, _, _)? = notes.document else { return }
            words[artifact, default: ReviewWaitingWords()].add(drafts.entry(for: notes.key))
        }
    }

    /// What became of one attachment's notes after a try to send them.
    enum Delivery: Equatable {
        case accepted
        /// The computer refused the round, and the saved notes say why.
        case refused
        /// The computer takes no notes on this attachment at all, for the
        /// reason given. No round was made, so nothing saved says so.
        case notTaken(String)
        /// Nothing is known to have arrived. Another try sends the same round.
        case unreachable
    }

    /// The notes written from the question `ask` that are still only on this
    /// phone, in the order they were saved. They're found without opening the
    /// document.
    func unsentNotes(computer: String, ask: String) -> [ReviewUnsentNotes] {
        (drafts?.unsent ?? []).compactMap { notes in
            guard notes.key.computer == computer else { return nil }
            var notes = notes
            if notes.document == nil, case let .review(review) = notes.key.subject,
               let kept = reads?.record(for: ReviewLocation(computer: computer, review: review))?.review {
                // Notes saved before the phone recorded their document.
                notes.document = ReviewUnsentNotes.document(of: kept)
            }
            guard case .artifact(_, _, ask)? = notes.document else { return nil }
            return notes
        }
    }

    /// Sends the notes on the attachment `artifact` of the question `ask` the
    /// way its reader does, without a reader on screen. Empty notes stay
    /// behind.
    func sendUnsentNotes(on artifact: String, ask: String, through client: any ManagementClient,
                         target: ReviewTarget) async -> Delivery {
        guard let computer = client.computerID else { return .unreachable }
        func left() -> [ReviewUnsentNotes] {
            unsentNotes(computer: computer, ask: ask).filter {
                guard $0.count > 0 else { return false }
                if case .artifact(artifact, _, _)? = $0.document { return true }
                return false
            }
        }
        let started = left().filter { $0.round != nil && !$0.isRefused }
        // Notes not yet in a round go first. A round whose reply was lost may
        // have opened the review these go into, and the phone can't settle that
        // round while newer notes wait on the same review.
        if let fresh = left().last(where: { $0.round == nil }), case let .artifact(_, version, _)? = fresh.document {
            // Sending needs no text: each note already holds its passage.
            let model = ReviewReaderModel(
                document: .attachment(artifact: artifact, ask: ask), file: "", sha256: version, computerID: computer,
                target: target, client: client, services: self, parsedBlocks: [])
            await model.open()
            if case let .declined(sentence) = model.phase { return .notTaken(sentence) }
            if let sentence = model.refusedCheck { return .notTaken(sentence) }
            guard model.phase == .ready else { return .unreachable }
            guard await takesNotes(client, opening: model.reviewID == nil) else { return .notTaken(Self.refusedSentence) }
            await model.send(leavingEmptyNotes: true)
            let unsettled = left().contains { notes in !notes.isRefused && !started.contains { $0.key == notes.key } }
            if unsettled { return .unreachable }
        }
        for notes in started {
            guard let round = notes.round else { continue }
            var opening = false
            if case .create = round { opening = true }
            guard await takesNotes(client, opening: opening) else { return .notTaken(Self.refusedSentence) }
            _ = try? await outbox?.send(notes.key, target: round)
        }
        let rest = left()
        if rest.isEmpty { return .accepted }
        return rest.allSatisfy(\.isRefused) ? .refused : .unreachable
    }

    private static let refusedSentence = ReviewReaderModel.sentence(for: nil as ReviewRefusal?)

    /// Whether the computer offers the call a round needs. A round it doesn't
    /// offer would wait forever, and the answer with it.
    private func takesNotes(_ client: any ManagementClient, opening: Bool) async -> Bool {
        let operation: FedOperation = opening ? .reviewCreate : .reviewRound
        return await client.isOperationAvailable(operation.rawValue)
    }
}
