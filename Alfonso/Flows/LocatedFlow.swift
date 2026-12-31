import Foundation

/// An automation and the computer whose list it stands in.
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
}
