import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// How the app carries out what the shared rules for sending decide. What they decide is tested where they are written.
@MainActor
struct OutboxDriverTests {
    private typealias Rules = SendingRules
    private let enqueue = "session.enqueue_user_message"

    @Test func aMessageIsOnTheDiskBeforeItLeaves() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .held(then: #"{"ok":true}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Is the release ready?")
        #expect(await rig.driver.send(letter, from: .init(about: Data("spoken".utf8))) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        let sent = try #require(rig.studio.asked.first)
        #expect(sent.service == "occipital" && sent["text"] as? String == "Is the release ready?" && sent["clientMessageId"] as? String == letter.id)
        guard case let .value(kept) = await rig.store.messages() else { Issue.record("nothing is kept"); return }
        #expect(kept.map(\.id) == [letter.id] && kept.first?.about == Data("spoken".utf8))
        #expect(rig.driver.about(letter.id) == Data("spoken".utf8))
        rig.studio.letGo()
        #expect(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } })
    }

    @Test func aMessageWhoseAnswerNeverCameGoesAgainUnderItsIDAfterAnEndOfTheApp() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .held(then: "{}"), .body(#"{"ok":true,"duplicate":true}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Once")
        _ = await rig.driver.send(letter, from: .init())
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        await rig.endAndOpenAgain()
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 2 })
        #expect(rig.studio.asked(enqueue).map { $0["clientMessageId"] as? String } == [letter.id, letter.id])
        #expect(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } })
    }

    @Test func aMessageWaitsForItsComputerAndAsksForTheConnection() async throws {
        let rig = SendingRig()
        let letter = SendingRig.letter("When you're back")
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        #expect(await rig.eventually { rig.studio.reaches > 0 })
        #expect(rig.studio.asked.isEmpty && rig.laptop.reaches == 0)
        rig.studio.comes()
        #expect(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
    }

    /// Alerts can start the app before the phone has been unlocked once. An empty outbox would then forget what waits.
    @Test func nothingStartsBeforeTheStorageCanBeRead() async throws {
        let rig = SendingRig(protectedDataAvailable: false)
        rig.studio.comes()
        let letter = SendingRig.letter("Too early")
        #expect(await rig.driver.send(letter, from: .init()) == .notStored)
        #expect(rig.driver.messages().isEmpty && rig.studio.asked.isEmpty)
        rig.store.protectedDataChanged(available: true)
        await rig.driver.start()
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        #expect(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
    }

    @Test func aPhotoGoesInPiecesBeforeItsMessage() async throws {
        let rig = SendingRig()
        rig.studio.answers("upload.begin", .body(#"{"upload_id":"up1","chunk_bytes":100,"destination":"prompt"}"#))
        rig.studio.answers("upload.chunk", .body(#"{"committed":100}"#), .body(#"{"committed":200}"#), .body(#"{"committed":300}"#))
        rig.studio.answers("upload.finish", .body(#"{"attachment_id":"up1","size":300}"#))
        rig.studio.comes()
        let bytes = Data((0..<300).map { UInt8($0 % 251) }), (file, new) = SendingRig.photo(bytes)
        let letter = SendingRig.letter("The sea", files: [file])
        var progress = 0
        let hearing = rig.driver.observe { progress += $0.progress.count }
        #expect(await rig.driver.send(letter, from: .init(files: [new])) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        rig.driver.stopObserving(hearing)
        #expect(rig.studio.asked.map(\.operation).first == "upload.begin" && rig.studio.asked.map(\.operation).last == enqueue)
        #expect(rig.studio.asked("upload.chunk").compactMap(\.piece).reduce(Data(), +) == bytes)
        #expect(progress > 0)
    }

    /// The words of a message that waits at its computer come back only after the computer has let go of it, and the person has asked once.
    @Test func editBringsAWaitingMessageBackWithOneTap() async throws {
        let rig = SendingRig()
        rig.studio.comes()
        let letter = SendingRig.letter("Not yet")
        _ = await rig.driver.send(letter, from: .init())
        let chat = Rules.Address(computer: "studio", harness: "opencode2", session: "ses_1")
        try #require(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } })
        rig.driver.tell(.chatOpened(chat: chat))
        rig.driver.tell(.chatList(chat: chat, end: nil, givesBack: true, entries: [letter.id: .init(state: "waiting", content: [:])]))
        rig.studio.answers("session.chat_take_back", .body(#"{"gone":["\#(letter.id)"]}"#))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.offers.edit == true })
        #expect(await rig.driver.edit(letter.id) == .done(id: letter.id))
        #expect(rig.drafts.text(for: .init(computer: "studio", place: .chat, id: "ses_1")) == "Not yet")
        #expect(rig.driver.message(letter.id) == nil)
    }
    /// The list is often faster than the answer to the request.
    @Test func aMessageThatItsListShowsBeforeTheReceiptCanBeTakenBackToo() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .held(then: #"{"ok":true}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Quick list"), chat = Rules.Address(computer: "studio", harness: "opencode2", session: "ses_1")
        _ = await rig.driver.send(letter, from: .init())
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        rig.driver.tell(.chatOpened(chat: chat))
        rig.driver.tell(.chatList(chat: chat, end: nil, givesBack: true, entries: [letter.id: .init(state: "waiting", content: [:])]))
        rig.studio.letGo()
        #expect(await rig.eventually { rig.driver.message(letter.id)?.offers.edit == true })
        #expect(rig.studio.asked(enqueue).count == 1)
    }

    /// A picture takes longer than six seconds over a slow connection, and there's nothing for the person to do about it.
    @Test func aMessageHasNoMarkWhileItsPictureIsOnTheWay() async throws {
        let rig = SendingRig(), photo = SendingRig.photo(), letter = SendingRig.letter("The sea", files: [photo.file])
        rig.studio.holdsBack()
        rig.studio.comes()
        try #require(await rig.driver.send(letter, from: .init(files: [photo.new])) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.isHoldingBack && rig.clock.isWaitedFor })
        rig.clock.turn(by: 6_000)
        try #require(await rig.eventually {
            if case .waiting(what: .files, _, _)? = rig.driver.message(letter.id)?.state { true } else { false }
        })
        #expect(rig.driver.message(letter.id)?.trouble() == nil)
        rig.studio.letGo()
    }

    /// The words are in the field or in the message, on the disk, too: never in both and never in neither.
    @Test func wordsAndFilesGoFromTheFieldToTheMessageAndBack() async throws {
        let rig = SendingRig(), place = WrittenStore.Place(computer: "studio", place: .chat, id: "ses_1"), photo = SendingRig.photo()
        let letter = SendingRig.letter("Before noon", files: [photo.file])
        rig.drafts.holdSending("Before noon", id: letter.id, for: place)
        rig.drafts.setText("Written since", for: place)
        #expect(await rig.driver.send(letter, from: .init(files: [photo.new])) == .done(id: letter.id))
        guard case let .value(left?) = rig.store.draft(place) else { Issue.record("no draft"); return }
        #expect(left.words == "Written since")

        // Nothing is offered before a page says that it waits, and the words can only come back once it's known which chat they are for.
        rig.clock.turn(by: 6_000)
        try #require(await rig.eventually { rig.driver.message(letter.id)?.isWaiting(for: "studio") == true })
        #expect(await rig.driver.edit(letter.id) == .done(id: letter.id))
        #expect(rig.driver.messages().isEmpty)
        #expect(rig.drafts.text(for: place) == "Before noon\n\nWritten since" && rig.drafts.attachments(for: place).count == 1)
        guard case let .value(back?) = rig.store.draft(place) else { Issue.record("no draft"); return }
        #expect(back.words == "Before noon\n\nWritten since" && back.attachments.count == 1)
    }

    /// Whoever has the field open puts the words in, because the person may be writing in it.
    @Test func anOpenFieldGetsTheWordsItself() async throws {
        let rig = SendingRig(), place = WrittenStore.Place(computer: "studio", place: .chat, id: "ses_1"), field = NSObject()
        var came: [String] = []
        rig.drafts.open(place, on: field) { came.append($0.text) }
        let letter = SendingRig.letter("Not yet")
        _ = await rig.driver.send(letter, from: .init())
        rig.clock.turn(by: 6_000)
        try #require(await rig.eventually { rig.driver.message(letter.id)?.isWaiting(for: "studio") == true })
        #expect(await rig.driver.edit(letter.id) == .done(id: letter.id))
        #expect(came == ["Not yet"] && rig.drafts.text(for: place).isEmpty)
    }

    @Test func theSameWordsToSeveralAreTakenTogether() async throws {
        let rig = SendingRig()
        rig.fonsos["ben"] = .at(chat: .init(computer: "laptop", harness: "opencode2", session: "ses_2"))
        rig.studio.comes()
        rig.laptop.comes()
        let letters = [SendingRig.letter("Lunch?"), SendingRig.letter("Lunch?", to: "ben")]
        let answers = await rig.driver.send(letters, from: Dictionary(uniqueKeysWithValues: letters.map { ($0.id, .init()) }))
        #expect(answers == Dictionary(uniqueKeysWithValues: letters.map { ($0.id, .done(id: $0.id)) }))
        #expect(await rig.eventually { rig.studio.asked(enqueue).count == 1 && rig.laptop.asked(enqueue).count == 1 })
    }

    @Test func aSleepingFonsoIsWokenOnceWhenItsComputerDoesNotDoIt() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .notRun("fed_target_unavailable"), .body(#"{"ok":true}"#))
        rig.studio.comes(.init(serial: 1))
        _ = await rig.driver.send(SendingRig.letter("Good morning"), from: .init())
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 && rig.clock.isWaitedFor(within: 5_000) })
        rig.clock.turn(by: 5_000)
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 2 })
        #expect(rig.woken == ["mila"])
    }

    /// A computer says that the Fonso isn't there any more. The list is read again, and what surely hasn't arrived goes to the new place.
    @Test func aMessageFollowsItsFonsoAfterItsPlaceWasRead() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .refused("session_held_elsewhere"))
        rig.studio.comes()
        rig.laptop.comes()
        var asked = 0
        rig.driver.hands.placeIsOld = { [weak rig] _ in
            asked += 1
            rig?.fonsos["mila"] = .at(chat: .init(computer: "laptop", harness: "opencode2", session: "ses_9"))
        }
        let letter = SendingRig.letter("Where are you?")
        _ = await rig.driver.send(letter, from: .init())
        try #require(await rig.eventually { rig.laptop.asked(enqueue).count == 1 })
        #expect(asked == 1 && rig.studio.asked(enqueue).count == 1)
        #expect(rig.laptop.asked(enqueue).first?["session"] as? String == "ses_9")
    }

    /// iOS stops the app while a request is under way. Then its answer and the end of the wait for it come together, and the answer counts.
    @Test func afterAPauseTheTimerWaitsForWhatHasCome() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .held(then: #"{"ok":true}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Before the tunnel")
        _ = await rig.driver.send(letter, from: .init())
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 && rig.clock.isWaitedFor })
        let isTaken = { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } }
        rig.clock.turn(by: 600_000)
        try #require(await rig.eventually { rig.clock.isWaitedFor })
        #expect(!isTaken())
        rig.studio.letGo()
        #expect(await rig.eventually { isTaken() })
        rig.clock.turn(by: 1_000)
        await WatchTestSupport.settle()
        #expect(isTaken() && rig.studio.asked(enqueue).count == 1)
    }

    @Test func leavingTheAccountEndsItAndNothingLeavesAnyMore() async throws {
        let rig = SendingRig()
        let letter = SendingRig.letter("Stay here")
        _ = await rig.driver.send(letter, from: .init())
        await rig.driver.stop()
        try await rig.store.erase()
        rig.studio.comes()
        await rig.driver.start()
        await WatchTestSupport.settle()
        #expect(rig.driver.messages().isEmpty && rig.studio.asked.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.folder.path))
    }

    private static let place = WrittenStore.Place(computer: "studio", place: .chat, id: "ses_1")

    /// What the next launch finds in the field.
    private func fieldAfterALaunch(_ rig: SendingRig, _ place: WrittenStore.Place = place) -> String? {
        guard case let .value(draft) = WrittenStore(directory: rig.folder).draft(place) else { return nil }
        return draft?.words ?? ""
    }

    /// The Fonso gets a new chat right after the tap on Send, and the draft goes there with everything that is on its way.
    @Test func aMessageWhoseDraftMovesDuringTheSendDoesNotComeBack() async throws {
        let rig = SendingRig(), new = WrittenStore.Place(computer: "studio", place: .chat, id: "ses_2"), letter = SendingRig.letter("Only once")
        rig.drafts.holdSending("Only once", id: letter.id, for: Self.place)
        rig.drafts.setText("Next", for: Self.place)
        rig.drafts.setText("", for: Self.place)
        #expect(rig.drafts.move(from: Self.place, to: new))
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        await rig.drafts.settledForTesting()
        #expect(fieldAfterALaunch(rig) == "" && fieldAfterALaunch(rig, new) == "")
        #expect(rig.drafts.text(for: new).isEmpty)
    }

    /// Everything that the person types while the message is being stored is stored after it, and without its words.
    @Test func wordsTypedWhileAMessageIsStoredDoNotBringItBack() async throws {
        for typedAfter in 0..<4 {
            let rig = SendingRig(), letter = SendingRig.letter("Sent")
            rig.drafts.holdSending("Sent", id: letter.id, for: Self.place)
            let sending = Task { await rig.driver.send(letter, from: .init()) }
            for _ in 0..<typedAfter { await Task.yield() }
            rig.drafts.setDraft("Typed since", attachments: [], for: Self.place)
            await rig.drafts.settledForTesting()
            #expect(await sending.value == .done(id: letter.id))
            await rig.drafts.settledForTesting()
            #expect(fieldAfterALaunch(rig) == "Typed since")
        }
    }

    /// Two messages leave one field at once, and one that has stopped comes back into it.
    @Test func eachDraftIsStoredOnceWithEverythingThatHappensToIt() throws {
        let rig = SendingRig()
        rig.drafts.holdSending("One", id: "one", for: Self.place)
        rig.drafts.holdSending("Two", id: "two", for: Self.place)
        rig.drafts.setText("Three", for: Self.place)
        #expect(rig.drafts.place(ofSending: "two") == Self.place && rig.drafts.place(ofSending: "three") == nil)
        let left = rig.drafts.draft(for: Self.place, without: ["one", "two"], with: [.init(text: "Back"), .init(text: "Before")])
        #expect(left.text == "Before\n\nBack\n\nThree")
    }

    @Test func twoMessagesThatComeBackAtOnceAreBothInTheField() async throws {
        let rig = SendingRig()
        let letters = ["First", "Second"].map { SendingRig.letter($0) }
        for letter in letters { #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id)) }
        rig.clock.turn(by: 6_000)
        try #require(await rig.eventually { letters.allSatisfy { rig.driver.message($0.id)?.offers.edit == true } })
        async let first = rig.driver.edit(letters[0].id)
        async let second = rig.driver.edit(letters[1].id)
        #expect(await [first, second] == letters.map { .done(id: $0.id) })
        let field = try #require(fieldAfterALaunch(rig))
        #expect(field.contains("First") && field.contains("Second"))
        #expect(rig.driver.messages().isEmpty)
    }

    /// On a full disk, for example, the photo can't get the name that the field needs. The message is the only one that has it.
    @Test func aPhotoThatCanNotBeTakenOutNowKeepsItsMessageWhole() async throws {
        let rig = SendingRig(), photo = SendingRig.photo(), letter = SendingRig.letter("The sea", files: [photo.file])
        #expect(await rig.driver.send(letter, from: .init(files: [photo.new])) == .done(id: letter.id))
        rig.clock.turn(by: 6_000)
        try #require(await rig.eventually { rig.driver.message(letter.id)?.offers.edit == true })
        let folder = DraftFileSweep.folder(in: rig.folder)
        try? FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        #expect(await rig.driver.edit(letter.id) == .notStored)
        #expect(rig.driver.message(letter.id)?.files.count == 1 && rig.drafts.text(for: Self.place).isEmpty)

        try FileManager.default.removeItem(at: folder)
        #expect(await rig.driver.edit(letter.id) == .done(id: letter.id))
        #expect(rig.drafts.attachments(for: Self.place).count == 1 && !rig.drafts.hasLostAttachments(for: Self.place))
    }

    @Test func aPhotoThatIsGoneDoesNotHoldTheWordsBackAndIsSaid() async throws {
        let rig = SendingRig(), photo = SendingRig.photo(), letter = SendingRig.letter("The sea", files: [photo.file])
        #expect(await rig.driver.send(letter, from: .init(files: [photo.new])) == .done(id: letter.id))
        rig.clock.turn(by: 6_000)
        try #require(await rig.eventually { rig.driver.message(letter.id)?.offers.edit == true })
        for file in try WrittenStore.contents(of: rig.store.fileDirectory) { try FileManager.default.removeItem(at: file) }
        #expect(await rig.driver.edit(letter.id) == .done(id: letter.id))
        #expect(rig.drafts.text(for: Self.place) == "The sea" && rig.drafts.hasLostAttachments(for: Self.place))
    }

    /// Nothing waits for the Fonso when it moves. The next words still go only to the computer where it lives now.
    @Test func theNextMessageFollowsAFonsoThatMovedWhileNothingWaited() async throws {
        let rig = SendingRig()
        rig.studio.comes()
        rig.laptop.comes()
        _ = await rig.driver.send(SendingRig.letter("Before"), from: .init())
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        rig.fonsos["mila"] = .at(chat: .init(computer: "laptop", harness: "opencode2", session: "ses_1"))
        rig.driver.mayHaveMoved()
        await Task.yield()
        _ = await rig.driver.send(SendingRig.letter("After"), from: .init())
        try #require(await rig.eventually { rig.laptop.asked(enqueue).count == 1 })
        #expect(rig.studio.asked(enqueue).count == 1)
    }

    /// The Fonso moves while its place is being looked up, and the old answer comes back.
    @Test func anOldAnswerAboutAPlaceIsNotUsed() async throws {
        let rig = SendingRig(), gate = LockedValue<CheckedContinuation<Void, Never>?>(nil), asked = LockedValue(0)
        rig.studio.comes()
        rig.laptop.comes()
        rig.driver.hands.place = { _ in
            let number = asked.withLock { $0 += 1; return $0 }
            if number == 1 { await withCheckedContinuation { waiting in gate.withLock { $0 = waiting } } }
            return .at(chat: .init(computer: number == 1 ? "studio" : "laptop", harness: "opencode2", session: "ses_1"))
        }
        _ = await rig.driver.send(SendingRig.letter("Where are you?"), from: .init())
        try #require(await rig.eventually { gate.withLock { $0 != nil } })
        rig.driver.mayHaveMoved()
        gate.withLock { $0 }?.resume()
        try #require(await rig.eventually { rig.laptop.asked(enqueue).count == 1 })
        #expect(rig.studio.asked(enqueue).isEmpty)
    }

    /// iOS stops the app right before a repeat leaves, and goes on with it days later. The computer has forgotten the id by then.
    @Test func aRepeatThatWasHeldUpDoesNotLeaveAnyMore() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .lost)
        rig.studio.comes()
        let letter = SendingRig.letter("Once")
        _ = await rig.driver.send(letter, from: .init())
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 && rig.clock.isWaitedFor(within: 5_000) })
        rig.studio.holdsBack()
        rig.clock.turn(by: 5_000)
        try #require(await rig.eventually { rig.studio.isHoldingBack })
        rig.studio.goes()
        rig.clock.turn(by: 3 * 24 * 3_600_000)
        rig.studio.letGo()
        #expect(await rig.eventually {
            // After a long stop, the app first takes a second for replies that arrived meanwhile. Only then does a message count as too late.
            rig.clock.turn(by: 1_000)
            return if case .stopped(why: .mayHaveArrived, _, _)? = rig.driver.message(letter.id)?.state { true } else { false }
        }, "\(String(describing: rig.driver.message(letter.id)?.state))")
        #expect(rig.studio.asked(enqueue).count == 1)
    }
}
