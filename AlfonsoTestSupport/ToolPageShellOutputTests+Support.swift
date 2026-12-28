import Foundation
import Testing
import UIKit
@testable import Alfonso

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
        private let state = LockedValue((watch: ScriptedWatch(), opened: false))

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
