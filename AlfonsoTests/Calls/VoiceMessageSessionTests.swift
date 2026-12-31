import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The hold on the creature button, as plain state: start, cancel by dragging
/// away, drop a short tap quietly.
struct VoiceHoldMachineTests {
    let button = CGRect(x: 0, y: 0, width: 44, height: 44)

    @Test func holdingRecordsAndReleasingOnTheButtonKeepsIt() {
        var machine = VoiceHoldMachine()
        #expect(machine.began(at: 10) == .start)
        #expect(machine.isRecording)
        #expect(machine.began(at: 10.1) == .none, "a second start while recording")
        #expect(machine.moved(to: CGPoint(x: 30, y: 30), buttonBounds: button) == .none)
        #expect(machine.ended(at: 13.5, point: CGPoint(x: 22, y: 22), buttonBounds: button) == .finish(duration: 3.5))
        #expect(!machine.isRecording)
    }

    @Test func draggingAwayArmsTheCancelAndReleasingThereCancels() {
        var machine = VoiceHoldMachine()
        _ = machine.began(at: 0)
        // Within the slop the thumb may drift without arming anything.
        #expect(machine.moved(to: CGPoint(x: 44 + 40, y: 20), buttonBounds: button) == .none)
        #expect(machine.moved(to: CGPoint(x: 200, y: -80), buttonBounds: button) == .cancelArmed(true))
        #expect(machine.isCancelArmed)
        #expect(machine.ended(at: 5, point: CGPoint(x: 200, y: -80), buttonBounds: button) == .cancel)
    }

    @Test func comingBackDisarmsTheCancel() {
        var machine = VoiceHoldMachine()
        _ = machine.began(at: 0)
        _ = machine.moved(to: CGPoint(x: 0, y: -200), buttonBounds: button)
        #expect(machine.moved(to: CGPoint(x: 20, y: 20), buttonBounds: button) == .cancelArmed(false))
        #expect(machine.ended(at: 2, point: CGPoint(x: 20, y: 20), buttonBounds: button) == .finish(duration: 2))
    }

    @Test func aRecordingUnderHalfASecondIsDroppedQuietly() {
        var machine = VoiceHoldMachine()
        _ = machine.began(at: 1)
        #expect(machine.ended(at: 1.49, point: CGPoint(x: 10, y: 10), buttonBounds: button) == .dropShort)
        _ = machine.began(at: 2)
        #expect(machine.ended(at: 2.5, point: CGPoint(x: 10, y: 10), buttonBounds: button) == .finish(duration: 0.5))
    }

    @Test func anInterruptionKeepsWhatWasSaidAndNothingHappensWhenIdle() {
        var machine = VoiceHoldMachine()
        #expect(machine.ended(at: 1, point: .zero, buttonBounds: button) == .none)
        #expect(machine.interrupted(at: 1) == .none)
        _ = machine.began(at: 0)
        #expect(machine.interrupted(at: 180) == .keep(duration: 180))
        _ = machine.began(at: 200)
        #expect(machine.interrupted(at: 200.2) == .dropShort)
        _ = machine.began(at: 300)
        _ = machine.moved(to: CGPoint(x: 500, y: 20), buttonBounds: button)
        #expect(machine.interrupted(at: 310) == .keep(duration: 10), "the finger was away, but nothing was chosen")
    }
}

/// Which parts of the field came from a recording, through every edit.
struct VoiceDraftSpansTests {
    @Test func textGoesInAtTheCaretWithASpaceBetween() {
        let end = VoiceDraftSpans.insertion(of: " open the project ", into: "Please", at: 6)
        #expect(end.draft == "Please open the project")
        #expect((end.draft as NSString).substring(with: end.range) == "open the project")
        let middle = VoiceDraftSpans.insertion(of: "now", into: "Do it.", at: 2)
        #expect(middle.draft == "Do now it.")
        let empty = VoiceDraftSpans.insertion(of: "Hello", into: "", at: 0)
        #expect(empty.draft == "Hello" && empty.range == NSRange(location: 0, length: 5))
    }

    @Test func editsMoveTrimAndRemoveTheSpokenText() {
        var spans = VoiceDraftSpans()
        // "Hi spoken words"
        spans.inserted(at: 3, length: 12)
        #expect(spans.holdsSpokenWords(in: "Hi spoken words"))
        // Typing before moves it.
        spans.edited(range: NSRange(location: 0, length: 0), replacementLength: 2)
        #expect(spans.spans == [NSRange(location: 5, length: 12)])
        // Typing right after it is typed text, not spoken.
        spans.edited(range: NSRange(location: 17, length: 0), replacementLength: 4)
        #expect(spans.spans == [NSRange(location: 5, length: 12)])
        // Cutting its end trims it.
        spans.edited(range: NSRange(location: 12, length: 9), replacementLength: 0)
        #expect(spans.spans == [NSRange(location: 5, length: 7)])
        // Deleting all of it leaves no spoken text: the message is a typed one.
        spans.edited(range: NSRange(location: 3, length: 9), replacementLength: 0)
        #expect(spans.isEmpty)
        #expect(!spans.holdsSpokenWords(in: "Oh, Hi"))
    }

    @Test func editingInsideTheSpokenTextKeepsItSpoken() {
        var spans = VoiceDraftSpans()
        spans.inserted(at: 0, length: 10)
        spans.edited(range: NSRange(location: 4, length: 2), replacementLength: 5)
        #expect(spans.spans == [NSRange(location: 0, length: 13)])
        // Only spaces left of it counts as nothing spoken.
        var blank = VoiceDraftSpans()
        blank.inserted(at: 0, length: 3)
        #expect(!blank.holdsSpokenWords(in: "   rest"))
    }
}

@MainActor
struct VoiceMessageSessionTests {
    let button = CGRect(x: 0, y: 0, width: 44, height: 44)

    @MainActor final class Harness {
        var now: TimeInterval = 100
        var haptics: [VoiceMessageSession.Haptic] = []
        var strips: [VoiceStripState] = []
        var texts: [String] = []
        var result: Result<String, VoiceTranscriptionFailure> = .success("Hello there")
        let store: VoiceRecordingStore
        let recorder = FakeVoiceRecorder()
        var prepared = 0
        var session: VoiceMessageSession!

        init(microphone: VoicePermissions.State = .granted) {
            store = VoiceRecordingStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("voice-session-\(UUID().uuidString)"))
            // Weak, because a transcription or the level timer may outlive
            // the test that started it.
            session = VoiceMessageSession(
                store: store, recorder: recorder,
                transcribe: { [weak self] _ in
                    guard let self else { throw CancellationError() }
                    return try self.result.get()
                },
                prepare: { [weak self] in self?.prepared += 1 },
                now: { [weak self] in self?.now ?? 0 },
                microphone: { microphone }, requestMicrophone: { false },
                haptic: { [weak self] in self?.haptics.append($0) })
            session.onStrip = { [weak self] in self?.strips.append($0) }
            session.onText = { [weak self] in self?.texts.append($0) }
        }

        func settle() async {
            for _ in 0..<200 where session.phase == .transcribing { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// Once for each recording and when it begins, not when it's turned into text. A hold that records nothing says nothing.
    @Test func theComputerHearsThatARecordingBegins() async {
        let harness = Harness()
        harness.session.startBlocked = { true }
        harness.session.handle(.began)
        harness.session.startBlocked = { false }
        harness.session.handle(.began)
        #expect(await WatchTestSupport.eventually { harness.prepared == 1 })
        #expect(harness.session.phase == .recording)
        harness.now += 2
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        await harness.settle()
        #expect(harness.texts == ["Hello there"] && harness.prepared == 1)
        harness.session.handle(.began)
        #expect(await WatchTestSupport.eventually { harness.prepared == 2 })
        harness.session.close()
    }

    /// One microphone: while something else holds it, such as a call, a hold
    /// records nothing.
    @Test func aHoldRecordsNothingWhileTheMicrophoneIsTaken() {
        let harness = Harness()
        harness.session.startBlocked = { true }
        harness.session.handle(.began)
        #expect(harness.session.phase == .idle)
        #expect(harness.recorder.current == nil)
    }

    /// A phone call takes the touch away after two minutes of speech.
    @Test(arguments: [true, false])
    func anInterruptedRecordingWaitsForThePerson(_ isUsed: Bool) async {
        let harness = Harness()
        harness.session.handle(.began)
        harness.now += 120
        harness.session.handle(.interrupted)
        #expect(harness.session.phase == .stopped && harness.strips.last == .stopped)
        #expect(!harness.session.usesMicrophone && harness.recorder.current == nil)
        #expect(harness.store.heldFileNames().count == 1 && harness.texts.isEmpty)
        // A new hold would take its place.
        harness.session.handle(.began)
        #expect(harness.session.phase == .stopped && harness.store.heldFileNames().count == 1)

        if isUsed {
            harness.session.retry()
            await harness.settle()
            #expect(harness.texts == ["Hello there"] && harness.session.phase == .idle)
        } else {
            harness.session.discardFailed()
            #expect(harness.texts.isEmpty && harness.session.phase == .idle && harness.store.heldFileNames().isEmpty)
        }
    }

    @Test func leavingThePageKeepsARunningRecordingToo() {
        let harness = Harness()
        harness.session.handle(.began)
        harness.now += 5
        harness.session.close()
        #expect(harness.session.phase == .stopped && harness.store.heldFileNames().count == 1)
    }

    @Test func theStripOffersToUseWhatWasSaid() {
        let strip = VoiceComposerStrip(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        strip.apply(.stopped)
        #expect(strip.shownText == "The recording stopped." && strip.buttonTitles == ["Discard", "Use it"])
        var (used, discarded) = (0, 0)
        strip.onTryAgain = { used += 1 }
        strip.onDiscard = { discarded += 1 }
        for button in AskDiagramTestsHelpers.descendants(UIButton.self, in: strip) where !button.isHidden { button.sendActions(for: .touchUpInside) }
        #expect(used == 1 && discarded == 1)
    }

    @Test func aHoldRecordsAndItsTextGoesToTheField() async {
        let harness = Harness()
        harness.session.handle(.began)
        #expect(harness.session.phase == .recording)
        #expect(harness.haptics == [.start])
        #expect(harness.store.heldFileNames().count == 1)
        harness.now += 2
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        #expect(harness.haptics == [.start, .stop])
        #expect(harness.strips.contains(.transcribing))
        await harness.settle()
        #expect(harness.session.phase == .idle)
        #expect(harness.texts == ["Hello there"])
        #expect(harness.session.heldRecordings.count == 1, "the audio is kept until the text is sent")
        #expect(harness.store.heldFileNames().count == 1)
        harness.session.textSent()
        #expect(harness.store.heldFileNames().isEmpty, "the audio outlived the send")
    }

    @Test func discardingTheTextDeletesTheAudio() async {
        let harness = Harness()
        harness.session.handle(.began)
        harness.now += 1
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        await harness.settle()
        #expect(harness.store.heldFileNames().count == 1)
        harness.session.textDiscarded()
        #expect(harness.store.heldFileNames().isEmpty)
    }

    @Test func releasingAwayCancelsAndAShortTapIsDroppedWithoutAWord() {
        let harness = Harness()
        harness.session.handle(.began)
        harness.now += 3
        harness.session.handle(.moved(CGPoint(x: 0, y: -200), button))
        #expect(harness.strips.last == .recording(elapsed: 3, cancelArmed: true))
        harness.session.handle(.ended(CGPoint(x: 0, y: -200), button))
        #expect(harness.session.phase == .idle && harness.strips.last == .hidden)
        #expect(harness.store.heldFileNames().isEmpty)

        harness.haptics = []
        harness.session.handle(.began)
        harness.now += 0.3
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        #expect(harness.session.phase == .idle)
        #expect(harness.haptics == [.start], "a dropped tap has no stop haptic")
        #expect(harness.store.heldFileNames().isEmpty)
        #expect(!harness.strips.contains(.transcribing))
    }

    @Test func aFailureOffersTryAgainWithTheSameAudioAndDiscardDeletesIt() async {
        let harness = Harness()
        harness.result = .failure(VoiceTranscriptionFailure(code: "vendor_unavailable"))
        harness.session.handle(.began)
        harness.now += 2
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        await harness.settle()
        #expect(harness.strips.last == .failed(sentence: "Couldn't turn the recording into text."))
        let kept = harness.session.pendingRecording
        #expect(kept?.exists == true)

        harness.result = .success("Second time")
        harness.session.retry()
        await harness.settle()
        #expect(harness.texts == ["Second time"])
        #expect(harness.session.heldRecordings == [kept!])

        harness.result = .failure(VoiceTranscriptionFailure(code: "transport"))
        harness.session.handle(.began)
        harness.now += 2
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        await harness.settle()
        let failed = harness.session.pendingRecording
        harness.session.discardFailed()
        #expect(failed?.exists == false)
        #expect(harness.session.phase == .idle)
    }

    @Test func aRefusedMicrophoneShowsASentencePointingToSettings() {
        let harness = Harness(microphone: .denied)
        harness.session.handle(.began)
        #expect(harness.session.phase == .notice(VoicePermissions.microphoneSentence))
        #expect(harness.strips.last == .notice(sentence: "Microphone access is off for Alfonso. You can turn it on in Settings."))
        #expect(harness.store.heldFileNames().isEmpty)
        harness.session.dismissNotice()
        #expect(harness.strips.last == .hidden)
    }

    @Test func cancellingTheTranscriptionThrowsTheRecordingAway() async {
        let harness = Harness()
        harness.session.handle(.began)
        harness.now += 2
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        harness.session.cancelTranscription()
        #expect(harness.session.phase == .idle)
        #expect(harness.store.heldFileNames().isEmpty)
        await harness.settle()
        #expect(harness.texts.isEmpty)
    }
}

/// What happens to a voice message still being turned into text when the person
/// leaves its chat: the dock moves to another agent, and home takes the chat
/// page out. The same page comes back when they return.
@MainActor
@Suite("Voice message left mid-transcription", .serialized)
struct VoiceMessageLeavingTests {
    let button = CGRect(x: 0, y: 0, width: 44, height: 44)

    /// What the stand-in transcriber was asked, and how often it answered.
    @MainActor private final class Asked {
        var recordings: [VoiceRecording] = []
        var answers = 0
    }

    private final class LeavingProbe: UIViewController {
        var appeared = false
        var movingFromParent: [Bool] = []

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            movingFromParent.append(isMovingFromParent)
        }
    }

    private final class Pages: HomePageProviding {
        var chats: [String: UIViewController] = [:]
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { chats[agentID] ?? UIViewController() }
    }

    private func host(_ controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        return window
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("voice-leaving-\(UUID().uuidString)")
    }

    /// Asks UIKit itself. A chat closes its voice session only when
    /// `isMovingFromParent` is true in `viewWillDisappear`, and home removes a
    /// chat with exactly these three calls (`HomeViewController.swapChild`).
    @Test func aChildRemovedAsHomeRemovesOneIsMovingFromItsParent() async throws {
        let parent = UIViewController()
        let window = try host(parent)
        defer { window.isHidden = true }
        let probe = LeavingProbe()
        parent.addChild(probe)
        parent.view.addSubview(probe.view)
        probe.didMove(toParent: parent)
        try #require(await WatchTestSupport.eventually { probe.appeared })

        probe.willMove(toParent: nil)
        probe.view.removeFromSuperview()
        probe.removeFromParent()

        try #require(await WatchTestSupport.eventually { !probe.movingFromParent.isEmpty })
        #expect(probe.movingFromParent == [true])
    }

    /// The whole path through home. The cancelled transcription ignores its
    /// cancellation here and answers late, as a slow computer can.
    @Test func leavingTheChatKeepsTheRecordingForTryAgain() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = SecretTestGate()
        let asked = Asked()
        var time: TimeInterval = 100
        let microphoneUse = VoiceMicrophoneUse()
        func makeSession() -> VoiceMessageSession {
            VoiceMessageSession(
                store: VoiceRecordingStore(directory: folder.appendingPathComponent("recordings")),
                recorder: FakeVoiceRecorder(),
                transcribe: { job in
                    asked.recordings.append(job.recording)
                    guard asked.recordings.count == 1 else { return "Second time" }
                    await first.wait()
                    return "Late words"
                },
                now: { time }, microphone: { .granted }, haptic: { _ in }, microphoneUse: microphoneUse)
        }
        let session = makeSession()
        let otherScreen = makeSession()
        otherScreen.isSendBox = true

        let conversation = "ses_voice_leaving_\(UUID().uuidString)"
        let computer = MentionRenderTestsHelpers.chat([("user", "Open the project")], other: try CommandHost(previews: []))
        let chat = AlfonChatViewController(
            agentLabel: "Ada", session: conversation, client: computer,
            harness: "opencode2", levelWiring: .fixture(),
            store: SentMessageStore(directory: folder.appendingPathComponent("sent")), outbox: .scratch(),
            compositions: ChatCompositionCache(),
            copies: ChatListCopies(directory: folder.appendingPathComponent("conversation")),
            isForeground: { true }, sessionRoute: .occipital)
        chat.voiceSession = session
        let pages = Pages()
        pages.chats = ["a": chat, "b": UIViewController()]
        let home = HomeViewController(pageProvider: pages)
        let window = try host(home)
        defer {
            home.releasePages()
            window.isHidden = true
            withExtendedLifetime(pages) {}
        }
        home.setFleet(["a", "b"].map {
            DockItem(agentID: $0, displayName: $0.uppercased(), avatar: nil, waitingCount: 0, isBlocking: false)
        }, focusedID: "a", mainAgentID: "a")
        _ = home.openChat("a")
        try #require(await WatchTestSupport.eventually { chat.chatPageAppeared })

        session.handle(.began)
        time += 2
        session.handle(.ended(CGPoint(x: 20, y: 20), button))
        await first.waitUntilEntered()
        try #require(session.phase == .transcribing)
        #expect(microphoneUse.blocks(otherScreen))

        _ = home.openChat("b")
        try #require(await WatchTestSupport.eventually { chat.parent == nil })
        guard case .failed = session.phase else {
            Issue.record("leaving left the voice message at \(session.phase)")
            await first.release()
            return
        }
        let recording = try #require(session.pendingRecording)
        #expect(recording.exists)
        #expect(!microphoneUse.blocks(otherScreen), "the chat that was left still holds the microphone")

        _ = home.openChat("a")
        try #require(await WatchTestSupport.eventually { chat.parent === home })
        let strip = chat.composerContainer.voiceStrip
        #expect(strip.shownText == "Couldn't turn the recording into text.")
        #expect(strip.buttonTitles == ["Discard", "Try again"])

        strip.onTryAgain?()
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.phase == .transcribing)
        #expect(asked.recordings == [recording], "a second transcription ran beside the cancelled one")

        await first.release()
        try #require(await WatchTestSupport.eventually { session.phase == .idle })
        #expect(asked.recordings == [recording, recording])
        #expect(chat.composerField.text == "Second time")
    }

    /// A transcription that never ends after being cancelled holds Try again
    /// back only for the limit, and its late words are still dropped.
    @Test func tryAgainDoesNotWaitForeverForTheCancelledTranscription() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = SecretTestGate()
        let asked = Asked()
        var texts: [String] = []
        var time: TimeInterval = 100
        let session = VoiceMessageSession(
            store: VoiceRecordingStore(directory: folder), recorder: FakeVoiceRecorder(),
            transcribe: { job in
                asked.recordings.append(job.recording)
                defer { asked.answers += 1 }
                guard asked.recordings.count == 1 else { return "Second time" }
                await first.wait()
                return "Late words"
            }, now: { time }, microphone: { .granted }, haptic: { _ in })
        session.onText = { texts.append($0) }
        session.handle(.began)
        time += 2
        session.handle(.ended(CGPoint(x: 20, y: 20), button))
        await first.waitUntilEntered()

        session.close()
        session.retry()
        #expect(await WatchTestSupport.eventually { texts == ["Second time"] })
        await first.release()
        try #require(await WatchTestSupport.eventually { asked.answers == 2 })
        await WatchTestSupport.settle()
        #expect(texts == ["Second time"])
        #expect(session.phase == .idle)
    }

    @Test(arguments: [false, true])
    func aRecordingKeptByLeavingGoesWithDiscardOrWithThePage(_ discards: Bool) throws {
        let harness = VoiceMessageSessionTests.Harness()
        defer { try? FileManager.default.removeItem(at: harness.store.directory) }
        harness.session.handle(.began)
        harness.now += 2
        harness.session.handle(.ended(CGPoint(x: 20, y: 20), button))
        harness.session.close()
        try #require(harness.store.heldFileNames().count == 1)
        if discards {
            harness.session.discardFailed()
            #expect(harness.session.phase == .idle)
        } else {
            harness.session = nil
        }
        #expect(harness.store.heldFileNames().isEmpty)
    }
}

/// An unsent recording is kept for 24 hours and no longer.
struct VoiceRecordingStoreTests {
    @Test func unsentRecordingsAreDeletedAfterADay() throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = VoiceRecordingStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("voice-store-\(UUID().uuidString)"),
            now: { now })
        let old = store.newRecording(fileExtension: "wav")
        try Data([1]).write(to: old.url)
        now = now.addingTimeInterval(60 * 60)
        let recent = store.newRecording(fileExtension: "wav")
        try Data([2]).write(to: recent.url)
        [old, recent].forEach(store.gotText)
        now = old.startedAt.addingTimeInterval(24 * 60 * 60 - 1)
        #expect(store.deleteExpired() == 0)
        now = old.startedAt.addingTimeInterval(24 * 60 * 60 + 1)
        #expect(store.deleteExpired() == 1)
        #expect(!old.exists && recent.exists)
    }

    /// Its age goes by the phone's clock, and somebody can set that forward while the text is still being made.
    @Test func aRecordingThatWaitsForItsTextStaysWhateverTheClockSays() throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = VoiceRecordingStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("voice-store-\(UUID().uuidString)"),
            now: { now })
        let waiting = store.newRecording(fileExtension: "wav")
        try Data([1]).write(to: waiting.url)
        now = now.addingTimeInterval(3 * 24 * 60 * 60)
        #expect(store.deleteExpired() == 0)
        #expect(waiting.exists)
        store.gotText(waiting)
        #expect(store.deleteExpired() == 1)
    }
}
