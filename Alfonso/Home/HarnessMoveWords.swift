import Foundation
import SignedKit

enum HarnessMoveWords {
    enum Harness: String, CaseIterable {
        case openCode = "opencode2"
        case claudeCode = "claude-code"
        case modelRunner = "broca"
        case antigravity
        case pi

        /// The harnesses a computer can move to that doesn't list them itself.
        static let unlisted: [Self] = [.openCode, .claudeCode, .modelRunner]

        var title: String {
            switch self {
            case .openCode: "OpenCode 2"
            case .claudeCode: "Claude Code"
            case .modelRunner: "Model Runner"
            case .antigravity: "Antigravity"
            case .pi: "Pi"
            }
        }

        var runner: String { self == .modelRunner ? ChatRouting.Runner.broca : ChatRouting.Runner.thalamus }
    }

    /// A harness the move sheet can name: its wire name, the runner module
    /// that serves it, and the title shown. A harness the computer lists that
    /// this build doesn't know keeps the computer's names.
    struct Destination: Equatable {
        let harness: String
        let runner: String
        let title: String
        var keepsOlderMessages = false
        var notice: String? = nil

        init(harness: String, runner: String, title: String, keepsOlderMessages: Bool = false, notice: String? = nil) {
            self.harness = harness
            self.runner = runner
            self.title = title
            self.keepsOlderMessages = keepsOlderMessages
            self.notice = notice
        }

        init(_ harness: Harness) {
            self.init(harness: harness.rawValue, runner: harness.runner, title: harness.title)
        }
    }

    /// One harness on the move sheet's first page.
    struct TargetRow: Equatable {
        let destination: Destination
        /// Whether the person can choose it.
        let offered: Bool
        /// Whether the Fonso runs on it now.
        let current: Bool
        /// One plain sentence saying why it can't be chosen; nil when it can.
        let note: String?
    }

    /// The line under a harness that can't be chosen, when its refusal code has
    /// no words of its own. The code itself is never shown. Matches Desktop.
    static let notAvailableYet = String(localized: .Home.setupWhyOtherMove)

    /// The sheet's rows, in the order `agent.switch_targets` lists them.
    /// `options` is nil when that read failed or the computer doesn't offer it;
    /// then every other harness this build knows is listed and can be chosen,
    /// which is the fallback for computers without the operation.
    static func targetRows(_ options: [HarnessMoveOption]?, from: Harness, name: String, computer: String) -> [TargetRow] {
        guard let options else {
            return Harness.unlisted.filter { $0 != from }.map {
                TargetRow(destination: Destination($0), offered: true, current: false, note: nil)
            }
        }
        let stays = chatStays(options, name: name) != nil
        return options.map { option in
            let destination = Destination(harness: option.harness, runner: option.runnerModule, title: option.title,
                                          keepsOlderMessages: option.keepsOlderMessages, notice: option.notice)
            guard !option.offered else { return TargetRow(destination: destination, offered: true, current: false, note: nil) }
            let isToldAbove = stays && option.reason.flatMap { reasonsToStay[$0] } != nil
            return TargetRow(destination: destination, offered: false, current: option.reason == "same_harness",
                             note: isToldAbove ? nil : rowLine(option, name: name, destination: destination.title, computer: computer))
        }
    }

    /// The reasons that are about the chat and not about one harness, each with the cause whose sentence `CauseWords` has for it.
    private static let reasonsToStay = [
        "sealed_history_needs_summary": (code: "older_messages_need_summary", group: "wait"),
        "sealed_history_damaged": (code: "older_messages_damaged", group: "other"),
        "sealed_history_blocked": (code: "older_messages_cannot_move_now", group: "other"),
    ]

    /// Why the chat can't move now, whatever harness it would be. Every harness then has the same reason, so the sheet says it once above them.
    static func chatStays(_ options: [HarnessMoveOption]?, name: String) -> String? {
        options?.lazy.filter { !$0.offered }.compactMap { $0.reason.flatMap { whyItStays($0, name: name) } }.first
    }

    private static func whyItStays(_ reason: String, name: String) -> String? {
        guard let why = reasonsToStay[reason] else { return nil }
        let fonso: KeptJSON = .object(["id": .string(name), "name": .string(name)])
        let cause: KeptJSON = .object(["code": .string(why.code), "group": .string(why.group), "values": .object(["fonso": fonso])])
        return (try? KeptJSON.object(["causes": .list([cause])]).data()).flatMap { told(.init(object: $0)) }
    }

    /// What happened and what the person can do. Nil without a cause for which `CauseWords` has a sentence.
    private static func told(_ causes: Trouble.Causes?) -> String? {
        guard let why = Trouble(causes, module: "prefrontal", on: nil), why.first.isKnown else { return nil }
        return [why.first.says, why.first.help].compactMap { $0.map { CauseText().string($0) } }.joined(separator: " ")
    }

    /// The line under a harness the computer says it would refuse. Desktop's
    /// tiles use the same lines; the sentence naming the harness is kept for a
    /// refusal after a press.
    private static func rowLine(_ option: HarnessMoveOption, name: String, destination: String, computer: String) -> String {
        switch option.reason {
        case "same_harness": return String(localized: .Home.setupMoveAlreadyRuns(name: name, harness: destination))
        case "harness_unsupported": return String(localized: .Home.setupMoveNotSupported)
        case "move_unavailable":
            let modules = option.missingModules.compactMap(ModuleNames.knownName(for:))
            var seen = Set<String>()
            let names = modules.filter { seen.insert($0).inserted }
            guard let last = names.last else { return String(localized: .Home.setupMoveNotAvailableOn(computer: computer)) }
            let list = names.count == 1 ? last : String(localized: .Home.listTwo(first: names.dropLast().joined(separator: ", "), second: last))
            return names.count == 1 ? String(localized: .Home.setupMoveNotReadyOne(computer: computer, service: list))
                : String(localized: .Home.setupMoveNotReadyMany(computer: computer, services: list))
        case "sealed_history_source_unsupported": return String(localized: .Home.setupWhyCannotLeave(name: name))
        case "sealed_history_destination_unsupported": return String(localized: .Home.setupWhyCannotArrive(name: name))
        case "sealed_history_parts_unreadable": return String(localized: .Home.setupWhyUnreadable(name: name))
        case "sealed_history_compaction_unsupported": return String(localized: .Home.setupWhyMemory(name: name))
        default: return notAvailableYet
        }
    }

    static let open = String(localized: .Home.setupMoveOpen)
    static let stop = String(localized: .Home.setupStopMove)
    static let retry = String(localized: .Home.tryAgain)
    static let stopTooLate = String(localized: .Home.moveStopTooLate)

    static func moving(to harness: String) -> String {
        String(localized: .Home.setupMoveTo(harness: Harness(rawValue: harness)?.title))
    }

    /// Harnesses no runner can export a chat from yet, so a move onto one
    /// can't be undone by a second move. Matches Desktop's confirmation.
    static let oneWayHarnesses: Set<String> = [Harness.modelRunner.rawValue, Harness.antigravity.rawValue]

    /// A move that copies carries the Fonso's whole history; only the last
    /// sentence depends on whether it can move back.
    /// One that keeps the older messages in place says so, with the computer's notice.
    static func confirmation(name: String, harness: Destination, model: String) -> (title: String, body: String, move: String) {
        let destination = harness.title
        if harness.keepsOlderMessages {
            let notice = harness.notice.map { "\n\n\($0)" } ?? ""
            return (String(localized: .Home.setupMoveQuestionTitle(name: name, harness: destination)),
                    String(localized: .Home.setupMoveQuestionStays(name: name, harness: destination, model: model)) + notice,
                    String(localized: .Home.setupMoveYes(harness: destination)))
        }
        let body = oneWayHarnesses.contains(harness.harness)
            ? String(localized: .Home.setupMoveQuestionOneWay(name: name, harness: destination, model: model, again: destination))
            : String(localized: .Home.setupMoveQuestionCopied(name: name, harness: destination, model: model))
        return (String(localized: .Home.setupMoveQuestionTitle(name: name, harness: destination)),
                body,
                String(localized: .Home.setupMoveYes(harness: destination)))
    }

    static func refusal(code: String?, name: String, harness: Destination, model: String, computer: String, causes: Trouble.Causes? = nil) -> String {
        if code == "model_not_served" { return String(localized: .Home.setupMoveRefuseModel(harness: harness.title, model: model)) }
        return code.flatMap {
            refusalWords(code: $0, name: name, destination: harness.title, computer: computer) ?? told(causes) ?? whyItStays($0, name: name)
        } ?? String(localized: .Home.setupMoveStartOther)
    }

    /// The words for an `agent.switch_harness` refusal that names no model.
    /// The move sheet uses them both when a start is refused and for a
    /// harness the computer already says it would refuse.
    private static func refusalWords(code: String, name: String, destination: String, computer: String) -> String? {
        switch code {
        case "agent_moving": String(localized: .Home.setupFonsoMoves(name: name))
        case "agent_archived": String(localized: .Home.setupMoveRefuseArchived(name: name))
        case "switch_in_progress": String(localized: .Home.setupMoveRefuseInProgress(name: name))
        case "same_harness": String(localized: .Home.setupMoveAlreadyRuns(name: name, harness: destination))
        // Names the harness: the sheet lists this beside harnesses that are offered.
        case "harness_unsupported": String(localized: .Home.setupMoveRefuseUnsupported(name: name, harness: destination))
        case "move_unavailable": String(localized: .Home.setupMoveRefuseUnavailable(computer: computer))
        case "agent_unknown": String(localized: .Home.setupMoveRefuseUnknown(name: name, computer: computer))
        case "store_unavailable": String(localized: .Home.setupMoveRefuseStore)
        case "sealed_history_source_unsupported":
            String(localized: .Home.setupMoveRefuseSource(name: name, computer: computer))
        case "sealed_history_destination_unsupported":
            String(localized: .Home.setupMoveRefuseDest(harness: destination, name: name, computer: computer))
        case "sealed_history_parts_unreadable":
            String(localized: .Home.setupMoveRefuseParts(harness: destination, name: name))
        case "sealed_history_compaction_unsupported":
            String(localized: .Home.setupMoveRefuseMemory(name: name, harness: destination, computer: computer))
        case "move_check_unavailable": String(localized: .Home.setupMoveRefuseCheck)
        default: nil
        }
    }

    static func step(_ step: HarnessMoveRecord.Step, name: String, harness: String) -> String {
        if step.name == "hold", step.state == "waiting" {
            return holdWaiting(step.blockerCode)
        }
        return knownStep(step.name, name: name, harness: harness) ?? String(localized: .Home.setupStepOther)
    }

    private static func holdWaiting(_ code: String?) -> String {
        switch code {
        case "send_queued": String(localized: .Home.setupWaitDelivery)
        case "tool_call_in_flight": String(localized: .Home.setupWaitTool)
        case "session_moving": String(localized: .Home.setupWaitTransfer)
        case "compaction_wait": String(localized: .Home.setupWaitSummary)
        case "turn_in_flight": String(localized: .Home.setupWaitChat)
        case "run_active": String(localized: .Home.setupWaitRun)
        case "command_pending": String(localized: .Home.setupWaitCommand)
        default: String(localized: .Home.setupWaitPause)
        }
    }

    private static func knownStep(_ step: String, name: String, harness: String) -> String? {
        switch step {
        case "hold": String(localized: .Home.setupStepPause(name: name))
        case "wrap_up": String(localized: .Home.setupStepSummarize)
        case "translate": String(localized: .Home.setupStepTranslate)
        case "seal": String(localized: .Home.setupStepPrepareOlder)
        case "export": String(localized: .Home.setupStepCollect)
        case "import": String(localized: .Home.setupStepImport(harness: Harness(rawValue: harness)?.title))
        case "leave": String(localized: .Home.setupStepLeave)
        case "code_history": String(localized: .Home.setupStepUndo)
        case "check": String(localized: .Home.setupStepCheck)
        case "move_memory": String(localized: .Home.setupStepMemory)
        case "first_view": String(localized: .Home.setupStepSetup)
        case "start": Harness(rawValue: harness).map { String(localized: .Home.setupStepStart(harness: $0.title)) }
        default: nil
        }
    }

    static func stepDetail(_ step: HarnessMoveRecord.Step, now: Date, calendar: Calendar = .current) -> String? {
        var words: [String] = []
        if step.state == "waiting" {
            words.append(step.untilMs.map { String(localized: .Home.setupWaitsUntil(time: time($0, now: now, calendar: calendar))) } ?? String(localized: .Home.setupStepWaits))
        }
        if ["running", "waiting"].contains(step.state), let figures = figures(step) {
            words.append(figures)
        }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    /// The one line at the end of the chat while a move runs, waits or is
    /// stuck: "Moving to Claude Code: Summarizing its history · 340 of 880".
    /// The phone shows no other line there. The desktop words its move line
    /// the same way, so both apps say the same.
    static func chatLine(_ move: HarnessMoveRecord, name: String, now: Date,
                         calendar: Calendar = .current) -> SummarizerProgress? {
        guard move.isOpen else { return nil }
        let to = Harness(rawValue: move.to.harness)?.title
        if move.state == "stuck" {
            return .init(tone: .paused, title: String(localized: .Home.setupMoveLineStuck(harness: to, name: name)))
        }
        guard let current = move.steps.first(where: { $0.name == move.step }) else {
            return .init(tone: .running, title: String(localized: .Home.setupMoveTo(harness: to)))
        }
        let stepWords = step(current, name: name, harness: move.to.harness)
        let words = String(localized: .Home.setupMoveLineStep(harness: to, step: stepWords))
        let count = figures(current).map { " · " + $0 } ?? ""
        // A waiting hold already says it is waiting in the step's title.
        guard current.state == "waiting", current.name != "hold" else {
            return .init(tone: .running, title: words + count)
        }
        if let until = current.untilMs {
            return .init(tone: .waiting, title: String(localized: .Home.setupMoveLineWaits(harness: to, step: stepWords,
                                                    time: time(until, now: now, calendar: calendar))))
        }
        return .init(tone: .waiting, title: words + count)
    }

    private static func figures(_ step: HarnessMoveRecord.Step) -> String? {
        let progress = step.progress
        let counts = switch step.name {
        case "wrap_up": (progress?.wrapup?.doneMessages, progress?.wrapup?.totalMessages)
        case "seal": (progress?.done, progress?.total)
        default: (nil, nil) as (Int?, Int?)
        }
        guard let done = counts.0, let total = counts.1 else { return nil }
        return String(localized: .Home.setupMoveProgress(done: SentenceValues().count(done), total: SentenceValues().count(total)))
    }

    /// A time today reads as the time alone; another day adds its date.
    private static func time(_ milliseconds: Int64, now: Date, calendar: Calendar) -> String {
        let until = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let values = SentenceValues(now: now, calendar: calendar)
        return calendar.isDate(until, inSameDayAs: now) ? values.time(until) : values.dayAndTime(until, year: .always)
    }

    static func done(name: String, harness: String) -> String {
        String(localized: .Home.setupMoveDone(name: name, harness: Harness(rawValue: harness)?.title))
    }

    static func stuck(name: String) -> String { String(localized: .Home.setupMoveStuck(name: name)) }
    static func stopped(name: String) -> String { String(localized: .Home.setupMoveStopped(name: name)) }

    static func stoppedReason(_ move: HarnessMoveRecord, name: String) -> String? {
        if move.stopped?.code == "cancelled" { return String(localized: .Home.setupMoveStoppedByYou) }
        let by = stoppedBy(move.stopped)
        // A reason that the app knows says more than the step at which the move stopped. Only that a part refused a step doesn't.
        if let why = Trouble(move.stopped?.causes, module: "prefrontal", on: nil), why.first.isKnown, by == nil || why.reason != nil {
            return [why.first.says, why.reason?.says, why.first.help ?? why.reason?.help]
                .compactMap { $0.map { CauseText().string($0) } }.joined(separator: " ")
        }
        guard let failed = move.steps.first(where: { $0.state == "failed" }),
              let words = stoppedWhile(failed.name, name: name, harness: move.to.harness) else { return nil }
        return [words, by].compactMap(\.self).joined(separator: " ")
    }

    /// At which step a move stopped. Nil for a step that `knownStep` doesn't name either.
    private static func stoppedWhile(_ step: String, name: String, harness: String) -> String? {
        switch step {
        case "hold": String(localized: .Home.setupStoppedWhilePause(name: name))
        case "wrap_up": String(localized: .Home.setupStoppedWhileSummarize)
        case "translate": String(localized: .Home.setupStoppedWhileTranslate)
        case "seal": String(localized: .Home.setupStoppedWhilePrepare)
        case "export": String(localized: .Home.setupStoppedWhileCollect)
        case "leave": String(localized: .Home.setupStoppedWhileLeave)
        case "code_history": String(localized: .Home.setupStoppedWhileUndo)
        case "check": String(localized: .Home.setupStoppedWhileCheck)
        case "move_memory": String(localized: .Home.setupStoppedWhileMemory)
        case "first_view": String(localized: .Home.setupStoppedWhileSetup)
        case "import": String(localized: .Home.setupStoppedWhileImport(harness: Harness(rawValue: harness)?.title))
        case "start": Harness(rawValue: harness).map { String(localized: .Home.setupStoppedWhileStart(harness: $0.title)) }
        default: nil
        }
    }

    /// Whose fault it was, in the app's own words: the module's are technical.
    private static func stoppedBy(_ stop: HarnessMoveRecord.Stop?) -> String? {
        guard let stop, let module = stop.module, let part = ModuleNames.knownName(for: module) else { return nil }
        return switch stop.code {
        case "owner_refused": String(localized: .Home.moveStepRefused(service: part))
        case "owner_unreachable": String(localized: .Home.moveStepUnanswered(service: part))
        case "owner_reply_unreadable": String(localized: .Home.moveStepUnreadable(service: part))
        default: nil
        }
    }
}
