import Foundation
import Testing
@testable import Alfonso

/// The dial trace exists to attribute a slow connect, so what it reports has to
/// survive the cases that actually occur: a phase that failed, a dial that never
/// reached the network, and a clock that moved underneath it.
struct DialTraceTests {

    /// The slowest phase leads, because "what took the time" is the question.
    ///
    /// Sequence order would bury a 12-second phase under four fast ones, and
    /// this is read on a phone screen by someone who should not have to sort it.
    @Test func phasesAreReportedSlowestFirst() {
        var recorder = DialTraceRecorder()
        recorder.record("rendezvous connect", nanoseconds: 4_000_000_000)
        recorder.record("device keys", nanoseconds: 50_000_000)
        recorder.record("relay grant", nanoseconds: 9_000_000_000)

        let lines = recorder.finish(outcome: "connected via relay").report()
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)

        #expect(lines[0].contains("relay grant"), "the 9s phase must lead, got: \(lines[0])")
        #expect(lines[1].contains("rendezvous connect"))
        #expect(lines[2].contains("device keys"))
    }

    /// A failed phase is still timed and still named.
    ///
    /// How long a failure took is often the whole finding — a dial that spent
    /// twelve seconds failing and one that failed instantly have the same
    /// outcome and completely different causes. Dropping it from the trace would
    /// hide the more expensive of the two.
    @Test func aFailedPhaseKeepsItsDurationAndReason() {
        var recorder = DialTraceRecorder()
        recorder.record("relay grant", nanoseconds: 12_000_000_000, failure: "barrier timeout")

        let report = recorder.finish(outcome: "failed").report()

        #expect(report.contains("12.00s"), "the failed phase must keep its duration")
        #expect(report.contains("barrier timeout"), "the failure reason must survive into the report")
        #expect(report.contains("FAILED"))
    }

    /// The total is the sum of the phases, so a reader can tell whether the
    /// phases account for the wait or whether time is unattributed.
    @Test func theTotalSumsThePhases() {
        var recorder = DialTraceRecorder()
        recorder.record("a", nanoseconds: 1_500_000_000)
        recorder.record("b", nanoseconds: 2_250_000_000)

        let trace = recorder.finish(outcome: "connected")

        #expect(trace.totalMilliseconds == 3_750)
        #expect(trace.report().contains("3.75s  TOTAL"))
    }

    /// An empty trace says so rather than rendering a confident 0.00s.
    ///
    /// A zero total would read as an instant connection, which is the opposite
    /// of what "nothing was measured" means.
    @Test func anEmptyTraceSaysNothingWasRecorded() {
        let trace = DialTraceRecorder().finish(outcome: "connected")
        #expect(trace.report() == "no dial recorded yet")
    }

    /// The attempt sequence is recorded, because phase totals cannot express it.
    ///
    /// One slow candidate and three fast failures ahead of a fourth can produce
    /// the same total, and they need opposite fixes — a budget change versus a
    /// reordering. Only the sequence distinguishes them.
    @Test func theAttemptSequenceAndWinnerAreReported() {
        var recorder = DialTraceRecorder()
        recorder.record("dial + handshake", nanoseconds: 8_000_000_000)
        recorder.noteAttempt(candidateID: "lan-learned-0")
        recorder.noteAttempt(candidateID: "relay-pipe7")
        recorder.noteWinner(candidateID: "relay-pipe7")

        let report = recorder.finish(outcome: "connected via relay").report()

        #expect(report.contains("attempted: lan-learned-0 → relay-pipe7"),
                "the order candidates were tried must survive, got: \(report)")
        #expect(report.contains("won: relay-pipe7"))
    }

    /// A candidate publishes several stages as it progresses, and the sequence
    /// records candidates rather than stages — so repeats collapse.
    ///
    /// Without this, one candidate moving through connect, authenticate and
    /// negotiate would read as three attempts, which is exactly the wrong
    /// conclusion: it would look like an ordering problem when it is one slow
    /// candidate.
    @Test func repeatedStagesOfOneCandidateCountOnceAndKeepTheLatestStage() {
        var recorder = DialTraceRecorder()
        recorder.noteAttempt(candidateID: "relay-pipe7", stage: "carrierConnect")
        recorder.noteAttempt(candidateID: "relay-pipe7", stage: "handshake")
        recorder.noteAttempt(candidateID: "relay-pipe7", stage: "negotiating")

        let trace = recorder.finish(outcome: "connected")

        #expect(trace.attemptedCandidates.map(\.candidateID) == ["relay-pipe7"])
        // The LAST stage, not the first: how far it got is the diagnostic.
        #expect(trace.attemptedCandidates.first?.lastStage == "negotiating")
    }

    /// A losing candidate reports where it died.
    ///
    /// "attempted, lost" is three different bugs wearing one label: a candidate
    /// that never connected implicates the network between the devices, one that
    /// connected and failed the handshake implicates trust material, and one
    /// that got further implicates the session layer. The stage is what tells
    /// them apart without a live network experiment.
    @Test func theStageALosingCandidateReachedIsReported() {
        var recorder = DialTraceRecorder()
        recorder.noteAttempt(candidateID: "lan-learned-0", stage: "carrierConnect")
        recorder.noteAttempt(candidateID: "relay-pipe7", stage: "negotiating")
        recorder.noteWinner(candidateID: "relay-pipe7")

        let report = recorder.finish(outcome: "connected via relay").report()

        #expect(report.contains("lan-learned-0 (carrierConnect)"), """
            the losing candidate must say how far it got, got: \(report)
            """)
        #expect(report.contains("relay-pipe7 (negotiating)"))
    }

    /// A candidate with no stage ever reported renders bare rather than with an
    /// empty bracket.
    @Test func aCandidateWithNoStageRendersWithoutBrackets() {
        var recorder = DialTraceRecorder()
        recorder.noteAttempt(candidateID: "lan-learned-0")

        let report = recorder.finish(outcome: "failed").report()

        #expect(report.contains("attempted: lan-learned-0"))
        #expect(report.contains("lan-learned-0 ()") == false)
    }

    /// A candidate re-tried after another one intervened is a genuine second
    /// attempt and must not collapse into the first.
    @Test func aCandidateRetriedAfterAnotherIsRecordedAgain() {
        var recorder = DialTraceRecorder()
        recorder.noteAttempt(candidateID: "lan-learned-0")
        recorder.noteAttempt(candidateID: "relay-pipe7")
        recorder.noteAttempt(candidateID: "lan-learned-0")

        let trace = recorder.finish(outcome: "failed")

        #expect(trace.attemptedCandidates.map(\.candidateID) == ["lan-learned-0", "relay-pipe7", "lan-learned-0"])
    }

    /// Every dial state that names a candidate must yield it, and the ones that
    /// do not must yield nothing.
    ///
    /// A state whose candidate went unread would silently drop an attempt from
    /// the sequence, and a dropped attempt is invisible — the trace would read
    /// as a cleaner dial than actually happened.
    @Test func candidateBearingStatesAreAllRead() {
        #expect(FedManagementClient.candidateID(of: .dialing(
            attemptID: "a", candidateID: "c1", stage: .carrierConnect)) == "c1")
        #expect(FedManagementClient.candidateID(of: .negotiating(
            attemptID: "a", candidateID: "c2")) == "c2")
        #expect(FedManagementClient.candidateID(of: .awaitingPeer(
            attemptID: "a", candidateID: "c3", pipeID: "p", untilEpochMs: 1)) == "c3")

        // ready names a session, not a candidate — reading one here would be
        // inventing it.
        #expect(FedManagementClient.candidateID(of: .ready(sessionID: "s")) == nil)
        #expect(FedManagementClient.candidateID(of: .idle) == nil)
        #expect(FedManagementClient.candidateID(of: .dormant) == nil)
    }

    /// A dial interrupted by backgrounding says its numbers are not valid.
    ///
    /// iOS suspends a backgrounded app, and the clock keeps running, so the
    /// durations then include however long someone was away. Reporting them
    /// plainly sends the reader hunting a network fault that does not exist —
    /// which is exactly what a 47-second phase did here. The elapsed time cannot
    /// be repaired after the fact, so the report refuses the number instead.
    @Test func aSuspendedDialIsMarkedInvalid() {
        let trace = DialTrace(
            startedAt: Date(),
            phases: [DialPhase(name: "dial + handshake", milliseconds: 47_060, failure: nil)],
            outcome: "connected via relay",
            attemptedCandidates: [],
            winningCandidate: nil,
            counters: [],
            wasSuspended: true)

        let report = trace.report()

        #expect(report.contains("NOT A VALID MEASUREMENT"), """
            a dial measured across a suspension must say so, got: \(report)
            """)
        #expect(report.contains("background"))
    }

    /// An uninterrupted dial carries no warning, so the warning stays meaningful.
    @Test func anUninterruptedDialCarriesNoWarning() {
        let trace = DialTrace(
            startedAt: Date(),
            phases: [DialPhase(name: "dial + handshake", milliseconds: 120, failure: nil)],
            outcome: "connected LAN-direct",
            attemptedCandidates: [],
            winningCandidate: nil,
            counters: [],
            wasSuspended: false)

        #expect(trace.report().contains("NOT A VALID MEASUREMENT") == false)
    }

    /// Counters ride alongside the durations.
    ///
    /// A phase that is individually fast but happens repeatedly is invisible in
    /// a duration total — it looks identical to one that ran once. The count is
    /// what separates them.
    @Test func countersAreReportedWithTheDurations() {
        var recorder = DialTraceRecorder()
        recorder.record("rendezvous (reused socket)", nanoseconds: 20_000_000)
        recorder.note("resyncs", value: 3)

        let report = recorder.finish(outcome: "connected via relay").report()

        #expect(report.contains("resyncs: 3"), "the counter must appear, got: \(report)")
    }

    /// A zero counter is omitted rather than printed.
    ///
    /// The report is read on a phone screen, and a line reading "resyncs: 0"
    /// costs space to say nothing happened. Absence carries that already.
    @Test func aZeroCounterIsNotPrinted() {
        var recorder = DialTraceRecorder()
        recorder.record("dial + handshake", nanoseconds: 40_000_000)
        recorder.note("resyncs", value: 0)

        #expect(recorder.finish(outcome: "connected").report().contains("resyncs") == false)
    }

    /// Timing wraps the work and records it either way.
    @Test func timingRecordsBothOutcomes() async throws {
        var recorder = DialTraceRecorder()

        let value = await recorder.time("succeeds") { 42 }
        #expect(value == 42)

        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await recorder.time("throws") { throw Boom() }
        }

        let report = recorder.finish(outcome: "failed").report()
        #expect(report.contains("succeeds"), "a successful phase must be recorded")
        #expect(report.contains("throws"), "a throwing phase must be recorded too")
        #expect(report.contains("FAILED"))
    }
}


/// The candidate recording must be INVOKED, not merely correct.
///
/// `candidateID(of:)` and the recorder are pure and fully tested above, and
/// every one of those tests passes against a client that never calls them:
/// deleting the recording block from `observe` leaves the whole suite green
/// while the trace silently loses the attempt sequence — which is the one part
/// of it that distinguishes a slow candidate from several fast failures.
///
/// The call site is inside a private method on an actor that needs the Keychain
/// and a live peer to construct, so no unit test can drive it. This reads the
/// source instead, and asserts it found the real file so it cannot pass by
/// examining nothing.
struct DialTraceCallSiteTests {

    /// The observer must feed both halves of the trace.
    @Test func theStateObserverRecordsAttemptsAndTheWinner() throws {
        let source = try clientSource()
        #expect(source.contains("observedCandidates.append(DialAttempt("), """
            no call recording the dialled candidate — the trace would report \
            phase totals with no attempt sequence, and those cannot tell one \
            slow candidate from several fast failures ahead of it
            """)
        #expect(source.contains("Self.stageName(of: state)"), """
            the stage each candidate reached is not recorded, so a losing \
            candidate cannot say whether it died at connect, at handshake or \
            later — three different faults reading as one
            """)
        #expect(source.contains("observedWinner = observedCandidates.last?.candidateID"),
                "the winning candidate must be recorded when the session goes ready")
        #expect(source.contains("Self.candidateID(of: state)"),
                "the observer must consult the candidate extractor rather than reimplement it")
    }

    /// Both trace outcomes must fold in what the transport reported.
    ///
    /// A failed dial that dropped its attempt sequence would be the worst case:
    /// the failures are exactly when the sequence matters most.
    @Test func bothOutcomesFoldInTheObservedCandidates() throws {
        let source = try clientSource()
        #expect(source.contains("finishTrace(trace, outcome: \"failed\")"),
                "a failed dial must still report which candidates were attempted")
        #expect(source.contains("finishTrace(\n            trace, outcome: \"connected"),
                "a successful dial must report the candidate sequence too")
        #expect(source.contains("recorder.noteAttempt(candidateID: attempt.candidateID"),
                "finishTrace must fold the observed candidates into the recorder")
    }

    /// A new attempt must not inherit the previous one's candidates.
    ///
    /// Without the reset, a reconnect would report every candidate the app had
    /// ever dialled, which reads as a far messier dial than actually happened.
    @Test func eachAttemptStartsWithAnEmptySequence() throws {
        let source = try clientSource()
        #expect(source.contains("observedCandidates = []"),
                "each dial must clear the previous attempt's candidate sequence")
        #expect(source.contains("observedWinner = nil"),
                "each dial must clear the previous attempt's winner")
    }

    /// The resync count must actually be read from the live socket.
    ///
    /// It answers whether the control socket re-establishes itself mid-session,
    /// which repeats the whole handshake with no delay between attempts. A trace
    /// that omits it cannot tell a recurring cost from a hazard that never
    /// fires — both look like a clean dial.
    @Test func theResyncCountIsCarriedInTheTrace() throws {
        let source = try clientSource()
        #expect(source.contains("timing.note(\"resyncs\", value: await rdv.resyncCount)"),
                "the resync count is not recorded, so a socket that re-established itself repeatedly would look identical to one that never did")
    }

    /// The scan must be reading the real file, or every check above passes over
    /// an empty string — the same failure this file exists to catch.
    @Test func theScanReachesTheClientSource() throws {
        let source = try clientSource()
        #expect(source.count > 5_000, "expected the client source, read \(source.count) characters")
        #expect(source.contains("actor FedManagementClient"))
        #expect(source.contains("private func observe("))
    }

    private func clientSource() throws -> String {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        return try String(contentsOf: path, encoding: .utf8)
    }
}
