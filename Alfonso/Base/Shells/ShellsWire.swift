import Foundation

/// AFT's live shells, `shells/v1`, as the phone reads them: the shell
/// commands agents and their workers run, a watch of that list, and one
/// shell's output as it prints. The contract is the README of AFT's
/// `shells-v1-samples-3` samples (`AlfonsoTests/Fixtures/shells-v1`).
///
/// Every code-valued field (a shell's kind, state and end reason, a remote
/// job's phase, a holder's kind, a notice's type) stays an open string, so a
/// value a newer AFT adds reads as one this build doesn't know and draws
/// neutrally rather than failing the whole reply. A fact AFT doesn't know is
/// absent, never null.
package enum ShellsWire {
    /// Reads the snake_case keys AFT serves. Keys that arrive camelCase, as a
    /// client that camelizes replies would hand them over, read the same.
    package static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// What a chunk carries in place of output AFT couldn't safely mask. Its
    /// offsets still cover the withheld bytes.
    package static let withheldText = "[output withheld: masking context unavailable]"
}

/// Byte positions in a shell's two output streams. They count the raw UTF-8
/// bytes AFT stored, not the characters shown.
package struct ShellOffsets: Codable, Equatable, Hashable, Sendable {
    package var stdout: Int64
    package var stderr: Int64

    package static let zero = ShellOffsets(stdout: 0, stderr: 0)

    package subscript(stream: String) -> Int64? {
        switch stream {
        case "stdout": stdout
        case "stderr": stderr
        default: nil
        }
    }

    package init(stdout: Int64, stderr: Int64) {
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Who runs a shell: an agent itself (`agent`), one of its workers
/// (`worker`), or a session no agent owns (`unattributed`).
package struct ShellHolder: Decodable, Equatable, Hashable, Sendable {
    package let kind: String
    package let agentId: String?
    package let scopeRef: String?
    package let executionId: String?
    package let harness: String?

    package init(kind: String, agentId: String?, scopeRef: String?, executionId: String?, harness: String?) {
        self.kind = kind
        self.agentId = agentId
        self.scopeRef = scopeRef
        self.executionId = executionId
        self.harness = harness
    }
}

/// A shell sent to the build server rather than run on the computer.
package struct ShellRemote: Decodable, Equatable, Hashable, Sendable {
    package let jobId: String
    /// The server's own name for where the job runs, once it says.
    package let host: String?
    /// `submitting`, `waiting_on_runner`, `queued`, `running` or `ended`.
    package let phase: String

    package init(jobId: String, host: String?, phase: String) {
        self.jobId = jobId
        self.host = host
        self.phase = phase
    }
}

package struct ShellExit: Decodable, Equatable, Hashable, Sendable {
    package let code: Int64?
    package let signal: Int64?

    package init(code: Int64?, signal: Int64?) {
        self.code = code
        self.signal = signal
    }
}

/// One shell, as `shells.list`, its watch and an output's end serve it.
package struct ShellRow: Decodable, Equatable, Hashable, Sendable, Identifiable {
    package let taskId: String
    package let revision: Int64
    package let holder: ShellHolder
    package let session: String?
    /// The tool call in the agent's chat that started the shell.
    package let callId: String?
    /// The agent's own description of the command.
    package let title: String?
    /// Masked by AFT, and cut at 2 KiB when `commandTruncated`.
    package let command: String
    package let commandTruncated: Bool?
    package let cwd: String
    /// `foreground`, `background`, `pty` or `remote`.
    package let kind: String
    package let remote: ShellRemote?
    /// `queued`, `running` or `ended`.
    package let state: String
    package let startedAtMs: Int64
    package let lastOutputAtMs: Int64?
    package let endedAtMs: Int64?
    package let outputBytes: ShellOffsets
    package let exit: ShellExit?
    /// `exited`, `timed_out`, `killed`, `cancelled`, `lost` or
    /// `folder_access_revoked`.
    package let endReason: String?
    package let stoppedBy: String?

    package var id: String { taskId }

    /// The agent the shell belongs to. A shell no agent owns has none, and
    /// the phone never shows it.
    package var agentID: String? {
        guard let agentId = holder.agentId, !agentId.isEmpty else { return nil }
        return agentId
    }

    package var hasEnded: Bool { state == "ended" }
    package var canStop: Bool { state == "running" || state == "queued" }
    package var isPTY: Bool { kind == "pty" }

    package init(taskId: String, revision: Int64, holder: ShellHolder, session: String?, callId: String?, title: String?, command: String, commandTruncated: Bool?, cwd: String, kind: String, remote: ShellRemote?, state: String, startedAtMs: Int64, lastOutputAtMs: Int64?, endedAtMs: Int64?, outputBytes: ShellOffsets, exit: ShellExit?, endReason: String?, stoppedBy: String?) {
        self.taskId = taskId
        self.revision = revision
        self.holder = holder
        self.session = session
        self.callId = callId
        self.title = title
        self.command = command
        self.commandTruncated = commandTruncated
        self.cwd = cwd
        self.kind = kind
        self.remote = remote
        self.state = state
        self.startedAtMs = startedAtMs
        self.lastOutputAtMs = lastOutputAtMs
        self.endedAtMs = endedAtMs
        self.outputBytes = outputBytes
        self.exit = exit
        self.endReason = endReason
        self.stoppedBy = stoppedBy
    }
}

/// `shells.list`'s reply. A page holds up to 50 rows; `nextCursor` reads the
/// next one.
package struct ShellListReply: Decodable, Equatable, Sendable {
    package let rows: [ShellRow]
    package let nextCursor: String?
    /// Agents the request named that AFT has never seen. Not an error.
    package let unknownAgentIds: [String]?

    package init(rows: [ShellRow], nextCursor: String?, unknownAgentIds: [String]?) {
        self.rows = rows
        self.nextCursor = nextCursor
        self.unknownAgentIds = unknownAgentIds
    }
}

/// A stop can answer without a row, or with a row that doesn't confirm an end.
package struct ShellStopReply: Decodable, Equatable, Sendable {
    package let result: String
    package let row: ShellRow?
    package let taskId: String?

    package static func read(_ body: Data) throws -> Self {
        try ShellsWire.decoder().decode(Self.self, from: body)
    }

    package init(result: String, row: ShellRow?, taskId: String?) {
        self.result = result
        self.row = row
        self.taskId = taskId
    }
}

/// One `shells.watch` notice.
package enum ShellWatchNotice: Decodable, Equatable, Sendable {
    /// The whole list, possibly split across parts numbered from zero. Only
    /// the final part carries a cursor. `reason` is `initial` on open and
    /// `lagged` when the phone fell behind; either way it replaces the list.
    case resync(reason: String, part: Int, final: Bool, rows: [ShellRow], cursor: String?)
    case upsert(ShellRow, cursor: String?)
    /// A shell past its 30 minutes after ending, or one no longer listed.
    case remove(taskID: String, cursor: String?)
    /// AFT's own status, which the Shells tab doesn't show.
    case status(cursor: String?)
    /// A notice type this build doesn't know. It changes nothing.
    case unknown(type: String, cursor: String?)

    private enum CodingKeys: String, CodingKey {
        case type, reason, part, final, rows, row, taskId, cursor
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        let cursor = try container.decodeIfPresent(String.self, forKey: .cursor)
        switch type {
        case "resync":
            self = .resync(
                reason: try container.decode(String.self, forKey: .reason),
                part: try container.decode(Int.self, forKey: .part),
                final: try container.decode(Bool.self, forKey: .final),
                rows: try container.decode([ShellRow].self, forKey: .rows),
                cursor: cursor)
        case "upsert":
            self = .upsert(try container.decode(ShellRow.self, forKey: .row), cursor: cursor)
        case "remove":
            self = .remove(taskID: try container.decode(String.self, forKey: .taskId), cursor: cursor)
        case "status":
            self = .status(cursor: cursor)
        default:
            self = .unknown(type: type, cursor: cursor)
        }
    }

    package var cursor: String? {
        switch self {
        case let .resync(_, _, _, _, cursor), let .upsert(_, cursor), let .remove(_, cursor),
             let .status(cursor), let .unknown(_, cursor):
            cursor
        }
    }
}

/// The start of a `shells.output` subscription.
package struct ShellOutputStart: Decodable, Equatable, Sendable {
    package let taskId: String
    package let ansi: String
    /// Output older than these offsets is not sent: the request resumed
    /// past it, or it is beyond the default backfill.
    package let truncatedBefore: ShellOffsets?

    package init(taskId: String, ansi: String, truncatedBefore: ShellOffsets?) {
        self.taskId = taskId
        self.ansi = ansi
        self.truncatedBefore = truncatedBefore
    }
}

/// A run of one stream's output, from raw byte `offset` up to `endOffset`.
package struct ShellOutputChunk: Decodable, Equatable, Sendable {
    package let stream: String
    package let offset: Int64
    package let endOffset: Int64
    package let text: String

    /// Output AFT couldn't safely mask, sent as a marker in its place.
    package var isWithheld: Bool { text == ShellsWire.withheldText }

    package init(stream: String, offset: Int64, endOffset: Int64, text: String) {
        self.stream = stream
        self.offset = offset
        self.endOffset = endOffset
        self.text = text
    }
}

/// What a full-screen program (a PTY) shows, rows from the top. Cursor
/// coordinates are zero-based.
package struct ShellScreen: Decodable, Equatable, Sendable {
    package let rows: Int
    package let cols: Int
    package let lines: [String]
    package let cursor: Cursor?

    package struct Cursor: Decodable, Equatable, Sendable {
        package let row: Int
        package let col: Int

        package init(row: Int, col: Int) {
            self.row = row
            self.col = col
        }
    }

    package init(rows: Int, cols: Int, lines: [String], cursor: Cursor?) {
        self.rows = rows
        self.cols = cols
        self.lines = lines
        self.cursor = cursor
    }
}

/// One `shells.output` entry.
package enum ShellOutputEntry: Decodable, Equatable, Sendable {
    case start(ShellOutputStart)
    case chunk(ShellOutputChunk)
    case screen(ShellScreen)
    /// The shell ended; the row says how.
    case end(ShellRow)
    /// An entry type this build doesn't know. It changes nothing.
    case unknown(type: String)

    private enum CodingKeys: String, CodingKey { case type, row }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "start": self = .start(try ShellOutputStart(from: decoder))
        case "chunk": self = .chunk(try ShellOutputChunk(from: decoder))
        case "screen": self = .screen(try ShellScreen(from: decoder))
        case "end": self = .end(try container.decode(ShellRow.self, forKey: .row))
        default: self = .unknown(type: type)
        }
    }

    /// The entries in a one-shot `shells.output` reply. Until a computer
    /// serves the output as a subscription it may answer it as a plain
    /// query, so its reply is read as a list of entries, an object holding
    /// one under `entries`, or a single entry.
    package static func entries(fromReply data: Data) throws -> [ShellOutputEntry] {
        let decoder = ShellsWire.decoder()
        if let list = try? decoder.decode([ShellOutputEntry].self, from: data) { return list }
        struct Wrapped: Decodable { let entries: [ShellOutputEntry] }
        if let wrapped = try? decoder.decode(Wrapped.self, from: data) { return wrapped.entries }
        return [try decoder.decode(ShellOutputEntry.self, from: data)]
    }
}

/// Which shells the tab asks for. AFT includes only the named agent's own
/// shells unless asked for its workers' too.
package enum ShellsFilter: String, CaseIterable, Identifiable, Sendable {
    case thisAgent
    case withWorkers

    package var id: String { rawValue }

    package var includesWorkers: Bool { self == .withWorkers }
}

/// The request bodies, exactly as AFT reads them. Every request names the
/// agent: without `agent_ids`, AFT would also send shells no agent owns,
/// which the phone doesn't show.
package enum ShellsRequest {
    package static func stop(taskID: String) -> [String: any Sendable] { ["task_id": taskID] }

    package static func list(agentID: String, filter: ShellsFilter, cursor: String? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["agent_ids": [agentID], "include_workers": filter.includesWorkers]
        if let cursor { params["cursor"] = cursor }
        return params
    }

    package static func watch(agentID: String, filter: ShellsFilter, cursor: String? = nil) -> [String: any Sendable] {
        list(agentID: agentID, filter: filter, cursor: cursor)
    }

    /// Output with colour escapes removed. With no `from`, AFT sends its
    /// default backfill (the last 64 KiB); with one, it resumes there.
    package static func output(taskID: String, from: ShellOffsets? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["task_id": taskID, "ansi": "strip"]
        if let from {
            params["from_offset"] = ["stdout": from.stdout, "stderr": from.stderr] as [String: any Sendable]
        }
        return params
    }
}
