import Foundation
import OSLog
import SignedKit

/// One automation as the shared rules of the page know it (`automations-page` in cortexkit/alfonso-rules), and what the app draws besides.
struct AutomationFacts: Equatable {
    typealias Told = AutomationsPageRules.Automation
    typealias Need = AutomationsPageRules.Need

    let id: LocatedFlow.ID
    let told: Told
    /// The name of its kind's picture.
    var icon: String?

    /// What it needs from the person. The rules place it by the same answer.
    var need: Need? {
        guard !told.heldByReview else { return nil }
        return switch told.stands {
        case .on, .unknown: told.needs ?? (told.lastRun?.failed == true ? .runFailed : nil)
        case let .off(need): need
        case .paused: nil
        }
    }

    static func key(_ id: LocatedFlow.ID) -> String { id.computer + "/" + id.flow }
}

extension AutomationFacts.Need {
    /// Nothing went wrong: it only waits for the person.
    var onlyWaits: Bool {
        switch self {
        case .approval, .updateApproval, .key, .signIn: true
        case .runFailed, .decision, .stoppedByComputer, .stoppedByMove: false
        }
    }
}

/// The shared rules with the automations of one page. They sort once for each new answer, so a page keeps them while somebody types and
/// while the minutes go by.
@MainActor
final class AutomationPlaces {
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "automations")
    private var rules: AutomationsPageRules?
    private var told: [AutomationFacts.Told] = []

    func arrange(_ all: [AutomationFacts.Told]) -> AutomationsPageRules? {
        if let rules {
            if told != all { rules.take(all) }
        } else {
            do { rules = try AutomationsPageRules(languages: Bundle.main.preferredLocalizations, automations: all) }
            catch { Self.log.fault("the rules for automations couldn't begin") }
        }
        told = all
        return rules
    }
}

// MARK: From what the computers sent

extension AutomationFacts {
    init(_ row: LocatedFlow, lookup: FlowLookup) {
        let flow = row.flow, fonso = FlowPresentation.agentReached(flow) ?? flow.owner
        let purpose = FlowPresentation.displayText(FlowPresentation.purposeBelowTitle(flow))
        let kindID = Self.kindID(flow), template = kindID.flatMap { lookup.catalog.template($0, computerID: row.computerID) }
        let (stands, needs) = Self.stands(flow)
        id = row.id
        icon = template?.icon ?? flow.icon
        told = Told(
            key: Self.key(row.id), name: lookup.name(row), line: purpose == nil ? nil : Self.line(flow.summary, purpose: purpose), purpose: purpose,
            kind: kindID.map { id in
                Told.Kind(id: id, title: FlowPresentation.displayText(flow.kind?.title) ?? FlowPresentation.displayText(template?.title),
                          line: Self.line(flow.kind?.summary, purpose: Self.line(template?.summary, purpose: template?.purpose)))
            },
            fonso: fonso.map { Told.Fonso(id: $0, name: lookup.agentName($0), workspace: nil) }, computer: row.computerName,
            values: FlowPresentation.parameterWords(flow), stands: stands, needs: needs, heldByReview: row.held != nil,
            lastRun: flow.lastRun.map { Told.Run(at: $0.atMs, failed: $0.outcome == "failed") }, nextRunAt: Self.nextRun(flow),
            runsOnce: flow.when?.repeats == false)
    }

    /// The kind of `flow`: what its computer calls it, else the persona's package if the persona keeps it, else its template.
    static func kindID(_ flow: FlowSummary) -> String? {
        flow.kind?.id ?? (FlowPresentation.isKeptByPersona(flow) ? flow.persona?.package : flow.template) ?? package(ofKept: flow)
    }

    /// Automations before 0.1.6 names no package for a copy that a persona or a module keeps, so it's read off the copy's id: the package,
    /// `_` and 16 hexadecimal digits.
    private static func package(ofKept flow: FlowSummary) -> String? {
        guard flow.managedBy != nil, let match = flow.flowId.wholeMatch(of: /(.+)_[0-9a-f]{16}/) else { return nil }
        return String(match.1)
    }

    /// The short line of an automation or a template. An older computer sends only the whole purpose, which the row then cuts.
    static func line(_ summary: String?, purpose: String?) -> String? {
        (FlowPresentation.displayText(summary) ?? FlowPresentation.displayText(purpose))?.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private static func nextRun(_ flow: FlowSummary) -> Int64? {
        flow.nextRunAtMs ?? flow.when?.schedule?.at.flatMap(FlowDateText.date).map { Int64($0.timeIntervalSince1970 * 1_000) }
    }

    private static func stands(_ flow: FlowSummary) -> (Told.Stands, Need?) {
        if flow.persona?.off == true { return (.paused, nil) }
        switch flow.state {
        case FlowState.enabled: return (.on, needOfUpdate(flow))
        case FlowState.needsReconcile: return (.on, .decision)
        case FlowState.pendingApproval:
            if flow.installDeclineReason != nil { return (.off(need: .stoppedByComputer), nil) }
            if flow.waitingOn == "keys" { return (.off(need: .key), nil) }
            return (flow.disabled?.by == "move" ? afterMove(flow) : .off(need: .approval), nil)
        case FlowState.disabled:
            switch flow.disabled?.by {
            // The switch of its persona is one that the person turns.
            case nil, "operator", "owner", "persona": return (.paused, nil)
            case "move": return (afterMove(flow), nil)
            default: return (.off(need: .stoppedByComputer), nil)
            }
        default: return (.unknown, nil)
        }
    }

    private static func afterMove(_ flow: FlowSummary) -> Told.Stands {
        switch flow.disabled?.code {
        case "waits_for_card": .off(need: .approval)
        case "waits_for_key": .off(need: .key)
        // The person was asked after the move and said no.
        case "declined": .paused
        default: .off(need: .stoppedByMove)
        }
    }

    private static func needOfUpdate(_ flow: FlowSummary) -> Need? {
        // An update that was turned down is over, and the version before it goes on.
        guard flow.installDeclineReason == nil, let update = flow.updatePending, update.version > 0 else { return nil }
        if update.waitingOn == "keys" || update.code == "secret_vault_choice_required" { return .key }
        return FlowPresentation.displayText(update.cardID) == nil ? nil : .updateApproval
    }
}
