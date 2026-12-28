import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Voice and Media's reasons for a recording that it didn't turn into text and for a call that couldn't start, recorded with the reasons
/// (`after`) and without them (`before`).
enum VoiceReasonSamples {
    static func error(_ name: String, side: String = "after") throws -> any Error {
        let exchange = try ReasonSamples.object("voice-causes-v1-pretag/\(side)/\(name).json")
        let method = try #require((exchange["request"] as? [String: Any])?["method"] as? String)
        return FedManagementClient.moduleSource(for: method)
            .attributing(try ReasonSamples.error(try #require(exchange["answer"] as? [String: Any])))
    }

    /// What a call to the computer throws for it.
    static func thrown(_ name: String, side: String = "after") throws -> any Error {
        ManagementTrackedCallError(effect: nil, underlying: try error(name, side: side))
    }

    static func strip(_ causes: String...) -> VoiceStripState {
        let causes = Trouble.Causes(object: Data(#"{"causes":[\#(causes.joined(separator: ","))]}"#.utf8))
        return VoiceFailureWording.strip(for: VoiceTranscriptionFailure(
            code: "x", told: RefusalReason(causes: causes, module: VoiceWire.mediaModule)))
    }

    static let appTooNew = #"{"code":"app_request_unusable","group":"update","started":"no"}"#
}

@MainActor @Suite(.serialized)
struct ReasonInVoiceTests {
    private func job() throws -> VoiceTranscriber.Job {
        let store = VoiceRecordingStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("voice-reason-\(UUID().uuidString)"))
        let recording = store.newRecording(fileExtension: "wav")
        try Data(repeating: 7, count: 52).write(to: recording.url)
        return .init(recording: recording, durationMs: 4_200, clientJobID: "phone-voice-test", agentID: nil, wordList: VoiceTranscriberTestsHelpers.wordList)
    }

    private func transport() throws -> FakeVoiceTransport {
        let transport = FakeVoiceTransport()
        transport.choices = [.success(try VoiceSamples.routingResult("voice-message-transcribe"))]
        transport.submits = [.success(try VoiceSamples.mediaResult("submit_accepted"))]
        return transport
    }

    private func failure(_ transport: FakeVoiceTransport) async throws -> VoiceTranscriptionFailure {
        let phone = FakePhoneRecognizer()
        phone.supportsOnDevice = false
        let subject = VoiceTranscriber(transport: transport, phone: phone, otherComputers: { [] }, nowMs: { 1_750_000_000_000 }, sleep: { _ in })
        do {
            _ = try await subject.transcribe(try job())
        } catch { return VoiceMessageSession.failure(from: error) }
        Issue.record("the recording became text")
        throw URLError(.unknown)
    }

    /// The same calls, the same failure and the same short sentence in the message bar. Only the reason is new.
    @Test(arguments: [
        ("submit_input_too_large", "This is too large or too long for this model."),
        ("submit_missing_decision", "The app asked for something that this version of Voice and Media can’t do."),
        ("submit_privacy_local_only", "Your privacy settings keep voice messages on your own devices."),
        ("submit_routing_refused", "No model can take this at the moment."),
    ])
    func aRefusedRecordingComesToTheSameAndKeepsItsReason(_ name: String, says: String) async throws {
        var failures: [VoiceTranscriptionFailure] = [], calls: [[String]] = []
        for side in ["before", "after"] {
            let transport = try transport()
            transport.callErrors[VoiceWire.Method.submit] = try VoiceReasonSamples.thrown("phone-voice-message/\(name)", side: side)
            failures.append(try await failure(transport))
            calls.append(transport.methods().filter { $0 == VoiceWire.Method.select || $0 == VoiceWire.Method.submit })
        }
        #expect(failures[0] == failures[1].untold && failures[0].told == nil)
        #expect(calls[0] == calls[1])
        guard case let .failed(before, spokenBefore, nil) = VoiceFailureWording.strip(for: failures[0]),
              case let .failed(after, spokenAfter, _?) = VoiceFailureWording.strip(for: failures[1]) else {
            return #expect(Bool(false), "the message bar doesn't say that it failed")
        }
        #expect(before == after && spokenBefore == spokenAfter)
        #expect(failures[1].told?.module == VoiceWire.mediaModule)
        #expect(failures[1].told?.voiceTrouble.map { CauseText().string($0.first.says) } == says)
    }

    /// A recording without a word isn't tried again with another engine. That it comes with a reason must not change that.
    @Test func aReasonBesideSilenceDoesNotStartAnotherEngine() async throws {
        let transport = try transport()
        transport.choices = [.success(try VoiceSamples.json([
            "decision_id": "synthetic-decision", "expires_at_ms": 4_102_444_800_000,
            "engine": ["provider": "local", "module": "colliculus", "model": "speech", "local": true, "caller_local": false] as [String: Any],
        ] as [String: Any]))]
        transport.statuses = [try VoiceSamples.json(["status": "failed", "failure": [
            "code": "no_speech", "message": "none", "detail": ["causes": [["code": "no_words_found", "group": "input"]]],
        ] as [String: Any]] as [String: Any])]
        let failure = try await failure(transport)
        #expect(failure.untold == .noSpeech)
        #expect(transport.params(of: VoiceWire.Method.select).count == 1 && transport.params(of: VoiceWire.Method.submit).count == 1)
        #expect(failure.told?.voiceTrouble.map { CauseText().string($0.first.says) } == "No words were found in the recording.")
    }

    // MARK: The card above the message bar

    private func screen() throws -> ChatScreenSupport.Screen {
        let screen = try ChatScreenSupport.makeScreen(client: ChatListComputer(lines: 40))
        screen.window.layoutIfNeeded()
        return screen
    }

    private func card(_ screen: ChatScreenSupport.Screen) -> [String] {
        screen.window.layoutIfNeeded()
        let banner = screen.controller.composerBanner
        return banner.isHidden ? [] : ChatScreenSupport.words(in: banner)
    }

    @Test func theCardSaysTheReasonAndGoesWithTheStrip() throws {
        let screen = try screen()
        defer { screen.window.isHidden = true }
        let chat = screen.controller, strip = chat.composerContainer.voiceStrip, says = "Couldn't turn the recording into text."
        chat.voiceSession.onStrip?(VoiceReasonSamples.strip(VoiceReasonSamples.appTooNew))
        #expect(card(screen) == ["The app asked for something that this version of Voice and Media can’t do.", "Update CortexKit and the app."])
        #expect(strip.shownText == says && strip.shownAccessibilityText ?? says == says)
        #expect(strip.buttonTitles == ["Discard", "Try again"])
        for next in [VoiceStripState.transcribing, .recording(elapsed: 1, cancelArmed: false), .hidden] {
            chat.voiceSession.onStrip?(VoiceReasonSamples.strip(VoiceReasonSamples.appTooNew))
            #expect(!card(screen).isEmpty)
            chat.voiceSession.onStrip?(next)
            #expect(card(screen).isEmpty, "\(next)")
        }
        chat.voiceSession.onStrip?(.failed(sentence: says))
        #expect(card(screen).isEmpty, "without a reason there's no card")
    }

    @Test func aMessageThatWasNotSentKeepsItsPlaceAndVoiceOverReadsTheReasonInTheStrip() throws {
        let screen = try screen()
        defer { screen.window.isHidden = true }
        let chat = screen.controller, strip = chat.composerContainer.voiceStrip
        chat.sendError = "Couldn't read this file."
        chat.updateComposerBanner()
        chat.voiceSession.onStrip?(VoiceReasonSamples.strip(VoiceReasonSamples.appTooNew))
        #expect(card(screen) == ["Couldn't read this file."])
        #expect(strip.shownAccessibilityText == "Couldn't turn the recording into text. The app asked for something that this version of Voice and Media can’t do. Update CortexKit and the app.")
        chat.sendError = nil
        chat.updateComposerBanner()
        #expect(card(screen).first == "The app asked for something that this version of Voice and Media can’t do.")
        #expect(!(strip.shownAccessibilityText ?? "").contains("The app asked"), "the card says it now")
    }

    @Test func aCodeThatTheWordsDoNotKnowStandsOnTheCard() throws {
        let screen = try screen()
        defer { screen.window.isHidden = true }
        screen.controller.voiceSession.onStrip?(VoiceReasonSamples.strip(#"{"code":"moon_is_full","group":"provider"}"#))
        let shown = card(screen)
        #expect(shown.contains("An outside service didn’t do what Voice and Media asked for."))
        #expect(shown.contains("moon_is_full") && shown.contains("Copy details"))
    }

    /// The step that has a place in the app is the card's only button. The strip keeps its own.
    @Test func aKeyThatWasRefusedOpensTheSignIns() throws {
        let screen = try screen()
        defer { screen.window.isHidden = true }
        var opened: [TroublePlace] = []
        screen.controller.openPlace = { opened.append($0) }
        screen.controller.voiceSession.onStrip?(VoiceReasonSamples.strip(ReasonSamples.keyRefused))
        screen.window.layoutIfNeeded()
        func buttons(_ view: UIView) -> [UIButton] { ((view as? UIButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        let shown = buttons(screen.controller.composerBanner)
        #expect(shown.map(\.accessibilityLabel) == ["Open sign-ins"])
        shown.first?.sendActions(for: .touchUpInside)
        #expect(opened == [.signIns])
    }

    /// The longest recorded reason in the largest text. The bar stays where it is, and the chat makes room for the card, so the last
    /// message can stand above it.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func theCardMovesNeitherTheBarNorHidesTheLastMessage(_ category: UIContentSizeCategory) async throws {
        let screen = try screen()
        defer { screen.window.isHidden = true }
        screen.window.traitOverrides.preferredContentSizeCategory = category
        let chat = screen.controller, bar = chat.composerContainer
        try #require(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: screen.window).contains("line 40") })
        screen.window.layoutIfNeeded()
        let before = bar.convert(bar.bounds, to: screen.window)
        chat.voiceSession.onStrip?(VoiceReasonSamples.strip(VoiceReasonSamples.appTooNew))
        try #require(!card(screen).isEmpty)
        #expect(bar.convert(bar.bounds, to: screen.window) == before)

        let banner = chat.composerBanner, top = banner.convert(banner.bounds, to: chat.view).minY
        #expect(banner.frame.height > 0 && banner.frame.height < chat.view.bounds.height / 2)
        #expect(chat.transcriptBottomInset >= chat.view.bounds.height - top - 1, "the last message can't come above the card")
        let scroll = try #require(banner.subviews.first?.subviews.compactMap { $0 as? UIScrollView }.first)
        #expect(scroll.contentSize.height >= (scroll.subviews.map(\.frame.maxY).max() ?? 0) - 1, "the end of the reason can't be reached")
    }
}

@MainActor @Suite(.serialized)
struct ReasonForACallTests {
    private struct Attempt { let phase: CallSession.Phase, cause: CallSession.UnavailableCause?, service: VoiceServiceCause?, methods: [String], told: RefusalReason? }

    private func attempt(_ name: String, side: String) async throws -> Attempt {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["invented-call"])
        rig.harness.computer.script(.realtimeToken, [.failure(try VoiceReasonSamples.error(name, side: side))])
        let session = rig.session(callID: "invented-call")
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase != .connecting })
        await session.cleanup?.value
        let result = Attempt(phase: session.phase, cause: session.unavailableCause, service: session.serviceCause, methods: rig.computer.methods,
                             told: session.told)
        await rig.tearDown()
        return result
    }

    @Test(arguments: [
        ("phone-gemini-live-v1/token_protocol_unsupported", "This version of the app can’t use the chosen call model."),
        ("phone-gemini-live-v1/token_protocols_omitted", "This version of the app can’t use the chosen call model."),
        ("phone-gpt-live-v1/token_protocol_unsupported", "This version of the app can’t use the chosen call model."),
        ("phone-gpt-live-v1/token_offer_invalid", "The app asked for something that this version of Voice and Media can’t do."),
    ])
    func aRefusedCallEndsTheSameAndSaysWhy(_ name: String, says: String) async throws {
        let before = try await attempt(name, side: "before"), after = try await attempt(name, side: "after")
        #expect(before.phase == after.phase && before.cause == after.cause && before.service == after.service && before.methods == after.methods)
        #expect(before.told == nil)
        let trouble = try #require(after.told?.trouble(on: "studio", changes: true))
        #expect(CauseText().string(trouble.first.says) == says)

        let today = CallScreenState(phase: before.phase).statusLine(agent: "ALE")
        #expect(texts(.init(phase: before.phase)).contains(today))
        let shown = texts(.init(phase: after.phase, trouble: trouble))
        // The app says what became of the call, and the reason below it says why.
        let fact = try #require(shown.firstIndex(of: "Couldn't start the call")), reason = try #require(shown.firstIndex(of: says))
        #expect(fact < reason && shown.contains { $0.hasPrefix("Update ") })
        #expect(shown.count { $0 == "Couldn't start the call" } == 1)
    }

    private func texts(_ state: CallScreenState) -> [String] {
        let screen = CallScreen(agentName: "ALE", creature: nil, makeRobot: nil)
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        screen.state = state
        screen.view.layoutIfNeeded()
        return ChatScreenSupport.words(in: screen.view)
    }

    @Test func aCodeThatTheWordsDoNotKnowStandsBelowTheGeneralSentence() throws {
        let reason = ReasonSamples.reason(#"{"code":"moon_is_full","group":"provider"}"#, module: VoiceWire.mediaModule)
        let shown = texts(.init(phase: .failed, trouble: reason.trouble(on: "studio", changes: true)))
        #expect(shown.contains("An outside service didn’t do what Voice and Media asked for."))
        #expect(shown.contains("moon_is_full") && shown.contains("Copy details"))
    }

    /// A call that has run and ended says so and why, and nothing about a start. The page waits for the person then.
    @Test func anEndedCallSaysWhyAndCanBeClosed() throws {
        let reason = ReasonSamples.reason(VoiceReasonSamples.appTooNew, module: VoiceWire.mediaModule)
        let shown = texts(.init(phase: .ended, trouble: reason.trouble(on: nil)))
        let ended = try #require(shown.firstIndex(of: "Call ended")), why = try #require(shown.firstIndex(of: "Update CortexKit and the app."))
        #expect(ended < why && !shown.contains("Couldn't start the call"))
        #expect(shown.count { $0 == "Call ended" } == 1)

        func closeButton(_ state: CallScreenState) -> UIButton? {
            let screen = CallScreen(agentName: "ALE", creature: nil, makeRobot: nil)
            screen.loadViewIfNeeded()
            screen.state = state
            return screen.view.subviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == String(localized: .Calls.callScreenClose) }
        }
        #expect(try !#require(closeButton(.init(phase: .ended, trouble: reason.trouble(on: nil)))).isHidden)
        // Without a reason the page goes away by itself.
        #expect(try #require(closeButton(.init(phase: .ended))).isHidden)
        #expect(CallScreenState(phase: .ended).closesByItself && !CallScreenState(phase: .failed).closesByItself)
        // The app says itself what to do about the microphone.
        #expect(CallScreenState(phase: .microphoneDenied, trouble: reason.trouble(on: nil)).shownTrouble == nil)
    }
}

/// Draws every place of a chat, a call and the Context tab that has got a line with a reason. A run with `TEST_RUNNER_MOCK_RENDER_DIR`
/// keeps the pictures.
@MainActor @Suite(.serialized)
struct ReasonRenderTests {
    enum Place: String, CaseIterable {
        case privateChat = "private-chat", chat, unknownCode = "unknown-code", message, recording, call, callEnded = "call-ended", contextTab = "context-tab"

        var says: [String] {
            switch self {
            case .privateChat: ["This chat doesn’t allow the app to read its messages."]
            case .chat: ["Chat Views is stopping.", "Try again when it starts."]
            case .unknownCode: ["Chat Views is missing a permission.", "moon_is_full", "Copy details"]
            case .message: ["Chat Views is stopping. Try again when it starts."]
            case .recording, .call: ["The app asked for something that this version of Voice and Media can’t do.", "Update CortexKit and the app."]
            case .callEnded: ["Call ended", "Update CortexKit and the app."]
            case .contextTab: ["Context and Memory Manager doesn’t know this chat.", "The chat itself isn’t affected."]
            }
        }
    }

    private func emptyChat(_ view: TranscriptEmptyStateView) -> UIViewController {
        let page = UIViewController()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        page.view = view
        return page
    }

    private func controller(_ place: Place) throws -> UIViewController {
        let views = ChatRouting.readerModule, chat = TranscriptEmptyStateView(frame: .zero)
        chat.openPlace = { _ in }
        switch place {
        case .privateChat:
            let causes = #"{"code":"chat_not_readable","group":"permission"}"#
            chat.showMessageOnly("", reason: ReasonSamples.reason(causes, module: views).trouble(on: "studio"))
            return emptyChat(chat)
        case .chat, .unknownCode:
            let causes = place == .chat ? ReasonSamples.stopping : ReasonSamples.unknownPermission
            chat.configure(state: .failed(""), agentLabel: "Ada", reason: ReasonSamples.reason(causes, module: views).trouble(on: "studio"))
            return emptyChat(chat)
        case .message:
            let refusal = FedFailure.moduleError(code: "x", message: "", detail: try ReasonSamples.detail(causes: ReasonSamples.stopping))
            let problem = SendProblem.forError(refusal, phoneIsOnline: true, at: .distantPast, computerName: "studio").worded(on: "studio")
            let card = SendProblemCard(problem: problem, note: nil, actions: [
                .init(id: "edit", title: "Edit", role: nil, isProminent: false) {},
                .init(id: "delete", title: "Delete", role: .destructive, isProminent: false) {},
            ])
            return ChatSideCardTestHost(card, inset: 20)
        case .recording:
            let screen = AlfonChatViewController(
                agentLabel: "Ada", session: UUID().uuidString, sender: ChatScreenSupport.SilentSender(), client: ChatListComputer(lines: 3),
                harness: ConversationHarness.chat, levelWiring: .fixture(), copies: .scratch, isForeground: { true })
            return screen
        case .call, .callEnded:
            let screen = CallScreen(agentName: "ALE", creature: UIImage(systemName: "person.crop.circle"), makeRobot: nil)
            let reason = ReasonSamples.reason(VoiceReasonSamples.appTooNew, module: VoiceWire.mediaModule)
            screen.state = .init(phase: place == .call ? .failed : .ended, trouble: reason.trouble(on: "studio", changes: true))
            return screen
        case .contextTab:
            let reason = ReasonSamples.reason(#"{"code":"chat_unknown","group":"not_found"}"#, module: MagicContextReads.moduleID)
            return ChatSideCardTestHost(SessionContextCard(layout: .init(
                breakdown: .unavailable(code: "session_not_found"), providerTotal: nil, reason: reason.trouble(on: "studio"))), inset: 20)
        }
    }

    @Test(arguments: Place.allCases, [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyReasonIsDrawnInFull(_ place: Place, category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("reasons-in-chats")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            let shown = try controller(place)
            try await AppearanceProbe().show(shown, in: window)
            if let chat = shown as? AlfonChatViewController {
                chat.voiceSession.onStrip?(VoiceReasonSamples.strip(VoiceReasonSamples.appTooNew))
            }
            window.layoutIfNeeded()
            let drawn = UIKitComparison.visibleTexts(in: window)
            for sentence in place.says { #expect(drawn.contains(sentence), "\(sentence) is missing in \(drawn)") }
            // Other lines of these pages, such as the name on the call screen, are cut in the largest text without a reason, too.
            let cut = UIKitComparison.truncations(in: window).filter { place.says.contains($0.text) }
            #expect(cut.isEmpty, "\(place.rawValue): \(cut.map(\.text))")
            for scroll in scrolls(in: window) where scroll.isScrollEnabled && holds(place.says, in: scroll) {
                let end = scroll.subviews.filter { !($0 is UIImageView) }.map(\.frame.maxY).max() ?? 0
                #expect(scroll.contentSize.height >= end - 1, "\(place.rawValue): the end of the reason can't be reached")
            }
            if let folder {
                let name = "\(place.rawValue)-\(style == .dark ? "dark" : "light")-\(category == .large ? "normal" : "largest")"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
            }
        }
    }

    private func scrolls(in view: UIView) -> [UIScrollView] {
        guard !view.isHidden else { return [] }
        return ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrolls(in: $0) }
    }

    private func holds(_ sentences: [String], in view: UIView) -> Bool {
        !Set(ChatScreenSupport.words(in: view)).isDisjoint(with: sentences)
    }
}
