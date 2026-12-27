import SignedKit
import UIKit

/// Builds the recorded facts once per presentation, independently of the clock.
@MainActor struct GrantReviewBody {
    let traits: UITraitCollection
    var pairedDisplayNames: ComputerDisplayNames? = nil
    var directory: AgentCreatureDirectory = .shared
    private let effects: [SignedCard.Ability.Effect] = [.read, .change, .send]

    /// The end that all permissions share, itself nil when they last until
    /// revoked. The outer value is nil when they end at different times.
    static func sharedExpiry(_ permissions: [SignedPermission]) -> Int64?? {
        let ends = Set(permissions.map(\.record.endsAtMs))
        return ends.count == 1 ? ends.first : nil
    }

    /// `card` holds one record, or a batch of records answered together.
    func rows(for card: PermissionCard, expiry: UIView, delivery: UIView, detailsExpanded: Bool,
              didToggleDetails: @escaping (Bool) -> Void, relayoutDetails: @escaping () -> Void) -> [AskPageColumn.Row] {
        var sections: [AskPageColumn.Row] = []
        let allRows = card.rows
        let isBatch = card.permissions.count > 1
        if isBatch || card.keepsExisting {
            let explanation = isBatch ? Self.reviewAll(allRows.count) : String(localized: .Elicitations.permissionsMoveTogether)
            sections.append(.init(view: text(explanation, style: .body), before: 12, inset: 4))
        }
        let count = String(localized: .Elicitations.permCount(count: allRows.count))
        let showsExpiry = Self.sharedExpiry(card.permissions) != nil
        let countLabel = text(count + (usesStackedFields || !showsExpiry ? "" : " ·"), style: .footnote, weight: .semibold, soft: true)
        let summary: UIView = usesStackedFields ? ApprovalUI.column([countLabel, expiry], gap: 4)
            : AskPageLine(leading: countLabel, body: expiry, gap: 4, topAligned: true)
        sections.append(.init(view: summary, before: 14, inset: 6))

        let holders = matchingNames(allRows, name: \.holder.shownName, identity: \.holder)
        let subjects = matchingNames(allRows, name: \.subject.shownName, identity: \.subject)
        var position = 0
        for permission in card.permissions {
            // Every row applies on all of the grant's computers, in the record's order.
            let appliesOn = permission.says.computers.map(computerName)
            let permissions = permission.says.rows.map { row in
                position += 1
                return permissionRow(row, position: "\(position)/\(allRows.count)", appliesOn: appliesOn,
                                     ends: showsExpiry ? nil : .some(permission.record.endsAtMs),
                                     showHolderID: holders.contains(row.holder.shownName) || row.holder.nameWithID(directory) != nil,
                                     showSubjectID: row.subject.kind == .package || subjects.contains(row.subject.shownName)
                                         || row.subject.name.needsIDBesideName)
            }
            sections.append(.init(view: groupedCard(permissions, gap: 14), before: 9))
        }

        // The records of a batch can apply on different computers, which each
        // row then names itself. One list for all of them would say too much.
        if !isBatch, let listed = card.permissions.first?.says.computers {
            let computerCount = String(localized: .Elicitations.onComputers(count: listed.count))
            sections.append(.init(view: text(computerCount, style: .footnote, weight: .semibold, soft: true), before: 16, inset: 6))
            let computers = listed.map { computer in
                AskPageUI.caption(computerName(computer), symbol: "desktopcomputer",
                                  font: font(.subheadline, weight: .semibold), color: ApprovalUI.Palette.ink, gap: 10)
            }
            sections.append(.init(view: groupedCard(computers, gap: 10), before: 9))
        }
        sections.append(.init(view: delivery, before: 12, inset: 8))
        sections.append(.init(view: detailCard(card, expanded: detailsExpanded, didToggle: didToggleDetails,
                                               relayout: relayoutDetails), before: 10))
        return sections
    }

    /// The numbers up to ten are written as words.
    private static func reviewAll(_ count: Int) -> String {
        let line: LocalizedStringResource = switch count {
        case 2: .Elicitations.reviewAllTwo
        case 3: .Elicitations.reviewAllThree
        case 4: .Elicitations.reviewAllFour
        case 5: .Elicitations.reviewAllFive
        case 6: .Elicitations.reviewAllSix
        case 7: .Elicitations.reviewAllSeven
        case 8: .Elicitations.reviewAllEight
        case 9: .Elicitations.reviewAllNine
        case 10: .Elicitations.reviewAllTen
        default: .Elicitations.reviewAll(count: count)
        }
        return String(localized: line)
    }

    /// One Fonso can have many repositories. Only different identities under
    /// the same displayed name need a second line. Compare names as the reader
    /// sees them, but what is signed for identity. SignedKit finds more of them:
    /// names that only look alike, and one that holds the start of another's ID.
    private func matchingNames<ID: Equatable>(_ rows: [SignedCard.Row], name: KeyPath<SignedCard.Row, String>,
                                              identity: KeyPath<SignedCard.Row, ID>) -> Set<String> {
        var first: [String: ID] = [:]
        var matches: Set<String> = []
        for row in rows {
            let label = row[keyPath: name]
            let id = row[keyPath: identity]
            if let prior = first[label], prior != id { matches.insert(label) }
            else { first[label] = id }
        }
        return matches
    }

    /// `ends` is set only when the permissions on the page end at different
    /// times. Its inner value is nil for one that lasts until revoked.
    private func permissionRow(_ row: SignedCard.Row, position: String, appliesOn: [String], ends: Int64??,
                               showHolderID: Bool, showSubjectID: Bool) -> UIView {
        let holder = switch row.holder {
        case .fonso(let name, workers: true): String(localized: .Elicitations.holderWithWorkers(name: name.shown))
        case .fonso(let name, workers: false): String(localized: .Elicitations.holderOnly(name: name.shown))
        default: row.holder.shownName
        }
        let heading = text("\(holder) · \(row.subject.shownName)", weight: .semibold)
        heading.accessibilityTraits.insert(.header)
        let counter = text(position, style: .caption1, soft: true)
        let title = AskPageLine(body: heading, trailing: counter, gap: 10, topAligned: true)
        var lines: [AskPageColumn.Row] = [.init(view: title)]
        if showHolderID {
            let caption = switch row.holder {
            case .fonso: String(localized: .Elicitations.idFonso)
            case .project: String(localized: .Elicitations.idProjectFolder)
            case .package: String(localized: .Elicitations.idPackage)
            case .computer: String(localized: .Elicitations.idComputer)
            case .automation: String(localized: .Elicitations.idFlow)
            }
            lines.append(.init(view: literalField(caption, [row.holder.id]), before: 6))
        }
        if showSubjectID {
            let caption = switch row.subject.kind {
            case .bot: String(localized: .Elicitations.idApp)
            case .connection: String(localized: .Elicitations.idConnection)
            case .package: String(localized: .Elicitations.idPackage)
            case .ability: String(localized: .Elicitations.idAbility)
            case .credential: String(localized: .Elicitations.idCredential)
            case .secret: String(localized: .Elicitations.idSecret)
            }
            lines.append(.init(view: literalField(caption, [row.subject.name.id]), before: 6))
        }

        // The facts follow the heading and any identifiers in one evenly
        // spaced list, which VoiceOver reads in the same order.
        var shownFacts = false
        func appendFact(_ view: UIView) {
            lines.append(.init(view: view, before: shownFacts ? 5 : 10))
            shownFacts = true
        }

        // A flow permission belongs to this installation, not every
        // copy of the flow. Keep its limits beside the permission.
        if let flow = row.holder.automation, let computer = flow.computer {
            let version = text("\(flow.version) · \(flow.installID)")
            // An installation ID has no spaces to break at, so let it wrap anywhere.
            version.lineBreakMode = .byCharWrapping
            appendFact(field(String(localized: .Elicitations.flowVersionLabel), value: version))
            appendFact(field(String(localized: .Elicitations.flowRunsOn), labels: [computer.label]))
            if !row.methods.isEmpty {
                appendFact(field(String(localized: .Elicitations.fieldMethods), labels: [row.methods.joined(separator: " · ")]))
            }
        }
        destinationFields(row).forEach(appendFact)

        // A grant that covers the whole subject shows no scope line.
        if let resource = row.resource {
            let caption: String = switch resource.kind {
            case .repository: String(localized: .Elicitations.resourceRepository)
            case .account: String(localized: .Elicitations.resourceAccount)
            case .host: String(localized: .Elicitations.resourceHost)
            case .folder: String(localized: .Elicitations.resourceFolder)
            case .target: String(localized: .Elicitations.resourceTarget)
            case .mailDomain: String(localized: .Elicitations.resourceMailDomain)
            case .email: String(localized: .Elicitations.permissionForEmail)
            case .website: String(localized: .Elicitations.permissionForWebsite)
            }
            let label = text(resource.label, weight: .semibold)
            // A friendly label need not identify the exact resource. The
            // standard GitHub name is already exact without its kind prefix.
            let key = resource.kind == .repository ? String(resource.key.dropFirst("github:".count)) : resource.key
            let identifiesResource = resource.label.utf8.elementsEqual(key.utf8)
                || resource.label.utf8.elementsEqual(resource.key.utf8)
            let value: UIView = identifiesResource ? label : ApprovalUI.column([
                label, text(resource.key, soft: true),
            ], gap: 4)
            appendFact(field(caption, value: value))
        }

        let groups = row.sets
        let byEffect = effects.map { effect in groups.filter { $0.effect == effect } }
        let simple = !groups.isEmpty && zip(effects, byEffect).allSatisfy { effect, matches in
            matches.count <= 1 && matches.allSatisfy { $0.label == standardLabel(effect) }
        }
        if simple {
            let words = byEffect.flatMap { $0 }.map { text($0.label) }
            let flow = GrantReviewGroupWords(words, separatorFont: font(.subheadline))
            appendFact(field(String(localized: .Elicitations.fieldGroups), value: flow))
        } else {
            for (effect, matches) in zip(effects, byEffect) where !matches.isEmpty {
                appendFact(field(effectWord(effect), labels: matches.map(\.label)))
            }
        }

        for effect in effects {
            let actions = row.actions.filter { $0.effect == effect }.map(\.label)
            if !actions.isEmpty { appendFact(field(actionsCaption(effect), labels: actions)) }
        }
        if let ends {
            let end = ends.map { Date(timeIntervalSince1970: Double($0) / 1_000).formatted(date: .long, time: .shortened) }
            appendFact(field(String(localized: .Elicitations.fieldLastsUntil), labels: [end ?? String(localized: .Elicitations.lastsUntilTakenBack)]))
        }
        // Last, so the access and its limits are read before where they apply.
        appendFact(field(String(localized: .Elicitations.fieldAppliesOn), labels: appliesOn))
        let content = AskPageColumn(lines)
        content.accessibilityIdentifier = "grantReview.permission.\(position)"
        return content
    }

    /// Where a secret or a flow's saved credential may be sent, read
    /// from the signed destination itself rather than cut from the card's sentence.
    private func destinationFields(_ row: SignedCard.Row) -> [UIView] {
        switch row.subject.destination {
        case let .key(rules, _):
            [field(String(localized: .Elicitations.fieldSendOnly), labels: rules.map(\.text))]
        case let .login(origins):
            [field(String(localized: .Elicitations.fieldSendOnly), labels: origins)]
        case let .sudo(users, computer):
            // A local program's destination is the program and the computer it runs on.
            [field(String(localized: .Elicitations.fieldUseWith), labels: [String(localized: .Elicitations.sudoAs(users: users.joined(separator: ", ")))]), field(String(localized: .Elicitations.fieldUsedOn), labels: [computer.label])]
        case nil: []
        }
    }

    private func effectWord(_ effect: SignedCard.Ability.Effect) -> String {
        switch effect {
        case .read: String(localized: .Elicitations.effectRead)
        case .change: String(localized: .Elicitations.effectChange)
        case .send: String(localized: .Elicitations.effectSend)
        }
    }

    /// The label that the standard group of an effect has on a card. It's signed, in English, and the page shows it as it is.
    private func standardLabel(_ effect: SignedCard.Ability.Effect) -> String {
        switch effect {
        case .read: "Read"
        case .change: "Change"
        case .send: "Send"
        }
    }

    private func actionsCaption(_ effect: SignedCard.Ability.Effect) -> String {
        switch effect {
        case .read: String(localized: .Elicitations.canRead)
        case .change: String(localized: .Elicitations.canChange)
        case .send: String(localized: .Elicitations.canSend)
        }
    }

    private func computerName(_ computer: SignedCard.Computer) -> String {
        switch pairedDisplayNames?.match(machineID: computer.machineID) {
        case .paired(let key):
            if let label = pairedDisplayNames?.label(for: key) { return DisplayLiteral.text(label) }
        case .ambiguous: return String(localized: .Elicitations.computerAmbiguous)
        case .unpaired, nil: break
        }
        return computer.label
    }

    private var usesStackedFields: Bool { traits.preferredContentSizeCategory.isAccessibilityCategory }

    private func field(_ caption: String, labels: [String]) -> UIView {
        field(caption, value: ApprovalUI.column(labels.map { text($0) }, gap: 4))
    }

    private func field(_ caption: String, value: UIView) -> UIView {
        let label = text(caption, style: .footnote, soft: true)
        if usesStackedFields { return ApprovalUI.column([label, value], gap: 3) }
        let width: CGFloat = 102
        let height = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let lead = AskPageFixedView(label, width: width, height: height)
        return AskPageLine(leading: lead, body: value, gap: 8, topAligned: true, naturalBody: false)
    }

    private func groupedCard(_ views: [UIView], gap: CGFloat) -> UIView {
        AskPageCard(AskPageColumn(dividedRows(views, gap: gap)), radius: 18, stroke: .clear, inset: 16)
    }

    private func detailCard(_ card: PermissionCard, expanded: Bool, didToggle: @escaping (Bool) -> Void,
                            relayout: @escaping () -> Void) -> UIView {
        let title = text(String(localized: .Elicitations.details), style: .body, weight: .semibold)
        let chevron = AskPageDisclosureChevron("chevron.right", angle: .pi / 2, color: ApprovalUI.Palette.inkSoft)
        let mark = AskPageFixedView(chevron, width: 18, height: title.font.lineHeight)
        let line = AskPageLine(body: title, trailing: mark)
        let header = AskPageColumn([.init(view: line)], padding: .init(top: 10, left: 0, bottom: 10, right: 0))
        let disclosure = AskPageDisclosure(String(localized: .Elicitations.details), header: header, isOpen: expanded, gap: 4,
                                           updateHeader: { _, open in chevron.setOpen(open) },
                                           makeBody: { open in open ? details(card) : nil }, didToggle: didToggle,
                                           relayout: { _ in relayout() })
        return AskPageCard(disclosure, radius: 18, stroke: .clear, inset: 10)
    }

    private func details(_ card: PermissionCard) -> UIView {
        AskPageColumn(dividedRows(card.permissions.flatMap(detailFacts), gap: 12), padding: .init(top: 0, left: 6, bottom: 6, right: 6))
    }

    private func detailFacts(_ permission: SignedPermission) -> [UIView] {
        let says = permission.says
        var metadata = [
            literalField(String(localized: .Elicitations.detailPermissionIssuer), [says.issuer]),
            // SignedKit takes only a record with the same issuer as its permission.
            literalField(String(localized: .Elicitations.detailRecordIssuer), [says.issuer]),
        ]
        if !says.replaces.isEmpty {
            metadata.append(literalField(String(localized: .Elicitations.detailReplacedGrants), says.replaces))
        }
        let expertRows = says.rows.map { row in
            var facts: [UIView] = [text(row.resource?.label ?? row.subject.shownName, weight: .semibold), literal(row.key)]
            // The payload is ordered by identifier. The visible list above
            // shows groups before actions, each in Read, Change, Send order.
            for (isGroup, permissions) in [(true, row.sets), (false, row.actions)] {
                for effect in effects {
                    for entry in permissions where entry.effect == effect {
                        let kind: LocalizedStringResource = isGroup ? .Elicitations.detailGroup(name: entry.label) : .Elicitations.detailAction(name: entry.label)
                        facts.append(ApprovalUI.column([text(String(localized: kind), weight: .semibold),
                                                        literal(entry.id), literal(entry.digest)], gap: 4))
                    }
                }
            }
            // A row key encodes separator characters. Retain the component IDs
            // as recorded as well, so they can be selected without that encoding.
            facts.append(literalField(String(localized: .Elicitations.detailHolderId), [row.holder.id]))
            facts.append(literalField(String(localized: .Elicitations.detailSubjectId), [row.subject.name.id]))
            if let resource = row.resource { facts.append(literalField(String(localized: .Elicitations.detailResourceKey), [resource.key])) }
            return ApprovalUI.column(facts, gap: 8)
        }
        let record = ApprovalUI.column([
            literalField(String(localized: .Elicitations.detailGrantId), [permission.record.grantID]),
            literalField(String(localized: .Elicitations.detailFleetId), [permission.record.fleet]),
            literalField(String(localized: .Elicitations.detailPayloadDigest), [permission.served.payloadDigest]),
            literalField(String(localized: .Elicitations.detailComputerIds), says.computers.map(\.machineID)),
        ], gap: 8)
        return [ApprovalUI.column(metadata, gap: 8)] + expertRows + [record]
    }

    private func literalField(_ caption: String, _ values: [String]) -> UIView {
        ApprovalUI.column([text(caption, weight: .semibold)] + values.map { literal($0) }, gap: 4)
    }

    private func literal(_ value: String, weight: UIFont.Weight = .regular) -> ApprovalLiteralText {
        let view = ApprovalUI.selectable(value, font(.footnote, weight: weight), ApprovalUI.Palette.inkSoft)
        view.textContainer.lineBreakMode = .byCharWrapping
        return view
    }

    private func dividedRows(_ views: [UIView], gap: CGFloat) -> [AskPageColumn.Row] {
        var rows: [AskPageColumn.Row] = []
        for view in views {
            if !rows.isEmpty {
                let rule = UIView()
                rule.backgroundColor = ApprovalUI.Palette.hairline
                rows.append(.init(view: AskPageFixedView(rule, height: 0.5), before: gap))
            }
            rows.append(.init(view: view, before: rows.isEmpty ? 0 : gap))
        }
        return rows
    }

    private func font(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        ApprovalUI.scaledFont(style, traits, weight: weight)
    }

    private func text(_ value: String, style: UIFont.TextStyle = .subheadline,
                      weight: UIFont.Weight = .regular, soft: Bool = false) -> UILabel {
        ApprovalUI.text(value, font(style, weight: weight), soft ? ApprovalUI.Palette.inkSoft : ApprovalUI.Palette.ink)
    }
}

/// Keeps each standard group word intact and puts a separator only between
/// words on the same line. The words are separate accessibility elements.
private final class GrantReviewGroupWords: UIView {
    private let words: [UILabel]
    private let separators: [UILabel]
    private let gap: CGFloat = 4

    init(_ words: [UILabel], separatorFont: UIFont) {
        self.words = words
        separators = words.dropFirst().map { _ in ApprovalUI.text("·", separatorFont) }
        super.init(frame: .zero)
        words.forEach(addSubview)
        for separator in separators {
            separator.isAccessibilityElement = false
            addSubview(separator)
        }
        accessibilityElements = words
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: arrange(width: size.width, place: false))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        _ = arrange(width: bounds.width, place: true)
    }

    private func arrange(width: CGFloat, place: Bool) -> CGFloat {
        let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for (index, word) in words.enumerated() {
            let size = word.sizeThatFits(proposal)
            if index > 0 {
                let separator = separators[index - 1]
                let mark = separator.sizeThatFits(proposal)
                let wraps = x + gap * 2 + mark.width + size.width > width
                if place { separator.isHidden = wraps }
                if wraps {
                    x = 0
                    y += lineHeight + gap
                    lineHeight = 0
                } else {
                    if place { separator.frame = CGRect(x: x + gap, y: y, width: mark.width, height: mark.height) }
                    x += gap * 2 + mark.width
                }
            }
            let wordWidth = min(width, size.width)
            if place { word.frame = CGRect(x: x, y: y, width: wordWidth, height: size.height) }
            x += wordWidth
            lineHeight = max(lineHeight, size.height)
        }
        return y + lineHeight
    }
}
