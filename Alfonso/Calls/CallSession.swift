import Foundation
import UIKit

/// A single call attempt: the head-reader lease, the route, the phase and what
/// the screen shows. The route decides which companion runs the call itself.
@MainActor
final class CallSession {
    enum Phase: Equatable { case idle, connecting, live, ended, failed, unavailable, microphoneDenied }
    /// Why the agent could not take the call. Each shows the existing
    /// unavailable line; only a front refusal's reason chooses among them.
    enum UnavailableCause: Equatable {
        /// The computer's front refused, with its `detail.reason` exactly as sent.
        case front(reason: String?)
        /// The computer refused the Gemini or GPT-Live protocol the phone offered.
        case protocolUnsupported
        /// The route chose Gemini or GPT-Live, but this build has no capability
        /// for it on the computer.
        case capabilityMissing
        /// The route's engine is one the phone cannot call.
        case unsupportedSelection
    }

    private(set) var phase: Phase = .idle
    private(set) var serviceCause: VoiceServiceCause?
    /// The computer's own reason why the call couldn't start. The screen only says it; the phase and the causes here come from the
    /// refusal's code.
    private(set) var told: RefusalReason?
    /// The `detail.reason` of the refusal that made the agent unavailable,
    /// such as `fork_refused`, so the screen can say what the person can do.
    private(set) var unavailableReason: String?
    private(set) var unavailableCause: UnavailableCause?
    /// What the computer chose, when the person hasn't agreed to that provider. The call ended before the phone asked for a token.
    private(set) var selectionToAskFor: CallSelection?
    /// Whether this attempt runs on Gemini; the screen's end line depends on it.
    private(set) var isGemini = false
    /// Whether this attempt runs on GPT-Live.
    private(set) var isGPTLive = false
    private(set) var caption = CallCaption()
    private(set) var status: CallWatchEvent = .started
    private(set) var elapsed: TimeInterval = 0
    private(set) var muted = false
    var onChange: (() -> Void)?
    var onRemoteSpeakingLevel: ((Float) -> Void)?
    var onConfirmed: (() -> Void)?
    var onFinished: (() -> Void)?

    private let transport: any RealtimeTransport
    private let select: @Sendable () async throws -> CallSelection
    private let mayHear: @MainActor (VoiceProvider) -> Bool
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @MainActor () -> TimeInterval
    private let microphone: @MainActor () async -> Bool
    private let newID: @MainActor () -> String
    private let gemini: (any GeminiCallCapability)?
    private let geminiEnvironment: @MainActor () -> GeminiCallEnvironment
    private let gptLive: (any GPTLiveCallCapability)?
    private let gptLiveEnvironment: @MainActor () -> GPTLiveCallEnvironment
    private(set) var companion: GeminiCallCompanion?
    private(set) var gptLiveCall: GPTLiveCallCompanion?
    private var callID: String?
    private var mayHaveLease = false
    private var audioStarted = false
    private var starting: Task<Void, Never>?
    private var renewing: Task<Void, Never>?
    private var leaseDeadline: Task<Void, Never>?
    private var leaseDeadlineAt: TimeInterval?
    private var metering: Task<Void, Never>?
    private(set) var cleanup: Task<Void, Never>?
    private var beganAt: TimeInterval = 0
    private var agentHeardAt: TimeInterval?

    init(
        transport: any RealtimeTransport,
        select: (@Sendable () async throws -> CallSelection)? = nil,
        mayHear: @escaping @MainActor (VoiceProvider) -> Bool = { _ in true },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @MainActor () -> TimeInterval = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 },
        microphone: @escaping @MainActor () async -> Bool = {
            await VoicePermissions.requestMicrophone()
        },
        newID: @escaping @MainActor () -> String = { "phone-call-\(UUID().uuidString.lowercased())" },
        gemini: (any GeminiCallCapability)? = nil,
        geminiEnvironment: @escaping @MainActor () -> GeminiCallEnvironment = { .production() },
        gptLive: (any GPTLiveCallCapability)? = nil,
        gptLiveEnvironment: @escaping @MainActor () -> GPTLiveCallEnvironment = { .production() }
    ) {
        self.transport = transport
        self.select = select ?? { try await CallSelection.select(over: transport) }
        self.mayHear = mayHear
        self.sleep = sleep
        self.now = now
        self.microphone = microphone
        self.newID = newID
        self.gemini = gemini
        self.geminiEnvironment = geminiEnvironment
        self.gptLive = gptLive
        self.gptLiveEnvironment = gptLiveEnvironment
    }

    /// Whether this call can offer the camera now: a live Gemini call, or a
    /// live GPT-Live call whose vendor accepted video from the phone.
    var offersCamera: Bool { phase == .live && (isGemini || gptLiveCall?.offersVideo == true) }

    /// Where the camera sends on a GPT-Live call, only while it may send.
    var gptLiveVideoSink: (any CallVideoSink)? { phase == .live ? gptLiveCall?.videoSink : nil }

    func start(agentID: String) {
        guard phase != .connecting, phase != .live else { return }
        let previousCleanup = cleanup
        phase = .connecting
        unavailableReason = nil
        unavailableCause = nil
        serviceCause = nil
        told = nil
        selectionToAskFor = nil
        callID = nil
        isGemini = false
        isGPTLive = false
        companion = nil
        gptLiveCall = nil
        agentHeardAt = nil
        caption = CallCaption()
        status = .started
        elapsed = 0
        muted = false
        audioStarted = false
        onChange?()
        starting = Task { [weak self] in
            await previousCleanup?.value
            guard let self, !Task.isCancelled else { return }
            let id = self.newID()
            self.callID = id
            do {
                guard await self.microphone() else {
                    self.finish(failed: true, microphoneDenied: true, agentID: agentID)
                    return
                }
                try Task.checkCancellation()
                self.mayHaveLease = true
                let lease: Data
                let requestedAt = self.now()
                do {
                    lease = try await VoiceTranscriber.trackedCall(
                        CallWire.grant, CallWire.leaseParams(agentID: agentID, callID: id), over: self.transport)
                } catch {
                    if RealtimeRefusal.from(error) != nil { self.mayHaveLease = false }
                    throw error
                }
                _ = try CallWire.lease(lease, agentID: agentID, callID: id)
                try Task.checkCancellation()
                guard self.leaseGranted(agentID: agentID, requestedAt: requestedAt) else { return }
                self.renew(agentID: agentID, callID: id, firstRequest: requestedAt)
                let selection = try await self.select()
                try Task.checkCancellation()
                guard self.leaseIsCurrent(agentID: agentID) else { return }
                // The computer's voice can have changed since the person agreed.
                guard self.mayHear(selection.provider) else {
                    self.selectionToAskFor = selection
                    self.finish(failed: false, agentID: agentID)
                    return
                }
                // A route this build cannot serve is turned away before any
                // token is asked for.
                switch selection.route {
                case .gemini:
                    guard let capability = self.gemini else { throw CallSessionUnavailable(cause: .capabilityMissing) }
                    await self.startGemini(agentID: agentID, callID: id, selection: selection, capability: capability)
                case .gptLive:
                    guard let capability = self.gptLive else { throw CallSessionUnavailable(cause: .capabilityMissing) }
                    await self.startGPTLive(agentID: agentID, callID: id, selection: selection, capability: capability)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let unavailable = error as? CallSessionUnavailable {
                    self.unavailableCause = unavailable.cause
                    self.finish(failed: true, unavailable: true, agentID: agentID)
                    return
                }
                if (error as? CallSelectionError) == .unsupported {
                    self.unavailableCause = .unsupportedSelection
                    self.finish(failed: true, unavailable: true, agentID: agentID)
                    return
                }
                let refusal = RealtimeRefusal.from(error)
                self.serviceCause = refusal?.serviceCause
                self.told = refusal?.told
                let unavailable = refusal?.code == "front_unavailable"
                    || refusal?.code == "voice_front_unavailable"
                    || refusal?.code == "no_route"
                if unavailable {
                    self.unavailableReason = refusal?.reason
                    self.unavailableCause = .front(reason: refusal?.reason)
                }
                self.finish(failed: true, unavailable: unavailable, agentID: agentID)
            }
        }
    }

    /// Runs a Gemini attempt to the computer's confirmation. The companion
    /// owns the token, the vendor peer and every Gemini write; this session
    /// keeps the lease, the phase and the screen's state.
    private func startGemini(agentID: String, callID: String, selection: CallSelection,
                             capability: any GeminiCallCapability) async {
        isGemini = true
        let companion = GeminiCallCompanion(callID: callID, agentID: agentID, decisionID: selection.decisionID,
                                            model: selection.model, capability: capability,
                                            environment: geminiEnvironment())
        self.companion = companion
        companion.setMuted(muted)
        companion.onCaptionEvent = { [weak self] event in
            guard let self, self.caption.apply(gemini: event) else { return }
            self.onChange?()
        }
        companion.onPeerReplaced = { [weak self] in
            guard let self, self.caption.replaceGeminiPeer() else { return }
            self.onChange?()
        }
        companion.onAskOutstandingChange = { [weak self] outstanding in
            // Only an outstanding ask shows a status; a hand-off never does.
            self?.status = outstanding ? .lookingUp : .started
            self?.onChange?()
        }
        companion.onAudioStarted = { [weak self] in
            guard let self, self.phase == .live else { return }
            self.audioStarted = true
        }
        companion.onEnded = { [weak self] end in self?.geminiEnded(end, agentID: agentID) }
        companion.onCauseAfterEnd = { [weak self] cause in self?.showCauseAfterEnding(cause, callID: callID) }
        onChange?()
        switch await companion.start() {
        case .success:
            guard self.companion === companion, !Task.isCancelled, leaseIsCurrent(agentID: agentID) else { return }
            phase = .live
            beganAt = now()
            meterGemini(companion)
            onConfirmed?()
            onChange?()
        case let .failure(failure):
            guard self.companion === companion else { return }
            if case let .refused(refusal) = failure { told = refusal.told }
            switch failure {
            case .ended:
                return
            case let .refused(refusal) where refusal.serviceCause != nil:
                serviceCause = refusal.serviceCause
                finish(failed: true, agentID: agentID)
            case let .refused(refusal) where refusal.code == "front_unavailable":
                unavailableReason = refusal.reason
                unavailableCause = .front(reason: refusal.reason)
                finish(failed: true, unavailable: true, agentID: agentID)
            case let .refused(refusal) where refusal.code == "protocol_unsupported":
                unavailableCause = .protocolUnsupported
                finish(failed: true, unavailable: true, agentID: agentID)
            case .refused, .unreachable, .failed:
                finish(failed: true, agentID: agentID)
            }
        }
    }

    /// Runs a GPT-Live attempt to the vendor's own start. The companion owns
    /// the offer, the peer, the computer's watch, the time limits and the end
    /// report, while this session keeps the lease, the phase and the meter.
    private func startGPTLive(agentID: String, callID: String, selection: CallSelection,
                              capability: any GPTLiveCallCapability) async {
        isGPTLive = true
        let call = GPTLiveCallCompanion(callID: callID, agentID: agentID, decisionID: selection.decisionID,
                                        capability: capability, environment: gptLiveEnvironment(),
                                        leaseRemaining: { [weak self] in self?.leaseRemaining })
        gptLiveCall = call
        call.setMuted(muted)
        call.onTranscript = { [weak self] speaker, delta in
            guard let self else { return }
            self.caption.append(gptLive: delta, from: speaker)
            self.onChange?()
        }
        call.onWatchStatus = { [weak self] status in
            self?.status = status
            self?.onChange?()
        }
        call.onVideoChange = { [weak self] in self?.onChange?() }
        call.onEnded = { [weak self, weak call] end in
            guard let self, let call, self.gptLiveCall === call else { return }
            if case let .computer(cause, told) = end {
                self.serviceCause = cause
                self.told = told
            }
            let failed = !call.isConnected || (self.phase == .connecting && self.serviceCause == .catalogWithdrawn)
            self.finish(failed: failed, agentID: agentID)
        }
        call.onCauseAfterEnd = { [weak self] cause in
            self?.showCauseAfterEnding(cause, callID: callID)
        }
        onChange?()
        switch await call.start() {
        case .success:
            guard gptLiveCall === call, !Task.isCancelled, leaseIsCurrent(agentID: agentID) else { return }
            phase = .live
            beganAt = now()
            meterGPTLive(call)
            onConfirmed?()
            onChange?()
        case let .failure(failure):
            guard gptLiveCall === call else { return }
            if case let .refused(refusal) = failure { told = refusal.told }
            switch failure {
            case .ended:
                return
            case let .refused(refusal) where refusal.serviceCause != nil:
                serviceCause = refusal.serviceCause
                finish(failed: true, agentID: agentID)
            case let .refused(refusal) where refusal.code == "front_unavailable":
                unavailableReason = refusal.reason
                unavailableCause = .front(reason: refusal.reason)
                finish(failed: true, unavailable: true, agentID: agentID)
            case let .refused(refusal) where refusal.code == "protocol_unsupported":
                unavailableCause = .protocolUnsupported
                finish(failed: true, unavailable: true, agentID: agentID)
            case .refused, .unreachable, .failed:
                finish(failed: true, agentID: agentID)
            }
        }
    }

    /// The confirmed Gemini call ended for a reason of its own.
    private func geminiEnded(_ end: GeminiCallEnd, agentID: String) {
        guard phase == .live || phase == .connecting else { return }
        serviceCause = end.serviceCause
        told = end.told
        finish(failed: phase == .connecting && serviceCause == .catalogWithdrawn, geminiEnd: end, agentID: agentID)
    }

    /// CallKit's audio is active, the call confirmed and not held. A Gemini
    /// call counts audio as started only once a ready peer actually plays it.
    func markAudioStarted() {
        guard phase == .live else { return }
        if let companion {
            companion.setAudioAllowed(true)
        } else {
            gptLiveCall?.setAudioAllowed(true)
            // A revoked GPT-Live call ends instead of resuming its audio.
            guard phase == .live else { return }
            audioStarted = true
        }
    }

    /// CallKit put the call on hold or deactivated its audio.
    func suspendAudio() {
        companion?.setAudioAllowed(false)
        gptLiveCall?.setAudioAllowed(false)
    }

    func setMuted(_ value: Bool) {
        muted = value
        gptLiveCall?.setMuted(value)
        companion?.setMuted(value)
        onChange?()
    }

    func end(agentID: String) { finish(failed: phase == .connecting, agentID: agentID) }

    private func finish(failed: Bool, unavailable: Bool = false, microphoneDenied: Bool = false,
                        geminiEnd: GeminiCallEnd = .hangUp, agentID: String) {
        guard phase == .connecting || phase == .live else { return }
        let start = starting
        let renewal = renewing
        starting?.cancel()
        renewing?.cancel()
        leaseDeadline?.cancel()
        leaseDeadlineAt = nil
        metering?.cancel()
        gptLiveCall?.close()
        // The companion stops media and closes its live gates now; its end
        // owner keeps only the Gemini call's own cleanup or final, which no
        // later call waits for.
        companion?.end(geminiEnd)
        if companion != nil || gptLiveCall != nil { caption.stopSpeaking() }
        let id = callID
        let endLease = mayHaveLease && !audioStarted
        mayHaveLease = false
        phase = microphoneDenied ? .microphoneDenied : (unavailable ? .unavailable : (failed ? .failed : .ended))
        onChange?()
        onFinished?()
        cleanup = Task { [transport] in
            // Do not let a late grant race a new call or a pre-audio surrender.
            await start?.value
            await renewal?.value
            if let id, endLease {
                _ = try? await VoiceTranscriber.trackedCall(
                    CallWire.endLease, CallWire.leaseParams(agentID: agentID, callID: id), over: transport)
            }
        }
    }

    private func showCauseAfterEnding(_ cause: VoiceServiceCause, callID: String) {
        // The ended reply may arrive after the person starts another call.
        guard self.callID == callID, serviceCause == nil, cause != .catalogUnchecked else { return }
        guard phase == .ended || (phase == .failed && (cause == .catalogWithdrawn || isGPTLive)) else { return }
        serviceCause = cause
        onChange?()
    }

    private func renew(agentID: String, callID: String, firstRequest: TimeInterval) {
        renewing = Task { [weak self, transport, sleep] in
            var nextAttempt = firstRequest + 60
            while !Task.isCancelled {
                do {
                    guard let now = self?.now() else { return }
                    if nextAttempt > now { try await sleep(.seconds(nextAttempt - now)) }
                    try Task.checkCancellation()
                    guard self?.leaseIsCurrent(agentID: agentID) == true, let requestedAt = self?.now() else { return }
                    let reply = try await VoiceTranscriber.trackedCall(
                        CallWire.grant, CallWire.leaseParams(agentID: agentID, callID: callID), over: transport)
                    _ = try CallWire.lease(reply, agentID: agentID, callID: callID)
                    try Task.checkCancellation()
                    guard self?.leaseIsCurrent(agentID: agentID) == true else { return }
                    guard self?.leaseGranted(agentID: agentID, requestedAt: requestedAt) == true else { return }
                    nextAttempt = requestedAt + 60
                } catch {
                    guard !Task.isCancelled else { return }
                    if let refusal = RealtimeRefusal.from(error) {
                        self?.told = refusal.told
                        self?.finish(failed: self?.phase != .live, agentID: agentID)
                        return
                    }
                    guard let now = self?.now() else { return }
                    nextAttempt = now + 10
                }
            }
        }
    }

    /// The computer starts the two minutes while handling the request. Count
    /// from dispatch, so waiting for a slow reply never extends the permission.
    private func leaseGranted(agentID: String, requestedAt: TimeInterval) -> Bool {
        leaseDeadline?.cancel()
        let deadline = requestedAt + 110
        leaseDeadlineAt = deadline
        guard leaseIsCurrent(agentID: agentID) else { return false }
        leaseDeadline = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let self, self.leaseDeadlineAt == deadline else { return }
                let remaining = deadline - self.now()
                guard remaining > 0 else {
                    self.finish(failed: self.phase != .live, agentID: agentID)
                    return
                }
                do { try await sleep(.seconds(remaining)) } catch { return }
            }
        }
        return true
    }

    /// Seconds this call may still use its lease, or nil without a current one.
    private var leaseRemaining: TimeInterval? {
        guard phase == .connecting || phase == .live, let leaseDeadlineAt else { return nil }
        let remaining = leaseDeadlineAt - now()
        return remaining > 0 ? remaining : nil
    }

    private func leaseIsCurrent(agentID: String) -> Bool {
        guard let leaseDeadlineAt else { return false }
        guard now() < leaseDeadlineAt else {
            finish(failed: phase != .live, agentID: agentID)
            return false
        }
        return phase == .connecting || phase == .live
    }

    /// The GPT-Live companion enforces the silence and one-hour limits on its own
    /// clock, so a stalled level read cannot hold the call open.
    private func meterGPTLive(_ call: GPTLiveCallCompanion) {
        metering = Task { [weak self, sleep] in
            while !Task.isCancelled {
                let local = await call.level()
                let remote = await call.remoteLevel()
                guard !Task.isCancelled, let self else { return }
                let now = self.now()
                self.followAgentSound(remote, at: now)
                if self.caption.speaking { self.onRemoteSpeakingLevel?(Float(remote)) }
                if (!self.muted && local > 0.02) || remote > 0.02 { call.noteActivity() }
                let displaySecond = (now - self.beganAt).rounded(.towardZero)
                if self.elapsed != displaySecond {
                    self.elapsed = displaySecond
                    self.onChange?()
                }
                do { try await sleep(.milliseconds(100)) } catch { return }
            }
        }
    }

    /// Shows the agent speaking while a GPT-Live call's agent is heard, and
    /// for half a second after, so pauses between words don't flicker.
    private func followAgentSound(_ level: CGFloat, at now: TimeInterval) {
        if level > 0.02 { agentHeardAt = now }
        let speaking = agentHeardAt.map { now - $0 < 0.5 } ?? false
        if caption.setSpeaking(speaking) { onChange?() }
    }

    /// A Gemini call's meter keeps running while no peer is ready, reading
    /// zero levels. The companion enforces the silence and one-hour limits on
    /// its own clock, so a stalled level read cannot hold the call open.
    private func meterGemini(_ companion: GeminiCallCompanion) {
        metering = Task { [weak self, sleep] in
            while !Task.isCancelled {
                let levels = await companion.levels()
                guard !Task.isCancelled, let self else { return }
                if self.caption.speaking { self.onRemoteSpeakingLevel?(Float(levels.remote)) }
                if (!self.muted && levels.local > 0.02) || levels.remote > 0.02 { companion.noteActivity() }
                let displaySecond = companion.elapsedSeconds
                if self.elapsed != displaySecond {
                    self.elapsed = displaySecond
                    self.onChange?()
                }
                do { try await sleep(.milliseconds(100)) } catch { return }
            }
        }
    }
}

/// A start the session turns away as unavailable, without asking for a token.
struct CallSessionUnavailable: Error {
    let cause: CallSession.UnavailableCause
}
