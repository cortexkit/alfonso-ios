import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// One candidate the transport dialled, and how far it got.
package struct DialAttempt: Sendable, Equatable {
    package let candidateID: String
    /// The last stage this candidate was seen in. For a losing candidate this is
    /// where it died; for the winner it is simply the last stage before ready.
    package var lastStage: String

    /// Rendered as `id (stage)`, or bare when no stage was ever reported.
    package var described: String {
        lastStage.isEmpty ? candidateID : "\(candidateID) (\(lastStage))"
    }

    package init(candidateID: String, lastStage: String) {
        self.candidateID = candidateID
        self.lastStage = lastStage
    }
}

/// One timed phase of a connection attempt.
package struct DialPhase: Sendable, Equatable {
    package let name: String
    package let milliseconds: Int
    /// Nil when the phase succeeded. A failed phase is still timed, because how
    /// long a failure took is often the whole finding.
    package let failure: String?

    package init(name: String, milliseconds: Int, failure: String?) {
        self.name = name
        self.milliseconds = milliseconds
        self.failure = failure
    }
}

/// What one connection attempt cost, phase by phase.
///
/// A slow connect is otherwise invisible: the app shows a spinner and then a
/// screen, and the seconds in between are spread across a rendezvous round trip,
/// a grant exchange, candidate dialling, a Noise handshake and a first call —
/// any one of which could own them. Attribution needs the phases separated, and
/// this is the only place they are all visible.
///
/// Kept for the LAST attempt only, and held in memory: it is a diagnostic, not a
/// record, and a phone on a cellular network cannot be attached to a debugger.
package struct DialTrace: Sendable {
    package let startedAt: Date
    package var phases: [DialPhase]
    package var outcome: String
    /// Every candidate the transport attempted, in order, each with the last
    /// stage it reached.
    ///
    /// Phase totals alone cannot tell one slow candidate from several fast
    /// failures ahead of it, and those need opposite fixes: the first is a
    /// budget problem, the second an ordering one. The stage adds WHERE a losing
    /// candidate died, which separates three more: a candidate that never
    /// connected points at the network between the devices, one that connected
    /// and failed the handshake points at trust material, and one that got
    /// further points at the session layer. Without it, all three read as
    /// "attempted, lost".
    package var attemptedCandidates: [DialAttempt]
    /// The candidate that produced the ready session, as reported by the
    /// transport rather than inferred from the network the phone is on.
    package var winningCandidate: String?
    /// Counters worth carrying alongside the durations, in the order recorded.
    ///
    /// A duration says how long something took; these say how many times it
    /// happened. A phase that is fast but repeated is invisible in a total, and
    /// looks identical to one that ran once.
    package var counters: [(name: String, value: Int)]
    /// Whether the app left the foreground while this dial was running.
    ///
    /// When it did, every duration here includes time the system spent with the
    /// app suspended, so the numbers describe the gap between starting a dial
    /// and coming back to it. They are reported with a warning rather than
    /// silently, because a wrong measurement is worse than a missing one: it
    /// sends whoever reads it hunting a fault in the network.
    package var wasSuspended: Bool
    /// Breadcrumbs from the relay path, in the order they happened.
    ///
    /// These answer "which side owns this failure" rather than "how long did it
    /// take", so they live beside the timings rather than in the message shown when a
    /// screen cannot load: a reader who has hit a problem needs one honest sentence,
    /// and a reader who is diagnosing one comes here. Putting them in the error text
    /// puts a paragraph of internals in front of everyone to serve the rarer case.
    package var diagnostics: [String] = []

    package var totalMilliseconds: Int {
        phases.reduce(0) { $0 + $1.milliseconds }
    }

    /// One line per phase, longest-running first, with the total last.
    ///
    /// Ordered by duration rather than by sequence because the question this
    /// answers is "what took the time", and a reader scanning a phone screen
    /// should not have to sort it themselves.
    package func report() -> String {
        // Phases alone do not decide whether there is anything to say: a dial that
        // failed before any phase completed can still have recorded which candidates
        // it tried, how far each got, and which side of the relay path refused it —
        // exactly the case worth reading. Every source of evidence has to be checked
        // here, or the report discards it at the moment it matters most.
        guard phases.isEmpty == false
            || attemptedCandidates.isEmpty == false
            || diagnostics.isEmpty == false
        else {
            return "no dial recorded yet"
        }
        let sorted = phases.sorted { $0.milliseconds > $1.milliseconds }
        var lines = sorted.map { phase -> String in
            let seconds = String(format: "%.2fs", Double(phase.milliseconds) / 1000)
            if let failure = phase.failure {
                return "\(seconds)  \(phase.name) — FAILED: \(failure)"
            }
            return "\(seconds)  \(phase.name)"
        }
        lines.append("")
        lines.append(String(format: "%.2fs  TOTAL — %@", Double(totalMilliseconds) / 1000, outcome))
        if wasSuspended {
            lines.append("NOT A VALID MEASUREMENT — the app was sent to the background"
                + " during this connection, so these durations include time the system"
                + " had it suspended. Reconnect without leaving the app to measure it.")
        }
        if attemptedCandidates.isEmpty == false {
            let described = attemptedCandidates.map(\.described).joined(separator: " → ")
            lines.append("attempted: \(described)")
        }
        if let winningCandidate {
            lines.append("won: \(winningCandidate)")
        }
        for counter in counters where counter.value != 0 {
            lines.append("\(counter.name): \(counter.value)")
        }
        if diagnostics.isEmpty == false {
            lines.append("")
            lines.append("relay path: " + diagnostics.joined(separator: " → "))
        }
        lines.append(startedAt.formatted(date: .abbreviated, time: .standard))
        return lines.joined(separator: "\n")
    }

    package init(startedAt: Date, phases: [DialPhase], outcome: String, attemptedCandidates: [DialAttempt], winningCandidate: String? = nil, counters: [(name: String, value: Int)], wasSuspended: Bool, diagnostics: [String] = []) {
        self.startedAt = startedAt
        self.phases = phases
        self.outcome = outcome
        self.attemptedCandidates = attemptedCandidates
        self.winningCandidate = winningCandidate
        self.counters = counters
        self.wasSuspended = wasSuspended
        self.diagnostics = diagnostics
    }
}

/// Accumulates phase timings across one connection attempt.
///
/// Uses a monotonic clock rather than wall time: a phone crossing a network
/// boundary can have its clock corrected mid-dial, which would otherwise produce
/// a negative or absurd duration and discredit the whole trace.
/// Watches for the app leaving the foreground while a dial is running.
///
/// iOS suspends a backgrounded app's work, and a monotonic clock keeps counting
/// through the suspension — so a dial interrupted by someone switching away is
/// charged for however long they were gone. Measured that way, a phase can
/// report tens of seconds while describing attention rather than the network,
/// and it reads as a catastrophic transport fault.
///
/// The elapsed time cannot be corrected after the fact, so the trace says the
/// measurement is unsound rather than reporting a number that looks precise.
package final class DialSuspensionWatch: @unchecked Sendable {
    private var observer: (any NSObjectProtocol)?
    private var didLeaveForeground = false
    private let lock = NSLock()

    package init() {
        #if canImport(UIKit)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            lock.lock()
            didLeaveForeground = true
            lock.unlock()
        }
        #endif
    }

    package var wasSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didLeaveForeground
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

package struct DialTraceRecorder {
    private var phases: [DialPhase] = []
    private let startedAt = Date()
    private let suspension = DialSuspensionWatch()
    private var attemptedCandidates: [DialAttempt] = []
    private var winningCandidate: String?
    private var counters: [(name: String, value: Int)] = []
    private var recordedDiagnostics: [String] = []

    /// Records a count worth reporting beside the durations.
    /// Records a relay-path breadcrumb for the diagnostics section.
    package mutating func noteDiagnostic(_ text: String) {
        recordedDiagnostics.append(text)
    }

    package mutating func note(_ name: String, value: Int) {
        counters.append((name: name, value: value))
    }

    /// Notes a candidate the transport is dialling, and the stage it has
    /// reached.
    ///
    /// A candidate publishes several stages as it progresses, so a repeat of the
    /// same candidate UPDATES its stage rather than appending: the sequence
    /// records which candidates were tried, and the stage records how far each
    /// got. Appending instead would make one slow candidate look like several
    /// attempts, which is the opposite diagnosis.
    package mutating func noteAttempt(candidateID: String, stage: String = "") {
        if attemptedCandidates.last?.candidateID == candidateID {
            if stage.isEmpty == false { attemptedCandidates[attemptedCandidates.count - 1].lastStage = stage }
            return
        }
        attemptedCandidates.append(DialAttempt(candidateID: candidateID, lastStage: stage))
    }

    /// Records which candidate reached a ready session.
    package mutating func noteWinner(candidateID: String) {
        winningCandidate = candidateID
    }

    package mutating func record(_ name: String, nanoseconds: UInt64, failure: String? = nil) {
        phases.append(DialPhase(
            name: name,
            milliseconds: Int(nanoseconds / 1_000_000),
            failure: failure))
    }

    /// Times one phase, recording it whether it succeeds or throws.
    ///
    /// A phase that fails is recorded and rethrown: a dial that spent twelve
    /// seconds failing tells you more than one that vanished from the trace.
    package mutating func time<T>(_ name: String, _ work: () async throws -> T) async rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let value = try await work()
            record(name, nanoseconds: DispatchTime.now().uptimeNanoseconds &- start)
            return value
        } catch {
            record(
                name,
                nanoseconds: DispatchTime.now().uptimeNanoseconds &- start,
                failure: String(describing: error).prefix(120).description)
            throw error
        }
    }

    package func finish(outcome: String) -> DialTrace {
        DialTrace(
            startedAt: startedAt,
            phases: phases,
            outcome: outcome,
            attemptedCandidates: attemptedCandidates,
            winningCandidate: winningCandidate,
            counters: counters,
            wasSuspended: suspension.wasSuspended,
            diagnostics: recordedDiagnostics)
    }

    package init() {}
}
