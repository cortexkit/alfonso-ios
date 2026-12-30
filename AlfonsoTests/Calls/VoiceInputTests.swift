import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct VoiceInputTests {
    @Test func insertsAtTheCaretAndDeletesTheRecordingOnSendOrClear() async throws {
        let run = Capture()
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let controller = UIViewController()
            let window = try host(controller)
            defer { close(window) }
            let (field, voice) = editor(in: controller)
            field.text = "Fix tomorrow"
            try #require(field.becomeFirstResponder())
            field.selectedRange = NSRange(location: 3, length: 0)
            try await run.transcribe(with: voice, text: "it")
            #expect(field.text == "Fix it tomorrow")
            #expect(field.selectedRange == NSRange(location: 6, length: 0))
            #expect(run.store.heldFileNames().count == 1)
            voice.textSent()
            #expect(run.store.heldFileNames().isEmpty)

            try await run.transcribe(with: voice, text: "soon")
            #expect(run.store.heldFileNames().count == 1)
            field.text = ""
            voice.fieldDidChange()
            #expect(run.store.heldFileNames().isEmpty)
        }
    }

    @Test func holdCanSlideToCancelAndDropsARecordingThatIsTooShort() async throws {
        let run = Capture()
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let controller = UIViewController()
            let window = try host(controller)
            defer { close(window) }
            let (field, voice) = editor(in: controller)
            let bounds = voice.bounds
            voice.handle(.began)
            #expect(!run.store.heldFileNames().isEmpty)
            let away = CGPoint(x: -100, y: -100)
            voice.handle(.moved(away, bounds))
            #expect(voice.stripForTesting.state == .recording(elapsed: 0, cancelArmed: true))
            run.now += 1
            voice.handle(.ended(away, bounds))
            #expect(run.store.heldFileNames().isEmpty)

            voice.handle(.began)
            run.now += 0.25
            voice.handle(.ended(CGPoint(x: 22, y: 22), bounds))
            #expect(run.store.heldFileNames().isEmpty)
            #expect(run.transcriptions == 0)
            #expect(field.text.isEmpty)
            #expect(voice.stripForTesting.state == .hidden)
        }
    }

    @Test func unavailableInputIsHiddenAndCannotRecord() {
        let run = Capture(available: false)
        VoiceInputButton.$testInput.withValue({ run.input }) {
            let controller = UIViewController()
            let (_, voice) = editor(in: controller)
            #expect(voice.isHidden)
            voice.handle(.began)
            #expect(run.store.heldFileNames().isEmpty)
        }
    }

    @Test func aSendInFlightDimsTheMicrophoneInPlaceAndRefusesAHold() throws {
        let run = Capture()
        try VoiceInputButton.$testInput.withValue({ run.input }) {
            let controller = UIViewController()
            let window = try host(controller)
            defer { close(window) }
            let (_, voice) = editor(in: controller)
            let size = voice.sizeThatFits(.zero)
            voice.setCanSend(true, busy: true)
            // Hiding it would move the Send button beside it mid-send.
            #expect(!voice.isHidden)
            #expect(voice.sizeThatFits(.zero) == size)
            #expect(!voice.isEnabled)
            voice.handle(.began)
            #expect(run.store.heldFileNames().isEmpty)
            voice.setCanSend(true)
            voice.handle(.began)
            #expect(run.store.heldFileNames().count == 1)
            voice.handle(.interrupted)
        }
    }

    @Test func oneSendBoxBlocksTheOtherUntilItStops() throws {
        let run = Capture()
        try VoiceInputButton.$testInput.withValue({ run.input }) {
            let controller = UIViewController()
            let window = try host(controller)
            defer { close(window) }
            let (_, first) = editor(in: controller)
            let (_, second) = editor(in: controller)
            first.handle(.began)
            second.handle(.began)
            #expect(run.store.heldFileNames().count == 1)
            #expect(second.stripForTesting.state == .hidden)
            first.handle(.interrupted)
            second.handle(.began)
            #expect(second.stripForTesting.state == .recording(elapsed: 0, cancelArmed: false))
            second.handle(.interrupted)
        }
    }

    @Test func chatLayoutKeepsItsOriginalWidthWithoutAnAccessory() throws {
        let controller = UIViewController()
        let window = try host(controller)
        defer { close(window) }
        let field = ComposerTextField()
        let composer = ScreenComposerContainer(field: field)
        composer.usesChatTextWidth = true
        composer.frame = CGRect(x: 0, y: 400, width: 402, height: composer.requiredHeight)
        controller.view.addSubview(composer)
        composer.setLayout(editing: false, stacked: false, hasSendControl: true, attachmentRow: .none)
        composer.layoutIfNeeded()
        #expect(composer.trailingAccessory == nil)
        #expect(composer.trailingAccessoryWidth == 0)
        #expect(field.bounds.width == ComposerMetrics.chatTextWidth(pageWidth: 402))
    }

    @Test func askMicrophonesWriteOnlyToTheirOwnEditors() async throws {
        let run = Capture()
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let ask = LiveUpdateTestRecords.decode("""
            {"requestID":"voice-ask","question":"Which checks should we run before sending the summary?",
             "askedAt":1796600000000,"askerSessionID":"ada"}
            """)
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let (window, page) = try hostAsk(ask, category: category)
                defer { close(window) }
                #expect(page.traitCollection.preferredContentSizeCategory == category)
                let question = try #require(page.voiceInputs["clarification"])
                let answer = try #require(page.voiceInputs["free-answer"])
                #expect(question.visibleWords() == ["Which checks should we run before sending the summary?"])
                #expect(answer.visibleWords() == question.visibleWords())
                let questionSend = try #require(page.clarificationComposer?.send)
                try assertBesideSend(question, send: questionSend, in: window)
                let name = category == .large ? "ask-clarification" : "ask-clarification-largest-text"
                try await run.capture(question, in: window, name: name, text: "Can we include the smoke tests?", nearby: questionSend)
                #expect(page.clarificationText == "Can we include the smoke tests?")
                #expect(page.freeText.isEmpty)
                #expect(page.current.isPending)

                if category == .large {
                    let answerSend = try #require(descendants(of: page.view).first { $0.accessibilityLabel == "Send answer" })
                    try assertBesideSend(answer, send: answerSend, in: window)
                    try await run.capture(answer, in: window, name: "ask-own-answer", text: "Run the focused checks first.", nearby: answerSend)
                    #expect(page.freeText == "Run the focused checks first.")
                    #expect(page.clarificationText == "Can we include the smoke tests?")
                    #expect(page.current.isPending)
                }
            }

            let form = LiveUpdateTestRecords.decode("""
            {"requestID":"voice-form","question":"Tell us about the release.","askedAt":1796600000000,
             "answerKind":"form","round":1,"revision":1,"rounds":[{"round":1,"questions":[
              {"id":"short","kind":"text","title":"Release name","recommended":""},
              {"id":"long","kind":"long_text","title":"What changed?","recommended":""},
              {"id":"choice","kind":"single","title":"Which checks?","options":[{"id":"a","label":"All checks"}]}
             ]}]}
            """)
            let model = AskListViewModel(client: ReviewTestClient([]))
            model.syncFormDraft(with: form)
            model.setFormValue(.own(""), question: "choice", requestID: form.requestID)
            let (window, page) = try hostAsk(form, model: model)
            defer { close(window) }
            let cases = [
                ("short", "ask-form-short", "Harbour"),
                ("long", "ask-form-long", "The room now keeps its message draft."),
                ("choice-own", "ask-form-own-answer", "Run the focused checks.")
            ]
            for (key, name, text) in cases {
                let input = try #require(page.voiceInputs["form-voice-form-1-\(key)"])
                try await run.capture(input, in: window, name: name, text: text)
                #expect(input.fieldForTesting?.text == text)
            }
            #expect(page.voiceInputs["form-voice-form-1-short"]?.visibleWords() == ["Release name"])
            #expect(page.voiceInputs["form-voice-form-1-choice-own"]?.visibleWords() == ["Which checks?", "All checks"])
            let values = model.formDrafts[form.requestID]?.values
            #expect(values?["short"] == .text(cases[0].2))
            #expect(values?["long"] == .text(cases[1].2))
            #expect(values?["choice"] == .own(cases[2].2))
            #expect(page.clarificationText.isEmpty)
        }
    }

    @Test func lateAskVoiceTextCannotChangeTheKeptDraft() async throws {
        let run = Capture()
        var pending: CheckedContinuation<Void, Never>?
        run.transcriptionGate = { await withCheckedContinuation { pending = $0 } }
        defer { pending?.resume() }
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let ask = LiveUpdateTestRecords.decode("""
            {"requestID":"voice-ask","question":"Which checks should we run?","askedAt":1796600000000,"askerSessionID":"ada"}
            """)
            let client = ReviewTestClient([])
            let directory = ReviewVectors.temporaryURL("ask-drafts")
            defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
            let model = AskListViewModel(client: client, askDrafts: AskDraftStore(directory: directory))
            let (window, page) = try hostAsk(ask, model: model)
            defer { close(window) }
            let voice = try #require(page.voiceInputs["clarification"])
            let field = try #require(voice.fieldForTesting)
            let typed = "Can we include the smoke tests?"
            field.text = typed
            field.delegate?.textViewDidChange?(field)
            voice.handle(.began)
            run.endHold(voice, text: "Late words")
            for _ in 0..<90 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
            let result = try #require(pending)

            model.markFocusedAskGone(requestID: ask.requestID, explanation: "The ask closed.")
            page.refreshContent()
            try #require(model.goneAsk == nil, "the ask has left before the transcription returns")
            result.resume()
            pending = nil
            for _ in 0..<90 where voice.stripForTesting.state != .hidden { try await Task.sleep(for: .milliseconds(5)) }
            try #require(voice.stripForTesting.state == .hidden)

            #expect(field.text == typed, "a late result must not write back into the closed editor")
            let restarted = AskListViewModel(client: client, askDrafts: AskDraftStore(directory: directory))
            #expect(restarted.preservedDraft(requestID: ask.requestID)?.clarification == typed)
        }
    }

    /// An answer box grows a line at a time as the person writes, so long text
    /// stays in view. Two lines fit inside the microphone's height, so the row
    /// keeps its frame and only lays the box out again when the box asks it to.
    @Test func aFormAnswerBoxShowsItsSecondLineAsTheTextWraps() throws {
        let run = Capture()
        try VoiceInputButton.$testInput.withValue({ run.input }) {
            let form = LiveUpdateTestRecords.decode("""
            {"requestID":"grow-form","question":"Which quiet mark should the phone use?","askedAt":1796600000000,
             "answerKind":"form","round":1,"revision":1,"rounds":[{"round":1,"questions":[
              {"id":"mark","kind":"single","title":"Which mark?","options":[{"id":"m1","label":"A paper disc"}]}
             ]}]}
            """)
            let model = AskListViewModel(client: ReviewTestClient([]))
            model.syncFormDraft(with: form)
            model.setFormValue(.own(""), question: "mark", requestID: form.requestID)
            let (window, page) = try hostAsk(form, model: model)
            defer { close(window) }
            let input = try #require(page.voiceInputs["form-grow-form-1-mark-own"])
            let box = try #require(input.fieldForTesting?.superview as? MentionTextBoxView)
            let oneLine = box.frame.height
            box.text = "Let's do both, configurable in diagnostics so I can check"
            let fitted = box.sizeThatFits(CGSize(width: box.bounds.width, height: .greatestFiniteMagnitude)).height
            try #require(fitted > oneLine + 1 && fitted <= VoiceInputButton.size, "the text should need exactly the second line")
            window.layoutIfNeeded()
            #expect(abs(box.frame.height - fitted) < 1, "the box shows \(box.frame.height) of \(fitted) points")
        }
    }

    /// The ask page redraws whenever its record or model changes, for example
    /// on a poll. A redraw during a hold must not take the microphone out of
    /// the window, because iOS then cancels the finger's touch and the
    /// recording stops though the finger never moved.
    @Test func anAskPageRedrawDuringAHoldKeepsTheRecording() async throws {
        let run = Capture()
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let ask = LiveUpdateTestRecords.decode("""
            {"requestID":"voice-hold","question":"Which checks should we run before sending the summary?",
             "askedAt":1796600000000,"askerSessionID":"ada"}
            """)
            let (window, page) = try hostAsk(ask)
            defer { close(window) }
            for key in ["free-answer", "clarification"] {
                let voice = try #require(page.voiceInputs[key])
                #expect(voice.bounds.size == CGSize(width: VoiceInputButton.size, height: VoiceInputButton.size), "\(key)")
                voice.handle(.began)
                try #require(voice.stripForTesting.state == .recording(elapsed: 0, cancelArmed: false))
                let redraws = page.viewsReconfigured
                // Any change the page draws, such as a newer record from a poll,
                // redraws it the same way as this one.
                page.freeText += " "
                page.refreshContent()
                window.layoutIfNeeded()
                #expect(page.viewsReconfigured == redraws, "\(key): the redraw waits for the finger")
                #expect(voice.window === window, "\(key)")
                #expect(voice.stripForTesting.state == .recording(elapsed: 0, cancelArmed: false), "\(key)")

                try await run.finish(voice, text: "Run the smoke tests.")
                // The redraw the hold put off happens once the finger lifts.
                #expect(page.viewsReconfigured == redraws + 1, "\(key)")
                #expect(voice.window === window, "\(key)")
            }
        }
    }

    @Test func roomMicrophoneIsBesideSendAndWritesTheRoomDraft() async throws {
        let run = Capture()
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let roomID = "room_fixture_channel"
            let model = RoomsViewModel(client: RoomsFixtureClient(), creatures: AgentCreatureDirectory(), outbox: .scratch())
            await model.openRoom(roomID)
            model.composerText = "Update:"
            let screen = RoomScreenController(model: model, roomId: roomID)
            let window = try host(UINavigationController(rootViewController: screen))
            defer { close(window) }
            if TestRenders.isEnabled { try await Task.sleep(for: .milliseconds(400)) }
            let voice = try #require(descendants(of: screen.view).compactMap { $0 as? VoiceInputButton }.first)
            let send = try #require(descendants(of: screen.view).first { $0.accessibilityIdentifier == "message-composer-send" })
            try assertBesideSend(voice, send: send, in: window)
            try await run.capture(voice, in: window, name: "room", text: "The draft is ready to check.", nearby: send)
            #expect(model.composerText == "Update: The draft is ready to check.")
            #expect(!model.isSending)
        }
    }

    @Test func reviewMicrophonesWriteOnlyToTheNoteReplacementOrReply() async throws {
        let run = Capture()
        try await VoiceInputButton.$testInput.withValue({ run.input }) {
            let response = try ReviewVectors.data("open-with-three-notes.json", ["open", "reply"])
            let client = ReviewTestClient([.data(Data(#"{"reviews":[]}"#.utf8)), .data(response)])
            let services = ReviewServices(drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
                                          reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
            services.start { _ in client }
            let model = ReviewReaderModel(path: ReviewVectors.path, file: "We ship in three phases.\n\nFix teh typo.\n",
                sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
                target: ReviewTarget(agentID: "<head-agent-id>", agentName: "Ada"), client: client, services: services)
            await model.open()
            for draft in try ReviewVectors.openNotes() { try model.save(draft) }
            await model.send()

            let draft = ReviewNoteDraft(kind: .change, anchor: try ReviewVectors.anchor(), replacement: "two phases")
            let note = ReviewNoteComposer(model: model, draft: draft, close: {})
            let window = try host(note)
            defer { close(window) }
            note.view.endEditing(true)
            let noteInputs = descendants(of: note.view).compactMap { $0 as? VoiceInputButton }
            let noteVoice = try #require(noteInputs.first { $0.fieldForTesting?.accessibilityIdentifier == "review-note-field" })
            let replacement = try #require(noteInputs.first { $0 !== noteVoice })
            try await run.capture(noteVoice, in: window, name: "review-note", text: "This makes the release plan clearer.")
            #expect(model.drafts.first { $0.clientNoteId == draft.clientNoteId }?.text == "This makes the release plan clearer.")
            #expect(replacement.fieldForTesting?.text == "two phases")
            try await run.capture(replacement, in: window, name: "review-replacement", text: "and a smoke test")
            #expect(model.drafts.first { $0.clientNoteId == draft.clientNoteId }?.replacement == "two phases and a smoke test")
            #expect(noteVoice.fieldForTesting?.text == "This makes the release plan clearer.")

            let thread = ReviewNoteThread(model: model, noteID: "n2", close: {})
            window.rootViewController = thread
            window.layoutIfNeeded()
            let reply = try #require(descendants(of: thread.view).compactMap { $0 as? VoiceInputButton }.first)
            let add = try #require(descendants(of: thread.view).first { $0.accessibilityLabel == "Add reply" })
            try assertBesideSend(reply, send: add, in: window)
            try await run.capture(reply, in: window, name: "review-reply", text: "The second phase covers the smoke test.", nearby: add)
            #expect(reply.fieldForTesting?.text == "The second phase covers the smoke test.")
            #expect(model.threadEdits.replies.isEmpty)
            #expect(noteVoice.fieldForTesting?.text == "This makes the release plan clearer.")
        }
    }

    private func editor(in controller: UIViewController) -> (UITextView, VoiceInputButton) {
        let field = UITextView(frame: CGRect(x: 20, y: 150, width: 250, height: 50))
        let voice = VoiceInputButton(field: field, transport: nil)
        voice.frame = CGRect(x: 290, y: 150, width: 44, height: 44)
        controller.view.addSubview(field)
        controller.view.addSubview(voice)
        voice.setCanSend(true)
        return (field, voice)
    }

    private func host(_ controller: UIViewController, category: UIContentSizeCategory = .large) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func hostAsk(_ ask: AskRequest, model: AskListViewModel? = nil, category: UIContentSizeCategory = .large)
        throws -> (UIWindow, AskDetailView) {
        let client = ReviewTestClient([])
        let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let screen = AskRecordScreen(requestID: ask.requestID, engine: model ?? environment.projects.askEngine,
            initial: ask, computerNames: ["Studio"], environment: environment, activity: UserActivityMonitor(),
            sceneState: .background, now: { Date(timeIntervalSince1970: 1_796_603_000) })
        let window = try host(screen, category: category)
        let page = try #require(screen.children.compactMap { $0 as? AskDetailView }.first)
        return (window, page)
    }

    private func close(_ window: UIWindow) {
        let next = window.windowScene?.windows.first { $0 !== window && !$0.isHidden }
        window.isHidden = true
        window.rootViewController = nil
        next?.makeKey()
    }

    private func assertBesideSend(_ voice: VoiceInputButton, send: UIView, in window: UIWindow) throws {
        try #require(!voice.isHidden && !send.isHidden)
        let mic = voice.convert(voice.bounds, to: window)
        let send = send.convert(send.bounds, to: window)
        #expect(mic.maxX <= send.minX + 1)
        #expect(send.minX - mic.maxX < 12)
        #expect(abs(mic.midY - send.midY) < 12)
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}

@MainActor
private final class Capture {
    let store = VoiceRecordingStore(directory: ReviewVectors.temporaryURL("recordings"))
    let microphoneUse = VoiceMicrophoneUse()
    let available: Bool
    var now: TimeInterval = 100
    var transcriptions = 0
    var transcriptionGate: (() async -> Void)?
    private var transcript = ""

    init(available: Bool = true) { self.available = available }

    var input: VoiceInputButton.TestInput {
        .init(available: available) { [self] in
            VoiceMessageSession(store: store, recorder: FakeVoiceRecorder(), transcribe: { [weak self] _ in
                guard let self else { throw CancellationError() }
                transcriptions += 1
                await transcriptionGate?()
                return transcript
            }, now: { [weak self] in self?.now ?? 0 }, microphone: { .granted }, haptic: { _ in }, microphoneUse: microphoneUse)
        }
    }

    isolated deinit { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }

    func transcribe(with voice: VoiceInputButton, text: String) async throws {
        voice.handle(.began)
        try await finish(voice, text: text)
    }

    func capture(_ voice: VoiceInputButton, in window: UIWindow, name: String, text: String, nearby: UIView? = nil) async throws {
        let field = try #require(voice.fieldForTesting)
        try #require(!voice.isHidden && voice.window === window && field.window === window, Comment(rawValue: name))
        reveal(voice, field, nearby: nearby)
        window.layoutIfNeeded()
        let centre = voice.convert(CGPoint(x: voice.bounds.midX, y: voice.bounds.midY), to: window)
        let hit = window.hitTest(centre, with: nil)
        #expect(hit === voice || hit?.isDescendant(of: voice) == true, "The microphone must take the hold in \(name)")
        try draw(window, "\(name)-rest")
        voice.handle(.began)
        try #require(voice.stripForTesting.state == .recording(elapsed: 0, cancelArmed: false))
        try #require(voice.stripForTesting.window === window)
        voice.stripForTesting.levelBars.setLevels([0.04, 0.12, 0.30, 0.66, 0.4, 0.22, 0.62, 0.88, 0.4, 0.5, 0.98, 0.5, 0.17, 0.04])
        try draw(window, "\(name)-recording")
        try await finish(voice, text: text)
        reveal(voice, field, nearby: nearby)
        try draw(window, "\(name)-text")
    }

    func finish(_ voice: VoiceInputButton, text: String) async throws {
        let count = transcriptions
        endHold(voice, text: text)
        for _ in 0..<90 where transcriptions == count { try await Task.sleep(for: .milliseconds(5)) }
        try #require(transcriptions == count + 1)
        try #require(voice.stripForTesting.state == .hidden)
    }

    func endHold(_ voice: VoiceInputButton, text: String) {
        transcript = text
        now += 1
        voice.handle(.ended(CGPoint(x: voice.bounds.midX, y: voice.bounds.midY), voice.bounds))
    }

    private func reveal(_ voice: VoiceInputButton, _ field: UITextView, nearby: UIView?) {
        var ancestor = field.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView, !(scroll is UITextView) {
                var area = voice.convert(voice.bounds, to: scroll).union(field.convert(field.bounds, to: scroll))
                if let nearby { area = area.union(nearby.convert(nearby.bounds, to: scroll)) }
                scroll.scrollRectToVisible(area.insetBy(dx: 0, dy: -36), animated: false)
                return
            }
            ancestor = view.superview
        }
    }

    private func draw(_ window: UIWindow, _ filename: String) throws {
        guard let directory = try TestRenders.folder("iphone-light") else { return }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try image.write(to: directory.appendingPathComponent(filename + ".png"), options: .atomic)
    }
}
