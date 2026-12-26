import Foundation

/// The Shells tab's and shell screen's words, worked out by the app from the
/// codes AFT serves. A code this build doesn't know gets neutral words, never
/// the code itself.
enum ShellsWording {
    /// How long without new output before a running shell reads as quiet.
    static let quietAfter: TimeInterval = 60

    /// The tone of a row's state mark.
    enum Tone: Equatable, Sendable {
        case running
        case quiet
        case succeeded
        case failed
        case neutral
    }

    struct Mark: Equatable, Sendable {
        let text: String
        let tone: Tone
    }

    /// A worker's shell points back to the matching work or retry, not merely
    /// to whichever worker most recently used the runner.
    static func work(for row: ShellRow, in entries: [AgentWorkEntry]) -> AgentWorkEntry? {
        let execution = row.holder.executionId
        return entries.first { entry in
            if let execution, entry.id == execution { return true }
            if let session = row.session, entry.session?.session == session { return true }
            return entry.executions?.contains { run in
                (execution != nil && run.rawSession == execution) || (row.session != nil && run.session == row.session)
            } ?? false
        }
    }

    /// The state mark at the end of a row: running with its elapsed time,
    /// quiet when nothing printed lately, waiting to start, or how it ended.
    static func mark(_ row: ShellRow, now: Date) -> Mark {
        switch row.state {
        case "running":
            let lastOutput = row.lastOutputAtMs ?? row.startedAtMs
            let silent = now.timeIntervalSince(date(lastOutput))
            if silent >= quietAfter {
                return Mark(text: "Quiet for \(minutes(silent))", tone: .quiet)
            }
            return Mark(text: "Running · \(duration(now.timeIntervalSince(date(row.startedAtMs))))", tone: .running)
        case "queued":
            return Mark(text: "Waiting to start", tone: .quiet)
        case "ended":
            return Mark(text: endMark(row), tone: endTone(row))
        default:
            return Mark(text: "", tone: .neutral)
        }
    }

    /// A short ending for a row's mark, such as "Exit 0" or "Timed out".
    static func endMark(_ row: ShellRow) -> String {
        if row.stoppedBy == "person" { return "Stopped by you" }
        switch row.endReason {
        case "exited":
            if let code = row.exit?.code { return "Exit \(code)" }
            if let signal = row.exit?.signal { return "Signal \(signal)" }
            return "Finished"
        case "timed_out": return "Timed out"
        case "killed", "cancelled", "folder_access_revoked": return "Stopped"
        case "lost": return "Lost"
        default: return "Ended"
        }
    }

    static func endTone(_ row: ShellRow) -> Tone {
        switch row.endReason {
        case "exited":
            if let code = row.exit?.code { return code == 0 ? .succeeded : .failed }
            return row.exit?.signal == nil ? .neutral : .failed
        case "timed_out", "killed", "folder_access_revoked": return .failed
        default: return .neutral
        }
    }

    /// The line under an ended shell's output, such as "Finished · exit 0 ·
    /// 2 min 14 s" or "Stopped by a timeout".
    static func ending(_ row: ShellRow) -> String {
        if row.stoppedBy == "person" {
            guard let ended = row.endedAtMs else { return "Stopped by you" }
            return "Stopped by you · \(date(ended).formatted(date: .omitted, time: .shortened))"
        }
        var parts: [String]
        switch row.endReason {
        case "exited":
            if let code = row.exit?.code {
                parts = [code == 0 ? "Finished" : "Failed", "exit \(code)"]
            } else if let signal = row.exit?.signal {
                parts = ["Stopped by signal \(signal)"]
            } else {
                parts = ["Finished"]
            }
        case "timed_out": parts = ["Stopped by a timeout"]
        case "killed": parts = ["Stopped before it finished"]
        case "cancelled": parts = ["Stopped when its work ended"]
        case "folder_access_revoked": parts = ["Stopped when its folder access was withdrawn"]
        case "lost": parts = ["Ended, but how it ended was lost"]
        default: parts = ["Ended"]
        }
        if let ended = row.endedAtMs, ended >= row.startedAtMs {
            parts.append(duration(TimeInterval(ended - row.startedAtMs) / 1000))
        }
        return parts.joined(separator: " · ")
    }

    /// Where a shell runs: the build server with its phase, or the computer
    /// by its name.
    static func place(_ row: ShellRow, computerName: String?) -> String {
        if row.kind == "remote" || row.remote != nil {
            guard let phase = row.remote.flatMap({ remotePhase($0.phase) }) else { return "Build server" }
            return "Build server · \(phase)"
        }
        guard let computerName, !computerName.isEmpty else { return HiringWords.unnamedComputer }
        return computerName
    }

    /// A build server job's phase in words; nil for one this build doesn't know.
    static func remotePhase(_ phase: String) -> String? {
        switch phase {
        case "submitting": "sending"
        case "waiting_on_runner": "waiting for a runner"
        case "queued": "queued"
        case "running": "running"
        case "ended": "done"
        default: nil
        }
    }

    /// The command on one line, as AFT masked it.
    static func commandLine(_ row: ShellRow) -> String {
        let flat = row.command.split(whereSeparator: \.isNewline).joined(separator: " ")
        return row.commandTruncated == true ? flat + "…" : flat
    }

    /// A row's title: the agent's own description, or the command when it
    /// gave none.
    static func title(_ row: ShellRow) -> String {
        if let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        return commandLine(row)
    }

    /// "14 s", "2 min 14 s", "1 h 5 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 { return "\(total) s" }
        if total < 3600 {
            let rest = total % 60
            return rest == 0 ? "\(total / 60) min" : "\(total / 60) min \(rest) s"
        }
        let rest = (total % 3600) / 60
        return rest == 0 ? "\(total / 3600) h" : "\(total / 3600) h \(rest) min"
    }

    /// Whole minutes, at least one: "4 min", or hours past an hour.
    static func minutes(_ seconds: TimeInterval) -> String {
        let total = max(60, Int(seconds.rounded(.down)))
        if total < 3600 { return "\(total / 60) min" }
        return duration(TimeInterval(total - total % 60))
    }

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}
