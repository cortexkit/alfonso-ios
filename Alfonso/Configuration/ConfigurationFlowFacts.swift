import Foundation

/// What the Flows tab of an Alfonso's "made of" page says, worked out from the facts the phone has and
/// kept apart from the views so it can be checked without drawing them. Only what the computer sent is
/// projected: a value it left out stays out, and nothing is guessed from a name, a time or a trigger.
struct ConfigurationFlowFacts: Equatable {
    typealias Wire = ConfigurationWire

    /// How far the flows that reach this Alfonso could be read.
    enum Reading: Equatable {
        /// A hire preview: there is no Alfonso yet, so nothing is read.
        case notRead
        /// No answer yet; `failed` once a read has failed.
        case unread(failed: Bool)
        /// The computer doesn't share its flows with this phone.
        case unavailable
        /// A list arrived. `stale` when the latest refresh failed and the list is the one before it;
        /// `incomplete` when the computer couldn't list the flows that reach the Alfonso through its workspace.
        case read(stale: Bool, incomplete: Bool)
    }

    /// One flow copy that reaches this Alfonso.
    struct Copy: Equatable {
        let flow: FlowSummary
        let name: String
        /// Why the copy isn't running, in words, for a copy under Not active; nil for an active one.
        let stateLine: AgentNameLine?
        let tone: FlowPresentation.Tone
        let schedule: String?
        let stops: String?
        let originLine: AgentNameLine?
        let purpose: String?
        let currentVersion: Int?
        let update: FlowPresentation.UpdateNotice?
        let expires: String?
        let lastRun: String
        let lastRunFailed: Bool

        var id: String { flow.flowId }
        var state: String? { stateLine?.text }
        var origin: String? { originLine?.text }
    }

    /// One flow setting under Available.
    struct Setting: Equatable {
        let item: Wire.Flow
        /// The number of active copies linked to this setting, when known and above zero.
        let active: Int?
    }

    enum Kind: String, Equatable { case automatic, onDemand, other }

    struct Group: Equatable {
        let kind: Kind
        let settings: [Setting]
        /// The distinct active copies across the group's settings, when known and above zero.
        let active: Int?
    }

    let reading: Reading
    let active: [Copy]
    let notActive: [Copy]
    let readyToAdd: [Wire.Flow]
    let available: [Group]

    var hasCompleteList: Bool {
        if case .read(_, incomplete: false) = reading { return true }
        return false
    }

    /// The facts behind one projection.
    struct Input {
        let agentID: String
        /// The Alfonso's name, as the page says it.
        let agentDisplayName: String
        let snapshot: Wire.Snapshot?
        let personaTitle: String?
        /// The flows read for the Alfonso, or nil in a hire preview.
        let flows: AgentFlowsModel.Phase?
        let copies: [FlowSummary]
        let lastReadFailed: Bool
        let membershipUnavailable: Bool
        let templates: [String: FlowTemplate]
        let computerName: String?
        let dates: FlowDateText
        let now: Date
        /// An agent's name, when the phone knows it.
        let agentName: (String) -> String?
    }

    /// Enabled and running as written: no hold, no pause record and not turned off for its persona. A pending
    /// update doesn't stop the version that serves now, and a failed last run doesn't stop the flow.
    static func isActive(_ flow: FlowSummary) -> Bool {
        flow.state == FlowState.enabled && flow.installHold == nil && flow.disabled == nil && flow.persona?.off != true
    }

    init(_ input: Input) {
        reading = switch input.flows {
        case nil: .notRead
        case .unread?: .unread(failed: input.lastReadFailed)
        case .unavailable?: .unavailable
        case .read?: .read(stale: input.lastReadFailed, incomplete: input.membershipUnavailable)
        }
        var listedIDs = Set<String>()
        let listed: [FlowSummary] = if case .read = reading {
            input.copies.filter { $0.state != FlowState.removed && listedIDs.insert($0.flowId).inserted }
        } else { [] }
        active = listed.filter(Self.isActive).map { Self.copy($0, active: true, input) }
        notActive = listed.filter { !Self.isActive($0) }.map { Self.copy($0, active: false, input) }

        let declared = input.snapshot?.flows ?? []
        let keys = Set(declared.map(\.key))
        var seen = keys
        let others = (input.snapshot?.other?.flows ?? []).filter { seen.insert($0.key).inserted }
        // Grouped by what is saved, so checking a row stages it in place rather than moving it.
        readyToAdd = others.filter { !$0.checked }
        let settings = declared + others.filter(\.checked)

        let countable: Bool = if case .read(_, incomplete: false) = reading { true } else { false }
        let countableCopies = countable ? active.filter { !$0.id.isEmpty } : []
        let activeIDs = Set(countableCopies.map(\.id))
        var ownedByTemplate: [String: Set<String>] = [:]
        for copy in countableCopies where copy.flow.owner == input.agentID {
            if let template = copy.flow.template, !template.isEmpty {
                ownedByTemplate[template, default: []].insert(copy.id)
            }
        }
        available = [Kind.automatic, .onDemand, .other].compactMap { kind in
            let items = settings.filter { Self.kind(of: $0) == kind }
            guard !items.isEmpty else { return nil }
            var groupIDs = Set<String>()
            let rows = items.map { item in
                let matches: Set<String> = switch kind {
                // A setting's confirmed IDs identify its copies, not whether they are active for this Alfonso.
                case .automatic: activeIDs.intersection(item.flowIDs ?? [])
                case .onDemand: Self.onDemandTemplate(for: item).flatMap { ownedByTemplate[$0] } ?? []
                case .other: []
                }
                groupIDs.formUnion(matches)
                return Setting(item: item, active: matches.isEmpty ? nil : matches.count)
            }
            return Group(kind: kind, settings: rows, active: groupIDs.isEmpty ? nil : groupIDs.count)
        }
    }

    private static func onDemandTemplate(for item: Wire.Flow) -> String? {
        if let templateID = item.templateID { return templateID.isEmpty ? nil : templateID }
        // Only plain packages already name the template. A catalog package such as @scope/name needs template_id.
        guard !item.package.isEmpty, !item.package.hasPrefix("@"), !item.package.contains("/") else { return nil }
        return item.package
    }

    /// How a flow setting starts. A value this app doesn't know stays apart rather than being guessed into a group.
    static func kind(of item: Wire.Flow) -> Kind {
        switch item.runs {
        case "automatic": .automatic
        case "on_demand": .onDemand
        default: .other
        }
    }

    private static func copy(_ flow: FlowSummary, active: Bool, _ input: Input) -> Copy {
        let template = flow.displayTemplateKey.flatMap { input.templates[$0] }
        // A missing name reads as "a Fonso", never a raw id.
        let named: (String) -> String? = { input.agentName($0) ?? String(localized: .Configuration.makeupAFonso) }
        let state: AgentNameLine?
        let tone: FlowPresentation.Tone
        if active {
            state = nil
            tone = .working
        } else if flow.persona?.off == true {
            state = AgentNameLine.write(agentName: named) { names in
                FlowPresentation.cardStatus(flow, audience: input.agentDisplayName, agentName: names.name)
            }
            tone = .paused
        } else if let hold = flow.installHold {
            state = AgentNameLine(FlowPresentation.holdLine(hold, computerName: input.computerName))
            tone = .paused
        } else if flow.state == FlowState.disabled || flow.disabled != nil {
            state = AgentNameLine.write(agentName: named) { FlowPresentation.pausedStatus(flow, agentName: $0.name) }
            tone = .paused
        } else {
            state = AgentNameLine(FlowPresentation.stateLabel(flow))
            tone = FlowPresentation.tone(flow)
        }
        return Copy(flow: flow, name: FlowPresentation.name(flow, template: template, dates: input.dates),
                    stateLine: state, tone: tone, schedule: FlowPresentation.scheduleText(flow, dates: input.dates),
                    stops: FlowPresentation.stopText(flow), originLine: origin(flow, template: template, input),
                    purpose: FlowPresentation.displayText(FlowPresentation.purposeBelowTitle(flow)),
                    currentVersion: FlowPresentation.currentVersion(flow), update: FlowPresentation.updateNotice(flow),
                    expires: flow.expiresAtMs.map(input.dates.day),
                    lastRun: FlowPresentation.lastRunLine(flow.lastRun, now: input.now),
                    lastRunFailed: flow.lastRun?.outcome == "failed")
    }

    /// Where the copy came from, naming only a recorded maker. A persona flow is named only when its persona's
    /// title is known: from the copy itself, or because it is this Alfonso's own persona.
    private static func origin(_ flow: FlowSummary, template: FlowTemplate?, _ input: Input) -> AgentNameLine? {
        func byMaker(you: LocalizedStringResource, fonso: @escaping (String) -> LocalizedStringResource) -> AgentNameLine? {
            AgentNameLine.writeIfAny(agentName: input.agentName) { names in
                let line: LocalizedStringResource? = switch flow.madeBy?.kind {
                case "operator": you
                case "agent": flow.madeBy?.agentID.flatMap(names.name).map(fonso)
                default: nil
                }
                return line.map { String(localized: $0) }
            }
        }
        if FlowPresentation.isReminder(flow) {
            return byMaker(you: .Configuration.makeupReminderByYou, fonso: { .Configuration.makeupReminderBy(name: $0) })
                ?? AgentNameLine(String(localized: .Configuration.makeupReminder))
        }
        if flow.persona == nil && flow.template == nil {
            return byMaker(you: .Configuration.makeupCustomFlowByYou, fonso: { .Configuration.makeupCustomFlowBy(name: $0) })
        }
        let own = flow.persona?.id == input.snapshot?.persona.id ? input.personaTitle : nil
        if let persona = flow.persona, FlowPresentation.displayText(persona.title) == nil, own == nil { return nil }
        return AgentNameLine.writeIfAny(agentName: { input.agentName($0) ?? String(localized: .Configuration.makeupAFonso) }) { names in
            FlowPresentation.cameFrom(flow, template: template, personaName: { _ in own ?? "" },
                                      agentName: names.name, dates: input.dates)
        }
    }
}
