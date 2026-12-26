import Foundation

/// What the app says about moving a Fonso to another computer, in the desktop app's sentences. That app says "this
/// computer" for the one it runs on. A phone isn't one of them, so the name of the computer the Fonso leaves stands there.
///
/// Every name goes in as it is shown: names another computer chose first pass `VisibleCodes.display`.
enum ComputerMoveWords {
    static let computer = "Computer"
    static let open = "Move to another computer…"
    static let reading = "Reading your computers…"
    static let unread = "The list of computers can’t be read right now."
    static let noneElse = "There’s no other computer to move it to."
    static let noName = "A computer with no name"
    /// The other computer in a sentence, when it has no name.
    static let another = "another computer"
    static let canTake = "Paired · can take it"
    static let canTakeUnpaired = "Not paired with this phone · can take it"
    static let notConnected = "Not connected"
    static let cancel = "Cancel"
    static let tryAgain = "Try again"
    static let stop = "Stop the move"
    static let stopping = "Stopping the move…"
    static let stopped = "The move stopped"
    static let losses = "Moved with losses"
    static let unanswered = "The change may not have been made."
    static let didntFinish = "Didn’t finish"
    static let waiting = "Waiting"

    /// Stands for the Fonso's name in a sentence that is drawn with its creature before the name. Unicode keeps this
    /// character for use inside a program, so no name has it.
    static let nameMark = UnicodeScalar(0xFDEF as UInt32).map { String(Character($0)) } ?? ""

    /// The sentence with the name back in its places.
    static func line(_ text: String, name: String) -> AgentNameLine {
        AgentNameLine.write { names in text.replacingOccurrences(of: nameMark, with: names.mark(name, as: name)) }
    }

    // MARK: Choosing

    static func title(_ name: String) -> String { "Move \(name) to another computer" }
    static func button(_ to: String?) -> String { to.map { "Move to \($0)" } ?? "Move" }
    static func moving(to: String) -> String { "Moving to \(to)" }

    /// What the move does, as the person confirms it.
    static func sentence(_ name: String, from place: String, to: String) -> String {
        "\(name) stops on \(place) and carries on on \(to). Its chats, memory, notes and settings move with it. "
            + "It moves only while it’s idle."
    }

    static func away(_ name: String, to: String) -> String {
        "\(to) isn’t connected. Until it is, \(name) can’t answer. You can stop the move at any time."
    }

    static func notPaired(_ name: String, to: String) -> String {
        "This phone isn’t paired with \(to). After the move you can’t reach \(name) from here until you add it."
    }

    /// Said of a computer that doesn't run a module the Fonso has data in. Nil when it runs them all.
    static func waitsThere(_ target: ComputerMoveTarget, name: String, to: String) -> String? {
        var seen = Set<String>()
        let modules = target.reasons.filter { $0.kind == "waits_for_module" }.compactMap(\.module)
            .map(ModuleNames.name(for:)).filter { seen.insert($0).inserted }
        guard let last = modules.last else { return nil }
        if modules.count == 1 {
            return "\(to) doesn’t run \(last). What that service keeps for \(name) waits there until it does."
        }
        let list = modules.dropLast().joined(separator: ", ") + " and " + last
        return "\(to) doesn’t run \(list). What those services keep for \(name) waits there until they do."
    }

    static func notConfirmed(_ name: String) -> String { "Where \(name) lives isn’t confirmed yet. Try again in a moment." }

    /// The line under a computer that isn't connected.
    static func notConnected(lastHeard: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let lastHeard else { return notConnected }
        return "\(notConnected) · Last heard from \(age(lastHeard, now: now, calendar: calendar))"
    }

    private static func age(_ then: Date, now: Date, calendar: Calendar) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(then)))
        switch seconds {
        case ..<60: return "just now"
        case ..<3_600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3_600) h ago"
        default: break
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: then), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "\(seconds / 3_600) h ago"
        case 1: return "yesterday"
        case ..<7: return "\(days) days ago"
        case ..<14: return "last week"
        case ..<30: return "\(days / 7) weeks ago"
        default: return then.formatted(date: .abbreviated, time: .omitted)
        }
    }

    /// Why a computer can't take the Fonso yet, from the first reason that names a module.
    static func cannotTake(_ target: ComputerMoveTarget) -> String {
        if let module = target.reasons.first(where: { $0.kind == "version_pair_untested" && $0.module != nil })?.module {
            return module == "magic-context" ? "Can’t read its memory yet" : "Can’t read its \(ModuleNames.name(for: module)) data yet"
        }
        if let module = target.reasons.first(where: { $0.kind == "different_runner" && $0.module != nil })?.module {
            return "Doesn’t run \(ModuleNames.name(for: module))"
        }
        return "Can’t take it yet"
    }

    // MARK: Refusals

    /// The computer's refusal of a start, or no answer.
    static func startRefusal(_ failure: ComputerMoveFailure, name: String, from place: String, to: String) -> String {
        guard let code = failure.code else { return unanswered }
        func module(_ member: String) -> String? { failure.detail[member].map(ModuleNames.name(for:)) }
        func shown(_ member: String) -> String? {
            guard let text = failure.detail[member], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return VisibleCodes.display(text)
        }
        switch code {
        case "agent_busy":
            return "\(name) is busy, so it can’t move now: \(busy(failure.busy, place: place)). Try again once it’s idle."
        case "not_holder", "claim_integrity_failed":
            return "\(name) doesn’t live on \(place) any more, so it can’t move from here."
        case "unknown_member": return "\(to) isn’t one of your computers any more."
        case "move_in_progress" where failure.detail["late_import"] != nil:
            // The last move has arrived, and a module still takes over the data that waited for it.
            return "\(name)’s last move isn’t finished yet: \(module("late_import") ?? "") still takes over its part. "
                + "Try again in a few minutes."
        case "move_in_progress": return "\(name) is already moving to another computer."
        case "move_cap": return "\(place) is already moving four Fonsos. Try again once one of them has moved."
        case "participant_unavailable":
            return module("module_id").map { "\($0) isn’t ready, so \(name) can’t move yet." } ?? "Part of \(name) can’t be moved yet."
        case "receiver_format_unsupported":
            return module("module").map { "\(to) can’t read what \($0) keeps for \(name) yet." } ?? "\(to) can’t read all of \(name) yet."
        case "live_ref_cap": return "\(name) has more chats than one move can carry."
        case "operator_declined": return "You didn’t confirm, so \(name) didn’t move."
        case "operator_presence_unavailable": return "\(place) couldn’t ask you to confirm, so \(name) didn’t move."
        case "hub_not_ready": return "Your computers aren’t connected to each other yet. Try again in a moment."
        case "identity_log_disabled": return "Sharing between your computers is off, so \(name) can’t move."
        case "unknown_agent", "gone": return "\(name) isn’t on \(place)."
        case "project_not_checked_out":
            guard let project = shown("project_name") else { break }
            return noFolder("project", named: project, on: shown("peer_name") ?? to)
        case "workspace_not_checked_out":
            guard let workspace = shown("workspace_name") else { break }
            return noFolder("workspace", named: workspace, on: shown("peer_name") ?? to)
        default: break
        }
        return "The move couldn’t start."
    }

    private static func noFolder(_ kind: String, named name: String, on computer: String) -> String {
        "\(computer) has no folder for the \(kind) “\(name)” yet. Choose one there first: open Alfonso on \(computer), then Projects & Workspaces."
    }

    /// What keeps the Fonso busy, after "it can't move now:".
    private static func busy(_ busy: ComputerMoveFailure.Busy?, place: String) -> String {
        switch busy?.reasonCode {
        case "run_active": "its chat is writing a reply"
        case "session_active": "one of its chats is still open"
        case "liveness_unknown", "busy_unknown": "\(place) can’t tell yet whether its chats are idle"
        default: busy?.participant.map { "\(ModuleNames.name(for: $0)) is still working for it" } ?? "something is still working for it"
        }
    }

    /// The computer's refusal of a stop, or no answer.
    static func stopRefusal(_ failure: ComputerMoveFailure, name: String, from place: String) -> String {
        switch failure.code {
        case nil: unanswered
        case "operator_declined": "You didn’t confirm, so nothing changed."
        case "operator_presence_unavailable": "\(place) couldn’t ask you to confirm, so nothing changed."
        case "unknown_move": "\(place) has no move of \(name) any more."
        default: "The move couldn’t be stopped."
        }
    }

    // MARK: Moving

    static func step(_ line: Int, name: String, from place: String, to: String) -> String {
        switch line {
        case 0: "Pausing \(name) and gathering what moves"
        case 1: "Sealing it for the trip"
        case 2: "Waiting for \(to) to take it"
        case 3: "Handing \(name) over to \(to)"
        default: "Clearing its copy on \(place)"
        }
    }

    /// The waiting step while the other computer isn't connected.
    static func waitingFor(_ to: String) -> String { "Waiting for \(to)" }
    static func waitsUntilConnected(_ name: String) -> String { "It isn’t connected, and \(name) can’t answer until it is." }

    /// Why a waiting step is paused, below its name.
    static func hold(_ hold: ComputerMoveRecord.Hold, line: Int) -> String {
        guard let module = hold.moduleId.map(ModuleNames.name(for:)) else { return line == 2 ? "Can’t reach it" : waiting }
        return hold.code == "unavailable" ? "Waiting for \(module) to get ready. Trying again…" : "Waiting for \(module)"
    }

    static func tooLate(_ to: String) -> String {
        "It can’t be stopped now: \(to) has started taking it over. It finishes on \(to)."
    }

    static func checking(_ computer: String) -> String { "Checking with \(computer)…" }
    static func unreachable(_ computer: String) -> String { "\(computer) can’t be reached right now." }

    /// Over the steps while a hold waits for somebody to repair a module.
    static func held(_ status: String, module: String?, name: String, to: String) -> String {
        switch (status, module) {
        case (ComputerMoveRecord.heldAsFork, let module?):
            "The move is stuck: \(module) on \(to) couldn’t take \(name) over, so it waits for a repair."
        case (ComputerMoveRecord.contractViolation, let module?):
            "The move is stuck: \(module) answered in a way it shouldn’t, so it waits for a repair."
        default: "The move is stuck and waits for a repair."
        }
    }

    static func stopStuck(_ name: String, on place: String) -> String {
        "Stopping the move is stuck, so \(name) stays paused on \(place)."
    }

    /// Only the computer itself can try a stuck stop again.
    static func stopStuckHelp(module: String?, on place: String) -> String {
        "\(module.map { "\($0) wouldn’t undo its part." } ?? "Part of the move wouldn’t undo itself.")"
            + " Once it’s fixed, try again in Alfonso on \(place)."
    }

    // MARK: Endings

    static func moved(to: String) -> String { "Moved to \(to)" }
    static func livesOn(_ name: String, to: String) -> String { "\(name) now lives on \(to)." }

    /// What the move left behind, with the counts of one module and reason added up, in the computer's order.
    static func lost(_ losses: [ComputerMoveRecord.Loss], name: String, from place: String, to: String) -> String? {
        var summed: [(module: String, reason: String, count: UInt64)] = []
        for loss in losses {
            if let index = summed.firstIndex(where: { $0.module == loss.participant && $0.reason == loss.reason }) {
                let (sum, overflow) = summed[index].count.addingReportingOverflow(loss.count)
                summed[index].count = overflow ? .max : sum
            } else {
                summed.append((loss.participant, loss.reason, loss.count))
            }
        }
        guard !summed.isEmpty else { return nil }
        return summed.map { loss in
            let module = ModuleNames.name(for: loss.module)
            if loss.reason == ComputerMoveRecord.optionalAbsent {
                return "\(to) doesn’t run \(module), so \(module)’s part of \(name) stayed on \(place). "
                    + "It goes with \(name) if it comes back here, or once \(to) runs \(module)."
            }
            return "\(module) on \(to) couldn’t carry \(loss.count) of what it keeps for it."
        }.joined(separator: " ")
    }

    /// The two sentences of a move that stopped before the other computer took the Fonso over.
    static func stoppedLines(_ move: ComputerMoveRecord, name: String, from place: String, to: String) -> (String, String) {
        guard let reason = move.reason, ["participant_refused", "door_refused", "diverged"].contains(reason) else {
            return ("\(name) stays on \(place) and works as before.",
                    move.reason == "operator" ? "You stopped the move before \(to) took it over."
                        : "It couldn’t finish, so it stopped before \(to) took it over.")
        }
        let service = move.refusalDetail?.moduleId.map(ModuleNames.name(for:)) ?? "A service"
        let why = if reason == "diverged" {
            move.refusalDetail?.state == "advanced" ? "\(service) has newer data for \(name) on \(to)."
                : "\(service) couldn’t verify \(name)’s data on \(to)."
        } else if move.refusalDetail?.code == "not_exportable" {
            "\(service) couldn’t prepare \(name)’s data for the move."
        } else {
            "\(service) refused the move to \(to)."
        }
        return ("\(name) stays on \(place).", why)
    }
}
