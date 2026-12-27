import UIKit

@MainActor enum CatalogPageLayout {
    static func warning(_ text: String, layout: HiringLayout) -> MenuBox {
        layout.row(leading: .icon("exclamationmark.triangle.fill", size: 15, color: PaperPalette.amber)) {
            layout.words(text, width: $0)
        }.inset(x: layout.cardInset, top: 12, bottom: 12, width: layout.width)
            .card(.init(radius: 16, fill: PaperPalette.amberWash,
                        border: .init(width: 1, color: PaperPalette.amberLine), shadow: nil))
    }

    static func fact(_ fact: CatalogFact, layout: HiringLayout) -> MenuBox {
        let left = layout.inside * 0.36
        let stacked = layout.category.isAccessibilityCategory
        let label = layout.words(fact.label, width: stacked ? layout.inside : left, color: PaperPalette.inkSoft)
        let value = layout.words(fact.value, width: stacked ? layout.inside : layout.inside - left - 12)
        if stacked { return .column([label, value], gap: 4, width: layout.inside) }
        return .positioned([(label, .zero), (value, .init(x: left + 12, y: 0))], width: layout.inside,
                           height: max(label.size.height, value.size.height))
    }
}

final class CatalogPackagePage: MenuScrollPage {
    private let model: CatalogSessionModel
    private let packageID: CatalogPackageID
    private let creature: (String) -> UIImage?
    private let reviewLifetime: CatalogReviewLifetime?
    private var appeared = false
    /// The versions whose long list of Fonsos the person asked to see whole, by computer and version.
    private var allUsers: Set<[String]> = []

    init(model: CatalogSessionModel, packageID: CatalogPackageID,
         creature: @escaping (String) -> UIImage? = { _ in nil }, onBack: @escaping () -> Void) {
        self.model = model
        self.packageID = packageID
        self.creature = creature
        reviewLifetime = model.reviewAccountLifetime
        super.init()
        close = onBack
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(model.package(packageID)?.displayTitle ?? packageID.name)
        scroll.rowGap = 20
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        if model.hasReviewNotice(for: packageID), let link = model.pendingReviewLink(for: packageID) {
            showReview(link)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appeared = false
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let content = model.content
        let names = model.names
        let reviewContent = CatalogReviewContent(layout: layout, names: names)
        let pending = canShowReview ? model.pendingReviewLink(for: packageID) : nil
        guard let row = content.packages.first(where: { $0.id == packageID }) else {
            setBar(pending?.title ?? packageID.name)
            return reviewEntry(reviewContent, pending: pending) ?? [layout.note(String(localized: .Catalog.catPackageUnavailable))]
        }
        setBar(row.displayTitle)
        let id = row.id
        let icon = MenuBox.catalogLogo(row.logoHash, symbol: id.symbol, size: 19, color: PaperPalette.ink)
        var overview = [MenuBox.line([icon, layout.words(id.kindLabel, width: width - icon.size.width - 8,
                                                        style: .headline)], gap: 8)]
        if let summary = row.listing?.summary { overview.append(layout.words(summary, width: width, style: .body)) }
        overview.append(.text(id.name, PaperText.font(.caption1, category: category, design: .monospaced),
                              PaperPalette.inkSoft, width: width))
        var boxes: [MenuBox] = [.column(overview, gap: 6, width: width)]

        if let status = reviewEntry(reviewContent, pending: pending) {
            boxes += status
        } else if canShowReview, let offer = model.reviewOffer(for: id) {
            let link = CatalogReviewStore.Link(package: id, title: row.displayTitle)
            let title = offer.target.change.isUpdate ? String(localized: .Catalog.catReviewUpdate) : String(localized: .Catalog.catReviewInstall)
            boxes.append(reviewContent.capsule(title, primary: true) { [weak self] in
                self?.showReview(link, offer: offer)
            })
        }

        if let listing = row.listing {
            if content.browseStatus == .stale || content.browseStatus == .partial, let line = content.browseStatus.line {
                boxes.append(layout.note(line))
            }
            let published = CatalogPublishedContent(listing: listing, id: id)
            if let warning = published.publisherWarning { boxes.append(CatalogPageLayout.warning(warning, layout: layout)) }
            boxes.append(layout.group(published.facts.map { CatalogPageLayout.fact($0, layout: layout) }, ruleStart: 16))
            var tools = published.toolFacts.map { CatalogPageLayout.fact($0, layout: layout) }
            if let note = published.toolNote { tools.append(layout.words(note, width: layout.inside)) }
            if !tools.isEmpty { boxes.append(layout.section(String(localized: .Catalog.approvalCapabilities), tools)) }
        }

        if !row.computerEvidenceComplete || !row.uses.isComplete {
            boxes.append(layout.note(String(localized: .Catalog.catComputerPartial)))
        }
        for installation in row.installations {
            let versions = installation.versions.map {
                versionRow(CatalogVersionContent(version: $0, installation: installation, names: names),
                           heading: row.displayTitle, computerKey: installation.computerKey, review: reviewContent)
            }
            boxes.append(layout.section(String(localized: .Catalog.connOnComputer(computer: names.computerName(installation.computerKey))), versions))
        }

        if id.kind == "ability", !row.versions.isEmpty {
            boxes.append(layout.note(String(localized: .Catalog.catRemoveAbility)))
        }
        let agents = row.uses.people(names: names).filter { $0.kind == .agent }
        if id.kind == "persona", !agents.isEmpty {
            let people = ListFormatter.localizedString(byJoining: agents.map(\.label))
            boxes.append(layout.note(String(localized: .Catalog.catRemovePersona(people: people))))
        }
        return boxes
    }

    private var canShowReview: Bool {
        let current = model.reviewAccountLifetime
        return reviewLifetime === current && current?.isLive == true
    }

    private func reviewEntry(_ content: CatalogReviewContent, pending link: CatalogReviewStore.Link?) -> [MenuBox]? {
        guard let link else { return nil }
        guard let pending = model.pendingReview(for: packageID) else { return [] }
        let (title, enabled) = switch pending {
        case .applying: (model.pendingChange(for: packageID)?.savingTitle ?? String(localized: .Catalog.pkgSavingSelection), true)
        case .ambiguous(_, _, let canCheck, let checking, _): (String(localized: .Catalog.pkgCheckStatus), canCheck || checking)
        }
        return [content.capsule(title, primary: true, enabled: enabled) { [weak self] in
            self?.showReview(link)
        }]
    }

    private func showReview(_ link: CatalogReviewStore.Link, offer: CatalogReviewOffer? = nil) {
        // A control can outlive its page during a navigation transition.
        guard canShowReview, appeared, viewIfLoaded?.window?.isKeyWindow == true, navigationController?.visibleViewController === self,
              presentedViewController == nil, model.selection == .package(link.package),
              let decision = model.reviewModel(for: link) else { return }
        if let offer {
            guard decision.open(offer) != nil else { return }
        } else {
            decision.openPending(consumeNotice: false)
            guard decision.state != .closed else { return }
        }
        present(CatalogReviewSheet(model: decision, names: { [weak model] in model?.names ?? .init() },
                                   logoHashes: model.content.logoHashes, creature: creature), animated: true)
    }

    /// "Version 9.0.4" with its seal, and across from it whether it can be used.
    private func versionHeading(_ content: CatalogVersionContent, layout: HiringLayout) -> MenuBox {
        let (symbol, color) = switch content.readiness {
        case .ready: ("checkmark.circle.fill", PaperPalette.moss)
        case .needsApproval: ("exclamationmark.circle", PaperPalette.warning)
        case .waiting: ("clock", PaperPalette.inkSoft)
        case .unavailable: ("minus.circle", PaperPalette.inkSoft)
        case .unknown: ("questionmark.circle", PaperPalette.inkSoft)
        }
        let icon = MenuBox.icon(symbol, size: 15, color: color)
        let status = MenuBox.line([icon, layout.words(content.readiness.label, width: layout.inside - icon.size.width - 5)], gap: 5)
        let version = content.version.version
        let title = String(localized: .Catalog.catVersionLabel(version: version))
        func named(_ width: CGFloat) -> MenuBox {
            guard content.version.isCertified else { return layout.words(title, width: width, weight: .semibold) }
            let seal = MenuBox.icon("checkmark.seal.fill", size: 13, color: PaperPalette.inkSoft)
            return .line([layout.words(title, width: width - seal.size.width - 5, weight: .semibold), seal], gap: 5)
                .combined(String(localized: .Catalog.catVersionVerified(version: version)))
        }
        let beside = layout.inside - status.size.width - 12
        guard !layout.category.isAccessibilityCategory, named(10_000).size.width <= beside else {
            return .column([named(layout.inside), status], gap: 5, width: layout.inside)
        }
        return layout.row(trailing: status) { _ in named(beside) }
    }

    private func versionRow(_ content: CatalogVersionContent, heading: String, computerKey: String,
                            review: CatalogReviewContent) -> MenuBox {
        let layout = review.layout
        let version = content.version
        var boxes = [versionHeading(content, layout: layout)]
        if version.title != nil, version.displayTitle != heading {
            boxes.append(layout.words(version.displayTitle, width: layout.inside))
        }
        if let scope = version.publisherScope, scope != packageID.scope { boxes.append(layout.note(scope, width: layout.inside)) }
        if let waiting = content.readiness.waitingLine { boxes.append(layout.note(waiting, width: layout.inside)) }
        for line in [content.readiness.removalLabel, content.automaticHistory, content.selectionMatters ? content.selectionLine : nil,
                     content.evidenceLine].compactMap({ $0 }) {
            boxes.append(layout.note(line, width: layout.inside))
        }
        if let line = content.updateLine {
            boxes.append(layout.words(line, width: layout.inside, weight: .semibold).inset(top: 6))
            if let reason = content.updateReason { boxes.append(layout.note(reason, width: layout.inside)) }
        }
        if let line = content.useLine { boxes.append(layout.note(line, width: layout.inside).inset(top: 6)) }
        let key = [computerKey, version.id.package.name, version.version]
        boxes += CatalogUserChips(layout: layout, creature: creature).rows(
            content.people.map(CatalogUserChips.User.init), showAll: allUsers.contains(key) ? nil : { [weak self] in
                self?.allUsers.insert(key)
                self?.refresh()
            })
        if canShowReview, let id = content.approvalID,
           let offer = model.approvalOffer(for: id, on: computerKey) {
            let link = CatalogReviewStore.Link(package: id.package, title: version.displayTitle)
            let computer = review.names.computerName(computerKey)
            boxes.append(review.action(String(localized: .Catalog.catReviewOn(computer: computer))) { [weak self] in
                self?.showReview(link, offer: offer)
            })
        }
        return .column(boxes, gap: 5, width: layout.inside)
    }
}

final class CatalogDirectoryPage: MenuScrollPage {
    private let model: CatalogSessionModel
    private let index: Int

    init(model: CatalogSessionModel, index: Int, onBack: @escaping () -> Void) {
        self.model = model
        self.index = index
        super.init()
        close = onBack
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 20
        setBar(model.directoryEntry(index)?.name ?? String(localized: .Catalog.catDirectoryEntry))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let entry = model.directoryEntry(index) else {
            setBar(String(localized: .Catalog.catDirectoryEntry))
            return []
        }
        setBar(entry.name ?? String(localized: .Catalog.catDirectoryEntry))
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let icon = MenuBox.icon("puzzlepiece.extension", size: 19, color: PaperPalette.ink)
        let label = layout.words(String(localized: .Catalog.catDirectoryEntry), width: width - icon.size.width - 8, style: .headline)
        var heading = [MenuBox.line([icon, label], gap: 8)]
        if let name = entry.name { heading.append(layout.words(name, width: width, style: .body)) }
        return [.column(heading, gap: 6), CatalogPageLayout.warning(CatalogDirectoryEntry.reviewWarning, layout: layout),
                layout.group(entry.facts.map { CatalogPageLayout.fact($0, layout: layout) }, ruleStart: 16)]
    }
}
