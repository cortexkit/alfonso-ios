import UIKit

/// Live model activity is separate from the lifetime of an open execution.
/// Strings preserve values added by a newer prefrontal without losing the work row.
struct WorkerRunState: Decodable, Equatable, Sendable {
    let state: String
    let sinceMs: Int64
    var waitingOn: String? = nil

    var activity: WorkerActivity? {
        switch state {
        case "running": .running
        case "paused": .paused
        case "waiting":
            switch waitingOn {
            case "research": .research
            case "answer": .answer
            default: .waiting
            }
        default: nil
        }
    }

    func waitingDuration(now: Date) -> String? {
        guard let nowMs = Self.milliseconds(sinceEpoch: now) else { return nil }
        return Self.elapsed(from: sinceMs, to: nowMs).map(AgentHistoryPresentation.duration(milliseconds:))
    }

    static func milliseconds(sinceEpoch date: Date) -> Int64? {
        Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded())
    }

    /// Invalid times shouldn't prevent the rest of a worker or chart from drawing.
    static func elapsed(from start: Int64, to end: Int64, excluding paused: Int64 = 0,
                        endIsEstimated: Bool = false) -> Int64? {
        let (elapsed, overflow) = end.subtractingReportingOverflow(start)
        guard !overflow, start >= 0, elapsed >= 0, paused >= 0, paused <= end else { return nil }
        // Receipt time estimates the computer's clock for a live pause. It
        // can undercount the pause duration; show zero active time in that case.
        guard paused <= elapsed || endIsEstimated else { return nil }
        return max(0, elapsed - paused)
    }

    /// Prefrontal's total includes the current pause up to its answer, but the reply
    /// has no as-of time. The row's receipt time stands in for it, with an error
    /// equal to the reply's latency, so a paused clock stays still between reads.
    static func activeClock(paused: Bool, now: Date, receivedAt: Date?) -> Date {
        paused ? receivedAt ?? now : now
    }
}

enum WorkerActivity: Equatable, Sendable {
    case running, waiting, research, answer, paused

    var isWaiting: Bool { self == .waiting || self == .research || self == .answer }

    func word(ownerName: String?) -> String {
        switch self {
        case .running: String(localized: .Home.detailsRunning)
        case .paused: String(localized: .Home.detailsPaused)
        case .research: String(localized: .Home.workWaitsForResearch)
        case .answer: String(localized: .Home.workWaitsForAnswer(name: ownerName))
        case .waiting: String(localized: .Home.workWaits)
        }
    }

    func color(tint: CreatureTint) -> UIColor {
        switch self {
        case .running: tint.accentColor
        case .answer: PaperPalette.amber
        default: PaperPalette.inkSoft
        }
    }
}
