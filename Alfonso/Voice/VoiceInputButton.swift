import UIKit

/// A hold-to-record microphone bound to one field. The field's normal change
/// handler receives the finished text, just as it receives an edit by hand.
@MainActor
final class VoiceInputButton: UIButton {
    static let size: CGFloat = 44

    #if DEBUG
    struct TestInput {
        let available: Bool
        let makeSession: @MainActor () -> VoiceMessageSession
    }
    @TaskLocal static var testInput: (@MainActor @Sendable () -> TestInput)?
    #endif

    private weak var field: UITextView?
    private var canSend = false
    private var available = false
    private var availabilityTask: Task<Void, Never>?
    private var wordListTask: Task<Void, Never>?
    private var wordList: VoiceWordList?
    private var makeSession: () -> VoiceMessageSession
    private var session: VoiceMessageSession?
    private let strip = VoiceComposerStrip()
    private var savedFieldAlpha: CGFloat?
    private var spans = VoiceDraftSpans()
    private var trackedText: String?
    /// What the person reads beside this field, asked for when a recording begins. Never what somebody has written into it.
    var visibleWords: () -> [String] = { [] }
    private var read: [String] = []
    var onVisibilityChange: (() -> Void)?
    var onTextInserted: ((VoiceMessageSession) -> Void)?
    var acceptsTranscription: () -> Bool = { true }
    /// Called once a hold's recording has ended, however it ended: kept,
    /// cancelled, or taken away by the system.
    var onHoldEnded: (() -> Void)?

    /// Whether a finger is holding the button and recording now. A screen
    /// must not take the button out of the window meanwhile: iOS cancels the
    /// finger's touch then, and the recording stops though the finger never
    /// moved.
    var isHolding: Bool { session?.phase == .recording }

    init(field: UITextView, transport: (any VoiceMediaTransport)?, agentID: String? = nil) {
        self.field = field
        let phone = OnDeviceSpeechRecognizer()
        makeSession = {
            let transcriber = VoiceTranscriber(transport: transport, phone: phone)
            let session = VoiceMessageSession(transcribe: { try await transcriber.transcribe($0) }, prepare: { await transcriber.prepare() })
            session.agentID = { agentID }
            return session
        }
        super.init(frame: .zero)
        var style = UIButton.Configuration.plain()
        style.image = UIImage(systemName: "mic", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        style.baseForegroundColor = AgentPagePalette.UIColors.ink
        style.contentInsets = .zero
        configuration = style
        accessibilityLabel = String(localized: .Voice.voiceRecordButton)
        accessibilityHint = String(localized: .Voice.voiceRecordButtonHint)
        accessibilityIdentifier = "voice-input-button"
        isHidden = true

        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(holdChanged))
        gesture.minimumPressDuration = ScreenComposerContainer.voiceHoldDelay
        gesture.allowableMovement = .greatestFiniteMagnitude
        addGestureRecognizer(gesture)
        NotificationCenter.default.addObserver(self, selector: #selector(fieldEditNotification(_:)),
            name: UITextView.textDidChangeNotification, object: field)
        NotificationCenter.default.addObserver(self, selector: #selector(backgroundNotification(_:)),
            name: UIApplication.didEnterBackgroundNotification, object: nil)

        #if DEBUG
        if let input = Self.testInput?() {
            makeSession = input.makeSession
            available = input.available
            return
        }
        #endif
        guard AppStores.current.reachesOutside else { return }
        available = phone.supportsOnDevice
        if !available, let transport {
            availabilityTask = Task { [weak self] in
                let offered = await transport.voiceOperationAvailable(VoiceWire.Method.select)
                guard let self, !Task.isCancelled else { return }
                available = offered
                updateVisibility()
            }
        }
        if let agentID, let transport {
            wordListTask = Task { [weak self] in
                let cached = await VoiceWordListCache.shared.list(for: agentID)
                guard !Task.isCancelled else { return }
                self?.wordList = cached
                let refreshed = await VoiceWordListCache.shared.refresh(agentID: agentID, over: transport)
                if !Task.isCancelled { self?.wordList = refreshed }
            }
        }
        _ = Self.expireRecordings
    }

    private static let expireRecordings = Task.detached(priority: .utility) { VoiceRecordingStore.shared.deleteExpired() }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    isolated deinit {
        availabilityTask?.cancel()
        wordListTask?.cancel()
        if session?.phase == .transcribing { session?.cancelTranscription() }
        session?.close()
        removeStrip()
    }

    override var intrinsicContentSize: CGSize { CGSize(width: Self.size, height: Self.size) }
    override func sizeThatFits(_ size: CGSize) -> CGSize { isHidden ? .zero : intrinsicContentSize }

    /// `canSend` says whether the box can send at all, and shows or hides the
    /// button. `busy`, a send in flight, only dims it and refuses a new hold,
    /// so the row around it keeps its layout while the send runs.
    func setCanSend(_ canSend: Bool, busy: Bool = false) {
        self.canSend = canSend
        isEnabled = !busy
        updateVisibility()
    }

    private func updateVisibility() {
        let hidden = !canSend || !available
        guard hidden != isHidden else { return }
        if hidden { interruptHold() }
        isHidden = hidden
        onVisibilityChange?()
    }

    private func activeSession() -> VoiceMessageSession {
        if let session { return session }
        let session = makeSession()
        session.isSendBox = true
        session.startBlocked = { CallCoordinator.shared.isActive }
        session.wordList = { [weak self] in self.flatMap { $0.wordList?.spelled(from: $0.read) } }
        session.onText = { [weak self] in self?.insert($0) }
        session.onStrip = { [weak self] in self?.showStrip($0) }
        session.onLevel = { [weak self] in self?.strip.levelBars.push($0) }
        strip.onCancelTranscription = { [weak session] in session?.cancelTranscription() }
        strip.onTryAgain = { [weak session] in session?.retry() }
        strip.onDiscard = { [weak session] in session?.discardFailed() }
        strip.onDismissNotice = { [weak session] in session?.dismissNotice() }
        strip.onOpenSettings = { [weak session] in
            session?.dismissNotice()
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
        self.session = session
        return session
    }

    @objc private func holdChanged(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began: handle(.began)
        case .changed: handle(.moved(point, bounds))
        case .ended: handle(.ended(point, bounds))
        case .cancelled, .failed: interruptHold()
        default: break
        }
    }

    func handle(_ event: VoiceHoldEvent) {
        if event == .began {
            guard !isHidden, isEnabled, let field, field.isEditable else { return }
            read = visibleWords()
            activeSession().handle(event)
        } else {
            session?.handle(event)
        }
    }

    private func interruptHold() { session?.handle(.interrupted) }

    @objc private func backgroundNotification(_ notification: Notification) { interruptHold() }

    @objc private func fieldEditNotification(_ notification: Notification) { fieldDidChange() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        interruptHold()
        // Rebuilding an action row can reattach the button in the same turn.
        // Cancel only if the button remains detached from the window.
        Task { [weak self] in
            guard let self, window == nil, session?.phase == .transcribing else { return }
            session?.cancelTranscription()
        }
    }

    private func showStrip(_ state: VoiceStripState) {
        let holdEnded = Self.isRecording(strip.state) && !Self.isRecording(state)
        strip.apply(state)
        defer { if holdEnded { onHoldEnded?() } }
        if case .hidden = state { removeStrip(); return }
        guard let field, let host = field.superview else { return }
        if strip.superview !== host {
            savedFieldAlpha = field.alpha
            field.alpha = 0
            strip.levelBars.setLevels([])
            strip.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(strip)
            NSLayoutConstraint.activate([
                strip.leadingAnchor.constraint(equalTo: field.leadingAnchor),
                strip.trailingAnchor.constraint(equalTo: field.trailingAnchor),
                strip.centerYAnchor.constraint(equalTo: field.centerYAnchor),
                strip.bottomAnchor.constraint(greaterThanOrEqualTo: strip.topAnchor, constant: 36),
            ])
        }
    }

    private static func isRecording(_ state: VoiceStripState) -> Bool {
        if case .recording = state { return true }
        return false
    }

    private func removeStrip() {
        strip.removeFromSuperview()
        if let savedFieldAlpha { field?.alpha = savedFieldAlpha }
        savedFieldAlpha = nil
    }

    private func insert(_ text: String) {
        guard acceptsTranscription(), let field, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            session?.textDiscarded()
            return
        }
        let current = field.textStorage.string
        let length = field.textStorage.length
        let caret = field.isFirstResponder ? min(field.selectedRange.location, length) : length
        let placement = VoiceDraftSpans.insertion(of: text, into: current, at: caret)
        let newText = placement.draft as NSString
        let added = newText.length - length
        let range = NSRange(location: caret, length: 0)
        let words = newText.substring(with: NSRange(location: caret, length: added))
        spans.edited(range: range, replacementLength: added)
        spans.markSpoken(placement.range)
        trackedText = placement.draft
        field.textStorage.replaceCharacters(in: range, with: NSAttributedString(string: words, attributes: field.typingAttributes))
        field.selectedRange = NSRange(location: caret + added, length: 0)
        field.delegate?.textViewDidChange?(field)
        if let session { onTextInserted?(session) }
    }

    /// Also used when a screen restores or replaces a draft programmatically.
    func fieldDidChange() {
        guard let field, let previous = trackedText else { return }
        let text = field.textStorage.string
        guard text != previous else { return }
        let before = Array(previous.utf16), after = Array(text.utf16)
        let prefix = zip(before, after).prefix(while: { $0.0 == $0.1 }).count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
            .prefix(while: { $0.0 == $0.1 }).count
        spans.edited(range: NSRange(location: prefix, length: before.count - prefix - suffix),
            replacementLength: after.count - prefix - suffix)
        if spans.holdsSpokenWords(in: text) { trackedText = text }
        else { textDiscarded() }
    }

    func textSent() {
        endPendingInput()
        session?.textSent()
    }

    func textDiscarded() {
        endPendingInput()
        session?.textDiscarded()
    }

    private func endPendingInput() {
        trackedText = nil
        spans.reset()
        guard let session else { return }
        switch session.phase {
        case .recording:
            session.handle(.interrupted)
            session.discardFailed()
        case .transcribing: session.cancelTranscription()
        case .failed, .stopped: session.discardFailed()
        case .notice: session.dismissNotice()
        case .idle: break
        }
    }

    #if DEBUG
    var fieldForTesting: UITextView? { field }
    var stripForTesting: VoiceComposerStrip { strip }
    #endif
}

/// Keeps the microphone outside the text when a form has one shared Send
/// action below several editors.
final class VoiceInputEditorRow: UIView {
    private let editor: UIView
    private let voice: VoiceInputButton
    private let editorHeight: (CGFloat) -> CGFloat

    init(editor: UIView, voice: VoiceInputButton, editorHeight: @escaping (CGFloat) -> CGFloat) {
        self.editor = editor
        self.voice = voice
        self.editorHeight = editorHeight
        super.init(frame: .zero)
        addSubview(editor)
        addSubview(voice)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private var accessoryWidth: CGFloat { voice.isHidden ? 0 : VoiceInputButton.size }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: max(accessoryWidth, editorHeight(max(1, size.width - accessoryWidth))))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(1, bounds.width - accessoryWidth)
        let height = min(bounds.height, editorHeight(width))
        editor.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: width, height: height)
        voice.frame = CGRect(x: width, y: 0, width: accessoryWidth, height: accessoryWidth)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Name suggestions can extend above the editor's card.
        super.point(inside: point, with: event) || editor.point(inside: editor.convert(point, from: self), with: event)
    }
}
