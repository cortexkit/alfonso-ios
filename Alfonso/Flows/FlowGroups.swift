import Foundation

enum FlowGroupID: Hashable {
    case persona(id: String, package: String)
    case template(String)
    case standalone(computerID: String, flowID: String)

    var order: Int {
        switch self {
        case .persona: 0
        case .template: 1
        case .standalone: 2
        }
    }
}

struct LocatedFlow: Equatable, Identifiable {
    struct ID: Hashable {
        let computer: String
        let flow: String
    }

    let flow: FlowSummary
    let computerID: String
    let computerName: String
    /// Set while a review after a restore holds it back.
    var held: AutomationReview.Held?

    var id: ID { ID(computer: computerID, flow: flow.flowId) }
    var group: FlowGroupID {
        if let persona = flow.persona, FlowPresentation.isKeptByPersona(flow) {
            return .persona(id: persona.id, package: persona.package)
        }
        if let template = flow.template { return .template(template) }
        return .standalone(computerID: computerID, flowID: flow.flowId)
    }
}

struct FlowDisplayGroup: Equatable, Identifiable {
    let id: FlowGroupID
    let title: String
    let purpose: String?
    let icon: String?
    var copies: [LocatedFlow]

    var failed: Int { copies.lazy.filter { FlowPresentation.isFailed($0.flow) }.count }

    var singleComputer: String? {
        guard let first = copies.first, copies.allSatisfy({ $0.computerID == first.computerID }) else { return nil }
        return first.computerName
    }

    func badge(personaName: (String) -> String) -> String? {
        switch id {
        case let .persona(id, _):
            FlowPresentation.personaLabel(
                copies.lazy.compactMap { FlowPresentation.displayText($0.flow.persona?.title) }.first ?? personaName(id))
        case .template: String(localized: .Flows.flowTemplate)
        case .standalone: nil
        }
    }

    var count: String {
        switch id {
        case .persona:
            let agents = Set(copies.compactMap { $0.flow.owner ?? FlowPresentation.agentReached($0.flow) }).count
            return String(localized: .Flows.catUsedFonsos(count: agents))
        case .template, .standalone: return "\(copies.count)"
        }
    }
}

enum FlowListFilter: CaseIterable {
    case all, running, paused, failed

    var title: String {
        switch self {
        case .all: String(localized: .Flows.flowsFilterAll)
        case .running: String(localized: .Flows.flowsFilterRunning)
        case .paused: String(localized: .Flows.flowsFilterPaused)
        case .failed: String(localized: .Flows.flowsFilterFailed)
        }
    }

    func includes(_ flow: FlowSummary) -> Bool {
        switch self {
        case .all: true
        case .running: flow.state == FlowState.enabled && !FlowPresentation.isWaiting(flow)
            && !FlowPresentation.isFailed(flow) && flow.persona?.off != true
        case .paused: flow.state == FlowState.disabled || flow.persona?.off == true
        case .failed: FlowPresentation.isFailed(flow)
        }
    }
}

struct FlowLookup {
    let catalog: FlowCatalogIndex
    let dates: FlowDateText
    let agentName: (String) -> String?

    func template(for row: LocatedFlow) -> FlowTemplate? {
        catalog.template(row.flow.displayTemplateKey, computerID: row.computerID)
    }

    func name(_ row: LocatedFlow) -> String {
        FlowPresentation.name(row.flow, template: template(for: row), dates: dates)
    }

    func audience(_ row: LocatedFlow) -> String {
        FlowPresentation.audienceLabel(of: row.flow, agentName: agentName)
    }

    func groups(_ rows: [LocatedFlow]) -> [FlowDisplayGroup] {
        var groups: [FlowGroupID: FlowDisplayGroup] = [:]
        for row in rows where row.flow.state != FlowState.removed {
            let id = row.group
            if groups[id] != nil {
                groups[id]?.copies.append(row)
                continue
            }
            let template: FlowTemplate?
            let title: String
            switch id {
            case let .persona(_, package):
                template = catalog.template(package, computerID: row.computerID)
                title = FlowPresentation.displayText(template?.title) ?? package
            case let .template(id):
                template = self.template(for: row)
                title = FlowPresentation.displayText(template?.title) ?? id
            case .standalone:
                template = nil
                title = name(row)
            }
            let purpose = if case .template = id { template?.purpose } else { row.flow.purpose }
            groups[id] = FlowDisplayGroup(id: id, title: title, purpose: purpose,
                                         icon: template?.icon ?? row.flow.icon, copies: [row])
        }
        return groups.values.sorted {
            if $0.id.order != $1.id.order { return $0.id.order < $1.id.order }
            if $0.copies.count != $1.copies.count { return $0.copies.count > $1.copies.count }
            let comparison = $0.title.localizedStandardCompare($1.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            let left = $0.copies.first?.id
            let right = $1.copies.first?.id
            return (left?.computer ?? "", left?.flow ?? "") < (right?.computer ?? "", right?.flow ?? "")
        }
    }

    func group(for item: FlowCatalogIndex.Listed, rows: [LocatedFlow]) -> FlowDisplayGroup {
        let copies = rows.filter { row in
            row.flow.state != FlowState.removed && (row.flow.template == item.id || row.flow.persona?.package == item.id)
        }
        if let first = copies.first, case .persona = first.group,
           copies.allSatisfy({ $0.group == first.group }), let group = groups(copies).first {
            return group
        }
        return FlowDisplayGroup(id: .template(item.id), title: item.title, purpose: item.template.purpose,
                                icon: item.template.icon, copies: copies)
    }

    func matches(_ row: LocatedFlow, group: FlowDisplayGroup, search: PermissionSearch) -> Bool {
        guard !search.isEmpty else { return true }
        let fields = [name(row), audience(row), group.title, group.purpose ?? "", row.flow.purpose ?? ""]
        return search.matches((fields + FlowPresentation.parameterWords(row.flow)).joined(separator: " "))
    }
}
