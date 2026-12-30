import SignedKit
import UIKit

/// Draws what a computer has found out about the packages of an installation, an update or an approval. The first tab has what matters for the yes,
/// and the second one has everything.
@MainActor
struct CatalogReviewContent {
    typealias Rules = CatalogRules

    /// What the page knows about one sign-in that the packages need.
    struct SignIn {
        let status: SignInStatuses.Status?
        /// Its provider's own id, when another one in this review has the same name.
        var providerID: String?
        /// Opens the form for its key, or the save that is under way.
        var openKey: (title: String, perform: () -> Void)?
    }

    let text: CatalogText
    let review: Rules.Review
    let change: Rules.InstallChange
    var picture: (Rules.PackageKey) -> String? = { _ in nil }
    var creature: (String) -> UIImage? = { _ in nil }
    var openSource: ((Rules.TextTap) -> Void)?
    var openFiles: ((Rules.TextTap) -> Void)?

    private var layout: HiringLayout { text.layout }
    private var isUpdate: Bool { change == .update }

    // MARK: What stands above the ticks

    /// What speaks against a yes, and what somebody has to know before anything else.
    func above() -> [MenuBox] {
        var boxes: [MenuBox] = []
        if let subject = review.packages.first(where: \.isSubject) { boxes.append(header(subject, width: layout.width, isTop: true)) }
        if !isUpdate, let summary = review.summary { boxes.append(text.words(summary, width: layout.width)) }
        boxes += review.notes.map { text.note($0, width: layout.width) }
        if let missing = review.notChecked {
            boxes.append(CatalogPageLayout.warning(layout) { width in
                .column([text.words(missing.title, width: width, weight: .semibold)] + missing.lines.map { text.words($0, width: width) }, gap: 6, width: width)
            })
        }
        boxes += review.flaws.map(text.warning)
        if let outside = review.outside {
            boxes.append(CatalogPageLayout.warning(layout) { width in
                .column([text.words(outside.words, width: width)] + outside.packages.map { text.code($0, width: width) }, gap: 4, width: width)
            })
        }
        return boxes
    }

    /// What each package that comes or changes may do.
    func access() -> [MenuBox] {
        var boxes: [MenuBox] = []
        if let nothingMore = review.noMoreAccess {
            boxes.append(layout.group([text.leading("checkmark", color: PaperPalette.moss) { text.words(nothingMore, width: $0) }]))
        }
        // What is there already stays as it is, so it only stands under everything.
        for package in review.packages where package.change != .present {
            let rows = facts(package, isWhole: false)
            let heads = package.isSubject ? [] : [header(package, width: layout.inside, isTop: false)]
            if !(heads + rows).isEmpty { boxes.append(layout.group(heads + rows, ruleStart: layout.cardInset)) }
        }
        return boxes
    }

    // MARK: What the person decides

    func ticks(_ access: [Rules.Access], enabled: Bool, set: @escaping (Rules.Access, Bool) -> Void) -> [MenuBox] {
        access.map { one in
            CatalogPageLayout.warning(layout) { width in
                let rights = one.rights.map { right -> MenuBox in
                    .column([text.words(right.words, width: width)] + right.exact.map { text.code(.own($0), width: width) }, gap: 3, width: width)
                }
                let inner = CatalogText(layout: .init(width: width + 2 * layout.cardInset, category: layout.category, scale: layout.scale), text: text.text)
                let tick = inner.tick(text.string(one.allow), weight: .semibold, isOn: one.ticked, enabled: enabled) { set(one, $0) }
                return .column([text.words(one.title, width: width, weight: .semibold)] + rights + [tick.inset(top: 10, bottom: 10)], gap: 6, width: width)
            }
        }
    }

    func choices(_ sheet: Rules.Sheet, enabled: Bool, set: @escaping (Rules.Option, Bool) -> Void) -> [MenuBox] {
        review.choices.map { list in
            let chosen = sheet.choosing.first { $0.list == list.key }?.chosen ?? [], title = text.string(list.title)
            var rows = (list.packages + [list.limit]).map { text.note($0) }
            if let note = list.note { rows.append(text.words(note, style: .caption1, color: PaperPalette.inkSoft)) }
            rows = [.column(rows, gap: 3, width: layout.inside)] + list.options.map { option in
                let name = [option.title, option.mark].compactMap { $0 }.map(text.string).joined(separator: " · ")
                return text.tick(name, below: sheet.onlyHere.first { $0.list == list.key && $0.id == option.id }?.words, isOn: chosen.contains(option.id),
                                 enabled: enabled, hint: title) { set(option, $0) }
            }
            return text.section(text.heading(title), rows)
        }
    }

    func signIns(_ status: (Int) -> SignIn) -> [MenuBox] {
        guard let needed = review.signIns else { return [] }
        let rows = needed.rows.enumerated().map { index, row -> MenuBox in
            let now = status(index)
            let id = now.providerID.map { [layout.note(String(localized: .Catalog.pkgProviderId(provider: $0)), width: layout.inside)] } ?? []
            var lines = [text.words(row.first)] + id + row.second.map { text.note($0) } + [line(now.status)]
            if let key = now.openKey { lines.append(layout.row(key.title, trailing: layout.chevron()).action(key.title, perform: key.perform)) }
            return .column(lines, gap: 5, width: layout.inside)
        }
        return [text.section(text.heading(needed.title), rows), text.note(needed.note, width: layout.width)]
    }

    private func line(_ status: SignInStatuses.Status?) -> MenuBox {
        switch status {
        case .connected:
            text.leading("checkmark", color: PaperPalette.moss) { layout.words(String(localized: .Catalog.pkgConnected), width: $0, color: PaperPalette.moss) }
        case .notSignedIn: layout.words(String(localized: .Catalog.pkgNotSignedIn), width: layout.inside)
        case .needsKey: layout.words(String(localized: .Catalog.pkgNeedsKey), width: layout.inside)
        case .unknown: layout.note(String(localized: .Catalog.pkgConnectedUnchecked), width: layout.inside)
        case nil: layout.note(String(localized: .Catalog.pkgSignInChecking), width: layout.inside)
        }
    }

    // MARK: What the publishers say

    /// It stands below everything that the computer has checked.
    func publishersNotes() -> [MenuBox] {
        if let none = review.noNotes { return [text.note(none, width: layout.width)] }
        return review.packages.compactMap { package in
            guard let notes = package.notes else { return nil }
            var rows: [MenuBox] = [text.note(notes.by)]
            if !package.isSubject { rows.insert(text.words(package.title, weight: .semibold), at: 0) }
            for version in notes.versions {
                let points = version.second.map { point in
                    text.leadingPoint { layout.words(CatalogText.string(point), width: $0) }
                }
                rows.append(.column([text.words(version.first, weight: .semibold)] + points, gap: 5, width: layout.inside))
            }
            if let missing = notes.missing { rows.append(text.note(missing)) }
            return text.section(text.heading(notes.title), rows)
        }
    }

    // MARK: Everything

    func everything(showsAllUsers: Bool, showAll: @escaping () -> Void) -> [MenuBox] {
        var boxes = review.packages.map { package in
            layout.group([header(package, width: layout.inside, isTop: false, isWhole: true)] + facts(package, isWhole: true), ruleStart: layout.cardInset)
        }
        boxes += review.sections.map { section in
            text.section(text.words(section.title, width: layout.width, style: .caption1, weight: .semibold, color: PaperPalette.inkSoft),
                         section.packages.map { text.note($0) } + [text.words(.prose(section.text))])
        }
        if let users = review.usedBy { boxes.append(self.users(users, showsAll: showsAllUsers, showAll: showAll)) }
        return boxes
    }

    func users(_ users: Rules.TextUsers, showsAll: Bool, showAll: @escaping () -> Void) -> MenuBox {
        let chips = users.fonsos.map { CatalogUserChips.User(agentID: $0.id, label: text.string($0.name)) }
        var rows = CatalogUserChips(layout: layout, creature: creature).rows(chips, showAll: showsAll ? nil : (text.string(users.showAll), showAll))
        if let note = users.note { rows.append(text.note(note)) }
        return text.section(text.heading(users.title), rows.isEmpty ? [] : [.column(rows, gap: 8, width: layout.inside)])
    }

    // MARK: One package

    private func header(_ package: Rules.ReviewPackage, width: CGFloat, isTop: Bool, isWhole: Bool = false) -> MenuBox {
        text.leading(package.key.symbol, width: width, picture: picture(package.key)) { width in
            var lines = [text.words(package.title, width: width, style: .headline)]
            if package.name != package.title { lines.append(text.code(package.name, width: width)) }
            lines += [text.publisher(package.by, width: width), text.note(package.version, width: width)]
            // The title of the sheet says it for the package that was tapped.
            if !isTop { lines.append(text.note(package.status, width: width)) }
            if let approval = package.approval { lines.append(text.note(approval, width: width, color: PaperPalette.warning)) }
            if isWhole {
                if let summary = package.summary { lines.append(text.words(summary, width: width)) }
                lines += [text.note(package.kind, width: width)] + package.parents.map { text.note($0, width: width) }
            }
            return .column(lines, gap: 4, width: width)
        }
    }

    private func facts(_ package: Rules.ReviewPackage, isWhole: Bool) -> [MenuBox] {
        var rows: [MenuBox] = []
        if let flow = package.flow { rows += facts(flow, package, isWhole: isWhole) }
        if let plugin = package.plugin { rows += facts(plugin, isWhole: isWhole) }
        guard isWhole else { return rows }
        rows += [package.skills, package.checksum].compactMap { $0 }.map(text.fact)
        if let flow = package.flow {
            rows += [text.words(flow.details, weight: .semibold)] + flow.account.map(text.fact)
            if let tap = package.sourceTap, let openSource { rows.append(text.action(flow.source) { openSource(tap) }) }
        }
        if let compare = package.compare {
            if let tap = compare.tap, let openFiles { rows.append(text.action(compare.words) { openFiles(tap) }) }
            else if let whyNot = compare.whyNot { rows.append(text.note(whyNot)) }
        }
        return rows
    }

    private func facts(_ flow: Rules.Flow, _ package: Rules.ReviewPackage, isWhole: Bool) -> [MenuBox] {
        var rows: [MenuBox] = []
        if let purpose = flow.purpose { rows.append(text.words(purpose)) }
        rows += flow.warnings.map(text.warning)
        rows += flow.access.map { access in text.leading("exclamationmark.triangle.fill", color: PaperPalette.amber) { text.words(access, width: $0) } }
        rows += [text.fact(flow.canRead), text.fact(flow.canChange)]
        rows += flow.more.map { more in
            let width = layout.inside
            return .column([text.words(more.first, width: width, color: PaperPalette.inkSoft), text.words(more.second, width: width)], gap: 4, width: width)
        }
        rows += flow.changes.map(change)
        if let news = flow.news { rows.append(text.fact(news)) }
        return rows
    }

    private func facts(_ plugin: Rules.Plugin, isWhole: Bool) -> [MenuBox] {
        var rows = plugin.warnings.map(text.warning)
        if let service = plugin.service {
            var lines = [text.note(service.title), text.words(service.name, weight: .semibold)]
            if isWhole { lines.append(text.fact(service.address)) }
            lines += service.tools.map(text.fact) + (service.toolsNote.map { [text.note($0)] } ?? [])
            rows.append(.column(lines, gap: 5, width: layout.inside))
        }
        if let none = plugin.noService { rows.append(text.words(none)) }
        if let signIns = plugin.signIns { rows.append(text.fact(signIns)) }
        if let scopes = plugin.scopes {
            let lines = scopes.rows.map { scope -> MenuBox in
                var lines = [text.words(scope.title), text.code(scope.scope)]
                if let mark = scope.mark { lines.append(text.note(mark)) }
                return .column(lines, gap: 2, width: layout.inside)
            }
            rows.append(.column([text.words(scopes.title, weight: .semibold)] + lines + [text.note(scopes.note)], gap: 8, width: layout.inside))
        }
        if let changes = plugin.changes { rows += [text.words(changes.first, weight: .semibold)] + changes.second.map(change) }
        if let keeps = plugin.keepsAccess { rows.append(text.words(keeps)) }
        return rows
    }

    private func change(_ change: Rules.ReviewChange) -> MenuBox {
        var lines = [text.words(change.title, weight: .semibold)]
        if let name = change.name { lines.append(text.code(name)) }
        lines.append(text.note(change.mark))
        lines += [change.before, change.after].compactMap { $0 }.map(text.fact) + change.also.map { text.note($0) }
        return .column(lines, gap: 6, width: layout.inside)
    }
}

private extension CatalogText {
    func leadingPoint(_ body: (CGFloat) -> MenuBox) -> MenuBox {
        let dot = layout.words("•", width: 12, color: PaperPalette.inkSoft), text = body(layout.inside - 14)
        return .positioned([(dot, .zero), (text, .init(x: 14, y: 0))], width: layout.inside, height: max(dot.size.height, text.size.height))
    }
}
