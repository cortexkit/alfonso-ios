import Foundation

/// What the card on the Setup tab shows of a Fonso's move to another computer. Made from the move's record and from
/// where the Fonso is known to live, by the same rules as in the desktop app.
enum ComputerMoveCard: Equatable {
    struct Step: Equatable {
        enum Mark: Equatable { case notStarted, running, waiting, done, failed }

        var words: String
        var mark: Mark
        var note: String?
    }

    enum Action: Equatable {
        case stop
        /// In place of the button once the other computer has started taking the Fonso over.
        case late(String)
        /// A stop was accepted and runs.
        case stopping
        /// In place of the button while nothing can be sent to the computer the Fonso leaves, or nothing is known yet.
        case paused(String)
    }

    /// The move runs, waits or holds. `alert` stands over the steps while a hold stops it.
    case moving(title: String, alert: String?, steps: [Step], action: Action?, note: String?)
    /// Stopping the move got stuck. Only the computer itself can try again.
    case stuck(title: String, first: String, second: String)
    case done(title: String, banner: String, losses: String?)
    case stopped(title: String, first: String, second: String)

    /// Where a move stands between its two computers, as the Fonso's confirmed place says. The record of the computer it
    /// leaves reads `published` from the wait until the other one has it running, so it can't tell the two apart.
    enum Transfer: Equatable {
        case before, handed
        /// No confirmed place names either of the two.
        case uncertain

        init(confirmed: String?, source: String?, target: String?) {
            guard let confirmed else { self = .uncertain; return }
            self = confirmed == target ? .handed : confirmed == source ? .before : .uncertain
        }
    }

    /// The computer the Fonso goes to couldn't take it over and waits for a repair. Only that computer says so.
    struct Fork: Equatable {
        var module: String?
    }

    struct Facts: Equatable {
        /// The Fonso's name and the computer it leaves, as they are shown.
        var name: String
        var source: String
        /// The other computer's name from the choice, until the record names it.
        var target: String?
        /// The step the start's answer named, until the move was first read.
        var startedStep: String?
        var record: ComputerMoveRecord?
        var transfer: Transfer = .uncertain
        var fork: Fork?
        /// The other computer isn't connected. False while that isn't known.
        var targetIsAway = false
        /// The computer it leaves answers this phone.
        var sourceIsConnected = true
        /// The computer refused a stop because the other one has started.
        var stopCameTooLate = false
        var stopFailure: ComputerMoveFailure?
    }

    init(_ facts: Facts) {
        let name = facts.name, source = facts.source
        let to = Self.shown(facts.record?.peerName) ?? facts.target ?? ComputerMoveWords.another
        let title = ComputerMoveWords.moving(to: to)
        guard let move = facts.record else {
            guard let step = facts.startedStep else {
                // Found under way; its first read is still to come.
                self = .moving(title: title, alert: nil, steps: [], action: .paused(facts.sourceIsConnected
                    ? ComputerMoveWords.checking(source) : ComputerMoveWords.unreachable(source)), note: nil)
                return
            }
            self = .moving(title: title, alert: nil,
                           steps: Self.steps(step, handed: false, current: (.running, nil), name: name, source: source, to: to),
                           action: facts.sourceIsConnected ? nil : .paused(ComputerMoveWords.unreachable(source)), note: nil)
            return
        }
        switch move.step {
        case "released", "done", "taken_over":
            self = .done(title: ComputerMoveWords.moved(to: to), banner: ComputerMoveWords.livesOn(name, to: to),
                         losses: ComputerMoveWords.lost(move.losses, name: name, from: source, to: to))
            return
        case "aborted":
            let lines = ComputerMoveWords.stoppedLines(move, name: name, from: source, to: to)
            self = .stopped(title: ComputerMoveWords.stopped, first: lines.0, second: lines.1)
            return
        default: break
        }

        let handed = facts.transfer == .handed
        // What the computer it leaves says of itself comes first.
        let fork = handed && move.held == nil ? facts.fork : nil
        let held = move.held ?? fork.map { _ in ComputerMoveRecord.heldAsFork }
        let module = (fork.map(\.module) ?? move.hold?.moduleId).map(ModuleNames.name(for:))
        if move.held == ComputerMoveRecord.abortStuck {
            self = .stuck(title: title, first: ComputerMoveWords.stopStuck(name, on: source),
                          second: ComputerMoveWords.stopStuckHelp(module: module, on: source))
            return
        }

        let line = Self.line(move.step, handed: handed)
        // A module that asks for more time is a wait of its own; any other hold here says the same less plainly.
        let waitsForComputer = facts.targetIsAway && line == 2 && held == nil && !move.abortRequested && module == nil
        var alert: String?
        let current: (Step.Mark, String?)
        if let held {
            current = (.failed, ComputerMoveWords.didntFinish)
            alert = ComputerMoveWords.held(held, module: module, name: name, to: to)
        } else if waitsForComputer {
            current = (.waiting, ComputerMoveWords.waitsUntilConnected(name))
        } else if let hold = move.hold, !move.abortRequested {
            current = (.waiting, ComputerMoveWords.hold(hold, line: line ?? 0))
        } else {
            current = (.running, nil)
        }
        var steps = Self.steps(move.step, handed: handed, current: current, name: name, source: source, to: to)
        if waitsForComputer { steps[2].words = ComputerMoveWords.waitingFor(to) }

        let action: Action? = if held != nil {
            nil
        } else if move.abortRequested {
            .stopping
        } else if !facts.sourceIsConnected {
            .paused(ComputerMoveWords.unreachable(source))
        } else if facts.transfer == .uncertain {
            // Whether it can still be stopped depends on who holds the Fonso, so neither is claimed.
            nil
        } else if !facts.stopCameTooLate, move.side == ComputerMoveRecord.source, let line, line <= 2 {
            .stop
        } else {
            .late(ComputerMoveWords.tooLate(to))
        }
        self = .moving(title: title, alert: alert, steps: steps, action: action, note: facts.stopFailure.map {
            ComputerMoveWords.stopRefusal($0, name: name, from: source)
        })
    }

    static func shown(_ name: String?) -> String? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return VisibleCodes.display(name)
    }

    /// The line of the five a step belongs to. Nil for a step this app doesn't know: no line is marked then.
    private static func line(_ step: String, handed: Bool) -> Int? {
        switch step {
        case "preparing", "exported": 0
        case "sealed": 1
        case "published": handed ? 3 : 2
        case "releasing": 4
        default: nil
        }
    }

    private static func steps(_ step: String, handed: Bool, current: (Step.Mark, String?), name: String, source: String,
                              to: String) -> [Step] {
        let at = line(step, handed: handed)
        return (0..<5).map { line in
            let words = ComputerMoveWords.step(line, name: name, from: source, to: to)
            guard let at, line <= at else { return Step(words: words, mark: .notStarted, note: nil) }
            return line < at ? Step(words: words, mark: .done, note: nil) : Step(words: words, mark: current.0, note: current.1)
        }
    }
}
