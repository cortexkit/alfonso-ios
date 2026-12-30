import Foundation

/// What the phone asks of the person before it runs a command, decided by the
/// strictest effect the command declares (user-commands/v1, "Confirmation by
/// effect", phone column).
enum CommandConfirmation: Equatable, Sendable {
    /// No Run at all: the preview is the answer. A `read` command, one that
    /// declares no `run`, and one with an effect this app doesn't know.
    case previewOnly
    /// A tap on Run: `reversible`.
    case tap
    /// The hold (`HoldToConfirm`): `ends`, `narrow`,
    /// `writes_files`, `context_change`.
    case hold
    /// The phone's biometric check alone: `widen`.
    case biometric
    /// The hold, then the biometric check: `spend`, `destroys`.
    case holdThenBiometric

    /// The effects the contract lists. Anything else is unknown, and the
    /// contract says an app offers no run for it, only the preview.
    static let knownEffects: Set<String> = [
        "read", "reversible", "ends", "narrow", "writes_files", "destroys", "widen", "context_change", "spend",
    ]

    init(effects: [String], declaresRun: Bool) {
        guard declaresRun, !effects.isEmpty, !effects.contains("read"),
              effects.allSatisfy(Self.knownEffects.contains)
        else {
            self = .previewOnly
            return
        }
        var hold = false
        var biometric = false
        for effect in effects {
            switch effect {
            case "ends", "narrow", "writes_files", "context_change": hold = true
            case "spend", "destroys": hold = true; biometric = true
            case "widen": biometric = true
            default: break
            }
        }
        switch (hold, biometric) {
        case (false, false): self = .tap
        case (true, false): self = .hold
        case (false, true): self = .biometric
        case (true, true): self = .holdThenBiometric
        }
    }

    var offersRun: Bool { self != .previewOnly }
    var needsHold: Bool { self == .hold || self == .holdThenBiometric }
    var needsBiometric: Bool { self == .biometric || self == .holdThenBiometric }
}

/// The app's own sentences for the codes a module sends. Known codes get their
/// own line; any other code gets a generic one. A raw code is never shown.
enum CommandWording {
    /// Why a preview says the command can't run now.
    static func unavailable(_ reason: String?, module: String) -> String {
        switch reason {
        case "nothing_to_land": return String(localized: .Commands.commandNoLand)
        case "queued_in_recent_tail":
            return String(localized: .Commands.commandNoFlushRecent)
        case "thinking_hold": return String(localized: .Commands.commandThinking)
        case "summary_running": return String(localized: .Commands.commandSummaryRunning)
        case "nothing_running": return String(localized: .Commands.commandNothingRunning)
        case "program_not_answering": return String(localized: .Commands.commandProgramSilent)
        case "not_supported_here": return String(localized: .Commands.commandProgramCant)
        case "already_on": return String(localized: .Commands.commandAlreadyOn)
        case "already_off": return String(localized: .Commands.commandAlreadyOff)
        case "not_managed": return String(localized: .Commands.commandNotManaged(module: ModuleNames.name(for: module)))
        case "not_bound" where module == "aft": return String(localized: .Commands.commandNotWorkingHere(module: ModuleNames.name(for: module)))
        default: return String(localized: .Commands.commandCantRun)
        }
    }

    /// What a run did.
    static func outcome(_ outcome: String) -> String {
        switch outcome {
        case "scheduled": return String(localized: .Commands.commandNextRequest)
        case "applied": return String(localized: .Commands.commandDone)
        // Magic Context's "Run dreamer now": the run began.
        case "started": return String(localized: .Commands.commandStarted)
        case "approval_declined": return String(localized: .Commands.commandDeclined)
        case "approval_expired": return String(localized: .Commands.commandApprovalLate)
        // The computer's check isn't set up or can't be shown, a restart cut it
        // off, or nobody answered it within its two minutes.
        case "approval_unavailable": return String(localized: .Commands.commandApprovalUnavailable)
        // Another approval is open, or a declined one keeps new ones back for a moment.
        case "approval_busy": return String(localized: .Commands.commandApprovalBusy)
        case "device_proof_required": return String(localized: .Commands.commandNeedsProof)
        case "request_conflict": return String(localized: .Commands.commandRunConflict)
        case "preview_stale": return String(localized: .Commands.commandChanged)
        // Nothing started: the module hasn't read the chat yet, or the chat
        // must run once more first. Trying again later works.
        case "not_ready": return String(localized: .Commands.commandNotReady)
        // Summaries end only between two finished turns, and there is none yet.
        case "no_safe_boundary": return String(localized: .Commands.commandNoBoundary)
        case "not_applied": return String(localized: .Commands.commandNothingChanged)
        // The facts beside it say how much was stopped and how much may still run.
        case "stop_incomplete": return String(localized: .Commands.commandStopIncomplete)
        case "stop_all_turn_not_ended": return String(localized: .Commands.commandReplyNotEnded)
        case "outcome_unknown": return uncertain
        // A module may answer with an outcome of its own, and the shared list
        // grows. An outcome this app doesn't know may mean nothing ran, so its
        // line says neither that the command ran nor that it worked.
        default: return String(localized: .Commands.commandUnknownAnswer)
        }
    }

    /// Whether an outcome means the command did its work: only the outcomes
    /// known to say so. An unknown one shows the neutral mark, not the tick.
    static func succeeded(_ outcome: String) -> Bool {
        ["applied", "scheduled", "started"].contains(outcome)
    }

    static func unreachable(module: String, computerName: String?) -> String {
        String(localized: .Commands.commandUnreachable(module: ModuleNames.name(for: module), computer: computerName))
    }

    static func notExposed(computerName: String?) -> String {
        String(localized: .Commands.commandNotFromPhone(computer: computerName))
    }

    static let previewFailed = String(localized: .Commands.commandPreviewFailed)
    static let uncertain = String(localized: .Commands.commandRunUncertain)
    static let refused = String(localized: .Commands.commandRefused)
    static let waitingForApproval = String(localized: .Commands.commandWaitsForApproval)
    static let holdHint = String(localized: .Commands.commandHold)
    static let biometricDeclined = "\(String(localized: .Commands.commandNotRun)) \(VerificationWords.incomplete)"

    /// The button that opens what a run points at, for the kinds the chat has
    /// a route to. A work item has none in a chat yet, so it gets no button.
    static func openTitle(_ kind: String) -> String? {
        switch kind {
        case "ask": return String(localized: .Commands.commandOpenQuestion)
        case "artifact": return String(localized: .Commands.commandOpenArtifact)
        default: return nil
        }
    }
}

/// One fact as the card draws it: the shared library's wording and tone, or
/// the fact's label beside a neutral placeholder when the library refuses it.
struct CommandFactLine: Equatable, Sendable {
    let label: String
    let text: String
    let tone: RichTone
    let refused: Bool

    /// Shown in place of a refused fact's value.
    static let placeholder = "—"

    init(label: String, text: String, tone: RichTone, refused: Bool) {
        self.label = label
        self.text = text
        self.tone = tone
        self.refused = refused
    }

    init(_ fact: CommandFact) {
        if let result = try? FactFormatting.format(fact.json), case .formatted(let formatted) = result {
            self.init(label: formatted.label, text: formatted.text, tone: formatted.tone, refused: false)
            return
        }
        let label: String
        if let result = try? FactFormatting.format(fact.json), case .refused(let refusedLabel, _) = result,
           let refusedLabel, !refusedLabel.isEmpty {
            label = refusedLabel
        } else {
            label = Self.label(of: fact) ?? ""
        }
        self.init(label: label, text: Self.placeholder, tone: .neutral, refused: true)
    }

    private static func label(of fact: CommandFact) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(fact.json.utf8)) as? [String: Any] else {
            return nil
        }
        return object["label"] as? String
    }

    /// A table cell is a fact without a label. The row's label is lent to it so
    /// the shared library words it like any other fact; only its text is drawn.
    static func cell(_ cell: CommandFact, row: String) -> CommandFactLine {
        guard var object = try? JSONSerialization.jsonObject(with: Data(cell.json.utf8)) as? [String: Any],
              object["label"] == nil
        else { return CommandFactLine(label: row, text: placeholder, tone: .neutral, refused: true) }
        object["label"] = row
        guard let labelled = CommandFact(object: object) else {
            return CommandFactLine(label: row, text: placeholder, tone: .neutral, refused: true)
        }
        return CommandFactLine(labelled)
    }

    /// A figure as "61% (was 78%)": both numbers worded by the shared library
    /// in the figure's unit.
    static func figure(_ figure: UserCommandPreview.Figure) -> CommandFactLine {
        func worded(_ value: Double) -> String? {
            let fact = CommandFact(object: ["label": figure.label, "value": value, "unit": figure.unit] as [String: Any])
            guard let fact else { return nil }
            let line = CommandFactLine(fact)
            return line.refused ? nil : line.text
        }
        guard let now = worded(figure.value) else {
            return CommandFactLine(label: figure.label, text: placeholder, tone: .neutral, refused: true)
        }
        let text = figure.was.flatMap(worded).map { String(localized: .Commands.commandWas(now: now, was: $0)) } ?? now
        return CommandFactLine(label: figure.label, text: text, tone: .neutral, refused: false)
    }
}
