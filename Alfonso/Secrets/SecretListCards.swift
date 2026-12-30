import SignedKit
import UIKit

@MainActor
struct SecretListCards {
    private typealias Palette = AgentPagePalette.UIColors
    let layout: SecretLayout
    let width: CGFloat
    let now: Date
    let revoking: Set<String>
    let revokedElsewhere: Set<String>
    let deleting: SecretDeleteTarget.ID?
    /// The secret whose delete statement is being asked for, before the
    /// confirmation sheet can show.
    var checkingDelete: SecretDeleteTarget.ID? = nil
    let loadingFlowID: String?
    let flowNotices: [String: String]
    let directory: AgentCreatureDirectory
    let retainedCards: SecretInventoryCards
    /// A fleet vault's listing for the page; nil for a vault that forwards to
    /// one home, whose cards draw as they always have.
    let fleet: SecretFleetPage?
    let computer: String
    /// The computer that keeps a secret alone, by its row, for the tag beside
    /// the name.
    var keeper: (SecretListEntry) -> String? = { _ in nil }
    /// The button beside "Delete" that keeps the secret on one computer or
    /// shares it again.
    var offer: (SecretListEntry) -> SecretsOnOneComputer.Offer? = { _ in nil }
    var press: (SecretsOnOneComputer.Offer, SecretListEntry) -> Void = { _, _ in }
    /// The secret whose change is waiting for the vault's answer.
    var isChanging: (SecretListEntry) -> Bool = { _ in false }
    /// Whether a change to any secret is under way: only one goes out at a time.
    var hasChangeUnderWay = false
    var offersDelete: (SecretListEntry) -> Bool = { _ in true }
    /// False for the cards of a computer that has stopped answering.
    var offersActions = true
    /// The other computer these cards belong to, or nil for the page's own list.
    var otherComputerKey: String? = nil
    var editCard: (SecretListEntry) -> KeyEditRules.Card? = { _ in nil }
    var offerEdit: (SecretListEntry) -> Bool = { _ in false }
    var edit: (SecretListEntry) -> Void = { _ in }
    let revoke: (SecretGrantSummary) -> Void
    let delete: (SecretDeleteTarget) -> Void
    let openFlow: (SecretFlowGrantSummary, String) -> Void

    private var inner: CGFloat { max(1, width - 32) }
    private enum RowID: Hashable { case grant(String), flow(String), actions }
    private enum EditActionID: Hashable { case edit }

    /// The words on a secret's Delete button: "Checking…" while its delete
    /// statement is being asked for, "Deleting…" while the signed delete is
    /// on its way, and the button's own words otherwise.
    static func deleteTitle(_ target: SecretDeleteTarget.ID, checking: SecretDeleteTarget.ID?, deleting: SecretDeleteTarget.ID?) -> String {
        if checking == target { return String(localized: .Secrets.foldersChecking) }
        if deleting == target { return String(localized: .Secrets.secretDeleting) }
        return switch target {
        case let .own(name), let .elsewhere(_, name): String(localized: .Secrets.secretDelete(name: name))
        }
    }

    func secret(_ entry: SecretListEntry) -> MenuBox {
        let editing = editCard(entry)
        let says = PermissionSays(now: now)
        func coverage(_ permission: String) -> PermissionText? { editing?.coverage[permission].map { says($0) } }
        var contents = [name(entry.name, kind: SecretPresentation.kindLabel(entry.kind),
                             tag: keeper(entry).map(SignInsWords.onlyOn), header: true),
                        layout.scopedDetails(SecretPresentation.useDetails(entry.scope), width: inner,
                                             sites: SecretPresentation.siteHosts(entry.scope))]
        if let line = SecretPresentation.unusableLine(entry) {
            contents.append(layout.warning(line, color: Palette.amber, width: inner, bold: true).inset(top: 2))
        }
        for line in [editing?.awaits, editing?.behind].compactMap({ $0 }) {
            let words = says(line)
            contents.append(layout.warning(words.text, color: Palette.amber, width: inner, bold: true).speaking(words.language))
        }
        var rows: [MenuBox] = [MenuBox.column(contents, gap: 8, width: inner).inset(x: 16, top: 16, bottom: 14),
                               layout.divider(width: width)]
        var hasPermissionRows = true
        if let fleet {
            let permissions = fleetRows(entry, fleet: fleet, coverage: coverage)
            hasPermissionRows = !permissions.isEmpty
            rows += permissions
        } else {
            if !entry.hasGrants {
                rows.append(layout.text(SecretPresentation.noGrantsLine, .detail, Palette.inkSoft, width: inner)
                    .inset(x: 16, top: 12, bottom: 12, width: width))
            }
            for (index, grant) in entry.grants.enumerated() {
                if index > 0 { rows.append(layout.divider(width: width - 16).inset(x: 16, width: width)) }
                rows.append(grantRow(grant, scope: SecretPresentation.basicSignInLines(entry.scope), coverage: coverage(grant.grantID)))
            }
            for (index, grant) in entry.flowGrants.enumerated() {
                if !entry.grants.isEmpty || index > 0 { rows.append(layout.divider(width: width - 16).inset(x: 16, width: width)) }
                rows.append(flowGrant(grant, secretName: entry.name, coverage: coverage(grant.grantID))
                    .retainingView(for: RowID.flow(grant.grantID)))
            }
        }
        if let notice = flowNotices[entry.name] {
            rows.append(layout.text(notice, .meta, Palette.inkSoft, width: inner).inset(x: 16, bottom: 12, width: width))
        }
        let actions = offersActions ? actionRow(entry, editing: editing) : nil
        // A card with no permission rows (a fleet vault still catching up)
        // keeps the one rule under its header.
        if actions != nil, hasPermissionRows || flowNotices[entry.name] != nil { rows.append(layout.divider(width: width)) }
        if let actions { rows.append(actions) }
        let id: SecretInventoryCards.ID = otherComputerKey.map { .kept(on: $0, name: entry.name, incarnation: entry.incarnation) }
            ?? .secret(name: entry.name, incarnation: entry.incarnation)
        return retainedCards.box(for: id, rows: rows, width: width, watermark: entry.isActive, gap: 0, padding: 0)
    }

    /// "Keep only on …" or "Share with all your computers" beside "Delete", or
    /// above it where both don't fit on one line.
    private func actionRow(_ entry: SecretListEntry, editing: KeyEditRules.Card?) -> MenuBox? {
        var buttons: [MenuBox] = []
        if let editing, editing.offerEdit, offerEdit(entry) {
            let title = PermissionSays(now: now)(editing.label)
            buttons.append(layout.button(title.text, .secondary, width: inner, compact: true,
                enabled: !editing.dim && !isChanging(entry), oneLineRadius: true) { edit(entry) }
                .modifyingSecretView { ($0 as? SecretActionButton)?.actionID = EditActionID.edit }.speaking(title.language))
        }
        if let offer = offer(entry) {
            let title = switch offer {
            case let .keep(place): SignInsWords.keepOnlyOn(place.name)
            case .chooseKeeper: SignInsWords.keepOnOneComputerMenu
            case .share: SignInsWords.shareWithAll
            }
            let mark = isChanging(entry) ? SecretGrantRow.spinner(size: 15, color: Palette.inkSoft) : nil
            buttons.append(layout.button(title, .secondary, width: inner, compact: true, enabled: !hasChangeUnderWay, leading: mark,
                                         oneLineRadius: true) { press(offer, entry) }
                .modifyingSecretView { ($0 as? SecretActionButton)?.actionID = offer })
        }
        if offersDelete(entry) { buttons.append(deleteButton(.own(entry), enabled: !isChanging(entry))) }
        return buttons.isEmpty ? nil : buttonRow(buttons)
    }

    /// Buttons side by side, or on more lines where they don't fit on one.
    private func buttonRow(_ buttons: [MenuBox]) -> MenuBox {
        // The buttons are the row's own children, so that each stays in place
        // while the card is drawn again.
        var pieces: [(MenuBox, CGPoint)] = []
        var x: CGFloat = 0
        var y: CGFloat = 12
        var lineHeight: CGFloat = 0
        for button in buttons {
            if x > 0, x + button.size.width > inner {
                x = 0
                y += lineHeight + 8
                lineHeight = 0
            }
            pieces.append((button, CGPoint(x: 16 + x, y: y)))
            x += button.size.width + 8
            lineHeight = max(lineHeight, button.size.height)
        }
        return MenuBox.positioned(pieces, width: width, height: y + lineHeight + 12).retainingView(for: RowID.actions)
    }

    private func deleteButton(_ target: SecretDeleteTarget, enabled: Bool = true) -> MenuBox {
        let busy = deleting == target.id || checkingDelete == target.id
        var mark = busy ? SecretGrantRow.spinner(size: 15, color: Palette.brick) :
            layout.icon("trash", size: SecretTypography.chip.font(layout.category).pointSize, color: Palette.brick)
        if !busy, layout.category.isAccessibilityCategory {
            mark = mark.inset(top: 1.17, bottom: 1.17, width: mark.size.width + 1, centered: true)
        }
        return layout.button(Self.deleteTitle(target.id, checking: checkingDelete, deleting: deleting), .destructive,
                             width: inner, compact: true, enabled: deleting == nil && checkingDelete == nil && enabled,
                             leading: mark, oneLineRadius: true) { delete(target) }
    }

    /// A card for a secret only other computers hold: its name and the
    /// permissions they serve, with no kind, no use line and no Delete, since
    /// this computer has nothing of it to describe or delete.
    func elsewhere(_ secretName: String) -> MenuBox {
        var rows = [name(secretName, kind: nil, header: true).inset(x: 16, top: 16, bottom: 14, width: width),
                    layout.divider(width: width)]
        rows += copyGroups(fleet?.groups(for: secretName) ?? [], secretName: secretName, underSection: false)
        return retainedCards.box(for: .elsewhere(secretName), rows: rows, width: width, watermark: true, gap: 0, padding: 0)
    }

    /// A card for a password of another computer's program. Only that computer can use it. Delete stands on it when the vault that
    /// listed it can delete it; without the button the card says no more about an unpaired computer than that it isn't paired.
    func program(_ card: SecretsOnOneComputer.ProgramCard) -> MenuBox {
        let program = card.program
        let tag = switch card.place {
        case let .paired(name): SignInsWords.onlyOn(name)
        // The digits tell it apart from another computer where the person can delete the password.
        case let .unpaired(digits):
            String(localized: card.deletable == nil ? .Secrets.secretOnlyOnUnpaired : .Secrets.secretOnlyOnUnpairedId(digits: digits))
        }
        var rows = [name(program.name, kind: SecretPresentation.kindLabel(SecretModule.Kind.localProgram.rawValue),
                         tag: tag, header: true)]
        if let scope = program.scope { rows.append(layout.scopedDetails(SecretPresentation.useDetails(.localProgram(scope)), width: inner)) }
        let id = SecretInventoryCards.ID.program(on: program.memberID, name: program.name)
        guard let deletable = card.deletable else {
            return retainedCards.box(for: id, rows: rows.map { $0.inset(x: 16, width: width) }, width: width, watermark: nil, gap: 8, padding: 16)
        }
        return retainedCards.box(for: id, rows: [MenuBox.column(rows, gap: 8, width: inner).inset(x: 16, top: 16, bottom: 14),
                                                 layout.divider(width: width), buttonRow([deleteButton(.elsewhere(deletable))])],
                                 width: width, watermark: nil, gap: 0, padding: 0)
    }

    func sshKey(_ key: SecretSSHKeySummary) -> MenuBox {
        var rows = [name(key.credentialID, kind: String(localized: .Secrets.secretSshKey), header: false).inset(x: 16, width: width),
                    layout.text(key.fingerprint, .detail, width: inner, selectable: true).inset(x: 16, width: width)]
        if let fleet {
            for grant in fleet.catchUpComplete ? key.fleetGrants : [] {
                rows.append(layout.divider(width: inner).inset(x: 16, width: width))
                rows.append(fleetRow(grant, scope: [], secretName: key.credentialID,
                                     state: SecretFleetPresentation.ownStateLine(grant.state), verticalPadding: 0))
            }
        } else {
            for grant in key.grants {
                rows.append(layout.divider(width: inner).inset(x: 16, width: width))
                rows.append(grantRow(grant, scope: [], verticalPadding: 0))
            }
        }
        return retainedCards.box(for: .ssh(key.credentialID), rows: rows, width: width, watermark: nil, gap: 12, padding: 16)
    }

    /// A fleet vault's permission rows for a secret this computer holds: its
    /// own, then "On other computers" with each computer's copies. None while
    /// the vault is still catching up, since what it has may be incomplete.
    private func fleetRows(_ entry: SecretListEntry, fleet: SecretFleetPage, coverage: (String) -> PermissionText?) -> [MenuBox] {
        guard fleet.catchUpComplete else { return [] }
        var rows: [MenuBox] = []
        let groups = fleet.groups(for: entry.name)
        if entry.fleetGrants.isEmpty && groups.isEmpty {
            rows.append(layout.text(SecretPresentation.noGrantsLine(on: computer), .detail, Palette.inkSoft, width: inner)
                .inset(x: 16, top: 12, bottom: 12, width: width))
        }
        for (index, grant) in entry.fleetGrants.enumerated() {
            if index > 0 { rows.append(layout.divider(width: width - 16).inset(x: 16, width: width)) }
            rows.append(fleetRow(grant, scope: SecretPresentation.basicSignInLines(entry.scope), secretName: entry.name,
                                 state: SecretFleetPresentation.ownStateLine(grant.state), coverage: coverage(grant.grantID)))
        }
        guard !groups.isEmpty else { return rows }
        if !entry.fleetGrants.isEmpty { rows.append(layout.divider(width: width)) }
        rows.append(layout.text(SecretFleetPresentation.otherComputersHeading, .section, Palette.inkSoft, width: inner, header: true)
            .inset(x: 16, top: 12, width: width))
        return rows + copyGroups(groups, secretName: entry.name, underSection: true)
    }

    /// One group per other computer: its name (or the words for a computer
    /// this phone isn't paired with), a note when it hasn't said how it holds
    /// the name, then a row per copy ending in that computer's state.
    private func copyGroups(_ groups: [SecretFleetPage.Group], secretName: String, underSection: Bool) -> [MenuBox] {
        var rows: [MenuBox] = []
        for (index, group) in groups.enumerated() {
            if index > 0 { rows.append(layout.divider(width: width - 16).inset(x: 16, width: width)) }
            var heading = [layout.text(group.computer ?? SecretFleetPresentation.unpairedHeading, .chip, Palette.ink,
                                       width: inner, header: true)]
            if !group.copies.hasFreshReport {
                heading.append(layout.text(SecretFleetPresentation.mayDifferNote(computer), .meta, SecretFleetColors.waiting, width: inner))
            }
            rows.append(MenuBox.column(heading, gap: 3, width: inner)
                .inset(x: 16, top: index == 0 && underSection ? 8 : 12, width: width))
            for (copyIndex, grant) in group.copies.grants.enumerated() {
                if copyIndex > 0 { rows.append(layout.divider(width: width - 16).inset(x: 16, width: width)) }
                // An older vault doesn't say what was removed, so the page also
                // remembers what was removed on it.
                let isRevoked = (grant.isBeingRemoved || revokedElsewhere.contains(grant.grantID)) && grant.state != .removed
                rows.append(fleetRow(grant, scope: [], secretName: secretName,
                                     state: isRevoked ? SecretFleetPresentation.revokedCopyLine(computer: group.computer)
                                         : SecretFleetPresentation.copyStateLine(grant.state, computer: group.computer),
                                     isRevoked: isRevoked))
            }
        }
        return rows
    }

    /// One fleet permission, drawn as today's flow or grant row with its state
    /// as the last line.
    private func fleetRow(_ grant: SecretFleetGrant, scope: [String], secretName: String,
                          state: (String, SecretFleetPresentation.Tone)?, isRevoked: Bool = false,
                          verticalPadding: CGFloat = 12, coverage: PermissionText? = nil) -> MenuBox {
        let line = state.map { (words: $0.0, color: SecretFleetColors.color($0.1)) }
        if let flow = grant.flowSummary {
            return flowGrant(flow, secretName: secretName, state: line, coverage: coverage).retainingView(for: RowID.flow(grant.id))
        }
        guard let summary = grant.agentSummary else { return .empty(0) }
        return grantRow(summary, scope: scope, verticalPadding: verticalPadding, state: line,
                         offersRevoke: grant.offersRevoke && !isRevoked, identity: grant.id, coverage: coverage)
    }

    /// The secret's name with its kind chip beside it, or under it at
    /// accessibility text sizes so the name keeps the width. A nil kind draws
    /// the name alone.
    private func name(_ name: String, kind: String?, tag: String? = nil, header: Bool) -> MenuBox {
        guard let tag else { return self.name(name, kind: kind, header: header) }
        let chip = self.chip(tag, width: inner, lines: 0)
        let first = self.name(name, kind: kind, header: header)
        guard !layout.category.isAccessibilityCategory, first.size.width + 8 + chip.size.width <= inner,
              first.size.height <= ceil(SecretTypography.cardTitle.font(layout.category).lineHeight) + 1 else {
            return .column([first, chip], gap: layout.category.isAccessibilityCategory ? 4 : 6)
        }
        return .positioned([(first, .zero), (chip, CGPoint(x: first.size.width + 8, y: chipY))],
                           width: first.size.width + 8 + chip.size.width, height: max(first.size.height, chipY + chip.size.height))
    }

    /// Where a chip stands so that its words sit on the name's baseline.
    private var chipY: CGFloat {
        SecretTypography.cardTitle.font(layout.category).ascender - SecretTypography.meta.font(layout.category).ascender - 3
    }

    private func chip(_ words: String, width: CGFloat, lines: Int) -> MenuBox {
        let label = layout.text(words, .meta, Palette.inkSoft, width: max(1, width - 16), lines: lines)
        let chip = label.inset(x: 8, top: 3, bottom: 3)
        let oneLine = ceil(SecretTypography.meta.font(layout.category).lineHeight) + 6
        return chip.card(.init(radius: min(chip.size.height, oneLine) / 2, fill: Palette.ink.withAlphaComponent(0.06),
                               border: .init(width: 0, color: .clear), shadow: nil))
    }

    private func name(_ name: String, kind: String?, header: Bool) -> MenuBox {
        guard let kind else { return layout.text(name, .cardTitle, width: inner, header: header, selectable: true) }
        let background = chip(kind, width: inner * 0.48 + 16, lines: 1)
        if layout.category.isAccessibilityCategory {
            let title = layout.text(name, .cardTitle, width: inner, header: header, selectable: true)
            return .column([title, background], gap: 4)
        }
        let title = layout.text(name, .cardTitle, width: max(1, inner - background.size.width - 8), header: header, selectable: true)
        return .positioned([(title, .zero), (background, CGPoint(x: title.size.width + 8, y: chipY))],
                           width: title.size.width + 8 + background.size.width,
                           height: max(title.size.height, chipY + background.size.height))
    }

    private func grantRow(_ grant: SecretGrantSummary, scope: [String], verticalPadding: CGFloat = 12,
                          state: (words: String, color: UIColor)? = nil, offersRevoke: Bool = true,
                          identity: String? = nil, coverage: PermissionText? = nil) -> MenuBox {
        let agent = SecretPresentation.agent(grant) { directory.entry(agentID: $0) }
        return SecretGrantRow(grant: grant, agent: agent, isRevoking: revoking.contains(grant.grantID),
                              revoke: { revoke(grant) }, scopeLines: scope, stateLine: state,
                              coverage: coverage, offersRevoke: offersRevoke && offersActions)
            .box(width: width, category: layout.category, now: now, verticalPadding: verticalPadding, directory: directory)
            .retainingView(for: RowID.grant(identity ?? grant.grantID))
    }

    private func flowGrant(_ grant: SecretFlowGrantSummary, secretName: String,
                           state: (words: String, color: UIColor)? = nil, coverage: PermissionText? = nil) -> MenuBox {
        let stacked = layout.category.isAccessibilityCategory
        let chevron = layout.icon("chevron.right", size: SecretTypography.chip.font(layout.category).pointSize,
                                  color: Palette.ink, weight: .semibold)
        let button = layout.button(String(localized: .Secrets.secretFlow), .secondary, width: stacked ? inner : inner * 0.45,
                                   compact: true, enabled: loadingFlowID == nil,
                                   leading: loadingFlowID == grant.grantID ? SecretGrantRow.spinner(size: 12, color: Palette.inkSoft) : nil,
                                   trailing: chevron, accessibilityLabel: String(localized: .Secrets.secretOpenFlow(flow: grant.flowID)), gap: 6) {
            openFlow(grant, secretName)
        }
        let textWidth = stacked || !offersActions ? inner : max(1, inner - button.size.width - 32)
        var lines = [layout.text(SecretPresentation.flowHolder(grant), .row, width: textWidth),
                     layout.text(SecretPresentation.flowGrantDetails(grant, now: now), .meta, Palette.inkSoft, width: textWidth)]
        if let coverage {
            lines.append(layout.text(coverage.text, .meta, Palette.inkSoft, width: textWidth).speaking(coverage.language))
        }
        if let state { lines.append(layout.text(state.words, .meta, state.color, width: textWidth)) }
        let copy = MenuBox.column(lines, gap: 3, width: textWidth)
        if stacked {
            return Self.stackedLine(copy, offersActions ? button : nil, face: nil, firstLine: SecretTypography.row.font(layout.category).lineHeight,
                                    width: width, padding: 12)
        }
        return Self.grantLine(copy, offersActions ? button : nil, face: nil, width: width, padding: 12)
    }

    /// Words and an action side by side, both centred on the row.
    static func grantLine(_ text: MenuBox, _ button: MenuBox?, face: MenuBox?, width: CGFloat, padding: CGFloat) -> MenuBox {
        let height = max(text.size.height, button?.size.height ?? 0, face?.size.height ?? 0)
        var pieces = [(text.modifyingSecretView { $0.tag = SecretInventoryActionRow.wordsTag },
                       CGPoint(x: 16 + (face == nil ? 0 : 42), y: (height - text.size.height) / 2 + padding))]
        if let button {
            pieces.append((button, CGPoint(x: width - 16 - button.size.width, y: (height - button.size.height) / 2 + padding)))
        }
        if let face { pieces.insert((face, CGPoint(x: 16, y: (height - face.size.height) / 2 + padding)), at: 0) }
        return .positioned(pieces, width: width, height: height + 2 * padding)
    }

    /// The row at accessibility text sizes: the face beside the first line,
    /// the words over the rest of the width, and the action on its own line
    /// under the words, so neither the words nor the action's label is
    /// squeezed into a narrow column. `firstLine` is the height of the
    /// words' first line.
    static func stackedLine(_ text: MenuBox, _ button: MenuBox?, face: MenuBox?, firstLine: CGFloat,
                            width: CGFloat, padding: CGFloat) -> MenuBox {
        let faceHeight = face?.size.height ?? 0
        let x: CGFloat = 16 + (face == nil ? 0 : 42)
        let textTop = max(0, (faceHeight - firstLine) / 2)
        let faceTop = max(0, (firstLine - faceHeight) / 2)
        var pieces = [(text.modifyingSecretView { $0.tag = SecretInventoryActionRow.wordsTag }, CGPoint(x: x, y: textTop + padding))]
        var bottom = textTop + text.size.height
        if let button {
            pieces.append((button, CGPoint(x: x, y: bottom + 10 + padding)))
            bottom += 10 + button.size.height
        }
        if let face {
            pieces.insert((face, CGPoint(x: 16, y: faceTop + padding)), at: 0)
            bottom = max(bottom, faceTop + faceHeight)
        }
        return .positioned(pieces, width: width, height: bottom + 2 * padding)
    }
}

/// One grant: who holds it, how long it lasts and when it was last used.
@MainActor
struct SecretGrantRow {
    private typealias Palette = AgentPagePalette.UIColors
    /// Nil for an automation, whose words the row gets instead.
    let grant: SecretGrantSummary?
    let agent: SecretUseAgent?
    let isRevoking: Bool
    let revoke: () -> Void
    /// The holder and the details line, where they aren't the grant's own.
    var holder: String? = nil
    var details: String? = nil
    var scopeLines: [String] = []
    /// A fleet permission's state, drawn as the last line in its colour.
    var stateLine: (words: String, color: UIColor)? = nil
    var coverage: PermissionText? = nil
    /// False for a permission already being removed, which has no Revoke.
    var offersRevoke = true

    var accessibilityLabel: String { holder ?? grant.map { SecretPresentation.holder($0, agent: agent) } ?? "" }

    func box(width: CGFloat, category: UIContentSizeCategory, now: Date, verticalPadding: CGFloat = 12,
             directory: AgentCreatureDirectory? = nil) -> MenuBox {
        let layout = SecretLayout(category: category)
        // At accessibility sizes the row stacks: Revoke goes under the words
        // and gets their width, so its label never breaks inside the word.
        let stacked = category.isAccessibilityCategory
        let faceWidth: CGFloat = agent == nil ? 0 : 42
        let wordsWidth = max(1, width - 32 - faceWidth)
        let button: MenuBox? = isRevoking ? MenuBox.line([Self.spinner(size: 12, color: Palette.inkSoft),
            layout.text(String(localized: .Secrets.permRevoking), .meta, Palette.inkSoft, width: max(1, width * 0.4 - 18))], gap: 6) :
            offersRevoke ? layout.button(String(localized: .Secrets.secretRevoke), .destructive, width: stacked ? wordsWidth : width * 0.42, compact: true,
                                         perform: revoke) : nil
        let inner = stacked ? wordsWidth : max(1, wordsWidth - (button.map { 31 + $0.size.width } ?? 0))
        var words = [layout.text(accessibilityLabel, .row, width: inner)]
        if let note = agent?.note { words.append(layout.text(note, .meta, Palette.inkSoft, width: inner)) }
        if let local = grant?.localUse { words.append(layout.text(local.line, .detail, width: inner)) }
        words += scopeLines.map { layout.text($0, .detail, width: inner) }
        let details = self.details ?? grant.map { SecretPresentation.grantDetails($0, now: now) } ?? ""
        words.append(layout.text(details, .meta, Palette.inkSoft, width: inner))
        if let coverage {
            words.append(layout.text(coverage.text, .meta, Palette.inkSoft, width: inner).speaking(coverage.language))
        }
        if let stateLine { words.append(layout.text(stateLine.words, .meta, stateLine.color, width: inner)) }
        let face = agent.map { self.face($0, directory: directory) }
        let text = MenuBox.column(words, gap: 3, width: inner)
        if stacked {
            return SecretListCards.stackedLine(text, button, face: face, firstLine: SecretTypography.row.font(category).lineHeight,
                                               width: width, padding: verticalPadding)
        }
        return SecretListCards.grantLine(text, button, face: face, width: width, padding: verticalPadding)
    }

    static func spinner(size: CGFloat, color: UIColor) -> MenuBox {
        MenuBox(size: CGSize(width: size, height: size)) {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.transform = CGAffineTransform(scaleX: size / 20, y: size / 20)
            spinner.color = color
            spinner.startAnimating()
            spinner.accessibilityElementsHidden = true
            return spinner
        }
    }

    private func face(_ agent: SecretUseAgent, directory: AgentCreatureDirectory?) -> MenuBox {
        MenuBox(size: CGSize(width: 30, height: 30)) {
            let view = UIImageView()
            if let creature = agent.asker.creature { view.image = creature }
            else {
                view.image = UIImage(systemName: "bubble.left.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
                view.tintColor = agent.asker.tint.accentColor
                view.backgroundColor = Palette.card
                view.layer.cornerRadius = 15
            }
            view.contentMode = agent.asker.creature == nil ? .center : .scaleAspectFit
            if let directory, case let .named(id)? = grant?.agentID {
                AgentCreatureImages.follow(view, agentID: id, in: directory) { view, image in
                    guard view.image !== image else { return }
                    view.image = image
                    view.contentMode = .scaleAspectFit
                    view.backgroundColor = .clear
                    view.layer.cornerRadius = 0
                }
            }
            view.accessibilityElementsHidden = true
            return view
        }
    }
}

@MainActor
final class SecretInventoryCards {
    enum ID: Hashable {
        case secret(name: String, incarnation: String)
        case ssh(String)
        /// A secret only other computers hold, by name.
        case elsewhere(String)
        /// A secret that another computer keeps alone.
        case kept(on: String, name: String, incarnation: String)
        /// What another computer reports for a secret of this name there.
        case reported(by: String, name: String)
        /// A password for a program of a computer whose own list isn't read here.
        case program(on: String, name: String)
    }

    private struct WeakCard { weak var view: SecretInventoryCardView? }
    private var mounted: [ID: WeakCard] = [:]

    func prune() { mounted = mounted.filter { $0.value.view != nil } }

    func box(for id: ID, rows: [MenuBox], width: CGFloat, watermark: Bool?, gap: CGFloat, padding: CGFloat) -> MenuBox {
        let plan = SecretInventoryCardPlan(rows: rows, width: width, watermark: watermark, gap: gap, padding: padding)
        mounted[id]?.view?.apply(plan)
        return MenuBox(size: plan.size) { [weak self] in
            if let existing = self?.mounted[id]?.view { return existing }
            let card = SecretInventoryCardView(plan)
            self?.mounted[id] = WeakCard(view: card)
            return card
        }.retainingView(for: id)
    }
}

@MainActor
private struct SecretInventoryCardPlan {
    struct Row {
        let box: MenuBox
        let frame: CGRect
        let identity: AnyHashable?
    }
    let size: CGSize
    let watermark: Bool?
    let rows: [Row]

    init(rows: [MenuBox], width: CGFloat, watermark: Bool?, gap: CGFloat, padding: CGFloat) {
        var y = padding
        self.rows = rows.enumerated().map { index, box in
            if index > 0 { y += gap }
            defer { y += box.size.height }
            return Row(box: box, frame: CGRect(origin: CGPoint(x: 0, y: y), size: box.size), identity: box.viewIdentity)
        }
        size = CGSize(width: width, height: y + padding)
        self.watermark = watermark
    }
}

/// A card that remains attached while the same credential is on screen. The
/// paper and its border never own the action views, even when the border changes.
private final class SecretInventoryCardView: UIView {
    private typealias Palette = AgentPagePalette.UIColors
    private let content = UIView()
    private let mark = UIImageView(image: UIImage(systemName: "key.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 120, weight: .regular)))
    private var backdrop: PaperSurface?
    private var watermark: Bool?
    private var actions: [AnyHashable: [SecretInventoryActionRow]] = [:]

    init(_ plan: SecretInventoryCardPlan) {
        super.init(frame: .zero)
        addSubview(content)
        accessibilityElements = [content]
        mark.contentMode = .scaleAspectFit
        mark.bounds.size = mark.image?.size ?? .zero
        mark.transform = CGAffineTransform(rotationAngle: -.pi / 6)
        mark.accessibilityElementsHidden = true
        mark.isUserInteractionEnabled = false
        content.addSubview(mark)
        apply(plan)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ plan: SecretInventoryCardPlan) {
        if backdrop == nil || watermark != plan.watermark {
            watermark = plan.watermark
            backdrop?.removeFromSuperview()
            let edge: PaperBorder = watermark == false ? .init(width: 0.75, color: Palette.amberLine) : .hairline
            let surface = PaperSurface(style: .warm(radius: 22, border: edge))
            surface.isUserInteractionEnabled = false
            surface.accessibilityElementsHidden = true
            insertSubview(surface, belowSubview: content)
            backdrop = surface
            content.layer.cornerCurve = .continuous
            content.layer.cornerRadius = watermark == nil ? 0 : 22
            content.clipsToBounds = watermark != nil
            mark.isHidden = watermark == nil
            mark.tintColor = Palette.amber.withAlphaComponent(watermark == true ? 0.05 : 0.12)
        }
        var remaining = actions
        actions.removeAll(keepingCapacity: true)
        let rows = plan.rows.map { row -> UIView in
            let view: UIView
            if let id = row.identity {
                let retained = remaining[id]?.first ?? SecretInventoryActionRow()
                if remaining[id]?.isEmpty == false { remaining[id]?.removeFirst() }
                retained.update(from: row.box.make())
                actions[id, default: []].append(retained)
                view = retained
            } else { view = row.box.make() }
            view.frame = row.frame
            return view
        }
        let remains = Set(rows.map(ObjectIdentifier.init))
        for child in content.subviews where child !== mark && !remains.contains(ObjectIdentifier(child)) {
            child.removeFromSuperview()
        }
        for row in rows where row.superview !== content { content.addSubview(row) }
        content.accessibilityElements = rows
        let frame = CGRect(origin: .zero, size: plan.size)
        backdrop?.frame = frame
        content.frame = frame
        mark.center = CGPoint(x: frame.width - mark.bounds.width / 2 + 22, y: frame.height - mark.bounds.height / 2 + 26)
    }
}

/// Keep the row, its text views and its action attached while its measured
/// appearance changes. The current rendering supplies the action's binding.
private final class SecretInventoryActionRow: UIView {
    static let wordsTag = 1
    private var buttons: [SecretActionButton] = []
    private var words: UIView?

    func update(from prototype: UIView) {
        let order = prototype.accessibilityElements ?? prototype.subviews
        var installed: [ObjectIdentifier: UIView] = [:]
        var spare = buttons
        buttons = []
        let children = prototype.subviews.map { child -> UIView in
            let view: UIView
            if let next = child as? SecretActionButton {
                if let index = spare.firstIndex(where: { $0.actionID == next.actionID }) {
                    let button = spare.remove(at: index)
                    button.update(from: next)
                    buttons.append(button)
                    view = button
                } else {
                    buttons.append(next)
                    view = next
                }
            } else if child.tag == Self.wordsTag {
                if let words { updateWords(words, from: child, installed: &installed); view = words }
                else {
                    words = child
                    for label in child.subviews { installed[ObjectIdentifier(label)] = label }
                    view = child
                }
            } else { view = child }
            view.frame = child.frame
            installed[ObjectIdentifier(child)] = view
            return view
        }
        for button in spare {
            button.isEnabled = false
            button.setPress(nil)
        }
        let retained = Set(children.map(ObjectIdentifier.init))
        for view in subviews where !retained.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for view in children where view.superview !== self { addSubview(view) }
        accessibilityElements = order.compactMap { ($0 as? UIView).flatMap { installed[ObjectIdentifier($0)] } }
    }

    private func updateWords(_ current: UIView, from template: UIView, installed: inout [ObjectIdentifier: UIView]) {
        let previous = current.subviews
        var labels: [UIView] = []
        for (index, next) in template.subviews.enumerated() {
            let old = index < previous.count ? previous[index] : nil
            let view: UIView
            if let label = old as? UILabel, let words = next as? UILabel {
                label.font = words.font
                label.textColor = words.textColor
                if let text = words.attributedText { label.attributedText = text }
                else { label.text = words.text }
                label.numberOfLines = words.numberOfLines
                label.lineBreakMode = words.lineBreakMode
                label.lineBreakStrategy = words.lineBreakStrategy
                label.textAlignment = words.textAlignment
                label.accessibilityTraits = words.accessibilityTraits
                view = label
            } else { view = next }
            view.frame = next.frame
            installed[ObjectIdentifier(next)] = view
            labels.append(view)
        }
        let retained = Set(labels.map(ObjectIdentifier.init))
        for view in previous where !retained.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for view in labels where view.superview !== current { current.addSubview(view) }
        current.accessibilityElements = labels
    }
}
