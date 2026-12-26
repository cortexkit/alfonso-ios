import Foundation
import Observation
import Synchronization

struct ReviewLocation: Codable, Hashable, Sendable {
    let computer: String
    let review: String
}

struct ReviewDraftKey: Codable, Hashable, Sendable {
    enum Subject: Codable, Hashable, Sendable {
        case review(String)
        case file(path: String, sha256: String)
        case diff(repository: String, base: String, head: String)
        /// An attachment opened from the question `ask`. The same artifact
        /// opened from another question is another draft, since its notes
        /// go into that question's review.
        case artifact(artifact: String, sha256: String, ask: String)
    }
    let computer: String
    let subject: Subject
}

struct ReviewSubmission: Codable, Equatable, Sendable {
    enum Target: Codable, Equatable, Sendable {
        case create(agent: String, subject: ReviewSubject)
        case round(review: String, version: String?)
    }
    let target: Target
    let notes: [ReviewNoteDraft]
    let sendId: String
    var edits: ReviewThreadEdits? = nil
}

struct ReviewReplyDraft: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let note: String
    var text: String
}

struct ReviewThreadEdits: Codable, Equatable, Sendable {
    var replies: [ReviewReplyDraft] = []
    var states: [ReviewRoundRequest.State] = []
    var isEmpty: Bool { replies.isEmpty && states.isEmpty }
}

enum ReviewSendDisposition: String, Codable, Sendable {
    case waiting, refused, uncertain
}

enum ReviewStoreError: Error {
    case pendingRound, noDrafts, differentTarget, missingMapping, conflictingDrafts
}

/// Encodes and writes the saved drafts off the main thread, one write at a
/// time. While a write runs, only the newest state waits behind it.
private final class ReviewDraftWriter: Sendable {
    typealias Finished = @MainActor @Sendable (_ saved: Bool) -> Void

    private struct State {
        var waiting: [ReviewDraftStore.Entry]?
        var finished: [Finished] = []
        /// Why the last write failed, or nil when it reached the disk.
        var failure: (any Error)?
    }

    /// Shared by every store, so one that opens the file reads what another
    /// has already started to save.
    private static let queue = DispatchQueue(label: "review-draft-writes", qos: .userInitiated)
    private let url: URL
    private let state = Mutex(State())

    init(url: URL) { self.url = url }

    /// Starts saving `entries` and returns at once. `finished` hears whether
    /// they, or a newer state that includes them, reached the disk.
    func start(_ entries: [ReviewDraftStore.Entry], finished: Finished? = nil) {
        let queued = state.withLock { state in
            let queued = state.waiting != nil
            state.waiting = entries
            if let finished { state.finished.append(finished) }
            return queued
        }
        if !queued { Self.queue.async { self.writeWaiting() } }
    }

    /// Waits for every write already started.
    static func waitForWrites() { queue.sync {} }

    /// Waits for this file's writes, and throws when the last one failed.
    func finish() throws {
        Self.waitForWrites()
        if let failure = state.withLock({ $0.failure }) { throw failure }
    }

    private func writeWaiting() {
        let (entries, finished) = state.withLock { state in
            defer { state.waiting = nil; state.finished = [] }
            return (state.waiting, state.finished)
        }
        guard let entries else { return }
        let failure: (any Error)?
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: url, options: .atomic)
            failure = nil
        } catch { failure = error }
        state.withLock { $0.failure = failure }
        guard !finished.isEmpty else { return }
        let saved = failure == nil
        DispatchQueue.main.async { finished.forEach { $0(saved) } }
    }
}

/// Atomic typed records keep the send id and its frozen payload together. An
/// interrupted attempt can only resend that payload, never newer edits under its id.
@MainActor @Observable final class ReviewDraftStore {
    struct Entry: Codable, Equatable, Sendable {
        let key: ReviewDraftKey
        var drafts: [ReviewNoteDraft] = []
        var pending: ReviewSubmission? = nil
        var disposition: ReviewSendDisposition? = nil
        var refusal: ReviewRefusal? = nil
        var message: String? = nil
        var receipt: ReviewRoundReceipt? = nil
        var mappedNoteIds: [String: String] = [:]
        // Optional so drafts written by earlier versions still decode.
        var threadEdits: ReviewThreadEdits? = nil
        var rememberedNotes: [String: ReviewNote]? = nil
        var itemIssue: ReviewDraftIssue? = nil
        /// The attachment a review's notes are on, at the version last shown.
        /// The key names only the review, and a question's page has to find its
        /// attachments' notes without opening them.
        var document: ReviewDraftKey.Subject? = nil
        /// Whether the computer answered the pending round with a result this
        /// app couldn't read or file. The round stays uncertain and is sent again under
        /// its send id, but its notes no longer hold back a question's answer.
        var arrived: Bool? = nil
        /// The computers the pending round was at before this one, each of
        /// which said that the review isn't there.
        var refusedBy: [String]? = nil

        var edits: ReviewThreadEdits { threadEdits ?? ReviewThreadEdits() }

        mutating func unlock() {
            pending = nil
            disposition = nil
            refusal = nil
            message = nil
            arrived = nil
            refusedBy = nil
        }
    }

    private let writer: ReviewDraftWriter
    @ObservationIgnored private var entries: [Entry] {
        didSet {
            let next = entries.compactMap(ReviewUnsentNotes.init)
            if next != unsent { unsent = next }
            for changed in Array(onChange.values) { changed() }
        }
    }
    /// Everything not accepted yet, entry by entry. It changes only when one of
    /// these counts or states does, so typing in a note doesn't redraw a page
    /// that shows them.
    private(set) var unsent: [ReviewUnsentNotes] = []
    /// Called after every change, the words of a note included, by who asked.
    @ObservationIgnored var onChange: [ObjectIdentifier: @MainActor () -> Void] = [:]

    static var defaultURL: URL { AppStores.current.places.reviewDrafts }

    init(url: URL = ReviewDraftStore.defaultURL) throws {
        writer = ReviewDraftWriter(url: url)
        ReviewDraftWriter.waitForWrites()
        entries = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url)) : []
        unsent = entries.compactMap(ReviewUnsentNotes.init)
    }

    func entry(for key: ReviewDraftKey) -> Entry {
        entries.first { $0.key == key } ?? Entry(key: key)
    }

    /// Every note, answer and mark that no computer has accepted, with whether
    /// its round may have arrived.
    var all: [Entry] { entries }

    func forgetAll() throws { try persist([]) }

    var pendingKeys: [ReviewDraftKey] { entries.filter { $0.pending != nil }.map(\.key) }

    /// Call for every note-sheet edit. Each one starts a save without waiting
    /// for the disk, so typing stays smooth. `finished` hears whether the edit
    /// was saved; one that wasn't stays in memory and goes with the next write.
    func save(_ draft: ReviewNoteDraft, for key: ReviewDraftKey, in document: ReviewDraftKey.Subject? = nil,
              finished: (@MainActor @Sendable (_ saved: Bool) -> Void)? = nil) throws {
        var entry = try editableEntry(for: key, item: .note(draft.clientNoteId), in: document)
        if let index = entry.drafts.firstIndex(where: { $0.clientNoteId == draft.clientNoteId }) {
            entry.drafts[index] = draft
        } else { entry.drafts.append(draft) }
        entries = replacing(entry)
        writer.start(entries, finished: finished)
    }

    /// Waits until every edit is on disk, trying once more when the last write
    /// failed. Call when a note or its page closes and before the app can be
    /// suspended.
    func finishWriting() throws {
        do { try writer.finish() } catch { try write(entries) }
    }

    func remove(clientNoteId: String, for key: ReviewDraftKey) throws {
        var entry = try editableEntry(for: key, item: .note(clientNoteId))
        entry.drafts.removeAll { $0.clientNoteId == clientNoteId }
        try replace(entry)
    }

    /// Moves notes that never reached the computer to `key`, where the reader
    /// now keeps them. Before a first Send, notes are kept under the file's
    /// checksum, so they'd be out of reach once the file changes or gets a
    /// review from somewhere else.
    ///
    /// Notes already under `key` stay, with the moved ones after them. A round
    /// that may still reach the computer keeps its notes, or they'd be sent
    /// twice; a refused round saved nothing, so its notes move.
    func takeOverUnsentNotes(on document: ReviewDocument, for key: ReviewDraftKey,
                             in shown: ReviewDraftKey.Subject? = nil) throws {
        let earlier = entries.filter {
            $0.key != key && $0.key.computer == key.computer && document.matches($0.key.subject)
        }
        let unsettled = earlier.contains { $0.pending != nil && $0.disposition != .refused }
        // `confirm` refuses to move a settled first round into a review that
        // already has notes waiting, so nothing is added to one until then.
        if case .review = key.subject, unsettled { return }
        let sources = earlier.filter { !$0.drafts.isEmpty && ($0.pending == nil || $0.disposition == .refused) }
        guard !sources.isEmpty else { return }

        var destination = entry(for: key)
        if case .review = key.subject, let shown { destination.document = shown }
        for var draft in sources.flatMap(\.drafts) {
            if let kept = destination.drafts.first(where: { $0.clientNoteId == draft.clientNoteId }) {
                if kept == draft { continue }
                // Two different notes under one id would overwrite each other.
                draft.clientNoteId = UUID().uuidString
            }
            destination.drafts.append(draft)
        }
        let emptied = sources.map { source in
            var source = source
            source.unlock()
            source.itemIssue = nil
            source.drafts = []
            return source
        }
        let changed = Set(emptied.map(\.key) + [key])
        try persist(entries.filter { !changed.contains($0.key) } + emptied + [destination])
    }

    /// Gives everything saved under `key`, with its pending round and send id, to
    /// `computer`, where the review's Fonso lives now. One write does it, so the
    /// round belongs to exactly one computer whenever the app closes. Returns
    /// the key it has there, or nil without changing anything while another
    /// round there may still arrive.
    ///
    /// Notes, replies and marks already saved for `computer` stay. A round
    /// refused there saved nothing, so its notes become drafts again.
    func move(_ key: ReviewDraftKey, to computer: String) throws -> ReviewDraftKey? {
        let destination = ReviewDraftKey(computer: computer, subject: key.subject)
        let source = entry(for: key)
        let there = entry(for: destination)
        if there.pending != nil, there.disposition != .refused { return nil }

        var moved = Entry(key: destination)
        moved.pending = source.pending
        moved.disposition = source.pending == nil ? nil : .waiting
        moved.refusedBy = (source.refusedBy ?? []) + [key.computer]
        // The computer answers with the ids in the pending round, so a
        // different note saved there under one of them gets a new id.
        moved.drafts = there.drafts.compactMap { note in
            guard let same = source.drafts.first(where: { $0.clientNoteId == note.clientNoteId }) else { return note }
            guard same != note else { return nil }
            var note = note
            note.clientNoteId = UUID().uuidString
            return note
        } + source.drafts
        var edits = there.edits
        edits.replies += source.edits.replies.filter { reply in !edits.replies.contains { $0.id == reply.id } }
        edits.states += source.edits.states.filter { mark in !edits.states.contains { $0.note == mark.note } }
        moved.threadEdits = edits.isEmpty ? nil : edits
        let remembered = (source.rememberedNotes ?? [:]).merging(there.rememberedNotes ?? [:]) { _, new in new }
        moved.rememberedNotes = remembered.isEmpty ? nil : remembered
        moved.itemIssue = there.itemIssue ?? source.itemIssue
        moved.document = there.document ?? source.document
        moved.receipt = there.receipt ?? source.receipt
        moved.mappedNoteIds = source.mappedNoteIds.merging(there.mappedNoteIds) { _, new in new }
        try persist(entries.filter { $0.key != key && $0.key != destination } + [moved])
        return destination
    }

    /// The Fonso of `review`, as the reply to a round on it named it. Falls back
    /// to a copy from another computer, since a review keeps its id when it moves.
    func agent(ofReview review: String, on computer: String) -> String? {
        let known = entries.filter { $0.receipt?.review.id == review }
        return (known.first { $0.key.computer == computer } ?? known.first)?.receipt?.review.agentId
    }

    func save(_ reply: ReviewReplyDraft, on note: ReviewNote, for key: ReviewDraftKey,
              in document: ReviewDraftKey.Subject? = nil) throws {
        var entry = try editableEntry(for: key, item: .reply(reply.id), in: document)
        var edits = entry.edits
        if let index = edits.replies.firstIndex(where: { $0.id == reply.id }) {
            edits.replies[index] = reply
        } else { edits.replies.append(reply) }
        entry.threadEdits = edits
        entry.rememberedNotes = (entry.rememberedNotes ?? [:]).merging([note.id: note]) { _, new in new }
        try replace(entry)
    }

    func remove(reply: ReviewReplyDraft, for key: ReviewDraftKey) throws {
        var entry = try editableEntry(for: key, item: .reply(reply.id))
        entry.threadEdits?.replies.removeAll { $0.id == reply.id }
        try pruneNote(reply.note, in: entry)
    }

    func mark(_ state: ReviewNoteState, on note: ReviewNote, for key: ReviewDraftKey,
              in document: ReviewDraftKey.Subject? = nil) throws {
        var entry = try editableEntry(for: key, item: .state(note.id), in: document)
        var edits = entry.edits
        let mark = ReviewRoundRequest.State(note: note.id, state: state)
        if let index = edits.states.firstIndex(where: { $0.note == note.id }) {
            edits.states[index] = mark
        } else { edits.states.append(mark) }
        entry.threadEdits = edits
        entry.rememberedNotes = (entry.rememberedNotes ?? [:]).merging([note.id: note]) { _, new in new }
        try replace(entry)
    }

    func undoMark(on note: String, for key: ReviewDraftKey) throws {
        var entry = try editableEntry(for: key, item: .state(note))
        entry.threadEdits?.states.removeAll { $0.note == note }
        try pruneNote(note, in: entry)
    }

    func remember(_ notes: [ReviewNote], for key: ReviewDraftKey) throws {
        var entry = entry(for: key)
        guard var remembered = entry.rememberedNotes, !remembered.isEmpty else { return }
        for note in notes where remembered[note.id] != nil { remembered[note.id] = note }
        guard remembered != entry.rememberedNotes else { return }
        entry.rememberedNotes = remembered
        try replace(entry)
    }

    private func editableEntry(for key: ReviewDraftKey, item: ReviewDraftIssue.Item,
                               in document: ReviewDraftKey.Subject? = nil) throws -> Entry {
        var entry = entry(for: key)
        // A refusal for one item applied nothing, so editing can unlock the frozen
        // send without clearing an error on a different draft.
        if entry.disposition == .refused, entry.itemIssue != nil { entry.unlock() }
        guard entry.pending == nil else { throw ReviewStoreError.pendingRound }
        if entry.itemIssue?.item == item { entry.itemIssue = nil }
        if case .review = key.subject, let document { entry.document = document }
        return entry
    }

    private func pruneNote(_ id: String, in entry: Entry) throws {
        var entry = entry
        let edits = entry.edits
        if !edits.replies.contains(where: { $0.note == id }) && !edits.states.contains(where: { $0.note == id }) {
            entry.rememberedNotes?.removeValue(forKey: id)
        }
        try replace(entry)
    }

    func prepare(_ key: ReviewDraftKey, target: ReviewSubmission.Target,
                 leavingEmptyNotes: Bool = false) throws -> ReviewSubmission {
        switch (key.subject, target) {
        case let (.review(expected), .round(review, _)) where expected == review: break
        case let (.file(path, sha256), .create(_, subject))
            where subject.kind == .file && subject.path == path && subject.sha256 == sha256: break
        case let (.diff(repository, base, head), .create(_, subject))
            where subject.kind == .diff && subject.repository == repository && subject.base == base && subject.head == head: break
        case let (.artifact(artifact, sha256, ask), .create(_, subject))
            where subject.kind == .artifact && subject.artifact == artifact && subject.sha256 == sha256
                && subject.ask == ask && !ask.isEmpty: break
        default: throw ReviewStoreError.differentTarget
        }
        var entry = entry(for: key)
        if let pending = entry.pending {
            guard pending.target == target else { throw ReviewStoreError.differentTarget }
            return pending
        }
        let notes = leavingEmptyNotes ? entry.drafts.filter { !$0.isEmpty } : entry.drafts
        guard !notes.isEmpty || !entry.edits.isEmpty else { throw ReviewStoreError.noDrafts }
        let submission = ReviewSubmission(target: target, notes: notes, sendId: UUID().uuidString,
                                          edits: entry.edits.isEmpty ? nil : entry.edits)
        entry.pending = submission
        entry.disposition = .waiting
        try replace(entry)
        return submission
    }

    func mark(_ disposition: ReviewSendDisposition, for key: ReviewDraftKey,
              refusal: ReviewRefusal? = nil, at index: ReviewRoundRefusalIndex? = nil, message: String? = nil,
              arrived: Bool = false) throws {
        var entry = entry(for: key)
        entry.disposition = disposition
        entry.refusal = refusal
        // A later try that gets no reply says nothing about an earlier one that
        // did; only a refusal does.
        if arrived { entry.arrived = true } else if disposition == .refused { entry.arrived = nil }
        if disposition == .refused {
            entry.itemIssue = index.flatMap { index in
                guard let pending = entry.pending, let refusal else { return nil }
                return ReviewDraftIssue(refusal: refusal, at: index, in: pending)
            }
        }
        entry.message = message
        try replace(entry)
    }

    /// A definitive refusal saved nothing. Only then can the reader edit the
    /// payload and mint a new id; an uncertain attempt must keep its old id.
    func releaseRefused(_ key: ReviewDraftKey) throws {
        var entry = entry(for: key)
        guard entry.disposition == .refused else { throw ReviewStoreError.pendingRound }
        entry.unlock()
        entry.itemIssue = nil
        try replace(entry)
    }

    @discardableResult
    func confirm(_ receipt: ReviewRoundReceipt, for key: ReviewDraftKey) throws -> ReviewDraftKey {
        let source = entry(for: key)
        let destination = ReviewDraftKey(computer: key.computer, subject: .review(receipt.review.id))
        guard let pending = source.pending else { return destination }
        for draft in pending.notes {
            guard let id = receipt.clientNoteIds[draft.clientNoteId],
                  receipt.review.notes.contains(where: { $0.id == id && $0.clientNoteId == draft.clientNoteId })
            else { throw ReviewStoreError.missingMapping }
        }
        var confirmed = entry(for: destination)
        // Empty notes there may stay: nothing can send them, so refusing for
        // them would leave this round unsettled for good.
        if destination != key && (confirmed.pending != nil || confirmed.drafts.contains { !$0.isEmpty } || !confirmed.edits.isEmpty) {
            throw ReviewStoreError.conflictingDrafts
        }
        confirmed.drafts = (destination == key ? [] : confirmed.drafts) + source.drafts.filter { draft in
            !pending.notes.contains { $0.clientNoteId == draft.clientNoteId }
        }
        confirmed.unlock()
        // Replies and marks written on another computer's copy of the review
        // can have joined this round when it moved, and weren't part of it.
        let sent = pending.edits ?? ReviewThreadEdits()
        var unsent = source.edits
        unsent.replies.removeAll { reply in sent.replies.contains { $0.id == reply.id } }
        unsent.states.removeAll { sent.states.contains($0) }
        let unsentOn = Set(unsent.replies.map(\.note) + unsent.states.map(\.note))
        confirmed.threadEdits = unsent.isEmpty ? nil : unsent
        confirmed.rememberedNotes = unsent.isEmpty ? nil : source.rememberedNotes?.filter { unsentOn.contains($0.key) }
        confirmed.itemIssue = nil
        confirmed.receipt = receipt
        confirmed.mappedNoteIds.merge(receipt.clientNoteIds) { _, new in new }
        var next = entries.filter { $0.key != key && $0.key != destination }
        next.append(confirmed)
        try persist(next)
        return destination
    }

    private func replacing(_ entry: Entry) -> [Entry] { entries.filter { $0.key != entry.key } + [entry] }

    private func replace(_ entry: Entry) throws { try persist(replacing(entry)) }

    /// Returns only once `next` is on disk: a send id must be saved before its
    /// round leaves the phone. After a failure the entries in memory stay as
    /// they were.
    private func persist(_ next: [Entry]) throws {
        try write(next)
        entries = next
    }

    private func write(_ entries: [Entry]) throws {
        writer.start(entries)
        try writer.finish()
    }
}

/// A cursor is saved only with the snapshot it describes. Saving just a cursor
/// would skip replies after a restart that discarded the in-memory review.
@MainActor final class ReviewReadStore {
    struct Record: Codable, Equatable, Sendable {
        let location: ReviewLocation
        let review: DocumentReview
        /// Opaque server token bound to this review; nil omits it on the next query.
        let cursor: String?
    }
    private let url: URL
    private var records: [Record]

    static var defaultURL: URL { AppStores.current.places.reviewReads }

    init(url: URL = ReviewReadStore.defaultURL) throws {
        self.url = url
        records = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode([Record].self, from: Data(contentsOf: url)) : []
    }

    func forgetAll() {
        records = []
        try? FileManager.default.removeItem(at: url)
    }

    func record(for location: ReviewLocation) -> Record? { records.first { $0.location == location } }

    func save(review: DocumentReview, cursor: String?, at location: ReviewLocation) throws {
        try persist(records.filter { $0.location != location } + [Record(location: location, review: review, cursor: cursor)])
    }

    /// Keeps the copy of a review under the computer it moved to as well, unless
    /// that one has a copy that is as new. The read position stays behind: only
    /// the computer that gave it can read it.
    func copy(_ old: ReviewLocation, to new: ReviewLocation) throws {
        guard let moved = record(for: old)?.review else { return }
        if let there = record(for: new)?.review, !there.updatedAtMs.isOlder(than: moved.updatedAtMs) { return }
        try save(review: moved, cursor: nil, at: new)
    }

    func remove(_ location: ReviewLocation) throws {
        guard record(for: location) != nil else { return }
        try persist(records.filter { $0.location != location })
    }

    /// The Fonso of `review`, as the kept copy names it. Falls back to a copy
    /// from another computer, since a review keeps its id when it moves.
    func agent(ofReview review: String, on computer: String) -> String? {
        let location = ReviewLocation(computer: computer, review: review)
        return (record(for: location) ?? records.first { $0.location.review == review })?.review.agentId
    }

    private func persist(_ next: [Record]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        records = next
    }
}
