import UIKit

@MainActor
struct HireDecisionLayout {
    let traits: UITraitCollection

    func text(_ words: String, style: UIFont.TextStyle = .subheadline,
              weight: UIFont.Weight = .regular, soft: Bool = false) -> UILabel {
        ApprovalUI.text(words, ApprovalUI.scaledFont(style, traits, weight: weight),
            soft ? ApprovalUI.Palette.inkSoft : ApprovalUI.Palette.ink)
    }

    func note(_ words: String) -> UILabel { text(words, style: .caption1, soft: true) }
    func value(_ words: String) -> UILabel { text(words, weight: .semibold) }

    func fact(_ label: String, _ content: UIView) -> UIView {
        content.accessibilityIdentifier = "Value: \(label)"
        let pair = ApprovalUI.column([note(label), content], gap: 4)
        pair.accessibilityIdentifier = "Fact: \(label)"
        return pair
    }

    func facts(_ rows: [UIView]) -> UIView { ApprovalUI.block(nil, rows, gap: 14) }

    func callout(_ title: String) -> UIView {
        let headline = ApprovalUI.title(title, traits: traits)
        headline.accessibilityTraits.insert(.header)
        return ApprovalUI.header([headline])
    }

    func capsule(_ title: String, kind: ApprovalUI.CapsuleKind = .secondary, enabled: Bool = true,
                 action: @escaping () -> Void) -> AskPageButton {
        ApprovalUI.capsule(title, traits: traits, kind: kind, enabled: enabled, action: action)
    }

    func pair(_ first: UIView, _ second: UIView) -> UIView {
        if traits.preferredContentSizeCategory.isAccessibilityCategory { return ApprovalUI.column([first, second], gap: 8) }
        return HireDecisionButtonPair(first, second)
    }

    func hireFacts(_ proposal: HireDecision, place: HireProposalPlace, head: String?, computer: String?,
                   files: [OpenAskAttachment], open: @escaping (OpenAskAttachment, UIView) -> Void) -> UIView {
        var placement = [fact(String(localized: .Asks.hireName), value(proposal.name))]
        let placeName = proposal.placement?.role == "workspace_head"
            ? place.workspace.map { String(localized: .Asks.hireWorkspace(name: $0)) } : place.project
        if let location = location(placeName, supervisor: place.supervisor) { placement.append(location) }
        if let computer { placement.append(fact(String(localized: .Asks.hireComputer), value(computer))) }
        if let folder = proposal.startFolder { placement.append(fact(String(localized: .Asks.hireStartsIn), value(folder))) }
        if let purpose = proposal.purpose, !purpose.isEmpty { placement.append(fact(String(localized: .Asks.hireInCharge), text(purpose))) }

        let hidden = proposal.undisplayedChangeCount
        let changes = proposal.namedChanges
        let count = changes.count + hidden
        let title = count == 0 ? String(localized: .Asks.hireDefaults)
            : String(localized: .Asks.hireChanges(count: count))
        var changeRows = [value(title)] + changes.map(note)
        if hidden > 0 {
            changeRows.append(note(String(localized: .Asks.hireHidden(count: hidden))))
        }
        let madeOf = ApprovalUI.column(changeRows, gap: 3)
        let personaRows = facts([fact(String(localized: .Asks.hirePersona), persona(proposal, workspace: place.workspace, head: head, files: files, open: open)),
                                 fact(String(localized: .Asks.hireMadeOf), madeOf)])

        var boxes = [facts(placement), personaRows]
        var runner: [UIView] = []
        if let harness = proposal.harness {
            runner.append(value(HarnessMoveWords.Harness(rawValue: harness)?.title ?? String(localized: .Asks.hireOtherRunner)))
        }
        if let model = proposal.model { runner.append(text(AgentHistoryPresentation.modelName(id: model.id).model)) }
        if !runner.isEmpty { boxes.append(facts([fact(String(localized: .Asks.hireRunsOn), ApprovalUI.column(runner, gap: 3))])) }
        return ApprovalUI.column(boxes, gap: 16)
    }

    private func persona(_ proposal: HireDecision, workspace: String?, head: String?, files: [OpenAskAttachment],
                         open: @escaping (OpenAskAttachment, UIView) -> Void) -> UIView {
        var rows: [UIView] = []
        if let composed = proposal.persona?.compose {
            let description: LocalizedStringResource = switch (head, workspace) {
            case let (head?, workspace?): .Asks.hirePersonaNew(name: head, workspace: workspace)
            case let (head?, nil): .Asks.hirePersonaNewItsWorkspace(name: head)
            case let (nil, workspace?): .Asks.hirePersonaNewAFonso(workspace: workspace)
            case (nil, nil): .Asks.hirePersonaNewAFonsoItsWorkspace
            }
            rows = [value(composed.title), note(String(localized: description))]
            rows += files.filter { $0.mime == "text/markdown" }.map { item in
                let line = AskPageLine(leading: AskPageUI.symbol("doc.text", font: .systemFont(ofSize: 14), color: ApprovalUI.Palette.inkSoft),
                    body: value(item.title), trailing: AskPageUI.symbol("chevron.right", font: .systemFont(ofSize: 10, weight: .semibold),
                        color: ApprovalUI.Palette.inkFaint), gap: 8)
                // The reader's zoom uses the file row, including when returning from the reader.
                let button = AskPageButton(item.title, content: line) { open(item, line) }
                return button
            }
        } else if let persona = proposal.persona, HiringWire.StandardPersona.matches(persona.reference ?? persona.package?.package) {
            rows = [value("Fonso"), note(persona.package?.version ?? String(localized: .Asks.hirePersonaBuiltin))]
        } else if let package = proposal.persona?.package {
            rows = [value(package.package)]
            if let version = package.version { rows.append(note(version)) }
            if proposal.picks != nil {
                rows.append(note(String(localized: .Asks.hireHasChoices)))
            }
        } else {
            rows = [value(String(localized: .Asks.hireOtherPersona))]
        }
        return ApprovalUI.column(rows, gap: 4)
    }

    private func location(_ name: String?, supervisor: String?) -> UIView? {
        var lines: [UIView] = []
        if let name, !name.isEmpty { lines.append(value(name)) }
        if let supervisor, !supervisor.isEmpty { lines.append(note(String(localized: .Asks.hireReportsTo(name: supervisor)))) }
        guard !lines.isEmpty else { return nil }
        return fact(String(localized: .Asks.hirePlace), ApprovalUI.column(lines, gap: 3))
    }

    func retireFacts(_ name: String, facts details: RetireProposalFacts?, creature: UIImage?) -> UIView {
        let nameView = value(name)
        let face = creature.map { CreatureImageView(side: 28, shape: .natural, image: $0) }
        let nameRow = face.map { AskPageLine(leading: AskPageFixedView($0, width: 28, height: 28), body: nameView, gap: 10) }
        var rows = [fact("Fonso", nameRow.map { $0 as UIView } ?? nameView)]
        if let purpose = details?.purpose, !purpose.isEmpty { rows.append(fact(String(localized: .Asks.hireInCharge), text(purpose))) }
        if let location = location(details?.place, supervisor: details?.supervisor) { rows.append(location) }
        return facts(rows)
    }

    func retireNote(_ name: String) -> String {
        String(localized: .Asks.retirePermanent(name: name))
    }
}

private final class HireDecisionButtonPair: UIView {
    let buttons: [UIView]
    let gap: CGFloat = 8

    init(_ left: UIView, _ right: UIView) {
        buttons = [left, right]
        super.init(frame: .zero)
        buttons.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let width = max(0, (size.width - gap) / 2)
        let height = buttons.map { $0.sizeThatFits(CGSize(width: width, height: size.height)).height }.max() ?? 0
        return CGSize(width: size.width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(0, (bounds.width - gap) / 2)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: bounds.height)
        }
    }
}
