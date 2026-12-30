import UIKit

/// Everything in the Catalog, or with `category` only the plugins of one category.
final class CatalogListPage: MenuScrollPage {
    enum Target: Hashable {
        case selection(CatalogSessionModel.Selection)
        case category(CatalogCategory)
    }

    /// Opens what the person pressed on this page.
    var onOpen: (Target, UIViewController) -> Void = { _, _ in }
    private let model: CatalogSessionModel
    private let category: CatalogCategory?
    private let logoStore: CatalogLogoStore
    private let search = PaperSearchRow(prompt: String(localized: .Catalog.catSearch), style: .paper)
    private let filters = UIScrollView()
    private var filterContent: UIView?
    private var restoredScroll = false
    /// The switch drawn for the current tap token. A new token gets a new
    /// switch whose action carries that token, so a press begun on an earlier
    /// switch can only send the token it was drawn with, which the model then
    /// refuses. While the token is unchanged the same switch is reused, and
    /// VoiceOver focus stays on it.
    private var autoUpdatesSwitch: UISwitch?
    private var autoUpdatesSwitchToken: CatalogAutoUpdatesModel.Token?

    init(model: CatalogSessionModel, category: CatalogCategory? = nil, logoStore: CatalogLogoStore = .shared, onBack: @escaping () -> Void) {
        self.model = model
        self.category = category
        self.logoStore = logoStore
        super.init()
        close = onBack
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 20 }
    /// The list is long, and each letter of a search draws it again.
    override var reusesTextMeasurements: Bool { true }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(category?.title ?? String(localized: .Catalog.menuCatalog))
        scroll.rowGap = 12
        scroll.keyboardDismissMode = .onDrag
        filters.showsHorizontalScrollIndicator = false
        filters.contentInsetAdjustmentBehavior = .never
        search.onQuery = { [weak self] in self?.model.query = $0 }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard category == nil, !restoredScroll, scroll.bounds.width > 0 else { return }
        restoredScroll = true
        let limit = max(0, scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height)
        scroll.setContentOffset(.init(x: 0, y: min(limit, max(0, model.scrollOffset))), animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        rememberScroll()
    }

    private func rememberScroll() {
        if category == nil { model.rememberScroll(scroll.contentOffset.y) }
    }

    override func render(width: CGFloat, category letters: UIContentSizeCategory) -> [MenuBox] {
        let layout = HiringLayout(width: width, category: letters, scale: max(1, traitCollection.displayScale))
        if let category { return renderCategory(category, layout: layout) }
        let query = model.query
        let content = model.content
        let names = model.names
        let selection = model.selection
        search.configure(query: query, category: letters)
        let searchBox = layout.box(search, width: width, height: PaperSearchRow.height(letters))
            .retainingView(for: "catalog-search")
        let filterBox = filterStrip(layout, selected: model.filter)
        let listed = Set(content.packages.filter { $0.listing != nil }.map(\.id))
        let pendingOnly = model.pendingReviewLinks.filter { !listed.contains($0.package) }
        let pendingIDs = Set(pendingOnly.map(\.package))
        let packages = content.visiblePackages(filter: model.filter, query: query).filter { !pendingIDs.contains($0.id) }
        var boxes = [searchBox]
        if model.showsAutoUpdates { boxes.append(autoUpdatesPanel(layout)) }
        boxes.append(filterBox)
        if let status = content.browseStatus.line {
            let retry = content.browseStatus.canRetry && !model.refreshingBrowse
            boxes.append(notice(status, layout: layout, prominent: packages.isEmpty, retry: retry ? { [weak self] in
                self?.model.refreshBrowse()
            } : nil))
        }
        if content.computerResultsStale {
            boxes.append(layout.note(String(localized: .Catalog.catComputerStale)))
        }
        if content.computerResultsPartial {
            boxes.append(layout.note(String(localized: .Catalog.catComputerPartial)))
        }
        if !pendingOnly.isEmpty {
            boxes.append(layout.group(pendingOnly.map { link in
                let target = CatalogSessionModel.Selection.package(link.package)
                let row = layout.row(link.title, detail: link.package.kindLabel,
                                     leading: .icon(link.package.symbol, size: 17), trailing: layout.chevron())
                return tappable(row, title: "\(link.title), \(link.package.kindLabel)", selected: selection == target, target: target)
            }, ruleStart: 48))
        }
        if model.filter == .plugins, query.isEmpty, !packages.isEmpty {
            boxes += pluginShelves(packages, layout: layout)
        } else if !packages.isEmpty {
            boxes.append(rows(packages, layout: layout, place: .list))
        } else if pendingOnly.isEmpty && content.canShowEmpty {
            boxes.append(notice(query.isEmpty ? String(localized: .Catalog.catNoPackages) : String(localized: .Catalog.catNoMatch(query: query)),
                                layout: layout, prominent: true))
        }
        if model.canOfferDirectory {
            boxes += directoryBoxes(layout, query: query, selection: selection)
        }
        return boxes
    }

    /// What is in use, then the categories. They have a count only once the whole Catalog is read.
    private func pluginShelves(_ packages: [CatalogPackageRow], layout: HiringLayout) -> [MenuBox] {
        let plugins = CatalogPluginShelves(packages)
        let counts = model.content.browseStatus == .complete
        var boxes: [MenuBox] = []
        if !plugins.inUse.isEmpty {
            boxes += [heading(String(localized: .Catalog.catSectionInUse), layout), rows(plugins.inUse, layout: layout, place: .inUse)]
        }
        let shelves = plugins.shelves.map { shelf in
            let count = SentenceValues().count(shelf.plugins.count)
            var trailing = [layout.chevron()]
            if counts { trailing.insert(layout.words(count, width: layout.inside, color: PaperPalette.inkSoft), at: 0) }
            let icon = MenuBox.icon(shelf.category.symbol, size: 15, color: PaperPalette.ink)
            // Symbols differ in width. All names start at the same place.
            let leading = MenuBox.positioned([(icon, CGPoint(x: (Self.iconWidth - icon.size.width) / 2, y: 0))],
                                             width: Self.iconWidth, height: icon.size.height)
            let row = layout.row(shelf.category.title, detail: shelf.examples, leading: leading, trailing: .line(trailing, gap: 10))
            let voice = [shelf.category.title, counts ? count : nil, shelf.examples].compactMap { $0 }.joined(separator: ", ")
            return row.action(voice) { [weak self] in
                guard let self else { return }
                view.endEditing(true)
                rememberScroll()
                onOpen(.category(shelf.category), self)
            }
        }
        boxes += [heading(String(localized: .Catalog.catSectionFind), layout),
                  layout.group(shelves, ruleStart: layout.cardInset + Self.iconWidth + layout.leadingGap)]
        return boxes
    }

    private static let iconWidth: CGFloat = 24

    private func renderCategory(_ category: CatalogCategory, layout: HiringLayout) -> [MenuBox] {
        let plugins = CatalogPluginShelves(model.content.packages).shelves.first { $0.category == category }?.plugins ?? []
        return plugins.isEmpty ? [] : [rows(plugins, layout: layout, place: .category)]
    }

    private func heading(_ title: String, _ layout: HiringLayout) -> MenuBox {
        MenuBox.section(title, width: layout.width - 8, category: layout.category, scales: true, header: true).inset(x: 4, width: layout.width)
    }

    private func rows(_ packages: [CatalogPackageRow], layout: HiringLayout, place: Place) -> MenuBox {
        layout.group(packages.map {
            packageRow($0, layout: layout, names: model.names, selected: model.selection == .package($0.id), place: place)
        }, ruleStart: 48)
    }

    /// Where a row stands decides its last line, which leaves out what the place says already.
    private enum Place { case list, inUse, category }

    private func detail(of row: CatalogPackageRow, names: CatalogUseNames, place: Place) -> String {
        let use = row.useLine(names: names)
        if place != .list, row.uses.isUsed, let use { return use }
        var parts = [row.id.kindLabel]
        if place == .list, let word = row.listing?.category, CatalogCategory(rawValue: word) != nil {
            parts.append(row.category.title)
        }
        parts += [row.listing?.memory?.role, use].compactMap { $0 }
        parts += (row.listing.map(CatalogPublishedContent.tools) ?? []).map { "\($0.label) \($0.value)" }
        if place == .category, row.listing?.plugin?.toolsFromServer == true { parts.append(String(localized: .Catalog.catToolsFromServer)) }
        return parts.joined(separator: " · ")
    }

    private func filterStrip(_ layout: HiringLayout, selected: CatalogFilter) -> MenuBox {
        let font = PaperText.font(.caption1, category: layout.category, weight: .semibold)
        let chips: [MenuBox] = CatalogFilter.allCases.map { filter in
            let active = filter == selected
            let label = MenuBox.text(filter.title, font, PaperPalette.inkSoft, width: layout.width - 24, lines: 1)
            let pill = label.inset(x: 12, top: 6, bottom: 6)
            let box = pill.card(.init(radius: pill.size.height / 2, fill: active ? PaperPalette.bubble : PaperPalette.card,
                                     border: .init(width: 1, color: PaperPalette.hairline), shadow: nil))
            let vertical = max(0, (44 - pill.size.height) / 2)
            return box.inset(top: vertical, bottom: vertical).action(filter.title, value: active ? String(localized: .Catalog.catSelected) : nil) { [weak self] in
                guard let self else { return }
                model.setFilter(filter)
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

    static let autoUpdatesTitle = String(localized: .Catalog.catSwitchTitle)
    static let autoUpdatesScope = String(localized: .Catalog.catSwitchScope)
    static let autoUpdatesAccess = String(localized: .Catalog.catSwitchAccess)

    /// The shared switch between the search field and the filters. Its
    /// position always follows what the computers report: a tap sends a
    /// request and puts the switch back until a read confirms the change.
    private func autoUpdatesPanel(_ layout: HiringLayout) -> MenuBox {
        let display = model.autoUpdates.display
        let control: UISwitch
        if let existing = autoUpdatesSwitch, autoUpdatesSwitchToken == display.token {
            control = existing
        } else {
            control = makeAutoUpdatesSwitch(for: display.token)
            autoUpdatesSwitch = control
            autoUpdatesSwitchToken = display.token
        }
        let shownOn = display.on ?? false
        if control.isOn != shownOn {
            control.setOn(shownOn, animated: control.window != nil)
        }
        // An unknown setting hides the switch rather than drawing a false Off.
        control.isHidden = display.on == nil
        control.isEnabled = display.token != nil
        let size = control.intrinsicContentSize
        let box = layout.box(control, width: size.width, height: size.height)
        let header: MenuBox
        if layout.category.isAccessibilityCategory {
            header = .column([layout.words(Self.autoUpdatesTitle, width: layout.inside, weight: .semibold), box], gap: 8)
        } else {
            header = layout.row(Self.autoUpdatesTitle, trailing: box)
        }
        var lines: [MenuBox] = []
        if let status = display.status {
            lines.append(layout.words(status.line, width: layout.inside, color: PaperPalette.inkSoft))
        }
        lines += [Self.autoUpdatesScope, Self.autoUpdatesAccess].map {
            layout.words($0, width: layout.inside, color: PaperPalette.inkSoft)
        }
        // Reuse the header view, and the switch inside it, only while the tap
        // token, width and text size are unchanged.
        let headerIdentity = AutoUpdatesHeaderIdentity(token: display.token, category: layout.category.rawValue,
                                                       width: layout.width)
        let pieces = [
            header.inset(x: layout.cardInset, top: 14, bottom: 0, width: layout.width).retainingView(for: headerIdentity),
            MenuBox.column(lines, gap: 10).inset(x: layout.cardInset, top: 10, bottom: 16, width: layout.width),
        ]
        return .scrollGroup(pieces, width: layout.width, top: 0, style: .paper)
    }

    private struct AutoUpdatesHeaderIdentity: Hashable {
        let token: CatalogAutoUpdatesModel.Token?
        let category: String
        let width: CGFloat
    }

    /// The action keeps the token this switch was drawn with. The switch goes
    /// back to the drawn position at once: it moves only when a read confirms
    /// the change.
    private func makeAutoUpdatesSwitch(for token: CatalogAutoUpdatesModel.Token?) -> UISwitch {
        let control = UISwitch()
        control.accessibilityLabel = Self.autoUpdatesTitle
        control.accessibilityIdentifier = "catalog-auto-updates"
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control else { return }
            let wanted = control.isOn
            control.setOn(!wanted, animated: true)
            model.autoUpdates.set(wanted, displayed: token)
        }, for: .valueChanged)
        return control
    }

    private func packageRow(_ row: CatalogPackageRow, layout: HiringLayout, names: CatalogUseNames, selected: Bool,
                            place: Place) -> MenuBox {
        let detail = detail(of: row, names: names, place: place)
        let update = row.installations.contains { $0.offeredVersion != nil } ? String(localized: .Catalog.catUpdateAvailable) : nil
        let title = row.displayTitle
        let identifier = title == row.id.name ? nil : row.id.name
        let body = layout.row(leading: .catalogLogo(row.logoHash, symbol: row.id.symbol, size: 17, store: logoStore),
                              trailing: layout.chevron()) { width in
            var boxes = [layout.words(title, width: width, weight: .semibold)]
            if let identifier { boxes.append(layout.note(identifier, width: width)) }
            if row.listing == nil, let publisher = row.listPublisher { boxes.append(layout.note(publisher, width: width)) }
            if let summary = row.listing?.summary {
                boxes.append(layout.words(summary, width: width, color: PaperPalette.inkSoft))
            }
            boxes.append(layout.note(detail, width: width))
            if let update { boxes.append(layout.words(update, width: width, color: PaperPalette.info)) }
            return .column(boxes, gap: 3)
        }
        let voice = [title, identifier, row.listing == nil ? row.listPublisher : nil, row.listing?.summary,
                     detail, update].compactMap { $0 }
        return tappable(body, title: voice.joined(separator: ", "), selected: selected, target: .package(row.id))
    }

    private func directoryBoxes(_ layout: HiringLayout, query: String, selection: CatalogSessionModel.Selection?) -> [MenuBox] {
        let toggle = UISwitch()
        toggle.isOn = model.directoryEnabled
        let label = String(localized: .Catalog.catDirectorySwitch)
        toggle.accessibilityLabel = label
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let toggle else { return }
            self?.model.setDirectoryEnabled(toggle.isOn)
        }, for: .valueChanged)
        let toggleSize = toggle.intrinsicContentSize
        let control = layout.box(toggle, width: toggleSize.width, height: toggleSize.height)
        let row: MenuBox
        if layout.category.isAccessibilityCategory {
            row = .column([layout.words(label, width: layout.inside, weight: .semibold), control], gap: 8)
        } else {
            row = layout.row(label, trailing: control)
        }
        var boxes = [layout.group([row])]
        guard model.directoryEnabled else { return boxes }
        boxes.append(CatalogPageLayout.warning(CatalogDirectoryEntry.reviewWarning, layout: layout))
        switch model.directoryState {
        case .off: break
        case .loading: boxes.append(layout.note(String(localized: .Catalog.catDirectoryReading)))
        case .failed:
            boxes.append(notice(String(localized: .Catalog.catDirectoryFailed), layout: layout, prominent: false) { [weak self] in
                self?.model.retryDirectory()
            })
        case .loaded(let entries):
            let rows = entries.enumerated().compactMap { index, entry -> MenuBox? in
                let title = entry.name ?? String(localized: .Catalog.catDirectoryEntry)
                guard query.isEmpty || entry.name.map({ CatalogPublicSearch.matches($0, query: query) }) == true else { return nil }
                let detail = ([entry.category].compactMap { $0 }
                              + entry.factsBesideCategory.map { "\($0.label): \($0.value)" })
                    .joined(separator: " · ")
                let row = layout.row(title, detail: detail, leading: .icon("puzzlepiece.extension", size: 17), trailing: layout.chevron())
                return tappable(row, title: "\(title), \(detail)", selected: selection == .directory(index), target: .directory(index))
            }
            boxes.append(layout.note(String(localized: .Catalog.catDirectory)))
            if rows.isEmpty { boxes.append(layout.note(String(localized: .Catalog.catDirectoryEmpty))) }
            else { boxes.append(layout.group(rows, ruleStart: 48)) }
        }
        return boxes
    }

    private func tappable(_ box: MenuBox, title: String, selected: Bool, target: CatalogSessionModel.Selection) -> MenuBox {
        box.action(title, value: selected ? String(localized: .Catalog.catSelected) : nil) { [weak self] in
            guard let self, model.select(target) else { return }
            view.endEditing(true)
            rememberScroll()
            onOpen(.selection(target), self)
        }
    }

    private func notice(_ text: String, layout: HiringLayout, prominent: Bool, retry: (() -> Void)? = nil) -> MenuBox {
        let label = MenuBox.text(text, PaperText.font(.subheadline, category: layout.category), PaperPalette.inkSoft,
                                 width: layout.width, alignment: prominent ? .center : .natural)
        var boxes = [label]
        if let retry {
            boxes.append(.capsule(String(localized: .Catalog.tryAgain), font: PaperText.font(.subheadline, category: layout.category, weight: .semibold),
                                  width: layout.width, perform: retry))
        }
        return .column(boxes, gap: 10, centered: prominent, width: layout.width).inset(top: prominent ? 24 : 0)
    }
}
