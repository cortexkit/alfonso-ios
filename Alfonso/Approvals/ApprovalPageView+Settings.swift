import SignedKit
import UIKit

/// The changes of a computer's settings, those that loosen a protection first. The computer says them in words, and nobody has signed the
/// words. So the path and the raw values are one press away, for all of them at once, and stand in place of words where there are none.
///
/// Then everything else that a yes does: whatever this page left out would be allowed by nobody.
extension ApprovalPageView {
    func settingsBlocks(_ signed: Rules.Signed, _ settings: SignedCard.Settings, _ words: ApprovalWords.Settings) -> [Block] {
        var blocks = changeBlocks(signed.changes, settings, words)
        if let safety = words.safety {
            blocks.append(linesBlock("safety", plain(safety.first), [[.strong(plain(safety.second))]]))
        }
        if let one = settings.replaces {
            blocks.append(linesBlock("replaces", nil, [[words.replaces.map { .warning(plain($0)) }, .strong(moduleName(one.moduleID)),
                one.path.map { .exact($0) }, one.message.isEmpty ? nil : .small(own(one.message))].compactMap { $0 }]))
        }
        for (index, (policy, said)) in zip(settings.policies, words.policies).enumerated() {
            blocks.append(linesBlock("policy-\(index)", plain(said.title), policyLines(policy, said)))
        }
        if !settings.starts.isEmpty {
            blocks.append(linesBlock("programs", words.programsTitle.map(plain), zip(settings.starts, words.starts).map(startLines)))
        }
        if !settings.files.isEmpty {
            blocks.append(linesBlock("files", words.filesTitle.map(plain), zip(settings.files, words.files).map { file, said in
                [.text(plain(said.first)), .small(plain(said.second)), .exact("\(file.folder)/\(file.file)")]
            }))
        }
        if !settings.projects.isEmpty {
            blocks.append(linesBlock("projects", words.projectsTitle.map(plain), [settings.projects.map { .text(projectName($0)) }]))
        }
        if let effect = settings.effect {
            var lines: [[Line]] = words.effects.isEmpty ? [] : [words.effects.map { .text(plain($0)) }]
            lines += zip(effect.modules, words.modules).map { module, said in
                [.strong(plain(said.first))] + said.second.map { .text(plain($0)) } + module.held.map { .exact($0) }
                    + (module.explanation.isEmpty ? [] : [.small(own(module.explanation))])
            }
            lines += zip(effect.programs, words.rollback).map { program, said in
                [.strong(plain(said.title)), .small(own(program.input)), change(said.approvedThen, said.onDiskNow)]
            }
            if !lines.isEmpty { blocks.append(linesBlock("effects", words.effectsTitle.map(plain), lines)) }
        }
        if !settings.notShown.isEmpty {
            blocks.append(linesBlock("not-shown", words.notShown.map(plain), [settings.notShown.map { .warning(own($0)) }]))
        }
        return blocks
    }

    // MARK: The changes

    /// Neighbouring changes of one module stand in one card below its name.
    private func changeBlocks(_ rows: [Rules.ChangeRow], _ settings: SignedCard.Settings, _ words: ApprovalWords.Settings) -> [Block] {
        func signed(_ row: Rules.ChangeRow) -> SignedCard.Change? { settings.changes.indices.contains(Int(row.change)) ? settings.changes[Int(row.change)] : nil }
        let isExact = expanded.contains("exact")
        var modules: [(id: String, name: String, changes: [ChangeLines])] = []
        for (row, said) in zip(rows, words.changes) {
            guard let change = signed(row) else { continue }
            let name = row.words.map { $0.module.written } ?? said.module.map(plain) ?? moduleName(change.moduleID)
            let lines = ChangeLines(row: row, change: change, said: said, project: change.projectID.map(projectName), isExact: isExact || row.words == nil,
                                    plain: plain, face: { [directory] in directory.entry(agentID: $0) != nil }, values: { self.change($0, $1) })
            if modules.last?.id == change.moduleID, modules.last?.name == name { modules[modules.count - 1].changes.append(lines) }
            else { modules.append((change.moduleID, name, [lines])) }
        }
        var blocks = modules.enumerated().map { index, module in
            Block(id: "changes-\(index)", says: [module.name] + module.changes.flatMap(\.says)) { [unowned self] in
                ApprovalUI.block(module.name, module.changes.map(changeView), gap: 16)
            }
        }
        if rows.contains(where: { $0.words != nil }), let exact = words.exact {
            let title = plain(exact)
            blocks.append(Block(id: "exact", says: [title, "\(isExact)"]) { [unowned self] in
                AskPageColumn([.init(view: ApprovalUI.capsule(title, symbol: isExact ? "chevron.up" : "chevron.down", traits: traitCollection, compact: true) { [weak self] in
                    self?.keep("exact", open: !isExact)
                    self?.refresh()
                }, fillsWidth: false)])
            })
        }
        return blocks
    }

    /// One change: in the computer's words, letter by letter, or both.
    private struct ChangeLines {
        struct Author { let agent: String?; let line: String; let wrote: String? }

        let title: [Line]
        let authors: [Author]
        let others: String?

        var says: [String] { title.map(\.says) + authors.flatMap { [$0.agent ?? "", $0.line, $0.wrote ?? ""] } + [others ?? ""] }

        init(row: Rules.ChangeRow, change: SignedCard.Change, said: ApprovalWords.Change, project: String?, isExact: Bool,
             plain: (SharedSentence) -> String, face: (String) -> Bool, values: (ApprovalWords.Value, ApprovalWords.Value) -> Line) {
            var lines: [Line] = []
            if let words = row.words {
                lines += [.strong(said.title.map(plain) ?? words.title.written),
                          .change(said.from.map(plain) ?? words.from.written, said.to.map(plain) ?? words.to.written, isExact: false)]
            }
            if isExact {
                lines.append(.exact(change.path))
                if let pair = said.values { lines.append(values(pair.first, pair.second)) }
                if let pair = said.sources { lines.append(.small("\(plain(pair.first)) → \(plain(pair.second))")) }
                if let applies = said.applies { lines.append(.small(plain(applies))) }
            }
            if let project { lines.append(.project(project)) }
            if row.loosens, let loosens = said.loosens { lines.append(.warning(plain(loosens))) }
            title = lines
            let by = row.changedBy?.authors ?? []
            authors = zip(by, said.changedBy?.authors ?? []).map { author, words in
                let agent: String? = switch author.who {
                case let .fonso(fonso), let .worker(fonso, _): face(fonso.id) ? fonso.id : nil
                case .quickSession, .program, .notNamed: nil
                }
                return Author(agent: agent, line: plain(words.line), wrote: words.wrote.map(plain))
            }
            others = said.changedBy?.others.map(plain)
        }
    }

    private func changeView(_ change: ChangeLines) -> UIView {
        var views = change.title.map(view)
        // Whom to ask about it. Nobody has signed this, so it stands below the values and never decides anything.
        views += change.authors.map { author in
            let line = ApprovalUI.column([ApprovalUI.text(author.line, valueFont)] + (author.wrote.map { [ApprovalUI.text($0, noteFont, Palette.inkSoft)] } ?? []), gap: 2)
            return faced(line, creature: author.agent, symbol: "person", font: valueFont)
        }
        if let others = change.others { views.append(ApprovalUI.text(others, noteFont, Palette.inkSoft)) }
        return ApprovalUI.column(views, gap: 6)
    }

    // MARK: Lines

    enum Line {
        case strong(String), text(String), small(String), warning(String)
        /// A path, an id or a program: letter by letter.
        case exact(String)
        /// The same for a value in which the rules have put codes already.
        case marked(String)
        case project(String)
        case change(String, String, isExact: Bool)

        var says: String { "\(self)" }
    }

    private func view(_ line: Line) -> UIView {
        switch line {
        case let .strong(text): ApprovalUI.text(text, UIFontMetrics(forTextStyle: .body).scaledFont(for: AskPageFonts.option, compatibleWith: traitCollection))
        case let .text(text): ApprovalUI.selectable(text, valueFont)
        case let .small(text): ApprovalUI.selectable(text, noteFont, Palette.inkSoft)
        case let .warning(text): AskPageUI.caption(text, symbol: "exclamationmark.triangle", font: valueFont, color: Palette.amber)
        case let .exact(text): exact(text)
        case let .marked(text): exact(text, isMarked: true)
        case let .project(text): AskPageUI.caption(text, symbol: "folder", font: noteFont, color: Palette.inkSoft)
        case let .change(from, to, isExact):
            // A long or many-lined value beside another one can't be compared.
            if from.count + to.count > 60 || from.contains("\n") || to.contains("\n") {
                ApprovalUI.column([from, to].enumerated().map { index, value in
                    AskPageCard(isExact ? exact(value, color: Palette.ink, isMarked: true) : ApprovalUI.selectable(value, valueFont), radius: 10,
                                fill: index == 0 ? Palette.card : Palette.paper, inset: 10)
                }, gap: 6)
            } else { ApprovalUI.selectable("\(from) → \(to)", isExact ? ApprovalUI.scaledFont(.footnote, traitCollection, monospaced: true) : valueFont) }
        }
    }

    private func linesBlock(_ id: String, _ title: String?, _ groups: [[Line]]) -> Block {
        Block(id: id, says: [title ?? ""] + groups.flatMap { $0.map(\.says) + ["|"] }) { [unowned self] in
            ApprovalUI.block(title, groups.map { ApprovalUI.column($0.map(view), gap: 4) }, gap: 14)
        }
    }

    private func said(_ value: ApprovalWords.Value) -> (text: String, isOwn: Bool) {
        switch value {
        case let .app(sentence): (plain(sentence), false)
        case let .own(text): (text, true)
        }
    }

    private func change(_ from: ApprovalWords.Value, _ to: ApprovalWords.Value) -> Line {
        let (from, to) = (said(from), said(to))
        return .change(from.text, to.text, isExact: from.isOwn || to.isOwn)
    }

    private func value(_ value: ApprovalWords.Value) -> Line {
        let said = said(value)
        return said.isOwn ? .marked(said.text) : .text(said.text)
    }

    private func policyLines(_ policy: SignedCard.Policy, _ words: ApprovalWords.Policy) -> [[Line]] {
        let (entries, reason): ([SignedCard.Entry], String?) = switch policy {
        case let .declaration(_, entries, _, _, reason): (entries, reason)
        case let .ownSettings(entries, reason): (entries ?? [], reason)
        case let .reviewedProgram(_, _, _, reason): ([], reason)
        case .layerFile: ([], nil)
        }
        var groups: [[Line]] = words.note.map { [[.text(plain($0))]] } ?? []
        groups += zip(entries, words.entries).map { entry, said in
            var lines: [Line] = [.exact(entry.path.joined(separator: "."))]
            if let before = said.before, let after = said.after { lines.append(change(before, after)) } else {
                if let title = said.title { lines.append(.small(plain(title))) }
                if let one = said.before ?? said.after { lines.append(value(one)) }
            }
            return lines
        }
        if let programs = words.programs { groups.append([change(programs.first, programs.second)]) }
        if let reason, !reason.isEmpty { groups.append([.small(own(reason))]) }
        return groups
    }

    private func startLines(_ start: SignedCard.ModuleStart, _ words: ApprovalWords.Start) -> [Line] {
        var lines: [Line] = [.strong(plain(words.title))] + (words.note.map { [.text(plain($0))] } ?? [])
        for (program, said) in zip(start.programs, words.programs) {
            // An argument can hold spaces, so each stands on a line of its own.
            lines += [.small(own(program.input))] + said.first.map(value) + [.text("↓")] + said.second.map(value)
        }
        return lines
    }

    // MARK: Names

    private func moduleName(_ id: String) -> String { ModuleNames.knownName(for: id) ?? own(id) }

    /// Somebody else's words, with a code for each sign that nobody could see.
    private func own(_ text: String) -> String { VisibleCodes.display(text) }

    private func projectName(_ id: String) -> String { own(ConfigPlanCard.projectName(id, directory: directory)) }
}

private extension [ApprovalMachine.Part] {
    /// The computer's words. A sign that nobody could see is a code in them already.
    var written: String {
        map { part in
            switch part {
            case let .words(text), let .code(text), let .lookalike(text): text
            }
        }.joined()
    }
}
