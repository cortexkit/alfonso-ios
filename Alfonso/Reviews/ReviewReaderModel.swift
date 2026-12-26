import Foundation
import Observation

/// One note as the reader draws it: a note already sent, with its replies
/// and state, or a draft not sent yet, placed in the file the reader shows.
struct ReviewMark: Identifiable, Equatable {
    enum Source: Equatable {
        case sent(ReviewNote)
        case draft(ReviewNoteDraft)
    }

    let source: Source
    /// Its number on the page: notes in the order they appear in the file,
    /// then those the reader can't place.
    let number: Int
    /// Where its quote is in the file shown, or nil when the quote is no
    /// longer in it exactly once (outdated) or the note has no quote.
    let byteRange: Range<Int>?

    var id: String {
        switch source {
        case let .sent(note): "note:\(note.id)"
        case let .draft(draft): "draft:\(draft.clientNoteId)"
        }
    }

    var kind: ReviewNoteKind {
        switch source {
        case let .sent(note): note.kind
        case let .draft(draft): draft.kind
        }
    }

    var text: String {
        switch source {
        case let .sent(note): note.text
        case let .draft(draft): draft.text ?? ""
        }
    }

    var anchor: ReviewAnchor? {
        switch source {
        case let .sent(note): note.anchor
        case let .draft(draft): draft.anchor
        }
    }

    var quote: String? { anchor?.file?.exact }

    var isDraft: Bool {
        if case .draft = source { return true }
        return false
    }

    /// Whether the note's quote was there when it was written but can't be
    /// found exactly once in the file shown now.
    var isOutdated: Bool { anchor?.file != nil && byteRange == nil }

    var isOpen: Bool {
        if case let .sent(note) = source { return note.state == .open }
        return true
    }
}

/// What a reader's notes are on: a file on the computer, or a question's
/// stored attachment opened from that question.
enum ReviewDocument: Equatable, Sendable {
    case file(path: String)
    /// The stored artifact `artifact`, opened from the question `ask`. The
    /// question decides which review the notes go into and which agent reads
    /// them, since one artifact can be attached to several questions.
    case attachment(artifact: String, ask: String)

    /// The draft key's subject for notes on the version with `sha256`, before
    /// they're in a review.
    func draftSubject(sha256: String) -> ReviewDraftKey.Subject {
        switch self {
        case let .file(path): .file(path: path, sha256: sha256)
        case let .attachment(artifact, ask): .artifact(artifact: artifact, sha256: sha256, ask: ask)
        }
    }

    /// Whether `subject` names this document, at any version of it.
    func matches(_ subject: ReviewDraftKey.Subject) -> Bool {
        switch (self, subject) {
        case let (.file(path), .file(other, _)): path == other
        case let (.attachment(artifact, ask), .artifact(other, _, otherAsk)): artifact == other && ask == otherAsk
        default: false
        }
    }

    /// The subject a first round opens a review on.
    func subject(sha256: String) -> ReviewSubject {
        switch self {
        case let .file(path): .file(path: path, sha256: sha256)
        case let .attachment(artifact, ask): .artifact(artifact, sha256: sha256, ask: ask)
        }
    }
}

/// Notes on one file opened from an agent's chat or board, or on an
/// attachment opened from a question, and the review they go into.
///
/// A file has at most one review per agent on the phone's side: the newest
/// one prefrontal lists for the file's path with that agent. An attachment has at
/// most one per question: the newest prefrontal lists for the artifact whose
/// subject names the question it was opened from. Notes the reader
/// writes are drafts, saved as they're typed, until Send hands them to the
/// round sender, which sends them once under one send id. Before the review
/// list has answered, no note can be written, so a draft never lands on a
/// new review while an earlier one exists.
@MainActor
@Observable
final class ReviewReaderModel {
    enum Phase: Equatable {
        /// Asking the computer for an earlier review of this file.
        case checking
        case ready
        /// The earlier-review check failed; notes wait until it succeeds.
        case failed(String)
        /// The notes saved on this phone couldn't be read, so none can be
        /// written either.
        case unavailable
        /// The computer refused notes on this document, as on an attachment
        /// that isn't text; holds the reader's sentence saying so.
        case declined(String)
    }

    enum Sending: Equatable {
        case idle
        case sending
        /// Nothing reached the computer yet. The phone keeps trying.
        case waiting
        /// The connection dropped mid-send; the phone sends the same round
        /// again by itself, which the computer recognises as a repeat.
        case uncertain
        /// The computer refused the round. The notes stay until edited.
        case refused(String)
    }

    let document: ReviewDocument
    let file: String
    let sha256: String
    /// The computer the notes go to, and its name. Both change only when the
    /// Fonso moved (`follow(_:to:)`).
    private(set) var computerID: String
    private(set) var computerName: String?
    let target: ReviewTarget
    let blocks: [MarkdownSourcedBlock]

    private(set) var phase: Phase = .checking
    private(set) var sending: Sending = .idle
    private(set) var drafts: [ReviewNoteDraft] = []
    private(set) var threadEdits = ReviewThreadEdits()
    private(set) var itemIssue: ReviewDraftIssue?
    private var rememberedNotes: [String: ReviewNote] = [:]
    private(set) var actionProblem: String?
    private(set) var screen: ReviewScreenModel?
    /// The review as the last round's reply carried it, shown until the
    /// screen's own read arrives.
    private var receiptReview: DocumentReview?

    /// Earlier versions' text, each read from the computer once while this
    /// reader is open.
    private(set) var versionTexts: ReviewVersionTexts

    @ObservationIgnored private var client: any ManagementClient
    @ObservationIgnored private var noteVoiceSessions: [String: [Bool: [VoiceMessageSession]]] = [:]
    @ObservationIgnored private let services: ReviewServices
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var active = true
    @ObservationIgnored private var resend: Task<Void, Never>?
    /// Why the check for an earlier review won't succeed on another try, in the
    /// reader's words; nil after a check that may.
    @ObservationIgnored private(set) var refusedCheck: String?

    /// The attachment these notes are on, which the saved notes keep, so its
    /// question's page can find them without opening it.
    @ObservationIgnored private var attachment: ReviewDraftKey.Subject? {
        if case .attachment = document { return document.draftSubject(sha256: sha256) }
        return nil
    }

    /// Whether these notes also go with the answer to the question they were
    /// opened from, which its page says of an attachment while the question is
    /// open.
    var goesWithAnswer = false

    /// The round this reader last knew to be on its way. The app's round sender
    /// can settle it first, and then it's no longer in the store.
    @ObservationIgnored private var awaited: ReviewSubmission?
    convenience init(path: String, file: String, sha256: String, computerID: String, target: ReviewTarget,
                     client: any ManagementClient, computerName: String? = nil, services: ReviewServices = .shared) {
        self.init(document: .file(path: path), file: file, sha256: sha256, computerID: computerID,
                  target: target, client: client, computerName: computerName, services: services)
    }

    init(document: ReviewDocument, file: String, sha256: String, computerID: String, target: ReviewTarget,
          client: any ManagementClient, computerName: String? = nil, services: ReviewServices = .shared,
          parsedBlocks: [MarkdownSourcedBlock]? = nil) {
        self.document = document
        self.file = file
        self.sha256 = sha256
        self.computerID = computerID
        self.computerName = computerName
        self.target = target
        self.client = client
        self.services = services
        versionTexts = ReviewVersionTexts(computer: computerID, client: client)
        blocks = parsedBlocks ?? MarkdownBlock.parseSourced(file, lineBreaks: .joined)
        if services.drafts == nil { phase = .unavailable }
        services.add(self)
    }

    var review: DocumentReview? { screen?.review ?? receiptReview }

    var voiceTransport: (any VoiceMediaTransport)? { client.voiceTransport }

    /// Done keeps the note as a draft. Keep its recording until the note
    /// is sent to the agent or discarded.
    func keepVoiceSession(_ session: VoiceMessageSession, noteID: String, replacement: Bool) {
        guard noteVoiceSessions[noteID]?[replacement]?.contains(where: { $0 === session }) != true else { return }
        noteVoiceSessions[noteID, default: [:]][replacement, default: []].append(session)
    }

    func clearVoiceSession(noteID: String, replacement: Bool) {
        noteVoiceSessions[noteID]?.removeValue(forKey: replacement)?.forEach { $0.textDiscarded() }
    }

    /// The versions the review saw, oldest first; nil until a review is known.
    var history: ReviewHistory? { review.map(ReviewHistory.init(review:)) }

    /// The review this file's notes go into, known as soon as the list names
    /// it, before the review itself has been read.
    var reviewID: String? { screen?.location.review ?? receiptReview?.id }

    var key: ReviewDraftKey {
        ReviewDraftKey(computer: computerID, subject: reviewID.map { .review($0) } ?? document.draftSubject(sha256: sha256))
    }

    var canWrite: Bool {
        guard phase == .ready else { return false }
        switch sending {
        case .idle, .refused: return true
        case .sending, .waiting, .uncertain: return false
        }
    }

    var canEditThreads: Bool {
        guard canWrite, reviewID != nil else { return false }
        return sending == .idle || itemIssue != nil
    }

    var hasDrafts: Bool { !drafts.isEmpty || !threadEdits.isEmpty }

    /// Every note on the page, numbered in the order the reader meets them.
    var marks: [ReviewMark] { Self.marks(file: file, notes: review?.notes ?? [], drafts: drafts) }

    var listMarks: [ReviewMark] {
        let marks = marks
        let live = Set((review?.notes ?? []).map(\.id))
        let missing = rememberedNotes.keys.filter { !live.contains($0) }.sorted()
        return marks + missing.enumerated().compactMap { offset, id in
            rememberedNotes[id].map { note in
                let range = note.anchor?.file?.locateByteRange(in: Data(file.utf8))
                return ReviewMark(source: .sent(note), number: marks.count + offset + 1, byteRange: range)
            }
        }
    }

    func threadNote(_ id: String) -> ReviewNote? { review?.notes.first { $0.id == id } ?? rememberedNotes[id] }

    func waitingMark(on note: String) -> ReviewNoteState? { threadEdits.states.first { $0.note == note }?.noteState }

    func issue(for item: ReviewDraftIssue.Item) -> String? {
        guard let itemIssue, itemIssue.item == item else { return nil }
        switch item {
        case .state: return "This mark can't be sent."
        case .reply where itemIssue.refusal == .noteNotFound: return "This note was removed, so the reply can't be sent."
        default: return Self.sentence(for: itemIssue.refusal, computerName: computerName)
        }
    }

    static let markedRefusalSentence = "Not sent. Fix or remove the marked item, then send again."

    /// Sent notes and drafts on `file`: those whose passage is found, in the
    /// order of their passages, then the rest in the order they were written.
    static func marks(file: String, notes: [ReviewNote], drafts: [ReviewNoteDraft]) -> [ReviewMark] {
        let bytes = Data(file.utf8)
        var placed: [(range: Range<Int>?, source: ReviewMark.Source, order: Int)] = []
        for (index, note) in notes.enumerated() {
            placed.append((note.anchor?.file?.locateByteRange(in: bytes), .sent(note), index))
        }
        for (index, draft) in drafts.enumerated() {
            placed.append((draft.anchor?.file?.locateByteRange(in: bytes), .draft(draft), notes.count + index))
        }
        let ordered = placed.sorted { lhs, rhs in
            switch (lhs.range, rhs.range) {
            case let (left?, right?): left.lowerBound == right.lowerBound ? lhs.order < rhs.order : left.lowerBound < right.lowerBound
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.order < rhs.order
            }
        }
        return ordered.enumerated().map { ReviewMark(source: $1.source, number: $0 + 1, byteRange: $1.range) }
    }

    /// Where `anchor`'s quote is in `file`: found exactly once by quote and
    /// context, or nil.
    static func locate(_ anchor: ReviewAnchor?, in file: String) -> Range<Int>? {
        guard let quote = anchor?.file, case let .found(range, _) = quote.locate(in: file) else { return nil }
        return range
    }

    // MARK: Opening

    /// Finds the document's newest review, then lets notes be written: this
    /// agent's for a file, the question's for an attachment. Safe to call
    /// again after a failed check.
    func open() async {
        switch phase {
        case .unavailable, .declined: return
        case .checking, .ready, .failed: break
        }
        phase = .checking
        refusedCheck = nil
        let asked = computerID
        do {
            let newest = try await existingReview()
            // The notes went to another computer meanwhile, so ask that one.
            guard computerID == asked else { return await open() }
            if let newest {
                attach(reviewID: newest)
            }
            phase = .ready
            // If this can't be saved, the notes stay where they were and the
            // next opening tries again.
            try? services.drafts?.takeOverUnsentNotes(on: document, for: key, in: attachment)
            reloadDrafts()
            resumePendingRound()
        } catch let refused as ReviewCallRefused where Self.declines(refused.refusal, on: document) {
            phase = .declined(Self.declinedSentence)
        } catch {
            phase = .failed(Self.sentence(for: error, computerName: computerName))
            refusedCheck = Self.lastingRefusal(error, computerName: computerName)
        }
    }

    /// The reader's words for an error another try would meet again: a refusal
    /// with a code, reviews this computer doesn't offer, or a reply this app
    /// can't read. Nil when the computer may answer next time.
    private static func lastingRefusal(_ error: any Error, computerName: String?) -> String? {
        if error is ReviewCallRefused || error is ReviewCheckError { return sentence(for: error, computerName: computerName) }
        guard error is DecodingError || ManagementCallError.isPermanentRefusal(error) else { return nil }
        return sentence(for: nil as ReviewRefusal?, computerName: computerName)
    }

    /// How many pages of an artifact's reviews are read looking for the
    /// question's own before the check gives up on finding one.
    static let artifactListPageLimit = 20

    /// The id of the review this document's notes go into, or nil when it
    /// has none yet.
    private func existingReview() async throws -> String? {
        switch document {
        case let .file(path):
            let reviews = try await client.reviewList(computer: computerID, path: path, agent: target.agentID)
            return reviews.first(where: { $0.agentId == target.agentID })?.id
        case let .attachment(artifact, ask):
            // Only the question this attachment was opened from is followed:
            // another question's review is another conversation, possibly
            // with another agent. The list asks prefrontal for that question's
            // reviews, and each row's own `subject.ask` is still checked, so a
            // row from another question is never taken even if one comes.
            var cursor: String?
            for _ in 0..<Self.artifactListPageLimit {
                let page = try await client.reviewListPage(
                    computer: computerID, artifact: artifact, ask: ask, cursor: cursor)
                if let own = page.reviews.first(where: {
                    $0.subject.kind == .artifact && $0.subject.artifact == artifact && $0.subject.ask == ask
                }) {
                    return own.id
                }
                guard let next = page.nextCursor else { return nil }
                cursor = next
            }
            throw ReviewCheckError.tooManyReviews
        }
    }

    /// What the reader says in place of notes on an attachment prefrontal takes
    /// none on.
    static let declinedSentence = "Only text documents take notes, so this attachment doesn't."

    /// Whether `refusal` means the document takes no notes at all, so none
    /// are offered rather than a retry. Only an attachment is refused that
    /// way: prefrontal takes notes on text documents only, and says so with
    /// `invalid_subject`.
    static func declines(_ refusal: ReviewRefusal, on document: ReviewDocument) -> Bool {
        guard case .attachment = document else { return false }
        return refusal == .invalidSubject
    }

    /// Follows the review while the reader is on screen and the app is in use.
    func setPresentation(visible: Bool, active: Bool) {
        self.visible = visible
        self.active = active
        screen?.setPresentation(visible: visible, active: active)
        if !(visible && active) {
            resend?.cancel()
            resend = nil
        } else {
            resumePendingRound()
        }
    }

    /// Goes on with the same notes on `computer`, after everything saved under
    /// `key` was given to it because the Fonso moved there. The review stays on
    /// screen as it was last read until the new computer answers.
    func follow(_ key: ReviewDraftKey, to computer: String) {
        guard self.key == key, let client = services.client(for: computer) else { return }
        let (shown, reviewID) = (review, reviewID)
        screen?.onRead = nil
        screen?.setPresentation(visible: false, active: false)
        computerID = computer
        computerName = services.name(of: computer)
        self.client = client
        versionTexts = ReviewVersionTexts(computer: computer, client: client)
        if let reviewID { attach(reviewID: reviewID) }
        if let shown {
            receiptReview = shown
            screen?.adopt(shown)
        }
        reloadDrafts()
    }

    private func attach(reviewID: String) {
        let location = ReviewLocation(computer: computerID, review: reviewID)
        guard screen?.location != location, let reads = services.reads else { return }
        let screen = ReviewScreenModel(location: location, client: client, store: reads, viewed: services.viewed)
        self.screen = screen
        screen.onRead = { [weak self] review in self?.rememberNotes(in: review) }
        if let review = screen.review { rememberNotes(in: review) }
        screen.setPresentation(visible: visible, active: active)
    }

    private func rememberNotes(in review: DocumentReview) {
        guard let store = services.drafts else { return }
        let key = ReviewDraftKey(computer: computerID, subject: .review(review.id))
        try? store.remember(review.notes, for: key)
        rememberedNotes = store.entry(for: key).rememberedNotes ?? [:]
    }

    private func reloadDrafts() {
        guard let store = services.drafts else { return }
        let entry = store.entry(for: key)
        drafts = entry.pending?.notes ?? entry.drafts
        threadEdits = entry.pending?.edits ?? entry.edits
        itemIssue = entry.itemIssue
        rememberedNotes = entry.rememberedNotes ?? [:]
        switch entry.disposition {
        case nil: sending = itemIssue == nil ? .idle : .refused(Self.markedRefusalSentence)
        case .waiting: sending = .waiting
        case .uncertain: sending = .uncertain
        case .refused:
            sending = .refused(itemIssue == nil ? Self.sentence(for: entry.refusal, computerName: computerName) : Self.markedRefusalSentence)
        }
        // A round refused because the attachment takes no notes keeps notes
        // off when the attachment opens again, rather than offering an edit
        // that would be refused the same way.
        if let refusal = entry.refusal, entry.disposition == .refused, itemIssue == nil, Self.declines(refusal, on: document) {
            phase = .declined(Self.declinedSentence)
        }
    }

    // MARK: Drafts

    /// Saves a note as it's typed. Throws when it can't be edited now, and
    /// tells `finished` whether it reached the disk, so the sheet never claims
    /// a draft is kept that isn't.
    func save(_ draft: ReviewNoteDraft, finished: (@MainActor @Sendable (_ saved: Bool) -> Void)? = nil) throws {
        guard canWrite, let store = services.drafts else { throw ReviewStoreError.pendingRound }
        try store.save(draft, for: key, in: attachment, finished: finished)
        reloadDrafts()
    }

    /// Waits until every edit typed so far is on disk.
    func finishSaving() throws { try services.drafts?.finishWriting() }

    func discard(_ draft: ReviewNoteDraft) throws {
        guard canWrite, let store = services.drafts else { throw ReviewStoreError.pendingRound }
        try store.remove(clientNoteId: draft.clientNoteId, for: key)
        noteVoiceSessions.removeValue(forKey: draft.clientNoteId)?.values.forEach { sessions in
            sessions.forEach { $0.textDiscarded() }
        }
        reloadDrafts()
    }

    /// Unlocks notes the computer refused, so they can be edited and sent
    /// again as a new round.
    func editRefused() {
        guard case .refused = sending, let store = services.drafts else { return }
        try? store.releaseRefused(key)
        reloadDrafts()
    }

    // MARK: Sending

    /// Sends every draft as one round: a new review with this agent, or a
    /// round on the review the file already has, made on the version shown.
    ///
    /// An empty note goes too, unless `leavingEmptyNotes` keeps it here, as
    /// when the notes go with an answer and nobody looks at them first.
    func send(leavingEmptyNotes: Bool = false) async {
        guard phase == .ready, let outbox = services.outbox, hasDrafts else { return }
        if case .sending = sending { return }
        sending = .sending
        let destination: ReviewSubmission.Target = services.drafts?.entry(for: key).pending?.target
            ?? reviewID.map { .round(review: $0, version: drafts.isEmpty ? nil : sha256) }
            ?? .create(agent: target.agentID, subject: document.subject(sha256: sha256))
        do {
            apply(try await outbox.send(key, target: destination, leavingEmptyNotes: leavingEmptyNotes))
        } catch {
            reloadDrafts()
            actionProblem = "The notes couldn't be prepared to send."
        }
    }

    /// Tries a round left waiting or uncertain again every five seconds while
    /// the reader is open, under the same send id. The app's round sender does
    /// the same all the time; both share one attempt at a time, and whichever
    /// gets the answer, the reader shows it.
    private func resumePendingRound() {
        guard let store = services.drafts else { return }
        if let pending = store.entry(for: key).pending { awaited = pending }
        guard resend == nil, visible, active, phase == .ready,
              let outbox = services.outbox, let pending = awaited
        else { return }
        resend = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let outcome: ReviewRoundOutbox.Outcome?
                if let receipt = outbox.receipt(for: pending.sendId) {
                    outcome = .sent(receipt)
                } else {
                    // Without its round in the store, `send` would start a new
                    // one from whatever notes are there. A refused round is
                    // held until it's edited.
                    let entry = store.entry(for: key)
                    guard entry.pending?.sendId == pending.sendId else { break }
                    if entry.disposition == .refused, let refusal = entry.refusal {
                        outcome = .refused(refusal)
                    } else { outcome = try? await outbox.send(key, target: pending.target) }
                }
                guard !Task.isCancelled else { return }
                if let outcome { apply(outcome) }
                if case .sent = outcome { break }
                if case .refused = outcome { break }
                try? await Task.sleep(for: .seconds(5))
            }
            self?.resend = nil
        }
    }

    private func apply(_ outcome: ReviewRoundOutbox.Outcome) {
        switch outcome {
        case let .sent(receipt):
            awaited = nil
            for id in receipt.clientNoteIds.keys {
                noteVoiceSessions.removeValue(forKey: id)?.values.forEach { sessions in
                    sessions.forEach { $0.textSent() }
                }
            }
            receiptReview = receipt.review
            keep(receipt.review)
            attach(reviewID: receipt.review.id)
            screen?.adopt(receipt.review)
            reloadDrafts()
            sending = .idle
            Task { await screen?.refresh() }
        case .waiting:
            sending = .waiting
            resumePendingRound()
        case .uncertain:
            sending = .uncertain
            resumePendingRound()
        case .refused:
            awaited = nil
            reloadDrafts()
        }
    }

    /// Saves the review a round's reply carried with the reads this phone
    /// keeps, so the next time the file opens its sent notes show before any
    /// read. The saved read position stays as it was, so the next read still
    /// fetches everything after it, this round included. A copy older than
    /// the one already kept is not saved.
    private func keep(_ review: DocumentReview) {
        guard let reads = services.reads else { return }
        let location = ReviewLocation(computer: computerID, review: review.id)
        let kept = reads.record(for: location)
        if let shown = kept?.review, review.updatedAtMs.isOlder(than: shown.updatedAtMs) { return }
        try? reads.save(review: review, cursor: kept?.cursor, at: location)
    }

    // MARK: Threads

    func saveReply(to note: ReviewNote, text: String, editing draft: ReviewReplyDraft? = nil) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return false }
        let reply = ReviewReplyDraft(id: draft?.id ?? UUID().uuidString, note: note.id, text: words)
        return editThread { try $0.save(reply, on: note, for: key, in: attachment) }
    }

    func deleteReply(_ draft: ReviewReplyDraft) {
        editThread { try $0.remove(reply: draft, for: key) }
    }

    func setState(of note: ReviewNote, to state: ReviewNoteState) {
        guard state == .open || state == .done else { return }
        editThread { try $0.mark(state, on: note, for: key, in: attachment) }
    }

    func undoState(on note: String) {
        editThread { try $0.undoMark(on: note, for: key) }
    }

    @discardableResult
    private func editThread(_ update: (ReviewDraftStore) throws -> Void) -> Bool {
        guard canEditThreads, let store = services.drafts else { return false }
        do {
            try update(store)
            actionProblem = nil
            reloadDrafts()
            return true
        } catch {
            actionProblem = "This note isn't saved yet. Keep the sheet open and try again."
            return false
        }
    }

    // MARK: Words

    static func sentence(for error: any Error, computerName: String? = nil) -> String {
        if let refused = error as? ReviewCallRefused { return sentence(for: refused.refusal, computerName: computerName) }
        if error is UndispatchedCallError { return "\(computerName ?? "The computer") isn't answering." }
        if error as? ReviewCheckError == .tooManyReviews { return "This attachment has too many reviews to look through." }
        return "The connection dropped. Try again."
    }

    static func sentence(for refusal: ReviewRefusal?, computerName: String? = nil) -> String {
        switch refusal {
        case .reviewNotFound?: "\(computerName ?? "The computer") doesn't have this review anymore."
        case .noteNotFound?: "\(computerName ?? "The computer") doesn't have this note anymore."
        case .notParty?: "This Fonso isn't part of the review."
        case .operatorRouteRequired?: "Only a paired phone can send notes."
        case .fileUnreadable?: "\(computerName ?? "The computer") couldn't read the file."
        case .ambiguousAttachmentAsk?: "\(computerName ?? "The computer") couldn't tell which question these notes are about, so it saved nothing."
        case .attachmentDigestMismatch?: "The attachment changed since it was opened. Close it and open it again."
        case let .tooLarge(field, _)?:
            field.map { "The \(Self.fieldName($0)) is too long to send." } ?? "The notes are too long to send."
        default: "\(computerName ?? "The computer") refused the notes."
        }
    }

    private static func fieldName(_ field: String) -> String {
        switch field {
        case "text": "note"
        case "replacement": "suggested text"
        case "exact", "anchor": "quoted passage"
        default: "note"
        }
    }
}

/// Why the check for a document's earlier review stopped without an answer.
enum ReviewCheckError: Error, Equatable {
    /// The artifact's reviews ran past `ReviewReaderModel.artifactListPageLimit`
    /// pages without the question's own.
    case tooManyReviews
}
