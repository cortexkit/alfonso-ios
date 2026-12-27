import Foundation
import SubcFed

/// Text to measure before inserting a chat row, without reading anything beyond its payload.
enum ChatRowWords {
    static func stretchLine(_ summary: ChatFold.Summary) -> String {
        summary.phrases.joined(separator: ", ")
    }

    struct WakeWords: Equatable, Sendable {
        let text: String
        var excerpt = false
        var others: UInt64 = 0
        var seek: String? = nil

        var cutNote: String? {
            excerpt ? String(localized: .ChatLevels.noticeCut) : nil
        }

        var othersNote: String? {
            switch others {
            case 0: nil
            default: String(localized: .ChatLevels.noticeOthers(count: Int(clamping: others)))
            }
        }
    }

    static func wakeWords(for item: SessionWakeRecord.Item, in wake: SessionWakeRecord, delivered: String?) -> WakeWords {
        guard let delivered, !delivered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return WakeWords(text: item.excerpt, excerpt: true)
        }
        let others = UInt64(max(0, wake.items.count - 1)) + UInt64(max(0, wake.omittedItems ?? 0))
        // The transcript keeps the entire delivery. The excerpt only locates the
        // selected item within it, and its final ellipsis is not part of that text.
        let excerpt = item.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let end = excerpt.lastIndex(where: { $0 != "…" }).map { excerpt.index(after: $0) } ?? excerpt.startIndex
        let seek = excerpt[..<end].split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        return WakeWords(text: delivered, others: others, seek: others > 0 && !seek.isEmpty ? seek : nil)
    }

    struct AskStub: Equatable, Sendable {
        let title: String
        let note: String?
    }

    static func askStub(question: String, answeredFurtherDown: Bool) -> AskStub {
        AskStub(title: String(localized: .ChatLevels.askStub(question: question)), note: answeredFurtherDown ? String(localized: .ChatLevels.askStubAnswered) : nil)
    }

    static func fileRead(_ call: AgentToolCall) -> ChatToolKinds.RowText? {
        guard call.name == "read" else { return nil }
        return ChatToolKinds.rowText(tool: call.name, input: ChatToolKinds.input(for: call))
    }
}

extension ChatRowWords {
    struct Command: Equatable, Sendable {
        let command: String
        let description: String?
        let standing: String
        let output: String
        let cut: Bool

        var cutNote: String? { cut ? String(localized: .ChatLevels.commandOutputCut) : nil }
    }

    static func commandStanding(exitCode: Int64, durationMs: Int64?, inTranscript: Bool = false) -> String {
        exitStanding(exitCode, time: durationMs.flatMap { commandTime($0, inTranscript: inTranscript) })
    }

    static func command(_ record: NoticeRecord, inTranscript: Bool = false) -> Command? {
        guard record.sender == "aft", record.view.hasPrefix("nv1:aft:bash_"),
              let task = string("task_id", in: record), !task.isEmpty,
              let command = string("command", in: record) else { return nil }
        let status = string("status", in: record)
        let running = status == "running" || string("kind", in: record) == "still_running"
        let ms = integer(running ? "elapsed_ms" : "duration_ms", in: record)
        let time = ms.flatMap { commandTime($0, inTranscript: inTranscript) }
        let standing: String
        if running {
            let line = time.map { String(localized: .ChatLevels.commandStillRunningFor(time: $0)) }
                ?? String(localized: .ChatLevels.commandStillRunning)
            standing = string("watch_reason", in: record) == "pattern_match"
                ? "\(String(localized: .ChatLevels.commandWatchMatched)) · \(line)" : line
        } else if status == "killed" {
            standing = time.map { String(localized: .ChatLevels.commandKilledAfter(time: $0)) }
                ?? String(localized: .ChatLevels.commandKilled)
        } else if status == "timed_out" {
            standing = time.map { String(localized: .ChatLevels.commandTimedOutAfter(time: $0)) }
                ?? String(localized: .ChatLevels.shellsTimedOut)
        } else if let code = integer("exit_code", in: record) {
            standing = exitStanding(code, time: time)
        } else {
            standing = endedStanding(status == "failed" ? String(localized: .ChatLevels.commandFailed) : String(localized: .ChatLevels.commandEnded), duration: time)
        }
        let description = string("description", in: record).flatMap { $0.isEmpty ? nil : $0 }
        return Command(command: command, description: description, standing: standing,
                       output: string("output_preview", in: record) ?? "", cut: record.data["output_cut"] == .bool(true))
    }

    private static func endedStanding(_ ended: String, duration: String?) -> String {
        duration.map { "\(ended) · \(String(localized: .ChatLevels.commandTook(time: $0)))" } ?? ended
    }

    private static func exitStanding(_ code: Int64, time: String?) -> String {
        endedStanding(String(localized: .ChatLevels.shellsExit(code: String(code))), duration: time)
    }

    /// Command pages use whole units. A folded call matches its facts line.
    private static func commandTime(_ ms: Int64, inTranscript: Bool) -> String? {
        if inTranscript { return ms >= 0 ? ChatFold.lasted(ms) : nil }
        switch ms {
        case ..<0: return nil
        case ..<1_000: return String(localized: .ChatLevels.runningMilliseconds(count: String(ms)))
        case ..<60_000: return String(localized: .ChatLevels.runningSeconds(seconds: String(ms / 1_000)))
        case ..<3_600_000: return String(localized: .ChatLevels.runningWholeMinutes(minutes: String(ms / 60_000)))
        default:
            let minutes = ms / 60_000 % 60
            return String(localized: .ChatLevels.runningHours(
                hours: String(ms / 3_600_000), minutes: "\(minutes < 10 ? "0" : "")\(minutes)"))
        }
    }

    private static func string(_ key: String, in record: NoticeRecord) -> String? {
        guard case let .string(value)? = record.data[key] else { return nil }
        return value
    }

    private static func integer(_ key: String, in record: NoticeRecord) -> Int64? {
        switch record.data[key] {
        case let .integer(value)?: Int64(exactly: value)
        case let .number(value)?: Int64(exactly: value)
        default: nil
        }
    }
}

extension ChatRowWords {
    /// A notice that came with a call's result and asks nothing, as its one
    /// quiet line under the call, and its whole words for the page a tap
    /// opens. The reminder marks it reaches the Alfonso in are not shown.
    /// A background command's report says what happened to the command,
    /// as the desktop says it (`src/chat/live.rs`, `background`).
    static func ride(_ text: String) -> (line: String, whole: String) {
        let whole = text.replacingOccurrences(of: "<system-reminder>", with: "")
            .replacingOccurrences(of: "</system-reminder>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (backgroundReport(whole) ?? plainLine(whole), whole)
    }

    private static func backgroundReport(_ body: String) -> String? {
        guard body.hasPrefix("[BACKGROUND BASH "),
              let close = body.range(of: "]\n- ") else { return nil }
        let how = body[body.index(body.startIndex, offsetBy: 17)..<close.lowerBound]
        var rest = body[close.upperBound...]
        if rest.hasPrefix("task ") { rest = rest.dropFirst(5) }
        let first = rest.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard let space = first.firstIndex(of: " ") else { return nil }
        let about = first[first.index(after: space)...].split(separator: ":", maxSplits: 1,
                                                               omittingEmptySubsequences: false).first ?? ""
        return how == "COMPLETED" ? String(localized: .ChatLevels.commandBackgroundEnded(name: String(about)))
            : String(localized: .ChatLevels.commandBackgroundRunning(name: String(about)))
    }

    /// Short commentary takes the first line; short thinking keeps the lines
    /// that say something, without spending a line on each blank.
    static func plainLine(_ words: String) -> String {
        lines(words).lazy.map(trimmed).first(where: { !$0.isEmpty }).map(unmarked) ?? ""
    }

    static func plainLines(_ words: String) -> String {
        lines(words).lazy.map(trimmed).filter { !$0.isEmpty }.map(unmarked).joined(separator: "\n")
    }

    /// Models begin a thought with a bold title. While that title is being written, its closing marks are still to come, and Markdown would
    /// show the opening ones as they are.
    static func closingTitle(_ words: String) -> String {
        guard let line = lines(words).last, line.hasPrefix("*"), !line.dropFirst(2).contains("**") else { return words }
        let title = line.drop { $0 == "*" }.trimmingCharacters(in: .whitespaces.union(["*"]))
        guard line.hasPrefix("**") || title.isEmpty else { return words }
        return words.dropLast(line.count) + (title.isEmpty ? "…" : "**\(title)**")
    }

    private static func unmarked(_ line: String) -> String {
        let heading = line.drop(while: { $0 == "#" })
        let content: Substring
        if heading.startIndex != line.startIndex, heading.hasPrefix(" ") {
            content = heading.dropFirst()
        } else if ["- ", "* ", "> "].contains(where: line.hasPrefix) {
            content = line.dropFirst(2)
        } else {
            content = line[...]
        }
        return String(content.drop(while: \.isWhitespace))
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    private static func lines(_ words: String) -> [Substring] {
        words.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
    }

    private static func trimmed(_ line: Substring) -> String {
        line.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
