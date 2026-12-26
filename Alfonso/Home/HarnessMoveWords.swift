import Foundation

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
    static let notAvailableYet = "Not available right now."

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
        return options.map { option in
            let destination = Destination(harness: option.harness, runner: option.runnerModule, title: option.title,
                                          keepsOlderMessages: option.keepsOlderMessages, notice: option.notice)
            guard !option.offered else { return TargetRow(destination: destination, offered: true, current: false, note: nil) }
            return TargetRow(destination: destination, offered: false, current: option.reason == "same_harness",
                             note: rowLine(option, name: name, destination: destination.title, computer: computer))
        }
    }

    /// The line under a harness the computer says it would refuse. Desktop's
    /// tiles use the same lines; the sentence naming the harness is kept for a
    /// refusal after a press.
    private static func rowLine(_ option: HarnessMoveOption, name: String, destination: String, computer: String) -> String {
        switch option.reason {
        case "same_harness": return "\(name) already runs on \(destination)."
        case "harness_unsupported": return "Moving there isn’t supported yet."
        case "move_unavailable":
            let modules = option.missingModules.compactMap(ModuleNames.knownName(for:))
            var seen = Set<String>()
            let names = modules.filter { seen.insert($0).inserted }
            guard let last = names.last else { return "Not available on \(computer) right now." }
            let list = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
            return "Not available on \(computer) right now. \(list) \(names.count == 1 ? "isn’t" : "aren’t") ready for it."
        case "sealed_history_source_unsupported": return "\(name)’s harness can’t pass on its older messages yet."
        case "sealed_history_destination_unsupported": return "It can’t take over \(name)’s older messages yet."
        case "sealed_history_parts_unreadable": return "It can’t open \(name)’s older messages."
        case "sealed_history_compaction_unsupported": return "\(name)’s memory can’t follow its older messages there yet."
        default: return notAvailableYet
        }
    }

    static let open = "Move to another harness…"
    static let stop = "Stop the move"
    static let retry = "Try again"
    static let stopTooLate = "The move can't be stopped any more. It finishes on its own."

    static func moving(to harness: String) -> String {
        guard let harness = Harness(rawValue: harness) else { return "Moving to another harness" }
        return "Moving to \(harness.title)"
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
            return ("Move \(name) to \(destination)?",
                    "\(name) pauses for a few seconds while the messages in use move to a new chat on \(destination) with \(model). The older ones stay readable in this chat, and its memory goes with it. Messages you send meanwhile wait and arrive afterwards.\(notice)",
                    "Move to \(destination)")
        }
        let ending = oneWayHarnesses.contains(harness.harness)
            ? "It can’t move off \(destination) yet." : "A second move brings it back."
        return ("Move \(name) to \(destination)?",
                "\(name) pauses while its whole history moves to a new chat on \(destination) with \(model). Its memory goes with it. Then it carries on there. Messages you send meanwhile wait and arrive afterwards. \(ending)",
                "Move to \(destination)")
    }

    static func refusal(code: String?, name: String, harness: Destination, model: String, computer: String) -> String {
        if code == "model_not_served" { return "\(harness.title) doesn't offer \(model)." }
        return code.flatMap { refusalWords(code: $0, name: name, destination: harness.title, computer: computer) } ?? "The move couldn't start."
    }

    /// The words for an `agent.switch_harness` refusal that names no model.
    /// The move sheet uses them both when a start is refused and for a
    /// harness the computer already says it would refuse.
    private static func refusalWords(code: String, name: String, destination: String, computer: String) -> String? {
        switch code {
        case "agent_moving": "\(name) is moving to another computer. Try again once it's there."
        case "agent_archived": "\(name) is archived."
        case "switch_in_progress": "\(name) is already moving to another harness."
        case "same_harness": "\(name) already runs on \(destination)."
        // Names the harness: the sheet lists this beside harnesses that are offered.
        case "harness_unsupported": "\(name) can't move to \(destination) from here."
        case "move_unavailable": "Moving to another harness isn't ready on \(computer) yet."
        case "agent_unknown": "\(name) isn't on \(computer)."
        case "store_unavailable": "The computer couldn't start the move just now. Try again in a moment."
        case "sealed_history_source_unsupported":
            "\(name)'s harness can't pass on its older messages yet. Update CortexKit on \(computer) and try again."
        case "sealed_history_destination_unsupported":
            "\(destination) can't take over \(name)'s older messages yet. Pick another harness, or update CortexKit on \(computer) and try again."
        case "sealed_history_parts_unreadable":
            "\(destination) can't open \(name)'s older messages, so they would be missing there. Pick another harness."
        case "sealed_history_compaction_unsupported":
            "\(name)'s memory can't follow its older messages to \(destination) yet. Update CortexKit on \(computer) and try again."
        case "move_check_unavailable": "Magic Context couldn't check the move just now. Try again in a moment."
        default: nil
        }
    }

    static func step(_ step: HarnessMoveRecord.Step, name: String, harness: String) -> String {
        if step.name == "hold", step.state == "waiting" {
            return holdWaiting(step.blockerCode)
        }
        return knownStep(step.name, name: name, harness: harness) ?? "One more step"
    }

    private static func holdWaiting(_ code: String?) -> String {
        switch code {
        case "send_queued": "Waiting for message delivery"
        case "tool_call_in_flight": "Waiting for a tool call"
        case "session_moving": "Waiting for the transfer to another computer"
        case "compaction_wait": "Waiting for the history summary"
        case "turn_in_flight": "Waiting for a change to the chat"
        case "run_active": "Waiting for a run to finish"
        case "command_pending": "Waiting for a command"
        default: "Waiting to pause the chat"
        }
    }

    private static func knownStep(_ step: String, name: String, harness: String) -> String? {
        switch step {
        case "hold": "Pausing \(name)"
        case "wrap_up": "Summarizing its history"
        case "translate": "Preparing the new chat"
        case "seal": "Preparing older messages"
        case "export": "Collecting the current messages"
        case "import": "Bringing its history into \(Harness(rawValue: harness)?.title ?? "the new harness")"
        case "leave": "Closing the old chat"
        case "code_history": "Copying its undo history"
        case "check": "Checking its memory can move"
        case "move_memory": "Moving its memory"
        case "first_view": "Setting up the new chat"
        case "start": Harness(rawValue: harness).map { "Starting on \($0.title)" }
        default: nil
        }
    }

    static func stepDetail(_ step: HarnessMoveRecord.Step, now: Date, calendar: Calendar = .current) -> String? {
        var words: [String] = []
        if step.state == "waiting" {
            words.append(step.untilMs.map { "Waits until \(time($0, now: now, calendar: calendar))" } ?? "Waiting")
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
        let to = Harness(rawValue: move.to.harness)?.title ?? "another harness"
        if move.state == "stuck" {
            return .init(tone: .paused, title: "The move to \(to) didn't finish. \(name) is paused until it does.")
        }
        guard let current = move.steps.first(where: { $0.name == move.step }) else {
            return .init(tone: .running, title: "Moving to \(to)")
        }
        let words = "Moving to \(to): " + step(current, name: name, harness: move.to.harness)
        let count = figures(current).map { " · " + $0 } ?? ""
        // A waiting hold already says it is waiting in the step's title.
        guard current.state == "waiting", current.name != "hold" else {
            return .init(tone: .running, title: words + count)
        }
        if let until = current.untilMs {
            return .init(tone: .waiting, title: words + " waits until \(time(until, now: now, calendar: calendar))")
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
        return "\(done.formatted()) of \(total.formatted())"
    }

    /// A time today reads as the time alone; another day adds its date.
    private static func time(_ milliseconds: Int64, now: Date, calendar: Calendar) -> String {
        let until = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        return until.formatted(date: calendar.isDate(until, inSameDayAs: now) ? .omitted : .abbreviated,
                               time: .shortened)
    }

    static func done(name: String, harness: String) -> String {
        let destination = Harness(rawValue: harness)?.title ?? "the new harness"
        return "\(name) now runs on \(destination)."
    }

    static func stuck(name: String) -> String { "The move didn't finish. \(name) is paused until it does." }
    static func stopped(name: String) -> String { "The move stopped. \(name) carries on as before." }

    static func stoppedReason(_ move: HarnessMoveRecord, name: String) -> String? {
        if move.stopped?.code == "cancelled" { return "You stopped the move." }
        guard let failed = move.steps.first(where: { $0.state == "failed" }),
              let words = knownStep(failed.name, name: name, harness: move.to.harness),
              let first = words.first else { return nil }
        return ["It stopped while \(first.lowercased())\(words.dropFirst()).", stoppedBy(move.stopped)]
            .compactMap(\.self).joined(separator: " ")
    }

    /// Whose fault it was, in the app's own words: the module's are technical.
    private static func stoppedBy(_ stop: HarnessMoveRecord.Stop?) -> String? {
        guard let stop, let module = stop.module else { return nil }
        let part = module == "magic-context" ? "Magic Context" : ModuleNames.knownName(for: module)
        guard let part else { return nil }
        return switch stop.code {
        case "owner_refused": "\(part) refused that step."
        case "owner_unreachable": "\(part) didn't answer."
        case "owner_reply_unreadable": "\(part) gave an answer that couldn't be read."
        default: nil
        }
    }
}
