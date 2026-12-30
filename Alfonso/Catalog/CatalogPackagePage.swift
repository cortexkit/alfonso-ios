import SignedKit
import UIKit

@MainActor enum CatalogPageLayout {
    static func warning(_ layout: HiringLayout, _ words: (CGFloat) -> MenuBox) -> MenuBox {
        layout.row(leading: .icon("exclamationmark.triangle.fill", size: 15, color: PaperPalette.amber), body: words)
            .inset(x: layout.cardInset, top: 12, bottom: 12, width: layout.width)
            .card(.init(radius: 16, fill: PaperPalette.amberWash, border: .init(width: 1, color: PaperPalette.amberLine), shadow: nil))
    }
}

/// What a package is, how it stands on each computer, and the way to install or update it.
final class CatalogPackagePage: MenuScrollPage {
    typealias Rules = CatalogRules

    private let driver: CatalogDriver
    private let key: Rules.PackageKey
    private let logoStore: CatalogLogoStore
    private let creature: (String) -> UIImage?
    private var isOpen = false
    /// The versions whose long list of Fonsos the person asked to see whole, by computer and version. The package itself has an empty one.
    private var allUsers: Set<[String]> = []

    init(driver: CatalogDriver, key: Rules.PackageKey, logoStore: CatalogLogoStore = .shared, creature: @escaping (String) -> UIImage? = { _ in nil },
         onBack: @escaping () -> Void) {
        (self.driver, self.key, self.logoStore, self.creature) = (driver, key, logoStore, creature)
        super.init()
        close = onBack
        driver.opens(key)
        isOpen = true
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { if isOpen { driver.closes(key) } }

    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(key.name)
        scroll.rowGap = 20
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let text = CatalogText(layout: layout, text: CauseText(now: .now))
        switch driver.package(key) {
        case let .page(page): return boxes(page, text)
        case let .missing(missing): return missing.words.map { text.words($0, width: width, color: PaperPalette.inkSoft) }
        case .other, nil: return []
        }
    }

    private func boxes(_ page: Rules.PackagePage, _ text: CatalogText) -> [MenuBox] {
        let layout = text.layout, width = layout.width
        setBar(text.string(page.title))
        let icon = MenuBox.catalogLogo(page.picture.flatMap(CatalogLogoHash.init), symbol: key.symbol, size: 19, color: PaperPalette.ink, store: logoStore)
        var overview = [MenuBox.line([icon, text.words(page.kind, width: width - icon.size.width - 8, style: .headline)], gap: 8)]
        if let summary = page.summary { overview.append(text.words(summary, width: width, style: .body)) }
        overview.append(.text(text.string(page.name), PaperText.font(.caption1, category: layout.category, design: .monospaced), PaperPalette.inkSoft, width: width))
        var boxes: [MenuBox] = [.column(overview, gap: 6, width: width)]

        boxes += underWay(text)
        switch page.button {
        case let .review(words, tap): boxes.append(button(words, text, isPrimary: true, tap: tap))
        case let .checking(words), let .not(words): boxes.append(text.note(words, width: width))
        case .nothing, .other: break
        }
        if let outside = page.outside { boxes.append(text.warning(outside)) }
        boxes += page.public.map { text.note($0, width: width) }
        if !page.facts.isEmpty { boxes.append(layout.group(page.facts.map(text.fact), ruleStart: layout.cardInset)) }
        if let tools = page.tools {
            boxes.append(layout.section(text.string(tools.title), tools.facts.map(text.fact) + (tools.note.map { [text.words($0)] } ?? [])))
        }
        boxes += computers(page, text)
        if let remove = page.remove { boxes.append(text.note(remove, width: width)) }
        return boxes
    }

    // MARK: The review

    /// What the person has said yes to and that isn't over, or whose end they haven't seen. The sheet opens again where it was.
    private func underWay(_ text: CatalogText) -> [MenuBox] {
        let layout = text.layout
        let rows = driver.underWay(key).map { run -> MenuBox in
            let sign: MenuBox = run.isInstalling ? .spinner(category: layout.category)
                : .icon(run.isSaved ? "checkmark.circle.fill" : "exclamationmark.circle", size: 17, color: run.isSaved ? PaperPalette.moss : PaperPalette.amber)
            let row = layout.row(leading: sign, trailing: layout.chevron()) { width in
                .column([text.words(run.title, width: width, weight: .semibold), text.note(run.state, width: width)], gap: 3)
            }
            return row.action([run.title, run.state].map(text.string).joined(separator: ", ")) { [weak self] in self?.review(run.tap) }
        }
        return rows.isEmpty ? [] : [layout.group(rows, ruleStart: 48)]
    }

    private func button(_ words: SharedSentence, _ text: CatalogText, isPrimary: Bool, tap: Rules.Tap?) -> MenuBox {
        let layout = text.layout, title = text.string(words), width = isPrimary ? layout.width : layout.inside
        let font = PaperText.font(.subheadline, category: layout.category, weight: .semibold)
        let label = MenuBox.text(title, font, isPrimary ? PaperPalette.paper : PaperPalette.ink, width: width - 36, alignment: .center)
        let height = max(44, label.size.height + 20)
        let face = label.inset(top: (height - label.size.height) / 2, bottom: (height - label.size.height) / 2, width: width, centered: true)
            .card(.init(radius: height / 2, fill: isPrimary ? PaperPalette.ink : PaperPalette.card,
                        border: .init(width: isPrimary ? 0 : 1, color: isPrimary ? .clear : PaperPalette.inkFaint.withAlphaComponent(0.6)), shadow: nil))
        return face.action(title, enabled: tap != nil) { [weak self] in if let tap { self?.review(tap) } }.speaking(words.language)
    }

    private func review(_ tap: Rules.Tap) {
        // A button can outlive its page during a transition.
        guard viewIfLoaded?.window?.isKeyWindow == true, navigationController?.visibleViewController === self, presentedViewController == nil else { return }
        driver.review(key, tap)
        guard driver.sheet != nil else { return }
        present(CatalogReviewSheet(driver: driver, logoStore: logoStore, creature: creature), animated: true)
    }

    // MARK: The computers

    /// A computer that has something of it gets a card of its own. The others stand together below.
    private func computers(_ page: Rules.PackagePage, _ text: CatalogText) -> [MenuBox] {
        let layout = text.layout
        let own = page.computers.filter { !$0.versions.isEmpty || $0.trouble != nil || $0.review != nil || !$0.check.isEmpty }
        let others = page.computers.filter { computer in !own.contains { $0.key == computer.key } }
        var boxes = own.map { computer in
            layout.section(text.string(computer.name), rows(of: computer, title: page.title, text))
        }
        if !others.isEmpty {
            let rows = others.map { computer in
                text.fact(.init(label: computer.name, values: [computer.state, computer.seen].compactMap { $0 }.map(Rules.Line.ours)))
            }
            boxes.append(layout.section(text.string(page.onComputers), rows))
        }
        return boxes
    }

    private func rows(of computer: Rules.PackageComputer, title: Rules.Line, _ text: CatalogText) -> [MenuBox] {
        let layout = text.layout
        var rows = computer.versions.enumerated().map { index, version in
            row(version, of: computer, title: title, isLast: index == computer.versions.count - 1, text)
        }
        var about: [MenuBox] = []
        // With one version its own state says it already.
        if computer.versions.map(\.state) != [computer.state] { about.append(text.words(computer.state)) }
        about += [computer.seen, computer.trouble, computer.chosen].compactMap { $0 }.map { text.note($0) }
        about += computer.check.map { check in
            guard let whom = check.whom else { return text.note(check.words) }
            return .column([text.note(check.words), layout.note(text.string(whom), width: layout.inside)], gap: 2)
        }
        if computer.versions.isEmpty, let review = computer.review { about.append(button(review, text, isPrimary: false, tap: computer.tap)) }
        if !about.isEmpty { rows.append(.column(about, gap: 5, width: layout.inside)) }
        return rows
    }

    /// "Version 9.0.4" with its seal, and across from it whether it can be used.
    private func heading(_ version: Rules.Version, _ text: CatalogText) -> MenuBox {
        let layout = text.layout
        let (symbol, color) = switch version.standing {
        case .ready: ("checkmark.circle.fill", PaperPalette.moss)
        case .needsApproval: ("exclamationmark.circle", PaperPalette.warning)
        case .notReady: ("clock", PaperPalette.inkSoft)
        case .notAvailable, .notInstalled, .offline: ("minus.circle", PaperPalette.inkSoft)
        case .unknown, .other: ("questionmark.circle", PaperPalette.inkSoft)
        }
        let icon = MenuBox.icon(symbol, size: 15, color: color)
        let state = MenuBox.line([icon, text.words(version.state, width: layout.inside - icon.size.width - 5)], gap: 5)
        let name = text.string(version.version)
        func named(_ width: CGFloat) -> MenuBox {
            guard version.by?.certified != nil else { return text.words(version.version, width: width, weight: .semibold) }
            let seal = MenuBox.icon("checkmark.seal.fill", size: 13, color: PaperPalette.inkSoft)
            return .line([text.words(version.version, width: width - seal.size.width - 5, weight: .semibold), seal], gap: 5)
                .combined([name, version.by.map(text.string)].compactMap { $0 }.joined(separator: ", "))
        }
        let beside = layout.inside - state.size.width - 12
        guard !layout.category.isAccessibilityCategory, named(10_000).size.width <= beside else {
            return .column([named(layout.inside), state], gap: 5, width: layout.inside)
        }
        return layout.row(trailing: state) { _ in named(beside) }
    }

    private func row(_ version: Rules.Version, of computer: Rules.PackageComputer, title: Rules.Line, isLast: Bool, _ text: CatalogText) -> MenuBox {
        let layout = text.layout
        var boxes = [heading(version, text)]
        if let own = version.title { boxes.append(text.words(own)) }
        if let by = version.by, by.certified == nil { boxes.append(text.publisher(by)) }
        if computer.versions.count > 1 { boxes.append(text.note(version.selection)) }
        if let itself = version.cameByItself { boxes.append(text.note(itself)) }
        if let needed = version.needed {
            boxes.append(text.note(needed.words))
            boxes += needed.packages.map { text.words($0, style: .caption1, color: PaperPalette.inkSoft) }
        }
        boxes += version.memory.map { text.words($0, style: .caption1, color: PaperPalette.inkSoft) }
        boxes += version.github.map(text.fact)
        for (index, line) in version.update.enumerated() {
            boxes.append(index == 0 ? text.words(line, weight: .semibold).inset(top: 6) : text.note(line))
        }
        if let users = version.users { boxes += self.users(users, [computer.key, text.string(version.version)], text) }
        if isLast, let review = computer.review { boxes.append(button(review, text, isPrimary: false, tap: computer.tap).inset(top: 4)) }
        return .column(boxes, gap: 5, width: layout.inside)
    }

    private func users(_ users: Rules.Users, _ place: [String], _ text: CatalogText) -> [MenuBox] {
        let chips = users.fonsos.map { CatalogUserChips.User(agentID: $0.id, label: text.string($0.name)) }
            + users.projects.map { .init(agentID: nil, label: text.string($0)) } + users.computers.map { .init(agentID: nil, label: text.string($0)) }
        return [text.note(users.title).inset(top: 6)] + CatalogUserChips(layout: text.layout, creature: creature)
            .rows(chips, showAll: allUsers.contains(place) ? nil : (text.string(users.showAll), { [weak self] in
                self?.allUsers.insert(place)
                self?.refresh()
            }))
    }
}

final class CatalogDirectoryPage: MenuScrollPage {
    private let directory: CatalogDirectoryModel
    private let index: Int

    init(directory: CatalogDirectoryModel, index: Int, onBack: @escaping () -> Void) {
        (self.directory, self.index) = (directory, index)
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
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let entry = directory.entry(index)
        setBar(entry?.name ?? String(localized: .Catalog.catDirectoryEntry))
        guard let entry else { return [] }
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let icon = MenuBox.icon("puzzlepiece.extension", size: 19, color: PaperPalette.ink)
        let label = layout.words(String(localized: .Catalog.catDirectoryEntry), width: width - icon.size.width - 8, style: .headline)
        var heading = [MenuBox.line([icon, label], gap: 8)]
        if let name = entry.name { heading.append(layout.words(name, width: width, style: .body)) }
        let facts = entry.facts.map { layout.row($0.value, detail: $0.label) }
        return [.column(heading, gap: 6), CatalogPageLayout.warning(layout) { layout.words(CatalogDirectoryEntry.reviewWarning, width: $0) },
                layout.group(facts, ruleStart: 16)]
    }
}
