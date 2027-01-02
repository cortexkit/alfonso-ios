import UIKit

/// A hiring form can supply the last row of either list without owning the card.
@MainActor
struct DetailsTeamAction {
    let title: String
    let perform: () -> Void
}

@MainActor
struct DetailsTabRows {
    let width: CGFloat
    let category: UIContentSizeCategory
    let scale: CGFloat
    private let inset: CGFloat = 16
    private let creature: CGFloat = 36
    private let columnGap: CGFloat = 10
    private var inside: CGFloat { max(1, width - 2 * inset) }

    func team(_ content: DetailsTeam, computerName: String? = nil, face: @escaping (String) -> UIImage?,
              open: (String) -> (() -> Void)?, projectAction: DetailsTeamAction?,
              reportsAction: DetailsTeamAction?, marks: [String: QuietMark] = [:]) -> [(String, MenuBox)] {
        func member(_ person: DetailsTeam.Member) -> MenuBox {
            let mark = person.id.flatMap { marks[$0] }
            let image = person.id.map { id in
                MenuBox(size: CGSize(width: creature, height: creature)) {
                    QuietMarkView.wrap(CreatureImageView(side: creature, shape: .natural, image: face(id)),
                                       mark: mark, side: creature)
                }
            }
            return row(person.name, detail: person.detail, leading: image, spokenMark: mark?.name,
                       perform: person.id.flatMap(open))
        }
        var rows: [(String, MenuBox)] = []
        if let purpose = content.purpose {
            rows.append(("purpose", card([captioned(String(localized: .SessionDiagnostics.setupPurpose), words(purpose, within: inside))]).inset(bottom: 12)))
        }
        if let supervisor = content.supervisor {
            let box = card([captioned(String(localized: .SessionDiagnostics.teamReportsTo), member(supervisor))])
            let note = caption(DetailsTeam.changeSupervisorNote(computerName: computerName), within: width)
            rows.append(("supervisor", .column([box, note], gap: 6, width: width)))
        }
        if content.isWorkspaceHead {
            var reports = content.reports.map(member)
            if let reportsAction { reports.append(lastRow(reportsAction)) }
            if !reports.isEmpty {
                rows.append(("reports", section(String(localized: .SessionDiagnostics.setupReports), card(reports, ruleStart: inset + creature + columnGap),
                                                top: rows.isEmpty ? 0 : 28)))
            }
            if let workspace = content.workspaceName {
                let memory = row(String(localized: .SessionDiagnostics.setupWorkspaceMemoryLabel), detail: String(localized: .SessionDiagnostics.setupWorkspaceMemoryText(workspace: workspace)))
                rows.append(("memory", card([captioned(String(localized: .SessionDiagnostics.setupMemory), memory)]).inset(top: rows.isEmpty ? 0 : 12)))
            }
        }
        var project = content.project.map(member)
        if let projectAction { project.append(lastRow(projectAction)) }
        if !project.isEmpty {
            rows.append(("project-team", section(String(localized: .SessionDiagnostics.setupInProject),
                                                card(project, ruleStart: inset + creature + columnGap),
                                                top: rows.isEmpty ? 0 : 28)))
        }
        return rows
    }

    /// The Runs on card. `nextPlan` is the New plan row's value, which adds
    /// that row last when the serving computer reports a waiting plan.
    func setup(_ content: HarnessMoveDetailsContent, computer: ComputerMoveRows? = nil, nextPlan: String? = nil, open: @escaping () -> Void,
               openPlan: @escaping () -> Void = {}) -> MenuBox? {
        var rows: [MenuBox] = []
        if let computer {
            rows.append(value(ComputerMoveWords.computer, computer.name))
            if computer.canMove { rows.append(row(ComputerMoveWords.open, color: PaperPalette.info, perform: computer.open)) }
        }
        if let harness = content.harness { rows.append(value(String(localized: .SessionDiagnostics.runsOnHarness), harness)) }
        if let model = content.model { rows.append(value(String(localized: .SessionDiagnostics.runsOnModel), model)) }
        if content.canStart { rows.append(row(HarnessMoveWords.open, color: PaperPalette.info, perform: open)) }
        if let nextPlan { rows.append(nextPlanRow(nextPlan, perform: openPlan)) }
        guard !rows.isEmpty else { return nil }
        return section(String(localized: .SessionDiagnostics.hireRunsOn), card(rows, ruleStart: inset), top: 0)
    }

    /// The New plan row in the other rows' type: a small clock, the title,
    /// a status at the right and a chevron. When the value can't
    /// share the title's line, it moves under the title.
    private func nextPlanRow(_ status: String, perform: @escaping () -> Void) -> MenuBox {
        let clock = MenuBox.icon("clock", size: 14, weight: .regular, color: PaperPalette.inkSoft)
            .inset(width: 20, centered: true)
        let chevron = MenuBox.icon("chevron.right", size: 10, weight: .semibold)
        let titleX = clock.size.width + columnGap
        let textWidth = max(1, inside - titleX - chevron.size.width - columnGap)
        let title = words(NextPlanWords.rowTitle, within: textWidth, weight: .semibold)
        let value = words(status, within: textWidth, color: PaperPalette.inkSoft)
        var parts: [(MenuBox, CGPoint)]
        let height: CGFloat
        if title.size.width + columnGap + value.size.width <= textWidth {
            height = max(clock.size.height, title.size.height, value.size.height, chevron.size.height)
            parts = [
                (title, CGPoint(x: titleX, y: (height - title.size.height) / 2)),
                (value, CGPoint(x: titleX + textWidth - value.size.width, y: (height - value.size.height) / 2)),
            ]
        } else {
            let lines = MenuBox.column([title, value], gap: 3, width: textWidth)
            height = max(clock.size.height, lines.size.height, chevron.size.height)
            parts = [(lines, CGPoint(x: titleX, y: (height - lines.size.height) / 2))]
        }
        parts.append((clock, CGPoint(x: 0, y: (height - clock.size.height) / 2)))
        parts.append((chevron, CGPoint(x: inside - chevron.size.width, y: (height - chevron.size.height) / 2)))
        return MenuBox.positioned(parts, width: inside, height: height)
            .action(NextPlanWords.rowTitle, value: status, perform: perform)
    }

    func project(_ name: String?, open: @escaping () -> Void) -> MenuBox {
        card([row(String(localized: .SessionDiagnostics.setupProject), detail: name, leading: .icon("folder", size: 16), perform: open)])
    }

    func quietCard(_ quiet: AgentQuiet, name: String, refusals: [AgentQuiet.Kind: String],
                   open: @escaping (AgentQuiet.Kind) -> Void) -> MenuBox {
        card(AgentQuiet.Kind.allCases.map { kind in
            row(kind.title, detail: AgentQuietWords.detail(kind, state: quiet[kind], name: name),
                refusal: refusals[kind], perform: { open(kind) })
        }, ruleStart: inset)
    }

    func configuration(_ persona: ConfigurationPersona?, summary: String?, links: [MenuBox] = [], open: @escaping () -> Void) -> MenuBox {
        configurationCard(persona, rows: [row(String(localized: .SessionDiagnostics.hireMadeOf), detail: summary, perform: open)] + links)
    }

    func configurationFailure(_ persona: ConfigurationPersona?, message: String, links: [MenuBox] = [], retry: @escaping () -> Void) -> MenuBox {
        let rows = [row(String(localized: .SessionDiagnostics.hireMadeOf), refusal: message), row(String(localized: .SessionDiagnostics.tryAgain), color: PaperPalette.info, chevron: false, perform: retry)]
        return configurationCard(persona, rows: rows + links)
    }

    func configurationLinks(_ persona: ConfigurationPersona?, links: [MenuBox]) -> MenuBox? {
        links.isEmpty ? nil : configurationCard(persona, rows: links)
    }

    func setupLink(_ label: String, value: String?, count: String? = nil, warning: String? = nil,
                   reservesWarning: Bool = false, open: @escaping () -> Void) -> MenuBox {
        guard reservesWarning else { return row(label, detail: value, perform: open) }
        let labelWidth = max(1, inside * 0.67)
        let title = words(label, within: labelWidth, weight: .semibold)
        let font = PaperText.font(.footnote, category: category)
        let line = MenuBox(size: CGSize(width: inside, height: ceil(font.lineHeight * 2))) {
            let note = PaperText.label(warning ?? "")
            note.font = font
            note.textColor = PaperPalette.warning
            note.numberOfLines = 2
            note.isAccessibilityElement = warning != nil
            return note
        }
        let chevron = MenuBox.icon("chevron.forward", size: 12, weight: .semibold)
        let headingHeight = max(title.size.height, chevron.size.height)
        var top: [(MenuBox, CGPoint)] = [(title, .zero), (chevron, CGPoint(x: inside - chevron.size.width,
                                                                          y: (headingHeight - chevron.size.height) / 2))]
        if let count {
            let counter = words(count, within: max(1, inside - labelWidth - 24), color: PaperPalette.inkSoft)
            top.append((counter, CGPoint(x: inside - chevron.size.width - 12 - counter.size.width,
                                         y: max(0, (headingHeight - counter.size.height) / 2))))
        }
        let heading = MenuBox.positioned(top, width: inside, height: headingHeight)
        let spoken = [count, warning].compactMap { $0 }.joined(separator: ", ")
        return MenuBox.column([heading, line], gap: 2, width: inside).action(label, value: spoken, perform: open)
    }

    private func configurationCard(_ persona: ConfigurationPersona?, rows: [MenuBox]) -> MenuBox {
        var content: [MenuBox] = []
        if let persona {
            let lines = [words(String(localized: .SessionDiagnostics.hirePersona), within: inside, weight: .semibold), caption(persona.title, within: inside)]
                + (persona.sourceLine.map { [caption($0, within: inside)] } ?? [])
            content.append(.column(lines, gap: 3, width: inside))
        }
        return card(content + rows, ruleStart: inset).inset(top: 22)
    }

    private func section(_ title: String, _ box: MenuBox, top: CGFloat) -> MenuBox {
        let text = ChatSideText(text: title.inCapitals, font: PaperText.font(12, weight: .bold, design: .rounded),
                                color: AgentPagePalette.UIColors.inkSoft, tracking: 1.1)
        let size = text.size(width - 4, scale: scale)
        let heading = MenuBox(size: CGSize(width: width, height: size.height)) {
            let view = UIView()
            text.add(to: view, x: 2, y: 0, width: width - 4, measuredSize: size)
            view.subviews.first?.accessibilityTraits.insert(.header)
            return view
        }
        return MenuBox.column([heading, box], gap: 8, width: width).inset(top: top)
    }

    private func card(_ rows: [MenuBox], ruleStart: CGFloat? = nil) -> MenuBox {
        var pieces: [MenuBox] = []
        for (index, row) in rows.enumerated() {
            let last = index == rows.count - 1
            let top: CGFloat = index == 0 ? 14 : 12
            let bottom: CGFloat = last ? 14 : 12
            pieces.append(MenuBox(size: CGSize(width: width, height: top + row.size.height + bottom)) {
                let view = row.make()
                // The whole padded row is tappable, not just the height of its words.
                if let button = view as? UIButton {
                    button.subviews.first?.frame.origin = CGPoint(x: inset, y: top)
                    return button
                }
                let wrapper = UIView()
                view.frame = CGRect(x: inset, y: top, width: row.size.width, height: row.size.height)
                wrapper.addSubview(view)
                return wrapper
            })
            if let ruleStart, !last {
                let rule = MenuBox(size: CGSize(width: width - ruleStart, height: 1 / max(1, scale))) {
                    let line = UIView()
                    line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
                    return line
                }
                pieces.append(rule.inset(x: ruleStart, width: width))
            }
        }
        return .scrollGroup(pieces, width: width, top: 0, style: .paper)
    }

    private func lastRow(_ action: DetailsTeamAction) -> MenuBox {
        let plus = MenuBox.icon("plus", size: 16, weight: .semibold, color: PaperPalette.info)
            .inset(width: creature, centered: true)
        return row(action.title, color: PaperPalette.info, leading: plus, chevron: false, perform: action.perform)
    }

    private func row(_ title: String, detail: String? = nil, color: UIColor = PaperPalette.ink,
                     leading: MenuBox? = nil, chevron: Bool = true, spokenMark: String? = nil,
                     refusal: String? = nil, perform: (() -> Void)? = nil) -> MenuBox {
        let mark = perform == nil || !chevron ? nil : MenuBox.icon("chevron.right", size: 10, weight: .semibold)
        let left = leading.map { $0.size.width + columnGap } ?? 0
        let right = mark.map { $0.size.width + columnGap } ?? 0
        let textWidth = max(1, inside - left - right)
        let label = words(title, within: textWidth, weight: .semibold, color: color)
        var text = [label] + (detail.map { [caption($0, within: textWidth)] } ?? [])
        if let refusal {
            text.append(.text(refusal, PaperText.font(.caption1, category: category), PaperPalette.brick, width: textWidth))
        }
        let lines = MenuBox.column(text, gap: 3)
        let height = max(lines.size.height, leading?.size.height ?? 0, mark?.size.height ?? 0)
        var parts = [(lines, CGPoint(x: left, y: (height - lines.size.height) / 2))]
        if let leading { parts.append((leading, CGPoint(x: 0, y: (height - leading.size.height) / 2))) }
        if let mark { parts.append((mark, CGPoint(x: inside - mark.size.width, y: (height - mark.size.height) / 2))) }
        let box = MenuBox.positioned(parts, width: inside, height: height)
        let values = [detail, refusal, spokenMark].compactMap { $0 }
        return perform.map { box.action(title, value: values.isEmpty ? nil : values.joined(separator: ", "), perform: $0) } ?? box
    }

    private func value(_ title: String, _ value: String) -> MenuBox {
        let label = words(title, within: inside, weight: .semibold)
        let answer = words(value, within: inside, color: PaperPalette.inkSoft)
        if label.size.width + columnGap + answer.size.width > inside {
            return .column([label, answer], gap: 3, width: inside)
        }
        return .positioned([(label, .zero), (answer, CGPoint(x: inside - answer.size.width, y: 0))],
                           width: inside, height: max(label.size.height, answer.size.height))
    }

    private func captioned(_ title: String, _ box: MenuBox) -> MenuBox {
        .column([caption(title, within: inside), box], gap: 4, width: inside)
    }

    private func caption(_ title: String, within width: CGFloat) -> MenuBox {
        .text(title, PaperText.font(.caption1, category: category), PaperPalette.inkSoft, width: width)
    }

    private func words(_ title: String, within width: CGFloat, weight: UIFont.Weight = .regular,
                       color: UIColor = PaperPalette.ink) -> MenuBox {
        .text(title, PaperText.font(.subheadline, category: category, weight: weight), color, width: width)
    }
}
