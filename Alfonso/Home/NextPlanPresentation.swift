import Foundation

/// The words of the New plan row and sheet, in one place so tests and both
/// entry points use the same sentences.
enum NextPlanWords {
    static func title(_ name: String) -> String { "\(name)’s next plan" }
    static let rowTitle = "New plan"

    /// Once the next message will use the plan there is no decision left.
    static func rowValue(_ plan: AgentFleetPlan?) -> String? {
        guard let plan, plan.pending > 0 else { return nil }
        let mode = plan.applyMode.flatMap(NextPlanChanges.ApplyMode.init(rawValue:))
        guard !NextPlanChanges.ApplyMode.startsWithNextMessage(mode, applies: plan.applies) else { return nil }
        return plan.internalOnly == true ? "Internal changes" : "Waiting"
    }

    static func cacheRebuild(_ name: String) -> String { "\(name) will use the new plan at the next cache rebuild." }
    static func alsoAtReduction(_ time: String) -> String { "After \(time), it can also start at a context reduction." }
    static func alsoWithNextMessage(_ time: String) -> String { "After \(time), it can also start with the next message." }
    static func atReduction(_ name: String) -> String { "\(name) will use the new plan at the next context reduction." }
    static let cantWait = "This runner can’t wait for a context reduction."
    static let lostReductionSupport = "This runner can’t wait for a context reduction right now. The plan is still waiting."
    static func fallbackConfirmed(_ name: String) -> String {
        "\(cantWait) \(name) will use the new plan with the next message."
    }
    static func withNextMessage(_ name: String) -> String { "Applies with \(name)’s next message." }
    static func afterThisTurn(_ name: String) -> String {
        "\(name) will finish this turn and use the new plan with the next message."
    }
    static let unreadable = "Couldn’t load the new plan."
    static func latest(_ name: String) -> String { "\(name) is using the latest plan." }
    /// No plan waits after a flush whose reply was lost, with no proof that
    /// the flush's plan was the one applied.
    static let nothingWaiting = "No plan change is waiting."
    static let partialDiff = "Only part of this change is shown."
    static let checking = "Checking when the plan will apply\u{2026}"

    static let whatChanges = "What changes"
    static func whatSeesNow(_ name: String) -> String { "What \(name) sees now" }
    static let timing = "Timing"
    static let model = "Model"
    static let tools = "Tools"
    static let instructions = "Instructions"
    static let notices = "How notices are written"
    static let internalOnly = "Internal plan details changed."
    static let earlierMissing = "The computer didn’t send the earlier version."
    static let before = "Before"
    static let after = "After"
    static let headInstructions = "Instructions for this Fonso"

    static func stillUsing(_ name: String, tools: Bool, instructions: Bool) -> String? {
        switch (tools, instructions) {
        case (true, true): "\(name) is still using the previous tools and instructions."
        case (true, false): "\(name) is still using the previous tools."
        case (false, true): "\(name) is still using the previous instructions."
        case (false, false): nil
        }
    }

    static func cacheCost(_ name: String) -> String {
        "Applying now can rebuild the prompt cache and cost more. Waiting lets \(name) reuse the cache."
    }
    static func thinking(_ name: String) -> String {
        "\(name) may lose earlier thinking. Your messages and replies stay in the chat."
    }
    static let busyApplyNow = "Apply now takes effect after this turn, with the next message."
    /// The busy note when the only action is Apply with next message, which
    /// must not mention Apply now.
    static let busyNextMessage = "This turn will finish first."

    static let applyAtReduction = "Apply on next context reduction"
    static let applyNow = "Apply now"
    static let applyWithNextMessage = "Apply with next message"
    static let tryAgain = "Try again"

    static func change(_ change: NextPlanChanges.Change) -> String {
        switch change {
        case .added: "Added"
        case .changed: "Changed"
        case .removed: "Removed"
        }
    }

    /// Why a flush didn't go through, in plain words: never a raw code or
    /// the computer's own text.
    static func failure(_ error: any Error) -> String {
        if let code = error.managementCode { return refusal(code: code) }
        return notSent
    }

    static func refusal(code: String) -> String {
        switch code {
        case "operator_required": "You don’t have permission to change when this plan starts."
        case "runner_head_not_runner_head": "This Fonso no longer has a plan to change."
        default: "The computer didn’t accept the change."
        }
    }

    static let notSent = "The request didn’t reach the computer. Nothing changed."
}

/// What the New plan sheet shows, worked out from the model's state without
/// drawing, so every state can be tested.
struct NextPlanSheetContent: Equatable {
    enum State: Equatable { case loading, unreadable, latest, plan }

    struct Row: Equatable {
        enum Status: Equatable { case none, added, changed, removed }
        let id: String
        let title: String
        var detail: String? = nil
        var status: Status = .none
        /// Lines shown when the row is expanded; empty rows don't expand.
        var expanded: [Line] = []
        var statusWord: String? {
            switch status {
            case .none: nil
            case .added: NextPlanWords.change(.added)
            case .changed: NextPlanWords.change(.changed)
            case .removed: NextPlanWords.change(.removed)
            }
        }
    }

    enum Line: Equatable {
        case deletion(String)
        case addition(String)
        case label(String)
        case code(String)
        case note(String)
    }

    struct Group: Equatable {
        /// Nil for a group shown without a subheading.
        let title: String?
        let rows: [Row]
        /// A sentence shown in place of rows.
        var sentence: String? = nil
    }

    struct Action: Equatable {
        let title: String
        let when: NextPlanWire.When
        let primary: Bool
    }

    var state: State
    var title: String
    var intro: String? = nil
    var groups: [Group] = []
    var currentModel: String? = nil
    var currentNote: String? = nil
    var timing: [String] = []
    /// The timing the person already chose, shown above the remaining action.
    var selected: String? = nil
    /// A note above the actions, such as a runner that can't wait.
    var footnote: String? = nil
    /// Why the last tap didn't go through.
    var failure: String? = nil
    var actions: [Action] = []
    var actionsEnabled = true
    var offersTryAgain = false
    /// The busy note's index in `timing`, drawn with emphasis.
    var emphasizedTiming: Int? = nil

    init(state: State, title: String) {
        self.state = state
        self.title = title
    }
}

@MainActor
enum NextPlanPresentation {
    struct Input {
        var name: String
        var read: NextPlanModel.Read
        var write: NextPlanModel.Write
        /// A read is in flight while an earlier one shows.
        var refreshing = false
        /// The fleet says the head is in a turn.
        var busy = false
        /// `run_in_progress` from this sheet's last accepted flush.
        var flushRunInProgress: Bool? = nil
        /// Whether the computer offers `runner_head.flush`.
        var flushOffered = true
        /// No plan waits after a lost flush, and nothing proves that flush's
        /// plan applied: the sheet then says only that no change waits.
        var appliedUnproven = false
        var now = Date()
        var calendar = Calendar.current
        var locale = Locale.current
        var modelName: (RunnerHeadModel) -> String = {
            HeadModelPresentation.modelName(provider: $0.provider, model: $0.model, answer: nil)
        }
    }

    static func content(_ input: Input) -> NextPlanSheetContent {
        let name = input.name
        var content = NextPlanSheetContent(state: .loading, title: NextPlanWords.title(name))
        let changes: NextPlanChanges
        switch input.read {
        case .notRead, .reading:
            return content
        case .failed:
            content.state = .unreadable
            content.intro = NextPlanWords.unreadable
            content.offersTryAgain = true
            content.actionsEnabled = !input.refreshing
            return content
        case let .read(read):
            changes = read
        }
        guard changes.pending else {
            content.state = .latest
            content.intro = input.appliedUnproven ? NextPlanWords.nothingWaiting : NextPlanWords.latest(name)
            return content
        }
        content.state = .plan
        content.groups = groups(changes, input: input)
        if let before = changes.modelBefore { content.currentModel = input.modelName(before) }
        content.currentNote = NextPlanWords.stillUsing(
            name, tools: changes.toolsChanged, instructions: changes.instructionsChanged)

        let checking: Bool
        if case .checking = input.write { checking = true } else { checking = false }
        content.intro = checking ? NextPlanWords.checking : intro(changes, input: input)
        if !checking, input.flushOffered, changes.generation != nil {
            offer(changes, into: &content, name: name)
        }
        if case let .failed(sentence) = input.write { content.failure = sentence }
        if case let .cannotWait(generation) = input.write, generation == changes.generation,
           changes.applyMode == .freePoints {
            content.failure = NextPlanWords.lostReductionSupport
            content.footnote = nil
        }
        if case .sending = input.write { content.actionsEnabled = false }
        if input.refreshing { content.actionsEnabled = false }

        if !content.actions.isEmpty { content.timing.append(NextPlanWords.cacheCost(name)) }
        if changes.toolsChanged, (changes.modelBefore ?? changes.modelAfter)?.provider == "anthropic" {
            content.timing.append(NextPlanWords.thinking(name))
        }
        if input.busy, !content.actions.isEmpty {
            let onlyNextMessage = content.actions.map(\.title) == [NextPlanWords.applyWithNextMessage]
            content.emphasizedTiming = content.timing.count
            content.timing.append(onlyNextMessage ? NextPlanWords.busyNextMessage : NextPlanWords.busyApplyNow)
        }
        return content
    }

    /// The opening sentence: when the plan will start, from the plan's own
    /// `apply_mode`, never from a runner's name or a write that succeeded.
    static func intro(_ changes: NextPlanChanges, input: Input) -> String? {
        let name = input.name
        switch changes.applyMode {
        case .freePoints:
            let base = NextPlanWords.cacheRebuild(name)
            guard let at = changes.nextViewAtMs, let supported = changes.nextViewSupported else { return base }
            let time = deadline(at, now: input.now, calendar: input.calendar, locale: input.locale)
            return base + " " + (supported ? NextPlanWords.alsoAtReduction(time) : NextPlanWords.alsoWithNextMessage(time))
        case .nextView:
            return NextPlanWords.atReduction(name)
        case .nextRun:
            return NextPlanWords.fallbackConfirmed(name)
        case .now:
            return (input.flushRunInProgress ?? input.busy) ? NextPlanWords.afterThisTurn(name)
                : NextPlanWords.withNextMessage(name)
        case nil:
            switch changes.applies {
            case "rebuild": return NextPlanWords.cacheRebuild(name)
            case "next_run": return NextPlanWords.withNextMessage(name)
            default: return nil
            }
        }
    }

    /// The choices left for this plan. A new timing is offered only when the
    /// computer named a recognized mode and said whether the runner can wait.
    private static func offer(_ changes: NextPlanChanges, into content: inout NextPlanSheetContent, name: String) {
        let now = NextPlanSheetContent.Action(title: NextPlanWords.applyNow, when: .now, primary: false)
        switch changes.applyMode {
        case .freePoints:
            switch changes.nextViewSupported {
            case true?:
                content.actions = [
                    .init(title: NextPlanWords.applyAtReduction, when: .nextView, primary: true), now,
                ]
            case false?:
                content.footnote = NextPlanWords.cantWait
                content.actions = [.init(title: NextPlanWords.applyWithNextMessage, when: .now, primary: true)]
            case nil:
                content.actions = [now]
            }
        case .nextView:
            content.selected = NextPlanWords.atReduction(name)
            content.actions = [now]
        case .nextRun, .now:
            break
        case nil:
            if changes.applies == "rebuild" { content.actions = [now] }
        }
    }

    static func groups(_ changes: NextPlanChanges, input: Input) -> [NextPlanSheetContent.Group] {
        typealias Row = NextPlanSheetContent.Row
        var groups: [NextPlanSheetContent.Group] = []
        if changes.modelChanged, let before = changes.modelBefore, let after = changes.modelAfter {
            groups.append(.init(title: NextPlanWords.model, rows: [
                Row(id: "model", title: "\(input.modelName(before)) \u{2192} \(input.modelName(after))"),
            ]))
        }
        if changes.toolsChanged {
            groups.append(.init(title: NextPlanWords.tools, rows: changes.tools.map { tool in
                var expanded: [NextPlanSheetContent.Line] = []
                if let before = tool.before, let after = tool.after {
                    expanded = [.label(NextPlanWords.before), .code(before), .label(NextPlanWords.after), .code(after)]
                }
                return Row(id: "tool-\(tool.change)-\(tool.name)", title: tool.name,
                           detail: tool.module.map(ModuleNames.name(for:)), status: status(tool.change),
                           expanded: expanded)
            }))
        }
        if changes.instructionsChanged {
            groups.append(.init(title: NextPlanWords.instructions, rows: changes.instructions.enumerated().map { index, text in
                let title = text.preset == "head" ? NextPlanWords.headInstructions
                    : (text.title.flatMap { $0.isEmpty ? nil : $0 } ?? NextPlanWords.instructions)
                let diff: [NextPlanSheetContent.Line] = text.lines.map { lines in
                    lines.map { $0.kind == .deletion ? .deletion($0.text) : .addition($0.text) }
                } ?? [.note(NextPlanWords.earlierMissing)]
                // A diff cut at the computer's size cap says so at its end.
                let expanded = diff + (text.truncated && text.lines != nil ? [.note(NextPlanWords.partialDiff)] : [])
                return Row(id: "instruction-\(index)", title: title, detail: text.module.map(ModuleNames.name(for:)),
                           status: status(text.change), expanded: expanded)
            }))
        }
        if changes.noticeTemplatesChanged {
            groups.append(.init(title: nil, rows: [Row(id: "notices", title: NextPlanWords.notices, status: .changed)]))
        }
        if groups.isEmpty {
            groups.append(.init(title: nil, rows: [], sentence: NextPlanWords.internalOnly))
        }
        return groups
    }

    private static func status(_ change: NextPlanChanges.Change) -> NextPlanSheetContent.Row.Status {
        switch change {
        case .added: .added
        case .changed: .changed
        case .removed: .removed
        }
    }

    /// The deadline in local time, with the day when it isn't today. The
    /// computer's check can run up to ten minutes later, so this is never a
    /// countdown.
    static func deadline(_ ms: Int64, now: Date, calendar: Calendar, locale: Locale) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        let template = days == 0 ? "jmm" : (abs(days) < 7 ? "EEEjmm" : "MMMdjmm")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
