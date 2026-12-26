import UIKit

/// Who would spend the money. This names the request without changing what
/// the person is being asked to approve or how the answer is sent.
struct SpendingCardScope: Equatable, Sendable {
    let limit: String
    let agentID: String?
    let projectID: String?
    let credentialID: String?

    init?(wire: Any?) {
        guard let fields = wire as? [String: Any] else { return nil }
        func text(_ key: String) -> String? {
            guard let value = fields[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        guard let limit = text("limit") else { return nil }
        self.limit = limit
        agentID = text("agent_id")
        projectID = text("project_id")
        credentialID = text("credential_id")
    }

    struct Line {
        enum Mark { case creature(UIImage?), folder, provider(String) }
        let title: String
        let mark: Mark
    }

    @MainActor
    func lines(names: BudgetNames?, directory: AgentCreatureDirectory) -> [Line] {
        var lines: [Line] = []
        if let agentID {
            if let agent = names?.agents[agentID] {
                lines.append(Line(title: "For \(agent.name)", mark: .creature(agent.creature)))
            } else if let agent = directory.entry(agentID: agentID), let name = BudgetNames.displayName(agent.name, id: agentID) {
                lines.append(Line(title: "For \(name)", mark: .creature(agent.creature)))
            }
        }
        if limit == "project", let projectID {
            let name = names?.projects[projectID]?.name ?? directory.projectsByAgentID.values.first {
                $0.id == projectID
            }.flatMap { BudgetNames.displayName($0.name, id: projectID) }
            if let name { lines.append(Line(title: name, mark: .folder)) }
        }
        if limit == "sign_in", let credentialID,
           let signIn = names?.signIns[credentialID] ?? BudgetNames.provider(of: credentialID) {
            lines.append(Line(title: signIn.cardTitle, mark: .provider(signIn.provider)))
        }
        return lines
    }

    @MainActor
    static func view(_ lines: [Line]) -> UIView? {
        guard !lines.isEmpty else { return nil }
        let views = lines.map { line in
            let mark: UIView
            switch line.mark {
            case .creature(let image):
                mark = MenuFurnitureLayout.face(image, size: 26).make()
            case .folder:
                let folder = MenuBox.icon("folder", size: 16, color: ApprovalUI.Palette.inkSoft).make()
                let slot = UIView()
                folder.frame = CGRect(x: 5, y: 5, width: 16, height: 16)
                slot.addSubview(folder)
                mark = slot
            case .provider(let id):
                let logo = ProviderLogoView(side: 16)
                logo.tintColor = ApprovalUI.Palette.inkSoft
                logo.show(provider: id)
                let slot = UIView()
                logo.frame = CGRect(x: 5, y: 5, width: 16, height: 16)
                slot.addSubview(logo)
                mark = slot
            }
            mark.accessibilityElementsHidden = true
            let label = ApprovalUI.text(line.title, AskPageFonts.meta, ApprovalUI.Palette.inkSoft)
            return AskPageLine(leading: AskPageFixedView(mark, width: 26, height: 26), body: label)
        }
        return ApprovalUI.padded(ApprovalUI.column(views, gap: 6), horizontally: 2)
    }
}
