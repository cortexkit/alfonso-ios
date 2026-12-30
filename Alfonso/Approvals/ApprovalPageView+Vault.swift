import SignedKit
import UIKit

/// The pages of what a Fonso wants to use, of an automation to install and of a program that wants into the vault. All of it is signed, except
/// what an automation says about itself, which stands below a heading of its own.
extension ApprovalPageView {
    // MARK: What a Fonso wants to use

    func useBlocks(_ page: Rules.Page, _ signed: Rules.Signed, _ use: SignedCard.SecretUse, _ words: ApprovalWords.Signed) -> [Block] {
        // A box says that a yes would allow it. Where there can only be a no, it would promise something.
        var blocks = zip(use.requests, words.requests).enumerated().map { index, pair in
            useBlock(pair.0, pair.1, at: index, signed.things.indices.contains(index) ? signed.things[index] : nil, page)
        }
        // The Fonso's own words, so each stands below a heading that says whose they are.
        for (index, (request, said)) in zip(use.requests, words.requests).enumerated() {
            let (purpose, expects): (String, String)
            switch request.says?.wants {
            case let .sudo(_, _, _, _, _, why, result, _), let .program(_, _, _, _, _, _, _, why, result, _): (purpose, expects) = (why, result)
            case .secret, .ssh, nil: continue
            }
            for (id, title, text) in [("why", said.why, purpose), ("expects", said.expects, expects)] where !text.allSatisfy(\.isWhitespace) {
                let title = title.map(plain)
                blocks.append(Block(id: "\(id)-\(index)", says: [title ?? "", text]) { ApprovalUI.block(title, [ApprovalUI.selectable(VisibleCodes.display(text))]) })
            }
        }
        return blocks
    }

    private func useBlock(_ request: SignedCard.Request, _ words: ApprovalWords.Request, at index: Int, _ thing: Rules.Switch?, _ page: Rules.Page) -> Block {
        let note = words.switch.map(plain), unreadable = words.unreadable.map(plain)
        var name = unreadable ?? "", lines: [VaultLine] = []
        if let says = request.says {
            switch says.wants {
            case let .secret(secret, _, goesTo):
                name = secret
                if let destination = words.destination { lines += self.lines(of: goesTo, destination) }
            case let .sudo(secret, _, _, command, folder, _, _, _):
                name = secret
                lines += [.command(command), .exact(folder, "folder")] + (words.undoable.map { [.says(plain($0), "arrow.uturn.backward")] } ?? [])
            case let .program(secret, _, _, path, file, arguments, folder, _, _, _):
                // The question above names the password and the program. Without its labels there's no yes, and the path alone is left to read.
                name = words.program == nil ? secret : ""
                if let labels = words.program {
                    lines += [.labelled(plain(labels.path), [path])] + (file.map { [.labelled(plain(labels.file), [$0])] } ?? [])
                    lines += [.labelled(plain(labels.arguments), arguments), .labelled(plain(labels.folder), [folder]),
                              .labelled(plain(labels.computer), [plain(labels.computerName)], isExact: false)]
                } else {
                    lines.append(.exact(path, "terminal"))
                }
                lines += words.undoable.map { [.says(plain($0), "arrow.uturn.backward")] } ?? []
            case let .ssh(_, _, fingerprint, user, host, port, command, folder):
                name = "\(user)@\(host):\(port)"
                lines += [.command(command), .exact(folder, "folder"), .exact(fingerprint, "key")]
            }
        }
        lines += [(words.signsIn, "checkmark"), (words.askedFrom, "desktopcomputer")].compactMap { sentence, symbol in sentence.map { .says(plain($0), symbol) } }
        let version = page.version, id = thing?.canChange == true ? thing?.id : nil, isOn = thing?.isOn == true
        let shown = VisibleCodes.display(name), isUnreadable = unreadable != nil
        return Block(id: "use-\(index)", says: [name, note ?? "", "\(id ?? "") \(isOn) \(version) \(isUnreadable)"] + lines.map(\.says)) { [unowned self] in
            var rows: [UIView] = []
            if let id {
                rows.append(tickRow(shown, isOn: isOn, isRound: false, enabled: true) { [weak self] in
                    self?.actions.tell(.switch(version: version, thing: id, on: !isOn))
                })
            } else if !shown.isEmpty {
                rows.append(isUnreadable ? ApprovalUI.warning(shown) : named(shown, symbol: "key"))
            }
            if let note { rows.append(ApprovalUI.text(note, noteFont, Palette.inkSoft)) }
            return AskPageCard(ApprovalUI.column(rows + lines.map(view), gap: 8), radius: 18, inset: 16)
        }
    }

    // MARK: An automation

    func installBlocks(_ install: SignedCard.Install, _ words: ApprovalWords.Signed) -> [Block] {
        guard let said = words.install else { return [] }
        let about: [VaultLine] = [.says(plain(said.runsOn), "desktopcomputer"), .says(plain(said.version), "arrow.triangle.2.circlepath")]
        var blocks = [Block(id: "install", says: about.map(\.says)) { [unowned self] in ApprovalUI.block(nil, about.map(view), gap: 8) }]
        if let title = said.allows.map(plain), !install.permissions.isEmpty || !install.requests.isEmpty { blocks.append(headingBlock("allows", title)) }
        blocks += permissionBlocks(install.permissions.map(\.permission), words)
        blocks += zip(install.requests, said.requests).enumerated().map { index, pair in
            let (request, said) = pair
            var lines: [VaultLine] = [], name = "", symbol = "key"
            switch request.wants {
            case let .secret(value, _): name = value
            // Two saved keys can have the same name, and only the id says which one it is.
            case let .savedKey(value, id, _): (name, lines) = (value, [.exact(id, "number")])
            case let .connection(value, provider, _): (name, symbol, lines) = (value, "powerplug", [.exact(provider, "link")])
            }
            lines += self.lines(of: request.goesTo, said.destination)
            lines += (said.methods.map { [.says(plain($0), "line.3.horizontal.decrease")] } ?? []) + [.says(plain(said.lasts), "clock")]
            let kind = plain(said.subject), shown = VisibleCodes.display(name)
            return Block(id: "needs-\(index)", says: [name, kind, symbol] + lines.map(\.says)) { [unowned self] in
                AskPageCard(ApprovalUI.column([named(shown, note: kind, symbol: symbol)] + lines.map(view), gap: 8), radius: 18, inset: 16)
            }
        }
        return blocks
    }

    /// It's no reason for a yes, so it stands after all that is signed.
    func ownWordsBlocks(_ itself: Rules.SaysItself, _ words: ApprovalWords.Install, isOver: Bool) -> [Block] {
        var blocks: [Block] = []
        let title = itself.title.map(draw), warnings = itself.warnings.map(draw), facts = itself.facts.map { (draw($0.label), draw($0.value)) }
        if title?.string.isEmpty == false || !warnings.isEmpty || !facts.isEmpty {
            blocks.append(Block(id: "itself", says: [title?.says ?? "", "|"] + warnings.map(\.says) + ["|"] + facts.flatMap { [$0.says, $1.says] }) { [unowned self] in
                let heading = title.flatMap { $0.string.isEmpty ? nil : $0.speaking(ApprovalUI.selectable($0.string)) }
                return ApprovalUI.block(nil, (heading.map { [$0 as UIView] } ?? [])
                    + warnings.map { $0.speaking(ApprovalUI.warning($0.string)) } + facts.map(factRow))
            })
        }
        blocks += [("explanation", itself.explanation), ("changes", itself.changes), ("preview", itself.preview)].compactMap { id, one in one.map { labeledBlock("itself-\(id)", $0) } }
        if let comparison = itself.comparison, let said = words.comparison { blocks.append(comparisonBlock(comparison, said)) }
        if !itself.capabilities.isEmpty { blocks.append(factsBlock("capabilities", words.capabilities.map(plain), itself.capabilities)) }
        if let trial = itself.dryRun { blocks.append(trialBlock(trial, title: words.trial.map(plain))) }
        if let source = itself.source { blocks.append(sourceBlock(source, title: words.source, isFolded: isOver)) }
        guard !blocks.isEmpty, let heading = words.saysItself.map(plain) else { return blocks }
        return [headingBlock("says-itself", heading)] + blocks
    }

    // MARK: Access to the vault

    func accessBlock(_ access: SignedCard.VaultAccess, _ words: ApprovalWords.Vault) -> Block {
        var lines: [VaultLine] = words.grants.map { .says(plain($0), "key", isStrong: true) }
        if let asked = words.askedName { lines.append(.says(plain(asked), "powerplug")) }
        // The label is the plugin's own word for itself.
        if case let .takesIn(_, label?, _) = access.change, !label.allSatisfy(\.isWhitespace) { lines.append(.exact(label, "quote.opening")) }
        lines.append(.says(plain(words.lasts), "clock"))
        return Block(id: "access", says: lines.map(\.says)) { [unowned self] in ApprovalUI.block(nil, lines.map(view), gap: 8) }
    }

    // MARK: Lines

    /// A line below the name of what is wanted.
    private enum VaultLine {
        case says(String, String, isStrong: Bool = false)
        /// A path, an address or the like, letter by letter.
        case exact(String, String)
        case command(String)
        case places(title: String, [String])
        /// A label with what it names below it. An argument can be empty or end in a space, so each has a line of its own.
        case labelled(String, [String], isExact: Bool = true)

        var says: String {
            switch self {
            case let .says(text, symbol, isStrong): "\(symbol) \(isStrong) \(text)"
            case let .exact(text, symbol): "\(symbol) \(text)"
            case let .command(text): text
            case let .places(title, places): ([title] + places).joined(separator: "\n")
            case let .labelled(title, values, _): ([title] + values).joined(separator: "\n")
            }
        }
    }

    private func lines(of destination: SignedCard.Destination, _ words: ApprovalWords.Destination) -> [VaultLine] {
        [.places(title: plain(words.title), Self.places(destination))] + (words.keyPlace.map { [.says(plain($0), "lock")] } ?? [])
    }

    private func view(_ line: VaultLine) -> UIView {
        func beside(_ symbol: String, _ content: UIView) -> UIView {
            ApprovalIconRow(AskPageUI.symbol(symbol, font: valueFont, color: Palette.inkSoft), content: content, width: max(24, ceil(valueFont.lineHeight)), gap: 8,
                            iconHeight: ceil(valueFont.lineHeight))
        }
        switch line {
        case let .says(text, symbol, isStrong): return beside(symbol, ApprovalUI.text(text, valueFont, isStrong ? Palette.ink : Palette.inkSoft))
        case let .exact(text, symbol): return beside(symbol, exact(text))
        case let .command(text): return beside("terminal", exact(text, color: Palette.ink))
        case let .labelled(title, values, isExact):
            return ApprovalUI.column([ApprovalUI.text(title, noteFont, Palette.inkSoft)]
                + values.map { isExact ? exact($0, color: Palette.ink) : ApprovalUI.text($0, valueFont) }, gap: 2)
        case let .places(title, places): return beside("globe", ApprovalUI.column([ApprovalUI.text(title, valueFont, Palette.inkSoft)] + places.map { exact($0, color: Palette.ink) }, gap: 3))
        }
    }

    private func named(_ name: String, note: String? = nil, symbol: String) -> UIView {
        let title = ApprovalUI.text(name, UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.option, compatibleWith: traitCollection))
        title.accessibilityTraits.insert(.header)
        return faced(ApprovalUI.column([title] + (note.map { [ApprovalUI.text($0, noteFont, Palette.inkSoft)] } ?? []), gap: 2), creature: nil, symbol: symbol, font: title.font)
    }

    private func headingBlock(_ id: String, _ title: String) -> Block {
        Block(id: id, says: [title]) { ApprovalUI.padded(AskPageUI.section(title), horizontally: 2) }
    }
}
