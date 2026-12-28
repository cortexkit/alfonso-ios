import Foundation
import Network
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The computer's listener allows one source address 12 handshakes back to back and
/// then one every 10 seconds, and past that closes the connection without a word.
/// These pin the phone's copy of that budget: the same burst, and a refill never
/// faster than the computer's.
struct HandshakeTokenBucketTests {
    private let second: UInt64 = 1_000_000_000
    /// A realistic monotonic start, well clear of zero.
    private let start: UInt64 = 5_000_000_000_000
    private var interval: UInt64 { HandshakeTokenBucket.refillIntervalNanos }

    @Test func theNumbersStayInsideTheMacsLimit() {
        #expect(HandshakeTokenBucket.capacity == 12)
        #expect(HandshakeTokenBucket.macRefillIntervalNanos == 10 * second)
        // Strictly slower than the computer, so a difference in network delay between
        // two handshakes can't bring them closer together than the computer allows.
        #expect(HandshakeTokenBucket.refillIntervalNanos > HandshakeTokenBucket.macRefillIntervalNanos)
    }

    @Test func twelveBackToBackSucceedAndTheThirteenthIsRefused() {
        var bucket = HandshakeTokenBucket(now: start)
        for index in 1...12 {
            #expect(bucket.take(1, now: start) == true, "handshake \(index) of a full bucket was refused")
        }
        #expect(bucket.take(1, now: start) == false, "a 13th back-to-back handshake was allowed")
        #expect(bucket.tokens == 0)
    }

    @Test func oneMoreIsAllowedOneIntervalLaterAndNoSooner() {
        var bucket = HandshakeTokenBucket(now: start)
        for _ in 1...12 { _ = bucket.take(1, now: start) }

        #expect(bucket.take(1, now: start + interval - 1) == false,
                "a token came back before the interval had passed")
        #expect(bucket.take(1, now: start + interval) == true,
                "no token came back after the interval")
        #expect(bucket.take(1, now: start + interval) == false,
                "one interval bought more than one handshake")
    }

    /// Over ten minutes of trying every second, the count never runs ahead of
    /// what the computer allows (12 plus one per 10 seconds), and it reaches exactly
    /// 12 plus one per interval here: never more generous than the computer, and no
    /// stingier than the margin.
    @Test func neverMoreThanTheMacAllowsOverALongWindow() {
        var bucket = HandshakeTokenBucket(now: start)
        var admitted = 0
        for secondIndex in UInt64(0)..<600 {
            let now = start + secondIndex * second
            if bucket.take(1, now: now) { admitted += 1 }
            let macAllows = 12 + Int(secondIndex * second / HandshakeTokenBucket.macRefillIntervalNanos)
            #expect(admitted <= macAllows, "\(admitted) handshakes by \(secondIndex)s, the computer allows \(macAllows)")
        }
        #expect(admitted == 12 + Int(599 * second / interval))
    }

    /// Time spent full earns nothing: an hour idle still allows only 12 at once.
    @Test func idleTimeWhileFullIsNotBanked() {
        var bucket = HandshakeTokenBucket(now: start)
        let later = start + 3_600 * second
        for _ in 1...12 { #expect(bucket.take(1, now: later) == true) }
        #expect(bucket.take(1, now: later) == false)
        #expect(bucket.take(1, now: later + interval - 1) == false)
    }

    @Test func aRequestForSeveralIsAllOrNone() {
        var bucket = HandshakeTokenBucket(now: start)
        for _ in 1...11 { _ = bucket.take(1, now: start) }
        #expect(bucket.take(2, now: start) == false)
        #expect(bucket.tokens == 1, "a refused request still spent tokens")
    }

    @Test func theWaitForTheNextTokenIsReported() {
        var bucket = HandshakeTokenBucket(now: start)
        #expect(bucket.nanosUntilNextToken(now: start) == 0)
        for _ in 1...12 { _ = bucket.take(1, now: start) }
        #expect(bucket.nanosUntilNextToken(now: start + 3 * second) == interval - 3 * second)
    }
}

struct HandshakePacerTests {
    private let macA = String(repeating: "ab", count: 32)
    private let macB = String(repeating: "cd", count: 32)

    @Test func eachMacHasItsOwnBudget() {
        let clock = ManualClock()
        let pacer = HandshakePacer(now: { clock.now })
        for _ in 1...12 { _ = pacer.admit(handshakes: 1, macKey: macA) }

        #expect(pacer.admit(handshakes: 1, macKey: macA).admitted == false)
        #expect(pacer.remaining(macKey: macB) == 12, "spending one computer's budget drained another's")
        // The same key in another case is the same computer.
        #expect(pacer.remaining(macKey: macA.uppercased()) == 0)
    }

    @Test func aRefusalNamesWhatIsLeftAndWhenMoreComes() {
        let clock = ManualClock()
        let pacer = HandshakePacer(now: { clock.now })
        let first = pacer.admit(handshakes: 1, macKey: macA)
        #expect(first.traceNote == "handshake pacing: 11 of 12 handshake tokens left")
        for _ in 1...11 { _ = pacer.admit(handshakes: 1, macKey: macA) }
        clock.advance(seconds: 3)
        let refused = pacer.admit(handshakes: 1, macKey: macA)
        #expect(refused.admitted == false)
        let wait = (HandshakeTokenBucket.refillIntervalNanos - 3_000_000_000) / 1_000_000_000
        #expect(refused.traceNote
            == "handshake pacing: direct dial skipped, 0 of 12 handshake tokens left, next in \(wait)s")
    }

    @Test func aResetStartsEveryMacFull() {
        let clock = ManualClock()
        let pacer = HandshakePacer(now: { clock.now })
        for _ in 1...12 { _ = pacer.admit(handshakes: 1, macKey: macA) }
        pacer.reset()
        #expect(pacer.remaining(macKey: macA) == 12)
    }
}

/// The budget as the dial ladder applies it: what is charged, when a dial is
/// refused, and that a refused dial never reaches the transport.
///
/// Drives the real ladder with its network-touching parts replaced: the learned
/// addresses and the observed subnet are fixed,
/// the TCP race is scripted, and the transport connect is counted rather than
/// performed.
struct HandshakePacingDialTests {
@Test func aDialSkippedForPacingNeverReachesTheTransport() async throws {
        let harness = try DialHarness()
        for _ in 1...12 { _ = harness.pacer.admit(handshakes: 1, macKey: HandshakePacingDialTestsHelpers.macKey) }

        await #expect(throws: HandshakePacingError.self) {
            _ = try await harness.client.ensureClientForTesting()
        }
        #expect(harness.recorder.connects == 0, "a paced dial reached the transport connect")
        #expect(harness.recorder.races == 1, """
            the paced dial should stop at the handshake after one address race; a second \
            race means it fell through to the relay fallback
            """)
        #expect(await harness.client.lastDialPaced)
        let report = await harness.client.lastDialTrace?.report() ?? ""
        #expect(report.contains("direct dial skipped, 0 of 12 handshake tokens left"), "\(report)")
        #expect(report.contains(HandshakePacingError.readerMessage), "\(report)")
    }

    /// Three addresses raced, one handshake started: only the handshake is charged.
    @Test func aDialChargesOneTokenAndTheTCPRaceNone() async throws {
        let harness = try DialHarness()

        _ = try await harness.client.ensureClientForTesting()

        #expect(harness.recorder.connects == 1)
        #expect(harness.recorder.racedAddressCounts == [3])
        #expect(harness.recorder.remainingDuringRace == [12], "the TCP race consumed tokens")
        #expect(harness.pacer.remaining(macKey: HandshakePacingDialTestsHelpers.macKey) == 11,
                "one handshake should cost exactly one token")
        #expect(await harness.client.lastDialPaced == false)
    }

    /// The local dial can spend the last listener token and still fall back:
    /// the relay handshake does not use the computer's limited direct listener.
    @Test func aRelayFallbackDoesNotNeedAnotherDirectToken() async throws {
        let harness = try DialHarness(connectFails: true)
        for _ in 1...11 { _ = harness.pacer.admit(handshakes: 1, macKey: HandshakePacingDialTestsHelpers.macKey) }

        _ = try await harness.client.ensureClientForTesting()
        #expect(harness.candidateRecorder.dialledCandidates == [
            ["lan-learned-0"], [WANDialHarness.relayCandidateID],
        ])
        #expect(harness.recorder.connects == 2)
        #expect(harness.recorder.races == 1, "the relay fallback re-raced a failed local address")
        #expect(harness.pacer.remaining(macKey: HandshakePacingDialTestsHelpers.macKey) == 0)
        #expect(await harness.client.connectedVia == .relay)
    }

    /// Even with listener budget left, the fallback is relay-only. A direct
    /// candidate beside it would leave a minted relay grant unattended if it won.
    @Test func aRelayFallbackDoesNotSpendRemainingDirectBudget() async throws {
        let harness = try DialHarness(connectFails: true)
        for _ in 1...10 { _ = harness.pacer.admit(handshakes: 1, macKey: HandshakePacingDialTestsHelpers.macKey) }

        _ = try await harness.client.ensureClientForTesting()
        #expect(harness.recorder.connects == 2)
        #expect(harness.candidateRecorder.dialledCandidates == [
            ["lan-learned-0"], [WANDialHarness.relayCandidateID],
        ])
        #expect(harness.pacer.remaining(macKey: HandshakePacingDialTestsHelpers.macKey) == 1)
    }

@Test func aNetworkChangeStartsTheBudgetAfresh() async throws {
        let harness = try DialHarness()
        for _ in 1...12 { _ = harness.pacer.admit(handshakes: 1, macKey: HandshakePacingDialTestsHelpers.macKey) }

        await harness.client.networkPathDidChange()

        #expect(harness.pacer.remaining(macKey: HandshakePacingDialTestsHelpers.macKey) == 12)
        _ = try await harness.client.ensureClientForTesting()
        #expect(harness.recorder.connects == 1, "the first dial after a network change was held back")
    }

    /// A settings or credential teardown stays on the same network, and so on the
    /// same source address the computer is still counting.
    @Test func anOrdinaryTeardownKeepsTheBudget() async throws {
        let harness = try DialHarness()
        for _ in 1...12 { _ = harness.pacer.admit(handshakes: 1, macKey: HandshakePacingDialTestsHelpers.macKey) }

        await harness.client.disconnect()

        #expect(harness.pacer.remaining(macKey: HandshakePacingDialTestsHelpers.macKey) == 0)
    }

    /// The transport bar is what the Connection screen and every surface show.
    @MainActor
    @Test func theTransportBarSaysAReconnectIsComing() async throws {
        let harness = try DialHarness()
        for _ in 1...12 { _ = harness.pacer.admit(handshakes: 1, macKey: HandshakePacingDialTestsHelpers.macKey) }
        _ = try? await harness.client.ensureClientForTesting()

        let environment = AppEnvironment(
            managementClient: harness.client,
            transportDescription: "before",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        await environment.refreshTransportPath()

        #expect(environment.transportDescription == HandshakePacingError.readerMessage)
    }
}

/// How a paced dial reads, and what it means for a send and a poll.
struct HandshakePacingPresentationTests {
    private let paced = HandshakePacingError(nanosUntilNextToken: 4_000_000_000)

    @Test func theRemedySaysAReconnectIsComing() {
        #expect(FedManagementClient.remedy(for: paced) == "Reconnecting in a few seconds.")
        #expect(FedManagementClient.remedy(for: UndispatchedCallError(paced))
            == "Reconnecting in a few seconds.")
        let summary = FedManagementClient.dialFailureSummary(paced, relayNote: nil)
        #expect(summary == "Reconnecting in a few seconds.")
        #expect(summary.contains("reach") == false)
    }

    /// A message held back by the pacing waits for its next try, and its mark
    /// says a reconnect is coming rather than that the computer can't be reached.
    @Test func aPacedMessageSaysAReconnectIsComing() {
        for error in [paced, UndispatchedCallError(paced)] as [any Error] {
            let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date())
            #expect(problem.kind == .waiting)
            #expect(problem.title == "Reconnecting")
        }
    }

    /// Nothing was sent, so the message is safe to send again.
    @Test func aPacedSendWasNeverSent() {
        #expect(SendFailureDisposition(paced) == .notEnqueued)
        #expect(SendFailureDisposition(UndispatchedCallError(paced)) == .notEnqueued)
    }

    @Test func aPacedDialIsNotAPermanentRefusal() {
        #expect(ManagementCallError.isPermanentRefusal(paced) == false)
        #expect(ManagementCallError.isPermanentRefusal(UndispatchedCallError(paced)) == false)
    }
}
