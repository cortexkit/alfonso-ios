import UIKit

extension CatalogReviewContent {
    /// Account permissions belong to the service. Keeping a Fonso’s permission
    /// to use the plugin is a separate decision reported by the computer.
    func accountAccess(_ plugin: CatalogReview.PluginFact, package: CatalogReview.Package,
                       subjectTitle: String?, signIns: CatalogSignIns?, technical: Bool = true) -> [MenuBox] {
        let update = plugin.update
        let name = plugin.connector?.name ?? update?.removedConnector?.name ?? plugin.package.name
        var result: [MenuBox] = []
        if subjectTitle == nil {
            result.append(layout.words(packageVersion(plugin.package), width: layout.width, weight: .semibold))
        }
        if name != subjectTitle { result.append(layout.words(name, width: layout.width, style: .headline)) }
        result += plugin.warnings.map { warning($0) }
        let rows = plugin.permissionRows
        if !rows.isEmpty {
            let heading = update == nil ? String(localized: .Catalog.pkgScopesAsked) : String(localized: .Catalog.pkgScopesChanged)
            let counts = Dictionary(grouping: rows, by: { $0.permission.title }).mapValues(\.count)
            result.append(section(heading, rows.map { mark, permission in
                let title = counts[permission.title] == 1 || permission.label == nil
                    ? permission.title : "\(permission.title) (\(permission.scope))"
                return permissionRow(mark, title: title)
            }))
            result.append(layout.note(permissionNote(plugin)))
        }

        if let actions = update?.actions, !actions.isEmpty {
            result.append(section(String(localized: .Catalog.pkgActionsChanged), actions.map(actionRow)))
        }

        var service = technical ? [servicePublisher(package)] : []
        if technical, let connector = plugin.connector ?? update?.removedConnector {
            var lines = [layout.words(connector.url, width: layout.inside)]
            switch connector.tools {
            case .fromServer:
                if plugin.connector != nil { lines.append(layout.note(String(localized: .Catalog.pkgToolsFromServer), width: layout.inside)) }
            case .reviewed(let reads, let writes):
                lines += [fact(String(localized: .Catalog.pkgReadsFact), "\(reads)"), fact(String(localized: .Catalog.pkgWritesFact), "\(writes)")]
            }
            service.append(.column(lines, gap: 5, width: layout.inside))
        }
        let serviceName = (plugin.connector ?? update?.removedConnector)?.name
        if let need = plugin.needs.first {
            let provider = signIns?.providers[need.provider]
            let status = signIns.map { report in
                need.resource.map { report.status(at: $0) } ?? provider?.status ?? .unknown
            }
            let title = need.resource == nil ? provider?.name ?? providerTitle(need.provider, service: serviceName) : String(localized: .Catalog.pkgServerSignIn)
            // A sign-in says nothing about which permissions the user has granted.
            let caption = switch status {
            case .connected where plugin.connector?.permissions.isEmpty == true: String(localized: .Catalog.pkgSignedIn)
            case .connected: String(localized: .Catalog.pkgSignedInMayAsk)
            case .notSignedIn: String(localized: .Catalog.pkgNotSignedIn)
            case .needsKey: String(localized: .Catalog.pkgNeedsKey)
            case .unknown: String(localized: .Catalog.pkgSignInUnchecked)
            case nil: String(localized: .Catalog.pkgSignInChecking)
            }
            service.append(.column([layout.words(title, width: layout.inside, weight: .semibold),
                                    layout.note(caption, width: layout.inside)], gap: 5, width: layout.inside))
        }
        if let previous = update?.removedSignIn {
            let title = previous.resource ?? providerTitle(previous.provider, service: serviceName)
            let line = plugin.connector == nil ? String(localized: .Catalog.pkgSignInLine(name: title))
                : String(localized: .Catalog.pkgSignInRemoved(name: title))
            service.append(layout.note(line, width: layout.inside))
        }
        service += (update?.rows ?? []).map(changeRow)
        service += (update?.connectionChanges ?? []).map { connectionRow($0, signIns: signIns, service: serviceName) }
        if !service.isEmpty {
            result.append(section(plugin.connector == nil ? String(localized: .Catalog.pkgConnectionRemovedTitle) : String(localized: .Catalog.pkgServiceLabel), service))
        }
        if let update {
            let text = if update.keepsAccess {
                String(localized: .Catalog.pkgKeepsAccess)
            } else if plugin.connector == nil {
                String(localized: .Catalog.pkgLosesPlugin)
            } else {
                String(localized: .Catalog.pkgNeedsPermissionAgain)
            }
            result.append(layout.group([layout.words(text, width: layout.inside)]))
        }
        return result
    }

    /// The left column names the change, then which side of the update each
    /// description belongs to. At accessibility sizes it sits above the text.
    /// The first line of each side is the description; later lines are details.
    private func changeEntry(_ change: CatalogReview.ChangeRow.Kind, title: String, name: String?,
                             sides: [(label: String, lines: [String])]) -> MenuBox {
        let stacked = layout.category.isAccessibilityCategory
        let column: CGFloat = 80
        let text = stacked ? layout.inside : max(1, layout.inside - column)
        func line(_ label: String, _ body: [MenuBox], spoken: [String]) -> MenuBox {
            let value: MenuBox = .column(body, gap: 3, width: text)
            if label.isEmpty {
                let offset = stacked ? 0 : column
                return MenuBox.positioned([(value, CGPoint(x: offset, y: 0))], width: layout.inside,
                                          height: value.size.height).combined(spoken.joined(separator: ", "))
            }
            let mark = layout.words(label, width: stacked ? layout.inside : column - 8, color: PaperPalette.inkSoft)
            let row: MenuBox = stacked ? .column([mark, value], gap: 4, width: layout.inside)
                : .positioned([(mark, .zero), (value, CGPoint(x: column, y: 0))], width: layout.inside,
                              height: max(mark.size.height, value.size.height))
            return row.combined(([label] + spoken).joined(separator: ", "))
        }
        let kind = switch change {
        case .added: String(localized: .Catalog.pkgChangeAdded)
        case .removed: String(localized: .Catalog.pkgChangeRemoved)
        case .changed: String(localized: .Catalog.pkgChangeChanged)
        }
        var heading = [layout.words(title, width: text, style: .body, weight: .semibold)]
        if let name { heading.append(layout.note(name, width: text)) }
        var rows = [line(kind, heading, spoken: [title] + (name.map { [$0] } ?? []))]
        for side in sides {
            let body = side.lines.enumerated().map { index, words in
                layout.words(words, width: text, color: index == 0 ? PaperPalette.ink : PaperPalette.inkSoft)
            }
            rows.append(line(side.label, body, spoken: side.lines))
        }
        return .column(rows, gap: 10, width: layout.inside)
    }

    private func actionRow(_ action: CatalogReview.PluginFact.ActionChange) -> MenuBox {
        changeEntry(action.change, title: action.title ?? action.name, name: action.title == nil ? nil : action.name,
                    sides: Self.actionLines(action))
    }

    /// Use the same disclosure in the initial review and when a later review
    /// replaces it. Equal states need one description, not two identical rows.
    nonisolated static func actionLines(_ action: CatalogReview.PluginFact.ActionChange) -> [(label: String, lines: [String])] {
        func describe(_ value: CatalogReview.PluginFact.ActionChange.Value) -> [String] {
            var summary = riskWord(value.risk)
            if !value.sendsEmail { summary += " · " + (value.asksFirst ? String(localized: .Catalog.pkgAsksFirst) : String(localized: .Catalog.pkgAsksNot)) }
            if value.unavailable || value.returnsCredentials { summary += " · \(String(localized: .Catalog.pkgBlocked))" }
            var lines = [summary]
            if let targets = targetLine(value.targets) { lines.append(targets) }
            if value.sendsEmail { lines.append(String(localized: .Catalog.pkgSendsEmail)) }
            if value.unavailable { lines.append(String(localized: .Catalog.pkgActionUnavailable)) }
            if value.returnsCredentials { lines.append(String(localized: .Catalog.pkgReturnsKeys)) }
            if value.limitedInputs { lines.append(String(localized: .Catalog.pkgLimitedInputs)) }
            return lines
        }
        var sides: [(String, [String])] = []
        if let before = action.before, before == action.after {
            sides.append(("", describe(before)))
        } else {
            // An added title already heads the row. Repeat it on its side only
            // if it replaced another title or the two states would look alike.
            let renamed = action.change == .changed && action.before?.title != action.after?.title
            let showTitles = renamed && (action.before?.title != nil || action.before.map(describe) == action.after.map(describe))
            for (label, value) in [(String(localized: .Catalog.pkgBefore), action.before), (String(localized: .Catalog.pkgAfter), action.after)] {
                guard let value else { continue }
                var lines = describe(value)
                if showTitles { lines.append(value.title ?? action.name) }
                sides.append((label, lines))
            }
        }
        if !action.alsoChanged.isEmpty {
            let reasons = action.alsoChanged.map { reason in
                switch reason {
                case .inputs: String(localized: .Catalog.pkgAlsoInputs)
                case .destinations: String(localized: .Catalog.pkgAlsoDestinations)
                case .wording: String(localized: .Catalog.pkgAlsoWording)
                case .preview: String(localized: .Catalog.pkgAlsoPreview)
                case .riskSource: String(localized: .Catalog.pkgAlsoRiskSource)
                case .other: String(localized: .Catalog.pkgAlsoOther)
                }
            }
            sides.append(("", reasons))
        }
        return sides
    }

    nonisolated static let signInMethodChanged = String(localized: .Catalog.pkgSigninMethodChanged)

    private func connectionRow(_ change: CatalogReview.PluginFact.Update.ConnectionChange, signIns: CatalogSignIns?,
                               service: String?) -> MenuBox {
        switch change {
        case .connectorAdded(let connector):
            return changeEntry(.added, title: connector.name, name: nil, sides: [(String(localized: .Catalog.pkgAfter), [connector.url])])
        case .signIn(let kind, let before, let after):
            // A general MCP sign-in belongs to its exact server address.
            func words(_ need: CatalogReview.Connection.Need) -> String {
                need.resource ?? signIns?.providers[need.provider]?.name ?? providerTitle(need.provider, service: service)
            }
            // Equal sides mean the service stayed the same but how we
            // sign in changed. The service is already named above.
            if before == after { return layout.words(Self.signInMethodChanged, width: layout.inside) }
            let pairs: [(String, CatalogReview.Connection.Need?)] = [(String(localized: .Catalog.pkgBefore), before), (String(localized: .Catalog.pkgAfter), after)]
            let sides: [(label: String, lines: [String])] = pairs.compactMap { label, need in need.map { (label, [words($0)]) } }
            return changeEntry(kind, title: String(localized: .Catalog.catSignIn), name: nil, sides: sides)
        }
    }

    nonisolated static func riskWord(_ risk: CatalogReview.PluginFact.ActionChange.Value.Risk) -> String {
        switch risk {
        case .read: String(localized: .Catalog.pkgRiskRead)
        case .write: String(localized: .Catalog.pkgRiskWrite)
        case .destructive: String(localized: .Catalog.pkgRiskDestructive)
        }
    }

    /// Each reviewed destination lists its kind, so kinds can repeat.
    /// An action with no reviewed destinations has no target line.
    nonisolated static func targetLine(_ targets: [CatalogReview.PluginFact.ActionChange.Value.Target]) -> String? {
        var words: [String] = []
        for target in targets {
            let word = switch target {
            case .email: String(localized: .Catalog.pkgTargetEmail)
            case .webHost: String(localized: .Catalog.pkgTargetWeb)
            case .other: String(localized: .Catalog.pkgTargetOther)
            }
            if !words.contains(word) { words.append(word) }
        }
        guard !words.isEmpty else { return nil }
        return "\(String(localized: .Catalog.pkgTargetsLabel(count: words.count))): \(words.joined(separator: ", "))"
    }

    /// A plugin's own sign-in provider is usually its service's name in
    /// lower case (`linear` for Linear), so the service's name is shown
    /// instead of the code. Any other unknown provider still shows its code.
    private func providerTitle(_ provider: String, service: String? = nil) -> String {
        switch provider {
        case "google-workspace": return "Google Workspace"
        case "slack": return "Slack"
        default:
            if let service, service.lowercased().filter({ $0.isLetter || $0.isNumber }) == provider { return service }
            return provider
        }
    }

    private func permissionRow(_ mark: CatalogReview.PluginFact.Mark?, title: String) -> MenuBox {
        guard let mark else { return layout.words(title, width: layout.inside) }
        let stacked = layout.category.isAccessibilityCategory
        let label = layout.words(mark.title, width: stacked ? layout.inside : 72, style: .footnote,
                                 weight: mark == .new ? .semibold : .medium,
                                 color: mark == .new ? PaperPalette.ink : PaperPalette.inkSoft)
        let text = layout.words(title, width: stacked ? layout.inside : max(1, layout.inside - 80))
        let row: MenuBox = stacked ? .column([label, text], gap: 4, width: layout.inside)
            : .positioned([(label, .zero), (text, CGPoint(x: 80, y: 0))], width: layout.inside,
                          height: max(label.size.height, text.size.height))
        return row.combined("\(mark.title): \(title)")
    }

    private func permissionNote(_ plugin: CatalogReview.PluginFact) -> String {
        guard let update = plugin.update else { return String(localized: .Catalog.pkgScopesNote) }
        let provider = plugin.needs.first?.provider ?? update.removedSignIn?.provider
        let service: String? = switch provider {
        case "google-workspace": "Google"
        case "slack": "Slack"
        default: nil
        }
        if plugin.connector == nil {
            return String(localized: .Catalog.pkgConnectionGoes(service: service))
        }
        if !update.removed.isEmpty {
            if !update.added.isEmpty { return String(localized: .Catalog.pkgScopesUntouched(service: service)) }
            return String(localized: .Catalog.pkgScopesFewer(service: service))
        }
        switch update.added.count {
        case 0: return String(localized: .Catalog.pkgScopesSame)
        default: return String(localized: .Catalog.pkgScopesNew(count: update.added.count))
        }
    }
}
