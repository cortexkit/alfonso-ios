import SignedKit
import UIKit

/// The page of a request whose yes is a signature. **Nothing here comes from the card's own words,** because nobody has signed them: the
/// sentences are made of what is signed. Only what a computer says about its settings and who changed them stands here as well.
extension ApprovalPageView {
    /// What is signed, and how long it lasts. The answers follow in `signedAnswers`.
    func signedBlocks(_ page: Rules.Page, _ words: ApprovalWords.Page) -> [Block] {
        guard let signed = page.signed, let said = words.signed else { return [] }
        var blocks: [Block] = switch signed.facts {
        case let .permission(permission): permissionBlocks([permission], said)
        case let .permissions(permissions): permissionBlocks(permissions, said)
        case let .settings(settings): said.settings.map { settingsBlocks(signed, settings, $0) } ?? []
        case let .secretUse(use): useBlocks(page, signed, use, said)
        case let .install(install): installBlocks(install, said)
        case let .vaultAccess(access): said.vault.map { [accessBlock(access, $0)] } ?? []
        case .recoveryTransfer: said.transfer.map { [transferBlock($0)] } ?? []
        case nil: []
        }
        blocks += lengthBlocks(signed, said, page)
        if let itself = signed.saysItself, let words = said.install { blocks += ownWordsBlocks(itself, words) }
        return blocks
    }

    // MARK: Permissions

    func permissionBlocks(_ permissions: [SignedCard.Permission], _ words: ApprovalWords.Signed) -> [Block] {
        let count = permissions.reduce(0) { $0 + $1.rows.count }
        var before = 0
        return zip(permissions, words.permissions).enumerated().map { index, pair in
            let (permission, said) = pair
            let rows = zip(permission.rows, said.rows).map { PermissionRow($0, $1, plain: plain) }
            let ends = [(said.computers, "desktopcomputer"), (said.lasts, "clock"), (said.replaces, "arrow.uturn.backward")]
                .compactMap { sentence, symbol in sentence.map { (plain($0), symbol) } }
            let first = before + 1
            before += rows.count
            return Block(id: "permission-\(index)", says: ["\(first)/\(count)"] + rows.flatMap(\.says) + ends.map(\.0)) { [unowned self] in
                var views = rows.enumerated().map { permissionRow($1, position: count > 1 ? "\(first + $0)/\(count)" : nil) }
                if !ends.isEmpty { views.append(ApprovalUI.column(ends.map { AskPageUI.caption($0, symbol: $1, font: valueFont, color: Palette.inkSoft) }, gap: 6)) }
                return AskPageCard(AskPageColumn(divided(views, gap: 14)), radius: 18, inset: 16)
            }
        }
    }

    /// One who may do something with one thing, as the page draws it.
    private struct PermissionRow {
        struct Fact {
            let label: String
            let values: [String]
            /// An id, an address or the like, which can break anywhere and never gets a hyphen.
            var isExact = false
        }

        let holder: String
        let holderID: String?
        let creature: String?
        let symbol: String
        let facts: [Fact]
        let notes: [String]

        var says: [String] { [holder, holderID ?? "", creature ?? ""] + facts.flatMap { [$0.label] + $0.values } + notes }

        init(_ row: SignedCard.Row, _ said: ApprovalWords.PermissionRow, plain: (SharedSentence) -> String) {
            func apart(_ name: SignedCard.Named) -> String? { name.needsID || name.name == nil ? name.id : nil }
            holder = plain(said.holder)
            (holderID, creature, symbol) = switch row.holder {
            case let .fonso(name, _): (apart(name), name.id, "person")
            case let .project(name): (apart(name), nil, "folder")
            // Whoever makes a plugin gives it its name, so its exact id always stands here.
            case let .package(name): (name.id, nil, "shippingbox")
            case .computer: (nil, nil, "desktopcomputer")
            case let .automation(flow): (flow.installID, nil, "arrow.triangle.2.circlepath")
            }
            var facts: [Fact] = [], notes: [String] = []
            let subject = row.subject.name, isItsName = row.subject.kind == .secret && subject.name == nil
            let called = isItsName ? subject.id : subject.name ?? said.unnamed.map(plain)
            let id = row.subject.kind == .package ? subject.id : apart(subject)
            facts.append(.init(label: plain(said.subject), values: [called].compactMap { $0 }, isExact: isItsName))
            if !isItsName, let id, id != subject.name { facts.append(.init(label: "", values: [id], isExact: true)) }
            if let what = row.resource, let label = said.resource {
                facts.append(.init(label: plain(label), values: [what.label], isExact: what.label == what.key))
                // The label is the guard's word, and the key is what counts.
                if what.label != what.key { facts.append(.init(label: "", values: [what.key], isExact: true)) }
            }
            for (index, (ability, effect)) in zip(row.abilities, said.effects).enumerated() {
                let label = plain(effect)
                let name = (said.abilities.indices.contains(index) ? said.abilities[index] : nil).map(plain) ?? ability.label
                if let last = facts.last, last.label == label, !last.isExact { facts[facts.count - 1] = .init(label: label, values: last.values + [name]) }
                else { facts.append(.init(label: label, values: [name])) }
            }
            if let place = row.subject.destination, let label = said.destination {
                facts.append(.init(label: plain(label.title), values: ApprovalPageView.places(place), isExact: true))
                notes += [label.keyPlace].compactMap { $0.map(plain) }
            }
            notes += [said.methods, said.signsIn].compactMap { $0.map(plain) }
            (self.facts, self.notes) = (facts, notes)
        }
    }

    /// Every place whole, with its port: it's a part of what is allowed.
    static func places(_ destination: SignedCard.Destination) -> [String] {
        switch destination {
        case let .key(rules, _): rules.map(\.text)
        case let .login(origins): origins
        case let .sudo(users, _): users
        }
    }

    private func permissionRow(_ row: PermissionRow, position: String?) -> UIView {
        let name = ApprovalUI.text(row.holder, UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.option, compatibleWith: traitCollection))
        name.accessibilityTraits.insert(.header)
        let title = position.map { AskPageLine(body: name, trailing: ApprovalUI.text($0, noteFont, Palette.inkSoft), gap: 10, topAligned: true) } ?? name
        var lines: [UIView] = [faced(title, creature: row.creature, symbol: row.symbol, font: name.font)]
        if let id = row.holderID { lines.append(exact(id)) }
        lines += row.facts.map { field($0.label, $0.values, isExact: $0.isExact) }
        lines += row.notes.map { ApprovalUI.text($0, noteFont, Palette.inkSoft) }
        return ApprovalUI.column(lines, gap: 8)
    }

    /// The label beside its values, or above them in large letters.
    private func field(_ label: String, _ values: [String], isExact: Bool) -> UIView {
        let content = ApprovalUI.column(values.map { isExact ? exact($0) : ApprovalUI.selectable(VisibleCodes.display($0), valueFont) }, gap: 4)
        guard !label.isEmpty else { return content }
        let caption = ApprovalUI.text(label, noteFont, Palette.inkSoft)
        guard !values.isEmpty else { return caption }
        let width: CGFloat = 102, isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        // A word that doesn't fit in the narrow column would be cut in the middle, as it happens in other languages.
        let widest = label.split(separator: " ").map { (String($0) as NSString).size(withAttributes: [.font: caption.font as Any]).width }.max() ?? 0
        if isLarge || widest > width { return ApprovalUI.column([caption, content], gap: 3) }
        let height = caption.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return AskPageLine(leading: AskPageFixedView(caption, width: width, height: height), body: content, gap: 8, topAligned: true, naturalBody: false)
    }

    /// An id, a path or an address, letter by letter: it breaks anywhere and never gets a hyphen that isn't in it.
    func exact(_ value: String, color: UIColor = Palette.inkSoft, isMarked: Bool = false) -> UIView {
        // The rules have already put codes into some values, and a second pass would change those.
        ApprovalLiteralText(exact: isMarked ? value : VisibleCodes.display(value), font: ApprovalUI.scaledFont(.footnote, traitCollection, monospaced: true),
                            ink: color)
    }

    /// Whatever is about a Fonso shows its face, and everything else a small sign.
    func faced(_ content: UIView, creature: String?, symbol: String, font: UIFont) -> UIView {
        let side = max(24, ceil(font.lineHeight))
        if let creature, let image = directory.entry(agentID: creature)?.creature {
            return ApprovalIconRow(CreatureImageView(side: side, shape: .circle, image: image), content: content, width: side, gap: 8, iconHeight: side)
        }
        let sign = AskPageUI.symbol(symbol, font: valueFont, color: Palette.inkSoft)
        return ApprovalIconRow(sign, content: content, width: side, gap: 8, iconHeight: ceil(font.lineHeight))
    }

    private func divided(_ views: [UIView], gap: CGFloat) -> [AskPageColumn.Row] {
        views.enumerated().flatMap { index, view -> [AskPageColumn.Row] in
            guard index > 0 else { return [.init(view: view)] }
            let rule = UIView()
            rule.backgroundColor = Palette.hairline
            return [.init(view: AskPageFixedView(rule, height: 0.5), before: gap), .init(view: view, before: gap)]
        }
    }

    // MARK: A recovery key

    private func transferBlock(_ words: ApprovalWords.RecoveryTransfer) -> Block {
        let title = plain(words.title), rows = words.rows.map { (plain($0.title), $0.line.map(plain) ?? "") }
        return Block(id: "transfer", says: [title] + rows.flatMap { [$0, $1] }) { [unowned self] in
            ApprovalUI.block(title, rows.map { field($0, [$1], isExact: false) }, gap: 12)
        }
    }

    // MARK: How long

    private func lengthBlocks(_ signed: Rules.Signed, _ words: ApprovalWords.Signed, _ page: Rules.Page) -> [Block] {
        var blocks: [Block] = []
        let isOpen = page.state.isOpen, version = page.version
        // A single length stands with its permission already.
        let alone = signed.lengths.count == 1 && !words.permissions.contains { $0.lasts != nil } ? words.lengths.first ?? nil : nil
        // After the answer there's nothing left to choose, and the length that stood here isn't always the one that was given elsewhere.
        let rows = signed.lengths.count > 1 && !page.state.isSettled ? zip(signed.lengths, words.lengths).map { ($0.id, $1.map(plain) ?? "", $0.id == signed.length) } : []
        let facts = [alone.map { (plain($0), "clock") }].compactMap { $0 } + words.covers.map { (plain($0), "person.2") }
            + [words.reach.map { (plain($0), "desktopcomputer") }].compactMap { $0 }
        let title = rows.isEmpty ? nil : words.lengthsTitle.map(plain)
        if !rows.isEmpty || !facts.isEmpty {
            blocks.append(Block(id: "lengths", says: [title ?? "", "\(isOpen) \(version)"] + rows.map { "\($0) \($1) \($2)" } + facts.map(\.0)) { [unowned self] in
                let choices = rows.map { id, name, isOn in
                    tickRow(name, isOn: isOn, isRound: true, enabled: isOpen) { [weak self] in self?.actions.tell(.length(version: version, length: id)) }
                }
                let lines = facts.map { AskPageUI.caption($0, symbol: $1, font: valueFont, color: Palette.inkSoft) }
                return ApprovalUI.block(title, (choices.isEmpty ? [] : [ApprovalUI.column(choices, gap: 0)]) + lines, gap: 8)
            })
        }
        if let far = words.lastsLong {
            let title = plain(far.title), line = far.line.map(plain)
            blocks.append(Block(id: "lasts-long", says: [title, line ?? ""]) {
                ApprovalUI.header([AskPageUI.caption(title, symbol: "exclamationmark.triangle", font: AskPageFonts.option, color: Palette.amber)]
                    + (line.map { [ApprovalUI.text($0)] } ?? []))
            })
        }
        return blocks
    }

    // MARK: The answers

    /// The yes, or why there's none, and the no.
    func signedAnswers(_ page: Rules.Page, _ signed: Rules.Signed, _ words: ApprovalWords.Page) -> [Block] {
        guard let said = words.signed else { return [] }
        let reasons = said.noYes.map(plain), note = said.settings?.noNote.map(plain)
        let yes = said.shows(signed.facts) ? signed.yes.flatMap { yes in said.yes.map { (yes, plain($0)) } } : nil
        let noes = zip(page.options, words.options).filter { !$0.0.allows }.map { ($0.0, optionTitle($0.0, $0.1)) }
        let settings = said.openSettings.map(plain), version = page.version, isOpen = page.state.isOpen
        let isWorking = signed.noYes?.isWorking == true
        guard yes != nil || !noes.isEmpty || !reasons.isEmpty else { return [] }
        let says = reasons + ["|", note ?? "", yes.map { "\($0.0.choice.id) \($0.0.things) \($0.0.isArmed) \($0.1)" } ?? "", settings ?? "", "\(version) \(isOpen) \(isWorking)"]
            + noes.map { "\($0.0.id) \($0.1.says) \($0.0.isArmed) \($0.0.isReady)" }
        return [Block(id: "answers", says: says) { [unowned self] in
            var rows: [UIView] = reasons.map {
                isWorking ? ApprovalUI.padded(ApprovalUI.progress($0), horizontally: 4) : ApprovalUI.padded(ApprovalUI.text($0, AskPageFonts.body, Palette.inkSoft), horizontally: 4)
            }
            if let settings {
                rows.append(ApprovalUI.capsule(settings, symbol: "gear", traits: traitCollection) { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) })
            }
            if let note { rows.append(ApprovalUI.padded(ApprovalUI.text(note, AskPageFonts.body, Palette.inkSoft), horizontally: 4)) }
            if let (yes, title) = yes {
                rows.append(ApprovalUI.capsule(title, symbol: ownerCheck.symbol, traits: traitCollection, kind: yes.isArmed ? .secondary : .primary,
                                               enabled: isOpen, armed: yes.isArmed, longLabel: true) { [weak self] in
                    self?.actions.tell(.allow(version: version, length: yes.choice.id, things: yes.things))
                })
            }
            for (offer, title) in noes {
                let tap = Rules.Tap(version: version, choices: page.choices, option: offer.id)
                let button = ApprovalUI.capsule(title.string, symbol: "xmark.circle", traits: traitCollection, kind: yes == nil ? .primary : .secondary,
                                               enabled: isOpen && offer.isReady, armed: offer.isArmed) { [weak self] in self?.actions.tell(.tap(tap)) }
                rows.append(title.speaking(button))
            }
            return ApprovalUI.column(rows)
        }]
    }
}

private extension ApprovalMachine.NoYes {
    /// It's only not known yet, so a spinner stands beside the words.
    var isWorking: Bool {
        switch self {
        case .notReadYet, .notHere(why: .preparing): true
        default: false
        }
    }
}

private extension ApprovalWords.Signed {
    /// Whether all of what would be signed has its words. The rules see to that, and here it is a second lock: there's no yes above
    /// something that the page can't show.
    func shows(_ facts: SignedCard.Facts?) -> Bool {
        switch facts {
        case nil: false
        case .permission: permissions.count == 1
        case let .permissions(all): permissions.count == all.count
        case .settings: settings != nil
        case .secretUse: true
        case .install: install != nil
        case .vaultAccess: vault != nil
        case .recoveryTransfer: transfer.map { !$0.rows.isEmpty && $0.rows.allSatisfy { $0.line != nil } } ?? false
        }
    }
}
