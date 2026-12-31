import Foundation
import SubcFed

// MARK: - Peer seam

/// One vendor peer as a Gemini call drives it. `GeminiConnection` is the
/// production peer; tests supply stand-ins that count offers and media.
@MainActor
protocol GeminiCallPeer: GeminiOutboundChannel {
    /// Every events-channel message in delivery order, from the first
    /// channel callback on, including before the peer is ready.
    var messages: AsyncStream<GeminiChannelDelivery> { get }
    /// Posts the offer once and returns when the peer, Google's events
    /// channel and `interaction.connected` are all ready, within one deadline
    /// that starts before the offer is made.
    func open(url: URL) async throws
    func setVendorLossHandler(_ handler: (@MainActor (GeminiOutboundChannelID, GeminiVendorLoss) -> Void)?)
    func setAudioEnabled(_ enabled: Bool)
    func setMicrophoneMuted(_ muted: Bool)
    /// Stops both audio directions for good; the events channel stays open.
    func stopMedia()
    func level() async -> CGFloat
    func remoteLevel() async -> CGFloat
    func close()
}

extension GeminiConnection: GeminiCallPeer {}

/// The clock, peer factory and background permission a Gemini call uses.
@MainActor
struct GeminiCallEnvironment {
    var clock: any CallReportClock
    /// The same monotonic time as `clock`, readable from any thread.
    var now: @Sendable () -> ContinuousClock.Instant
    /// The wall clock in epoch milliseconds. Read once per attempt, when the
    /// first token query is sent.
    var epochMs: @Sendable () -> UInt64
    var makePeer: @MainActor (_ interactionID: String, _ budget: CallPayloadBudget) -> any GeminiCallPeer
    var background: any GeminiBackgroundExecution

    static func production() -> GeminiCallEnvironment {
        GeminiCallEnvironment(
            clock: ContinuousCallReportClock(), now: { ContinuousClock.now },
            epochMs: { UInt64(max(0, Date().timeIntervalSince1970 * 1_000)) },
            makePeer: { GeminiConnection(interactionID: $0, budget: $1) },
            background: ApplicationBackgroundExecution.shared)
    }
}

/// Why a Gemini attempt did not reach a confirmed call.
enum GeminiStartFailure: Error, Equatable {
    /// No positive proof of the pinned computer: no token was asked for.
    case unreachable
    /// The computer refused the first token query.
    case refused(GeminiCallWire.Refusal)
    /// Anything else before confirmation.
    case failed
    /// The call's owner ended the attempt.
    case ended
}

/// Why a confirmed Gemini call ended.
enum GeminiCallEnd: Equatable, Sendable {
    /// The person hung up, or the call's owner ended it for its own reason.
    case hangUp
    /// The vendor ended its leg, a call deadline passed, or the call went quiet.
    case ordinary
    /// A renewal was refused for good, for example at a spending limit.
    case renewalRefused(VoiceServiceCause, told: RefusalReason? = nil)
    /// The computer's watch said the call has ended.
    case computerEnded(cause: VoiceServiceCause?, told: RefusalReason? = nil)
    case locallyIncomplete
    /// A vendor error, or an event naming another interaction, on the current peer.
    case vendorFailure
    /// The computer said this call's admission has lapsed: nothing more is sent.
    case admissionLapsed
    /// A renewal or reconnect failed for good.
    case attachedFailure
    /// The pairing was removed or replaced, or the account deleted.
    case pairingLost

    var serviceCause: VoiceServiceCause? {
        switch self {
        case let .renewalRefused(cause, _): cause
        case let .computerEnded(cause, _): cause
        default: nil
        }
    }

    /// The computer's own reason, only to be said.
    var told: RefusalReason? {
        switch self {
        case let .renewalRefused(_, told), let .computerEnded(_, told): told
        default: nil
        }
    }
}

// MARK: - Companion

/// The Gemini half of one call attempt: the token, the vendor peer and its
/// replacements, the events pipeline, renewals, the computer's watch, and
/// the hand-over to the end owner. `CallSession` owns the attempt and the
/// head-reader lease; this owns everything specific to Gemini.
///
/// Every write to the computer goes through the selected-session tracked call
/// with this attempt's gate. Nothing but the token query and call_started is
/// sent before the computer confirms the call; events arriving meanwhile are
/// held by the pipeline under the call's budget, in delivery order with their
/// receipt times. Any failure before confirmation abandons the attempt with
/// no reconnect and no second token query; the end owner then makes at most
/// one bare call_ended if a token may have been minted.
@MainActor
final class GeminiCallCompanion {
    nonisolated static let confirmationWindow: Duration = .seconds(5)
    nonisolated static let terminalGrace: Duration = .seconds(3)
    nonisolated static let inactivityLimit: Duration = .seconds(60)
    nonisolated static let callLimit: Duration = .seconds(3_600)
    nonisolated static let retryGap: Duration = .seconds(10)
    /// The longest the attempt may wait for its first pass, matching the
    /// head-reader permission counted from its request.
    nonisolated static let startWindow: Duration = .seconds(110)
    /// How often one request may be prepared again because the computer's
    /// catalog changed before it left the phone.
    private static let sendAttempts = 3
    nonisolated static let watchDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)]

    var onCaptionEvent: ((GeminiEvent) -> Void)?
    var onPeerReplaced: (() -> Void)?
    var onAskOutstandingChange: ((Bool) -> Void)?
    /// Audio was actually enabled on a ready peer for the first time.
    var onAudioStarted: (() -> Void)?
    /// The confirmed call ended for a reason of its own. Not raised for
    /// `end(_:)`.
    var onEnded: ((GeminiCallEnd) -> Void)?
    var onCauseAfterEnd: ((VoiceServiceCause) -> Void)?

    let callID: String
    let agentID: String
    let decisionID: String
    /// The routed model: named in every token query and checked in its answer.
    let model: String
    private(set) var isAttached = false
    private(set) var end: GeminiCallEnd?
    /// Finishes once the end owner has nothing left to send.
    private(set) var completion: Task<Void, Never>?

    private let capability: any GeminiCallCapability
    private let environment: GeminiCallEnvironment
    private let budget = CallPayloadBudget()
    private let pairingGeneration: UUID
    private let liveGate: GeminiGateState
    private let sender: GeminiReportSender
    private let finalOwner: GeminiFinalOwner

    private var mayHaveMinted = false
    private var startFailed = false
    private var pairingInvalidated = false
    private var proof: GeminiCatalogProof?
    private var passClock: GeminiPassClock?
    private var reportDeadline: ContinuousClock.Instant?
    private var interactionID: String?
    /// The newest accepted pass that has not been posted. A pass is used for
    /// one offer at most.
    private var unusedPass: GeminiCallWire.Pass?
    private var lastRenewalFailure: ContinuousClock.Instant?

    private var decoder: GeminiEventDecoder?
    private var assembler: GeminiTranscriptAssembler
    private var reports: CallReportQueue?
    private var outbound: GeminiOutboundQueue?
    private var relay: GeminiToolRelay?
    private var speech: SpeechRelay?

    private var peer: (any GeminiCallPeer)?
    private var peerGeneration: UInt64 = 0
    private var peerReady = false
    private var reconnecting = false
    private var vendorTerminal = false
    private var mismatchedPeer = false
    private var inGrace = false

    private var audioAllowed = false
    private var muted = false
    private(set) var audioStarted = false

    private var origin: ContinuousClock.Instant?
    private var lastActivity: ContinuousClock.Instant?
    private var timers: [TimerSlot: CallReportTimer] = [:]
    private var pendingRenewal: Task<RenewalOutcome, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var proofTask: Task<Void, Never>?
    private var lifetimeTask: Task<Void, Never>?
    private var accountObserver: NSObjectProtocol?
    private var races: [UInt64: () -> Void] = [:]
    private var nextRace: UInt64 = 0

    private enum TimerSlot: Hashable {
        case confirmation, cutoff, renewal, inactivity, hardLimit, recovery, grace
    }

    private enum RenewalOutcome: Sendable {
        /// A pass with an address to post to was accepted.
        case pass
        /// A pass was accepted but carries no address, so it cannot reopen.
        case noAddress
        /// Nothing was accepted; the query is retried after ten seconds.
        case retry
        case ended
    }

    init(callID: String, agentID: String, decisionID: String, model: String,
         capability: any GeminiCallCapability, environment: GeminiCallEnvironment) {
        self.callID = callID
        self.agentID = agentID
        self.decisionID = decisionID
        self.model = model
        self.capability = capability
        self.environment = environment
        pairingGeneration = capability.pairingLifetime.generation
        assembler = GeminiTranscriptAssembler(budget: budget)
        liveGate = GeminiGateState(pairingLifetime: capability.pairingLifetime,
                                   deadline: environment.now() + Self.startWindow, now: environment.now)
        sender = GeminiReportSender(capability: capability)
        finalOwner = GeminiFinalOwner(callID: callID, capability: capability,
                                      pairingGeneration: capability.pairingLifetime.generation,
                                      clock: environment.clock, now: environment.now,
                                      background: environment.background)
    }

    // MARK: Starting

    /// Runs the attempt up to the computer's confirmation: proof, one token
    /// query, one offer, one call_started.
    func start() async -> Result<Void, GeminiStartFailure> {
        observePairing()
        guard await raced({ await self.proveForStart() }) == true else { return startFailure(.unreachable) }

        let params: [String: any Sendable]
        do {
            params = try GeminiCallWire.tokenParams(agentID: agentID, callID: callID, decisionID: decisionID, model: model)
        } catch { return startFailure(.failed) }
        var clock = GeminiPassClock(anchor: environment.now(), anchorEpochMs: environment.epochMs())
        passClock = clock
        mayHaveMinted = true
        guard let reply = await raced({ await self.sendForStart { await self.query(params, proof: $0) } }) else {
            return startFailure(.failed)
        }
        let body: Data
        switch reply {
        case let .success(data):
            body = data
        case let .failure(error):
            if Self.underlying(error).provedNotSent {
                mayHaveMinted = false
                return startFailure(.failed)
            }
            if let refusal = GeminiCallWire.refusal(error) {
                if !refusal.firstTokenMayHaveBoundCall { mayHaveMinted = false }
                return startFailure(.refused(refusal))
            }
            return startFailure(.failed)
        }

        let now = environment.now()
        guard let pass = try? GeminiCallWire.token(body, model: model, nowEpochMs: clock.epochMs(at: now)),
              let url = pass.connectURL, clock.accept(expiresAtMs: pass.expiresAtMs, at: now),
              let cutoff = clock.cutoff, end == nil, !startFailed else { return startFailure(.failed) }
        passClock = clock
        interactionID = pass.interactionID
        liveGate.updateDeadline(cutoff)
        schedule(.cutoff, at: cutoff) { [weak self] in self?.cutoffReached() }
        do { try buildPipeline(interactionID: pass.interactionID) } catch { return startFailure(.failed) }

        let peer = install(environment.makePeer(pass.interactionID, budget))
        let opened = await raced { [weak self] in await self?.openCurrentPeer(url: url) ?? false }
        guard opened == true, self.peer === peer, !startFailed, end == nil else { return startFailure(.failed) }
        peerReady = true
        outbound?.attach(peer)

        // The call_started reply must arrive within five seconds; a late one
        // is ignored and never resent.
        schedule(.confirmation, at: environment.now() + Self.confirmationWindow) { [weak self] in self?.failStart() }
        let started = await raced { await self.sendForStart { await self.attach(pass, proof: $0) } }
        cancel(.confirmation)
        guard case let .success(startedBody)? = started,
              (try? GeminiCallWire.callStarted(startedBody, callID: callID, interactionID: pass.interactionID)) != nil,
              end == nil, !startFailed else { return startFailure(.failed) }
        confirm()
        return .success(())
    }

    /// Proves the computer for the attempt, waiting for its catalog if need
    /// be. False if it can't be proved in time.
    private func proveForStart() async -> Bool {
        let deadline = environment.now() + CatalogWait.window
        let clock = environment.clock
        let found = await CatalogWait.first(
            in: await capability.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true),
            until: { _ = await clock.sleep(until: deadline) },
            find: { [capability] in await capability.proveGeminiCatalog() })
        guard end == nil, !startFailed, let found, found.pairingGeneration == pairingGeneration else { return false }
        adopt(found)
        return true
    }

    /// Sends one of the attempt's two requests. Any module's restart replaces
    /// the computer's catalog, and a request prepared under the old one is
    /// stopped before it leaves the phone; only then is it prepared again. A
    /// request that may have left is never sent twice.
    private func sendForStart(
        _ send: @MainActor @Sendable (GeminiCatalogProof) async -> Result<Data, any Error>
    ) async -> Result<Data, any Error> {
        var attempt = 1
        while true {
            guard let proof else { return .failure(FedFailure.disconnected) }
            let result = await send(proof)
            guard case let .failure(error) = result, Self.underlying(error).provedNotSent,
                  attempt < Self.sendAttempts, end == nil, !startFailed, await proveForStart() else { return result }
            attempt += 1
        }
    }

    private func startFailure(_ failure: GeminiStartFailure) -> Result<Void, GeminiStartFailure> {
        .failure(end == nil ? failure : .ended)
    }

    /// Posts the offer on the current peer. False if it failed or no peer exists.
    private func openCurrentPeer(url: URL) async -> Bool {
        guard let peer else { return false }
        do { try await peer.open(url: url); return true } catch { return false }
    }

    private func query(_ params: [String: any Sendable], proof: GeminiCatalogProof) async -> Result<Data, any Error> {
        do {
            let reply = try await capability.callTracked(
                method: FedOperation.realtimeToken.rawValue, installedSerial: proof.serial,
                requireCatalog: proof.stamp, dispatchAllowed: liveGate.dispatchCheck(for: proof, on: capability),
                makeParams: { RealtimeWire.saying(in: params, takesLanguage: proof.takesLanguage) })
            return .success(reply.body)
        } catch {
            return .failure(error)
        }
    }

    private func attach(_ pass: GeminiCallWire.Pass, proof: GeminiCatalogProof) async -> Result<Data, any Error> {
        do {
            let params = try GeminiCallWire.callStartedParams(callID: callID, pass: pass)
            let reply = try await capability.callTracked(
                method: FedOperation.realtimeCallStarted.rawValue, installedSerial: proof.serial,
                requireCatalog: proof.stamp, dispatchAllowed: liveGate.dispatchCheck(for: proof, on: capability),
                makeParams: { params })
            return .success(reply.body)
        } catch {
            return .failure(error)
        }
    }

    private func buildPipeline(interactionID: String) throws {
        decoder = GeminiEventDecoder(callID: callID, interactionID: interactionID, budget: budget)
        let reports = try CallReportQueue(callID: callID, budget: budget, clock: environment.clock,
                                          transport: sender.transport)
        // Nothing is written before the computer confirms the call.
        reports.pause()
        reports.onLocallyIncomplete = { [weak self] _ in self?.locallyIncomplete() }
        reports.onEnd = { [weak self] end in self?.reportsEnded(end) }
        reports.onFinalServiceCause = { [weak self] cause in self?.onCauseAfterEnd?(cause) }
        self.reports = reports
        let outbound = GeminiOutboundQueue(interactionID: interactionID, budget: budget, clock: environment.clock)
        outbound.onStall = { [weak self] in self?.currentPeerLost() }
        outbound.onLocallyIncomplete = { [weak self] in self?.locallyIncomplete() }
        self.outbound = outbound
        let relay = GeminiToolRelay(callID: callID, capability: capability, gate: liveGate, budget: budget,
                                    reports: reports, outbound: outbound, clock: environment.clock,
                                    now: environment.now)
        relay.updateProof(proof)
        relay.onLocallyIncomplete = { [weak self] in self?.locallyIncomplete() }
        relay.onAskOutstandingChange = { [weak self] in self?.onAskOutstandingChange?($0) }
        self.relay = relay
        let speech = SpeechRelay(budget: budget, outbound: outbound, reports: reports)
        speech.onLocallyIncomplete = { [weak self] in self?.locallyIncomplete() }
        self.speech = speech
    }

    /// The computer confirmed the call: work held since the offer may start.
    private func confirm() {
        isAttached = true
        let now = environment.now()
        origin = now
        lastActivity = now
        relay?.confirmAttachment()
        outbound?.confirmAttachment()
        sender.authorize(liveGate, proof: proof)
        if proof != nil { reports?.resume() }
        if let next = passClock?.nextRenewal(after: now) {
            schedule(.renewal, at: next) { [weak self] in _ = self?.renew() }
        }
        schedule(.inactivity, at: now + Self.inactivityLimit) { [weak self] in self?.checkInactivity() }
        schedule(.hardLimit, at: now + Self.callLimit) { [weak self] in self?.terminate(.ordinary) }
        startProofMonitor()
        restartWatch()
        applyAudio()
    }

    /// Abandons an attempt that has not been confirmed. Nothing reconnects;
    /// the owner's end decides the cleanup.
    private func failStart() {
        guard !isAttached, end == nil, !startFailed else { return }
        startFailed = true
        cancel(.confirmation)
        closePeer()
        abandonRaces()
    }

    /// Awaits `operation` unless the attempt fails or ends first; then
    /// returns nil at once, and a late result is dropped.
    private func raced<T: Sendable>(_ operation: @escaping @MainActor @Sendable () async -> T) async -> T? {
        guard end == nil, !startFailed else { return nil }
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
    }

    // MARK: Owner inputs

    /// Whether CallKit's audio is active, the call confirmed and not held.
    /// Audio flows only while this holds and a ready peer exists.
    func setAudioAllowed(_ allowed: Bool) {
        audioAllowed = allowed
        applyAudio()
    }

    /// Mutes this call's microphone track only; it carries over to a
    /// replacement peer.
    func setMuted(_ value: Bool) {
        muted = value
        peer?.setMicrophoneMuted(value)
    }

    /// Microphone and remote levels of the ready peer, or zero while none is.
    func levels() async -> (local: CGFloat, remote: CGFloat) {
        guard let peer, peerReady, end == nil else { return (0, 0) }
        return (await peer.level(), await peer.remoteLevel())
    }

    /// Genuine speech: unmuted microphone or remote audio above the meter's
    /// threshold, or a completed transcript line.
    func noteActivity() {
        guard isAttached, end == nil else { return }
        lastActivity = environment.now()
    }

    /// Whole seconds since the computer confirmed the call. A reconnect does
    /// not reset it.
    var elapsedSeconds: TimeInterval {
        guard let origin else { return 0 }
        let components = (environment.now() - origin).components
        return TimeInterval(max(0, components.seconds))
    }

    /// Ends the attempt for a reason of the call's owner. Live gates close at
    /// once; media stops; the end owner takes over any remaining writes.
    func end(_ reason: GeminiCallEnd) {
        terminate(reason, notify: false)
    }

    private func applyAudio() {
        let enabled = audioAllowed && isAttached && end == nil && peerReady
        peer?.setAudioEnabled(enabled)
        guard enabled, !audioStarted else { return }
        audioStarted = true
        onAudioStarted?()
    }

    // MARK: Events

    private func install(_ peer: any GeminiCallPeer) -> any GeminiCallPeer {
        peerGeneration += 1
        let generation = peerGeneration
        self.peer = peer
        peerReady = false
        mismatchedPeer = false
        peer.setMicrophoneMuted(muted)
        peer.setAudioEnabled(false)
        peer.setVendorLossHandler { [weak self] _, _ in self?.vendorLost(generation: generation) }
        let messages = peer.messages
        let budget = budget
        // A retired peer's stream is still drained, so whatever it held in the
        // budget is released rather than left reserved.
        Task { [weak self] in
            for await delivery in messages {
                guard let self else {
                    if case let .message(raw) = delivery { budget.release(raw.reservation) }
                    continue
                }
                self.deliver(delivery, generation: generation)
            }
        }
        return peer
    }

    private func deliver(_ delivery: GeminiChannelDelivery, generation: UInt64) {
        guard generation == peerGeneration, !mismatchedPeer, !startFailed, end == nil || inGrace,
              var decoder else {
            if case let .message(raw) = delivery { budget.release(raw.reservation) }
            return
        }
        let outcome: GeminiEventDecoder.Outcome
        switch delivery {
        case let .oversized(failure): outcome = decoder.rejectOversized(failure)
        case let .message(raw): outcome = decoder.decode(raw)
        }
        self.decoder = decoder
        switch outcome {
        case .closed, .ignored: return
        case .locallyIncomplete: locallyIncomplete()
        case let .event(event): handle(event)
        }
    }

    private func handle(_ event: GeminiEvent) {
        if inGrace {
            handleDuringGrace(event)
            return
        }
        switch event.kind {
        case .transcript:
            onCaptionEvent?(event)
            apply(assembler.apply(event))
        case .functionCall, .functionCallRejected, .functionCallUnaddressable:
            if let relay { relay.receive(event) } else { budget.release(event.reservation) }
        case .statusUpdate, .usageUpdate:
            admitUsage(event)
        case .completed, .cancelled:
            // Only the vendor's leg ended. Its usage is reported once and the
            // computer still gets the final.
            admitUsage(event)
            vendorTerminal = true
            if isAttached { terminate(.ordinary) } else { failStart() }
        case .requiresReconnection:
            budget.release(event.reservation)
            currentPeerLost()
        case .vendorError:
            budget.release(event.reservation)
            vendorFailed()
        case .interactionMismatch:
            onCaptionEvent?(event)
            apply(assembler.apply(event))
            budget.release(event.reservation)
            mismatchedPeer = true
            vendorFailed()
        case .audioStarted, .audioStopped, .interrupted:
            budget.release(event.reservation)
            onCaptionEvent?(event)
        case .connected:
            budget.release(event.reservation)
        }
    }

    /// During the terminal grace only usage is admitted; a vendor terminal
    /// event ends the grace at once.
    private func handleDuringGrace(_ event: GeminiEvent) {
        switch event.kind {
        case .statusUpdate, .usageUpdate:
            admitUsage(event)
        case .completed, .cancelled:
            admitUsage(event)
            vendorTerminal = true
            finishGrace()
        case .vendorError, .interactionMismatch:
            budget.release(event.reservation)
            if case .interactionMismatch = event.kind { mismatchedPeer = true }
            finishGrace()
        default:
            budget.release(event.reservation)
        }
    }

    private func admitUsage(_ event: GeminiEvent) {
        guard let usage = event.usage, let reports else {
            budget.release(event.reservation)
            return
        }
        reports.admitUsage(usage, reservation: event.reservation)
    }

    private func apply(_ update: GeminiTranscriptAssembler.Update) {
        reports?.applyTranscript(update.resolutions, openLines: assembler.openLines)
        relay?.transcriptChanged(assembler)
        if update.resolutions.contains(where: { if case .line = $0 { true } else { false } }) { noteActivity() }
        if update.overflow != nil { locallyIncomplete() }
    }

    private func vendorFailed() {
        if isAttached { terminate(.vendorFailure) } else { failStart() }
    }

    private func locallyIncomplete() {
        guard end == nil else {
            // No further vendor event is admitted once the call is incomplete.
            if inGrace { finishGrace() }
            return
        }
        if isAttached { terminate(.locallyIncomplete) } else { failStart() }
    }

    private func reportsEnded(_ end: CallReportQueue.End) {
        // A permanently refused report: the call is incomplete and no final
        // can be sent, because every final would contain the refused seq.
        if end == .reportRefused { locallyIncomplete() }
    }

    // MARK: Vendor loss and reconnect

    private func currentPeerLost() {
        vendorLost(generation: peerGeneration)
    }

    /// The current peer failed, its events channel closed, it stalled, or it
    /// asked for a reconnect. Before confirmation that abandons the attempt;
    /// after it, the same interaction reopens once on a fresh peer.
    private func vendorLost(generation: UInt64) {
        guard generation == peerGeneration, end == nil else { return }
        guard isAttached else {
            failStart()
            return
        }
        guard !reconnecting else { return }
        reconnecting = true
        retirePeer()
        reconnectTask = Task { [weak self] in await self?.reconnect() }
    }

    private func retirePeer() {
        outbound?.detach()
        closePeer()
        apply(assembler.replacePeer())
        onPeerReplaced?()
    }

    private func closePeer() {
        peerGeneration += 1
        peerReady = false
        if let peer {
            peer.setVendorLossHandler(nil)
            peer.setAudioEnabled(false)
            peer.close()
        }
        peer = nil
    }

    private func reconnect() async {
        while end == nil {
            guard let clock = passClock else { return }
            let now = environment.now()
            if let pass = unusedPass {
                if clock.isUnexpired(pass.expiresAtMs, at: now) { break }
                unusedPass = nil
            }
            let outcome: RenewalOutcome
            if let pendingRenewal {
                outcome = await pendingRenewal.value
            } else if let failed = lastRenewalFailure, now < failed + Self.retryGap {
                guard await environment.clock.sleep(until: failed + Self.retryGap) else { return }
                continue
            } else {
                outcome = await renew().value
            }
            switch outcome {
            case .pass, .retry: continue
            case .noAddress: terminate(.attachedFailure); return
            case .ended: return
            }
        }
        guard end == nil, let pass = unusedPass, let url = pass.connectURL, let interactionID else { return }
        // A pass is consumed once its offer is posted.
        unusedPass = nil
        let peer = install(environment.makePeer(interactionID, budget))
        let opened: Bool
        do { try await peer.open(url: url); opened = true } catch { opened = false }
        guard end == nil, self.peer === peer else { return }
        guard opened else {
            terminate(.attachedFailure)
            return
        }
        peerReady = true
        reconnecting = false
        outbound?.attach(peer)
        applyAudio()
    }

    // MARK: Renewal

    @discardableResult
    private func renew() -> Task<RenewalOutcome, Never> {
        if let pendingRenewal { return pendingRenewal }
        cancel(.renewal)
        let task = Task { [weak self] () -> RenewalOutcome in
            guard let self else { return .ended }
            let outcome = await self.runRenewal()
            self.pendingRenewal = nil
            return outcome
        }
        pendingRenewal = task
        return task
    }

    /// Repeats the same token query for the same interaction. A matching pass
    /// moves the cutoff to its expiry, later or earlier; anything else either
    /// retries after ten seconds or ends the call.
    private func runRenewal() async -> RenewalOutcome {
        guard end == nil, isAttached, let interactionID,
              let params = try? GeminiCallWire.tokenParams(agentID: agentID, callID: callID, decisionID: decisionID,
                                                           model: model)
        else { return .ended }
        guard let proof else { return renewalRetry() }
        let result = await query(params, proof: proof)
        guard end == nil, var clock = passClock else { return .ended }
        switch result {
        case let .success(body):
            let now = environment.now()
            guard let pass = try? GeminiCallWire.token(body, model: model, nowEpochMs: clock.epochMs(at: now),
                                                       interactionID: interactionID),
                  clock.accept(expiresAtMs: pass.expiresAtMs, at: now), let cutoff = clock.cutoff else {
                terminate(.attachedFailure)
                return .ended
            }
            passClock = clock
            lastRenewalFailure = nil
            liveGate.updateDeadline(cutoff)
            schedule(.cutoff, at: cutoff) { [weak self] in self?.cutoffReached() }
            if let next = clock.nextRenewal(after: now) {
                schedule(.renewal, at: next) { [weak self] in _ = self?.renew() }
            } else {
                cancel(.renewal)
            }
            guard pass.connectURL != nil else { return .noAddress }
            unusedPass = pass
            return .pass
        case let .failure(error):
            if let refusal = GeminiCallWire.refusal(error) {
                switch refusal.serviceCause {
                case .spendingLimit:
                    terminate(.renewalRefused(.spendingLimit(), told: refusal.told))
                    return .ended
                case .catalogWithdrawn:
                    terminate(.renewalRefused(.catalogWithdrawn, told: refusal.told))
                    return .ended
                case .localOnly:
                    terminate(.renewalRefused(.localOnly, told: refusal.told))
                    return .ended
                case .catalogUnchecked:
                    return renewalRetry()
                case nil:
                    break
                }
                switch refusal.code {
                case "admission_lapsed":
                    terminate(.admissionLapsed)
                    return .ended
                default:
                    if refusal.canRetryRenewal { return renewalRetry() }
                    terminate(.attachedFailure)
                    return .ended
                }
            }
            if (Self.underlying(error).unwrappingUndispatched as? ManagementCallError)?.malformedReply == true {
                terminate(.attachedFailure)
                return .ended
            }
            return renewalRetry()
        }
    }

    private func renewalRetry() -> RenewalOutcome {
        let now = environment.now()
        lastRenewalFailure = now
        if let cutoff = passClock?.cutoff, now + Self.retryGap < cutoff {
            schedule(.renewal, at: now + Self.retryGap) { [weak self] in _ = self?.renew() }
        }
        return .retry
    }

    private func cutoffReached() {
        if isAttached { terminate(.ordinary) } else { failStart() }
    }

    private func checkInactivity() {
        guard end == nil, let lastActivity else { return }
        let due = lastActivity + Self.inactivityLimit
        if environment.now() >= due {
            terminate(.ordinary)
        } else {
            schedule(.inactivity, at: due) { [weak self] in self?.checkInactivity() }
        }
    }

    // MARK: Computer connection

    /// Revalidates the pinned computer's six operations whenever its session
    /// or catalog may have changed. An identical proof changes nothing.
    private func startProofMonitor() {
        guard proofTask == nil else { return }
        proofTask = Task { [weak self, capability] in
            let changes = await capability.reachabilityChanges(includeSessionReplacements: true,
                                                               includeCatalogChanges: true)
            for await _ in changes {
                guard let self, self.end == nil else { return }
                let proof = await capability.proveGeminiCatalog()
                guard self.end == nil else { return }
                self.adopt(proof)
            }
        }
    }

    private func adopt(_ candidate: GeminiCatalogProof?) {
        let proof = candidate?.pairingGeneration == pairingGeneration ? candidate : nil
        guard proof != self.proof else { return }
        self.proof = proof
        liveGate.updateProof(proof, installedSerial: capability.presenceSessionSerial())
        relay?.updateProof(proof)
        guard isAttached, end == nil else { return }
        sender.authorize(liveGate, proof: proof)
        if proof != nil {
            cancel(.recovery)
            reports?.resume()
            restartWatch()
        } else {
            // Held until the computer is proved again or the cutoff.
            reports?.pause()
            watchTask?.cancel()
            watchTask = nil
            scheduleRecovery()
        }
    }

    /// While no proved session exists, asks the existing client to reconnect
    /// every ten seconds. No tool waits for it.
    private func scheduleRecovery() {
        schedule(.recovery, at: environment.now() + Self.retryGap) { [weak self] in
            guard let self, self.end == nil, self.proof == nil else { return }
            let capability = self.capability
            Task { await capability.retryGeminiConnection() }
            self.scheduleRecovery()
        }
    }

    private func restartWatch() {
        watchTask?.cancel()
        watchTask = nil
        guard isAttached, end == nil, let proof,
              let params = try? GeminiCallWire.watchParams(callID: callID) else { return }
        let check = liveGate.dispatchCheck(for: proof, on: capability)
        watchTask = Task { [weak self, capability] in
            var retry = 0
            while !Task.isCancelled {
                do {
                    let watch = try await capability.openGeminiWatch(
                        params: params, installedSerial: proof.serial, requireCatalog: proof.stamp, dispatchAllowed: check)
                    retry = 0
                    for await event in watch.events {
                        guard !Task.isCancelled, let self else { break }
                        if case let .notice(data) = event { self.watchNotice(data) }
                    }
                    await watch.cancel()
                } catch {}
                guard !Task.isCancelled, let self, self.end == nil, self.proof == proof else { return }
                let delay = Self.watchDelays[min(retry, Self.watchDelays.count - 1)]
                retry += 1
                guard await self.environment.clock.sleep(until: self.environment.now() + delay) else { return }
            }
        }
    }

    private func watchNotice(_ data: Data) {
        guard end == nil, let event = try? GeminiCallWire.watchEvent(data, callID: callID) else { return }
        switch event {
        case let .ended(cause, told): terminate(.computerEnded(cause: cause, told: told))
        case let .say(id, text): speech?.say(id: id, text: text)
        case .started, .other: break
        }
    }

    /// Watches the pinned pairing and the account from the start of the
    /// attempt. Either ending stops the call and vetoes every queued write.
    private func observePairing() {
        guard lifetimeTask == nil else { return }
        let lifetime = capability.pairingLifetime
        lifetimeTask = Task { [weak self] in
            for await _ in lifetime.invalidations() {
                self?.pairingLost()
                return
            }
        }
        // Registered before the account is checked, so a deletion between
        // the two is still seen.
        accountObserver = NotificationCenter.default.addObserver(
            forName: AccountDeletionGate.didDelete, object: capability.accountDeletionGate, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.pairingLost() } }
        if (try? capability.checkAccount()) == nil || !lifetime.isCurrent { pairingLost() }
    }

    private func pairingLost() {
        pairingInvalidated = true
        liveGate.close()
        guard end == nil else {
            finalOwner.revoke()
            return
        }
        if isAttached { terminate(.pairingLost) } else { failStart() }
    }

    // MARK: Ending

    private func terminate(_ reason: GeminiCallEnd, notify: Bool = true) {
        guard end == nil else { return }
        end = reason
        let endedAt = environment.now()
        // The reporting cutoff is the pass cutoff in force now; a renewal
        // answered later cannot extend it.
        reportDeadline = passClock?.cutoff
        liveGate.close()
        sender.authorize(nil, proof: nil)
        for slot in [TimerSlot.confirmation, .cutoff, .renewal, .inactivity, .hardLimit, .recovery] { cancel(slot) }
        pendingRenewal?.cancel()
        reconnectTask?.cancel()
        watchTask?.cancel()
        watchTask = nil
        proofTask?.cancel()
        lifetimeTask?.cancel()
        if let accountObserver { NotificationCenter.default.removeObserver(accountObserver) }
        accountObserver = nil
        abandonRaces()
        relay?.close()
        speech?.close()
        outbound?.close()
        peer?.stopMedia()
        peerReady = false
        reports?.applyTranscript(assembler.finish(), openLines: [])
        // Keeps this companion alive through the terminal grace and the end
        // owner's work, even after the call's session is replaced.
        completion = Task { [finalOwner, self] in
            await finalOwner.waitUntilDone()
            self.relay?.discard()
        }
        if notify { onEnded?(reason) }

        guard isAttached else {
            closePeer()
            decoder?.close()
            reports?.close()
            relay?.discard()
            if mayHaveMinted, !pairingInvalidated {
                finalOwner.sendBareEnd(endedAt: endedAt) { [weak self] cause in self?.onCauseAfterEnd?(cause) }
            } else {
                finalOwner.revoke()
            }
            return
        }
        switch reason {
        case .vendorFailure:
            // No interaction.complete and no grace on a failed peer.
            closePeer()
            finalize()
        case .locallyIncomplete:
            sendInteractionComplete()
            closePeer()
            finalize()
        case .computerEnded:
            sendInteractionComplete()
            closePeer()
            decoder?.close()
            reports?.computerEnded()
            finalOwner.computerEnded()
        case .admissionLapsed, .pairingLost:
            sendInteractionComplete()
            closePeer()
            decoder?.close()
            reports?.close()
            finalOwner.revoke()
        case .hangUp, .ordinary, .renewalRefused, .attachedFailure:
            guard sendInteractionComplete() else {
                closePeer()
                finalize()
                return
            }
            // Media is off; the events channel stays open briefly for the
            // vendor's last usage.
            inGrace = true
            schedule(.grace, at: endedAt + Self.terminalGrace) { [weak self] in self?.finishGrace() }
        }
    }

    /// Sends interaction.complete if the events channel is open and the
    /// vendor has not ended its leg. Returns whether it was sent.
    @discardableResult
    private func sendInteractionComplete() -> Bool {
        guard !vendorTerminal, !mismatchedPeer, let peer, peer.isOpen,
              let bytes = try? GeminiOutboundEvent.interactionComplete.jsonData() else { return false }
        return peer.send(bytes) == .enqueued
    }

    private func finishGrace() {
        guard inGrace else { return }
        inGrace = false
        cancel(.grace)
        closePeer()
        finalize()
    }

    private func finalize() {
        decoder?.close()
        guard let reports, let reportDeadline else {
            reports?.close()
            finalOwner.revoke()
            return
        }
        finalOwner.sendFinal(queue: reports, sender: sender, deadline: reportDeadline)
    }

    // MARK: Timers

    private func schedule(_ slot: TimerSlot, at instant: ContinuousClock.Instant,
                          _ action: @escaping @MainActor () -> Void) {
        timers[slot]?.cancel()
        timers[slot] = environment.clock.schedule(at: instant) { [weak self] in
            self?.timers[slot] = nil
            action()
        }
    }

    private func cancel(_ slot: TimerSlot) {
        timers.removeValue(forKey: slot)?.cancel()
    }

    private static func underlying(_ error: any Error) -> any Error {
        (error as? ManagementTrackedCallError)?.underlying ?? error
    }
}

// MARK: - Test inspection

extension GeminiCallCompanion {
    var budgetForTesting: CallPayloadBudget { budget }
    var reportsForTesting: CallReportQueue? { reports }
    var passCutoffForTesting: ContinuousClock.Instant? { passClock?.cutoff }
    var lastRenewalFailureForTesting: ContinuousClock.Instant? { lastRenewalFailure }
    var reportDeadlineForTesting: ContinuousClock.Instant? { reportDeadline }
    var finalOwnerForTesting: GeminiFinalOwner { finalOwner }
}
