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
                return AskAsker(title: String(localized: .Asks.whoUnnamedWorkerAsks), creature: nil, tint: .neutral)
            }
            return AskAsker(
                title: String(localized: .Asks.whoWorkerAsks(name: lead.name)), creature: lead.creature, tint: lead.tint)
        }
        guard let agent = directory.entry(session: ask.askerSessionID) else {
            return AskAsker(title: String(localized: .Asks.whoAFonsoAsks), creature: nil, tint: .neutral)
        }
        return AskAsker(title: String(localized: .Asks.whoAsks(name: agent.name)), creature: agent.creature, tint: agent.tint)
    }
}

enum AskClarificationRecipient: Equatable {
    case fonso(String)
    case workerOf(String)
    case unnamedWorker
    case unnamedFonso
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
    static func clarificationRecipient(_ ask: AskRequest, in directory: AgentCreatureDirectory) -> AskClarificationRecipient {
        if let head = ask.headAgentId, !head.isEmpty {
            guard let lead = directory.entry(agentID: head) else { return .unnamedWorker }
            return .workerOf(lead.name)
        }
        let name = directory.entry(session: ask.askerSessionID)?.name
            ?? ask.askerAgentID.flatMap { directory.entry(agentID: $0)?.name }
        return name.map(AskClarificationRecipient.fonso) ?? .unnamedFonso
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
            title: title(for: record, in: directory, computerNames: computerNames) ?? String(localized: .Asks.approvalNeeded),
            creature: agent?.creature, tint: agent?.tint ?? .neutral)
    }

    /// The title naming who an approval card is for, such as "ALE asks",
    /// "One of ALE's workers asks" or, for a card no agent owns, "Basal asks".
    /// Nil when the card names neither an agent nor the module that raised it.
    /// `resolve` supplies the generic fallback for both the page header and bell row.
    @MainActor
    static func title(
        for record: ElicitationRecord, in directory: AgentCreatureDirectory, computerNames: [String] = []
    ) -> String? {
        if let session = record.askingSession { return record.isSandboxEscape ? session : String(localized: .Asks.whoAsks(name: session)) }
        let name = record.subject.shownName(in: directory)
        if record.isSandboxEscape { return SandboxEscapeCard.agentLine(record.subject, name: name) }
        guard record.subject.headAgentID?.isEmpty == false else {
            return moduleTitle(for: record, computerNames: computerNames)
        }
        // The computer has no name for this Fonso, and the label is its own service's.
        if record.subject.label == record.requesterName, record.subject.headAgentID.flatMap({ directory.entry(agentID: $0) }) == nil {
            return String(localized: .Asks.whoAsks(name: record.subject.label))
        }
        guard record.subject.viaWorker else { return String(localized: .Asks.whoAsks(name: name)) }
        // Behind a name with its id, an 's would hang on the bracket.
        return name.hasSuffix("›") ? String(localized: .Asks.whoWorkerOfAsks(name: name)) : String(localized: .Asks.whoWorkerAsks(name: name))
    }

    /// With multiple paired computers, name the affected computer when the
    /// approval is limited to that computer.
    static func moduleTitle(for record: ElicitationRecord, computerNames: [String]) -> String? {
        guard record.subject.headAgentID?.isEmpty ?? true, let module = record.requesterName else { return nil }
        if !record.changesEveryComputer, computerNames.count > 1, computerNames.indices.contains(record.computer) {
            let name = computerNames[record.computer]
            if !name.isEmpty { return String(localized: .Asks.whoModuleOnComputerAsks(module: module, computer: name)) }
        }
        return String(localized: .Asks.whoAsks(name: module))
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
