import UIKit

extension CatalogReview.ChangeRow.Kind {
    var label: String {
        switch self {
        case .added: String(localized: .Catalog.pkgChangeAdded)
        case .removed: String(localized: .Catalog.pkgChangeRemoved)
        case .changed: String(localized: .Catalog.pkgChangeChanged)
        }
    }
}

extension CatalogReviewContent {
    func changelog(_ review: CatalogReview, tab: FirstTab, offersComparison: Bool) -> [MenuBox] {
        let subject = review.subject
        let ordered = review.packages.filter { $0.package == subject.package } + review.packages.filter { $0.package != subject.package }
        let notes = ordered.filter { $0.publisher != nil }.compactMap { row in row.changelog.map { (row, $0) } }
        guard !notes.isEmpty else {
            guard tab == .changes else { return [] }
            let missing = String(localized: .Catalog.pkgNoReleaseNotes)
            let compare = String(localized: .Catalog.pkgSeeDetailsToCompare)
            return [layout.note(offersComparison ? "\(missing) \(compare)" : missing)]
        }

        let width = layout.inside
        let title = switch tab {
        case .changes: String(localized: .Catalog.pkgWhatsNew)
        case .overview: String(localized: .Catalog.pkgNewIn(version: subject.package.version))
        }
        let identifiesPackages = notes.count > 1 || notes[0].0.package != subject.package
        func writtenBy(_ row: CatalogReview.Package) -> String {
            String(localized: .Catalog.pkgWrittenBy(publisher: publisherName(row)))
        }
        var rows = [changelogHeading(title, attribution: identifiesPackages ? nil : writtenBy(notes[0].0), width: width)]
        for (row, notes) in notes {
            let isSubject = row.package == subject.package
            if identifiesPackages {
                let name = isSubject ? CatalogPackageLabel.title(subject.title, for: row.package.name) : row.package.name
                rows.append(changelogHeading(name, attribution: writtenBy(row), width: width))
            }
            let blocks = notes.entries.map { entry in
                changelogBlock(entry, versionAlreadyShown: tab == .overview && isSubject && entry.version == subject.package.version,
                               width: width)
            }
            rows.append(.column(blocks, gap: 8, width: width))
            if notes.earlierMissing { rows.append(layout.note(String(localized: .Catalog.pkgEarlierChangesMissing), width: width)) }
        }
        return [MenuBox.column(rows, gap: 8, width: width).inset(x: layout.cardInset, top: 14, bottom: 14, width: layout.width)
            .card(.init(radius: 16, fill: PaperPalette.card, border: .init(width: 0, color: .clear), shadow: nil))]
    }

    private func changelogHeading(_ title: String, attribution: String?, width: CGFloat) -> MenuBox {
        let title = MenuBox.text(title, PaperText.font(.subheadline, category: layout.category, weight: .semibold),
                                 PaperPalette.ink, width: width, header: true)
        guard let attribution else { return title }
        let byline = layout.note(attribution, width: width)
        if layout.category.isAccessibilityCategory || title.size.width + 12 + byline.size.width > width {
            return .column([title, byline], gap: 4, width: width)
        }
        return .positioned([(title, .zero), (byline, CGPoint(x: width - byline.size.width, y: 1))],
                           width: width, height: max(title.size.height, byline.size.height + 1))
    }

    private func changelogBlock(_ entry: CatalogReview.Package.Changelog.Entry, versionAlreadyShown: Bool, width: CGFloat) -> MenuBox {
        let inset: CGFloat = 12
        let inner = max(1, width - inset)
        var rows: [MenuBox] = []
        if !versionAlreadyShown {
            rows.append(plainText(entry.version, font: PaperText.font(.caption1, category: layout.category, weight: .semibold),
                                  color: PaperPalette.inkSoft, width: inner, heading: true))
        }
        for line in entry.changes {
            let font = PaperText.font(.subheadline, category: layout.category)
            let bullet = MenuBox.dot(4, color: PaperPalette.inkSoft)
            let textInset: CGFloat = 11
            let text = plainText(line, font: font, color: PaperPalette.ink, width: max(1, inner - textInset))
            rows.append(.positioned([(bullet, CGPoint(x: 0, y: max(0, (font.lineHeight - bullet.size.height) / 2))),
                                     (text, CGPoint(x: textInset, y: 0))], width: inner, height: text.size.height))
        }
        let words = MenuBox.column(rows, gap: 4, width: inner)
        let bar = MenuBox(size: CGSize(width: 2, height: words.size.height)) {
            let view = UIView()
            view.backgroundColor = PaperPalette.inkFaint
            view.layer.cornerRadius = 1
            view.accessibilityElementsHidden = true
            return view
        }
        return .positioned([(bar, .zero), (words, CGPoint(x: inset, y: 0))], width: width, height: words.size.height)
    }

    func changes(from previous: CatalogReview, to review: CatalogReview) -> [MenuBox] {
        var boxes = [warning(String(localized: .Catalog.pkgReviewReplaced))]
        var rows: [MenuBox] = []
        let names = review.packages.map(\.package.name)
            + previous.packages.map(\.package.name).filter { name in !review.packages.contains { $0.package.name == name } }
        for name in names {
            let before = ChangeFields(previous, name: name)
            let after = ChangeFields(review, name: name)
            var differences: [MenuBox] = []
            for (index, label) in ChangeFields.labels.enumerated() {
                let old = before.values[index], new = after.values[index]
                guard old != new else { continue }
                // Keep the new warnings visible here as well as next to the affected flow or plugin.
                differences.append(.column([layout.words(label, width: layout.inside, weight: .semibold),
                    fact(String(localized: .Catalog.pkgBefore), old.isEmpty ? "—" : old.joined(separator: "\n")),
                    fact(String(localized: .Catalog.pkgAfter), new.isEmpty ? "—" : new.joined(separator: "\n"))], gap: 4, width: layout.inside))
            }
            if !differences.isEmpty {
                rows.append(.column([layout.words(CatalogPackageLabel.reviewed(name), width: layout.inside, style: .headline)] + differences,
                                    gap: 10, width: layout.inside))
            }
        }
        // A shared question is one change, even when several package rows are affected.
        let oldShared = previous.picks.filter { $0.packages.count > 1 }
        let newShared = review.picks.filter { $0.packages.count > 1 }
        let keys = newShared.map(\.key) + oldShared.map(\.key).filter { key in !newShared.contains { $0.key == key } }
        for key in keys {
            let before = oldShared.first { $0.key == key }
            let after = newShared.first { $0.key == key }
            guard before != after, let question = after ?? before else { continue }
            let renamed = before != nil && after != nil && before?.label != after?.label
            rows.append(.column([layout.words(renamed ? String(localized: .Catalog.pkgChoicesHeading) : question.label, width: layout.inside, style: .headline),
                                 fact(String(localized: .Catalog.pkgBefore), sharedChoiceSummary(before, includeLabel: renamed)),
                                 fact(String(localized: .Catalog.pkgAfter), sharedChoiceSummary(after, includeLabel: renamed))], gap: 8, width: layout.inside))
        }
        if !rows.isEmpty { boxes.append(section(String(localized: .Catalog.pkgWhatChanged), rows)) }
        return boxes
    }

    private func sharedChoiceSummary(_ pick: CatalogReview.PickSection?, includeLabel: Bool) -> String {
        guard let pick else { return "—" }
        let label = includeLabel ? [pick.label] : []
        return (label + pick.packages.map(packageVersion) + ["\(pick.min)–\(pick.max)"]
            + pick.options.map(\.label) + [pick.note].compactMap { $0 }).joined(separator: "\n")
    }

    private struct ChangeFields {
        static let labels = [
            String(localized: .Catalog.pkgAspectPackage),
            String(localized: .Catalog.pkgAspectVersion),
            String(localized: .Catalog.pkgAspectPublisher),
            String(localized: .Catalog.pkgAspectSkills),
            String(localized: .Catalog.pkgAspectWarnings),
            String(localized: .Catalog.pkgAspectAccess),
            String(localized: .Catalog.pkgSourceDigest),
            String(localized: .Catalog.pkgChoicesHeading),
            String(localized: .Catalog.pkgChecksum),
        ]
        let values: [[String]]

        init(_ review: CatalogReview, name: String) {
            guard let row = review.packages.first(where: { $0.package.name == name }) else {
                values = Array(repeating: [], count: Self.labels.count)
                return
            }
            let status = switch row.status {
            case .added: String(localized: .Catalog.pkgStatusWillInstall)
            case .present: row.needsApprovalHere ? String(localized: .Catalog.catStateNeedsApproval) : String(localized: .Catalog.pkgStatusThere)
            case .updated: String(localized: .Catalog.pkgStatusWillUpdate)
            case .removed: String(localized: .Catalog.pkgStatusWillGo)
            }
            let package = [status, row.kind.rawValue] + row.parents
            let publisher = switch row.provenance {
            case .publisher(let publisher): [publisher.scope, publisher.fingerprint,
                                             publisher.firstParty ? String(localized: .Catalog.pkgPublisherVerified) : String(localized: .Catalog.pkgPublisherOutside)]
            case .gitHub(let skill): [String(localized: .Catalog.pkgGithubSource(repository: skill.name.repository))]
            }
            var warnings: [String] = []
            var access: [String] = []
            var sources: [String] = []
            for section in review.sections {
                switch section.content {
                case .flows(let facts):
                    for fact in facts where fact.package == row.package {
                        warnings += fact.fields.warnings
                        access.append(String(localized: .Catalog.pkgCanReadList))
                        access += fact.fields.canRead
                        access.append(String(localized: .Catalog.pkgCanChangeList))
                        access += fact.fields.canChange
                        access += fact.fields.extra.map { "\($0.label): \($0.value)" }
                        sources.append(fact.source.sha256)
                    }
                case .plugins(let facts):
                    for fact in facts where fact.package == row.package {
                        warnings += fact.warnings
                        if let connector = fact.connector {
                            access += [connector.name, connector.url]
                            switch connector.tools {
                            case .reviewed(let reads, let writes):
                                access += [String(localized: .Catalog.pkgReadsLine(count: String(reads))),
                                           String(localized: .Catalog.pkgWritesLine(count: String(writes)))]
                            case .fromServer: access.append(String(localized: .Catalog.pkgToolsFromServer))
                            }
                        } else if let old = fact.update?.removedConnector {
                            access += [String(localized: .Catalog.pkgConnectionRemovedTitle), old.name, old.url]
                        } else {
                            access.append(CatalogReviewContent.noConnection)
                        }
                        for (mark, permission) in fact.permissionRows {
                            // Equal display words can describe different permissions.
                            let name = permission.label.map { "\($0) (\(permission.scope))" } ?? permission.scope
                            access.append("\(mark?.title ?? String(localized: .Catalog.pkgScopeRequested)): \(name)")
                        }
                        if let old = fact.update?.removedSignIn { access.append(String(localized: .Catalog.pkgSignInRemoved(name: old.resource ?? old.provider))) }
                        for change in fact.update?.connectionChanges ?? [] {
                            switch change {
                            case .connectorAdded(let connector): access.append(String(localized: .Catalog.pkgConnectionAdded(name: connector.name, address: connector.url)))
                            case .signIn(.changed, let before, let after) where before == after:
                                access.append(CatalogReviewContent.signInMethodChanged)
                            case .signIn(let kind, let before, let after):
                                let side = { (need: CatalogReview.Connection.Need) in need.resource.map { "\(need.provider): \($0)" } ?? need.provider }
                                let names = [before, after].compactMap(\.self).map(side).joined(separator: " → ")
                                let line = switch kind {
                                case .added: String(localized: .Catalog.pkgSignInAdded(name: names))
                                case .removed: String(localized: .Catalog.pkgSignInRemoved(name: names))
                                case .changed: String(localized: .Catalog.pkgSignInChanged(names: names))
                                }
                                access.append(line)
                            }
                        }
                        for action in fact.update?.actions ?? [] {
                            // Equal titles can belong to different actions, so keep each action's name.
                            let name = action.title.map { "\($0) (\(action.name))" } ?? action.name
                            let line = switch action.change {
                            case .added: String(localized: .Catalog.pkgActionAdded(action: name))
                            case .removed: String(localized: .Catalog.pkgActionRemoved(action: name))
                            case .changed: String(localized: .Catalog.pkgActionChanged(action: name))
                            }
                            access.append(line)
                            for (label, lines) in CatalogReviewContent.actionLines(action) {
                                let prefix = label.isEmpty ? "" : "\(label): "
                                access.append(prefix + lines.joined(separator: " · "))
                            }
                        }
                        if let update = fact.update, fact.connector != nil || update.removedConnector != nil {
                            access.append(update.keepsAccess ? String(localized: .Catalog.pkgAccessKept) : String(localized: .Catalog.pkgAccessLost))
                        }
                    }
                case .text(let text, let packages):
                    // A single Apps and Sites section can cover several abilities.
                    if packages.contains(row.package) { access.append(text) }
                }
            }
            access += review.connections.filter { $0.package == row.package }.map { connection in
                let provider = connection.need.provider
                return connection.need.resource.map { "\(provider): \($0)" } ?? provider
            }
            let choices = review.picks(for: row.package).filter { $0.packages.count == 1 }.flatMap { pick in
                var fields = ["\(pick.label) (\(pick.key))", "\(pick.min)–\(pick.max)", pick.kind.rawValue]
                if let provider = pick.providerModule { fields.append(provider) }
                fields += pick.options.map { "\($0.label) (\($0.id))" }
                return fields
            }
            // Two commits can begin with the same seven digits. The whole
            // checksum still tells one skill's files from another's.
            let checksum = row.gitHubSkill.map { [$0.checksum] } ?? []
            values = [package, [CatalogReviewContent.versions(row)], publisher, row.bundledSkills, warnings, access, sources, choices, checksum]
        }
    }
}
