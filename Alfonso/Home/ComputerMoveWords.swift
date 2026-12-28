import Foundation
import SignedKit

/// What the app says about moving a Fonso to another computer, in the desktop app's sentences. That app says "this
/// computer" for the one it runs on. A phone isn't one of them, so the name of the computer the Fonso leaves stands there.
///
/// Every name goes in as it is shown: names another computer chose first pass `VisibleCodes.display`.
enum ComputerMoveWords {
    static let computer = String(localized: .Home.moveComputerLabel)
    static let open = String(localized: .Home.journeyOpen)
    static let reading = String(localized: .Home.journeyReading)
    static let unread = String(localized: .Home.journeyNotRead)
    static let noneElse = String(localized: .Home.journeyNoOther)
    static let noName = String(localized: .Home.journeyNoName)
    static let canTake = String(localized: .Home.journeyCanTakePaired)
    static let canTakeUnpaired = String(localized: .Home.journeyCanTakeStranger)
    static let notConnected = String(localized: .Home.journeyAway)
    static let cancel = String(localized: .Home.pkgCancel)
    static let tryAgain = String(localized: .Home.tryAgain)
    static let stop = String(localized: .Home.setupStopMove)
    static let stopping = String(localized: .Home.moveStopping)
    static let stopped = String(localized: .Home.journeyStopped)
    static let losses = String(localized: .Home.moveWithLosses)
    static let unanswered = String(localized: .Home.moveUnanswered)
    static let didntFinish = String(localized: .Home.journeyDidntFinish)
    static let waiting = String(localized: .Home.moveWaiting)

    /// Stands for the Fonso's name in a sentence that is drawn with its creature before the name. Unicode keeps this
    /// character for use inside a program, so no name has it.
    static let nameMark = UnicodeScalar(0xFDEF as UInt32).map { String(Character($0)) } ?? ""

    /// The sentence with the name back in its places.
    static func line(_ text: String, name: String) -> AgentNameLine {
        AgentNameLine.write { names in text.replacingOccurrences(of: nameMark, with: names.mark(name, as: name)) }
    }

    // MARK: Choosing

    static func title(_ name: String) -> String { String(localized: .Home.journeyTitle(name: name)) }
    static func button(_ to: String?) -> String { String(localized: .Home.journeyButton(computer: to)) }
    static func moving(to: String?) -> String { String(localized: .Home.journeyMovingTo(computer: to)) }

    /// What the move does, as the person confirms it.
    static func sentence(_ name: String, from place: String, to: String) -> String {
        String(localized: .Home.journeyText(name: name, source: place, computer: to))
    }

    static func away(_ name: String, to: String) -> String {
        String(localized: .Home.journeyCostAway(computer: to, name: name))
    }

    static func notPaired(_ name: String, to: String) -> String {
        String(localized: .Home.journeyCostStranger(computer: to, name: name))
    }

    /// Said of a computer that doesn't run a module the Fonso has data in. Nil when it runs them all.
    static func waitsThere(_ target: ComputerMoveTarget, name: String, to: String) -> String? {
        var seen = Set<String>()
        let modules = target.reasons.filter { $0.kind == "waits_for_module" }.compactMap(\.module)
            .map(ModuleNames.name(for:)).filter { seen.insert($0).inserted }
        guard let last = modules.last else { return nil }
        if modules.count == 1 {
            return String(localized: .Home.journeyCostWaitsOne(computer: to, service: last, name: name))
        }
        let list = String(localized: .Home.listTwo(first: modules.dropLast().joined(separator: ", "), second: last))
        return String(localized: .Home.journeyCostWaitsMany(computer: to, services: list, name: name))
    }

    static func notConfirmed(_ name: String) -> String { String(localized: .Home.journeyNotConfirmed(name: name)) }

    /// The line under a computer that isn't connected.
    static func notConnected(lastHeard: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let lastHeard else { return notConnected }
        return String(localized: .Home.journeyAwaySince(age: age(lastHeard, now: now, calendar: calendar)))
    }

    private static func age(_ then: Date, now: Date, calendar: Calendar) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(then)))
        switch seconds {
        case ..<60: return String(localized: .Home.ageJustNow)
        case ..<3_600: return String(localized: .Home.ageMinAgo(minutes: seconds / 60))
        case ..<86_400: return String(localized: .Home.ageHAgo(hours: seconds / 3_600))
        default: break
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: then), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return String(localized: .Home.ageHAgo(hours: seconds / 3_600))
        case 1: return String(localized: .Home.ageYesterday)
        case ..<7: return String(localized: .Home.ageDaysAgo(days: days))
        case ..<14: return String(localized: .Home.ageLastWeek)
        case ..<30: return String(localized: .Home.ageWeeksAgo(weeks: days / 7))
        default: return then.formatted(date: .abbreviated, time: .omitted)
        }
    }

    /// Why a computer can't take the Fonso yet, from the first reason that names a module.
    static func cannotTake(_ target: ComputerMoveTarget) -> String {
        if let module = target.reasons.first(where: { $0.kind == "version_pair_untested" && $0.module != nil })?.module {
            return module == "magic-context" ? String(localized: .Home.journeyCannotReadMemory) : String(localized: .Home.journeyCannotRead(service: ModuleNames.name(for: module)))
        }
        if let module = target.reasons.first(where: { $0.kind == "different_runner" && $0.module != nil })?.module {
            return String(localized: .Home.journeyDoesntRun(service: ModuleNames.name(for: module)))
        }
        return String(localized: .Home.journeyCannotTake)
    }

    // MARK: Refusals

    /// The computer's refusal of a start, or no answer.
    static func startRefusal(_ failure: ComputerMoveFailure, name: String, from place: String, to: String?) -> String {
        guard let code = failure.code else { return unanswered }
        func module(_ member: String) -> String? { failure.detail[member].map(ModuleNames.name(for:)) }
        func shown(_ member: String) -> String? {
            guard let text = failure.detail[member], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return VisibleCodes.display(text)
        }
        switch code {
        case "agent_busy":
            return String(localized: .Home.journeyBusy(name: name, reason: busy(failure.busy, place: place)))
        case "not_holder", "claim_integrity_failed":
            return String(localized: .Home.journeyMovedAway(name: name, source: place))
        case "unknown_member": return String(localized: .Home.journeyTargetGone(computer: to))
        case "move_in_progress" where failure.detail["late_import"] != nil:
            // The last move has arrived, and a module still takes over the data that waited for it.
            return String(localized: .Home.journeyStillArrives(name: name, service: module("late_import") ?? ""))
        case "move_in_progress": return String(localized: .Home.journeyMovesAlready(name: name))
        case "move_cap": return String(localized: .Home.journeyTooManyMoves(source: place))
        case "participant_unavailable":
            return module("module_id").map { String(localized: .Home.journeyNotReady(service: $0, name: name)) } ?? String(localized: .Home.journeyNotReadyPart(name: name))
        case "receiver_format_unsupported":
            return module("module").map { String(localized: .Home.journeyTargetCannotRead(computer: to, service: $0, name: name)) } ?? String(localized: .Home.journeyTargetCannotReadAll(computer: to, name: name))
        case "live_ref_cap": return String(localized: .Home.journeyTooManyChats(name: name))
        case "operator_declined": return String(localized: .Home.journeyDeclined(name: name))
        case "operator_presence_unavailable": return String(localized: .Home.journeyCouldntAsk(source: place, name: name))
        case "hub_not_ready": return String(localized: .Home.journeyHubNotReady)
        case "identity_log_disabled": return String(localized: .Home.journeySharingOff(name: name))
        case "unknown_agent", "gone": return String(localized: .Home.journeyNotThere(name: name, source: place))
        case "project_not_checked_out":
            guard let project = shown("project_name") else { break }
            return (shown("peer_name") ?? to).map { String(localized: .Home.journeyProjectNeedsFolder(computer: $0, project: project, again: $0)) }
                ?? String(localized: .Home.journeyProjectNeedsFolderAnotherComputer(project: project))
        case "workspace_not_checked_out":
            guard let workspace = shown("workspace_name") else { break }
            return (shown("peer_name") ?? to).map { String(localized: .Home.journeyWorkspaceNeedsFolder(computer: $0, workspace: workspace, again: $0)) }
                ?? String(localized: .Home.journeyWorkspaceNeedsFolderAnotherComputer(workspace: workspace))
        default: break
        }
        return String(localized: .Home.moveCouldntStart)
    }

    /// What keeps the Fonso busy, after "it can't move now:".
    private static func busy(_ busy: ComputerMoveFailure.Busy?, place: String) -> String {
        switch busy?.reasonCode {
        case "run_active": String(localized: .Home.journeyBusyWriting)
        case "session_active": String(localized: .Home.journeyBusyOpen)
        case "liveness_unknown", "busy_unknown": String(localized: .Home.journeyBusyUnknown(source: place))
        default: busy?.participant.map { String(localized: .Home.journeyBusyWith(service: ModuleNames.name(for: $0))) } ?? String(localized: .Home.journeyBusySomething)
        }
    }

    /// The computer's refusal of a stop, or no answer.
    static func stopRefusal(_ failure: ComputerMoveFailure, name: String, from place: String) -> String {
        switch failure.code {
        case nil: unanswered
        case "operator_declined": String(localized: .Home.journeyStopDeclined)
        case "operator_presence_unavailable": String(localized: .Home.journeyStopCouldntAsk(source: place))
        case "unknown_move": String(localized: .Home.journeyStopNoMove(source: place, name: name))
        default: String(localized: .Home.moveCouldntStop)
        }
    }

    // MARK: Moving

    static func step(_ line: Int, name: String, from place: String, to: String?) -> String {
        switch line {
        case 0: String(localized: .Home.journeyStepGathers(name: name))
        case 1: String(localized: .Home.journeyStepSeals)
        case 2: String(localized: .Home.journeyStepWaits(computer: to))
        case 3: String(localized: .Home.journeyStepHandsOver(name: name, computer: to))
        default: String(localized: .Home.journeyStepClears(source: place))
        }
    }

    /// The waiting step while the other computer isn't connected.
    static func waitingFor(_ to: String?) -> String { String(localized: .Home.journeyStepWaitsAway(computer: to)) }
    static func waitsUntilConnected(_ name: String) -> String { String(localized: .Home.journeyNoteAway(name: name)) }

    /// Why a waiting step is paused, below its name.
    static func hold(_ hold: ComputerMoveRecord.Hold, line: Int, to: String?) -> String {
        // The other computer's own reason. It tries again by itself.
        if hold.code == "receiver_disk_full" { return String(localized: .Home.journeyNoteDiskFull(computer: to)) }
        guard let module = hold.moduleId.map(ModuleNames.name(for:)) else { return line == 2 ? String(localized: .Home.journeyNoteCannotReach) : waiting }
        return hold.code == "unavailable" ? String(localized: .Home.journeyNoteGetsReady(service: module)) : String(localized: .Home.moveWaitsForService(service: module))
    }

    static func tooLate(_ to: String?) -> String {
        to.map { String(localized: .Home.journeyTooLate(computer: $0, again: $0)) } ?? String(localized: .Home.journeyTooLateAnotherComputer)
    }

    static func checking(_ computer: String) -> String { String(localized: .Home.journeyChecking(source: computer)) }
    static func unreachable(_ computer: String) -> String { String(localized: .Home.moveSourceUnreachable(source: computer)) }

    /// Over the steps while a hold waits for somebody to repair a module.
    static func held(_ status: String, module: String?, name: String, to: String?) -> String {
        switch (status, module) {
        case (ComputerMoveRecord.heldAsFork, let module?):
            String(localized: .Home.journeyStuckTakeOver(service: module, computer: to, name: name))
        case (ComputerMoveRecord.contractViolation, let module?):
            String(localized: .Home.journeyStuckBrokeWord(service: module))
        default: String(localized: .Home.journeyStuck)
        }
    }

    static func stopStuck(_ name: String, on place: String) -> String {
        String(localized: .Home.journeyStopStuck(name: name, source: place))
    }

    /// Only the computer itself can try a stuck stop again.
    static func stopStuckHelp(module: String?, on place: String) -> String {
        module.map { String(localized: .Home.journeyStopStuckService(service: $0, source: place)) }
            ?? String(localized: .Home.journeyStopStuckPart(source: place))
    }

    // MARK: Endings

    static func moved(to: String?) -> String { String(localized: .Home.journeyMoved(computer: to)) }
    static func livesOn(_ name: String, to: String?) -> String { String(localized: .Home.journeyLivesOn(name: name, computer: to)) }

    /// What the move left behind, with the counts of one module and reason added up, in the computer's order.
    static func lost(_ losses: [ComputerMoveRecord.Loss], name: String, from place: String, to: String?) -> String? {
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
                return String(localized: .Home.journeyLostAbsent(computer: to, service: module, again: module, name: name, source: place)) + " "
                    + String(localized: .Home.journeyLostAbsentLater(name: name, computer: to, service: module))
            }
            return String(localized: .Home.journeyLostSome(service: module, computer: to, count: String(loss.count)))
        }.joined(separator: " ")
    }

    /// The two sentences of a move that stopped before the other computer took the Fonso over.
    static func stoppedLines(_ move: ComputerMoveRecord, name: String, from place: String, to: String?) -> (String, String) {
        guard let reason = move.reason, ["participant_refused", "door_refused", "diverged"].contains(reason) else {
            return (String(localized: .Home.journeyStays(name: name, source: place)),
                    move.reason == "operator" ? String(localized: .Home.journeyStoppedByYou(computer: to))
                        : String(localized: .Home.journeyStoppedItself(computer: to)))
        }
        let service = move.refusalDetail?.moduleId.map(ModuleNames.name(for:))
        let why = if reason == "diverged" {
            move.refusalDetail?.state == "advanced" ? newerThere(service, name: name, to: to) : notVerified(service, name: name, to: to)
        } else if move.refusalDetail?.code == "not_exportable" {
            String(localized: .Home.journeyServiceNotPrepared(service: service, name: name))
        } else {
            knownReason(move.refusalDetail, on: to) ?? refusedBy(service, to: to)
        }
        return (String(localized: .Home.journeyStaysOnly(name: name, source: place)), why)
    }

    /// Why the module refused and what helps, in the app's language. Nil where its reason isn't known to this app.
    private static func knownReason(_ detail: ComputerMoveRecord.Detail?, on computer: String?) -> String? {
        guard let module = detail?.moduleId, let causes = detail?.causes,
              let said = Trouble(causes, module: module, on: computer)?.first, said.isKnown else { return nil }
        return [said.says, said.help].compactMap { $0.map { CauseText().string($0) } }.joined(separator: " ")
    }

    private static func newerThere(_ service: String?, name: String, to: String?) -> String {
        switch (service, to) {
        case let (service?, to?): String(localized: .Home.journeyServiceNewer(service: service, name: name, computer: to))
        case let (service?, nil): String(localized: .Home.journeyServiceNewerAnotherComputer(service: service, name: name))
        case let (nil, to?): String(localized: .Home.journeyServiceNewerAService(name: name, computer: to))
        case (nil, nil): String(localized: .Home.journeyServiceNewerAServiceAnotherComputer(name: name))
        }
    }

    private static func notVerified(_ service: String?, name: String, to: String?) -> String {
        switch (service, to) {
        case let (service?, to?): String(localized: .Home.journeyServiceNotVerified(service: service, name: name, computer: to))
        case let (service?, nil): String(localized: .Home.journeyServiceNotVerifiedAnotherComputer(service: service, name: name))
        case let (nil, to?): String(localized: .Home.journeyServiceNotVerifiedAService(name: name, computer: to))
        case (nil, nil): String(localized: .Home.journeyServiceNotVerifiedAServiceAnotherComputer(name: name))
        }
    }

    private static func refusedBy(_ service: String?, to: String?) -> String {
        switch (service, to) {
        case let (service?, to?): String(localized: .Home.journeyServiceRefused(service: service, computer: to))
        case let (service?, nil): String(localized: .Home.journeyServiceRefusedAnotherComputer(service: service))
        case let (nil, to?): String(localized: .Home.journeyServiceRefusedAService(computer: to))
        case (nil, nil): String(localized: .Home.journeyServiceRefusedAServiceAnotherComputer)
        }
    }
}
