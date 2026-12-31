import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    func makeVoiceSession() -> VoiceMessageSession {
        let transcriber = VoiceTranscriber(transport: client.voiceTransport, phone: OnDeviceSpeechRecognizer())
        return VoiceMessageSession(transcribe: { job in try await transcriber.transcribe(job) },
                                   prepare: { await transcriber.prepare() })
    }
}

extension AlfonChatViewController {
    var offersVoiceCall: Bool {
        takesFromPhone && !isReadOnly && voiceAgentID != nil && CallAvailability.offered(
            computerOffersToken: computerOffersCallToken == true,
            realIPhone: CallAvailability.realIPhone, enabled: CallAvailability.productionEnabled)
    }

    /// What the computer has said about calling this Fonso since the chat was opened. Nil until both answers are there.
    var computerTakesCalls: Bool? {
        if usesSay == false || computerOffersCallToken == false { return false }
        return usesSay == nil || computerOffersCallToken == nil ? nil : true
    }

    func startVoiceCall() {
        guard offersVoiceCall, voiceSession.phase != .recording, voiceSession.phase != .transcribing,
              callProviderTask == nil, let transport = client.realtimeTransport else { return }
        composerField.resignFirstResponder()
        // A first call asks before iOS asks for the microphone. Only the computer knows whose voice it would use.
        guard !ProviderConsent.current.hasVoiceProvider else { return beginVoiceCall(over: transport) }
        callProviderTask = Task { [weak self] in
            let selection = await CallSelection.preview(over: transport)
            guard let self else { return }
            callProviderTask = nil
            guard viewIfLoaded?.window != nil, !Task.isCancelled else { return }
            // Without an answer the call says why. It doesn't get past its own look at the provider either.
            if let selection { askToCall(selection) } else { beginVoiceCall(over: transport) }
        }
    }

    /// Asks whether this call's provider may hear the person, and calls after the yes.
    private func askToCall(_ selection: CallSelection) {
        guard presentedViewController == nil else { return }
        PaperConfirmationController(ProviderConsent.callQuestion(for: selection), regularForm: MenuScrollPage.confirmationForm) { [weak self] in
            ProviderConsent.current.give(.call(to: selection.provider))
            self?.startVoiceCall()
        }.present(from: self)
    }

    private func beginVoiceCall(over transport: any RealtimeTransport) {
        guard let agentID = voiceAgentID else { return }
        CallCoordinator.shared.start(agentID: agentID, name: agentLabel,
                                     creature: composerIdentityAvatar, avatar: callAvatar, mood: callMood,
                                     transport: transport, computerName: computerName, openPlace: openPlace,
                                     askFor: { [weak self] in self?.askToCall($0) }, from: self)
    }

    /// Asks once per appearance whether the agent's computer offers a call's
    /// key. Only device builds ask: a simulator never calls.
    func refreshCallOffer() {
        guard takesFromPhone, CallAvailability.builtForDevice, callOfferTask == nil, voiceAgentID != nil,
              client.realtimeTransport != nil else { return }
        let client = client
        callOfferTask = Task { [weak self] in
            let offered = await CallAvailability.computerOffersToken(from: client)
            guard let self else { return }
            self.callOfferTask = nil
            self.computerOffersCallToken = offered
            self.onCallOfferChange?()
        }
    }
}

extension AlfonChatViewController {
    /// The agent this chat talks to, as the home screen names it for the
    /// chat's links (`ChatLinkScope.reviewTarget`).
    private var voiceAgentID: String? { linkScope.reviewTarget?.agentID }
}

// MARK: - Voice messages

extension AlfonChatViewController {
    /// Whether holding the creature button records: on a chat that can send,
    /// whose leading control shows the agent's creature.
    var voiceRecordingOffered: Bool {
        !isReadOnly && takesFromPhone && availability.canSend && composerIdentityAvatar != nil
            && commandPalette.picked == nil
    }

    /// Wires the bar to the voice session, which the first hold makes
    /// (`voiceSession`).
    func wireVoiceMessages() {
        composerContainer.onVoiceHold = { [weak self] event in
            guard let self else { return }
            // An answer to a quote most likely has its words in it.
            if event == .began {
                voiceRead = (composer.quoteDocument ?? []).compactMap { if case let .quote(text) = $0 { text } else { nil } }
            }
            voiceSession.handle(event)
        }
        composerContainer.configureVoiceStrip = { [weak self] strip in
            self?.wireVoiceStrip(strip)
        }
        // A recording waits at most a day unsent. A session deletes older
        // ones when it is made, and a chat that never makes one does it here,
        // off the main thread.
        let store = VoiceRecordingStore.shared
        Task.detached(priority: .utility) { store.deleteExpired() }
    }

    func wireVoiceSession(_ session: VoiceMessageSession) {
        session.onStrip = { [weak self] state in
            self?.composerContainer.setVoiceStrip(state)
            let told: RefusalReason? = if case let .failed(_, _, told) = state { told } else { nil }
            self?.voiceReason = told
            // Holding to record closes the names to mention; they may open
            // again once the field is back.
            self?.updateMentions()
        }
        session.onLevel = { [weak self] level in self?.composerContainer.voiceStripIfLoaded?.levelBars.push(level) }
        session.onText = { [weak self] text in self?.insertTranscribedText(text) }
        session.wordList = { [weak self] in self.flatMap { $0.voiceWordList?.spelled(from: $0.voiceRead) } }
        session.agentID = { [weak self] in self?.voiceAgentID }
        // One microphone: nothing is recorded during a call.
        session.startBlocked = { CallCoordinator.shared.isActive }
    }

    private func wireVoiceStrip(_ strip: VoiceComposerStrip) {
        strip.onCancelTranscription = { [weak self] in self?.voiceSession.cancelTranscription() }
        strip.onTryAgain = { [weak self] in self?.voiceSession.retry() }
        strip.onDiscard = { [weak self] in self?.voiceSession.discardFailed() }
        strip.onDismissNotice = { [weak self] in self?.voiceSession.dismissNotice() }
        strip.onOpenSettings = { [weak self] in
            self?.voiceSession.dismissNotice()
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
    }

    /// Fetches the agent's word list when the chat opens, so a recording
    /// never waits on it. An unchanged list costs one small reply.
    func refreshVoiceWordList() {
        guard voiceWordListTask == nil, voiceRecordingOffered,
              let agentID = voiceAgentID, let transport = client.voiceTransport else { return }
        voiceWordListTask = Task { [weak self] in
            let list = await VoiceWordListCache.shared.refresh(agentID: agentID, over: transport)
            guard let self else { return }
            self.voiceWordList = list
            self.voiceWordListTask = nil
        }
    }

    /// Puts transcribed text at the caret, keeping an existing draft with a
    /// space between, for the person to check and send.
    fileprivate func insertTranscribedText(_ text: String) {
        guard commandPalette.picked == nil else { return }
        let current = composerField.text ?? ""
        let length = (current as NSString).length
        let caret = composerField.isFirstResponder ? min(composerField.selectedRange.location, length) : length
        let placed = VoiceDraftSpans.insertion(of: text, into: current, at: caret)
        let inserted = (placed.draft as NSString).length - length
        guard inserted > 0 else { return }
        let words = (placed.draft as NSString).substring(with: NSRange(location: caret, length: inserted))
        composerField.textStorage.replaceCharacters(
            in: NSRange(location: caret, length: 0),
            with: NSAttributedString(string: words, attributes: composerField.typingAttributes))
        voiceSpans.edited(range: NSRange(location: caret, length: 0), replacementLength: inserted)
        voiceSpans.markSpoken(placed.range)
        composerField.selectedRange = NSRange(location: caret + inserted, length: 0)
        textViewDidChange(composerField)
    }

    #if DEBUG
    /// Places transcribed text as a finished recording does; for tests.
    func insertTranscribedTextForTesting(_ text: String) { insertTranscribedText(text) }
    /// The field's text in each transcribed span; for tests.
    var spokenTextForTesting: [String] {
        let field = composerField.textStorage.string as NSString
        return voiceSpans.spans.filter { NSMaxRange($0) <= field.length }.map { field.substring(with: $0) }
    }
    #endif

    /// After any change to the field: once no transcribed words are left in
    /// it, the recordings they came from are deleted.
    func voiceTextChanged() {
        guard !isPickingMention, !voiceSession.heldRecordings.isEmpty || !voiceSpans.isEmpty else { return }
        if !voiceSpans.holdsSpokenWords(in: composerField.textStorage.string) {
            voiceSpans.reset()
            voiceSession.textDiscarded()
        }
    }
}
