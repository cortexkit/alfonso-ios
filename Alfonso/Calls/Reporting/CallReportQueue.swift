import Foundation
import SubcFed

// MARK: - Clock

/// Monotonic time for one call's reports. The queue reads the current instant
/// and asks for main-actor callbacks at later instants; tests drive both by
/// hand, so no assertion depends on wall-clock delays.
@MainActor
protocol CallReportClock: AnyObject {
    var now: ContinuousClock.Instant { get }
    /// Runs `action` at `deadline` unless the returned timer is cancelled first.
    func schedule(at deadline: ContinuousClock.Instant, _ action: @escaping @MainActor () -> Void) -> CallReportTimer
}

extension CallReportClock {
    /// Waits until `deadline` on this clock. Returns false if the task was
    /// cancelled first.
    func sleep(until deadline: ContinuousClock.Instant) async -> Bool {
        let wake = ClockWake()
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
private final class ClockWake {
    var continuation: CheckedContinuation<Bool, Never>?
    var timer: CallReportTimer?

    func resume(_ value: Bool) {
        timer?.cancel()
        timer = nil
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// A scheduled callback. Cancelling it more than once does nothing.
@MainActor
final class CallReportTimer {
    private(set) var isCancelled = false
    private let onCancel: (@MainActor () -> Void)?

    init(onCancel: (@MainActor () -> Void)? = nil) {
        self.onCancel = onCancel
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        onCancel?()
    }
}

/// The production clock. ContinuousClock keeps counting while the device
/// sleeps, so a deadline measured on it is never postponed by sleep.
@MainActor
final class ContinuousCallReportClock: CallReportClock {
    var now: ContinuousClock.Instant { ContinuousClock.now }

    func schedule(at deadline: ContinuousClock.Instant, _ action: @escaping @MainActor () -> Void) -> CallReportTimer {
        let task = Task { @MainActor in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            action()
        }
        return CallReportTimer { task.cancel() }
    }
}

// MARK: - Send and settlement seam

/// One write the queue asks for. Its parameters are built once, when the
/// report or final is frozen, and every retry sends exactly these again.
struct CallReportRequest: Sendable {
    enum Kind: Sendable, Hashable {
        case report(seq: UInt64)
        case final
    }

    let kind: Kind
    /// Identity-free parameters, already checked by the real parameter encoder.
    let params: [String: any Sendable]
    /// Compact encoded size of `params` on that encoder.
    let encodedBytes: Int

    var method: String {
        switch kind {
        case .report: FedOperation.realtimeCallReport.rawValue
        case .final: FedOperation.realtimeCallEnded.rawValue
        }
    }
}

/// What became of one send or one read-back of a lost reply.
enum CallReportOutcome: Sendable {
    /// A success body, live or read back by effect, as the transport returns
    /// it after unwrapping the envelope. The queue reads the acknowledgement
    /// from it with the strict Calls reader; anything else in it is ignored.
    case reply(Data)
    /// The success reply could not be read, live or retained.
    case malformedReply
    /// The computer refused the request, with the refusal's class as sent.
    /// Nil means the refusal carried no class.
    case refused(GeminiCallWire.Refusal.RefusalClass?)
    /// The request provably never reached the computer.
    case notSent
    /// The transport settled the request as possibly delivered.
    case indeterminate
    /// The request may have been sent and its reply was lost. `effect` names
    /// the record to read the outcome back from, when the transport gave one.
    case lost(effect: String?)
    /// A read-back that could not answer yet.
    case unknown
}

/// How the queue reaches the computer. The call owner supplies both closures
/// and keeps every write behind its own gate; the queue only decides what to
/// send and when.
struct CallReportTransport {
    /// Sends the request once.
    var send: @MainActor (CallReportRequest) async -> CallReportOutcome
    /// Reads back the outcome of an earlier send by its effect id, waiting
    /// at most the given time. It never sends anything.
    var settle: @MainActor (CallReportRequest, _ effect: String, _ timeout: Duration) async -> CallReportOutcome
}

// MARK: - Queue

/// The ordered reports for one Gemini call, and its final call_ended body.
///
/// It batches usage events, transcript lines and said ids into numbered
/// call_report requests and sends them head-of-line, one at a time, resending
/// the identical bytes under the original seq until the computer acknowledges
/// that seq. Everything lives in memory for this call only: nothing is
/// persisted and nothing survives the call. It holds no UI or app-lifecycle
/// state; the call owner feeds it events, pauses it while it may not write,
/// gives it the reporting cutoff and closes it.
///
/// Person lines are reported in the order they started. A hand-off may hold
/// the person lines that started after its cut out of every ordinary report
/// until the hand-off settles; usage, voice lines and said ids keep flowing.
@MainActor
final class CallReportQueue {
    /// Why the queue made the call locally incomplete. Reports accepted
    /// before it keep draining.
    enum IncompleteReason: Error, Equatable, Sendable {
        /// A unit could not fit an empty report on the real encoder.
        case unitDoesNotFit
        /// The call's payload budget would have been exceeded.
        case budgetOverflow
    }

    /// What admitting one unit did.
    enum Admission: Equatable, Sendable {
        case accepted
        /// The queue no longer takes units (finishing, ended or incomplete).
        case notAccepting
        case locallyIncomplete(IncompleteReason)
    }

    /// Why the queue stopped for good. After any of these it writes nothing.
    enum End: Equatable, Sendable {
        /// The computer acknowledged the final; the failure code it reported,
        /// if any, is passed on.
        case finalAcknowledged(failureCode: String?)
        /// An ordinary report was refused with a permanent, missing or unknown
        /// class. The call is locally incomplete and gets no final.
        case reportRefused
        /// The final was refused with a permanent, missing or unknown class.
        case finalRefused
        /// The computer has already ended the call.
        case computerEnded
        /// Held person lines could not fit the final and their hand-off was
        /// still unresolved at the cutoff. No final was sent.
        case unresolvedHandOffAtCutoff
        /// The reporting cutoff passed.
        case cutoff
        /// The call owner closed the queue.
        case closed
        /// The final could not be built on the real encoder.
        case finalUnbuildable
    }

    /// A hand-off's hold on the person lines that started after its cut.
    struct HandOffHold: Hashable, Sendable {
        fileprivate let id: UInt64
        let cut: UInt64
    }

    nonisolated static let freezeDelay: Duration = .seconds(10)
    nonisolated static let retryInterval: Duration = .seconds(10)
    nonisolated static let usageLimit = 64
    nonisolated static let lineLimit = 256
    nonisolated static let finalReportLimit = 64

    let callID: String
    var onLocallyIncomplete: ((IncompleteReason) -> Void)?
    var onEnd: ((End) -> Void)?
    var onFinalServiceCause: ((VoiceServiceCause) -> Void)?

    private(set) var end: End?
    /// Every seq up to this one has been acknowledged.
    private(set) var acknowledgedThrough: UInt64 = 0
    private(set) var incomplete: IncompleteReason?
    /// True once the final has been sent at least once and so may have left.
    private(set) var finalMayHaveLeft = false

    private let budget: CallPayloadBudget
    private let clock: any CallReportClock
    private let transport: CallReportTransport

    // Encoded sizes that do not depend on contents, from the real encoder.
    private let emptyReportBytes: Int
    private let emptyFinalBytes: Int
    private let callIDMemberBytes: Int

    private enum Phase { case collecting, finishing }
    private var phase = Phase.collecting

    private var nextSeq: UInt64 = 1
    private var pending = Pending()
    private var freezeTimer: CallReportTimer?
    private var frozen: [Batch] = []
    private var final: CallReportRequest?
    private var finalPredictedBytes: Int?

    /// Finished person lines waiting behind an earlier-started line that may
    /// still be the person's, in start order.
    private var waiting: [Unit] = []
    private var openPersonStarts: [UInt64] = []
    /// Person lines held out of ordinary reports by a hand-off, in start order.
    private var held: [Unit] = []
    private var holds: [UInt64: UInt64] = [:]
    private var nextHoldID: UInt64 = 1

    private var paused = false
    private var cutoff: ContinuousClock.Instant?
    private var cutoffTimer: CallReportTimer?
    private var retry = RetryState()
    private var retryTimer: CallReportTimer?
    private var attemptToken: UInt64?
    private var nextToken: UInt64 = 1
    private var tasks: [UInt64: Task<Void, Never>] = [:]

    private struct Waiter {
        let seq: UInt64
        let continuation: CheckedContinuation<Bool, Never>
        let timer: CallReportTimer
    }
    private var waiters: [UInt64: Waiter] = [:]
    private var nextWaiterID: UInt64 = 1

    init(callID: String, budget: CallPayloadBudget, clock: any CallReportClock,
         transport: CallReportTransport) throws {
        self.callID = callID
        self.budget = budget
        self.clock = clock
        self.transport = transport
        let empty = GeminiCallWire.Report(seq: 1, usage: [], transcript: [], said: [])
        emptyReportBytes = try Self.encodedSize(GeminiCallWire.callReportParams(callID: callID, report: empty),
                                                .realtimeCallReport)
        emptyFinalBytes = try Self.encodedSize(GeminiCallWire.callEndedParams(callID: callID, reports: []),
                                               .realtimeCallEnded)
        // `{"call_id":"…"}` minus its braces, plus the comma after it.
        callIDMemberBytes = try FedJSONValue.object(["call_id": .string(callID)]).jsonData().count - 1
    }

    // MARK: Units in

    /// Takes a whole usage event. The queue owns `reservation` from here on,
    /// whatever the result; it must cover only the event's report space.
    @discardableResult
    func admitUsage(_ event: GeminiUsageEvent, reservation: CallPayloadReservation) -> Admission {
        admit(slot: .usage, usage: [event.object], reservation: reservation)
    }

    /// Takes a said id after its speech was enqueued. The queue owns
    /// `reservation` (the id's report space, not its ledger entry).
    @discardableResult
    func admitSaid(_ sayID: String, reservation: CallPayloadReservation) -> Admission {
        admit(slot: .said, said: [sayID], reservation: reservation)
    }

    /// Takes the assembler's resolutions and the lines it still has open.
    /// Voice lines enter reports at once. A person line waits until every
    /// earlier-started line that may be the person's has stopped intact, been
    /// damaged or the call has ended, so person lines keep their start order.
    @discardableResult
    func applyTranscript(_ resolutions: [GeminiTranscriptResolution],
                         openLines: [GeminiTranscriptAssembler.OpenLine]) -> Admission {
        var result = Admission.accepted
        for resolution in resolutions {
            guard case let .line(line) = resolution else { continue }
            guard isAccepting else {
                budget.release(line.reservation)
                if result == .accepted { result = .notAccepting }
                continue
            }
            let unit: Unit
            switch makeUnit(slot: .transcript, transcript: line.chunks,
                            personStart: line.speaker == .person ? line.startOrdinal : nil,
                            reservation: line.reservation) {
            case let .success(made): unit = made
            case let .failure(reason):
                budget.release(line.reservation)
                markIncomplete(reason)
                result = .locallyIncomplete(reason)
                continue
            }
            if let start = unit.personStart {
                let index = waiting.firstIndex { ($0.personStart ?? 0) > start } ?? waiting.endIndex
                waiting.insert(unit, at: index)
            } else if case let .locallyIncomplete(reason) = enterReports(unit) {
                result = .locallyIncomplete(reason)
            }
        }
        openPersonStarts = openLines.filter(\.mayBePerson).map(\.startOrdinal)
        if case let .locallyIncomplete(reason) = releaseWaiting(all: false), result == .accepted {
            result = .locallyIncomplete(reason)
        }
        return result
    }

    // MARK: Hand-off seam

    /// Holds every person line that starts after `cut` out of ordinary
    /// reports until `releaseHold` is called for this hold. Call it when the
    /// hand-off's function_call is received, before any suspension.
    func holdPersonLines(after cut: UInt64) -> HandOffHold {
        let hold = HandOffHold(id: nextHoldID, cut: cut)
        nextHoldID += 1
        if end == nil { holds[hold.id] = cut }
        return hold
    }

    /// The hand-off settled definitively (or was never dispatched). Lines no
    /// other hold covers rejoin ordinary reports in start order.
    func releaseHold(_ hold: HandOffHold) {
        guard holds.removeValue(forKey: hold.id) != nil, end == nil else { return }
        var released: [Unit] = []
        while let first = held.first, !isHeld(first) {
            released.append(held.removeFirst())
        }
        guard !released.isEmpty else { return }
        if final != nil {
            // The final may already have left; it cannot change now.
            released.forEach { budget.release($0.reservation) }
            return
        }
        for unit in released {
            if case .locallyIncomplete = enterPending(unit) { break }
        }
        if phase == .finishing {
            freezePending()
            evaluateFinal()
        }
        pump()
    }

    /// Freezes at once the pending report if it holds a person line started
    /// before `cut`, and returns the highest seq of any unacknowledged report
    /// (new, frozen earlier or in flight) holding such a line. Nil only when
    /// no such report exists. Call it after every line started before the
    /// cut has resolved.
    func freezeForHandOff(cut: UInt64) -> UInt64? {
        guard end == nil else { return nil }
        if phase == .collecting, let start = pending.minPersonStart, start < cut {
            freezePending()
            pump()
        }
        return frozen.last { ($0.minPersonStart ?? .max) < cut }?.seq
    }

    /// Waits until every report through `seq` is acknowledged. Returns false
    /// at `deadline`, when the task is cancelled, or as soon as no ordinary
    /// acknowledgement can come any more (a refusal, the final, an end).
    func awaitAcknowledged(throughSeq seq: UInt64, deadline: ContinuousClock.Instant) async -> Bool {
        if acknowledgedThrough >= seq { return true }
        guard end == nil, final == nil, clock.now < deadline, !Task.isCancelled else { return false }
        let id = nextWaiterID
        nextWaiterID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let timer = clock.schedule(at: deadline) { [weak self] in self?.resolveWaiter(id, with: false) }
                waiters[id] = Waiter(seq: seq, continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolveWaiter(id, with: false) }
        }
    }

    // MARK: Owner inputs

    /// Stops starting sends and read-backs, for example while the app is
    /// suspended or the computer is unreachable. Freezing continues.
    func pause() {
        paused = true
    }

    /// Allows sends again, at the next due retry tick.
    func resume() {
        paused = false
        pump()
    }

    /// The instant after which nothing may be sent. A later call replaces it.
    func setCutoff(_ instant: ContinuousClock.Instant) {
        guard end == nil else { return }
        cutoff = instant
        cutoffTimer?.cancel()
        cutoffTimer = nil
        if clock.now >= instant {
            cutoffReached()
        } else {
            cutoffTimer = clock.schedule(at: instant) { [weak self] in self?.cutoffReached() }
        }
    }

    /// Vetoes every further send, for good.
    func close() {
        finish(.closed)
    }

    /// The computer has already ended the call: write nothing more.
    func computerEnded() {
        finish(.computerEnded)
    }

    /// The call is over: take no more units, freeze what is pending, drain the
    /// oldest reports until the final fits, then send one immutable final.
    func beginFinal() {
        guard end == nil, phase == .collecting else { return }
        phase = .finishing
        freezeTimer?.cancel()
        freezeTimer = nil
        _ = releaseWaiting(all: true)
        freezePending()
        evaluateFinal()
        pump()
    }

    // MARK: Test inspection

    var unacknowledgedSeqsForTesting: [UInt64] { frozen.map(\.seq) }
    var heldLineCountForTesting: Int { held.count }
    var waitingLineCountForTesting: Int { waiting.count }
    var finalForTesting: CallReportRequest? { final }
    var finalPredictedBytesForTesting: Int? { finalPredictedBytes }
    var runningTasksForTesting: [Task<Void, Never>] { Array(tasks.values) }

    /// The pending report's encoded size as the queue predicts it, or nil
    /// when nothing is pending.
    var pendingPredictedBytesForTesting: Int? {
        pending.isEmpty ? nil : pending.predictedBytes(emptyBytes: emptyReportBytes, seq: nextSeq)
    }
}

// MARK: - Batching

extension CallReportQueue {
    fileprivate enum Slot: CaseIterable {
        case usage, transcript, said
    }

    /// One unit admitted whole: a usage event, all chunks of one utterance,
    /// or one said id.
    fileprivate struct Unit {
        let slot: Slot
        let usage: [FedJSONObject]
        let transcript: [GeminiCallWire.TranscriptLine]
        let said: [String]
        /// Compact encoded bytes of the unit's array elements plus the commas
        /// between them, measured on the real encoder.
        let elementBytes: Int
        /// The start ordinal of a person line; nil for anything else.
        let personStart: UInt64?
        let reservation: CallPayloadReservation

        var count: Int { usage.count + transcript.count + said.count }
    }

    /// The report being filled. Its predicted size is exact because the
    /// compact encoding of an array is its elements joined by commas.
    fileprivate struct Pending {
        var usage: [FedJSONObject] = []
        var transcript: [GeminiCallWire.TranscriptLine] = []
        var said: [String] = []
        var elementBytes: [Slot: Int] = [:]
        var minPersonStart: UInt64?
        var reservation: CallPayloadReservation?

        var isEmpty: Bool { usage.isEmpty && transcript.isEmpty && said.isEmpty }

        func count(_ slot: Slot) -> Int {
            switch slot {
            case .usage: usage.count
            case .transcript: transcript.count
            case .said: said.count
            }
        }

        /// `emptyBytes` is the encoded size of an empty report numbered 1.
        func predictedBytes(emptyBytes: Int, seq: UInt64) -> Int {
            var total = emptyBytes + String(seq).utf8.count - 1
            for slot in Slot.allCases where count(slot) > 0 {
                total += elementBytes[slot, default: 0]
            }
            return total
        }

        func fits(adding unit: Unit, emptyBytes: Int, seq: UInt64) -> Bool {
            var next = self
            next.add(unit)
            return next.usage.count <= CallReportQueue.usageLimit
                && next.transcript.count <= CallReportQueue.lineLimit
                && next.predictedBytes(emptyBytes: emptyBytes, seq: seq) <= GeminiCallWire.reportByteLimit
        }

        mutating func add(_ unit: Unit) {
            // One comma separates this unit from elements already in its array.
            let separator = count(unit.slot) > 0 ? 1 : 0
            elementBytes[unit.slot, default: 0] += unit.elementBytes + separator
            usage += unit.usage
            transcript += unit.transcript
            said += unit.said
            if let start = unit.personStart { minPersonStart = min(minPersonStart ?? start, start) }
        }

        func report(seq: UInt64) -> GeminiCallWire.Report {
            GeminiCallWire.Report(seq: seq, usage: usage, transcript: transcript, said: said)
        }
    }

    /// A frozen report: immutable until acknowledged or the call ends.
    fileprivate struct Batch {
        let seq: UInt64
        let report: GeminiCallWire.Report
        let request: CallReportRequest
        /// Encoded size of this report inside final.reports, without call_id.
        let bodyBytes: Int
        let minPersonStart: UInt64?
        let reservation: CallPayloadReservation
    }

    fileprivate struct RetryState {
        var kind: CallReportRequest.Kind?
        var nextAttemptAt: ContinuousClock.Instant?
        /// The effect of the last send whose reply was lost, read back before
        /// the next send.
        var lostEffect: String?
    }

    private var isAccepting: Bool { end == nil && phase == .collecting && incomplete == nil }

    private func admit(slot: Slot, usage: [FedJSONObject] = [], said: [String] = [],
                       reservation: CallPayloadReservation) -> Admission {
        guard isAccepting else {
            budget.release(reservation)
            return .notAccepting
        }
        switch makeUnit(slot: slot, usage: usage, said: said, reservation: reservation) {
        case let .failure(reason):
            budget.release(reservation)
            markIncomplete(reason)
            return .locallyIncomplete(reason)
        case let .success(unit):
            let result = enterPending(unit)
            pump()
            return result
        }
    }

    /// Checks the unit alone in a report on the real encoder, in both the
    /// ordinary and the final envelope, and measures it.
    private func makeUnit(slot: Slot, usage: [FedJSONObject] = [], transcript: [GeminiCallWire.TranscriptLine] = [],
                          said: [String] = [], personStart: UInt64? = nil,
                          reservation: CallPayloadReservation) -> Result<Unit, IncompleteReason> {
        let count = usage.count + transcript.count + said.count
        let alone = GeminiCallWire.Report(seq: 1, usage: usage, transcript: transcript, said: said)
        guard count > 0,
              let params = try? GeminiCallWire.callReportParams(callID: callID, report: alone),
              let bytes = try? Self.encodedSize(params, .realtimeCallReport) else { return .failure(.unitDoesNotFit) }
        return .success(Unit(slot: slot, usage: usage, transcript: transcript, said: said,
                             elementBytes: bytes - emptyReportBytes, personStart: personStart,
                             reservation: reservation))
    }

    /// Routes a unit that is ready for reports: a person line after an
    /// unresolved hand-off's cut goes to the hold, everything else into the
    /// pending report.
    private func enterReports(_ unit: Unit) -> Admission {
        if isHeld(unit) {
            budget.transfer(unit.reservation, to: .heldPersonLines)
            let index = held.firstIndex { ($0.personStart ?? 0) > (unit.personStart ?? 0) } ?? held.endIndex
            held.insert(unit, at: index)
            return .accepted
        }
        return enterPending(unit)
    }

    private func isHeld(_ unit: Unit) -> Bool {
        guard let start = unit.personStart else { return false }
        return holds.values.contains { $0 <= start }
    }

    private func enterPending(_ unit: Unit) -> Admission {
        if !pending.isEmpty, !pending.fits(adding: unit, emptyBytes: emptyReportBytes, seq: nextSeq) {
            freezePending()
        }
        guard pending.fits(adding: unit, emptyBytes: emptyReportBytes, seq: nextSeq) else {
            budget.release(unit.reservation)
            markIncomplete(.unitDoesNotFit)
            return .locallyIncomplete(.unitDoesNotFit)
        }
        var next = pending
        next.add(unit)
        let target = next.predictedBytes(emptyBytes: emptyReportBytes, seq: nextSeq)
        do {
            // The unit's own reservation grows to cover what it adds to the
            // encoded report, then joins the report's, without a release in
            // between.
            if let reservation = pending.reservation {
                let current = budget.amount(of: reservation)?.bytes ?? 0
                try budget.resize(unit.reservation, to: .bytes(max(0, target - current)))
                budget.merge(unit.reservation, into: reservation)
            } else {
                try budget.resize(unit.reservation, to: CallPayloadAmount(bytes: target, batches: 1))
                budget.transfer(unit.reservation, to: .reports)
                next.reservation = unit.reservation
            }
        } catch {
            budget.release(unit.reservation)
            markIncomplete(.budgetOverflow)
            return .locallyIncomplete(.budgetOverflow)
        }
        let wasEmpty = pending.isEmpty
        pending = next
        if wasEmpty, phase == .collecting {
            freezeTimer?.cancel()
            freezeTimer = clock.schedule(at: clock.now + Self.freezeDelay) { [weak self] in
                guard let self else { return }
                freezeTimer = nil
                freezePending()
                pump()
            }
        }
        return .accepted
    }

    /// Releases finished person lines in start order: each waits while an
    /// earlier-started line that may be the person's is still open, unless
    /// the call has ended.
    private func releaseWaiting(all: Bool) -> Admission {
        let blocker = openPersonStarts.min()
        var result = Admission.accepted
        while let first = waiting.first {
            if !all, let blocker, let start = first.personStart, start > blocker { break }
            waiting.removeFirst()
            let admitted = enterReports(first)
            if case .locallyIncomplete = admitted { result = admitted }
        }
        pump()
        return result
    }

    /// Freezes the pending report under the next seq. Never freezes an empty
    /// report.
    private func freezePending() {
        freezeTimer?.cancel()
        freezeTimer = nil
        guard !pending.isEmpty, let reservation = pending.reservation else { return }
        let taken = pending
        pending = Pending()
        let seq = nextSeq
        let report = taken.report(seq: seq)
        do {
            let params = try GeminiCallWire.callReportParams(callID: callID, report: report)
            let bytes = try Self.encodedSize(params, .realtimeCallReport)
            guard bytes <= GeminiCallWire.reportByteLimit else { throw GeminiCallWire.RequestError.oversized }
            if bytes != taken.predictedBytes(emptyBytes: emptyReportBytes, seq: seq) {
                try? budget.resize(reservation, to: CallPayloadAmount(bytes: bytes, batches: 1))
            }
            frozen.append(Batch(seq: seq, report: report,
                                request: CallReportRequest(kind: .report(seq: seq), params: params, encodedBytes: bytes),
                                bodyBytes: bytes - callIDMemberBytes, minPersonStart: taken.minPersonStart,
                                reservation: reservation))
            nextSeq += 1
        } catch {
            // Only reachable if the prediction and the encoder disagree.
            budget.release(reservation)
            markIncomplete(.unitDoesNotFit)
        }
    }

    // MARK: Final

    /// Freezes the final once it fits: at most 64 reports and 1048576
    /// encoded bytes, with held person lines packed after every other report.
    /// Until then the oldest ordinary reports keep draining; when only held
    /// lines remain and they do not fit, the queue waits for their hand-off
    /// to settle or the cutoff.
    private func evaluateFinal() {
        guard end == nil, phase == .finishing, final == nil else { return }
        let packed = packHeld(firstSeq: nextSeq)
        let count = frozen.count + packed.count
        let bodies = frozen.map(\.bodyBytes).reduce(0, +) + packed.map(\.bodyBytes).reduce(0, +)
        let predicted = emptyFinalBytes + bodies + max(0, count - 1)
        guard count <= Self.finalReportLimit, predicted <= GeminiCallWire.endByteLimit else { return }
        let reports = frozen.map(\.report) + packed.map(\.report)
        do {
            let params = try GeminiCallWire.callEndedParams(callID: callID, reports: reports)
            let bytes = try Self.encodedSize(params, .realtimeCallEnded)
            final = CallReportRequest(kind: .final, params: params, encodedBytes: bytes)
            finalPredictedBytes = predicted
        } catch {
            finish(.finalUnbuildable)
            return
        }
        for unit in held { budget.transfer(unit.reservation, to: .reports) }
        nextSeq += UInt64(packed.count)
        // An ordinary send still in flight is part of the final now; its late
        // completion no longer decides anything.
        attemptToken = nil
        retry = RetryState()
        retryTimer?.cancel()
        retryTimer = nil
        failAllWaiters()
    }

    private func packHeld(firstSeq: UInt64) -> [(report: GeminiCallWire.Report, bodyBytes: Int)] {
        var batches: [(report: GeminiCallWire.Report, bodyBytes: Int)] = []
        var current = Pending()
        var seq = firstSeq
        func close() {
            let bytes = current.predictedBytes(emptyBytes: emptyReportBytes, seq: seq)
            batches.append((current.report(seq: seq), bytes - callIDMemberBytes))
            seq += 1
            current = Pending()
        }
        for unit in held {
            if !current.isEmpty, !current.fits(adding: unit, emptyBytes: emptyReportBytes, seq: seq) { close() }
            current.add(unit)
        }
        if !current.isEmpty { close() }
        return batches
    }

    // MARK: Sending

    /// Starts the next send if one is due: the final once frozen, otherwise
    /// the oldest unacknowledged report. One attempt at a time, at most one
    /// per retry interval for the same request.
    private func pump() {
        guard end == nil, !paused, attemptToken == nil else { return }
        let target: CallReportRequest
        if let final {
            target = final
        } else if let head = frozen.first {
            target = head.request
        } else {
            return
        }
        let now = clock.now
        if let cutoff, now >= cutoff { return }
        if retry.kind != target.kind { retry = RetryState(kind: target.kind) }
        if let due = retry.nextAttemptAt, now < due {
            retryTimer?.cancel()
            retryTimer = clock.schedule(at: due) { [weak self] in
                self?.retryTimer = nil
                self?.pump()
            }
            return
        }
        startAttempt(target, now: now)
    }

    private func startAttempt(_ target: CallReportRequest, now: ContinuousClock.Instant) {
        let token = nextToken
        nextToken += 1
        attemptToken = token
        retryTimer?.cancel()
        retryTimer = nil
        retry.nextAttemptAt = now + Self.retryInterval
        let effect = retry.lostEffect
        retry.lostEffect = nil
        var timeout = Self.retryInterval
        if let cutoff { timeout = min(timeout, cutoff - now) }
        let transport = transport
        tasks[token] = Task { @MainActor [self] in
            defer { self.tasks[token] = nil }
            if let effect {
                // A lost reply is read back first; the read-back is bounded
                // by this retry interval so the resend still fits in it.
                let settled = await transport.settle(target, effect, timeout)
                guard attemptToken == token else { return }
                if resolve(settled, for: target) {
                    attemptToken = nil
                    pump()
                    return
                }
                guard maySend(target) else {
                    retry.lostEffect = effect
                    attemptToken = nil
                    return
                }
            }
            if target.kind == .final { finalMayHaveLeft = true }
            let outcome = await transport.send(target)
            guard attemptToken == token else { return }
            attemptToken = nil
            if case let .lost(lostEffect) = outcome { retry.lostEffect = lostEffect }
            _ = resolve(outcome, for: target)
            pump()
        }
    }

    private func maySend(_ target: CallReportRequest) -> Bool {
        guard end == nil, !paused else { return false }
        if let cutoff, clock.now >= cutoff { return false }
        return target.kind == .final ? final != nil : final == nil
    }

    /// Applies one outcome to the request it belongs to. Returns true when
    /// the request is settled: acknowledged, or the queue ended. Every other
    /// outcome keeps the request for an identical resend at the next tick.
    private func resolve(_ outcome: CallReportOutcome, for target: CallReportRequest) -> Bool {
        switch outcome {
        case let .reply(body):
            switch target.kind {
            case let .report(seq):
                guard (try? GeminiCallWire.reportAck(body, expectedSeq: seq)) != nil else { return false }
                acknowledge(seq)
                return true
            case .final:
                // Only a matching call_id with status ended acknowledges the
                // final; an acked_seq never does.
                let failure: VoiceRefusal?
                do { failure = try GeminiCallWire.callEnded(body, callID: callID) } catch { return false }
                if let cause = failure?.serviceCause { onFinalServiceCause?(cause) }
                finish(.finalAcknowledged(failureCode: failure?.code))
                return true
            }
        case let .refused(refusalClass):
            guard refusalClass != .transient else { return false }
            finish(target.kind == .final ? .finalRefused : .reportRefused)
            return true
        case .malformedReply, .notSent, .indeterminate, .lost, .unknown:
            return false
        }
    }

    private func acknowledge(_ seq: UInt64) {
        guard final == nil, let head = frozen.first, head.seq == seq else { return }
        frozen.removeFirst()
        budget.release(head.reservation)
        acknowledgedThrough = seq
        retry = RetryState()
        retryTimer?.cancel()
        retryTimer = nil
        for (id, waiter) in waiters where waiter.seq <= seq { resolveWaiter(id, with: true) }
        if phase == .finishing { evaluateFinal() }
    }

    // MARK: Ending

    private func cutoffReached() {
        guard end == nil else { return }
        let heldUnfitted = phase == .finishing && final == nil && !held.isEmpty
        finish(heldUnfitted ? .unresolvedHandOffAtCutoff : .cutoff)
    }

    private func finish(_ reason: End) {
        guard end == nil else { return }
        end = reason
        for timer in [freezeTimer, retryTimer, cutoffTimer] { timer?.cancel() }
        freezeTimer = nil
        retryTimer = nil
        cutoffTimer = nil
        attemptToken = nil
        if let reservation = pending.reservation { budget.release(reservation) }
        for batch in frozen { budget.release(batch.reservation) }
        for unit in held + waiting { budget.release(unit.reservation) }
        pending = Pending()
        frozen = []
        held = []
        waiting = []
        holds = [:]
        failAllWaiters()
        onEnd?(reason)
    }

    private func markIncomplete(_ reason: IncompleteReason) {
        guard incomplete == nil else { return }
        incomplete = reason
        onLocallyIncomplete?(reason)
    }

    private func resolveWaiter(_ id: UInt64, with value: Bool) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(returning: value)
    }

    private func failAllWaiters() {
        for id in Array(waiters.keys) { resolveWaiter(id, with: false) }
    }

    private static func encodedSize(_ params: [String: any Sendable], _ operation: FedOperation) throws -> Int {
        try FedManagementClient.wireParams(params, harness: "", sessionID: "", callerDirectory: "",
                                           method: operation.rawValue).jsonData().count
    }
}
