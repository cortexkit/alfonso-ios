import Foundation
import Synchronization
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct ToolPageShellOutputTests {
    private let call = ToolPageShellCall(session: "chat", callKey: "call-key", callID: "call-id")
    private let now = Date(timeIntervalSince1970: 1_012)

    @Test func matchesBareAndMessageQualifiedCallsOnlyInTheirSession() throws {
        for id in ["call-key", "call-id", "message/call-id", "message/call-key"] {
            let wrongChat = try ShellOutputTestData.row(session: "other", callID: id)
            let match = try ShellOutputTestData.row(callID: id)
            #expect(call.match(in: [wrongChat, match], taskID: nil) == match)
        }
        let unrelated = try ["another-id", "more-call-id", "/call-id", "message/another-id"].map {
            try ShellOutputTestData.row(callID: $0)
        }
        #expect(call.match(in: unrelated, taskID: nil) == nil)
        #expect(call.match(in: [], taskID: nil) == nil)
    }

    @Test func backgroundFollowsItsExplicitTaskEvenWithoutAMatchingCall() throws {
        let foreground = try ShellOutputTestData.row(taskID: "foreground")
        let background = try ShellOutputTestData.row(session: "other", callID: nil)
        #expect(call.match(in: [foreground, background], taskID: "task") == background)
        #expect(call.match(in: [foreground], taskID: "task") == nil)
    }

    @Test func distinguishesNoShellFromAFollowedShellThatHasPrintedNothing() throws {
        let none = ToolPageShellOutput(row: nil, taskID: nil, now: now)
        #expect(none.caption == "OUTPUT")
        #expect(none.status == nil && none.count == nil && !none.isFollowing)
        #expect(none.emptyText == nil && !none.showsNativeOutput(commandFinished: false))
        let row = try ShellOutputTestData.row()
        let listed = ToolPageShellOutput(row: row, taskID: nil, now: now)
        #expect(listed.emptyText == nil && listed.isFollowing && !listed.showsNativeOutput(commandFinished: false))
        var buffer = ShellOutputBuffer()
        buffer.apply(.start(.init(taskId: row.taskId, ansi: "strip", truncatedBefore: nil)))
        let silent = ToolPageShellOutput(row: row, output: buffer, taskID: nil, now: now, isConnected: true)
        #expect(silent.status == "Running, 12 s" && silent.count == nil && silent.isFollowing)
        #expect(silent.emptyText == "Nothing printed yet. The output shows here while the command runs and after it ends.")
        let noStart = try ToolPageShellOutput(row: ShellOutputTestData.row(start: 0), taskID: nil, now: now)
        #expect(noStart.status == "Running")
    }

    @Test func aReopenedFeedDoesNotPromoteOldPartialLinesToACompleteResult() throws {
        let row = try ShellOutputTestData.row()
        let old = ToolPageShellOutput(row: row, output: ShellOutputTestData.buffer("Earlier line\n"), taskID: nil, now: now)
        #expect(old.count == "1 line so far")
        var buffer = ShellOutputBuffer()
        buffer.apply(.start(.init(taskId: row.taskId, ansi: "strip", truncatedBefore: nil)))
        let connected = ToolPageShellOutput(row: row, output: buffer, taskID: nil, now: now, isConnected: true)
        let reopened = connected.retainingLines(from: old)
        #expect(reopened.lines.map(\.text) == ["Earlier line"])
        #expect(reopened.showsNativeOutput(commandFinished: false))
        #expect(!reopened.showsNativeOutput(commandFinished: true))

        buffer.apply(.end(try ShellOutputTestData.row(end: 1_012_000, code: 0)))
        let ended = ToolPageShellOutput(row: row, output: buffer, taskID: nil, now: now).retainingLines(from: reopened)
        #expect(ended.emptyText == nil)
        #expect(!ended.showsNativeOutput(commandFinished: true))
    }

    @Test func commandStateKeepsUnknownAndExplicitTerminalPhases() {
        var row = AgentToolCall(name: "bash", argumentsJSON: "{}", argumentsTruncated: false, outputBytes: nil, index: 0)
        row.callKey = "key"
        let unknown = ToolPageCommandState(row: row, exact: row, records: .init())
        #expect(unknown.phase == nil && !unknown.isFinished)

        row.phase = .running
        var exact = row
        exact.phase = .unanswered
        exact.finishedAtMs = 1_000
        let terminal = ToolPageCommandState(row: row, exact: exact, records: .init())
        #expect(terminal.phase == .unanswered && terminal.isFinished)

        exact.phase = .answered
        let launch = ToolCallRecordsReply(calls: ["key": .init(
            record: #"{"phase":"background_started"}"#, completion: nil, hasDetail: false)])
        let launched = ToolPageCommandState(row: row, exact: exact, records: launch)
        #expect(launched.phase == .answered && !launched.isFinished)
    }

    @Test func keepsTheLatestTwoHundredLinesAndStripsEscapes() throws {
        let text = (1...203).map { "\($0)\n" }.joined() + "\u{1B}[32m204\u{1B}[0m\n"
        let output = try ToolPageShellOutput(row: ShellOutputTestData.row(), output: ShellOutputTestData.buffer(text),
                                             taskID: nil, now: now)
        #expect(output.emptyText == nil)
        #expect(output.lines.map(\.text) == (5...204).map(String.init))
        #expect(output.count == "200 lines so far")
    }

    @Test(arguments: [0, 2]) func keepsOutputAfterExitWithWarningInkOnlyForFailure(_ code: Int) throws {
        let row = try ShellOutputTestData.row()
        let end = try ShellOutputTestData.row(end: 1_012_000, code: code)
        var buffer = ShellOutputTestData.buffer("first\nlast\n")
        buffer.apply(.end(end))
        let output = ToolPageShellOutput(row: row, output: buffer, taskID: nil, now: now)
        #expect(output.count == "2 lines" && output.status == "Exit \(code)")
        #expect(output.lines.map(\.text) == ["first", "last"])
        let view = ToolPageShellOutputView(frame: .zero)
        view.apply(output, width: 362, category: .large)
        let facts = try #require(view.arrangedSubviews.compactMap { $0 as? UIStackView }.first?
            .arrangedSubviews.compactMap { $0 as? UILabel }.last?.attributedText)
        #expect(facts.string == "2 lines · Exit \(code)")
        #expect(facts.attribute(.foregroundColor, at: facts.length - 1, effectiveRange: nil) as? UIColor
            == (code == 0 ? PaperPalette.inkSoft : PaperPalette.warning))
    }

    @Test func spellsBackgroundHeadingsAndFallbackEnding() throws {
        let running = try ToolPageShellOutput(row: ShellOutputTestData.row(), taskID: "task", now: now)
        #expect(running.heading == "Running in the background." && running.caption == "OUTPUT")
        for (code, verb) in [(0, "ended"), (2, "failed")] {
            let row = try ShellOutputTestData.row(end: 1_120_000, code: code)
            let ended = ToolPageShellOutput(row: row, taskID: "task", now: now)
            #expect(ended.heading == "Ran in the background and \(verb) 2 min later.")
            #expect(ended.caption == "OUTPUT, WHEN IT ENDED")
        }
        let unknownTime = try ShellOutputTestData.row(start: 0, end: 1_120_000, reason: "timed_out")
        let timeout = ToolPageShellOutput(row: unknownTime, taskID: "task", now: now)
        #expect(timeout.heading == "Ran in the background and failed.")
        #expect(timeout.status == "Timed out" && timeout.statusWarns)
    }
}

enum ShellOutputTestData {
    static func row(session: String = "chat", callID: String? = "call-id", taskID: String = "task",
                    start: Int64 = 1_000_000, end: Int64? = nil, code: Int? = nil, reason: String? = nil) throws -> ShellRow {
        try ShellsWire.decoder().decode(ShellRow.self, from: JSONSerialization.data(withJSONObject: rowBody(
            session: session, callID: callID, taskID: taskID, start: start, end: end, code: code, reason: reason)))
    }

    static func rowBody(session: String = "chat", callID: String?, taskID: String = "task", start: Int64,
                        end: Int64?, code: Int?, reason: String? = nil, background: Bool = false) -> [String: Any] {
        var row: [String: Any] = [
            "task_id": taskID, "revision": end == nil ? 1 : 2,
            "holder": ["kind": "agent", "agent_id": "agent-alf"], "session": session,
            "command": "swift test --filter ShellOutputTests", "cwd": "~/Work/Projects/app",
            "kind": background ? "background" : "foreground", "state": end == nil ? "running" : "ended",
            "started_at_ms": start, "output_bytes": ["stdout": 0, "stderr": 0],
        ]
        row["call_id"] = callID
        row["ended_at_ms"] = end
        if let code { row["exit"] = ["code": code] }
        row["end_reason"] = reason ?? code.map { _ in "exited" }
        return row
    }

    static func buffer(_ text: String) -> ShellOutputBuffer {
        var buffer = ShellOutputBuffer()
        buffer.apply(.chunk(.init(stream: "stdout", offset: 0, endOffset: Int64(text.utf8.count), text: text)))
        return buffer
    }

    static func start(taskID: String = "task") -> ManagementWatchEvent {
        WatchTestSupport.notice(["type": "start", "task_id": taskID, "ansi": "strip"])
    }

    static func chunk(_ text: String, offset: Int = 0) -> ManagementWatchEvent {
        WatchTestSupport.notice(["type": "chunk", "stream": "stdout", "offset": offset,
                                 "end_offset": offset + text.utf8.count, "text": text])
    }
}

actor ToolPageShellTestClient: ManagementClient {
    // Tests can queue a notice before the first open. After that, every
    // subscription needs a fresh stream: cancelling a reader ends it for good.
    private final class Feed: Sendable {
        private let state = Mutex((watch: ScriptedWatch(), opened: false))

        var current: ScriptedWatch { state.withLock { $0.watch } }

        func open() -> ScriptedWatch {
            state.withLock { state in
                if state.opened { state.watch = ScriptedWatch() }
                state.opened = true
                return state.watch
            }
        }
    }

    private let rowFeed = Feed()
    private let outputFeed = Feed()
    nonisolated var rows: ScriptedWatch { rowFeed.current }
    nonisolated var output: ScriptedWatch { outputFeed.current }
    let offered: Bool
    private(set) var requests: [String] = []

    init(offered: Bool = true) { self.offered = offered }

    func isOperationAvailable(_ method: String) async -> Bool { offered && method == FedOperation.shellsList.rawValue }

    func call(method: String, params _: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.shellsList.rawValue else { throw ManagementCallError(message: "Unexpected read") }
        return Data(#"{"rows":[]}"#.utf8)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        let op = try #require(FedOperation(rawValue: method))
        requests.append(try ShellsWireBody.line(op, params))
        switch op {
        case .shellsWatch: return rowFeed.open()
        case .shellsOutput: return outputFeed.open()
        default: throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        throw ManagementCallError(message: "Unexpected upload")
    }

    func uploadPayloadLimit() async throws -> Int { 0 }
}
