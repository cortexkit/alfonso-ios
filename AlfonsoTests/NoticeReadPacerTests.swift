import Foundation
import Testing
@testable import Alfonso

/// Records each read a pacer makes, with when it was made and what it was.
@MainActor private final class PacedReads {
    var made: [(name: String, at: ContinuousClock.Instant)] = []
    var count: Int { made.count }
    var names: [String] { made.map(\.name) }

    func record(_ name: String = "") { made.append((name, .now)) }
}

/// A pacer keeps the reads that one watch's notices start on one computer at
/// least `gap` apart: the first notice after a quiet spell reads at once, and
/// notices sooner than the gap share one read once it has passed.
@MainActor
struct NoticeReadPacerTests {
    @Test func aNoticeAfterAQuietSpellReadsAtOnce() {
        let pacer = NoticeReadPacer(gap: .seconds(60))
        let reads = PacedReads()
        pacer.noticed(0) { reads.record() }
        #expect(reads.count == 1)
    }

    /// Notices sooner than the gap don't read at once. One read covers them
    /// all, made no sooner than the gap after the last read, and no more.
    @Test func noticesWithinTheGapShareOneReadOnceItHasPassed() async {
        let gap = Duration.milliseconds(200)
        let pacer = NoticeReadPacer(gap: gap)
        let reads = PacedReads()
        for _ in 0..<5 { pacer.noticed(0) { reads.record() } }
        #expect(reads.count == 1, "notices within the gap read at once")
        #expect(await WatchTestSupport.eventually { reads.count == 2 }, "the notices within the gap were never read")
        try? await Task.sleep(for: .milliseconds(400))
        #expect(reads.count == 2, "the notices within the gap were read more than once")
        let spacing = reads.made[1].at - reads.made[0].at
        #expect(spacing >= gap, "the shared read came \(spacing) after the first, sooner than the gap")
    }

    /// Through a long burst of notices, every read is at least a gap after the
    /// one before it, and the burst's last notice is still read. Spacing is
    /// measured between the times the reads recorded, each taken just after
    /// the pacer stamped that read, so it allows one millisecond for that.
    @Test func readsStayAGapApartThroughALongBurst() async {
        let gap = Duration.milliseconds(150)
        let pacer = NoticeReadPacer(gap: gap)
        let reads = PacedReads()
        for index in 0..<30 {
            pacer.noticed(0) { reads.record("\(index)") }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(await WatchTestSupport.eventually { reads.names.last == "29" }, "the burst's last notice was never read")
        for (previous, next) in zip(reads.made, reads.made.dropFirst()) {
            #expect(next.at - previous.at >= gap - .milliseconds(1),
                    "two reads came \(next.at - previous.at) apart, sooner than the gap")
        }
    }

    /// A later notice's read replaces the one waiting, so the read made is the
    /// newest one asked for.
    @Test func theNewestReadAskedForIsTheOneMade() async {
        let pacer = NoticeReadPacer(gap: .milliseconds(100))
        let reads = PacedReads()
        pacer.noticed(0) { reads.record("first") }
        pacer.noticed(0) { reads.record("second") }
        pacer.noticed(0) { reads.record("third") }
        #expect(await WatchTestSupport.eventually { reads.count == 2 })
        #expect(reads.names == ["first", "third"])
    }

    /// One computer's pacing doesn't hold up another computer's reads.
    @Test func eachComputerIsPacedOnItsOwn() {
        let pacer = NoticeReadPacer(gap: .seconds(60))
        let reads = PacedReads()
        pacer.noticed(0) { reads.record("0") }
        pacer.noticed(1) { reads.record("1") }
        #expect(reads.names == ["0", "1"])
    }

    /// Cancelling, as when the watches stop, drops a read still waiting.
    @Test func cancellingDropsAWaitingRead() async {
        let pacer = NoticeReadPacer(gap: .milliseconds(100))
        let reads = PacedReads()
        pacer.noticed(0) { reads.record() }
        pacer.noticed(0) { reads.record() }
        pacer.cancel()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(reads.count == 1, "a cancelled read was made")
    }

    @Test func aZeroGapReadsOnEveryNotice() {
        let pacer = NoticeReadPacer(gap: .zero)
        let reads = PacedReads()
        for _ in 0..<3 { pacer.noticed(0) { reads.record() } }
        #expect(reads.count == 3)
    }

    /// Each store's default gap is the interval its regular poll runs at
    /// without a watch: five seconds for the agent list, asks and approval
    /// cards, three for the board on screen, fifteen for the check of every
    /// board's version, and ten for the Rooms list. The defaults are what the
    /// app runs with, so this reads them from the source.
    @Test func eachStorePacesToThePollItsWatchReplaced() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        #expect(try source("Alfonso/Fleet/AgentFleetStore.swift").contains("noticeReadGap: Duration = PollCadence.active"))
        #expect(try source("Alfonso/Asks/AskListViewModel.swift").contains("noticeReadGap: Duration = PollCadence.active"))
        #expect(try source("Alfonso/Elicitations/ElicitationStore.swift").contains("noticeReadGap: Duration = PollCadence.active"))
        let home = try source("Alfonso/Home/HomeShellLiveHost.swift")
        #expect(home.contains("boardNoticeGap: Duration = .seconds(HomeShellLiveCoordinator.backgroundBoardCheckInterval)"))
        #expect(home.contains("shownBoardNoticeGap: Duration = BoardDetailViewModel.pollInterval"))
        #expect(HomeShellLiveCoordinator.backgroundBoardCheckInterval == 15)
        #expect(BoardDetailViewModel.pollInterval == .seconds(3))
        #expect(try source("Alfonso/Rooms/RoomsViewModel.swift").contains("listNoticeReadGap: Duration = .seconds(10)"))
        #expect(PollCadence.active == .seconds(5))
    }
}
