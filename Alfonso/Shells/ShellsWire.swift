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
enum ShellsWire {
    /// Reads the snake_case keys AFT serves. Keys that arrive camelCase, as a
    /// client that camelizes replies would hand them over, read the same.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// What a chunk carries in place of output AFT couldn't safely mask. Its
    /// offsets still cover the withheld bytes.
    static let withheldText = "[output withheld: masking context unavailable]"
}

/// Byte positions in a shell's two output streams. They count the raw UTF-8
/// bytes AFT stored, not the characters shown.
struct ShellOffsets: Codable, Equatable, Hashable, Sendable {
    var stdout: Int64
    var stderr: Int64

    static let zero = ShellOffsets(stdout: 0, stderr: 0)

    subscript(stream: String) -> Int64? {
        switch stream {
        case "stdout": stdout
        case "stderr": stderr
        default: nil
        }
    }
}

/// Who runs a shell: an agent itself (`agent`), one of its workers
/// (`worker`), or a session no agent owns (`unattributed`).
struct ShellHolder: Decodable, Equatable, Hashable, Sendable {
    let kind: String
    let agentId: String?
    let scopeRef: String?
    let executionId: String?
    let harness: String?
}

/// A shell sent to the build server rather than run on the computer.
struct ShellRemote: Decodable, Equatable, Hashable, Sendable {
    let jobId: String
    /// The server's own name for where the job runs, once it says.
    let host: String?
    /// `submitting`, `waiting_on_runner`, `queued`, `running` or `ended`.
    let phase: String
}

struct ShellExit: Decodable, Equatable, Hashable, Sendable {
    let code: Int64?
    let signal: Int64?
}

/// One shell, as `shells.list`, its watch and an output's end serve it.
struct ShellRow: Decodable, Equatable, Hashable, Sendable, Identifiable {
    let taskId: String
    let revision: Int64
    let holder: ShellHolder
    let session: String?
    /// The tool call in the agent's chat that started the shell.
    let callId: String?
    /// The agent's own description of the command.
    let title: String?
    /// Masked by AFT, and cut at 2 KiB when `commandTruncated`.
    let command: String
    let commandTruncated: Bool?
    let cwd: String
    /// `foreground`, `background`, `pty` or `remote`.
    let kind: String
    let remote: ShellRemote?
    /// `queued`, `running` or `ended`.
    let state: String
    let startedAtMs: Int64
    let lastOutputAtMs: Int64?
    let endedAtMs: Int64?
    let outputBytes: ShellOffsets
    let exit: ShellExit?
    /// `exited`, `timed_out`, `killed`, `cancelled`, `lost` or
    /// `folder_access_revoked`.
    let endReason: String?
    let stoppedBy: String?

    var id: String { taskId }

    /// The agent the shell belongs to. A shell no agent owns has none, and
    /// the phone never shows it.
    var agentID: String? {
        guard let agentId = holder.agentId, !agentId.isEmpty else { return nil }
        return agentId
    }

    var hasEnded: Bool { state == "ended" }
    var canStop: Bool { state == "running" || state == "queued" }
    var isPTY: Bool { kind == "pty" }
}

/// `shells.list`'s reply. A page holds up to 50 rows; `nextCursor` reads the
/// next one.
struct ShellListReply: Decodable, Equatable, Sendable {
    let rows: [ShellRow]
    let nextCursor: String?
    /// Agents the request named that AFT has never seen. Not an error.
    let unknownAgentIds: [String]?
}

/// A stop can answer without a row, or with a row that doesn't confirm an end.
struct ShellStopReply: Decodable, Equatable, Sendable {
    let result: String
    let row: ShellRow?
    let taskId: String?

    static func read(_ body: Data) throws -> Self {
        try ShellsWire.decoder().decode(Self.self, from: body)
    }
}

/// One `shells.watch` notice.
enum ShellWatchNotice: Decodable, Equatable, Sendable {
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

    init(from decoder: any Decoder) throws {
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

    var cursor: String? {
        switch self {
        case let .resync(_, _, _, _, cursor), let .upsert(_, cursor), let .remove(_, cursor),
             let .status(cursor), let .unknown(_, cursor):
            cursor
        }
    }
}

/// The start of a `shells.output` subscription.
struct ShellOutputStart: Decodable, Equatable, Sendable {
    let taskId: String
    let ansi: String
    /// Output older than these offsets is not sent: the request resumed
    /// past it, or it is beyond the default backfill.
    let truncatedBefore: ShellOffsets?
}

/// A run of one stream's output, from raw byte `offset` up to `endOffset`.
struct ShellOutputChunk: Decodable, Equatable, Sendable {
    let stream: String
    let offset: Int64
    let endOffset: Int64
    let text: String

    /// Output AFT couldn't safely mask, sent as a marker in its place.
    var isWithheld: Bool { text == ShellsWire.withheldText }
}

/// What a full-screen program (a PTY) shows, rows from the top. Cursor
/// coordinates are zero-based.
struct ShellScreen: Decodable, Equatable, Sendable {
    let rows: Int
    let cols: Int
    let lines: [String]
    let cursor: Cursor?

    struct Cursor: Decodable, Equatable, Sendable {
        let row: Int
        let col: Int
    }
}

/// One `shells.output` entry.
enum ShellOutputEntry: Decodable, Equatable, Sendable {
    case start(ShellOutputStart)
    case chunk(ShellOutputChunk)
    case screen(ShellScreen)
    /// The shell ended; the row says how.
    case end(ShellRow)
    /// An entry type this build doesn't know. It changes nothing.
    case unknown(type: String)

    private enum CodingKeys: String, CodingKey { case type, row }

    init(from decoder: any Decoder) throws {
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
    static func entries(fromReply data: Data) throws -> [ShellOutputEntry] {
        let decoder = ShellsWire.decoder()
        if let list = try? decoder.decode([ShellOutputEntry].self, from: data) { return list }
        struct Wrapped: Decodable { let entries: [ShellOutputEntry] }
        if let wrapped = try? decoder.decode(Wrapped.self, from: data) { return wrapped.entries }
        return [try decoder.decode(ShellOutputEntry.self, from: data)]
    }
}

/// Which shells the tab asks for. AFT includes only the named agent's own
/// shells unless asked for its workers' too.
enum ShellsFilter: String, CaseIterable, Identifiable, Sendable {
    case thisAgent
    case withWorkers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisAgent: "This Fonso"
        case .withWorkers: "With workers"
        }
    }

    var includesWorkers: Bool { self == .withWorkers }
}

/// The request bodies, exactly as AFT reads them. Every request names the
/// agent: without `agent_ids`, AFT would also send shells no agent owns,
/// which the phone doesn't show.
enum ShellsRequest {
    static func stop(taskID: String) -> [String: any Sendable] { ["task_id": taskID] }

    static func list(agentID: String, filter: ShellsFilter, cursor: String? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["agent_ids": [agentID], "include_workers": filter.includesWorkers]
        if let cursor { params["cursor"] = cursor }
        return params
    }

    static func watch(agentID: String, filter: ShellsFilter, cursor: String? = nil) -> [String: any Sendable] {
        list(agentID: agentID, filter: filter, cursor: cursor)
    }

    /// Output with colour escapes removed. With no `from`, AFT sends its
    /// default backfill (the last 64 KiB); with one, it resumes there.
    static func output(taskID: String, from: ShellOffsets? = nil) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["task_id": taskID, "ansi": "strip"]
        if let from {
            params["from_offset"] = ["stdout": from.stdout, "stderr": from.stderr] as [String: any Sendable]
        }
        return params
    }
}
