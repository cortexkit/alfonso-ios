import Testing
import Foundation
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The poll cadence slows while the app is open and untouched.
///
/// Backgrounding already stops polling. This covers the case backgrounding does
/// not: an app left OPEN on a desk, paying the full rate across four surfaces for
/// a screen nobody is reading.
struct PollCadenceTests {

    /// A reader who is present gets the fast cadence.
    @Test func apresentReaderPollsFast() {
        #expect(PollCadence.interval(idleSeconds: 0) == PollCadence.active)
        #expect(PollCadence.interval(idleSeconds: PollCadence.idleAfter - 1) == PollCadence.active)
    }

    /// An untouched app slows down.
    @Test func anuntouchedAppSlowsDown() {
        #expect(PollCadence.interval(idleSeconds: PollCadence.idleAfter) == PollCadence.idle)
        #expect(PollCadence.interval(idleSeconds: 3600) == PollCadence.idle)
    }

    /// The slow cadence is genuinely slower, and the threshold is not instant.
    ///
    /// Guards the two ways this could be shipped as a no-op: equal intervals, or a
    /// threshold of zero that decays a reader who is actively looking.
    @Test func thetwoTiersDiffer() {
        #expect(PollCadence.idle > PollCadence.active, """
            the idle cadence is not slower than the active one, so nothing is saved
            """)
        #expect(PollCadence.idleAfter > 0, """
            the app decays immediately, so a reader watching a surface sees it \
            go stale while they look at it
            """)
    }
}

/// Deadline waits retain the active/idle cadence without periodic checking.
///
/// The property that matters is the SNAP-BACK: a reader who returns mid-wait must
/// not sit through the remainder of a decayed interval. Waiting out a whole
/// interval and then re-reading would satisfy every cadence test above and still
/// leave the reader waiting up to half a minute.
@MainActor
struct PollWaitTests {

    /// A present reader waits only the active interval.
    @Test func areturningReaderIsNotMadeToWait() async {
        var slept = Duration.zero
        // Present throughout: the wait should end at the active deadline.
        await ProjectsViewModel.waitForNextPoll(
            idleSeconds: { 0 },
            sleep: { slept += $0 })

        #expect(slept <= .seconds(5), """
            the wait ran past the active cadence, so a present reader is polled \
            more slowly than intended
            """)
    }

    /// An untouched app waits the longer interval.
    @Test func anuntouchedAppWaitsLonger() async {
        var slept = Duration.zero
        await ProjectsViewModel.waitForNextPoll(
            idleSeconds: { 600 },
            sleep: { slept += $0 })

        #expect(slept >= PollCadence.idle, """
            the idle wait ended early, so the saving is not taken
            """)
    }

    /// Interaction part-way through a decayed wait ends it early.
    ///
    /// An activity signal interrupts the single idle sleep before its deadline.
    @Test func atouchDuringAnIdleWaitEndsItEarly() async {
        var slept = Duration.zero
        var idle: TimeInterval = 600

        await ProjectsViewModel.waitForNextPoll(
            idleSeconds: { idle },
            sleep: { elapsed in
                #expect(elapsed == .seconds(30))
                slept += .seconds(3)
                idle = 0
            })

        #expect(slept < PollCadence.idle, """
            the wait ignored the activity signal and ran the idle interval to its end
            """)
        #expect(slept == .seconds(3))
    }

    @Test func anIdleDeadlineNeedsOnlyOneWake() async {
        var sleeps: [Duration] = []
        await ProjectsViewModel.waitForNextPoll(idleSeconds: { 600 }, sleep: { sleeps.append($0) })
        #expect(sleeps == [.seconds(30)])
    }

    @Test func crossingIntoIdleExtendsTheDeadlineOnce() async {
        var idle: TimeInterval = 119
        var sleeps: [Duration] = []
        await ProjectsViewModel.waitForNextPoll(idleSeconds: { idle }, sleep: {
            sleeps.append($0)
            idle = 124
        })
        #expect(sleeps == [.seconds(5), .seconds(25)])
    }
}
