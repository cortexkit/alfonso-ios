import SignedKit
import UIKit

/// What the card of a worker says about pausing, resuming and stopping it. The rules hand over codes, and every sentence for them is here.
enum WorkerControlWords {
    /// Whose worker it is and where it runs. Nil where the name isn't known.
    struct Names: Equatable {
        var fonso: String? = nil
        var computer: String? = nil
    }

    struct State: Equatable {
        let word: String
        let tone: AgentHistoryPresentation.Tone
    }

    /// The state in the card's head. `control` is nil or newer than the row.
    static func state(of entry: AgentWorkEntry, control: WorkerRules.State?, names: Names) -> State {
        let row = State(word: AgentHistoryPresentation.status(of: entry), tone: AgentHistoryPresentation.tone(of: entry))
        switch control {
        // The row says how the work ended.
        case nil, .ended?, .unknown?: return row
        // A spending limit or an open question says more than a plain state does.
        case .running? where waitsForSomething(entry), .paused? where waitsForSomething(entry): return row
        case .running?: return State(word: String(localized: .Home.detailsRunning), tone: .running)
        case .paused?: return State(word: String(localized: .Home.detailsPaused), tone: .paused)
        case .pausedByYou?: return State(word: String(localized: .Home.workPausedByYou), tone: .paused)
        case .pausedByFonso?: return State(word: String(localized: .Home.workPausedBy(name: names.fonso)), tone: .paused)
        case .waitsForAccount?: return State(word: String(localized: .Home.workWaitsForAccount), tone: .paused)
        case .resuming?: return State(word: String(localized: .Home.workResuming), tone: .running)
        }
    }

    /// Why the work is paused, unless the control knows that it goes on again.
    static func pausedReason(_ entry: AgentWorkEntry, control: WorkerRules.State?) -> String? {
        let goesOn = control == .running || control == .resuming
        return goesOn && !waitsForSomething(entry) ? nil : AgentHistoryPresentation.pausedReason(entry)
    }

    private static func waitsForSomething(_ entry: AgentWorkEntry) -> Bool {
        ["spend_limit", "answer"].contains(entry.runState?.waitingOn)
    }

    static func notice(_ notice: WorkerRules.Notice, names: Names) -> String {
        switch notice {
        case .busy: String(localized: .Home.workBusy)
        case .onlyFonso: String(localized: .Home.workOnlyFonso(name: names.fonso))
        case .pauseUnsupported: String(localized: .Home.workCantPause)
        case .notFound: String(localized: .Home.workNotThere(computer: names.computer))
        case .onlyLooks: String(localized: .Home.workOnlyLooks(computer: names.computer))
        case .campaign: String(localized: .Home.workStepOfPlan)
        case .campaignPaused: String(localized: .Home.workStepOfPausedPlan(name: names.fonso))
        // The code is in the connection's log, where support reads it.
        case .refused: String(localized: .Home.workRefused(computer: names.computer))
        case .noAnswer: String(localized: .Home.workNoAnswer(computer: names.computer))
        }
    }

    /// What a stop takes away, with `**` around the words to draw bold. Nil if it takes nothing.
    static func lost(_ loss: WorkerRules.Loss?) -> String? {
        guard let loss else { return String(localized: .Home.workStopLosesUnknown) }
        if loss.commits > 0 {
            return loss.uncommitted ? String(localized: .Home.workStopLosesBoth(count: loss.commits))
                : String(localized: .Home.workStopLosesCommits(count: loss.commits))
        }
        return loss.uncommitted ? String(localized: .Home.workStopLosesFiles) : nil
    }

    static func stopButton(_ loss: WorkerRules.Loss?) -> String {
        loss == WorkerRules.Loss(commits: 0, uncommitted: false) ? String(localized: .Home.workStopNow) : String(localized: .Home.workStopAndLose)
    }

    /// Takes the pairs of `**` out of one of the app's own sentences and draws the words between them bold.
    static func emphasized(_ sentence: String, font: UIFont, bold: UIFont, color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, part) in sentence.components(separatedBy: "**").enumerated() {
            result.append(NSAttributedString(string: part, attributes: [.font: index.isMultiple(of: 2) ? font : bold, .foregroundColor: color]))
        }
        return result
    }
}
