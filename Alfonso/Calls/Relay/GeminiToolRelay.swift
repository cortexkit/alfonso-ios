import Foundation
import SubcFed

/// Relays the vendor's function calls for one Gemini call to the paired
/// computer as realtime.tool_call, and queues exactly one function_result
/// for each addressable call.
///
/// One ledger, keyed by the exact UTF-8 bytes of the vendor's call id, binds
/// each call's name and arguments for the whole call. When the vendor repeats
/// an id, changed or not, the repeat shares the first call's work and gets no
/// second dispatch and no extra result. Every call has a 15 s deadline counted
/// from its original receipt on the monotonic clock. The local result is
/// computed at that deadline, independently of anything still in flight.
///
/// The phone can change its connection in the middle of a call. A tool call
/// that hasn't left the phone waits a few seconds for the new connection. One
/// whose reply was lost with the old connection is asked again on the new one
/// under the same id: the computer runs an id once and gives every request
/// for it the same answer.
///
/// The computer gives a Fonso's answer out once, to the `check_replies` that
/// it answered first. When that reply is lost and the 15 seconds pass, a new
/// check would only hear "No answer yet.", and the voice would never say the
/// answer. So the phone goes on asking for the old id's result, keeps it, and
/// gives it to the voice's next `check_replies` instead of sending that one.
///
/// Hand-offs carry the person's finished words, so they run one at a time in
/// receipt order behind a barrier installed at receipt: the person lines
/// started before the hand-off are awaited to their stop, reported and
/// acknowledged before the hand-off is sent, and person lines started after
/// it are held out of ordinary reports until it settles. A hand-off whose
/// send may have happened keeps its barrier, past its local deadline, until
/// the computer's answer or its recorded outcome says how it ended.
///
/// The call owner feeds it decoded function_call events, the transcript
/// assembler after each update (once the report queue has taken that update),
/// the current catalog proof, the confirmation of the call, and its end.
@MainActor
final class GeminiToolRelay {
    nonisolated static let deadline: Duration = .seconds(15)
    /// How long a tool call that hasn't been sent waits for a connection to
    /// the computer, so the voice says that it can't be reached while the
    /// person still expects an answer.
    nonisolated static let connectionWindow: Duration = .seconds(5)
    /// How often the recorded outcome of a possibly sent call is read back.
    nonisolated static let settlementInterval: Duration = .seconds(10)

    /// The sentences the phone itself gives the vendor. Each is sent with
    /// is_error true.
    enum LocalResult: Sendable, Equatable {
        /// No reachable, eligible computer, or the call provably never left.
        case unreachable
        /// Invalid or oversized arguments or parameters.
        case rejected
        /// A line that the person said before a hand-off broke off.
        case lostLine
        /// The deadline passed or the outcome is uncertain.
        case timedOut
        /// A definite refusal or an unreadable answer.
        case failed

        func text(forTool name: String) -> String {
            switch (self, ToolName(name)) {
            case (.unreachable, _): "The computer can't be reached right now."
            case (.lostLine, _): "Not passed on: part of what the person said was lost. Ask them to say it again."
            case (_, .handOff): "Delivery not confirmed."
            case (.timedOut, .ask): "Lookup timed out. Offer to look into it properly instead."
            case (_, .ask): "The lookup failed."
            // Duplex asks for the Fonso's answers again and again, so one
            // failed try must not read like a tool that is gone.
            case (_, .checkReplies): "Couldn't look for an answer just now. Check again in a moment."
            case (_, .other): "That tool isn't available."
            }
        }
    }

    /// The relay could not keep a ledger entry or a waiting result within
    /// the call's budget. It has closed itself; the call ends locally
    /// incomplete.
    var onLocallyIncomplete: (() -> Void)?
    /// Raised whenever `isAskOutstanding` changes.
    var onAskOutstandingChange: ((Bool) -> Void)?
    /// Whether an ask has been received and its result not yet computed.
    private(set) var isAskOutstanding = false

    let callID: String

    private let capability: any GeminiCallCapability
    private let gate: GeminiGateState
    private let budget: CallPayloadBudget
    private let reports: CallReportQueue
    private let outbound: GeminiOutboundQueue
    private let clock: any CallReportClock
    private let now: @Sendable () -> ContinuousClock.Instant

    private var proof: GeminiCatalogProof?
    private var confirmed = false
    private var closed = false
    private var openLines: [GeminiTranscriptAssembler.OpenLine] = []
    private var transcript: GeminiTranscriptAssembler?
    /// The cut of the last hand-off that was stopped for a lost line. The voice
    /// knows of the lines lost before it and has the person say them again.
    private var toldOfLinesBefore: UInt64 = 0

    private var tools: [Data: Tool] = [:]
    /// Calls other than hand-offs waiting for the call's confirmation, in
    /// receipt order.
    private var undispatched: [Tool] = []
    /// Hand-offs whose barrier is still installed, in receipt order. Only the
    /// first may be prepared or sent.
    private var handOffs: [Tool] = []
    /// Results of earlier checks for replies that came after their 15 seconds,
    /// oldest first. Each goes to one of the voice's next checks.
    private var keptReplies: [(text: String, reservation: CallPayloadReservation)] = []

    /// `clock` schedules the deadlines and read-back pacing; `now` reads the
    /// same monotonic time from any thread, for the parameter builder and the
    /// gate's last check before the write.
    init(callID: String, capability: any GeminiCallCapability, gate: GeminiGateState,
         budget: CallPayloadBudget, reports: CallReportQueue, outbound: GeminiOutboundQueue,
         clock: any CallReportClock, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.callID = callID
        self.capability = capability
        self.gate = gate
        self.budget = budget
        self.reports = reports
        self.outbound = outbound
        self.clock = clock
        self.now = now
    }

    // MARK: Owner inputs

    /// The current positive proof for the pinned computer's installed
    /// session, or nil while none exists. A new one sends the calls that were
    /// waiting for it, in receipt order.
    func updateProof(_ proof: GeminiCatalogProof?) {
        self.proof = proof
        guard proof != nil, !closed else { return }
        for tool in tools.values.sorted(by: { $0.cut < $1.cut }) {
            switch tool.phase {
            case .unreached: dispatch(tool)
            case .dispatched: askAgain(tool)
            case .waiting, .preparing, .settled: break
            }
        }
    }

    /// The computer confirmed the call: calls received before it may now be
    /// sent if their deadline has not passed.
    func confirmAttachment() {
        guard !closed, !confirmed else { return }
        confirmed = true
        let waiting = undispatched
        undispatched = []
        for tool in waiting where tool.phase == .waiting {
            dispatch(tool)
        }
        advanceHandOffs()
    }

    /// The transcript after an update. Call it after the report queue has
    /// taken the same update, so a hand-off freezes the lines it is waiting
    /// for.
    func transcriptChanged(_ transcript: GeminiTranscriptAssembler) {
        openLines = transcript.openLines
        self.transcript = transcript
        advanceHandOffs()
    }

    /// Takes a decoded event. Function calls are consumed with their budget
    /// reservation; every other kind is left to the caller untouched.
    func receive(_ event: GeminiEvent) {
        switch event.kind {
        case let .functionCall(call):
            accept(call.address, arguments: call.arguments, rejection: nil, event: event)
        case let .functionCallRejected(address, rejection):
            accept(address, arguments: nil, rejection: rejection, event: event)
        case .functionCallUnaddressable:
            // No safe result address: no forward and no reply.
            budget.release(event.reservation)
        default:
            break
        }
    }

    /// End or cancellation. No further call is dispatched and no result is
    /// queued. A hand-off that may already have been sent keeps reading back
    /// its outcome, so its held person lines can still reach the final
    /// report; `discard` stops that too.
    func close() {
        guard !closed else { return }
        closed = true
        undispatched = []
        for tool in tools.values {
            tool.deadlineTimer?.cancel()
            tool.deadlineTimer = nil
            if tool.name == .handOff, tool.phase == .dispatched { continue }
            tool.stopWork()
            if tool.phase != .dispatched {
                tool.phase = .settled
                releaseBarrier(tool)
            }
        }
        handOffs.removeAll { $0.phase != .dispatched }
        for kept in keptReplies { budget.release(kept.reservation) }
        keptReplies = []
        updateAskOutstanding()
    }

    /// Stops every task, timer and read-back. Held person lines stay with
    /// the report queue, which is being shut down too.
    func discard() {
        close()
        for tool in tools.values { tool.stopWork() }
    }

    // MARK: Receipt

    private func accept(_ address: GeminiToolAddress, arguments: FedJSONObject?, rejection: GeminiToolRejection?,
                        event: GeminiEvent) {
        let key = Data(address.callID.utf8)
        guard !closed, tools[key] == nil else {
            budget.release(event.reservation)
            return
        }
        // The ledger entry keeps the event's payload while the call may still
        // be sent, plus one never-evicted entry for the id.
        let payload = budget.amount(of: event.reservation)?.bytes ?? 0
        do {
            try budget.resize(event.reservation, to: CallPayloadAmount(
                bytes: payload + key.count + address.name.utf8.count, ledgerEntries: 1))
            budget.transfer(event.reservation, to: .toolLedger)
        } catch {
            budget.release(event.reservation)
            failLocallyIncomplete()
            return
        }
        let tool = Tool(key: key, address: address, arguments: arguments, cut: event.ordinal,
                        receivedAt: event.receivedAt, deadline: event.receivedAt + Self.deadline,
                        reservation: event.reservation)
        tools[key] = tool
        updateAskOutstanding()

        if rejection != nil || arguments == nil {
            settle(tool, local: .rejected)
            return
        }
        if tool.name == .handOff, taints(tool.cut) {
            settleForLostLine(tool)
            return
        }

        if now() >= tool.deadline {
            settle(tool, local: .timedOut)
            return
        }
        if tool.name == .checkReplies, !keptReplies.isEmpty {
            let kept = keptReplies.removeFirst()
            budget.release(kept.reservation)
            tool.phase = .settled
            computeResult(tool, text: kept.text, isError: false)
            finishSettlement(tool)
            return
        }
        tool.deadlineTimer = clock.schedule(at: tool.deadline) { [weak self] in self?.deadlineReached(tool) }

        if tool.name == .handOff {
            // Installed before any suspension: person lines started after
            // this call stay out of ordinary reports until it settles.
            tool.hold = reports.holdPersonLines(after: tool.cut)
            handOffs.append(tool)
            advanceHandOffs()
        } else if confirmed {
            dispatch(tool)
        } else {
            undispatched.append(tool)
        }
    }

    private func taints(_ cut: UInt64) -> Bool {
        transcript?.taintsHandOff(cut: cut, told: toldOfLinesBefore) ?? false
    }

    /// Only this hand-off is stopped: the next one passes on what the person
    /// has said again.
    private func settleForLostLine(_ tool: Tool) {
        toldOfLinesBefore = max(toldOfLinesBefore, tool.cut)
        settle(tool, local: .lostLine)
    }

    // MARK: Hand-offs

    private func advanceHandOffs() {
        guard !closed, confirmed else { return }
        while let tool = handOffs.first {
            switch tool.phase {
            case .preparing, .unreached, .dispatched:
                return
            case .settled:
                handOffs.removeFirst()
                continue
            case .waiting:
                break
            }
            if taints(tool.cut) {
                settleForLostLine(tool)
                continue
            }
            // Every line started before the cut must stop first: a later
            // chunk can still contradict an earlier one.
            if openLines.contains(where: { $0.startOrdinal < tool.cut }) { return }
            tool.phase = .preparing
            guard let seq = reports.freezeForHandOff(cut: tool.cut) else {
                dispatch(tool)
                return
            }
            tool.task = Task { [weak self, reports] in
                let acknowledged = await reports.awaitAcknowledged(throughSeq: seq, deadline: tool.deadline)
                self?.reportsSettled(tool, acknowledged: acknowledged)
            }
            return
        }
    }

    private func reportsSettled(_ tool: Tool, acknowledged: Bool) {
        tool.task = nil
        guard tool.phase == .preparing, !closed else { return }
        guard acknowledged else {
            // The reports can no longer be acknowledged in time, so this
            // hand-off is never sent.
            settle(tool, local: now() >= tool.deadline ? .timedOut : .failed)
            return
        }
        if taints(tool.cut) {
            settleForLostLine(tool)
            return
        }
        dispatch(tool)
    }

    // MARK: Dispatch

    private func dispatch(_ tool: Tool) {
        guard !closed else { return }
        guard now() < tool.deadline else {
            settle(tool, local: .timedOut)
            return
        }
        // The parameter limit is checked with the longest possible elapsed
        // time, so the builder cannot fail on size after the time is known.
        guard let arguments = tool.arguments,
              (try? GeminiCallWire.toolCallParams(callID: callID, toolCallID: tool.address.callID,
                                                  name: tool.address.name, arguments: arguments,
                                                  elapsedMs: 14_999)) != nil else {
            settle(tool, local: .rejected)
            return
        }
        guard let proof else {
            awaitConnection(tool)
            return
        }
        tool.connectionTimer?.cancel()
        tool.connectionTimer = nil
        send(tool, arguments: arguments, under: proof)
    }

    /// Holds a call that hasn't left the phone until the computer is proved
    /// again, and answers it as unreachable if that takes too long.
    private func awaitConnection(_ tool: Tool) {
        tool.phase = .unreached
        guard tool.connectionTimer == nil else { return }
        tool.connectionTimer = clock.schedule(at: min(now() + Self.connectionWindow, tool.deadline)) { [weak self] in
            guard let self, tool.phase == .unreached else { return }
            self.settle(tool, local: self.now() >= tool.deadline ? .timedOut : .unreachable)
        }
    }

    /// Asks again for a call whose reply was lost, once the phone has another
    /// connection than the one it was lost on. Returns whether it did. After
    /// its 15 seconds only a check for replies is still asked for.
    @discardableResult
    private func askAgain(_ tool: Tool) -> Bool {
        guard !closed, tool.task == nil, let lostOn = tool.lostOn,
              tool.name == .checkReplies || (!tool.resultComputed && now() < tool.deadline),
              let arguments = tool.arguments, let proof, proof.serial != lostOn else { return false }
        tool.readBackTask?.cancel()
        tool.readBackTask = nil
        tool.readBackTimer?.cancel()
        tool.readBackTimer = nil
        send(tool, arguments: arguments, under: proof)
        return true
    }

    private func send(_ tool: Tool, arguments: FedJSONObject, under proof: GeminiCatalogProof) {
        let callID = self.callID
        let address = tool.address
        let receivedAt = tool.receivedAt
        let readNow = self.now
        // Without a lost reply nothing says that the computer has seen the id,
        // and it must not start work that nobody waits for.
        let mayBeLate = tool.name == .checkReplies && tool.lostOn != nil
        let makeParams: @Sendable () throws -> [String: any Sendable] = {
            let elapsed = Self.elapsedMilliseconds(from: receivedAt, to: readNow())
            guard elapsed < 15_000 || mayBeLate else { throw ToolDeadlinePassed() }
            return try GeminiCallWire.toolCallParams(callID: callID, toolCallID: address.callID, name: address.name,
                                                     arguments: arguments, elapsedMs: elapsed, asksForStoredResult: mayBeLate)
        }
        let allowed = gate.dispatchCheck(for: proof, on: capability, before: mayBeLate ? nil : tool.deadline)
        tool.phase = .dispatched
        tool.sentUnder = proof
        tool.task = Task { [weak self, capability] in
            let outcome: DispatchOutcome
            do {
                let reply = try await capability.callTracked(
                    method: FedOperation.realtimeToolCall.rawValue, installedSerial: proof.serial,
                    requireCatalog: proof.stamp, dispatchAllowed: allowed, makeParams: makeParams)
                outcome = .reply(reply.body)
            } catch {
                outcome = DispatchOutcome(error)
            }
            self?.dispatchFinished(tool, outcome)
        }
    }

    private func dispatchFinished(_ tool: Tool, _ outcome: DispatchOutcome) {
        tool.task = nil
        guard tool.phase == .dispatched else { return }
        switch outcome {
        case let .reply(body):
            settle(tool, answer: body)
        case .notSent where tool.lostOn != nil:
            // Only the repeat stayed here; the first request may be running.
            if proof == tool.sentUnder || !askAgain(tool) { readBack(tool) }
        case .notSent:
            guard !closed else {
                settle(tool, local: .unreachable)
                return
            }
            // The connection or its catalog changed before the request left.
            // The proof may already be renewed, or follows in a moment.
            if let proof, proof != tool.sentUnder { dispatch(tool) } else if now() >= tool.deadline {
                settle(tool, local: .timedOut)
            } else {
                awaitConnection(tool)
            }
        case .refused:
            settle(tool, local: .failed)
        case let .lost(effect):
            // Possibly sent: asked again on a newer connection. Otherwise the
            // result waits for the deadline unless the recorded outcome
            // answers first.
            tool.lostOn = tool.sentUnder?.serial
            if let effect { tool.effect = effect }
            if !askAgain(tool) { readBack(tool) }
        }
    }

    // MARK: Recorded outcome

    private func readBack(_ tool: Tool) {
        tool.readBackTimer = nil
        guard tool.phase == .dispatched, let effect = tool.effect else { return }
        // Only a hand-off's barrier and the reply to a check depend on a late
        // outcome; another call's result is settled at its deadline.
        guard tool.name == .handOff || (!closed && (!tool.resultComputed || tool.name == .checkReplies)) else { return }
        guard let serial = proof?.serial else {
            scheduleReadBack(tool)
            return
        }
        tool.readBackTask = Task { [weak self, capability] in
            let settled = await capability.installedSettledMutation(
                effect: effect, method: FedOperation.realtimeToolCall.rawValue,
                timeout: Self.settlementInterval, installedSerial: serial)
            self?.readBackFinished(tool, settled)
        }
    }

    private func scheduleReadBack(_ tool: Tool) {
        tool.readBackTimer = clock.schedule(at: clock.now + Self.settlementInterval) { [weak self] in
            self?.readBack(tool)
        }
    }

    private func readBackFinished(_ tool: Tool, _ settled: SettledMutation) {
        tool.readBackTask = nil
        guard tool.phase == .dispatched else { return }
        switch settled {
        case let .reply(body): settle(tool, answer: body)
        case .refused: settle(tool, local: .failed)
        case .notSent: settle(tool, local: .unreachable)
        case .indeterminate where tool.name == .checkReplies:
            // The next connection can still ask for its stored result.
            tool.effect = nil
            computeResult(tool, local: .timedOut)
        case .indeterminate: settle(tool, local: .timedOut)
        case .unknown: scheduleReadBack(tool)
        }
    }

    // MARK: Results

    private func deadlineReached(_ tool: Tool) {
        tool.deadlineTimer = nil
        switch tool.phase {
        case .waiting, .preparing, .unreached:
            // Never sent, so the barrier goes with the local result.
            settle(tool, local: .timedOut)
        case .dispatched:
            // The send may have happened: the barrier stays until its
            // outcome is known.
            computeResult(tool, local: .timedOut)
        case .settled:
            break
        }
    }

    /// The call's outcome is definite: compute its result if it is still due
    /// and lift its hand-off barrier.
    private func settle(_ tool: Tool, answer body: Data) {
        if let answer = try? GeminiCallWire.toolResult(body) {
            tool.phase = .settled
            // A late error has given nothing out, so nothing is kept of it.
            if tool.name == .checkReplies, !answer.isError, tool.resultComputed || now() >= tool.deadline { keep(answer.text) }
            computeResult(tool, text: answer.text, isError: answer.isError)
            finishSettlement(tool)
        } else {
            settle(tool, local: .failed)
        }
    }

    /// The text isn't looked at: also a note about progress can end with "No
    /// answer yet.", and the computer won't give it again.
    private func keep(_ text: String) {
        guard !closed else { return }
        do {
            keptReplies.append((text, try budget.reserve(.bytes(text.utf8.count), for: .waitingResults)))
        } catch {
            failLocallyIncomplete()
        }
    }

    private func settle(_ tool: Tool, local result: LocalResult) {
        tool.phase = .settled
        computeResult(tool, local: result)
        finishSettlement(tool)
    }

    private func finishSettlement(_ tool: Tool) {
        tool.stopWork()
        tool.deadlineTimer?.cancel()
        tool.deadlineTimer = nil
        // The ledger keeps only the id once nothing more can be sent.
        try? budget.resize(tool.reservation, to: CallPayloadAmount(
            bytes: tool.key.count + tool.address.name.utf8.count, ledgerEntries: 1))
        releaseBarrier(tool)
        advanceHandOffs()
    }

    private func releaseBarrier(_ tool: Tool) {
        guard let hold = tool.hold else { return }
        tool.hold = nil
        reports.releaseHold(hold)
    }

    private func computeResult(_ tool: Tool, local result: LocalResult) {
        computeResult(tool, text: result.text(forTool: tool.address.name), isError: true)
    }

    /// Computes the call's one result. An expired deadline wins over an
    /// answer arriving at the same time; a closed call gets no result.
    private func computeResult(_ tool: Tool, text: String, isError: Bool) {
        guard !tool.resultComputed else { return }
        tool.resultComputed = true
        defer { updateAskOutstanding() }
        guard !closed else { return }
        var text = text
        var isError = isError
        if now() >= tool.deadline {
            text = LocalResult.timedOut.text(forTool: tool.address.name)
            isError = true
        }
        guard let bytes = try? GeminiOutboundEvent.functionResult(tool.address, isError: isError, text: text)
            .jsonData() else { return }
        let reservation: CallPayloadReservation
        do {
            reservation = try budget.reserve(.bytes(bytes.count), for: .waitingResults)
        } catch {
            failLocallyIncomplete()
            return
        }
        outbound.enqueue(bytes, reservation: reservation)
    }

    private func updateAskOutstanding() {
        let outstanding = !closed && tools.values.contains { $0.name == .ask && !$0.resultComputed }
        guard outstanding != isAskOutstanding else { return }
        isAskOutstanding = outstanding
        onAskOutstandingChange?(outstanding)
    }

    private func failLocallyIncomplete() {
        guard !closed else { return }
        close()
        onLocallyIncomplete?()
    }

    nonisolated static func elapsedMilliseconds(from start: ContinuousClock.Instant,
                                                to end: ContinuousClock.Instant) -> UInt64 {
        let components = (end - start).components
        guard components.seconds >= 0, components.attoseconds >= 0 else { return 0 }
        return UInt64(components.seconds) * 1_000 + UInt64(components.attoseconds / 1_000_000_000_000_000)
    }
}

// MARK: - Ledger entries

extension GeminiToolRelay {
    fileprivate enum ToolName: Equatable {
        case handOff, ask, checkReplies, other

        init(_ name: String) {
            switch name {
            case "hand_off": self = .handOff
            case "ask": self = .ask
            case "check_replies": self = .checkReplies
            default: self = .other
            }
        }
    }

    @MainActor
    fileprivate final class Tool {
        enum Phase {
            /// Not handed to the computer yet.
            case waiting
            /// A hand-off waiting for its reports to be acknowledged.
            case preparing
            /// Ready to send, but the computer can't be reached. It hasn't
            /// left the phone.
            case unreached
            /// Handed to the tracked call: it may have been sent.
            case dispatched
            /// The outcome is definite, or the call was never sent.
            case settled
        }

        let key: Data
        let address: GeminiToolAddress
        let name: ToolName
        let arguments: FedJSONObject?
        /// The function_call's delivery ordinal. A hand-off covers the person
        /// lines started before it.
        let cut: UInt64
        let receivedAt: ContinuousClock.Instant
        let deadline: ContinuousClock.Instant
        let reservation: CallPayloadReservation
        var phase = Phase.waiting
        var resultComputed = false
        var hold: CallReportQueue.HandOffHold?
        var effect: String?
        /// The proof the newest request was prepared under.
        var sentUnder: GeminiCatalogProof?
        /// The connection on which a request that may have arrived lost its
        /// reply.
        var lostOn: UInt64?
        var deadlineTimer: CallReportTimer?
        var connectionTimer: CallReportTimer?
        var readBackTimer: CallReportTimer?
        var task: Task<Void, Never>?
        var readBackTask: Task<Void, Never>?

        init(key: Data, address: GeminiToolAddress, arguments: FedJSONObject?, cut: UInt64,
             receivedAt: ContinuousClock.Instant, deadline: ContinuousClock.Instant,
             reservation: CallPayloadReservation) {
            self.key = key
            self.address = address
            name = ToolName(address.name)
            self.arguments = arguments
            self.cut = cut
            self.receivedAt = receivedAt
            self.deadline = deadline
            self.reservation = reservation
        }

        func stopWork() {
            task?.cancel()
            task = nil
            readBackTask?.cancel()
            readBackTask = nil
            readBackTimer?.cancel()
            readBackTimer = nil
            connectionTimer?.cancel()
            connectionTimer = nil
        }
    }

    /// How a dispatched tool call ended, sorted from the tracked call.
    fileprivate enum DispatchOutcome {
        case reply(Data)
        /// Provably never reached the computer.
        case notSent
        /// A definite refusal or an unreadable answer.
        case refused
        /// Possibly sent; the reply was lost.
        case lost(effect: String?)

        init(_ error: any Error) {
            let tracked = error as? ManagementTrackedCallError
            let underlying = tracked?.underlying ?? error
            if underlying.provedNotSent {
                self = .notSent
            } else if GeminiCallWire.refusal(underlying) != nil || underlying.managementCode != nil
                        || (underlying.unwrappingUndispatched as? ManagementCallError)?.malformedReply == true {
                self = .refused
            } else {
                self = .lost(effect: tracked?.lostReplyEffect)
            }
        }
    }

    /// The parameter builder ran at or after the 15 s deadline.
    fileprivate struct ToolDeadlinePassed: Error {}
}
