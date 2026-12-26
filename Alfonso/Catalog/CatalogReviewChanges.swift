import UIKit

extension CatalogReview.ChangeRow.Kind {
    var label: String {
        switch self {
        case .added: "Added"
        case .removed: "Removed"
        case .changed: "Changed"
        }
    }
}

extension CatalogReviewContent {
    func changes(from previous: CatalogReview, to review: CatalogReview) -> [MenuBox] {
        var boxes = [warning("The review changed. Check the new list before deciding again.")]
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
                    fact("Before", old.isEmpty ? "—" : old.joined(separator: "\n")),
                    fact("After", new.isEmpty ? "—" : new.joined(separator: "\n"))], gap: 4, width: layout.inside))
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
            rows.append(.column([layout.words(renamed ? "Choices" : question.label, width: layout.inside, style: .headline),
                                 fact("Before", sharedChoiceSummary(before, includeLabel: renamed)),
                                 fact("After", sharedChoiceSummary(after, includeLabel: renamed))], gap: 8, width: layout.inside))
        }
        if !rows.isEmpty { boxes.append(section("What changed", rows)) }
        return boxes
    }

    private func sharedChoiceSummary(_ pick: CatalogReview.PickSection?, includeLabel: Bool) -> String {
        guard let pick else { return "—" }
        let label = includeLabel ? [pick.label] : []
        return (label + pick.packages.map(packageVersion) + ["\(pick.min)–\(pick.max)"]
            + pick.options.map(\.label) + [pick.note].compactMap { $0 }).joined(separator: "\n")
    }

    private struct ChangeFields {
        static let labels = ["Package", "Version", "Publisher", "Included skills", "Warnings", "Access", "Source digest", "Choices", "Checksum"]
        let values: [[String]]

        init(_ review: CatalogReview, name: String) {
            guard let row = review.packages.first(where: { $0.package.name == name }) else {
                values = Array(repeating: [], count: Self.labels.count)
                return
            }
            let status = switch row.status {
            case .added: "Will install"
            case .present: row.needsApprovalHere ? "Needs approval" : "Already installed"
            case .updated: "Will update"
            case .removed: "Will remove"
            }
            let package = [status, row.kind.rawValue] + row.parents
            let publisher = switch row.provenance {
            case .publisher(let publisher): [publisher.scope, publisher.fingerprint,
                                             publisher.firstParty ? "Verified first-party publisher" : "Outside publisher"]
            case .gitHub(let skill): ["From GitHub: \(skill.name.repository)"]
            }
            var warnings: [String] = []
            var access: [String] = []
            var sources: [String] = []
            for section in review.sections {
                switch section.content {
                case .flows(let facts):
                    for fact in facts where fact.package == row.package {
                        warnings += fact.fields.warnings
                        access += ["Can read:"] + fact.fields.canRead + ["Can change:"] + fact.fields.canChange
                        access += fact.fields.extra.map { "\($0.label): \($0.value)" }
                        sources.append(fact.source.sha256)
                    }
                case .plugins(let facts):
                    for fact in facts where fact.package == row.package {
                        warnings += fact.warnings
                        if let connector = fact.connector {
                            access += [connector.name, connector.url]
                            switch connector.tools {
                            case .reviewed(let reads, let writes): access += ["Reads: \(reads)", "Writes: \(writes)"]
                            case .fromServer: access.append("The server supplies the tool list.")
                            }
                        } else if let old = fact.update?.removedConnector {
                            access += ["Removed connection", old.name, old.url]
                        } else {
                            access.append(CatalogReviewContent.noConnection)
                        }
                        for (mark, permission) in fact.permissionRows {
                            // Equal display words can describe different permissions.
                            let name = permission.label.map { "\($0) (\(permission.scope))" } ?? permission.scope
                            access.append("\(mark?.rawValue ?? "Requested"): \(name)")
                        }
                        if let old = fact.update?.removedSignIn { access.append("Removed sign-in: \(old.resource ?? old.provider)") }
                        for change in fact.update?.connectionChanges ?? [] {
                            switch change {
                            case .connectorAdded(let connector): access.append("Added connection: \(connector.name), \(connector.url)")
                            case .signIn(.changed, let before, let after) where before == after:
                                access.append(CatalogReviewContent.signInMethodChanged)
                            case .signIn(let kind, let before, let after):
                                let side = { (need: CatalogReview.Connection.Need) in need.resource.map { "\(need.provider): \($0)" } ?? need.provider }
                                access.append("\(kind.label) sign-in: \(before.map(side).map { "\($0) → " } ?? "")\(side(after))")
                            }
                        }
                        for action in fact.update?.actions ?? [] {
                            // Equal titles can belong to different actions, so keep each action's name.
                            access.append("\(action.change.label) action: \(action.title.map { "\($0) (\(action.name))" } ?? action.name)")
                            for (label, lines) in CatalogReviewContent.actionLines(action) {
                                let prefix = label.isEmpty ? "" : "\(label): "
                                access.append(prefix + lines.joined(separator: " · "))
                            }
                        }
                        if let update = fact.update, fact.connector != nil || update.removedConnector != nil {
                            access.append(update.keepsAccess ? "Keeps access" : "Does not keep access")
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
