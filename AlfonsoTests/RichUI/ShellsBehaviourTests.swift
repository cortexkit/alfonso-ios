import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ShellOutputLayoutTests {
    @Test func fittingLinesStartAtTheTopAndOverflowFollowsTheBottom() {
        #expect(ShellOutputLayout.anchor(for: .lines, fitting: true) == .topLeading)
        #expect(ShellOutputLayout.anchor(for: .lines, fitting: false) == .bottom)
    }

    @Test func terminalScreensStartAtTheTopLeftEvenWhenTheyOverflow() {
        #expect(ShellOutputLayout.anchor(for: .pty, fitting: true) == .topLeading)
        #expect(ShellOutputLayout.anchor(for: .pty, fitting: false) == .topLeading)
        #expect(ShellOutputLayout.inset == 16)
    }
}

/// A shell row built in a test, for rules the samples don't reach.
enum ShellRows {
    static func make(
        _ id: String, agent: String? = "agent-alf", holder: String = "agent", revision: Int64 = 1,
        state: String = "running", kind: String = "background", startedAtMs: Int64 = 1_000_000,
        lastOutputAtMs: Int64? = nil, endedAtMs: Int64? = nil, exitCode: Int64? = nil, endReason: String? = nil,
        remotePhase: String? = nil, title: String? = "Run focused tests", command: String = "cargo test",
        executionID: String? = nil, session: String? = nil, stoppedBy: String? = nil
    ) -> ShellRow {
        ShellRow(
            taskId: id, revision: revision,
            holder: ShellHolder(kind: holder, agentId: agent, scopeRef: nil, executionId: executionID, harness: nil),
            session: session, callId: nil, title: title, command: command, commandTruncated: nil, cwd: "/work",
            kind: kind, remote: remotePhase.map { ShellRemote(jobId: "job", host: nil, phase: $0) },
            state: state, startedAtMs: startedAtMs, lastOutputAtMs: lastOutputAtMs, endedAtMs: endedAtMs,
            outputBytes: .zero, exit: exitCode.map { ShellExit(code: $0, signal: nil) },
            endReason: endReason, stoppedBy: stoppedBy)
    }
}

struct ShellListStateTests {
    /// A resync part out of order can't be trusted: it throws, which closes
    /// the watch, and the list held stays as it was.
    @Test func aResyncPartOutOfOrderThrowsAndKeepsTheList() throws {
        var state = ShellListState()
        state.replace(with: [ShellRows.make("a")])
        #expect(throws: ShellListState.ApplyError.self) {
            try state.apply(.resync(reason: "initial", part: 1, final: true, rows: [ShellRows.make("b")], cursor: "c1"))
        }
        #expect(Set(state.rows.keys) == ["a"])
        try state.apply(.resync(reason: "initial", part: 0, final: false, rows: [ShellRows.make("b")], cursor: nil))
        #expect(throws: ShellListState.ApplyError.self) {
            try state.apply(.resync(reason: "initial", part: 2, final: true, rows: [], cursor: "c1"))
        }
        #expect(Set(state.rows.keys) == ["a"] && state.cursor == nil)
    }

    /// An older revision never replaces a newer one, a row no agent owns is
    /// never held, and an unknown notice type changes nothing but the cursor.
    @Test func olderRevisionsAndUnattributedRowsAreIgnored() throws {
        var state = ShellListState()
        try state.apply(.resync(reason: "initial", part: 0, final: true,
                                rows: [ShellRows.make("a", revision: 3), ShellRows.make("u", agent: nil, holder: "unattributed")],
                                cursor: "c1"))
        #expect(Set(state.rows.keys) == ["a"])
        try state.apply(.upsert(ShellRows.make("a", revision: 2, state: "ended"), cursor: "c2"))
        #expect(state.rows["a"]?.state == "running" && state.cursor == "c2")
        try state.apply(.upsert(ShellRows.make("u2", agent: "", holder: "unattributed"), cursor: "c3"))
        #expect(state.rows["u2"] == nil)
        try state.apply(.unknown(type: "progress", cursor: "c4"))
        #expect(Set(state.rows.keys) == ["a"] && state.cursor == "c4")
    }

    /// Running and queued shells come first, newest started first; ended
    /// ones after them, latest ended first.
    @Test func runningShellsComeBeforeEndedOnes() {
        var state = ShellListState()
        state.replace(with: [
            ShellRows.make("old-run", startedAtMs: 1),
            ShellRows.make("ended-early", state: "ended", startedAtMs: 5, endedAtMs: 10),
            ShellRows.make("new-run", startedAtMs: 9),
            ShellRows.make("ended-late", state: "ended", startedAtMs: 2, endedAtMs: 20),
            ShellRows.make("queued", state: "queued", startedAtMs: 3),
        ])
        #expect(state.ordered.map(\.taskId) == ["new-run", "queued", "old-run", "ended-late", "ended-early"])
    }
}

struct ShellOutputBufferTests {
    private static func chunk(_ text: String, at offset: Int64, stream: String = "stdout") -> ShellOutputEntry {
        .chunk(ShellOutputChunk(stream: stream, offset: offset, endOffset: offset + Int64(text.utf8.count), text: text))
    }

    /// Past the cap the oldest lines go, a note says so, and the newest
    /// output is kept whole.
    @Test func theOldestOutputIsDroppedPastTheCap() {
        var buffer = ShellOutputBuffer(cap: 100)
        var offset: Int64 = 0
        for index in 0..<40 {
            let line = "line \(index)\n"
            buffer.apply(Self.chunk(line, at: offset))
            offset += Int64(line.utf8.count)
        }
        #expect(buffer.heldBytes <= 100)
        #expect(buffer.olderOutput == .dropped)
        #expect(buffer.lines.last?.text == "line 39")
        #expect(buffer.lines.first?.text != "line 0")
        #expect(buffer.received.stdout == offset)
        // One line longer than the cap keeps its end, cut on a character.
        var long = ShellOutputBuffer(cap: 10)
        long.apply(Self.chunk("€€€€€€€€", at: 0))
        #expect(long.heldBytes <= 10 && long.lines.count == 1)
        #expect(long.lines[0].text.allSatisfy { $0 == "€" })
        #expect(long.olderOutput == .dropped)
    }

    /// The default cap is about 2 MB.
    @Test func theDefaultCapIsAboutTwoMegabytes() {
        #expect(ShellOutputBuffer.byteCap == 2 * 1024 * 1024)
    }

    /// Lines continue across chunks; a CR LF split between two chunks ends
    /// one line, not two; escapes that reach the phone are removed.
    @Test func linesContinueAcrossChunks() {
        var buffer = ShellOutputBuffer()
        buffer.apply(Self.chunk("Compiling ", at: 0))
        buffer.apply(Self.chunk("api\r", at: 10))
        buffer.apply(Self.chunk("\nDone \u{1B}[1mok\u{1B}[0m\n", at: 14))
        buffer.apply(Self.chunk("\n", at: 31))
        #expect(buffer.lines.map(\.text) == ["Compiling api", "Done ok", ""])
        #expect(ShellOutputBuffer.plain("\u{1B}]0;title\u{07}a\u{1B}[31;1mb\u{1B}") == "ab")
    }

    /// A chunk that ends partway through a line after some whole lines leaves
    /// that line open, so the next chunk finishes it: a command printing a line
    /// a second arrives cut at any byte.
    @Test func aLineCutAfterWholeLinesContinuesInTheNextChunk() {
        var buffer = ShellOutputBuffer()
        var offset: Int64 = 0
        for text in ["out 4\nout 5", "\nout 6\nout 7\no", "ut 8\nou", "t 9\n"] {
            buffer.apply(Self.chunk(text, at: offset))
            offset += Int64(text.utf8.count)
        }
        #expect(buffer.lines.map(\.text) == ["out 4", "out 5", "out 6", "out 7", "out 8", "out 9"])
    }
}

/// Output is drawn at most four times a second, and nothing that arrives
/// waits longer than a quarter second to be drawn.
struct ShellRedrawPacerTests {
    @Test func drawsAreAQuarterSecondApartAndNoneIsLate() {
        // Arrivals at uneven times: bursts, gaps and arrivals exactly on the
        // boundary, from a fixed sequence so a failure repeats.
        var seed: UInt64 = 0x5EED
        var arrivals: [TimeInterval] = []
        var time: TimeInterval = 0
        for _ in 0..<2_000 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let step = Double((seed >> 33) % 600) / 1000 // 0 to 0.6 s
            time += (seed >> 20) % 7 == 0 ? 0.25 : step * ((seed >> 40) % 3 == 0 ? 0.05 : 1)
            arrivals.append(time)
        }
        var pacer = ShellRedrawPacer()
        var draws: [TimeInterval] = []
        var scheduled: TimeInterval?
        let start = Date(timeIntervalSinceReferenceDate: 0)
        // Dates hold seconds as doubles, so times compare to a microsecond.
        let slack = 1e-6
        func fire(upTo now: TimeInterval) {
            if let at = scheduled, at <= now {
                draws.append(at)
                pacer.drew(at: start.addingTimeInterval(at))
                scheduled = nil
            }
        }
        for arrival in arrivals {
            fire(upTo: arrival)
            switch pacer.outputArrived(at: start.addingTimeInterval(arrival)) {
            case .drawNow:
                draws.append(arrival)
                pacer.drew(at: start.addingTimeInterval(arrival))
            case let .drawAt(date):
                scheduled = date.timeIntervalSince(start)
            case .alreadyScheduled:
                break
            }
        }
        fire(upTo: .infinity)
        for (earlier, later) in zip(draws, draws.dropFirst()) {
            #expect(later - earlier >= ShellRedrawPacer.minimumInterval - slack)
        }
        for arrival in arrivals {
            let drawn = draws.first { $0 >= arrival - slack }
            #expect(drawn.map { $0 - arrival <= ShellRedrawPacer.minimumInterval + slack } == true)
        }
        // Coalescing happened: far fewer draws than arrivals.
        #expect(draws.count < arrivals.count)
    }

    /// The screen's model draws the first output at once and gathers what
    /// follows inside the quarter second into one later draw.
    @MainActor
    @Test func theOutputModelGathersOutputInsideAQuarterSecond() async {
        let clock = ShellsTestClock()
        let model = ShellOutputModel(taskID: "t", client: ShellsStubClient(), now: { clock.now }, sleep: { _ in })
        model.receive([.chunk(ShellOutputChunk(stream: "stdout", offset: 0, endOffset: 2, text: "a\n"))])
        #expect(model.drawCount == 1 && model.shown.lines.map(\.text) == ["a"])
        clock.now = clock.now.addingTimeInterval(0.1)
        model.receive([.chunk(ShellOutputChunk(stream: "stdout", offset: 2, endOffset: 4, text: "b\n"))])
        model.receive([.chunk(ShellOutputChunk(stream: "stdout", offset: 4, endOffset: 6, text: "c\n"))])
        // Not drawn yet: the next draw is at a quarter second.
        #expect(model.drawCount == 1 && model.shown.lines.count == 1)
        for _ in 0..<20 where model.drawCount == 1 { await Task.yield() }
        #expect(model.drawCount == 2)
        #expect(model.shown.lines.map(\.text) == ["a", "b", "c"])
    }
}

@MainActor
final class ShellsTestClock {
    var now = Date(timeIntervalSince1970: 0)
}

struct ShellsWordingTests {
    private let now = Date(timeIntervalSince1970: 2_000)

    @Test func rowsSayRunningQuietWaitingAndHowTheyEnded() {
        let started: Int64 = (2_000 - 134) * 1000
        #expect(ShellsWording.mark(ShellRows.make("r", startedAtMs: started, lastOutputAtMs: 1_990_000), now: now)
            == .init(text: "Running · 2 min 14 s", tone: .running))
        #expect(ShellsWording.mark(ShellRows.make("q", startedAtMs: 1_000_000, lastOutputAtMs: 1_760_000), now: now)
            == .init(text: "Quiet for 4 min", tone: .quiet))
        #expect(ShellsWording.mark(ShellRows.make("w", state: "queued"), now: now).text == "Waiting to start")
        #expect(ShellsWording.mark(ShellRows.make("e", state: "ended", exitCode: 0, endReason: "exited"), now: now)
            == .init(text: "Exit 0", tone: .succeeded))
        #expect(ShellsWording.mark(ShellRows.make("e", state: "ended", exitCode: 101, endReason: "exited"), now: now)
            == .init(text: "Exit 101", tone: .failed))
        #expect(ShellsWording.mark(ShellRows.make("t", state: "ended", endReason: "timed_out"), now: now).text == "Timed out")
        // Codes this build doesn't know draw neutrally, never as the code.
        #expect(ShellsWording.mark(ShellRows.make("x", state: "paused"), now: now) == .init(text: "", tone: .neutral))
        #expect(ShellsWording.mark(ShellRows.make("y", state: "ended", endReason: "evaporated"), now: now)
            == .init(text: "Ended", tone: .neutral))
    }

    @Test func theEndingLineIsWordedFromCodes() {
        func ending(_ reason: String?, code: Int64? = nil, seconds: Int64 = 134) -> String {
            ShellsWording.ending(ShellRows.make("e", state: "ended", startedAtMs: 0, endedAtMs: seconds * 1000,
                                                exitCode: code, endReason: reason))
        }
        #expect(ending("exited", code: 0) == "Finished · exit 0 · 2 min 14 s")
        #expect(ending("exited", code: 2, seconds: 14) == "Failed · exit 2 · 14 s")
        #expect(ending("timed_out", seconds: 600) == "Stopped by a timeout · 10 min")
        #expect(ending("killed").hasPrefix("Stopped before it finished"))
        #expect(ending("cancelled").hasPrefix("Stopped when its work ended"))
        #expect(ending("folder_access_revoked").hasPrefix("Stopped when its folder access was withdrawn"))
        #expect(ending("evaporated", seconds: 3_900) == "Ended · 1 h 5 min")
        #expect(!ending("folder_access_revoked").contains("_"))
    }

    @Test func placesNameTheComputerOrTheBuildServer() {
        #expect(ShellsWording.place(ShellRows.make("l"), computerName: "Studio") == "Studio")
        #expect(ShellsWording.place(ShellRows.make("l"), computerName: nil) == "Unnamed computer")
        #expect(ShellsWording.place(ShellRows.make("r", kind: "remote", remotePhase: "queued"), computerName: "Studio")
            == "Build server · queued")
        #expect(ShellsWording.place(ShellRows.make("r", kind: "remote", remotePhase: "waiting_on_runner"), computerName: nil)
            == "Build server · waiting for a runner")
        #expect(ShellsWording.place(ShellRows.make("r", kind: "remote", remotePhase: "teleporting"), computerName: nil)
            == "Build server")
    }

    @Test func anEmptyShellComputerNameUsesTheSameFallbackAsNoName() {
        let shell = ShellRows.make("local")
        #expect(ShellsWording.place(shell, computerName: "") == "Unnamed computer")
        #expect(ShellsWording.place(shell, computerName: "Workshop") == "Workshop")
    }
}

/// The tab keeps its list from `shells.list` while the watch isn't served.
@MainActor
struct ShellsTabModelTests {
    /// While the computer refuses the watch, as one does that serves the
    /// operations only as plain queries, the list is read, for the agent
    /// alone, and a row no agent owns is dropped.
    @Test func aRefusedWatchFallsBackToReadingTheList() async throws {
        let file = try #require(try ShellsSamples.object("list.json") as? [String: Any])
        let reply = try FedManagementClient.decodeReply(
            body: try ShellsSamples.bytes(["result": try #require(file["reply"])]), method: FedOperation.shellsList.rawValue)
        let client = ShellsStubClient(listReplies: [reply])
        let model = ShellsTabModel(agentID: "agent-alf", client: client, sleep: { _ in await Task.yield() })
        let follow = Task { await model.follow() }
        let hasBoth = await WatchTestSupport.eventually {
            let asked = await client.requests
            return model.state.hasList && asked.contains { $0.hasPrefix("shells.watch ") }
        }
        follow.cancel()
        await follow.value
        #expect(hasBoth)
        #expect(model.rows.count == 6)
        #expect(!model.rows.contains { $0.holder.kind == "unattributed" })
        let requests = await client.requests
        #expect(requests.contains("shells.watch {\"agent_ids\":[\"agent-alf\"],\"include_workers\":false}"))
        #expect(requests.contains("shells.list {\"agent_ids\":[\"agent-alf\"],\"include_workers\":false}"))
        #expect(!requests.contains { !$0.contains("\"agent_ids\":[\"agent-alf\"]") })
        #expect(!model.watchOpen)
    }

    /// A new chip starts the list again: a cursor names a place in one
    /// filter's list only.
    @Test func changingTheFilterStartsTheListAgain() throws {
        let model = ShellsTabModel(agentID: "agent-alf", client: ShellsStubClient())
        try model.apply(notice: try ShellsSamples.watchNotices()[0])
        try model.apply(notice: try ShellsSamples.watchNotices()[1])
        #expect(model.state.cursor == "watch-1")
        model.filter = .withWorkers
        #expect(model.state == ShellListState())
    }
}

/// The screen reads a one-shot answer while the subscription isn't served,
/// and says so plainly when neither answers.
@MainActor
struct ShellOutputModelTests {
    @Test func aRefusedSubscriptionShowsTheOneShotBackfill() async throws {
        let backfill = try #require(try ShellsSamples.object("output.json") as? [[String: Any]])[1]
        let reply = try ShellsSamples.bytes(try #require(backfill["reply"]))
        let client = ShellsStubClient(outputReplies: [reply])
        let model = ShellOutputModel(taskID: "bash-0123456789abcdef", client: client, sleep: { _ in })
        await model.follow()
        #expect(model.shown.ended?.exit?.code == 0)
        #expect(model.shown.lines.map(\.text) == [String(repeating: "a", count: 61) + "€green"])
        #expect(!model.liveUnavailable)
        let requests = await client.requests
        #expect(requests == [
            "shells.output {\"ansi\":\"strip\",\"task_id\":\"bash-0123456789abcdef\"}",
            "shells.output {\"ansi\":\"strip\",\"task_id\":\"bash-0123456789abcdef\"}",
        ])
    }

    @Test func neitherAnsweringSaysLiveOutputIsntAvailableYet() async {
        let model = ShellOutputModel(taskID: "t", client: ShellsStubClient(), sleep: { _ in })
        let follow = Task { await model.follow() }
        for _ in 0..<200 where !model.liveUnavailable { await Task.yield() }
        follow.cancel()
        await follow.value
        #expect(model.liveUnavailable)
        #expect(model.shown.lines.isEmpty)
    }

    /// A subscription resumes from the bytes held, never asking for the
    /// backfill twice.
    @Test func aResubscribeResumesFromTheBytesHeld() async throws {
        let notices = try ShellsSamples.outputNotices(1).map { ManagementWatchEvent.notice($0) }
        let client = ShellsStubClient(watches: [
            Array(notices.prefix(2)) + [.ended(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost))],
            Array(notices.suffix(2)),
        ])
        let model = ShellOutputModel(taskID: "bash-0123456789abcdef", client: client, sleep: { _ in })
        await model.follow()
        #expect(model.shown.received.stdout == 95)
        #expect(model.shown.lines.map(\.text) == [String(repeating: "a", count: 61) + "€green"])
        let requests = await client.requests
        #expect(requests == [
            "shells.output {\"ansi\":\"strip\",\"task_id\":\"bash-0123456789abcdef\"}",
            "shells.output {\"ansi\":\"strip\",\"from_offset\":{\"stderr\":0,\"stdout\":80},\"task_id\":\"bash-0123456789abcdef\"}",
        ])
    }
}

/// A clock the test moves by hand, so the page ticks exactly when told to.
@MainActor
private final class ManualShellTime {
    private(set) var now: Date
    private(set) var deadline: Date?
    private var waiter: CheckedContinuation<Void, any Error>?
    private var finished = false

    init(_ seconds: TimeInterval) { now = Date(timeIntervalSince1970: seconds) }

    var clock: MenuPageClock {
        MenuPageClock(now: { self.now }, sleep: { date in
            guard !self.finished else { throw CancellationError() }
            if self.now >= date { return }
            self.deadline = date
            try await withCheckedThrowingContinuation { self.waiter = $0 }
        })
    }

    func advance(to seconds: TimeInterval) {
        now = Date(timeIntervalSince1970: seconds)
        guard let deadline, now >= deadline else { return }
        let next = waiter
        waiter = nil
        next?.resume()
    }

    func finish() {
        finished = true
        let next = waiter
        waiter = nil
        next?.resume(throwing: CancellationError())
    }
}

/// How much of a long log the page measures again when little has changed.
@MainActor
@Suite(.serialized)
struct ShellScreenMeasuringTests {
    @Test func aClockTickOrOneNewLineDoesNotMeasureTheWholeLogAgain() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let time = ManualShellTime(1_014)
        defer { time.finish() }
        let row = ShellRows.make("bash-long", startedAtMs: 1_000_000, lastOutputAtMs: 1_013_000)
        let client = ShellsStubClient()
        let output = ShellOutputModel(taskID: row.taskId, client: client, now: { time.now })
        // Eighty characters are wider than the page on every phone, so each
        // line has to be measured as wrapped text once.
        let log = (0..<2_000).map { index in "\(10_000 + index) " + String(repeating: "x", count: 74) }
            .joined(separator: "\n") + "\n"
        output.receive([
            .start(ShellOutputStart(taskId: row.taskId, ansi: "strip", truncatedBefore: nil)),
            .chunk(ShellOutputChunk(stream: "stdout", offset: 0, endOffset: 200_000, text: log)),
        ])
        output.drawNow()
        let page = ShellScreenView(row: row, list: ShellsTabModel(agentID: "agent-alf", client: client), output: output,
                                   tint: .neutral, who: "Alfonso", place: "Studio", sceneState: .foregroundInactive,
                                   clock: time.clock)
        try await AppearanceProbe.withWindow(in: scene, category: .large, make: { page }) { window, _ in
            // A regular-width window would fit these lines without wrapping.
            window.frame.size.width = 390
            window.layoutIfNeeded()
            #expect(WindowAccessibilityTree.contains(label: "Running · 14 s", in: window))
            try #require(await WatchTestSupport.eventually { time.deadline != nil })
            var measured = 0
            MenuBox.didMeasureText = { measured += 1 }
            defer { MenuBox.didMeasureText = nil }

            let drawn = page.snapshotsApplied
            time.advance(to: 1_015)
            try #require(await WatchTestSupport.eventually {
                page.clockRedraws == 1 && WindowAccessibilityTree.contains(label: "Running · 15 s", in: window)
            })
            #expect(measured <= 10, "one second without output measured \(measured) texts")
            #expect(page.snapshotsApplied == drawn, "the running time alone rebuilt the log")

            measured = 0
            output.receive([.chunk(ShellOutputChunk(stream: "stdout", offset: 200_000, endOffset: 200_080,
                                                    text: String(repeating: "y", count: 79) + "\n"))])
            output.drawNow()
            try #require(await WatchTestSupport.eventually { page.snapshotsApplied > drawn })
            #expect(output.shown.lines.count == 2_001)
            #expect(measured > 0, "the new line was never measured")
            #expect(measured <= 10, "one new line measured \(measured) texts")
        }
    }
}

@MainActor
@Suite(.serialized)
struct ShellsBehaviourTests {
    @Test(arguments: ["stopped", "already_finished", "stop_pending", "stop_unconfirmed", "not_found"])
    func thePageShowsEachStopReply(_ result: String) async throws {
        let samples = try ShellsSamples.stopExchanges()
        let sample = try #require(samples.first { $0.reply.result == result })
        let first = try #require(samples.first)
        var running = try rowPayload(from: first.body)
        running["task_id"] = sample.taskID
        running["revision"] = 1
        running["state"] = "running"
        for key in ["ended_at_ms", "exit", "end_reason", "stopped_by"] { running[key] = nil }
        let listed = try ShellsSamples.bytes(["rows": [running]])
        let replyBody = sample.body
        let client = ShellsStubClient(listReplies: [listed], stopReply: { replyBody })
        let list = ShellsTabModel(agentID: "agent-alf", client: client)
        await list.refresh()
        let row = try #require(list.rows.first)
        try await withPage(row, list: list) { window, _ in
            #expect(WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
            #expect(WindowAccessibilityTree.contains(label: "This ends the command on Studio. Alfonso sees that you stopped it.", in: window))
            list.stop.start(row)
            list.stop.start(row)
            switch result {
            case "stopped":
                let stopped = try #require(sample.reply.row)
                let time = SentenceValues().time(ShellsWording.date(try #require(stopped.endedAtMs)))
                try await shows("Stopped by you · \(time)", in: window)
                #expect(list.rows.first?.stoppedBy == "person")
                #expect(ShellsWording.mark(try #require(list.rows.first), now: .now).text == "Stopped by you")
            case "already_finished":
                try await shows("It had already ended.", in: window)
                #expect(WindowAccessibilityTree.contains(label: "Exit 0", in: window))
            case "stop_pending":
                try await shows("Stopping…", in: window)
                try #require(await WatchTestSupport.eventually { list.stop.status(for: row.taskId) == .pending })
                list.stop.start(row)
                let ended = try rowPayload(from: first.body)
                    .merging(["task_id": row.taskId]) { _, new in new }
                try list.apply(notice: ShellsSamples.bytes(["type": "upsert", "row": ended]))
                try await shows("Stopped by you", in: window)
                #expect(!WindowAccessibilityTree.contains(label: "Stopping…", in: window))
            case "stop_unconfirmed":
                try await shows("Studio couldn't confirm that it stopped.", in: window)
                #expect(WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
                let ended = try rowPayload(from: sample.body)
                try list.apply(notice: ShellsSamples.bytes(["type": "upsert", "row": ended]))
                try await shows("Stopped by you", in: window)
            default:
                try await shows("This shell isn't listed any more.", in: window)
            }
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
            #expect(await client.requests.filter { $0.hasPrefix("shells.stop ") } == [
                try ShellsWireBody.line(.shellsStop, ShellsRequest.stop(taskID: sample.taskID)),
            ])
        }
    }

    @Test func aReadOnlyRefusalRemovesTheHoldOnOtherShellsToo() async throws {
        let client = ShellsStubClient(stopReply: {
            throw ManagementCallError(message: "Refused", code: "shells_read_only")
        })
        let list = ShellsTabModel(agentID: "agent-alf", client: client)
        let reason = "This phone can look at shells on Studio, but not stop them."
        let row = ShellRows.make("waiting", state: "queued")
        try await withPage(row, list: list) { window, _ in
            #expect(WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
            list.stop.start(row)
            try await shows(reason, in: window)
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
        try await withPage(ShellRows.make("another"), list: list) { window, _ in
            #expect(WindowAccessibilityTree.contains(label: reason, in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
    }

    @Test func noAnswerLetsTheNextReadWinAndOffersRetryAtTwentySeconds() async throws {
        let timer = AsyncStream<Void>.makeStream()
        defer { timer.continuation.finish() }
        let row = ShellRows.make("no-answer")
        let first = try #require(ShellsSamples.stopExchanges().first)
        let ended = try rowPayload(from: first.body).merging(["task_id": row.taskId]) { _, new in new }
        let listReply = try ShellsSamples.bytes(["rows": [ended]])
        let client = ShellsStubClient(listReplies: [listReply], stopReply: { throw CancellationError() })
        let list = ShellsTabModel(agentID: "agent-alf", client: client, stopWait: { duration in
            #expect(duration == .seconds(20))
            for await _ in timer.stream { break }
        })
        try await withPage(row, list: list) { window, page in
            list.stop.start(row)
            try await shows("Stopping…", in: window)
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
            timer.continuation.yield(())
            try await shows("Studio didn't answer.", in: window)
            #expect(WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
            await list.refresh()
            page.refresh()
            try await shows("Stopped by you", in: window)
            #expect(!WindowAccessibilityTree.contains(label: "Studio didn't answer.", in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
    }

    @Test func onlyAReachableComputerThatOffersStopShowsAHoldForALiveShell() async throws {
        let running = ShellRows.make("running")
        let offline = ShellsTabModel(agentID: "agent-alf", client: ShellsStubClient())
        await offline.refresh()
        let reason = "Studio isn't answering, so this can't be stopped from here."
        try await withPage(running, list: offline) { window, _ in
            #expect(WindowAccessibilityTree.contains(label: reason, in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
        let older = ShellsStubClient(available: [FedOperation.shellsList.rawValue])
        let withoutStop = ShellsTabModel(agentID: "agent-alf", client: older)
        try await withPage(running, list: withoutStop) { window, _ in
            #expect(!WindowAccessibilityTree.contains(label: reason, in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
        let ended = ShellRows.make("ended", state: "ended", exitCode: 0, endReason: "exited")
        let supportsStop = ShellsTabModel(agentID: "agent-alf", client: ShellsStubClient())
        try await withPage(ended, list: supportsStop) { window, _ in
            #expect(WindowAccessibilityTree.contains(label: "Exit 0", in: window))
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
    }

    @Test func aStopKeepsItsReplyAfterThePageCloses() async throws {
        let exchange = try #require(ShellsSamples.stopExchanges().first)
        let reply = AsyncStream<Data>.makeStream()
        defer { reply.continuation.finish() }
        let client = ShellsStubClient(stopReply: {
            for await body in reply.stream { return body }
            throw CancellationError()
        })
        let list = ShellsTabModel(agentID: "agent-alf", client: client)
        let row = ShellRows.make(exchange.taskID)
        try await withPage(row, list: list) { window, _ in
            list.stop.start(row)
            try await shows("Stopping…", in: window)
            try #require(await WatchTestSupport.eventually { await client.requests.contains { $0.hasPrefix("shells.stop ") } })
        }
        reply.continuation.yield(exchange.body)
        try #require(await WatchTestSupport.eventually { list.stop.replyRow(for: row.taskId)?.stoppedBy == "person" })
        try await withPage(row, list: list) { window, _ in
            try await shows("Stopped by you", in: window)
        }
    }

    @Test func voiceOverOpensTheStopConfirmationWithoutSending() async throws {
        let client = ShellsStubClient()
        let list = ShellsTabModel(agentID: "agent-alf", client: client)
        try await withPage(ShellRows.make("remote", kind: "remote"), list: list) { window, page in
            let hold = try #require(holdButton(in: page.view))
            #expect(hold.accessibilityCustomActions?.map(\.name) == ["Stop"])
            #expect(hold.accessibilityActivate())
            try await shows("Stop the command?", in: window)
            #expect(await client.requests.isEmpty)
        }
    }

    private func holdButton(in view: UIView) -> PaperHoldButton? {
        (view as? PaperHoldButton) ?? view.subviews.lazy.compactMap { holdButton(in: $0) }.first
    }

    private func rowPayload(from body: Data) throws -> [String: Any] {
        let reply = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(reply["row"] as? [String: Any])
    }

    private func withPage(_ row: ShellRow, list: ShellsTabModel,
                          check: @MainActor (UIWindow, ShellScreenView) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        await list.stop.checkOffered()
        let page = ShellScreenView(row: row, list: list, output: list.outputModel(for: row.taskId), tint: .neutral,
                                   who: "Worker · Run focused tests", place: "Build server", fonsoName: "Alfonso",
                                   computerName: "Studio", sceneState: .foregroundInactive)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            try await check(window, page)
        }
    }

    private func shows(_ label: String, in window: UIWindow) async throws {
        try #require(await WatchTestSupport.eventually { WindowAccessibilityTree.contains(label: label, in: window) })
    }
}
