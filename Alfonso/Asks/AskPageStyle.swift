import SubcChatAskSupport
import UIKit

/// The ask page’s question, body and explanatory prose styles.
enum AskPageProse {
    static let question = ProseStyle(
        font: UIFont(descriptor: UIFont.systemFont(ofSize: 23, weight: .medium)
            .fontDescriptor.withDesign(.serif)!, size: 23),
        color: AgentPagePalette.UIColors.ink)
    static let body = ProseStyle(font: .systemFont(ofSize: 15), color: AgentPagePalette.UIColors.ink)
    static let explainer = ProseStyle(font: body.font, color: AgentPagePalette.UIColors.inkSoft)
}

/// Who is asking, as the ask page names them: the agent whose session asked,
/// or, for a worker's ask, the lead agent the worker belongs to.
struct AskAsker: Equatable {
    let title: String
    let creature: UIImage?
    let tint: CreatureTint

    static func == (lhs: AskAsker, rhs: AskAsker) -> Bool {
        lhs.title == rhs.title && lhs.creature === rhs.creature && lhs.tint == rhs.tint
    }

    /// The asker, from the fleet's directory. An ask carries only the session
    /// that asked and, for a worker, the lead agent's id, never a name, so an
    /// agent the home screen doesn't list is named plainly rather than by an
    /// id.
    @MainActor
    static func resolve(_ ask: AskRequest, in directory: AgentCreatureDirectory) -> AskAsker {
        if let head = ask.headAgentId, !head.isEmpty {
            guard let lead = directory.entry(agentID: head) else {
                return AskAsker(title: "A worker asks", creature: nil, tint: .neutral)
            }
            return AskAsker(
                title: "One of \(lead.name)'s workers asks", creature: lead.creature, tint: lead.tint)
        }
        guard let agent = directory.entry(session: ask.askerSessionID) else {
            return AskAsker(title: "A Fonso asks", creature: nil, tint: .neutral)
        }
        return AskAsker(title: "\(agent.name) asks", creature: agent.creature, tint: agent.tint)
    }
}

extension AskAsker {
    /// The Fonso an ask belongs to: for a worker's ask, the Fonso that leads
    /// it. Nil when the home screen lists none.
    @MainActor
    static func fonsoName(_ ask: AskRequest, in directory: AgentCreatureDirectory) -> String? {
        if let head = ask.headAgentId, !head.isEmpty { return directory.entry(agentID: head)?.name }
        return directory.entry(session: ask.askerSessionID)?.name ?? directory.entry(agentID: ask.askerAgentID)?.name
    }

    @MainActor
    static func clarificationRecipient(_ ask: AskRequest, in directory: AgentCreatureDirectory) -> String {
        if let head = ask.headAgentId, !head.isEmpty {
            guard let lead = directory.entry(agentID: head) else { return "the worker" }
            return "\(lead.name)'s worker"
        }
        return directory.entry(session: ask.askerSessionID)?.name
            ?? ask.askerAgentID.flatMap { directory.entry(agentID: $0)?.name }
            ?? "the Fonso"
    }

    /// Who an approval card is for: the agent it is shown under, or one of
    /// that agent's workers when a worker asked. An agent the home screen
    /// doesn't list is named, too (`shownName(in:)`). A card no agent owns names its module when known, or says only
    /// that an approval is needed.
    @MainActor
    static func resolve(
        _ record: ElicitationRecord, in directory: AgentCreatureDirectory, computerNames: [String] = []
    ) -> AskAsker {
        let agent = record.subject.headAgentID.flatMap { directory.entry(agentID: $0) }
        return AskAsker(
            title: title(for: record, in: directory, computerNames: computerNames) ?? "Approval needed",
            creature: agent?.creature, tint: agent?.tint ?? .neutral)
    }

    /// The title naming who an approval card is for, such as "ALF asks",
    /// "One of ALF's workers asks" or, for a card no agent owns, "Basal asks".
    /// Nil when the card names neither an agent nor the module that raised it.
    /// `resolve` supplies the generic fallback for both the page header and bell row.
    @MainActor
    static func title(
        for record: ElicitationRecord, in directory: AgentCreatureDirectory, computerNames: [String] = []
    ) -> String? {
        if let session = record.askingSession { return record.isSandboxEscape ? session : "\(session) asks" }
        let name = record.subject.shownName(in: directory)
        if record.isSandboxEscape { return SandboxEscapeCard.agentLine(record.subject, name: name) }
        guard record.subject.headAgentID?.isEmpty == false else {
            return moduleTitle(for: record, computerNames: computerNames)
        }
        // The computer has no name for this Fonso, and the label is its own service's.
        if record.subject.label == record.requesterName, record.subject.headAgentID.flatMap({ directory.entry(agentID: $0) }) == nil {
            return "\(record.subject.label) asks"
        }
        guard record.subject.viaWorker else { return "\(name) asks" }
        // Behind a name with its id, an 's would hang on the bracket.
        return name.hasSuffix("›") ? "A worker of \(name) asks" : "One of \(name)'s workers asks"
    }

    /// With multiple paired computers, name the affected computer when the
    /// approval is limited to that computer.
    static func moduleTitle(for record: ElicitationRecord, computerNames: [String]) -> String? {
        guard record.subject.headAgentID?.isEmpty ?? true, let module = record.requesterName else { return nil }
        if !record.changesEveryComputer, computerNames.count > 1, computerNames.indices.contains(record.computer) {
            let name = computerNames[record.computer]
            if !name.isEmpty { return "\(module) on \(name) asks" }
        }
        return "\(module) asks"
    }
}

extension ElicitationRecord.Subject {
    /// The name of the Fonso a card stands under. The label beside its id is
    /// only what the computer that filed the card calls it. So this phone's own
    /// name for that id counts, and a Fonso the phone doesn't know has its id
    /// beside the label: no computer can let its card look like another Fonso's.
    @MainActor
    func shownName(in directory: AgentCreatureDirectory) -> String {
        guard let id = [headAgentID, agentID].compactMap(\.self).first(where: { !$0.isEmpty }) else { return label }
        if let known = directory.entry(agentID: id) { return known.name }
        return label.isEmpty || label == id ? id : "\(label) ‹\(id)›"
    }
}
