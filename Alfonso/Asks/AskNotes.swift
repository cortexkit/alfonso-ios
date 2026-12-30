import Foundation
import SubcChatAskSupport

/// The notes a person wrote on a question's documents that are still only on
/// this phone, as the question's page shows them.
struct AskDocumentNotes: Equatable {
    enum Phase: Equatable {
        case waiting
        /// The notes are on their way, and the answer waits for them.
        case sending
        /// The computer has the notes, and the answer is on its way.
        case answering
        /// The last try didn't reach the computer, so the answer didn't go.
        case unreachable
        /// The computer has the notes, but the answer didn't get there.
        case answerMissing
    }

    /// How many wait in each document, by its artifact id.
    var unsent: [String: Int] = [:]
    /// How many empty notes each document holds, which nothing sends.
    var empty: [String: Int] = [:]
    /// How many wait on the earlier versions of each document, by the id of
    /// the one that is attached now. They don't go with the answer.
    var earlier: [String: Int] = [:]
    /// How many go with the answer: all but those the computer refused.
    var going = 0
    /// Why the others don't go, each reason once.
    var refusals: [String] = []
    /// The person chose to answer without some of them after a failed try.
    var leftOut = false
    var phase = Phase.waiting
    /// What the Fonso did with the documents since they were last open here.
    var news = AskReviewNews.Lines.none

    static let sendingText = String(localized: .Asks.notesSending)
    static let unreachableText = String(localized: .Asks.notesSendFailed)
    static let answerMissingText = String(localized: .Asks.notesAnswerUnsent)
    static let withoutText = String(localized: .Asks.notesLeftOut)
    static let leaveOutTitle = String(localized: .Asks.notesLeaveOut)

    static func earlierVersionText(_ count: Int) -> String {
        String(localized: .Asks.notesOnEarlierDocument(count: count))
    }

    /// The words beside a document's size, or nil when nothing waits in it.
    func rowText(for ref: AskAttachmentRef?) -> String? {
        guard case let .artifact(id)? = ref else { return nil }
        var parts: [String] = []
        if let count = unsent[id], count > 0 { parts.append(String(localized: .Asks.notesNotSent(count: count))) }
        if let count = empty[id], count > 0 { parts.append(String(localized: .Asks.notesCannotSend(count: count))) }
        if let count = earlier[id], count > 0 { parts.append(String(localized: .Asks.notesOnEarlierVersion(count: count))) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var goingText: String { String(localized: .Asks.notesGoWithAnswer(count: going)) }

    /// The words of a button that sends the answer.
    func sendTitle(multiple: Bool) -> String {
        if multiple { return String(localized: going > 0 ? .Asks.notesSendAnswers(count: going) : .Asks.askSendForm) }
        return String(localized: going > 0 ? .Asks.notesSendAnswer(count: going) : .Asks.askSend)
    }

    /// The words that ask for the second tap. `leavingText` is for an option
    /// that is chosen while the person's own words stand in the answer field:
    /// they aren't sent with it, and stay on the page.
    func confirmation(_ words: String, leavingText: Bool = false) -> String {
        if going > 0 {
            return String(localized: leavingText ? .Asks.notesConfirmWithoutText(count: going) : .Asks.askArmedWithNotes(count: going))
        }
        return leavingText ? String(localized: .Asks.askArmedWithoutText) : words
    }
}

/// How sending one question's notes stands, kept while the app runs.
struct AskNotesSend {
    /// Why the computer takes no notes on a document at all, which no saved
    /// round records. It ends when anything that waits there changes.
    struct NotTaken {
        let sentence: String
        let waiting: ReviewWaitingWords
    }

    var notTaken: [String: NotTaken] = [:]
    /// What waited in the question's documents when the person chose to answer
    /// without it. The choice ends when any of it changes.
    var leftOut: [String: ReviewWaitingWords]?
    var unreachable = false
    /// The computer accepted the notes, and the answer they went ahead of isn't
    /// recorded yet.
    var notesWent = false
    /// The answer's last try certainly never left the phone.
    var answerStayedHere = false
    /// What the page showed when the send began. It stays until the answer is
    /// settled, so nothing moves under the control that was tapped.
    var shown: AskDocumentNotes?
}

extension AskListViewModel {
    private struct Document {
        let artifact: String
        let count: Int
        let empty: Int
        let going: Int
        let refusals: [String]
        var leftOut = false
        /// The attached document that has replaced this one.
        var replacedBy: String?
    }

    private func documentsWithNotes(for requestID: String) -> [Document] {
        guard let computer = attachmentClient(for: requestID).computerID else { return [] }
        let waiting = reviews.unsentNotes(computer: computer, ask: requestID)
        guard !waiting.isEmpty else { return [] }
        var order: [String] = []
        var entries: [String: [ReviewUnsentNotes]] = [:]
        for notes in waiting {
            guard case let .artifact(artifact, _, _)? = notes.document else { continue }
            if entries[artifact] == nil { order.append(artifact) }
            entries[artifact, default: []].append(notes)
        }
        let record = liveRecord(for: requestID) ?? asks.first { $0.requestID == requestID }
        let attached = record?.attachments.map { Set($0.compactMap(\.artifactID)) }
        var replacements: [String: String] = [:]
        for attachment in record?.attachments ?? [] {
            guard let current = attachment.artifactID else { continue }
            for earlier in attachment.earlierArtifactIDs { replacements[earlier] = current }
        }
        return order.map { artifact in
            let notes = entries[artifact] ?? []
            let count = notes.reduce(0) { $0 + $1.count }
            let empty = notes.reduce(0) { $0 + $1.empty }
            // The Fonso replaced the document with these notes, or took it out.
            // They speak of words that may be gone, so they stay. The row of a
            // replaced document says so. One that is gone has no row.
            if let attached, !attached.contains(artifact), let current = replacements[artifact] {
                return Document(artifact: artifact, count: count, empty: empty, going: 0, refusals: [], replacedBy: current)
            }
            if count > 0, let attached, !attached.contains(artifact) {
                return Document(artifact: artifact, count: count, empty: empty, going: 0,
                                refusals: [AskDocumentNotes.earlierVersionText(count)])
            }
            let refused = notes.filter(\.isRefused)
            let send = noteSends[requestID]
            if count > 0, let notTaken = send?.notTaken[artifact] {
                return Document(artifact: artifact, count: count, empty: empty, going: 0, refusals: [notTaken.sentence])
            }
            let going = count - refused.reduce(0) { $0 + $1.count }
            let leftOut = send?.leftOut != nil && going > 0
            return Document(artifact: artifact, count: count, empty: empty, going: leftOut ? 0 : going,
                            refusals: refused.map { $0.refusalSentence }, leftOut: leftOut)
        }
    }

    /// The unsent notes on this question's documents, counted over all of them.
    func documentNotes(for requestID: String) -> AskDocumentNotes {
        let send = noteSends[requestID]
        let record = liveRecord(for: requestID) ?? asks.first { $0.requestID == requestID }
        let news = record.map { reviews.news.lines(for: $0, on: attachmentClient(for: requestID).computerID) } ?? .none
        if var shown = send?.shown {
            shown.news = news
            return shown
        }
        var notes = AskDocumentNotes(news: news)
        for document in documentsWithNotes(for: requestID) {
            if let current = document.replacedBy {
                if document.count > 0 { notes.earlier[current, default: 0] += document.count }
                continue
            }
            notes.unsent[document.artifact] = document.count
            if document.empty > 0 { notes.empty[document.artifact] = document.empty }
            notes.going += document.going
            if document.leftOut { notes.leftOut = true }
            for sentence in document.refusals where !notes.refusals.contains(sentence) { notes.refusals.append(sentence) }
        }
        if notes.going > 0 {
            if send?.unreachable == true { notes.phase = .unreachable }
        } else if let send, send.notesWent, !isAwaitingOutcome(requestID),
                  status(for: requestID) != .unsettled || send.answerStayedHere {
            // An answer whose reply was lost may be recorded, so the page
            // doesn't call that one unsent.
            notes.phase = .answerMissing
        }
        return notes
    }

    /// Sends the notes on this question's documents and says whether its
    /// answer may follow: only once the computer has accepted all of them. The
    /// answer wakes the Fonso, which must find the notes there.
    ///
    /// A document whose notes the computer refuses holds the answer back once,
    /// so the person reads why before the next tap sends it without them.
    func sendNotesBeforeAnswer(to requestID: String) async -> Bool {
        let documents = documentsWithNotes(for: requestID).filter { $0.going > 0 }
        guard !documents.isEmpty else { return true }
        var shown = documentNotes(for: requestID)
        shown.phase = .sending
        var send = noteSends[requestID] ?? AskNotesSend()
        send.unreachable = false
        send.notesWent = false
        send.shown = shown
        noteSends[requestID] = send

        let client = attachmentClient(for: requestID)
        // The computer sends an attachment's notes to the Fonso that asked, so
        // the request names no Fonso and it may stay unknown here.
        let record = liveRecord(for: requestID) ?? asks.first { $0.requestID == requestID }
        let target = record.flatMap { ReviewTarget.asker(of: $0, in: .shared) } ?? ReviewTarget(agentID: "", agentName: "the Fonso")
        var refused = false
        var reached = true
        for document in documents {
            let waiting = waitingWords(for: requestID)[document.artifact]
            switch await reviews.sendUnsentNotes(on: document.artifact, ask: requestID, through: client, target: target) {
            case .accepted: break
            case .refused: refused = true
            case let .notTaken(sentence):
                refused = true
                // Notes changed since the try are a reason to try again.
                if let waiting, waitingWords(for: requestID)[document.artifact] == waiting {
                    noteSends[requestID]?.notTaken[document.artifact] = .init(sentence: sentence, waiting: waiting)
                }
            case .unreachable: reached = false
            }
            if !reached { break }
        }
        let accepted = !refused && reached
        shown.phase = .answering
        send = noteSends[requestID] ?? AskNotesSend()
        send.unreachable = !reached
        send.notesWent = accepted
        send.shown = accepted ? shown : nil
        noteSends[requestID] = send
        followNotesLeftBehind()
        return accepted
    }

    /// Lets the answer go without the notes a failed try couldn't send. It
    /// sends nothing: the notes stay in their documents, and a chosen answer
    /// stays chosen.
    func leaveNotesOut(of requestID: String) {
        guard !isSubmitting, documentNotes(for: requestID).phase == .unreachable, var send = noteSends[requestID] else { return }
        send.leftOut = waitingWords(for: requestID)
        send.unreachable = false
        noteSends[requestID] = send
        followNotesLeftBehind()
    }

    private func waitingWords(for requestID: String) -> [String: ReviewWaitingWords] {
        guard let computer = attachmentClient(for: requestID).computerID else { return [:] }
        return reviews.waitingWords(computer: computer, ask: requestID)
    }

    /// Hears of every change to a saved note while an answer is to go without
    /// some, and of none otherwise. A page reads only the outcome, so typing in
    /// a note redraws it at most once.
    private func followNotesLeftBehind() {
        let holds = noteSends.values.contains { $0.leftOut != nil || !$0.notTaken.isEmpty }
        guard holds else {
            reviews.drafts?.onChange[ObjectIdentifier(self)] = nil
            return
        }
        reviews.drafts?.onChange[ObjectIdentifier(self)] = { [weak self] in self?.notesChanged() }
    }

    private func notesChanged() {
        for (requestID, send) in noteSends where send.leftOut != nil || !send.notTaken.isEmpty {
            let waiting = waitingWords(for: requestID)
            if let leftOut = send.leftOut, leftOut != waiting { noteSends[requestID]?.leftOut = nil }
            for (artifact, notTaken) in send.notTaken where waiting[artifact] != notTaken.waiting {
                noteSends[requestID]?.notTaken[artifact] = nil
            }
        }
        followNotesLeftBehind()
    }

    /// The question is closed. What was true of its notes says nothing about a
    /// question asked again under the same id.
    func questionClosed(_ requestID: String) {
        guard noteSends[requestID] != nil else { return }
        noteSends[requestID]?.notesWent = false
        noteSends[requestID]?.leftOut = nil
        noteSends[requestID]?.notTaken = [:]
        followNotesLeftBehind()
    }

    /// The answer is settled, so the page counts what waits now.
    func answerFinished(_ requestID: String) {
        if noteSends[requestID]?.shown != nil { noteSends[requestID]?.shown = nil }
    }
}
