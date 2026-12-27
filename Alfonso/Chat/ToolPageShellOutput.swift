import Foundation
import Observation

struct ToolPageShellCall: Equatable, Sendable {
    let session: String
    let callKey: String?
    let callID: String?

    func match(in rows: [ShellRow], taskID: String?) -> ShellRow? {
        if let taskID, !taskID.isEmpty { return rows.first { $0.taskId == taskID } }
        let ids = Set([callKey, callID].compactMap { $0 }.filter { !$0.isEmpty })
        return rows.first { row in
            guard row.session == session, let id = row.callId else { return false }
            if ids.contains(id) { return true }
            guard let slash = id.firstIndex(of: "/"), slash != id.startIndex else { return false }
            return ids.contains(String(id[id.index(after: slash)...]))
        }
    }
}

struct ToolPageCommandState {
    let phase: ToolCallPhase?
    let isFinished: Bool

    init(row: AgentToolCall, exact: AgentToolCall, records: ToolCallRecordsReply) {
        let held = row.callKey.flatMap { records.calls[$0] }
        let record = held?.record.flatMap { ToolCallJSON.decode($0) as? [String: Any] }
        let completion = held?.completion != nil
        // A call can answer when its background task starts, not when it finishes.
        let backgroundRunning = !completion && record?["phase"] as? String == "background_started"
        let current = exact.phase ?? row.phase
        let unanswered = current == .unanswered || (exact.unanswered ?? row.unanswered) != nil
        let error = (exact.resultIsError ?? row.resultIsError) == true
        isFinished = !backgroundRunning && (completion || exact.finishedAtMs != nil || row.finishedAtMs != nil
            || current == .answered || unanswered || error)
        phase = unanswered ? .unanswered : isFinished ? .answered : current
    }
}

struct ToolPageShellOutput: Equatable, Sendable {
    static let lineLimit = 200

    let heading: String?
    let caption: String
    let status: String?
    let statusWarns: Bool
    private(set) var lines: [ShellOutputLine]
    let isFollowing: Bool
    var isConnected: Bool
    private let receivedEnd: Bool
    private let ended: Bool

    var count: String? {
        guard !lines.isEmpty else { return nil }
        let number = String(lines.count)
        return ended ? String(localized: .Chat.stepLines(count: number, amount: lines.count))
            : String(localized: .Chat.stepLinesSoFar(number: number, count: lines.count))
    }

    var emptyText: String? {
        guard isConnected, !receivedEnd, lines.isEmpty else { return nil }
        return String(localized: .Chat.stepNothingPrinted)
    }

    private var hasCompleteOutput: Bool { receivedEnd && !lines.isEmpty }

    func showsNativeOutput(commandFinished: Bool) -> Bool {
        if commandFinished || receivedEnd { return hasCompleteOutput }
        return isConnected || !lines.isEmpty
    }

    /// When the page reopens, keep earlier lines until the new subscription
    /// supplies lines of its own or ends. Earlier lines aren't proof of an end.
    func retainingLines(from previous: Self?) -> Self {
        guard let previous, !previous.lines.isEmpty, !hasCompleteOutput else { return self }
        if previous.hasCompleteOutput { return previous }
        guard !receivedEnd, lines.isEmpty else { return self }
        var merged = self
        merged.lines = previous.lines
        return merged
    }

    init(row: ShellRow?, output: ShellOutputBuffer = .init(), taskID: String?, now: Date, isConnected: Bool = false) {
        let row = output.ended ?? row
        isFollowing = row != nil
        self.isConnected = isConnected
        receivedEnd = output.ended != nil
        ended = row?.hasEnded == true
        let background = taskID?.isEmpty == false || row?.kind == "background"
        caption = background && ended ? String(localized: .Chat.stepOutputEnded) : String(localized: .Chat.stepOutputCaps)
        lines = Array(output.lines.suffix(Self.lineLimit))

        if let row, ended {
            let code = row.exit?.code
            status = code.map { String(localized: .Chat.shellsExit(code: String($0))) } ?? ShellsWording.endMark(row)
            statusWarns = code.map { $0 != 0 } ?? (ShellsWording.endTone(row) == .failed)
        } else {
            status = row.map { row in
                row.startedAtMs > 0
                    ? String(localized: .Chat.stepRunningFor(
                        duration: ShellsWording.duration(now.timeIntervalSince(ShellsWording.date(row.startedAtMs)))))
                    : String(localized: .Chat.stepRunning)
            }
            statusWarns = false
        }

        if background, let row, ended {
            if row.startedAtMs > 0, let end = row.endedAtMs, end >= row.startedAtMs {
                let duration = ShellsWording.duration(Double(end - row.startedAtMs) / 1000)
                heading = String(localized: statusWarns ? .Chat.stepBackgroundFailedLater(duration: duration)
                    : .Chat.stepBackgroundEndedLater(duration: duration))
            } else {
                heading = String(localized: statusWarns ? .Chat.stepBackgroundFailed : .Chat.stepBackgroundEnded)
            }
        } else {
            heading = background && row != nil ? String(localized: .Chat.stepBackgroundRunning) : nil
        }
    }
}

@MainActor
enum ToolPageShellFollower {
    @MainActor @Observable
    fileprivate final class Clock {
        var tick = 0

        func run() async {
            // The elapsed time can change even while the command is quiet.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                tick &+= 1
            }
        }
    }

    private struct Snapshot: Sendable {
        let row: ShellRow?
        let output: ShellOutputBuffer
        let isConnected: Bool
    }

    static func follow(
        _ call: ToolPageShellCall, taskID: String?, shells: ShellsTabModel,
        update: @escaping @MainActor (ToolPageShellOutput) -> Void
    ) async {
        let list = shells.listForCallPage()
        if list.offer == .unknown { await list.checkOffered() }
        guard !Task.isCancelled, list.offer == .offered else { return }
        await withDiscardingTaskGroup { group in
            group.addTask { await list.follow() }
            for await match in Observations({ @MainActor in call.match(in: list.rows, taskID: taskID) }) {
                guard !Task.isCancelled else { break }
                guard let match else { continue }
                await followOutput(for: match, taskID: taskID, list: list, update: update)
                break
            }
            group.cancelAll()
        }
    }

    private static func followOutput(
        for match: ShellRow, taskID: String?, list: ShellsTabModel,
        update: @escaping @MainActor (ToolPageShellOutput) -> Void
    ) async {
        let output = list.outputModel(for: match.taskId)
        let clock = Clock()
        await withDiscardingTaskGroup { group in
            group.addTask { await output.follow() }
            group.addTask { await clock.run() }
            var row = match
            for await snapshot in Observations({ @MainActor in
                let next = list.state.rows[match.taskId]
                if next?.hasEnded != true { _ = clock.tick }
                return Snapshot(row: next, output: output.shown, isConnected: output.isConnected)
            }) {
                guard !Task.isCancelled else { break }
                // Keep the last known state if the Shells list expires the row.
                row = snapshot.row ?? row
                update(.init(row: row, output: snapshot.output, taskID: taskID, now: Date(), isConnected: snapshot.isConnected))
                // The output's end arrives after its last chunk. A list end alone
                // must not stop the backfill or drop the last bytes.
                if snapshot.output.ended != nil { break }
            }
            group.cancelAll()
        }
    }
}
