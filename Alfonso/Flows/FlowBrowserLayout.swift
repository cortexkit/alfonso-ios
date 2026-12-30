import UIKit

@MainActor
struct FlowBrowserLayout {
    let width: CGFloat
    let category: UIContentSizeCategory
    let titleFont: UIFont
    let bodyFont: UIFont
    let metaFont: UIFont
    let badgeFont: UIFont
    static let panel = PaperSurface.Style(radius: 18, fill: PaperPalette.card, border: .hairline, shadow: nil)
    private static let badgeFill = UIColor(light: UIColor(red: 0.923, green: 0.909, blue: 0.877, alpha: 1),
                                           dark: UIColor(red: 0.225, green: 0.215, blue: 0.200, alpha: 1))

    init(width: CGFloat, category: UIContentSizeCategory) {
        self.width = width
        self.category = category
        titleFont = Self.font(17, .headline, weight: .semibold, rounded: true, category: category)
        bodyFont = Self.font(15, .body, category: category)
        metaFont = Self.font(12, .footnote, rounded: true, category: category)
        badgeFont = Self.font(12, .footnote, weight: .semibold, rounded: true, category: category)
    }

    func font(_ size: CGFloat, _ style: UIFont.TextStyle, weight: UIFont.Weight = .regular,
              rounded: Bool = false) -> UIFont {
        Self.font(size, style, weight: weight, rounded: rounded, category: category)
    }

    private static func font(_ size: CGFloat, _ style: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                             rounded: Bool = false, category: UIContentSizeCategory) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(
            for: PaperText.font(size, weight: weight, design: rounded ? .rounded : .default),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    func note(_ text: String, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        .text(text, metaFont, color, width: width)
    }

    func heading(_ title: String, search: PermissionSearch = PermissionSearch("")) -> MenuBox {
        text(title, font(14, .headline, weight: .semibold, rounded: true), PaperPalette.ink,
             width: width, search: search).combined(title, traits: .header)
    }

    private var metaCreature: CGFloat { InlineCreature.scaled(InlineCreature.side, .footnote, category) }

    /// One line of small text, with a creature before each Fonso's name in it.
    func meta(_ line: AgentNameLine, width: CGFloat, creature: (String) -> UIImage?) -> MenuBox {
        .text(line, metaFont, PaperPalette.inkSoft, width: width, side: metaCreature, creature: creature)
    }

    func badge(_ title: String, width: CGFloat, failed: Bool = false) -> MenuBox {
        badge(AgentNameLine(title), width: width, failed: failed) { _ in nil }
    }

    private func badge(_ line: AgentNameLine, width: CGFloat, failed: Bool = false, creature: (String) -> UIImage?) -> MenuBox {
        let ink = failed ? PaperPalette.brick : PaperPalette.inkSoft
        let fill = failed ? ink.withAlphaComponent(0.10) : Self.badgeFill
        let label = MenuBox.text(line, badgeFont, ink, width: max(1, width - 16), side: metaCreature, creature: creature)
        return label.inset(x: 8, top: 3, bottom: 3)
            .card(.init(radius: 10, fill: fill, border: .init(width: 0, color: .clear), shadow: nil))
    }

    func group(_ group: FlowDisplayGroup, personaName: (String) -> String,
               showComputer: Bool, open: @escaping () -> Void) -> MenuBox {
        let inner = width - 28
        let title = titleLine(group.title, icon: group.icon, arrow: true, end: nil, width: inner)
        let badgeText = group.badge(personaName: personaName) ?? ""
        let count = MenuBox.text(group.count, metaFont, PaperPalette.inkSoft, width: inner)
        var badges = [badge(badgeText, width: inner), count]
        let failed = group.failed == 0 ? nil : String(localized: .Flows.flowGroupFailed(count: group.failed))
        if let failed { badges.append(badge(failed, width: inner, failed: true)) }
        let location = showComputer ? group.singleComputer : nil
        let rows = [title, group.purpose.map { .text($0, bodyFont, PaperPalette.inkSoft, width: inner) },
                    packed(badges, width: inner), location.map { .text($0, metaFont, PaperPalette.inkSoft, width: inner) }].compactMap { $0 }
        let spoken = [group.title, group.purpose, badgeText, group.count, failed, location].compactMap { $0 }
        return card(rows, spoken: spoken, open: open)
    }

    func template(_ item: FlowCatalogIndex.Listed, makers: String, showComputer: Bool, search: PermissionSearch,
                  open: @escaping () -> Void) -> MenuBox {
        let inner = width - 28
        let count = item.copies == 0 ? String(localized: .Flows.flowTemplateNoneMade) : String(localized: .Flows.flowTemplateMade(count: item.copies))
        let trailing = MenuBox.text(count, badgeFont, PaperPalette.inkSoft, width: inner)
        let title = titleLine(item.title, icon: item.template.icon, arrow: false, end: trailing, width: inner, search: search)
        let purpose = item.template.purpose
        let location = showComputer ? item.singleComputer : nil
        let rows = [title, purpose.map { text($0, bodyFont, PaperPalette.ink, width: inner, search: search) },
                    text(makers, metaFont, PaperPalette.inkSoft, width: inner, search: search),
                    location.map { .text($0, metaFont, PaperPalette.inkSoft, width: inner) }].compactMap { $0 }
        return card(rows, spoken: [item.title, purpose, makers, count, location].compactMap { $0 }, open: open)
    }

    enum CopyStyle { case group, search, preview, standalone, removed }

    func copy(_ row: LocatedFlow, lookup: FlowLookup, personaName: (String) -> String, style: CopyStyle,
              now: Date, showComputer: Bool, groupPurpose: String? = nil, search: PermissionSearch = PermissionSearch(""),
              avatar: @escaping (String?) -> UIImage?, open: @escaping () -> Void) -> MenuBox {
        let inner = width - 28
        let flow = row.flow
        let name = lookup.name(row)
        let audience = lookup.audience(row)
        let agent = FlowPresentation.agentReached(flow)
        let hasAvatar = style != .standalone
        let textWidth = max(1, inner - (hasAvatar ? 40 : 0))
        let title: MenuBox = style == .standalone
            ? titleLine(name, icon: flow.icon, arrow: false, end: nil, width: textWidth, search: search)
            : text(name, titleFont, PaperPalette.ink, width: textWidth, search: search)
        var lines = [title]
        var spoken = [name]
        // One picture per card is enough for the same Fonso: the leading one, or the one in a standalone
        // card's "Reaches …" line.
        let otherCreature: (String) -> UIImage? = { $0 == agent ? nil : avatar($0) }
        let cameFrom = AgentNameLine.writeIfAny(agentName: lookup.agentName) { names in
            FlowPresentation.cameFrom(flow, template: lookup.template(for: row), personaName: personaName,
                                      agentName: names.name, dates: lookup.dates)
        }
        let provenance: AgentNameLine? = switch style {
        case .removed:
            flow.persona.map {
                AgentNameLine(FlowPresentation.personaLabel(FlowPresentation.personaTitle($0, fallback: personaName)))
            } ?? cameFrom
        case .standalone: cameFrom
        default: nil
        }
        if let provenance {
            lines.append(badge(provenance, width: textWidth, creature: otherCreature)); spoken.append(provenance.text)
        }
        if let purpose = FlowPresentation.purposeBelowTitle(flow), style == .search || style == .removed || purpose != groupPurpose {
            lines.append(text(purpose, bodyFont, PaperPalette.inkSoft, width: textWidth, search: search))
            spoken.append(purpose)
        }
        if !search.isEmpty {
            let visible = spoken + [audience]
            var seen: Set<String> = []
            for word in FlowPresentation.parameterWords(flow) where seen.insert(word).inserted
                && !search.ranges(in: word).isEmpty
                && !visible.contains(where: { $0.localizedCaseInsensitiveContains(word) }) {
                lines.append(text(word, bodyFont, PaperPalette.inkSoft, width: textWidth, search: search))
                spoken.append(word)
            }
        }
        let update = FlowPresentation.updateNotice(flow)
        var runLine: String?
        if let run = flow.lastRun, style == .removed || (style != .preview && flow.persona?.off != true && run.outcome != "failed") {
            runLine = FlowPresentation.cardRun(run, now: now)
        }
        let words = CauseText(now: now)
        let reason = row.held == nil && FlowPresentation.isOff(flow) ? flow.trouble(on: row.computerName)?.short : nil
        let stateLine = AgentNameLine.write(agentName: lookup.agentName) { names in
            let audience = FlowPresentation.audience(of: flow, agentName: names.name)
            let state = row.held?.label ?? FlowPresentation.cardStatus(flow, audience: audience.title, agentName: names.name)
            var status = [FlowPresentation.statusWithVersion(state, for: flow)]
            if style != .preview && style != .removed && flow.persona?.off != true {
                status.append(audience.reaches)
            }
            if update == nil, let runLine { status.append(runLine) }
            // It ends with a full stop, so nothing follows it.
            if let reason { status.append(words.string(reason)) }
            else if let reason = row.held?.reason ?? flow.endedBecause(on: row.computerName, words: words) { status.append(reason) }
            return status.joined(separator: " · ")
        }
        let tone: FlowPresentation.Tone = if flow.state == FlowState.removed { .removed }
            else if flow.persona?.off == true || row.held != nil { .paused }
            else if FlowPresentation.isFailed(flow) { .problem }
            else if FlowPresentation.isWaiting(flow) { .attention }
            else { FlowPresentation.tone(flow) }
        let tint = tone == .problem ? tone.color : PaperPalette.inkSoft
        let dot = MenuBox.dot(6, color: tone.color).inset(top: max(4, (metaFont.lineHeight - 6) / 2))
        lines.append(.line([dot, text(stateLine, metaFont, tint, width: textWidth - 13, search: search,
                                       creature: hasAvatar ? otherCreature : { avatar($0) })], gap: 7, centered: false))
        spoken.append(stateLine.text)
        if let update {
            lines.append(updateLine(update, width: textWidth - 13).inset(x: 13, width: textWidth))
            spoken.append(update.text)
            if let runLine {
                lines.append(.text(runLine, metaFont, PaperPalette.inkSoft, width: textWidth - 13).inset(x: 13, width: textWidth))
                spoken.append(runLine)
            }
        }
        if let hold = flow.installHold {
            let line = FlowPresentation.holdLine(hold, computerName: row.computerName)
            lines.append(.text(line, metaFont, PaperPalette.inkSoft, width: textWidth)); spoken.append(line)
        }
        if showComputer {
            lines.append(.text(row.computerName, metaFont, PaperPalette.inkSoft, width: textWidth))
            spoken.append(row.computerName)
        }
        if hasAvatar {
            let avatar = MenuBox(size: CGSize(width: 30, height: 30)) {
                if let image = avatar(agent) {
                    let view = UIImageView(image: image)
                    view.contentMode = .scaleAspectFit
                    view.isAccessibilityElement = false
                    return view
                }
                return FlowIcons.box(flow.icon).inset(x: 4, top: 4).make()
            }
            lines = [.line([avatar, .column(lines, gap: 4, width: textWidth)], gap: 10, centered: false)]
        }
        return card(lines, spoken: spoken, open: flow.opensDetails ? open : nil)
            .speaking(spoken.joined(separator: ", "), reason: reason, text: words)
    }

    /// Labelled values. A value that is only a Fonso's name has the creature to its left; a name inside a longer
    /// value has it inside the line.
    func facts(_ facts: [(String, [AgentNameLine])], currentVersion: Int? = nil,
               update: FlowPresentation.UpdateNotice? = nil, creature: (String) -> UIImage? = { _ in nil }) -> MenuBox {
        let inner = width - 28
        let labelWidth = min(105, inner * 0.30)
        func value(_ line: AgentNameLine, width: CGFloat) -> MenuBox {
            if let name = line.names.first, name.location == 0, let image = creature(name.agentID) {
                let side = InlineCreature.scaled(20, .body, category)
                return .creature(image, side: side, gap: side * 0.3, font: bodyFont, width: width) {
                    .text(line.text, bodyFont, PaperPalette.ink, width: $0)
                }
            }
            return .text(line, bodyFont, PaperPalette.ink, width: width,
                         side: InlineCreature.scaled(InlineCreature.side, .body, category), creature: creature)
        }
        func fact(_ title: String, _ values: [AgentNameLine], update: FlowPresentation.UpdateNotice? = nil) -> MenuBox {
            let stacked = category.isAccessibilityCategory
            let label = MenuBox.text(title, metaFont, PaperPalette.inkSoft, width: stacked ? inner : labelWidth)
            let valueWidth = stacked ? inner : inner - labelWidth - 12
            var boxes = values.map { value($0, width: valueWidth) }
            if let update { boxes.append(updateLine(update, width: valueWidth)) }
            let details = MenuBox.column(boxes, gap: 5)
            let row = stacked ? MenuBox.column([label, details], gap: 3)
                : .line([label.inset(width: labelWidth), details], gap: 12, centered: false)
            let spoken = [title] + values.map(\.text) + (update.map { [$0.text] } ?? [])
            return row.combined(spoken.joined(separator: ", "))
        }
        var rows = facts.map { fact($0.0, $0.1) }
        if let currentVersion {
            rows.append(fact(String(localized: .Flows.flowVersionNow), [AgentNameLine("\(currentVersion)")], update: update))
        } else if let update {
            rows.append(fact(String(localized: .Flows.flowUpdateLabel), [], update: update))
        }
        return MenuBox.column(rows, gap: 9).inset(x: 14, top: 14, bottom: 14, width: width).card(Self.panel)
    }

    private func updateLine(_ update: FlowPresentation.UpdateNotice, width: CGFloat) -> MenuBox {
        .text(update.text, metaFont, update.tone == .warning ? PaperPalette.warning : PaperPalette.brick, width: width)
    }

    private func titleLine(_ title: String, icon: String?, arrow: Bool, end: MenuBox?, width: CGFloat,
                           search: PermissionSearch = PermissionSearch("")) -> MenuBox {
        let icon = FlowIcons.box(icon)
        let end = arrow ? MenuBox.icon("chevron.right", size: 12, weight: .semibold) : end
        let onLine = end.map { arrow || (!category.isAccessibilityCategory && $0.size.width < width / 3) } ?? false
        let trailing = onLine ? (end?.size.width ?? 0) + 10 : 0
        let title = text(title, titleFont, PaperPalette.ink, width: width - icon.size.width - 8 - trailing, search: search)
        let titleHeight = max(title.size.height, icon.size.height)
        var pieces = [(icon, CGPoint(x: 0, y: max(0, (titleFont.lineHeight - icon.size.height) / 2))),
                      (title, CGPoint(x: icon.size.width + 8, y: max(0, (icon.size.height - titleFont.lineHeight) / 2)))]
        if let end, onLine {
            pieces.append((end, CGPoint(x: width - end.size.width, y: max(0, (titleFont.lineHeight - end.size.height) / 2))))
        }
        let line = MenuBox.positioned(pieces, width: width, height: titleHeight)
        return end.map { onLine ? line : MenuBox.column([line, $0], gap: 4) } ?? line
    }

    private func packed(_ boxes: [MenuBox], width: CGFloat) -> MenuBox {
        var lines: [MenuBox] = []
        var row: [MenuBox] = []
        var used: CGFloat = 0
        for box in boxes {
            if !row.isEmpty && used + 8 + box.size.width > width {
                lines.append(.line(row, gap: 8))
                row = []; used = 0
            }
            used += (row.isEmpty ? 0 : 8) + box.size.width
            row.append(box)
        }
        if !row.isEmpty { lines.append(.line(row, gap: 8)) }
        return .column(lines, gap: 4, width: width)
    }

    private func card(_ boxes: [MenuBox], spoken: [String], open: (() -> Void)?) -> MenuBox {
        let panel = MenuBox.column(boxes, gap: 5).inset(x: 14, top: 12, bottom: 13, width: width).card(Self.panel)
        let label = spoken.joined(separator: ", ")
        return open.map { panel.action(label, perform: $0) } ?? panel.combined(label)
    }

    private func text(_ line: AgentNameLine, _ font: UIFont, _ color: UIColor, width: CGFloat, search: PermissionSearch,
                      creature: (String) -> UIImage?) -> MenuBox {
        guard !search.ranges(in: line.text).isEmpty else {
            return .text(line, font, color, width: max(1, width), side: metaCreature, creature: creature)
        }
        let found = highlighted(line.text, font, ranges: search.ranges(in: line.text))
        found.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: found.length))
        guard let placed = InlineCreature.place(line.names, in: found, side: metaCreature, creature: creature) else {
            return text(line.text, font, color, width: width, search: search)
        }
        return .text(placed, spoken: line.text, width: max(1, width))
    }

    private func text(_ text: String, _ font: UIFont, _ color: UIColor, width: CGFloat,
                      search: PermissionSearch) -> MenuBox {
        let ranges = search.ranges(in: text)
        let width = max(1, width)
        guard !ranges.isEmpty else { return .text(text, font, color, width: width) }
        let value = highlighted(text, font, ranges: ranges)
        let size = value.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        return MenuBox(size: CGSize(width: width, height: ceil(size.height))) {
            let label = PaperText.label(text, color: color)
            label.font = font
            label.attributedText = value
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            return label
        }
    }

    private func highlighted(_ text: String, _ font: UIFont, ranges: [NSRange]) -> NSMutableAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let value = NSMutableAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph])
        let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold))
        let emphasis = bold.map { UIFont(descriptor: $0, size: font.pointSize) }
            ?? .systemFont(ofSize: font.pointSize, weight: .bold)
        for range in ranges { value.addAttribute(.font, value: emphasis, range: range) }
        return value
    }
}
