import UIKit

extension CatalogReviewRequest.Change {
    var savingTitle: String {
        if case .approveHere = self { return String(localized: .Catalog.pkgSavingApproval) }
        return String(localized: .Catalog.pkgSavingSelection)
    }
}

/// A checked review can be shown without giving its viewer a decision action.
@MainActor struct CatalogReviewContent {
    enum Child: Equatable {
        case details(CatalogReview.FlowFact)
        case skill(CatalogReview.Package)
        case source(CatalogReview.FlowFact)
        case compare(CatalogReview.Update.Row)
    }

    enum KeyAction {
        case add(CatalogKeyBinding)
        case outcome(CatalogKeyOutcomeBinding)
    }

    let layout: HiringLayout
    let names: CatalogUseNames
    let logoHashes: [CatalogPackageID: CatalogLogoHash]
    let creature: (String) -> UIImage?

    init(layout: HiringLayout, names: CatalogUseNames, logoHashes: [CatalogPackageID: CatalogLogoHash] = [:],
         creature: @escaping (String) -> UIImage? = { _ in nil }) {
        self.layout = layout
        self.names = names
        self.logoHashes = logoHashes
        self.creature = creature
    }

    func rows(_ review: CatalogReview, previous: CatalogReview? = nil, selections: [String: [String]] = [:],
              flowAccess: Set<CatalogReview.PackageVersion> = [], allowFlowAccess: ((CatalogReview.PackageVersion, Bool) -> Void)? = nil,
              approvalComputer: String? = nil,
              signIns: CatalogSignIns? = CatalogSignIns(),
              canReadSource: Bool = false, canCompare: Bool = false,
              keyActions: [String: KeyAction] = [:], openKey: ((KeyAction) -> Void)? = nil, showAllUsers: (() -> Void)? = nil,
              open: ((Child) -> Void)? = nil, choose: ((String, String) -> Void)? = nil) -> [MenuBox] {
        var boxes: [MenuBox] = []
        if let previous { boxes += changes(from: previous, to: review) }
        // Each updated package shows its two versions where it is described, with the way to compare their files. The computer
        // can compare the archives of two published versions, but holds no archive of a skill from GitHub.
        func compare(_ package: String) -> MenuBox? {
            guard canCompare, let open, CatalogGitHubSkillName(package) == nil,
                  let row = review.update?.rows.first(where: { $0.package == package }) else { return nil }
            return action(String(localized: .Catalog.pkgCompareTitle)) { open(.compare(row)) }
        }
        let flowCards = Set(review.sections.flatMap { section -> [CatalogReview.PackageVersion] in
            if case .flows(let facts) = section.content { facts.map(\.package) } else { [] }
        })
        if case .proposal(let requester) = review.origin {
            boxes.append(layout.note(String(localized: .Catalog.pkgRequestedBy(agent: agentName(requester)))))
        }
        let subject = review.subject
        if let row = review.packages.first(where: { $0.package == subject.package }) {
            let title = row.gitHubSkill?.name.skill ?? CatalogPackageLabel.title(subject.title, for: subject.package.name)
            boxes.append(header(row, title: title,
                                summary: subject.summary, width: layout.width))
            if row.publisher?.firstParty == false { boxes.append(warning(outsidePublisher)) }
            if !flowCards.contains(row.package), let compare = compare(row.package.name) {
                boxes.append(layout.group([compare]))
            }
        }

        // What the person has to allow stands before everything that only informs.
        if let allowFlowAccess {
            for flow in review.flowsGainingAccess ?? [] {
                guard let fact = review.flowFact(of: flow), let access = fact.fields.update?.access else { continue }
                boxes.append(allowAccess(access, title: fact.fields.title, tick: .init(isOn: flowAccess.contains(flow)) {
                    allowFlowAccess(flow, $0)
                }))
            }
        }

        // The selected package can already be approved while one of its
        // dependencies still needs approval on this computer.
        let groups: [(String, [CatalogReview.Package])]
        if case .approveHere = review.change {
            groups = [(String(localized: .Catalog.pkgGroupApproved(computer: approvalComputer)), review.packages.filter { !$0.needsApprovalHere }),
                      (String(localized: .Catalog.pkgGroupNeedsApproval(computer: approvalComputer)), review.packages.filter(\.needsApprovalHere))]
        } else {
            let others = review.packages.filter { $0.package != subject.package }
            groups = [(String(localized: .Catalog.pkgStatusWillInstall), others.filter { $0.status == .added }),
                      (String(localized: .Catalog.pkgStatusThere), others.filter { $0.status == .present }),
                      (String(localized: .Catalog.pkgStatusWillUpdate), others.filter { $0.status == .updated }),
                      (String(localized: .Catalog.pkgStatusWillGo), others.filter { $0.status == .removed })]
        }
        for (title, packages) in groups where !packages.isEmpty {
            boxes.append(section(title, packages.map { row in
                if row.package == subject.package { return layout.words(packageVersion(row.package), width: layout.inside) }
                var rows = [header(row, title: row.gitHubSkill?.name.skill ?? row.package.name, summary: row.summary, width: layout.inside)]
                if row.publisher?.firstParty == false { rows.append(warning(outsidePublisher, width: layout.inside)) }
                if let skill = row.gitHubSkill {
                    // Nobody has signed it. One that only leaves needs no warning.
                    if row.status != .removed {
                        rows.append(warning(String(localized: .Catalog.pkgGithubWarning(repository: skill.name.repository)), width: layout.inside))
                    }
                    if let open { rows.append(action(String(localized: .Catalog.pkgDetails)) { open(.skill(row)) }) } else { rows += details(row) }
                }
                if !flowCards.contains(row.package), let compare = compare(row.package.name) { rows.append(compare) }
                return .column(rows, gap: 8, width: layout.inside)
            }))
        }

        var inlineSignIns = Set<CatalogReview.PackageVersion>()
        for section in review.sections {
            switch section.content {
            case .text(let text, let packages):
                let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let associations = packages.filter { !firstLine.hasSuffix("(\($0.name) · version \($0.version))") }
                boxes.append(self.section(section.label, associations.map { layout.note(packageVersion($0), width: layout.inside) }
                    + [layout.words(text, width: layout.inside)]))
            case .flows(let facts):
                // The review's own flow is what the page is about, so it needs no heading.
                if facts.contains(where: { $0.package != subject.package }) { boxes.append(heading(section.label)) }
                for flow in facts {
                    guard let row = review.packages.first(where: { $0.package == flow.package }) else { continue }
                    let isAsked = allowFlowAccess != nil && review.flowsGainingAccess?.contains(row.package) == true
                    boxes.append(flowCard(flow, package: row, subject: subject, saysAccess: review.reviewsFlowUpdate(row) && !isAsked,
                                          canReadSource: canReadSource, compare: compare(row.package.name), open: open))
                }
            case .plugins(let facts):
                if facts.contains(where: { !$0.reviewsAccess }) { boxes.append(heading(section.label)) }
                for plugin in facts {
                    guard let row = review.packages.first(where: { $0.package == plugin.package }) else { continue }
                    if plugin.reviewsAccess {
                        // A missing key is added from "Connect what it needs", so the plugin stays listed there.
                        let needsKey = plugin.needs.contains { $0.resource == nil && signIns?.providers[$0.provider]?.status == .needsKey }
                        if !needsKey { inlineSignIns.insert(row.package) }
                        let isSubject = row.package == subject.package
                        let heading = isSubject ? CatalogPackageLabel.title(subject.title, for: subject.package.name) : nil
                        boxes += accountAccess(plugin, package: row, subjectTitle: heading, signIns: signIns)
                    } else {
                        boxes.append(pluginCard(plugin, package: row))
                    }
                }
            }
        }

        if let update = review.update { boxes.append(usageCard(update.usage, showAll: showAllUsers)) }
        // A shared provider can still serve another package in this review.
        // Only omit the consumers whose sign-in is shown beside their permissions.
        let remaining = review.connectionGroups.compactMap { need, packages -> (CatalogReview.Connection.Need, [CatalogReview.PackageVersion])? in
            let others = packages.filter { !inlineSignIns.contains($0) }
            return others.isEmpty ? nil : (need, others)
        }
        if !remaining.isEmpty {
            let sharedNames = Self.providersSharingNames(in: review, signIns: signIns)
            boxes.append(section(String(localized: .Catalog.pkgConnectHeading), remaining.map { need, packages in
                let provider = signIns?.providers[need.provider]
                let title = need.resource ?? provider?.name ?? need.provider
                let current = signIns.map { report in
                    need.resource.map { report.status(at: $0) } ?? provider?.status ?? .unknown
                }
                let status: MenuBox = switch current {
                case .connected:
                    leading("checkmark", width: layout.inside, color: PaperPalette.moss) {
                        layout.words(String(localized: .Catalog.pkgConnected), width: $0, color: PaperPalette.moss)
                    }
                case .notSignedIn: layout.words(String(localized: .Catalog.pkgNotSignedIn), width: layout.inside)
                case .needsKey: layout.words(String(localized: .Catalog.pkgNeedsKey), width: layout.inside)
                case .unknown: layout.note(String(localized: .Catalog.pkgConnectedUnchecked), width: layout.inside)
                case nil: layout.note(String(localized: .Catalog.pkgSignInChecking), width: layout.inside)
                }
                let sources = packages.map { package -> MenuBox in
                    let name = layout.note(packageVersion(package), width: layout.inside)
                    guard let row = review.packages.first(where: { $0.package == package }), row.kind == .plugin else {
                        return name
                    }
                    return .column([name, servicePublisher(row)], gap: 4, width: layout.inside)
                }
                var rows = sources + [layout.words(title, width: layout.inside)]
                if need.resource == nil, sharedNames.contains(need.provider) {
                    rows.append(layout.note(Self.providerIDLine(need.provider), width: layout.inside))
                }
                rows.append(status)
                if need.resource == nil, let keyAction = keyActions[need.provider], let openKey {
                    if case .add(let binding) = keyAction, case .replacing = binding.opening {
                        rows.append(layout.note(String(localized: .Catalog.keyNotSentLine), width: layout.inside))
                    }
                    let label = switch keyAction {
                    case .add: String(localized: .Catalog.keyAddButton)
                    case .outcome: String(localized: .Catalog.keyViewSave)
                    }
                    rows.append(action(label) { openKey(keyAction) })
                }
                return .column(rows, gap: 5, width: layout.inside)
            }))
            boxes.append(layout.note(inlineSignIns.isEmpty ? String(localized: .Catalog.pkgApproveBeforeAll)
                                     : String(localized: .Catalog.pkgApproveBeforeSome)))
        }
        boxes += review.picks.map { pick in
            let votes = selections[pick.key] ?? []
            // With a single computer nobody has to read that a permission counts on that one alone.
            let onlyHere = names.computers.count < 2 ? nil : approvalComputer.map {
                (Set(review.allowedOnlyHere(votes, in: pick)), CatalogReviewTicksWords.onlyOn($0))
            }
            return pickCard(pick, votes: votes, onlyHere: onlyHere, choose: choose)
        }
        return boxes
    }

    private var outsidePublisher: String { String(localized: .Catalog.pkgOutsidePublisher) }

    /// The providers in this review whose displayed names match another
    /// provider's, ignoring surrounding spaces and letter case. Rows for these
    /// providers also show the provider's ID so the two can be told apart.
    static func providersSharingNames(in review: CatalogReview, signIns: CatalogSignIns?) -> Set<String> {
        let providers = Set(review.connectionGroups.compactMap { need, _ in need.resource == nil ? need.provider : nil })
        var byName: [String: [String]] = [:]
        for provider in providers {
            let name = signIns?.providers[provider]?.name ?? provider
            byName[name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), default: []].append(provider)
        }
        return Set(byName.values.filter { $0.count > 1 }.joined())
    }

    static func providerIDLine(_ provider: String) -> String { String(localized: .Catalog.pkgProviderId(provider: provider)) }

    /// A shared sign-in can serve packages from different publishers. Use
    /// the package that owns this connection, not the review's main package.
    func servicePublisher(_ row: CatalogReview.Package) -> MenuBox {
        guard let owner = row.publisher else { return publisher(row, width: layout.inside) }
        let source = owner.firstParty ? "CortexKit" : String(localized: .Catalog.pkgNotCortexkit)
        let line = "\(String(localized: .Catalog.pkgPublisherLine(publisher: owner.scope))) · \(source)"
        return layout.words(line, width: layout.inside, weight: .semibold)
    }

    private func header(_ row: CatalogReview.Package, title: String, summary: String, width: CGFloat) -> MenuBox {
        let id = CatalogPackageID(kind: row.kind.rawValue, name: row.package.name)
        return leading(id.symbol, width: width, logoHash: logoHashes[id]) { width in
            var items = [layout.words(title, width: width, style: .headline), publisher(row, width: width)]
            // A GitHub skill's name repeats its title and the repository in the line above.
            if title != row.package.name, row.gitHubSkill == nil { items.append(code(row.package.name, width: width)) }
            if !summary.isEmpty { items.append(layout.words(summary, width: width)) }
            for parent in row.parents { items.append(layout.note(String(localized: .Catalog.pkgParent(parent: parent)), width: width)) }
            if !row.bundledSkills.isEmpty {
                items.append(layout.words(String(localized: .Catalog.pkgAspectSkills), width: width, weight: .semibold))
                for skill in row.bundledSkills { items.append(code(skill, width: width)) }
            }
            return .column(items, gap: 4, width: width)
        }
    }

    func publisher(_ row: CatalogReview.Package, width: CGFloat) -> MenuBox {
        let version = Self.versions(row)
        let (name, isCertified) = switch row.provenance {
        case .publisher(let publisher): (publisher.firstParty ? "CortexKit" : publisher.scope, publisher.firstParty)
        case .gitHub(let skill): (String(localized: .Catalog.pkgGithubSource(repository: skill.name.repository)), false)
        }
        let line = "\(name) · \(String(localized: .Catalog.catVersionLabel(version: version)))"
        guard isCertified else { return layout.note(line, width: width) }
        return sealed(line, spoken: String(localized: .Catalog.pkgCertifiedSpoken(version: version)), width: width)
    }

    nonisolated static func versions(_ row: CatalogReview.Package) -> String {
        let version = { CatalogPackageLabel.reviewed(version: $0, of: row.package.name) }
        return row.fromVersion.map { "\(version($0)) → \(version(row.package.version))" } ?? version(row.package.version)
    }

    private func flowCard(_ flow: CatalogReview.FlowFact, package: CatalogReview.Package, subject: CatalogReview.Subject,
                          saysAccess: Bool, canReadSource: Bool, compare: MenuBox?, open: ((Child) -> Void)?) -> MenuBox {
        let fields = flow.fields
        // The heading of the review already names its own package, version and publisher.
        let isSubject = package.package == subject.package
        let isNamed = isSubject && [subject.title, CatalogPackageLabel.title(subject.title, for: subject.package.name)].contains(fields.title)
        var items: [MenuBox] = []
        if isNamed {
            if !fields.purpose.isEmpty, fields.purpose != subject.summary { items.append(layout.words(fields.purpose, width: layout.inside)) }
        } else {
            items.append(leading("flowchart", width: layout.inside) { width in
                .column([layout.words(fields.title, width: width, style: .headline)] + (isSubject ? [] : [publisher(package, width: width)])
                    + [layout.words(fields.purpose, width: width)], gap: 4, width: width)
            })
        }
        if saysAccess { items += flowUpdateAccess(fields.update?.access) }
        items += fields.warnings.map { warning($0, width: layout.inside) }
        items += [fact(String(localized: .Catalog.pkgCanRead), access(fields.canRead)), fact(String(localized: .Catalog.pkgCanChange), access(fields.canChange))]
        items += fields.extra.compactMap { row in
            guard !row.label.isEmpty || !row.value.isEmpty else { return nil }
            return fact(row.label, row.value)
        }
        if let update = fields.update {
            if let changes = update.changes { items.append(fact(String(localized: .Catalog.pkgFlowChanges), changes)) }
            items += update.rows.map(changeRow)
        }
        if let open {
            items.append(action(String(localized: .Catalog.pkgDetails)) { open(.details(flow)) })
            if canReadSource { items.append(action(String(localized: .Catalog.pkgSourceTitle)) { open(.source(flow)) }) }
            if let compare { items.append(compare) }
        } else {
            items += details(flow)
        }
        return layout.group(items, ruleStart: layout.cardInset)
    }

    nonisolated static let noConnection = String(localized: .Catalog.pkgNoConnection)

    private func pluginCard(_ plugin: CatalogReview.PluginFact, package: CatalogReview.Package) -> MenuBox {
        var items = [leading("puzzlepiece.extension", width: layout.inside) { width in
            let title = plugin.connector?.name ?? plugin.package.name
            let detail = plugin.connector == nil ? publisher(package, width: width) : layout.note(packageVersion(package.package), width: width)
            return .column([layout.words(title, width: width, style: .headline), detail], gap: 4, width: width)
        }]
        if let connector = plugin.connector {
            items.append(servicePublisher(package))
            items.append(fact(String(localized: .Catalog.pkgUrlLabel), connector.url))
            switch connector.tools {
            case .reviewed(let reads, let writes): items += [fact(String(localized: .Catalog.pkgReadsFact), "\(reads)"), fact(String(localized: .Catalog.pkgWritesFact), "\(writes)")]
            case .fromServer: items.append(layout.words(String(localized: .Catalog.pkgToolsFromServer), width: layout.inside))
            }
        } else {
            items.append(layout.words(Self.noConnection, width: layout.inside))
        }
        items += plugin.warnings.map { warning($0, width: layout.inside) }
        if let update = plugin.update, plugin.connector != nil {
            items.append(fact(String(localized: .Catalog.pkgAccessKept), update.keepsAccess ? String(localized: .Catalog.pkgAccessYes) : String(localized: .Catalog.pkgAccessNo)))
            items += update.rows.map(changeRow)
        }
        return layout.group(items, ruleStart: layout.cardInset)
    }

    func details(_ flow: CatalogReview.FlowFact) -> [MenuBox] {
        [fact(String(localized: .Catalog.pkgRuns), flow.fields.runs), fact(String(localized: .Catalog.pkgExplanation), flow.fields.explanation),
         fact(String(localized: .Catalog.pkgAspectPackage), flow.package.name)]
    }

    func details(_ row: CatalogReview.Package) -> [MenuBox] {
        guard let skill = row.gitHubSkill else { return [] }
        let version = row.fromVersion.map { "\($0) → \(row.package.version)" } ?? row.package.version
        return [fact(String(localized: .Catalog.resourceRepository), skill.name.repository),
                code(String(localized: .Catalog.pkgAspectVersion), version), code(String(localized: .Catalog.pkgChecksum), skill.checksum)]
    }

    func changeRow(_ row: CatalogReview.ChangeRow) -> MenuBox {
        .column([layout.words(row.label, width: layout.inside, weight: .semibold),
                  fact(String(localized: .Catalog.pkgChangeLabel), row.change.label),
                  fact(String(localized: .Catalog.pkgBefore), row.before ?? "—"), fact(String(localized: .Catalog.pkgAfter), row.after ?? "—")],
                gap: 6, width: layout.inside)
    }

    /// `onlyHere` are the ticked options that count on one computer alone, and the line that says so.
    private func pickCard(_ section: CatalogReview.PickSection, votes: [String], onlyHere: (options: Set<String>, line: String)?,
                          choose: ((String, String) -> Void)?) -> MenuBox {
        let limit = section.min == section.max ? String(localized: .Catalog.pickExactly(count: String(section.min)))
            : String(localized: .Catalog.pickBetween(min: String(section.min), max: String(section.max)))
        // One answer counts for each of them. So a question for several names them here, too, as the review has them.
        let asked = section.packages.map(packageVersion)
        let instruction = asked.count == 1 ? "\(asked[0]) · \(limit)" : (asked + [limit]).joined(separator: "\n")
        var items = [layout.note(instruction, width: layout.inside)]
        if let note = section.note { items.append(layout.note(note, width: layout.inside)) }
        for option in section.options {
            let selected = votes.contains(option.id)
            let below = onlyHere.flatMap { $0.options.contains(option.id) ? $0.line : nil }
            let row = leading(selected ? "checkmark.circle.fill" : "circle", width: layout.inside) { width in
                let label = layout.words(option.label, width: width)
                guard let below else { return label }
                return .column([label, layout.note(below, width: width)], gap: 3, width: width)
            }
            let spoken = [option.label, below].compactMap(\.self).joined(separator: ", ")
            guard let choose else {
                items.append(row.combined(spoken, traits: selected ? [.staticText, .selected] : .staticText))
                continue
            }
            let button = row.action(spoken, enabled: selected || votes.count < section.max) { choose(section.key, option.id) }
            items.append(MenuBox(size: button.size) {
                let view = button.make()
                if selected { view.accessibilityTraits.insert(.selected) }
                // Equal option labels can represent different choices in different sections.
                view.accessibilityHint = section.label
                return view
            })
        }
        return self.section(section.label, items)
    }
}
