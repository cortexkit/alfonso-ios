import SignedKit
import UIKit

/// Everything in the Catalog, or with `shelf` only the plugins of one category.
final class CatalogListPage: MenuScrollPage {
    typealias Rules = CatalogRules

    enum Target: Hashable {
        case package(Rules.PackageKey)
        case shelf(String)
        case directory(Int)
    }

    /// Opens what the person pressed on this page.
    var onOpen: (Target, UIViewController) -> Void = { _, _ in }
    private let driver: CatalogDriver
    private let directory: CatalogDirectoryModel
    private let shelf: String?
    private let logoStore: CatalogLogoStore
    private let search = PaperSearchRow(prompt: String(localized: .Catalog.catSearch), style: .paper)
    private let filters = UIScrollView()
    private var filterContent: UIView?
    /// The switch as it was drawn for one state of the rules. Another state gets another switch with an action of its own, so a finger that has
    /// begun on an earlier one can only say what stood there, and the rules refuse that. While nothing has changed VoiceOver stays on it.
    private var updates: (control: UISwitch, seen: UInt64?)?
    /// Computers that are only being asked usually answer at once, so nothing is said about them in the first seconds.
    private var saysWhoIsAsked = false
    private var patience: Task<Void, Never>?
    private var laidOut: LaidOut?

    init(driver: CatalogDriver, directory: CatalogDirectoryModel, shelf: String? = nil, logoStore: CatalogLogoStore = .shared,
         onBack: @escaping () -> Void) {
        (self.driver, self.directory, self.shelf, self.logoStore) = (driver, directory, shelf, logoStore)
        super.init()
        close = onBack
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { patience?.cancel() }

    override var sides: CGFloat { 20 }
    /// The list is long, and each letter of a search draws it again.
    override var reusesTextMeasurements: Bool { true }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Catalog.menuCatalog))
        scroll.rowGap = 12
        scroll.keyboardDismissMode = .onDrag
        filters.showsHorizontalScrollIndicator = false
        filters.contentInsetAdjustmentBehavior = .never
        search.onQuery = { [weak self] in self?.driver.look(search: $0) }
        patience = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            saysWhoIsAsked = true
            refresh()
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = HiringLayout(width: width, category: category, scale: max(1, traitCollection.displayScale))
        let text = CatalogText(layout: layout, text: CauseText(now: .now))
        guard let list = driver.list else {
            guard driver.hasFailed else { return [] }
            let words = MenuBox.text(String(localized: .Catalog.catalogNotOpened), PaperText.font(.subheadline, category: category), PaperPalette.inkSoft,
                                     width: width, alignment: .center)
            return [words.inset(top: 24), .capsule(String(localized: .Catalog.tryAgain), font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                                   width: width) { [weak self] in self?.driver.tryAgain() }]
        }
        if let shelf { return renderShelf(shelf, list, text) }

        search.configure(query: list.query, category: category)
        var boxes = [layout.box(search, width: width, height: PaperSearchRow.height(category)).retainingView(for: "catalog-search")]
        if let updates = list.switch { boxes.append(updatesPanel(updates, text)) }
        boxes.append(filterStrip(layout, selected: list.filter))
        let shelves = list.shelves()
        let isBare = list.rows.isEmpty && shelves.isEmpty
        boxes += notices(list, text, isBare: isBare)
        if shelves.isEmpty {
            if !list.rows.isEmpty { boxes.append(rows(list.rows, text)) }
        } else {
            boxes += pluginShelves(shelves, list, text)
        }
        if let empty = list.empty { boxes.append(notice([empty], text, isProminent: true)) }
        if directory.canOffer, list.pluginsOnly { boxes += directoryBoxes(layout, query: list.query) }
        return boxes
    }

    /// How the public list and the computers stand, with the button for another try behind it.
    private func notices(_ list: Rules.List, _ text: CatalogText, isBare: Bool) -> [MenuBox] {
        let notes = list.notes.filter { saysWhoIsAsked || !$0.isChecking }.map(\.words)
        var boxes: [MenuBox] = []
        if !list.public.isEmpty { boxes.append(notice(list.public, text, isProminent: isBare && list.empty == nil)) }
        boxes += notes.map { text.note($0, width: text.layout.width) }
        if let tryAgain = list.tryAgain {
            boxes.append(.capsule(text.string(tryAgain), font: PaperText.font(.subheadline, category: text.layout.category, weight: .semibold),
                                  width: text.layout.width) { [weak self] in self?.driver.tryAgain() }.speaking(tryAgain.language))
        }
        return boxes
    }

    private func notice(_ sentences: [SharedSentence], _ text: CatalogText, isProminent: Bool) -> MenuBox {
        let lines = sentences.map { sentence in
            MenuBox.text(text.string(sentence), PaperText.font(.subheadline, category: text.layout.category), PaperPalette.inkSoft,
                         width: text.layout.width, alignment: isProminent ? .center : .natural).speaking(sentence.language)
        }
        return .column(lines, gap: 4, centered: isProminent, width: text.layout.width).inset(top: isProminent ? 24 : 0)
    }

    // MARK: Plugins by category

    private static let iconWidth: CGFloat = 24

    /// What is in use, then the categories.
    private func pluginShelves(_ shelves: [Rules.Shelf], _ list: Rules.List, _ text: CatalogText) -> [MenuBox] {
        let layout = text.layout
        var boxes: [MenuBox] = []
        if !list.inUseRows.isEmpty { boxes += [heading(list.inUse, text), rows(list.inUseRows, text)] }
        let entries = shelves.map { shelf in
            let title = text.string(shelf.title), examples = shelf.examples.map(text.string)
            let count = shelf.count.map { SentenceValues().count($0) }
            var trailing = [layout.chevron()]
            if let count { trailing.insert(layout.words(count, width: layout.inside, color: PaperPalette.inkSoft), at: 0) }
            let icon = MenuBox.icon(CatalogShelfSymbol.name(shelf.code), size: 15, color: PaperPalette.ink)
            // Symbols differ in width. All names start at the same place.
            let leading = MenuBox.positioned([(icon, CGPoint(x: (Self.iconWidth - icon.size.width) / 2, y: 0))],
                                             width: Self.iconWidth, height: icon.size.height)
            let row = layout.row(title, detail: examples, leading: leading, trailing: .line(trailing, gap: 10))
            return row.action([title, count, examples].compactMap { $0 }.joined(separator: ", ")) { [weak self] in self?.open(.shelf(shelf.code)) }
        }
        boxes += [heading(list.find, text), layout.group(entries, ruleStart: layout.cardInset + Self.iconWidth + layout.leadingGap)]
        return boxes
    }

    private func renderShelf(_ code: String, _ list: Rules.List, _ text: CatalogText) -> [MenuBox] {
        if let title = list.shelves().first(where: { $0.code == code })?.title { setBar(text.string(title)) }
        guard let rows = driver.shelf(code), !rows.isEmpty else { return [] }
        return [self.rows(rows, text)]
    }

    private func heading(_ sentence: SharedSentence, _ text: CatalogText) -> MenuBox {
        MenuBox.section(text.string(sentence), width: text.layout.width - 8, category: text.layout.category, scales: true, header: true)
            .speaking(sentence.language).inset(x: 4, width: text.layout.width)
    }

    // MARK: Rows

    /// The rows as they were laid out for one width and text size.
    private struct LaidOut {
        let width: CGFloat, category: UIContentSizeCategory
        var boxes: [Rules.PackageKey: (row: Rules.Row, box: MenuBox)] = [:]
    }

    /// Each letter of a search draws the page again. A row that looks as before isn't laid out again.
    private func rows(_ rows: [Rules.Row], _ text: CatalogText) -> MenuBox {
        let layout = text.layout
        if laidOut?.width != layout.width || laidOut?.category != layout.category { laidOut = .init(width: layout.width, category: layout.category) }
        let boxes = rows.map { row in
            if let known = laidOut?.boxes[row.key], known.row == row { return known.box }
            let box = self.row(row, text)
            laidOut?.boxes[row.key] = (row, box)
            return box
        }
        return layout.group(boxes, ruleStart: 48)
    }

    private func row(_ row: Rules.Row, _ text: CatalogText) -> MenuBox {
        let layout = text.layout
        let body = layout.row(leading: .catalogLogo(row.picture.flatMap(CatalogLogoHash.init), symbol: row.key.symbol, size: 17, store: logoStore),
                              trailing: layout.chevron()) { width in
            var boxes = [text.words(row.title, width: width, weight: .semibold)]
            if let by = row.by { boxes.append(text.publisher(by, width: width)) }
            if let summary = row.summary { boxes.append(text.words(summary, width: width, color: PaperPalette.inkSoft)) }
            boxes.append(text.note(row.detail, width: width))
            if let update = row.update { boxes.append(text.words(update, width: width, color: PaperPalette.info)) }
            return .column(boxes, gap: 3)
        }
        let voice = [text.string(row.title), row.by.map(text.string), row.summary.map(text.string), text.string(row.detail), row.update.map(text.string)]
        return body.action(voice.compactMap { $0 }.joined(separator: ", ")) { [weak self] in self?.open(.package(row.key)) }
    }

    private func open(_ target: Target) {
        view.endEditing(true)
        onOpen(target, self)
    }

    // MARK: Filters

    private func filterStrip(_ layout: HiringLayout, selected: Rules.Filter) -> MenuBox {
        let font = PaperText.font(.caption1, category: layout.category, weight: .semibold)
        let chips: [MenuBox] = Rules.Filter.shown.map { filter in
            let active = filter == selected
            let label = MenuBox.text(filter.title, font, PaperPalette.inkSoft, width: layout.width - 24, lines: 1)
            let pill = label.inset(x: 12, top: 6, bottom: 6)
            let box = pill.card(.init(radius: pill.size.height / 2, fill: active ? PaperPalette.bubble : PaperPalette.card,
                                     border: .init(width: 1, color: PaperPalette.hairline), shadow: nil))
            let vertical = max(0, (44 - pill.size.height) / 2)
            return box.inset(top: vertical, bottom: vertical).action(filter.title, value: active ? String(localized: .Catalog.catSelected) : nil) { [weak self] in
                self?.driver.look(filter: filter)
            }
        }
        let strip = MenuBox.line(chips, gap: 8)
        filterContent?.removeFromSuperview()
        let content = strip.make()
        content.frame = CGRect(origin: .zero, size: strip.size)
        filters.addSubview(content)
        filterContent = content
        filters.contentSize = strip.size
        return layout.box(filters, width: layout.width, height: strip.size.height).retainingView(for: "catalog-filters")
    }

    // MARK: Automatic updates

    /// The switch between the search field and the filters. It always stands where the computers say: a tap only sends a request.
    private func updatesPanel(_ updates: Rules.AutomaticUpdates, _ text: CatalogText) -> MenuBox {
        let layout = text.layout
        let control = updatesSwitch(updates, title: text.string(updates.title))
        let size = control.intrinsicContentSize
        let box = layout.box(control, width: size.width, height: size.height)
        let title = text.words(updates.title, weight: .semibold)
        let header: MenuBox = if layout.category.isAccessibilityCategory { .column([title, box], gap: 8) }
        else { layout.row(trailing: box) { text.words(updates.title, width: $0, weight: .semibold) } }
        let lines = [updates.status, updates.scope, updates.access].compactMap { $0 }.map { text.words($0, color: PaperPalette.inkSoft) }
        let pieces = [
            header.inset(x: layout.cardInset, top: 14, width: layout.width)
                .retainingView(for: UpdatesHeader(seen: updates.seen, category: layout.category.rawValue, width: layout.width)),
            MenuBox.column(lines, gap: 10).inset(x: layout.cardInset, top: 10, bottom: 16, width: layout.width),
        ]
        return .scrollGroup(pieces, width: layout.width, top: 0, style: .paper)
    }

    private struct UpdatesHeader: Hashable {
        let seen: UInt64?
        let category: String
        let width: CGFloat
    }

    private func updatesSwitch(_ updates: Rules.AutomaticUpdates, title: String) -> UISwitch {
        let control: UISwitch
        if let kept = self.updates, kept.seen == updates.seen { control = kept.control } else {
            control = UISwitch()
            control.accessibilityIdentifier = "catalog-auto-updates"
            let seen = updates.seen
            control.addAction(UIAction { [weak self, weak control] _ in
                guard let self, let control else { return }
                let wanted = control.isOn
                control.setOn(!wanted, animated: true)
                if let seen { driver.setAutomaticUpdates(wanted, seen: seen) }
            }, for: .valueChanged)
            self.updates = (control, updates.seen)
        }
        control.accessibilityLabel = title
        let isOn = updates.on ?? false
        if control.isOn != isOn { control.setOn(isOn, animated: control.window != nil) }
        // One that looks off would say something that nobody knows.
        control.isHidden = updates.on == nil
        control.isEnabled = updates.canTap
        return control
    }

    // MARK: The directory of other services

    private func directoryBoxes(_ layout: HiringLayout, query: String) -> [MenuBox] {
        let toggle = UISwitch(), label = String(localized: .Catalog.catDirectorySwitch)
        toggle.isOn = directory.isOn
        toggle.accessibilityLabel = label
        toggle.addAction(UIAction { [weak self, weak toggle] _ in if let toggle { self?.directory.turn(toggle.isOn) } }, for: .valueChanged)
        let size = toggle.intrinsicContentSize
        let control = layout.box(toggle, width: size.width, height: size.height)
        let row: MenuBox = if layout.category.isAccessibilityCategory { .column([layout.words(label, width: layout.inside, weight: .semibold), control], gap: 8) }
        else { layout.row(label, trailing: control) }
        var boxes = [layout.group([row])]
        guard directory.isOn else { return boxes }
        boxes.append(CatalogPageLayout.warning(layout) { layout.words(CatalogDirectoryEntry.reviewWarning, width: $0) })
        switch directory.state {
        case .off: break
        case .loading: boxes.append(layout.note(String(localized: .Catalog.catDirectoryReading)))
        case .failed:
            boxes.append(layout.words(String(localized: .Catalog.catDirectoryFailed), width: layout.width, color: PaperPalette.inkSoft))
            boxes.append(.capsule(String(localized: .Catalog.tryAgain), font: PaperText.font(.subheadline, category: layout.category, weight: .semibold),
                                  width: layout.width) { [weak self] in self?.directory.retry() })
        case let .loaded(entries):
            let rows = entries.enumerated().compactMap { index, entry -> MenuBox? in
                let title = entry.name ?? String(localized: .Catalog.catDirectoryEntry)
                guard query.isEmpty || entry.name?.localizedStandardContains(query) == true else { return nil }
                let detail = ([entry.category].compactMap { $0 } + entry.factsBesideCategory.map { "\($0.label): \($0.value)" }).joined(separator: " · ")
                return layout.row(title, detail: detail, leading: .icon("puzzlepiece.extension", size: 17), trailing: layout.chevron())
                    .action("\(title), \(detail)") { [weak self] in self?.open(.directory(index)) }
            }
            boxes.append(layout.note(String(localized: .Catalog.catDirectory)))
            boxes.append(rows.isEmpty ? layout.note(String(localized: .Catalog.catDirectoryEmpty)) : layout.group(rows, ruleStart: 48))
        }
        return boxes
    }
}
