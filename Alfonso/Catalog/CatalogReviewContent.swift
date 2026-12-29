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

    enum FirstTab: Equatable {
        case changes, overview

        init?(_ change: CatalogReview.Change) {
            switch change {
            case .add: self = .overview
            case .update: self = .changes
            case .approveHere, .updateGitHub: return nil
            }
        }

        var title: String {
            switch self {
            case .changes: String(localized: .Catalog.pkgFlowChanges)
            case .overview: String(localized: .Catalog.pkgOverview)
            }
        }
    }

    struct Pages {
        var single: [MenuBox] = []
        var first: [MenuBox] = []
        var details: [MenuBox] = []
        var firstEnd: [MenuBox] = []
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
        pages(review, previous: previous, selections: selections, flowAccess: flowAccess, allowFlowAccess: allowFlowAccess,
              approvalComputer: approvalComputer, signIns: signIns, canReadSource: canReadSource, canCompare: canCompare,
              keyActions: keyActions, openKey: openKey, showAllUsers: showAllUsers, open: open, choose: choose).single
    }

    func pages(_ review: CatalogReview, firstTab: FirstTab? = nil, previous: CatalogReview? = nil, selections: [String: [String]] = [:],
               flowAccess: Set<CatalogReview.PackageVersion> = [], allowFlowAccess: ((CatalogReview.PackageVersion, Bool) -> Void)? = nil,
               approvalComputer: String? = nil, signIns: CatalogSignIns? = CatalogSignIns(),
               canReadSource: Bool = false, canCompare: Bool = false,
               keyActions: [String: KeyAction] = [:], openKey: ((KeyAction) -> Void)? = nil, showAllUsers: (() -> Void)? = nil,
               showUsage: (() -> Void)? = nil, open: ((Child) -> Void)? = nil, choose: ((String, String) -> Void)? = nil) -> Pages {
        var pages = Pages()
        // Keep the full page in the same order for readers who aren't making a decision.
        func add(_ boxes: [MenuBox], to tab: WritableKeyPath<Pages, [MenuBox]>) {
            pages.single += boxes
            if firstTab != nil { pages[keyPath: tab] += boxes }
        }
        if let previous { add(changes(from: previous, to: review), to: \.first) }
        // Each updated package shows its two versions where it is described, with the way to compare their files. The computer
        // can compare the archives of two published versions, but holds no archive of a skill from GitHub.
        var offersComparison = false
        func compare(_ package: String) -> MenuBox? {
            guard canCompare, let open, CatalogGitHubSkillName(package) == nil,
                  let row = review.update?.rows.first(where: { $0.package == package }) else { return nil }
            offersComparison = true
            return action(String(localized: .Catalog.pkgCompareTitle)) { open(.compare(row)) }
        }
        let flowCards = Set(review.sections.flatMap { section -> [CatalogReview.PackageVersion] in
            if case .flows(let facts) = section.content { facts.map(\.package) } else { [] }
        })
        if case .proposal(let requester) = review.origin {
            add([layout.note(String(localized: .Catalog.pkgRequestedBy(agent: agentName(requester))))], to: \.first)
        }
        let subject = review.subject
        if let row = review.packages.first(where: { $0.package == subject.package }) {
            let title = row.gitHubSkill?.name.skill ?? CatalogPackageLabel.title(subject.title, for: subject.package.name)
            let original = header(row, title: title, summary: subject.summary, width: layout.width)
            pages.single.append(original)
            if firstTab != nil {
                pages.first.append(header(row, title: title, summary: firstTab == .overview ? subject.summary : "",
                                          width: layout.width, versionFirst: true, technical: false))
                pages.details.append(original)
            }
            if row.publisher?.firstParty == false { add([warning(outsidePublisher)], to: \.first) }
            if !flowCards.contains(row.package), let compare = compare(row.package.name) {
                add([layout.group([compare])], to: \.details)
            }
        }

        // What the person has to allow stands before everything that only informs.
        if let allowFlowAccess {
            for flow in review.flowsGainingAccess ?? [] {
                guard let fact = review.flowFact(of: flow), let access = fact.fields.update?.access else { continue }
                add([allowAccess(access, title: fact.fields.title, tick: .init(isOn: flowAccess.contains(flow)) {
                    allowFlowAccess(flow, $0)
                })], to: \.first)
            }
        }

        let accessPosition = pages.first.endIndex
        var accessBoxes: [MenuBox] = []
        var confirmedNoGrowth = Set<CatalogReview.PackageVersion>()
        let groups: [(String, [CatalogReview.Package])]
        if case .approveHere = review.change {
            // The selected package can already be approved while a dependency still needs approval on this computer.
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
            var hasTechnicalRows = false
            func packageRow(_ row: CatalogReview.Package, technical: Bool) -> MenuBox {
                if row.package == subject.package { return layout.words(packageVersion(row.package), width: layout.inside) }
                var rows = [header(row, title: row.gitHubSkill?.name.skill ?? row.package.name, summary: row.summary, width: layout.inside)]
                if row.publisher?.firstParty == false { rows.append(warning(outsidePublisher, width: layout.inside)) }
                if let skill = row.gitHubSkill {
                    // Nobody has signed it. One that only leaves needs no warning.
                    if row.status != .removed {
                        rows.append(warning(String(localized: .Catalog.pkgGithubWarning(repository: skill.name.repository)), width: layout.inside))
                    }
                    if technical {
                        hasTechnicalRows = true
                        if let open { rows.append(action(String(localized: .Catalog.pkgDetails)) { open(.skill(row)) }) } else { rows += details(row) }
                    }
                }
                if technical, !flowCards.contains(row.package), let compare = compare(row.package.name) {
                    hasTechnicalRows = true
                    rows.append(compare)
                }
                return .column(rows, gap: 8, width: layout.inside)
            }
            let group = section(title, packages.map { packageRow($0, technical: true) })
            pages.single.append(group)
            if firstTab != nil {
                if packages.allSatisfy({ $0.status == .present }) {
                    pages.details.append(group)
                } else {
                    // The dependencies and their warnings belong with the decision. Technical actions stay in Details.
                    pages.first.append(hasTechnicalRows ? section(title, packages.map { packageRow($0, technical: false) }) : group)
                    if hasTechnicalRows { pages.details.append(group) }
                }
            }
        }

        var inlineSignIns = Set<CatalogReview.PackageVersion>()
        for section in review.sections {
            switch section.content {
            case .text(let text, let packages):
                let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let associations = packages.filter { !firstLine.hasSuffix("(\($0.name) · version \($0.version))") }
                let card = self.section(section.label, associations.map { layout.note(packageVersion($0), width: layout.inside) }
                    + [layout.words(text, width: layout.inside)])
                add([card], to: \.details)
                // Free text has no access verdict. Keep the whole disclosure on the decision tab for every changed package it covers.
                if firstTab != nil && review.packages.contains(where: {
                    ($0.status == .added || $0.status == .updated) && packages.contains($0.package)
                }) {
                    accessBoxes.append(card)
                }
            case .flows(let facts):
                // The review's own flow is what the page is about, so it needs no heading.
                if facts.contains(where: { $0.package != subject.package }) { add([heading(section.label)], to: \.details) }
                for flow in facts {
                    guard let row = review.packages.first(where: { $0.package == flow.package }) else { continue }
                    let isAsked = allowFlowAccess != nil && review.flowsGainingAccess?.contains(row.package) == true
                    let comparison = compare(row.package.name)
                    let saysAccess = review.reviewsFlowUpdate(row) && !isAsked
                    add([flowCard(flow, package: row, subject: subject, saysAccess: saysAccess,
                                  canReadSource: canReadSource, compare: comparison, open: open)], to: \.details)
                    guard firstTab != nil else { continue }
                    let access = flow.fields.update?.access
                    if row.status == .updated, let access, !access.wider, !access.clearsValues {
                        confirmedNoGrowth.insert(row.package)
                    }
                    if row.status == .updated, access?.canBeAllowed != true || (access?.wider == true && !isAsked) {
                        accessBoxes.append(flowCard(flow, package: row, subject: subject, saysAccess: true,
                                                    canReadSource: false, compare: nil, open: nil, includesActions: false, saysNoMore: false))
                    } else if row.status == .added {
                        accessBoxes.append(flowCard(flow, package: row, subject: subject, saysAccess: false,
                                                    canReadSource: false, compare: nil, open: nil, technical: false))
                    } else {
                        accessBoxes += flow.fields.warnings.map { warning($0) }
                    }
                }
            case .plugins(let facts):
                if facts.contains(where: { !$0.reviewsAccess }) { add([heading(section.label)], to: \.details) }
                for plugin in facts {
                    guard let row = review.packages.first(where: { $0.package == plugin.package }) else { continue }
                    let isSubject = row.package == subject.package
                    let subjectTitle = isSubject ? CatalogPackageLabel.title(subject.title, for: subject.package.name) : nil
                    if plugin.reviewsAccess {
                        // A missing key is added from "Connect what it needs", so the plugin stays listed there.
                        let needsKey = plugin.needs.contains { $0.resource == nil && signIns?.providers[$0.provider]?.status == .needsKey }
                        if !needsKey { inlineSignIns.insert(row.package) }
                        add(accountAccess(plugin, package: row, subjectTitle: subjectTitle, signIns: signIns), to: \.details)
                    } else {
                        add([pluginCard(plugin, package: row)], to: \.details)
                    }
                    guard firstTab != nil else { continue }
                    let changed = plugin.update.map { update in
                        !update.keepsAccess || !update.added.isEmpty || !update.removed.isEmpty || update.removedConnector != nil
                            || update.removedSignIn != nil || !update.actions.isEmpty || !update.connectionChanges.isEmpty || !update.rows.isEmpty
                    }
                    if row.status == .updated, let update = plugin.update,
                       update.added.isEmpty, update.actions.allSatisfy({ $0.change == .removed }),
                       update.connectionChanges.isEmpty, update.rows.isEmpty,
                       update.keepsAccess || update.removedConnector != nil || update.removedSignIn != nil || !update.removed.isEmpty {
                        confirmedNoGrowth.insert(row.package)
                    }
                    if row.status == .updated, changed != false {
                        accessBoxes += plugin.reviewsAccess || changed == true
                            ? accountAccess(plugin, package: row, subjectTitle: subjectTitle, signIns: signIns)
                            : [pluginCard(plugin, package: row)]
                    } else if row.status == .added {
                        accessBoxes += plugin.reviewsAccess
                            ? accountAccess(plugin, package: row, subjectTitle: subjectTitle, signIns: signIns, technical: false)
                            : [pluginCard(plugin, package: row, technical: false)]
                    } else {
                        accessBoxes += plugin.warnings.map { warning($0) }
                    }
                }
            }
        }

        let updated = review.packages.filter { $0.status == .updated }
        if firstTab == .changes, !updated.isEmpty, updated.allSatisfy({ confirmedNoGrowth.contains($0.package) }) {
            accessBoxes.insert(noAdditionalAccess(), at: 0)
        }
        pages.first.insert(contentsOf: accessBoxes, at: accessPosition)
        if let update = review.update {
            let usage = usageCard(update.usage, showAll: showAllUsers)
            add([MenuBox(size: usage.size) {
                let view = usage.make()
                view.tag = Self.usageCardTag
                return view
            }], to: \.details)
        }
        // A shared provider can still serve another package in this review.
        // Only omit the consumers whose sign-in is shown beside their permissions.
        let remaining = review.connectionGroups.compactMap { need, packages -> (CatalogReview.Connection.Need, [CatalogReview.PackageVersion])? in
            let others = packages.filter { !inlineSignIns.contains($0) }
            return others.isEmpty ? nil : (need, others)
        }
        if !remaining.isEmpty {
            let sharedNames = Self.providersSharingNames(in: review, signIns: signIns)
            let connections = section(String(localized: .Catalog.pkgConnectHeading), remaining.map { need, packages in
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
            })
            add([connections, layout.note(inlineSignIns.isEmpty ? String(localized: .Catalog.pkgApproveBeforeAll)
                                          : String(localized: .Catalog.pkgApproveBeforeSome))], to: \.first)
        }
        let picks = review.picks.map { pick in
            let votes = selections[pick.key] ?? []
            // With a single computer nobody has to read that a permission counts on that one alone.
            let onlyHere = names.computers.count < 2 ? nil : approvalComputer.map {
                (Set(review.allowedOnlyHere(votes, in: pick)), CatalogReviewTicksWords.onlyOn($0))
            }
            return pickCard(pick, votes: votes, onlyHere: onlyHere, choose: choose)
        }
        add(picks, to: \.first)
        if let firstTab {
            pages.firstEnd += changelog(review, tab: firstTab, offersComparison: offersComparison)
            if firstTab == .changes, let usage = review.update?.usage, let showUsage {
                pages.firstEnd.append(usageLink(usage, show: showUsage))
            }
        }
        return pages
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

    private func header(_ row: CatalogReview.Package, title: String, summary: String, width: CGFloat,
                        versionFirst: Bool = false, technical: Bool = true) -> MenuBox {
        let id = CatalogPackageID(kind: row.kind.rawValue, name: row.package.name)
        return leading(id.symbol, width: width, logoHash: logoHashes[id]) { width in
            var items = [layout.words(title, width: width, style: .headline), publisher(row, width: width, versionFirst: versionFirst)]
            // A GitHub skill's name repeats its title and the repository in the line above.
            if technical, title != row.package.name, row.gitHubSkill == nil { items.append(code(row.package.name, width: width)) }
            if !summary.isEmpty { items.append(layout.words(summary, width: width)) }
            guard technical else { return .column(items, gap: 4, width: width) }
            for parent in row.parents { items.append(layout.note(String(localized: .Catalog.pkgParent(parent: parent)), width: width)) }
            if !row.bundledSkills.isEmpty {
                items.append(layout.words(String(localized: .Catalog.pkgAspectSkills), width: width, weight: .semibold))
                for skill in row.bundledSkills { items.append(code(skill, width: width)) }
            }
            return .column(items, gap: 4, width: width)
        }
    }

    func publisherName(_ row: CatalogReview.Package) -> String {
        switch row.provenance {
        case .publisher(let publisher): publisher.firstParty ? "CortexKit" : publisher.scope
        case .gitHub(let skill): String(localized: .Catalog.pkgGithubSource(repository: skill.name.repository))
        }
    }

    func publisher(_ row: CatalogReview.Package, width: CGFloat, versionFirst: Bool = false) -> MenuBox {
        let version = Self.versions(row)
        let name = publisherName(row)
        let label = String(localized: .Catalog.catVersionLabel(version: version))
        if versionFirst { return layout.note("\(label) · \(name)", width: width) }
        let line = "\(name) · \(label)"
        guard row.publisher?.firstParty == true else { return layout.note(line, width: width) }
        return sealed(line, spoken: String(localized: .Catalog.pkgCertifiedSpoken(version: version)), width: width)
    }

    nonisolated static func versions(_ row: CatalogReview.Package) -> String {
        let version = { CatalogPackageLabel.reviewed(version: $0, of: row.package.name) }
        return row.fromVersion.map { "\(version($0)) → \(version(row.package.version))" } ?? version(row.package.version)
    }

    private func flowCard(_ flow: CatalogReview.FlowFact, package: CatalogReview.Package, subject: CatalogReview.Subject,
                          saysAccess: Bool, canReadSource: Bool, compare: MenuBox?, open: ((Child) -> Void)?,
                          technical: Bool = true, includesActions: Bool = true, saysNoMore: Bool = true) -> MenuBox {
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
        if saysAccess { items += flowUpdateAccess(fields.update?.access, saysNoMore: saysNoMore) }
        items += fields.warnings.map { warning($0, width: layout.inside) }
        items += [fact(String(localized: .Catalog.pkgCanRead), access(fields.canRead)), fact(String(localized: .Catalog.pkgCanChange), access(fields.canChange))]
        guard technical else { return layout.group(items, ruleStart: layout.cardInset) }
        items += fields.extra.compactMap { row in
            guard !row.label.isEmpty || !row.value.isEmpty else { return nil }
            return fact(row.label, row.value)
        }
        if let update = fields.update {
            if let changes = update.changes { items.append(fact(String(localized: .Catalog.pkgFlowChanges), changes)) }
            items += update.rows.map(changeRow)
        }
        if includesActions, let open {
            items.append(action(String(localized: .Catalog.pkgDetails)) { open(.details(flow)) })
            if canReadSource { items.append(action(String(localized: .Catalog.pkgSourceTitle)) { open(.source(flow)) }) }
            if let compare { items.append(compare) }
        } else if includesActions {
            items += details(flow)
        }
        return layout.group(items, ruleStart: layout.cardInset)
    }

    nonisolated static let noConnection = String(localized: .Catalog.pkgNoConnection)

    private func pluginCard(_ plugin: CatalogReview.PluginFact, package: CatalogReview.Package, technical: Bool = true) -> MenuBox {
        var items = [leading("puzzlepiece.extension", width: layout.inside) { width in
            let title = plugin.connector?.name ?? plugin.package.name
            let detail = plugin.connector == nil ? publisher(package, width: width) : layout.note(packageVersion(package.package), width: width)
            return .column([layout.words(title, width: width, style: .headline), detail], gap: 4, width: width)
        }]
        if let connector = plugin.connector {
            if technical {
                items.append(servicePublisher(package))
                items.append(fact(String(localized: .Catalog.pkgUrlLabel), connector.url))
            }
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
