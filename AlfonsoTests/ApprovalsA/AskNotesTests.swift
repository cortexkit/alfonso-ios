import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Unsent notes on a question's documents go to the computer before the
/// answer, from a page on which no document was opened. Every test starts from
/// notes an earlier start of the app left on disk.
@MainActor @Suite(.serialized)
struct AskNotesTests {
    private let phone = NotesPhone()
    private let comment = ReviewNoteDraft(clientNoteId: "c1", kind: .comment, text: "Say that the upper path has no steps.")
    private let question = ReviewNoteDraft(clientNoteId: "c2", kind: .question, text: "Is the rail on the right side?")

    /// The question, its computer and the ask engine after a new start.
    private func start(options: Bool = true, unavailable: Set<FedOperation> = [],
                       handoutBefore: [String] = []) throws -> (AskListViewModel, NotesComputer, AskRequest) {
        let record = try HarbourWalk.record(options: options, handoutBefore: handoutBefore)
        let computer = NotesComputer(ask: record, unavailable: unavailable)
        let ask = try HarbourWalk.decoded(record)
        return (try phone.engine(computer, ask: ask), computer, ask)
    }

    private func tap(_ engine: AskListViewModel, _ answer: String = "Request changes") async {
        _ = await engine.submitAnswer(answer, requestID: HarbourWalk.ask, expectedRevision: 1)
    }

    private func notes(_ engine: AskListViewModel) -> AskDocumentNotes { engine.documentNotes(for: HarbourWalk.ask) }

    // MARK: The order

    @Test func theAnswerLeavesOnlyAfterTheNotesOfEveryDocumentWereAccepted() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        try phone.write([question], on: HarbourWalk.leaflet)
        let (engine, computer, _) = try start()
        #expect(notes(engine).going == 2)

        await tap(engine)
        #expect(await computer.calls.isEmpty, "the first tap sent something")
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .askPersistAnswer) == ["review.create", "review.create", "ask.persist_answer"])
        #expect(await computer.itemsBeforeAnswer == [2])
        #expect(notes(engine) == AskDocumentNotes())
        #expect(engine.actionNotice?.text == "Answer sent.")
    }

    @Test func theAnswerStaysWhenOnlyTheFirstDocumentsNotesWereAccepted() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        try phone.write([question], on: HarbourWalk.leaflet)
        let (engine, computer, _) = try start()
        await computer.loseContact(over: HarbourWalk.leaflet)
        await tap(engine)
        await tap(engine)
        #expect(await computer.rounds == 1)
        #expect(await computer.methods(.askPersistAnswer).isEmpty, "the answer left before every note was accepted")
        #expect(notes(engine).phase == .unreachable)
        #expect(notes(engine).going == 1)
        #expect(engine.isArmed("Request changes", requestID: HarbourWalk.ask, expectedRevision: 1))
    }

    // MARK: The computer can't be reached

    @Test func nothingGoesToAComputerThatCannotBeReached() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (engine, computer, _) = try start()
        await computer.setOffline(true)
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .askPersistAnswer).isEmpty)
        #expect(notes(engine).phase == .unreachable)
        #expect(notes(engine).going == 2)
        #expect(engine.isArmed("Request changes", requestID: HarbourWalk.ask, expectedRevision: 1), "the answer is no longer chosen")
        #expect(!engine.isSubmitting)

        await computer.setOffline(false)
        await tap(engine)
        #expect(await computer.itemsBeforeAnswer == [2])
        #expect(await computer.rounds == 1)
    }

    /// The computer took the notes, but its reply was lost: the next try is
    /// the same round, also after the app was closed in between.
    @Test(arguments: [false, true])
    func aSecondTryMakesNoSecondRound(afterANewStart: Bool) async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (opened, computer, ask) = try start()
        var engine = opened
        await computer.fail(.reviewCreate, .losesReply)
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.askPersistAnswer).isEmpty)
        #expect(notes(engine).phase == .unreachable)

        await computer.fail(.reviewCreate, nil)
        if afterANewStart {
            engine = try phone.engine(computer, ask: ask)
            await tap(engine)
        }
        await tap(engine)
        #expect(await computer.rounds == 1)
        #expect(await computer.itemsBeforeAnswer == [2])
        let ids = await computer.calls.filter { $0.method == "review.create" }.compactMap { $0.params["sendId"] as? String }
        #expect(ids.count >= 2 && Set(ids).count == 1)
    }

    /// The computer took the notes and said so in a reply this app can't read
    /// or file. A refusal would have come as an error, so the answer goes. The
    /// round stays uncertain until a repeat of it gets a usable reply.
    @Test(arguments: [NotesComputer.Fault.garblesReply, .omitsNotes])
    func aReplyThisAppCannotUseLetsTheAnswerGo(_ fault: NotesComputer.Fault) async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        await computer.fail(.reviewCreate, fault)
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .askPersistAnswer) == ["review.create", "ask.persist_answer"])
        #expect(await computer.itemsBeforeAnswer == [2])
        #expect(notes(engine) == AskDocumentNotes())
        let key = HarbourWalk.key(HarbourWalk.handout)
        let entry = try #require(engine.reviews.drafts?.entry(for: key))
        #expect(entry.disposition == .uncertain && entry.drafts.count == 2, "the notes left before their round was settled")

        // A new start of the app still knows that they arrived.
        #expect(notes(try phone.engine(computer, ask: ask)) == AskDocumentNotes())

        // A later try without a reply doesn't make them count again.
        let outbox = try #require(engine.reviews.outbox)
        await computer.fail(.reviewCreate, .losesReply)
        await outbox.retryPending()
        #expect(notes(engine) == AskDocumentNotes())

        await computer.fail(.reviewCreate, nil)
        await outbox.retryPending()
        #expect(await computer.rounds == 1)
        #expect(engine.reviews.drafts?.entry(for: key).pending == nil)
        #expect(engine.reviews.drafts?.pendingKeys.isEmpty == true)
    }

    // MARK: The computer refuses

    @Test func aRefusalForGoodLetsTheAnswerGoWithoutTheNotes() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        await computer.fail(.reviewCreate, .refuses("file_unreadable"))
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.askPersistAnswer).isEmpty, "the person never read why the notes stay")
        #expect(notes(engine).refusals == ["The computer couldn't read the file."])
        #expect(notes(engine).going == 0)
        #expect(notes(engine).confirmation("Tap again to send this answer") == "Tap again to send this answer")

        // A new start of the app knows it without asking again.
        let later = try phone.engine(computer, ask: ask)
        #expect(notes(later) == notes(engine))

        await tap(engine)
        #expect(await computer.itemsBeforeAnswer == [0])
        #expect(await computer.methods(.reviewCreate).count == 1)
        let kept = try phone.start(computer).drafts?.entry(for: HarbourWalk.key(HarbourWalk.handout)).drafts
        #expect(kept == [comment, question], "the notes left their document")
    }

    /// A computer that doesn't offer reviews to this phone refuses before any
    /// round is made.
    @Test func aComputerThatTakesNoNotesHoldsTheAnswerBackOnlyOnce() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, _) = try start(unavailable: [.reviewCreate])
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .askPersistAnswer).isEmpty)
        #expect(notes(engine).refusals == ["The computer refused the notes."])
        await tap(engine)
        #expect(await computer.methods(.askPersistAnswer).count == 1)
    }

    // MARK: The notes went, the answer didn't

    enum AnswerFailure: CaseIterable { case refused, offline, replyLost }

    @Test(arguments: AnswerFailure.allCases)
    func thePageSaysWhenOnlyTheNotesWent(_ failure: AnswerFailure) async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, _) = try start()
        let fault: NotesComputer.Fault = switch failure {
        case .refused: .refuses("busy_elsewhere")
        case .offline: .offline
        case .replyLost: .losesReply
        }
        await computer.fail(.askPersistAnswer, fault)
        if failure != .refused { await computer.fail(.askGet, .offline) }
        await tap(engine)
        await tap(engine)
        #expect(await computer.rounds == 1)
        // An answer whose reply was lost may be recorded, so only today's
        // words about it stand on the page.
        #expect(notes(engine).phase == (failure == .replyLost ? .waiting : .answerMissing))
        #expect(notes(engine).sendTitle(multiple: false) == "Send answer")
        #expect(engine.status(for: HarbourWalk.ask).message != nil, "today's explanation is gone")

        await computer.fail(.askPersistAnswer, nil)
        await computer.fail(.askGet, nil)
        await tap(engine)
        await tap(engine)
        #expect(await computer.rounds == 1)
        #expect(notes(engine) == AskDocumentNotes())
    }

    // MARK: What counts

    /// A note emptied and swiped away stays in its document. It isn't counted,
    /// doesn't go, and doesn't hold the answer back.
    @Test func anEmptyNoteStaysAndHoldsNothingBack() async throws {
        defer { phone.remove() }
        let empty = ReviewNoteDraft(clientNoteId: "e1", kind: .comment, text: " ")
        try phone.write([comment, empty], on: HarbourWalk.handout)
        let (engine, computer, _) = try start()
        #expect(notes(engine).going == 1)
        #expect(notes(engine).rowText(for: .artifact(HarbourWalk.handout)) == "1 note not sent • 1 note can't be sent")
        await tap(engine)
        await tap(engine)
        #expect(await computer.itemsBeforeAnswer == [1])
        #expect(notes(engine).rowText(for: .artifact(HarbourWalk.handout)) == "1 note can't be sent")
        #expect(engine.reviews.unsentNotes(computer: HarbourWalk.computer, ask: HarbourWalk.ask).map(\.empty) == [1])
    }

    /// Answers and marks in a thread are kept under their review, which names
    /// no question. They're found after a new start all the same.
    @Test func answersAndMarksInADocumentNotOpenedOnThisVisitGoToo() async throws {
        defer { phone.remove() }
        let subject = ReviewSubject.artifact(HarbourWalk.handout, sha256: HarbourWalk.version(of: HarbourWalk.handout), ask: HarbourWalk.ask)
        let sent = try HarbourWalk.note("n1", on: "The rail is on the harbour side", "Is the rail on the right side?")
        let record = try HarbourWalk.record()
        let computer = NotesComputer(ask: record, reviews: [HarbourWalk.review([sent], subject: subject)])
        let reader = try reader(HarbourWalk.handout, computer: computer)
        await reader.open()
        #expect(reader.saveReply(to: sent, text: "Then say so in the text."))
        reader.setState(of: sent, to: .done)
        try reader.finishSaving()

        let engine = try phone.engine(computer, ask: HarbourWalk.decoded(record))
        #expect(notes(engine).going == 2)
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .reviewRound, .askPersistAnswer) == ["review.round", "ask.persist_answer"])
        #expect(await computer.itemsBeforeAnswer == [2])
    }

    /// Notes on the same document from another question stay with that one.
    @Test func anotherQuestionsNotesStay() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout, ask: "another-question")
        let (engine, computer, _) = try start()
        #expect(notes(engine) == AskDocumentNotes())
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewList, .reviewCreate).isEmpty)
    }

    /// The Fonso replaced the document twice after the person wrote on it. Its
    /// row says so, and those notes don't go with an answer about the new one.
    @Test func theRowOfAReplacedDocumentCountsTheNotesOnItsEarlierVersions() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: "artifact-handout-1")
        try phone.write([comment], on: "artifact-handout-2")
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start(handoutBefore: ["artifact-handout-1", "artifact-handout-2"])
        #expect(notes(engine).going == 1)
        #expect(notes(engine).rowText(for: .artifact(HarbourWalk.handout)) == "1 note not sent • 3 notes are on an earlier version")
        #expect(notes(engine).rowText(for: .artifact(HarbourWalk.leaflet)) == nil)
        let page = Page(engine, ask)
        // A document's row is built only once it's in sight.
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = page.controller
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        #expect(await WatchTestSupport.eventually { page.words.contains { $0.contains("3 notes are on an earlier version") } }, "\(page.words)")
        #expect(!page.words.contains { $0.contains("of a document") || $0 == "Your answer goes without these notes." }, "\(page.words)")
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .askPersistAnswer) == ["review.create", "ask.persist_answer"])
        #expect(await computer.itemsBeforeAnswer == [1])
    }

    /// The Fonso took the document out after the person wrote on it. It has no
    /// row, so the line under the answers says that those notes stay.
    @Test func notesOnADocumentThatIsGoneStay() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: "artifact-handout-before")
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        #expect(notes(engine).going == 1)
        let page = Page(engine, ask)
        #expect(page.words.contains("1 note goes with your answer"))
        #expect(page.words.contains("2 notes are on an earlier version of a document."))
        await tap(engine)
        await tap(engine)
        #expect(await computer.methods(.reviewCreate, .askPersistAnswer) == ["review.create", "ask.persist_answer"])
        #expect(await computer.itemsBeforeAnswer == [1])
    }

    // MARK: The page

    @Test func withoutUnsentNotesTheRequestsAndWordsAreTodays() async throws {
        defer { phone.remove() }
        let (engine, computer, ask) = try start()
        let page = Page(engine, ask)
        #expect(page.button("Send answer") != nil)
        try page.tap("Approve")
        #expect(await WatchTestSupport.eventually { page.words.contains("Tap again to send this answer") })
        #expect(!page.words.contains { $0.localizedCaseInsensitiveContains("note") }, "\(page.words)")
        try page.tap("Approve")
        #expect(await WatchTestSupport.eventually { !engine.isOpen(ask) && !engine.isSubmitting })
        let calls = await computer.calls
        #expect(calls.map(\.method) == ["ask.persist_answer", "ask.get", "ask.list_pending_for_user"])
        #expect(Set(calls[0].params.keys) == ["requestID", "expectedRevision", "answer"])
    }

    /// Only the option is sent. The first tap says that the person's own words stay behind, and they do stay.
    @Test func anOptionChosenBesideTypedWordsLeavesThemOnThePage() async throws {
        defer { phone.remove() }
        let (engine, computer, ask) = try start()
        let page = Page(engine, ask), words = "Only the long table, please"
        let plain = "Tap again to send this answer", leaving = "Tap again to answer without your text"
        try page.type(words)
        try page.tap("Approve")
        #expect(await WatchTestSupport.eventually { page.words.contains(leaving) })
        #expect(!page.words.contains(plain))
        // The words follow what stands in the field between the two taps.
        try page.type("  ")
        #expect(await WatchTestSupport.eventually { page.words.contains(plain) && !page.words.contains(leaving) })
        try page.type(words)
        #expect(await WatchTestSupport.eventually { page.words.contains(leaving) && !page.words.contains(plain) })

        try page.tap("Approve")
        #expect(await WatchTestSupport.eventually { !engine.isOpen(ask) && !engine.isSubmitting })
        #expect(await computer.calls.first?.params["answer"] as? String == "Approve")
        #expect(await WatchTestSupport.eventually { page.words.contains("Your draft") && page.words.contains(words) })
    }

    @Test func thePageSaysWhatGoesWithTheAnswer() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        let page = Page(engine, ask)
        #expect(page.words.contains("2 notes go with your answer"))
        #expect(page.button("Send answer with 2 notes") != nil)
        #expect(notes(engine).confirmation("", leavingText: true) == "Tap again to send it with 2 notes, without your text")
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page.words.contains("Tap again to send it with 2 notes") })
        #expect(page.button("Tap again to send it with 2 notes", contains: true) != nil, "VoiceOver hears other words")
        await computer.setOffline(true)
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually {
            page.words.contains("Your notes couldn't be sent yet, so your answer isn't sent either. Try again.") && !engine.isSubmitting
        })
        #expect(page.words.contains("Tap again to send it with 2 notes"))
    }

    /// After a failed try, and only then, the page offers to answer without
    /// the notes. The tap sends nothing.
    @Test func afterAFailedTryTheAnswerCanGoWithoutTheNotes() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        let page = Page(engine, ask)
        let link = "Answer without the notes"
        await computer.fail(.reviewCreate, .offline)
        #expect(page.button(link) == nil)
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page.words.contains("Tap again to send it with 2 notes") })
        #expect(page.button(link) == nil, "the link stands there before any try failed")
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page.button(link) != nil })
        let spoken = (page.button(link)?.superview?.accessibilityElements ?? []).compactMap { ($0 as? UIView)?.accessibilityLabel }
        #expect(spoken == [AskDocumentNotes.unreachableText, link])

        await computer.hold(.reviewCreate)
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page.words.contains("Sending your notes first") })
        #expect(page.button(link) == nil, "the link stands there while the notes are on their way")
        await computer.letGo(.reviewCreate)
        #expect(await WatchTestSupport.eventually { page.button(link) != nil })

        let calls = await computer.calls.count
        try page.tap(link)
        #expect(await WatchTestSupport.eventually { page.words.contains("Your answer goes without these notes.") })
        #expect(page.words.contains("Tap again to send this answer") && page.button("Send answer") != nil)
        #expect(page.button(link) == nil && !page.words.contains(AskDocumentNotes.unreachableText))
        #expect(notes(engine).rowText(for: .artifact(HarbourWalk.handout)) == "2 notes not sent")
        #expect(await computer.calls.count == calls, "the link sent something")

        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { !engine.isOpen(ask) && !engine.isSubmitting })
        #expect(await computer.itemsBeforeAnswer == [0])
        #expect(engine.reviews.drafts?.entry(for: HarbourWalk.key(HarbourWalk.handout)).drafts == [comment, question])
    }

    enum Change: CaseIterable { case added, reworded, removed }

    /// The choice to answer without the notes ends when any of them changes,
    /// also when as many wait as before.
    @Test(arguments: Change.allCases)
    func aChangedNoteEndsTheChoiceToLeaveNotesOut(_ change: Change) async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        try phone.write([comment.again("c4")], on: HarbourWalk.leaflet)
        let (engine, computer, _) = try start()
        // No round starts, so the document still takes notes.
        await computer.fail(.reviewList, .offline)
        engine.leaveNotesOut(of: HarbourWalk.ask)
        #expect(notes(engine).going == 3, "the notes were left out before a try failed")
        await tap(engine)
        await tap(engine)
        engine.leaveNotesOut(of: HarbourWalk.ask)
        #expect(notes(engine).going == 0 && notes(engine).leftOut)
        #expect(engine.isArmed("Request changes", requestID: HarbourWalk.ask, expectedRevision: 1), "the answer is no longer chosen")

        let store = try #require(engine.reviews.drafts)
        let key = HarbourWalk.key(HarbourWalk.handout)
        try store.save(comment, for: key)
        #expect(notes(engine).leftOut, "saving the same words again ended the choice")
        switch change {
        case .added: try store.save(question.again("c3"), for: key)
        case .reworded:
            var reworded = comment
            reworded.text = "Say that the upper path has three steps."
            try store.save(reworded, for: key)
            // Taking the change back doesn't bring the choice back.
            try store.save(comment, for: key)
        case .removed: try store.remove(clientNoteId: "c1", for: key)
        }
        let expected = switch change { case .added: 4; case .reworded: 3; case .removed: 2 }
        #expect(notes(engine).going == expected && !notes(engine).leftOut)
        #expect(notes(engine).phase == .waiting)
    }

    /// The page shows it before the next tap, and typing further redraws it no
    /// more.
    @Test func thePageCountsAChangedNoteAgain() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        await computer.fail(.reviewList, .offline)
        let page = Page(engine, ask)
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page.words.contains("Tap again to send it with 1 note") })
        try page.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page.button("Answer without the notes") != nil })
        try page.tap("Answer without the notes")
        #expect(await WatchTestSupport.eventually { page.button("Send answer") != nil })

        let store = try #require(engine.reviews.drafts)
        var typed = comment
        typed.text = "S"
        try store.save(typed, for: HarbourWalk.key(HarbourWalk.handout))
        #expect(await WatchTestSupport.eventually { page.button("Send answer with 1 note") != nil })
        #expect(page.words.contains("1 note goes with your answer") && !page.words.contains(AskDocumentNotes.withoutText))
        #expect(notes(engine).rowText(for: .artifact(HarbourWalk.handout)) == "1 note not sent")

        await WatchTestSupport.settle()
        let drawn = page.controller.viewsReconfigured
        for words in ["Sa", "Say", "Say it."] {
            typed.text = words
            try store.save(typed, for: HarbourWalk.key(HarbourWalk.handout))
            await WatchTestSupport.settle()
        }
        #expect(page.controller.viewsReconfigured == drawn, "typing in a note redrew the question's page")
    }

    /// Notes the computer takes none of are tried once more after a change.
    @Test func aChangedNoteIsOfferedAgainToAComputerThatTookNone() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, _) = try start(unavailable: [.reviewCreate])
        await tap(engine)
        await tap(engine)
        #expect(notes(engine).going == 0 && notes(engine).refusals.count == 1)
        var reworded = comment
        reworded.text = "Say that the upper path has three steps."
        try engine.reviews.drafts?.save(reworded, for: HarbourWalk.key(HarbourWalk.handout))
        #expect(notes(engine).going == 1 && notes(engine).refusals.isEmpty)
        await tap(engine)
        #expect(await computer.methods(.reviewList).count == 2)
        #expect(await computer.methods(.askPersistAnswer).isEmpty)
        #expect(notes(engine).going == 0 && notes(engine).refusals.count == 1)
    }

    // MARK: Leaving while it sends

    @MainActor private final class Times {
        var begun = 0
        var ended = 0
        var time: ChangeBackgroundTime {
            ChangeBackgroundTime { [self] in
                begun += 1
                return { self.ended += 1 }
            }
        }
    }

    /// iOS keeps the app from the first note until the answer is settled, with
    /// no gap between the two.
    @Test(arguments: [false, true])
    func theAppIsHeldFromTheFirstNoteUntilTheAnswerIsSettled(isForm: Bool) async throws {
        defer { phone.remove() }
        let (engine, computer, ask) = try isForm ? startForm() : start()
        try writeNow([comment], in: engine, ask: ask.requestID)
        let times = Times()
        engine.backgroundTime = times.time
        await computer.hold(.reviewCreate)
        await computer.hold(.askPersistAnswer)
        func answer() async {
            if isForm { _ = await engine.submitForm(ask) } else { await tap(engine) }
        }
        await answer()
        #expect(times.begun == 0, "the first tap held the app")
        let sending = Task { await answer() }
        #expect(await WatchTestSupport.eventually { await computer.methods(.reviewCreate).count == 1 && times.begun == 1 })
        await computer.letGo(.reviewCreate)
        #expect(await WatchTestSupport.eventually { await computer.methods(.askPersistAnswer).count == 1 })
        #expect(times.begun == 1 && times.ended == 0, "the app was let go before the answer was settled")
        await computer.letGo(.askPersistAnswer)
        await sending.value
        #expect(await WatchTestSupport.eventually { times.ended == 1 })
        #expect(times.begun == 1)
    }

    /// The page is closed while the notes are on their way, and they fail. The
    /// app is let go, and the question says why when it's opened again.
    @Test func notesThatFailAfterThePageClosedSayWhyWhenItOpensAgain() async throws {
        defer { phone.remove() }
        try phone.write([comment, question], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        let times = Times()
        engine.backgroundTime = times.time
        await computer.hold(.reviewCreate)
        await computer.fail(.reviewCreate, .offline)
        var page: Page? = Page(engine, ask)
        try page?.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page?.words.contains("Tap again to send it with 2 notes") == true })
        try page?.tap("Request changes")
        #expect(await WatchTestSupport.eventually { await computer.methods(.reviewCreate).count == 1 && times.begun == 1 })
        page?.controller.viewDidDisappear(false)
        page = nil
        #expect(times.ended == 0)
        await computer.letGo(.reviewCreate)
        #expect(await WatchTestSupport.eventually { times.ended == 1 && !engine.isSubmitting })
        #expect(times.begun == 1)
        #expect(await computer.methods(.askPersistAnswer).isEmpty)

        #expect(engine.isOpen(ask))
        let again = Page(engine, ask)
        #expect(again.words.contains(AskDocumentNotes.unreachableText))
        #expect(again.button("Answer without the notes") != nil)
    }

    /// The same when the page was closed and the notes arrive: the answer goes.
    @Test func theAnswerGoesAlthoughItsPageClosedMeanwhile() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start()
        await computer.hold(.reviewCreate)
        var page: Page? = Page(engine, ask)
        try page?.tap("Request changes")
        #expect(await WatchTestSupport.eventually { page?.words.contains("Tap again to send it with 1 note") == true })
        try page?.tap("Request changes")
        #expect(await WatchTestSupport.eventually { await computer.methods(.reviewCreate).count == 1 })
        page?.controller.viewDidDisappear(false)
        page = nil
        await computer.letGo(.reviewCreate)
        #expect(await WatchTestSupport.eventually { await computer.itemsBeforeAnswer == [1] })
    }

    @Test func wordsOfOnesOwnGoAfterTheNotes() async throws {
        defer { phone.remove() }
        try phone.write([comment], on: HarbourWalk.handout)
        let (engine, computer, ask) = try start(options: false)
        let page = Page(engine, ask)
        #expect(page.words.contains("1 note goes with your answer"))
        try page.type("Change the ramp first.")
        try page.tap("Send answer with 1 note")
        #expect(await WatchTestSupport.eventually { page.button("Tap again to send it with 1 note") != nil })
        await computer.hold(.reviewCreate)
        try page.tap("Tap again to send it with 1 note")
        #expect(await WatchTestSupport.eventually { page.words.contains("Sending your notes first") })
        #expect(page.button("Sending answer") != nil, "the answer isn't shown as being sent")
        #expect(await computer.methods(.askPersistAnswer).isEmpty)
        await computer.letGo(.reviewCreate)
        #expect(await WatchTestSupport.eventually { !engine.isOpen(ask) && !engine.isSubmitting })
        #expect(await computer.itemsBeforeAnswer == [1])
        #expect(await computer.calls.first { $0.method == "ask.persist_answer" }?.params["answer"] as? String == "Change the ramp first.")
    }

    @Test func anAnswerToAFormGoesAfterTheNotes() async throws {
        defer { phone.remove() }
        let (engine, computer, ask) = try startForm()
        try writeNow([comment, question], in: engine, ask: ask.requestID)
        let page = Page(engine, ask)
        #expect(page.words.contains("2 notes go with your answer"))
        try page.tap("Send answers with 2 notes")
        #expect(await WatchTestSupport.eventually { page.button("Tap again to send it with 2 notes") != nil })
        await computer.setOffline(true)
        try page.tap("Tap again to send it with 2 notes")
        #expect(await WatchTestSupport.eventually { page.words.contains(AskDocumentNotes.unreachableText) && !engine.isSubmitting })
        #expect(engine.isFormArmed(requestID: ask.requestID), "the answers are no longer ready to send")
        await computer.setOffline(false)
        try page.tap("Tap again to send it with 2 notes")
        #expect(await WatchTestSupport.eventually { await computer.itemsBeforeAnswer == [2] })
    }

    // MARK: Helpers

    /// The question as a form, with one document.
    private func startForm() throws -> (AskListViewModel, NotesComputer, AskRequest) {
        var raw = try #require(AskFormVectors.object("records.json")["kinds_get"] as? [String: Any])
        raw["attachments"] = [["artifactId": HarbourWalk.handout, "kind": "file", "title": "handout.md", "mime": "text/markdown"]]
        let record = try JSONSerialization.data(withJSONObject: raw)
        let ask = try HarbourWalk.decoded(record)
        let computer = NotesComputer(ask: record, answerReply: try JSONSerialization.data(
            withJSONObject: AskFormVectors.reply("persist_answer_success")))
        let engine = try phone.engine(computer, ask: ask)
        engine.syncFormDraft(with: ask)
        return (engine, computer, ask)
    }

    /// Notes written during this run of the app.
    private func writeNow(_ notes: [ReviewNoteDraft], in engine: AskListViewModel, ask: String) throws {
        for note in notes { try engine.reviews.drafts?.save(note, for: HarbourWalk.key(HarbourWalk.handout, ask: ask)) }
    }

    /// The reader of one of the question's documents, on an earlier visit.
    private func reader(_ artifact: String, computer: NotesComputer) throws -> ReviewReaderModel {
        ReviewReaderModel(document: .attachment(artifact: artifact, ask: HarbourWalk.ask), file: HarbourWalk.text,
                          sha256: HarbourWalk.version(of: artifact), computerID: HarbourWalk.computer, target: HarbourWalk.agent,
                          client: computer, services: try phone.start(computer))
    }

    @MainActor private struct Page {
        let controller: AskDetailView

        init(_ engine: AskListViewModel, _ ask: AskRequest) {
            controller = AskDetailView(model: engine, ask: ask, sceneState: .background)
            controller.loadViewIfNeeded()
            controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            controller.view.layoutIfNeeded()
        }

        private func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        var words: [String] { views(controller.view).compactMap { ($0 as? UILabel)?.text } }

        func button(_ label: String, contains: Bool = false) -> AskPageButton? {
            views(controller.view).compactMap { $0 as? AskPageButton }.first {
                contains ? $0.accessibilityLabel?.contains(label) == true : $0.accessibilityLabel == label
            }
        }

        func tap(_ label: String) throws {
            let control = try #require(button(label) ?? views(controller.view).compactMap { $0 as? AskPageButton }
                .first { $0.accessibilityLabel?.hasPrefix(label + ",") == true }, "\(label) isn't on the page")
            #expect(control.accessibilityActivate(), "\(label) takes no tap")
        }

        func type(_ text: String) throws {
            let editor = try #require(controller.mentionEditors["free-answer"]?.editor)
            editor.text = text
            editor.delegate?.textViewDidChange?(editor)
        }
    }
}

private extension ReviewNoteDraft {
    func again(_ id: String) -> ReviewNoteDraft {
        var copy = self
        copy.clientNoteId = id
        return copy
    }
}
