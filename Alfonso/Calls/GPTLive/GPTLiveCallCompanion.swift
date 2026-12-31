import Foundation
import SubcFed
import WebRTC

/// The clock, peer factory and background permission a GPT-Live call uses.
@MainActor
struct GPTLiveCallEnvironment {
    var clock: any CallReportClock
    /// The same monotonic time as `clock`, readable from any thread.
    var now: @Sendable () -> ContinuousClock.Instant
    /// The peer sends its sound through the microphone it is given.
    var makePeer: @MainActor (GPTLiveMicrophone) -> any GPTLivePeer
    var background: any GeminiBackgroundExecution

    static func production() -> GPTLiveCallEnvironment {
        GPTLiveCallEnvironment(clock: ContinuousCallReportClock(), now: { ContinuousClock.now },
                               makePeer: { GPTLiveConnection(microphone: $0) }, background: ApplicationBackgroundExecution.shared)
    }
}

/// Why a GPT-Live attempt did not reach a started vendor session.
enum GPTLiveStartFailure: Error, Equatable {
    /// No positive proof of the paired computer: no offer was sent.
    case unreachable
    case refused(GeminiCallWire.Refusal)
    case failed
    /// The call ended while it was starting.
    case ended
}

enum GPTLiveCallEnd: Equatable {
    /// The person hung up, or the call's owner ended it for its own reason.
    case owner
    /// The computer's watch said the call has ended.
    case computer(cause: VoiceServiceCause?, told: RefusalReason? = nil)
    case vendorLost
    /// A minute without speech, or an hour in total.
    case timeLimit
    /// The pairing was removed or replaced, or the account deleted.
    case pairingLost
}

/// The GPT-Live half of one call attempt: the offer, the computer's answer,
/// the vendor peer, the computer's watch, the camera time, the time limits and
/// the one end report. `CallSession` owns the attempt, the head-reader lease
/// and the meter.
///
/// The computer carries the offer to the vendor and has attached the session
/// by the time it answers, so nothing is posted to the vendor and no
/// call_started is sent. The computer's watch opens then. The call counts as
/// connected, and media may flow, only once the vendor's own
/// `session.started` arrives, whatever the watch has said by then.
@MainActor
final class GPTLiveCallCompanion {
    nonisolated static let offerWindow: Duration = .seconds(10)
    /// The longest the computer may take to answer, retries included.
    nonisolated static let answerWindow: Duration = .seconds(110)
    /// From the computer's answer to the vendor's `session.started`.
    nonisolated static let connectWindow: Duration = .seconds(15)
    /// How long an end report that could not be sent is offered again.
    nonisolated static let endWindow: Duration = .seconds(25)
    nonisolated static let endRetryGap: Duration = .seconds(2)
    nonisolated static let settleTimeout: Duration = .seconds(10)
    nonisolated static let silenceLimit: Duration = .seconds(60)
    nonisolated static let callLimit: Duration = .seconds(3_600)
    nonisolated static let watchDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)]
    private static let answerAttempts = 3

    var onTranscript: ((CallCaption.Speaker, String) -> Void)?
    /// A lookup or a hand-off the computer's watch reported.
    var onWatchStatus: ((CallWatchEvent) -> Void)?
    /// Whether the camera may send has changed.
    var onVideoChange: (() -> Void)?
    /// The call ended for a reason of its own. Not raised for `close()`.
    var onEnded: ((GPTLiveCallEnd) -> Void)?
    /// The computer's reply to the end report explained why the call ended.
    var onCauseAfterEnd: ((VoiceServiceCause) -> Void)?

    let callID: String
    /// The vendor's `session.started` arrived. Stays true after the call ends.
    private(set) var isConnected = false
    private(set) var end: GPTLiveCallEnd?
    /// Finishes once the end report has nothing left to send.
    private(set) var completion: Task<Void, Never>?

    private let agentID: String
    private let decisionID: String
    private let capability: any GPTLiveCallCapability
    private let environment: GPTLiveCallEnvironment
    /// Seconds left on the call's head-reader lease, or nil without one.
    private let leaseRemaining: @MainActor () -> TimeInterval?
    private let pairingGeneration: UUID
    private let liveGate: GeminiGateState

    private let accountGeneration: UUID?
    private let microphone = GPTLiveMicrophone()
    /// Turn the microphone off as the pairing or account ends, on the thread
    /// that ends it. Registered before a peer exists.
    private var retirements: [RetirementRegistration] = []
    private var peer: (any GPTLivePeer)?
    private var startFailed = false
    /// An offer may have reached the computer and bound a call there.
    private var mayBeBound = false
    private var pendingExchange: Task<ExchangeOutcome, Never>?
    private var vendorStarted = false
    private var startWaiter: CheckedContinuation<Bool, Never>?

    private var audioAllowed = false
    private var muted = false
    private var videoAttached = false
    private var videoMeter = GPTLiveVideoMeter()

    private var messageTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var lifetimeTask: Task<Void, Never>?
    private var deadlineTimer: CallReportTimer?
    private var silenceTimer: CallReportTimer?
    private var callTimer: CallReportTimer?
    private var lastActivity: ContinuousClock.Instant?
    private var races: [UInt64: () -> Void] = [:]
    private var nextRace: UInt64 = 0

    private var endGate: GeminiGateState?
    private var backgroundTask: Int?
    /// iOS took the background time back. It stays so for the whole attempt:
    /// nothing is reported afterwards, not even for an answer that comes late.
    private var backgroundExpired = false

    private enum ExchangeOutcome: Sendable {
        case answer(GPTLiveCallWire.Answer)
        case failure(GPTLiveStartFailure)
    }

    private struct Access: Sendable {
        let proof: GeminiCatalogProof
        let dispatchAllowed: @Sendable () -> Bool
    }

    init(callID: String, agentID: String, decisionID: String, capability: any GPTLiveCallCapability,
         environment: GPTLiveCallEnvironment, leaseRemaining: @escaping @MainActor () -> TimeInterval?) {
        self.callID = callID
        self.agentID = agentID
        self.decisionID = decisionID
        self.capability = capability
        self.environment = environment
        self.leaseRemaining = leaseRemaining
        pairingGeneration = capability.pairingLifetime.generation
        accountGeneration = try? capability.accountDeletionGate.activeGeneration()
        // Each request extends this to the lease it is sent under.
        liveGate = GeminiGateState(pairingLifetime: capability.pairingLifetime, deadline: environment.now(),
                                   now: environment.now)
    }

    // MARK: Starting

    private var isRunning: Bool { end == nil && !startFailed }

    /// Runs the attempt up to the vendor's `session.started`.
    func start() async -> Result<Void, GPTLiveStartFailure> {
        observePairing()
        guard isRunning else { return startFailure(.failed) }
        install(environment.makePeer(microphone))
        startTimer(after: Self.offerWindow)
        guard let made = await raced({ [weak self] in await self?.makeOffer() }), let offer = made, isRunning,
              let request = try? GPTLiveCallWire.TokenRequest(agentID: agentID, callID: callID, decisionID: decisionID,
                                                              offerSDP: offer) else { return startFailure(.failed) }

        startTimer(after: Self.answerWindow)
        let exchange = Task { () -> ExchangeOutcome in
            let outcome = await self.exchange(request)
            self.pendingExchange = nil
            return outcome
        }
        pendingExchange = exchange
        guard let outcome = await raced({ await exchange.value }), isRunning, !endIfRevoked() else {
            return startFailure(.failed)
        }
        let answer: GPTLiveCallWire.Answer
        switch outcome {
        case let .answer(value): answer = value
        case let .failure(failure): return startFailure(failure)
        }

        // The computer has already attached the session, so its watch opens
        // now rather than after the vendor's own start.
        startWatch()
        startTimer(after: Self.connectWindow)
        let sdp = answer.answerSDP
        guard await raced({ [weak self] in await self?.apply(sdp) ?? false }) == true, isRunning,
              !endIfRevoked() else { return startFailure(.failed) }
        guard await vendorStart(), isRunning, !endIfRevoked() else { return startFailure(.failed) }
        return .success(())
    }

    private func startFailure(_ failure: GPTLiveStartFailure) -> Result<Void, GPTLiveStartFailure> {
        .failure(end == nil ? failure : .ended)
    }

    private func makeOffer() async -> String? {
        guard let peer else { return nil }
        return try? await peer.offer()
    }

    private func apply(_ answer: String) async -> Bool {
        guard let peer else { return false }
        do { try await peer.apply(answer: answer); return true } catch { return false }
    }

    /// Asks the computer to take the offer to the vendor. The computer
    /// returns its recorded answer to an equal request, so after a lost reply
    /// the same request, with the same call id, decision and offer, is
    /// repeated. Every attempt proves the computer again and needs a current
    /// lease, pairing and account.
    private func exchange(_ request: GPTLiveCallWire.TokenRequest) async -> ExchangeOutcome {
        var replyLost = false
        for attempt in 0..<Self.answerAttempts {
            guard let access = await authorize() else { return .failure(attempt == 0 ? .unreachable : .failed) }
            mayBeBound = true
            do {
                let reply = try await capability.callTracked(
                    method: GPTLiveCallWire.TokenRequest.method, installedSerial: access.proof.serial,
                    requireCatalog: access.proof.stamp, dispatchAllowed: access.dispatchAllowed,
                    makeParams: { RealtimeWire.saying(in: request.params, takesLanguage: access.proof.takesLanguage) })
                // An unreadable success is not asked for again; the end
                // report closes whatever it bound.
                guard let answer = try? GPTLiveCallWire.Answer(reply.body) else { return .failure(.failed) }
                return .answer(answer)
            } catch {
                let underlying = Self.underlying(error)
                if underlying.provedNotSent {
                    mayBeBound = replyLost
                    continue
                }
                if let refusal = GeminiCallWire.refusal(underlying) {
                    if !refusal.firstTokenMayHaveBoundCall { mayBeBound = replyLost }
                    return .failure(.refused(refusal))
                }
                if underlying.managementCode != nil || Self.isMalformedReply(underlying) { return .failure(.failed) }
                replyLost = true
            }
        }
        return .failure(.failed)
    }

    /// A fresh proof of the paired computer, with the live gate opened for it
    /// until the lease runs out. Waits for the computer's catalog if need be;
    /// nil when anything is still missing then.
    private func authorize() async -> Access? {
        guard isRunning, leaseRemaining() != nil else { return nil }
        let deadline = environment.now() + CatalogWait.window
        let clock = environment.clock
        let found = await CatalogWait.first(
            in: await capability.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true),
            until: { _ = await clock.sleep(until: deadline) },
            find: { [capability] in await capability.proveGPTLiveCatalog(for: .start) })
        guard let proof = found, proof.pairingGeneration == pairingGeneration, isRunning,
              let remaining = leaseRemaining() else { return nil }
        liveGate.updateDeadline(environment.now() + .seconds(remaining))
        liveGate.updateProof(proof, installedSerial: capability.presenceSessionSerial())
        return Access(proof: proof, dispatchAllowed: liveGate.dispatchCheck(for: proof, on: capability))
    }

    /// Waits for the vendor's `session.started`, which may already be here.
    private func vendorStart() async -> Bool {
        if vendorStarted { return connect() }
        return await withCheckedContinuation { startWaiter = $0 }
    }

    /// The vendor's session has started. False if the pairing or account was
    /// revoked meanwhile, which ends the call instead.
    private func connect() -> Bool {
        guard !endIfRevoked() else { return false }
        cancelStartTimer()
        isConnected = true
        startLimits()
        applyAudio()
        return true
    }

    /// Abandons an attempt whose vendor session has not started. The owner's
    /// close decides the cleanup.
    private func failStart() {
        guard isRunning, !isConnected else { return }
        startFailed = true
        stopLiveWork()
    }

    private func startTimer(after window: Duration) {
        deadlineTimer?.cancel()
        deadlineTimer = environment.clock.schedule(at: environment.now() + window) { [weak self] in self?.failStart() }
    }

    private func cancelStartTimer() {
        deadlineTimer?.cancel()
        deadlineTimer = nil
    }

    /// Awaits `operation` unless the attempt fails or ends first; then
    /// returns nil at once, and a late result is dropped.
    private func raced<T: Sendable>(_ operation: @escaping @MainActor @Sendable () async -> T) async -> T? {
        guard isRunning else { return nil }
        nextRace += 1
        let id = nextRace
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            races[id] = { continuation.resume(returning: nil) }
            Task { @MainActor [weak self] in
                let value = await operation()
                guard let self, self.races.removeValue(forKey: id) != nil else { return }
                continuation.resume(returning: value)
            }
        }
    }

    private func abandonRaces() {
        let pending = races
        races = [:]
        pending.values.forEach { $0() }
        startWaiter?.resume(returning: false)
        startWaiter = nil
    }

    // MARK: Vendor peer

    private func install(_ peer: any GPTLivePeer) {
        self.peer = peer
        peer.setMicrophoneMuted(muted)
        peer.setAudioEnabled(false)
        peer.onLoss = { [weak self] in self?.vendorLost() }
        peer.onVideoReadinessChange = { [weak self] in self?.videoReadinessChanged() }
        let messages = peer.messages
        messageTask = Task { [weak self] in
            for await message in messages {
                guard !Task.isCancelled, let self else { return }
                self.received(message)
            }
        }
    }

    private func received(_ message: Data) {
        guard isRunning else { return }
        switch GPTLiveEvent.decode(message) {
        case .started:
            guard !vendorStarted else { return }
            vendorStarted = true
            guard let waiter = startWaiter else { return }
            startWaiter = nil
            waiter.resume(returning: connect())
        case let .transcript(speaker, delta):
            noteActivity()
            onTranscript?(speaker, delta)
        case .other:
            break
        }
    }

    private func vendorLost() {
        guard isRunning else { return }
        if isConnected { terminate(.vendorLost, notify: true) } else { failStart() }
    }

    // MARK: Audio and camera

    /// Whether CallKit's audio is active, the call live and not held. Nothing
    /// is sent, sound or picture, while this is false. A pairing or account
    /// revoked by the time media would resume ends the call here, without
    /// waiting for word of it to arrive.
    func setAudioAllowed(_ allowed: Bool) {
        audioAllowed = allowed
        if allowed, isConnected, endIfRevoked() { return }
        applyAudio()
        onVideoChange?()
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        if !muted, isConnected, endIfRevoked() { return }
        peer?.setMicrophoneMuted(muted)
    }

    private func applyAudio() {
        let enabled = audioAllowed && isConnected && end == nil && isAuthorized
        peer?.setAudioEnabled(enabled)
        if !enabled { detachVideo() }
    }

    func level() async -> CGFloat { await peer?.level() ?? 0 }
    func remoteLevel() async -> CGFloat { await peer?.remoteLevel() ?? 0 }

    /// Whether the vendor accepted a camera on this call at all.
    var offersVideo: Bool { isConnected && end == nil && videoNegotiated }

    /// Where the camera sends, only while it may send. The camera reads this
    /// again for every frame.
    var videoSink: (any CallVideoSink)? { isReadyForVideo ? self : nil }

    private var isReadyForVideo: Bool { offersVideo && audioAllowed && isAuthorized && peer?.isVideoReady == true }

    private func videoReadinessChanged() {
        if !isReadyForVideo { detachVideo() }
        onVideoChange?()
    }

    // MARK: Time limits

    /// Both limits run on the call's own clock. Reading sound levels waits for
    /// WebRTC, which may never answer, so no limit depends on it.
    private func startLimits() {
        let now = environment.now()
        lastActivity = now
        callTimer = environment.clock.schedule(at: now + Self.callLimit) { [weak self] in
            self?.terminate(.timeLimit, notify: true)
        }
        checkSilence()
    }

    private func checkSilence() {
        guard end == nil, let lastActivity else { return }
        let due = lastActivity + Self.silenceLimit
        guard environment.now() < due else {
            terminate(.timeLimit, notify: true)
            return
        }
        silenceTimer = environment.clock.schedule(at: due) { [weak self] in self?.checkSilence() }
    }

    /// Someone was heard or transcribed.
    func noteActivity() {
        guard isConnected, end == nil else { return }
        lastActivity = environment.now()
    }

    // MARK: Computer's watch

    /// Follows the call on the computer: lookups, hand-offs and its end. A
    /// watch that drops is opened again. Its `started` says only that the
    /// computer attached the session.
    private func startWatch() {
        let params = RealtimeWire.callParams(callID: callID)
        watchTask = Task { [weak self, capability] in
            var retry = 0
            while !Task.isCancelled {
                if let access = await self?.authorize() {
                    do {
                        let watch = try await capability.openGPTLiveWatch(
                            params: params, installedSerial: access.proof.serial, requireCatalog: access.proof.stamp,
                            dispatchAllowed: access.dispatchAllowed)
                        retry = 0
                        for await event in watch.events {
                            guard !Task.isCancelled, let self else { break }
                            if case let .notice(data) = event { self.watchNotice(data) }
                        }
                        await watch.cancel()
                    } catch {}
                }
                guard !Task.isCancelled, let self, self.isRunning else { return }
                let delay = Self.watchDelays[min(retry, Self.watchDelays.count - 1)]
                retry += 1
                guard await self.environment.clock.wait(until: self.environment.now() + delay) else { return }
            }
        }
    }

    private func watchNotice(_ data: Data) {
        guard isRunning, let event = try? CallWire.watchEvent(data, callID: callID) else { return }
        switch event {
        case let .ended(cause, told): terminate(.computer(cause: cause, told: told), notify: true)
        case .lookingUp, .handedOff: onWatchStatus?(event)
        case .started, .other: break
        }
    }

    // MARK: Pairing and account

    /// Whether the pairing and account the call started under still hold, read
    /// now. Word of a revocation arrives later, on its own.
    private var isAuthorized: Bool {
        capability.isCurrentPairingGeneration(pairingGeneration) && (try? capability.checkAccount()) != nil
    }

    /// Ends the call if its pairing or account is gone. True if it is.
    private func endIfRevoked() -> Bool {
        guard !isAuthorized else { return false }
        terminate(.pairingLost, notify: true)
        return true
    }

    private func observePairing() {
        guard lifetimeTask == nil, end == nil else { return }
        let lifetime = capability.pairingLifetime
        // Only the microphone is touched on the ending thread; the call itself
        // ends when the main actor gets to it.
        let retire: @Sendable () -> Void = { [weak self, microphone] in
            microphone.retire()
            Task { @MainActor in _ = self?.endIfRevoked() }
        }
        retirements.append(lifetime.onRetirement(retire))
        if let accountGeneration {
            retirements.append(capability.accountDeletionGate.onRetirement(of: accountGeneration, retire))
        }
        lifetimeTask = Task { [weak self] in
            for await _ in lifetime.invalidations() {
                self?.terminate(.pairingLost, notify: true)
                return
            }
        }
        // Checked once everything above is registered, so a pairing or account
        // that ended just before is still noticed.
        _ = endIfRevoked()
    }

    // MARK: Ending

    /// The call's owner ended it. Media stops before this returns; the end
    /// report goes out on its own.
    func close() { terminate(.owner, notify: false) }

    private func stopLiveWork() {
        liveGate.close()
        cancelStartTimer()
        silenceTimer?.cancel()
        callTimer?.cancel()
        watchTask?.cancel()
        watchTask = nil
        // Stops the camera's clock before the peer goes away.
        detachVideo()
        if let peer {
            peer.onLoss = nil
            peer.onVideoReadinessChange = nil
            peer.setAudioEnabled(false)
            peer.close()
        }
        peer = nil
        messageTask?.cancel()
        messageTask = nil
        abandonRaces()
    }

    private func terminate(_ reason: GPTLiveCallEnd, notify: Bool) {
        guard end == nil else { return }
        end = reason
        stopLiveWork()
        retirements.forEach { $0.cancel() }
        retirements = []
        lifetimeTask?.cancel()
        reportEnd()
        if notify { onEnded?(reason) }
    }

    /// Tells the computer the call is over and how long the camera was on, even
    /// when the computer ended the call itself: only the phone knows the
    /// camera's time. It never waits for the vendor.
    private func reportEnd() {
        let pending = pendingExchange
        guard end != .pairingLost, mayBeBound || pending != nil,
              let request = (try? GPTLiveCallWire.EndRequest(callID: callID, videoMs: videoMeter.milliseconds))
                ?? (try? GPTLiveCallWire.EndRequest(callID: callID, videoMs: nil)) else { return }
        let bound = mayBeBound
        beginBackground()
        // Holds this object until the report is done, even after the call's
        // session is replaced.
        completion = Task {
            if bound { await self.sendEnd(request) }
            if let pending {
                // An answer still on its way can bind the call after the
                // first report; close that late call too.
                _ = await pending.value
                if self.mayBeBound { await self.sendEnd(request) }
            }
            self.endBackground()
        }
    }

    private enum EndAttempt {
        case settled
        /// Provably never sent, so sending it again cannot repeat it.
        case notSent
        /// It may have been received. Reading back this id, which the
        /// transport gave the request, tells what became of it.
        case lost(effect: String)
        case unknown
    }

    /// Sends one end report within the end window. Every step proves the same
    /// pairing's current session again. A report whose reply was lost is read
    /// back until that gives an answer, and is sent again only if the answer
    /// is that it never left the phone.
    private func sendEnd(_ request: GPTLiveCallWire.EndRequest) async {
        let deadline = environment.now() + Self.endWindow
        var lostEffect: String?
        while canReportEnd(before: deadline) {
            if let proof = await capability.proveGPTLiveCatalog(for: .end), proof.pairingGeneration == pairingGeneration,
               canReportEnd(before: deadline) {
                let attempt = if let lostEffect {
                    await readBackEnd(lostEffect, request, proof: proof, deadline: deadline)
                } else {
                    await attemptEnd(request, proof: proof, deadline: deadline)
                }
                switch attempt {
                case .settled: return
                case .notSent: lostEffect = nil
                case let .lost(effect):
                    lostEffect = effect
                    continue
                case .unknown: break
                }
            }
            guard await environment.clock.wait(until: min(environment.now() + Self.endRetryGap, deadline)) else { return }
        }
    }

    private func canReportEnd(before deadline: ContinuousClock.Instant) -> Bool {
        !backgroundExpired && environment.now() < deadline && isAuthorized
    }

    private func attemptEnd(_ request: GPTLiveCallWire.EndRequest, proof: GeminiCatalogProof,
                            deadline: ContinuousClock.Instant) async -> EndAttempt {
        let gate = GeminiGateState(pairingLifetime: capability.pairingLifetime, deadline: deadline, now: environment.now)
        gate.updateProof(proof, installedSerial: capability.presenceSessionSerial())
        endGate = gate
        defer { endGate = nil }
        do {
            let reply = try await capability.callTracked(
                method: GPTLiveCallWire.EndRequest.method, installedSerial: proof.serial, requireCatalog: proof.stamp,
                dispatchAllowed: gate.dispatchCheck(for: proof, on: capability), makeParams: { request.params })
            endAnswered(reply.body, request)
            return .settled
        } catch {
            if Self.underlying(error).provedNotSent { return .notSent }
            guard let effect = (error as? ManagementTrackedCallError)?.lostReplyEffect else { return .settled }
            return .lost(effect: effect)
        }
    }

    private func readBackEnd(_ effect: String, _ request: GPTLiveCallWire.EndRequest, proof: GeminiCatalogProof,
                             deadline: ContinuousClock.Instant) async -> EndAttempt {
        let timeout = min(Self.settleTimeout, deadline - environment.now())
        switch await capability.settledGPTLiveEnd(effect: effect, timeout: timeout, installedSerial: proof.serial) {
        case let .reply(body):
            endAnswered(body, request)
            return .settled
        case .notSent: return .notSent
        // The session may have been replaced, or the outcome not settled yet.
        case .unknown: return .unknown
        case .refused, .indeterminate: return .settled
        }
    }

    private func endAnswered(_ body: Data, _ request: GPTLiveCallWire.EndRequest) {
        guard (try? request.checkReply(body)) != nil,
              let failure = try? GeminiCallWire.callEnded(body, callID: callID), let cause = failure.serviceCause
        else { return }
        onCauseAfterEnd?(cause)
    }

    private func beginBackground() {
        guard backgroundTask == nil else { return }
        backgroundTask = environment.background.beginTask { [weak self] in self?.backgroundRanOut() }
    }

    private func backgroundRanOut() {
        backgroundExpired = true
        endGate?.close()
        endBackground()
    }

    private func endBackground() {
        guard let backgroundTask else { return }
        self.backgroundTask = nil
        environment.background.endTask(backgroundTask)
    }

    private static func underlying(_ error: any Error) -> any Error {
        (error as? ManagementTrackedCallError)?.underlying ?? error
    }

    private static func isMalformedReply(_ error: any Error) -> Bool {
        (error.unwrappingUndispatched as? ManagementCallError)?.malformedReply == true
    }
}

// MARK: - Camera

/// The call itself is the camera's destination, so it can refuse a camera
/// while the call may not send and time how long the camera is on.
extension GPTLiveCallCompanion: CallVideoSink {
    var videoNegotiated: Bool { peer?.videoNegotiated == true }

    @discardableResult
    func attachVideo(_ track: RTCVideoTrack) -> Bool {
        if isConnected, end == nil, endIfRevoked() { return false }
        guard isReadyForVideo, peer?.attachVideo(track) == true else { return false }
        videoAttached = true
        return true
    }

    func videoCaptureStarted() {
        guard videoAttached, isReadyForVideo else { return }
        videoMeter.start(at: environment.now())
    }

    func videoCaptureRestarting() {
        guard videoAttached else { return }
        videoMeter.restart(at: environment.now())
    }

    func detachVideo() {
        guard videoAttached else { return }
        videoAttached = false
        videoMeter.stop(at: environment.now())
        peer?.detachVideo()
    }
}

// MARK: - Waiting

extension CallReportClock {
    /// Waits until `deadline` on this clock. False if the task was cancelled.
    func wait(until deadline: ContinuousClock.Instant) async -> Bool {
        let wake = ClockWait()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                wake.continuation = continuation
                if Task.isCancelled {
                    wake.resume(false)
                } else {
                    wake.timer = schedule(at: deadline) { wake.resume(true) }
                }
            }
        } onCancel: {
            Task { @MainActor in wake.resume(false) }
        }
    }
}

@MainActor
private final class ClockWait {
    var continuation: CheckedContinuation<Bool, Never>?
    var timer: CallReportTimer?

    func resume(_ value: Bool) {
        timer?.cancel()
        timer = nil
        continuation?.resume(returning: value)
        continuation = nil
    }
}
