import UIKit

/// The recorder as the voice session drives it, so the session's rules can be
/// tested without a microphone.
@MainActor
protocol VoiceRecorderControlling: AnyObject {
    func start(in store: VoiceRecordingStore) throws -> VoiceRecording
    func level() -> CGFloat
    @discardableResult func stop() -> VoiceRecording?
}

extension VoiceRecorder: VoiceRecorderControlling {}

/// One chat's voice messages: the hold on the creature button, the recording,
/// turning it into text, and what happens to the audio afterwards.
///
/// The text goes into the message field for the person to check; nothing is
/// sent from here. The recording is deleted once the text made from it is
/// sent, once that text is discarded, or after 24 hours unsent
/// (`VoiceRecordingStore`).
@MainActor
final class VoiceMessageSession {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case failed(VoiceTranscriptionFailure)
        /// The system ended the recording. It waits for the person.
        case stopped
        case notice(String)
    }

    enum Haptic: Equatable { case start, stop }

    private(set) var phase: Phase = .idle {
        didSet {
            if usesMicrophone { microphoneUse?.started(self) }
            publishStrip()
        }
    }
    var usesMicrophone: Bool { phase == .recording || phase == .transcribing }
    var isSendBox = false
    private(set) var machine = VoiceHoldMachine()
    /// The recording waiting for text: being transcribed, failed and kept for
    /// Try again, or stopped and kept for Use it.
    private(set) var pendingRecording: VoiceRecording?
    private var pendingJob: VoiceTranscriber.Job?
    /// Recordings whose text is in the message field now.
    private(set) var heldRecordings: [VoiceRecording] = []

    /// Shows a strip state in the message bar.
    var onStrip: ((VoiceStripState) -> Void)?
    /// Places finished text in the message field.
    var onText: ((String) -> Void)?
    var agentID: () -> String? = { nil }
    /// The agent's word list, when it has arrived.
    var wordList: () -> VoiceWordList? = { nil }
    /// True while something else holds the microphone (a call), so
    /// a hold records nothing.
    var startBlocked: () -> Bool = { false }

    private let store: VoiceRecordingStore
    private let microphoneUse: VoiceMicrophoneUse?
    private let recorder: any VoiceRecorderControlling
    private let transcribe: @MainActor (VoiceTranscriber.Job) async throws -> String
    /// Called once when a recording begins.
    private let prepare: @MainActor () async -> Void
    private let now: @MainActor () -> TimeInterval
    private let microphone: @MainActor () -> VoicePermissions.State
    private let requestMicrophone: @MainActor () async -> Bool
    private let haptic: @MainActor (Haptic) -> Void

    private var meterTimer: Timer?
    private var recordingStartedAt: TimeInterval = 0
    private var recordingAgentID: String?
    private var transcription: Task<Void, Never>?
    /// The transcription `close()` cancelled, which may still be ending when
    /// the person presses Try again.
    private var closedTranscription: Task<Void, Never>?
    /// How long Try again waits for `closedTranscription` to end. One that
    /// ignores its cancellation must not hold Try again back for good.
    private static let closedTranscriptionLimit: Duration = .seconds(3)

    init(
        store: VoiceRecordingStore = .shared,
        recorder: (any VoiceRecorderControlling)? = nil,
        transcribe: @escaping @MainActor (VoiceTranscriber.Job) async throws -> String,
        prepare: @escaping @MainActor () async -> Void = {},
        now: @escaping @MainActor () -> TimeInterval = VoiceMessageSession.mediaTime,
        microphone: @escaping @MainActor () -> VoicePermissions.State = VoiceMessageSession.microphoneState,
        requestMicrophone: (@MainActor () async -> Bool)? = nil,
        haptic: @escaping @MainActor (Haptic) -> Void = VoiceMessageSession.playHaptic,
        microphoneUse: VoiceMicrophoneUse? = nil
    ) {
        self.store = store
        self.recorder = recorder ?? VoiceRecorder()
        self.microphoneUse = microphoneUse ?? (recorder == nil ? .shared : nil)
        self.transcribe = transcribe
        self.prepare = prepare
        self.now = now
        self.microphone = microphone
        self.requestMicrophone = requestMicrophone ?? { await VoicePermissions.requestMicrophone() }
        self.haptic = haptic
        store.deleteExpired()
    }

    /// The page is gone, and Try again and Discard went with it, so nobody
    /// can reach a recording that still has no text. A recording whose text
    /// is in the draft stays: that draft can outlive the page.
    isolated deinit {
        transcription?.cancel()
        discardPending()
    }

    nonisolated static func mediaTime() -> TimeInterval { CACurrentMediaTime() }
    nonisolated static func microphoneState() -> VoicePermissions.State { VoicePermissions.microphone }

    static func playHaptic(_ haptic: Haptic) {
        Haptics.play(haptic == .start ? .medium : .light)
    }

    // MARK: The hold

    func handle(_ event: VoiceHoldEvent) {
        switch event {
        case .began: holdBegan()
        case let .moved(point, bounds):
            if case let .cancelArmed(armed) = machine.moved(to: point, buttonBounds: bounds) {
                Haptics.play(.medium)
                publishRecording(cancelArmed: armed)
            }
        case let .ended(point, bounds):
            finish(machine.ended(at: now(), point: point, buttonBounds: bounds))
        case .interrupted:
            finish(machine.interrupted(at: now()))
        }
    }

    private func holdBegan() {
        switch phase {
        // What was said before waits for an answer, and a new recording would
        // take its place.
        case .transcribing, .recording, .stopped: return
        case .failed, .notice, .idle: break
        }
        if startBlocked() || microphoneUse?.blocks(self) == true { return }
        switch microphone() {
        case .denied:
            phase = .notice(VoicePermissions.microphoneSentence)
            return
        case .undetermined:
            // iOS's own question takes the touch; this hold records nothing.
            Task { [weak self] in
                guard let self else { return }
                if await self.requestMicrophone() == false {
                    self.phase = .notice(VoicePermissions.microphoneSentence)
                }
            }
            return
        case .granted:
            break
        }
        // A failed recording kept for Try again gives way to the new one.
        if case .failed = phase { discardPending() }
        guard machine.began(at: now()) == .start else { return }
        do {
            _ = try recorder.start(in: store)
        } catch {
            _ = machine.interrupted(at: now())
            phase = .failed(VoiceTranscriptionFailure(code: "recorder_unavailable"))
            return
        }
        recordingStartedAt = now()
        recordingAgentID = agentID()
        haptic(.start)
        phase = .recording
        startMeter()
        Task { [prepare] in await prepare() }
    }

    private func finish(_ effect: VoiceHoldMachine.Effect) {
        switch effect {
        case .none, .start, .cancelArmed:
            return
        case let .finish(duration), let .keep(duration):
            let agentID = recordingAgentID
            recordingAgentID = nil
            stopMeter()
            haptic(.stop)
            guard let recording = recorder.stop() else { phase = .idle; return }
            pendingRecording = recording
            pendingJob = VoiceTranscriber.Job(recording: recording, durationMs: Int((duration * 1000).rounded()),
                clientJobID: VoiceTranscriber.newClientJobID(), agentID: agentID, wordList: wordList())
            if case .keep = effect { phase = .stopped } else { startTranscription() }
        case .cancel, .dropShort:
            recordingAgentID = nil
            stopMeter()
            if effect == .cancel { haptic(.stop) }
            if let recording = recorder.stop() { store.delete(recording) }
            phase = .idle
        }
    }

    // MARK: Transcription

    private func startTranscription() {
        guard var job = pendingJob else { return }
        job.livePrivacy = { @MainActor [weak self] in self?.wordList()?.privacy ?? .localOnly }
        phase = .transcribing
        let closed = closedTranscription
        closedTranscription = nil
        transcription = Task { [weak self, transcribe] in
            do {
                if let closed {
                    await Self.waitForEnd(of: closed, atMost: Self.closedTranscriptionLimit)
                    try Task.checkCancellation()
                }
                let text = try await transcribe(job)
                guard let self, !Task.isCancelled else { return }
                self.transcription = nil
                self.pendingRecording = nil
                self.pendingJob = nil
                self.store.gotText(job.recording)
                self.heldRecordings.append(job.recording)
                self.phase = .idle
                self.onText?(text)
            } catch {
                guard let self, !Task.isCancelled, !error.isCancellation else { return }
                self.transcription = nil
                self.phase = .failed(Self.failure(from: error))
            }
        }
    }

    /// Waits for `closed` to end, but never longer than `limit`. Being
    /// cancelled doesn't end the wait early: a second close and Try again
    /// would then start beside a transcription that is still ending.
    private static func waitForEnd(of closed: Task<Void, Never>, atMost limit: Duration) async {
        let (ended, signal) = AsyncStream.makeStream(of: Void.self)
        Task {
            await closed.value
            signal.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            signal.finish()
        }
        await Task { for await _ in ended {} }.value
        timeout.cancel()
    }

    static func failure(from error: any Error) -> VoiceTranscriptionFailure {
        if let failure = error as? VoiceTranscriptionFailure { return failure }
        if let refusal = VoiceTranscriber.refusal(from: error) {
            return VoiceTranscriptionFailure(code: refusal.code, hasApprovalCard: refusal.cardID != nil, told: refusal.told)
        }
        return VoiceTranscriptionFailure(code: "transport")
    }

    /// Cancel while the recording is being turned into text: the recording
    /// is thrown away and the field comes back as it was.
    func cancelTranscription() {
        transcription?.cancel()
        transcription = nil
        discardPending()
        phase = .idle
    }

    /// Try again after a failure, with the same recording, or Use it after a
    /// recording that the system ended.
    func retry() {
        switch phase {
        case .failed, .stopped: break
        default: return
        }
        guard pendingRecording != nil else { return }
        guard microphoneUse?.blocks(self) != true, !isSendBox || !startBlocked() else { return }
        startTranscription()
    }

    /// Discard after a failure or an interruption: the recording is deleted.
    func discardFailed() {
        discardPending()
        phase = .idle
    }

    func dismissNotice() {
        if case .notice = phase { phase = .idle }
    }

    private func discardPending() {
        if let pendingRecording { store.delete(pendingRecording) }
        pendingRecording = nil
        pendingJob = nil
        // Only Try again with this recording has to wait for it.
        closedTranscription = nil
    }

    // MARK: After the text

    /// The message holding the transcribed text was accepted into the outbox.
    func textSent() {
        deleteHeld()
    }

    /// The transcribed text left the field without being sent: deleted by
    /// hand, or the draft was cleared.
    func textDiscarded() {
        deleteHeld()
    }

    private func deleteHeld() {
        for recording in heldRecordings { store.delete(recording) }
        heldRecordings = []
    }

    /// The person left the screen: stop anything running. The home screen
    /// shows the same chat page again when they return, so a recording that
    /// was being turned into text is kept, and the strip offers Try again.
    /// That also lets go of the microphone for other screens.
    func close() {
        if machine.isRecording { finish(machine.interrupted(at: now())) }
        if let transcription {
            transcription.cancel()
            closedTranscription = transcription
        }
        transcription = nil
        stopMeter()
        if phase == .transcribing { phase = .failed(VoiceTranscriptionFailure(code: "closed")) }
    }

    // MARK: Strip

    private func publishStrip() {
        switch phase {
        case .idle: onStrip?(.hidden)
        case .recording: publishRecording(cancelArmed: machine.isCancelArmed)
        case .transcribing: onStrip?(.transcribing)
        case let .failed(failure): onStrip?(VoiceFailureWording.strip(for: failure))
        case .stopped: onStrip?(.stopped)
        case let .notice(sentence): onStrip?(.notice(sentence: sentence))
        }
    }

    private func publishRecording(cancelArmed: Bool) {
        guard phase == .recording else { return }
        onStrip?(.recording(elapsed: now() - recordingStartedAt, cancelArmed: cancelArmed))
    }

    /// Called with each level reading while recording, for the live line.
    var onLevel: ((CGFloat) -> Void)?

    private func startMeter() {
        meterTimer?.invalidate()
        // Ten readings a second: each becomes a bar that slides left.
        let timer = Timer(timeInterval: 1.0 / 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .recording else { return }
                self.onLevel?(self.recorder.level())
                self.publishRecording(cancelArmed: self.machine.isCancelArmed)
                if self.now() - self.recordingStartedAt >= VoiceRecorder.maximumDuration {
                    self.finish(self.machine.ended(
                        at: self.now(), point: .zero, buttonBounds: CGRect(x: -1, y: -1, width: 2, height: 2)))
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func stopMeter() {
        meterTimer?.invalidate()
        meterTimer = nil
    }
}
