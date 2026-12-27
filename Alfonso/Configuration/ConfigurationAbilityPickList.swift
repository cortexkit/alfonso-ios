import SignedKit
import UIKit

/// Keeps the search field and the surrounding card in place while the inner list changes.
///
/// Where options lie in another one, as mailboxes in their account, the account's row opens and closes them. Its box ticks all of it.
@MainActor
final class ConfigurationAbilityPickList: UIView, UITableViewDataSource, UITableViewDelegate {
    typealias Section = ConfigurationWire.Choices.Section
    typealias V = ConfigurationViews
    static let visibleRowLimit = 5
    /// More where accounts open in place, so that a few mailboxes stand below the account that they belong to.
    static let visibleRowLimitWithLayers = 8
    static let indent: CGFloat = 28
    private static let dividerHeight: CGFloat = 1 / 3

    let section: Section
    private let table = UITableView(frame: .zero, style: .plain)
    private let search: PaperSearchRow?
    private let summary: UILabel?
    private var searchHeight: NSLayoutConstraint?
    private lazy var tableHeight = table.heightAnchor.constraint(equalToConstant: CGFloat(min(options.count, rowLimit)) * 44)
    private var measuredWidth: CGFloat = 0
    private var measuredCategory: UIContentSizeCategory?
    private var heights: [String: CGFloat] = [:]
    private var options: [Section.Option]
    private var query = ""
    private var state: TickList.State
    private var rows: [String: TickList.State.Row] = [:]
    /// The options that others lie in, and those of them that are open.
    private let wholes: Set<String>
    private var opened: Set<String> = []
    private var enabled = true
    private var toggle: ((String) -> Void)?
    var onBuildRow: (() -> Void)?

    private var rowLimit: Int { wholes.isEmpty ? Self.visibleRowLimit : Self.visibleRowLimitWithLayers }

    init(section: Section) {
        self.section = section
        let state = section.ticks.state(ticked: [])
        self.state = state
        rows = Self.byID(state)
        let wholes = Set(state.rows.compactMap(\.within))
        self.wholes = wholes
        options = wholes.isEmpty ? section.options : section.options.filter { [rows] in rows[$0.id]?.within == nil }
        search = section.searchable == true ? PaperSearchRow(prompt: String(localized: .Configuration.makeupReachSearch), compactGlyph: true) : nil
        summary = section.searchable == true ? V.label("", style: .footnote, color: PaperPalette.inkSoft) : nil
        super.init(frame: .zero)

        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.allowsSelection = false
        table.estimatedRowHeight = 0
        table.contentInsetAdjustmentBehavior = .never
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "option")
        tableHeight.isActive = true

        var rows: [UIView] = []
        if let search, let summary {
            let category = UITraitCollection.current.preferredContentSizeCategory
            searchHeight = search.heightAnchor.constraint(equalToConstant: PaperSearchRow.height(category))
            searchHeight?.isActive = true
            search.configure(query: query, category: category)
            search.onQuery = { [weak self] in self?.filter($0) }
            summary.numberOfLines = 1
            summary.lineBreakMode = .byTruncatingTail
            // Report the picked option even if the current filter hides its row.
            rows = [V.inset(summary, .init(top: 6, left: 14, bottom: 4, right: 14)),
                    V.inset(search, .init(top: 0, left: 14, bottom: 6, right: 14))]
            updateSummary()
        }
        let stack = V.stack(rows + [table])
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func byID(_ state: TickList.State) -> [String: TickList.State.Row] {
        Dictionary(state.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func configure(ticked: [String], enabled: Bool, toggle: @escaping (String) -> Void) {
        self.toggle = toggle
        let state = section.ticks.state(ticked: ticked)
        guard self.state != state || self.enabled != enabled else { return }
        self.state = state
        rows = Self.byID(state)
        self.enabled = enabled
        updateSummary()
        for index in table.indexPathsForVisibleRows ?? [] {
            if let cell = table.cellForRow(at: index), options.indices.contains(index.row) {
                fill(cell, option: options[index.row])
            }
        }
    }

    func filter(_ query: String) {
        guard self.query != query else { return }
        self.query = query
        options = visibleOptions()
        search?.configure(query: query, category: traitCollection.preferredContentSizeCategory)
        table.reloadData()
        table.setContentOffset(.zero, animated: false)
    }

    /// An option that lies in another one shows while that one is open, or when it matches the search. Then the other one shows, too, because
    /// two accounts can each have an "Inbox".
    private func visibleOptions() -> [Section.Option] {
        let matching = section.matchingOptions(query)
        guard !wholes.isEmpty else { return matching }
        let isSearch = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let found = Set(matching.map(\.id))
        let aroundFound = isSearch ? Set(found.compactMap { rows[$0]?.within }) : []
        return section.options.filter { option in
            guard let whole = rows[option.id]?.within else { return found.contains(option.id) || aroundFound.contains(option.id) }
            return isSearch ? found.contains(option.id) || found.contains(whole) && opened.contains(whole) : opened.contains(whole)
        }
    }

    func setOpen(_ open: Bool, _ id: String) {
        guard wholes.contains(id), opened.contains(id) != open else { return }
        if open { opened.insert(id) } else { opened.remove(id) }
        // The rows change only inside of the update. A table that hasn't counted them yet does so as it begins, and would otherwise count the
        // new ones as the old ones, which ends the app.
        table.performBatchUpdates {
            let before = options
            options = visibleOptions()
            let after = Set(options.map(\.id)), old = Set(before.map(\.id))
            table.deleteRows(at: before.indices.filter { !after.contains(before[$0].id) }.map { IndexPath(row: $0, section: 0) }, with: .fade)
            table.insertRows(at: options.indices.filter { !old.contains(options[$0].id) }.map { IndexPath(row: $0, section: 0) }, with: .fade)
        }
        if let row = options.firstIndex(where: { $0.id == id }), let cell = table.cellForRow(at: IndexPath(row: row, section: 0)) {
            fill(cell, option: options[row])
        }
        tableHeight.constant = viewportHeight
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private var viewportHeight: CGFloat {
        options.prefix(rowLimit).reduce(0) { $0 + heights[$1.id, default: 44] }
    }

    private func updateSummary() {
        guard let summary else { return }
        let ticked = section.options.filter { state.ticked.contains($0.id) }
        if ticked.count == 1 {
            summary.text = ticked[0].label
        } else if wholes.isEmpty {
            summary.text = section.key == "conversation"
                ? String(localized: .Configuration.makeupPeopleChosen(count: ticked.count))
                : String(localized: .Configuration.makeupItemsChosen(count: ticked.count, noun: ConfigurationWords.plural(section.item_noun)))
        } else {
            // An account isn't a mailbox, so they can't be counted together.
            summary.text = String(localized: .Configuration.makeupChosen(count: ticked.count))
        }
    }

    override func layoutSubviews() {
        let width = bounds.width
        let category = traitCollection.preferredContentSizeCategory
        if width > 0, width != measuredWidth || category != measuredCategory {
            measuredWidth = width
            measuredCategory = category
            // Measure the full offer once per width and text size. Filtering reuses these heights, including
            // the viewport height, without building any offscreen labels or moving the rows below the picker.
            heights = Dictionary(section.options.map { option in
                let look = look(option)
                return (option.id, Self.rowHeight(look.title, lines: look.lines, width: width - look.indent, category: category))
            }, uniquingKeysWith: { first, _ in first })
            if wholes.isEmpty {
                tableHeight.constant = section.options.prefix(rowLimit).reduce(0) { $0 + heights[$1.id, default: 44] }
            } else {
                tableHeight.constant = viewportHeight
            }
            searchHeight?.constant = PaperSearchRow.height(category)
            search?.configure(query: query, category: category)
            table.reloadData()
        }
        super.layoutSubviews()
    }

    /// What a row says. Its place tells the rest only while the list's layers make sense; otherwise the full label stands there.
    private func look(_ option: Section.Option) -> (title: String, lines: [String], indent: CGFloat) {
        guard !wholes.isEmpty else { return (option.label, [option.detail].compactMap { $0 }, 0) }
        let isInside = rows[option.id]?.within != nil
        // The same words with and without its tick, so that no tap changes the row's height.
        let staysOut = isInside && option.stays_out == true ? String(localized: .Configuration.makeupPickStaysOut) : nil
        let more = isInside ? nil : option.more.map { more in
            String(localized: more == 1 ? .Configuration.makeupPickUnlistedOne(noun: section.item_noun)
                : .Configuration.makeupPickUnlisted(count: more, noun: ConfigurationWords.plural(section.item_noun)))
        }
        return (option.name ?? option.label, [option.detail, staysOut, more].compactMap { $0 }, isInside ? Self.indent : 0)
    }

    static func rowHeight(_ title: String, lines: [String], width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let large = category.isAccessibilityCategory
        // The text uses the same insets and gap as the checked row. At accessibility sizes the box sits above it.
        let textWidth = width - (large ? 30 : 58)
        let font = PaperText.font(.subheadline, category: category, weight: .semibold)
        let small = PaperText.font(.footnote, category: category)
        let height = lines.filter { !$0.isEmpty }.reduce(PaperText.size(title, font: font, width: textWidth).height) {
            $0 + 3 + PaperText.size($1, font: small, width: textWidth).height
        }
        return ceil(large ? 64 + height : max(44, 20 + height)) + dividerHeight
    }

    static func row(_ option: Section.Option, mark: TickList.Mark, round: Bool, enabled: Bool,
                    toggle: @escaping () -> Void) -> UIView {
        V.row(option.label, lines: [option.detail].compactMap { $0 }, mark: mark,
              round: round, disabled: !enabled, toggle: toggle)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { options.count }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        heights[options[indexPath.row].id, default: 44]
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "option", for: indexPath)
        cell.backgroundColor = .clear
        fill(cell, option: options[indexPath.row])
        return cell
    }

    private func fill(_ cell: UITableViewCell, option: Section.Option) {
        onBuildRow?()
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        traitCollection.performAsCurrent {
            let look = look(option), isOpen = wholes.contains(option.id) ? opened.contains(option.id) : nil
            let row = V.row(look.title, lines: look.lines, mark: rows[option.id]?.mark ?? .off, round: section.max == 1,
                            disabled: !enabled, isExpanded: isOpen, toggle: { [weak self] in self?.toggle?(option.id) },
                            open: isOpen.map { isOpen in { [weak self] in self?.setOpen(!isOpen, option.id) } })
            let content = V.stack([look.indent > 0 ? V.inset(row, .init(top: 0, left: look.indent, bottom: 0, right: 0)) : row, V.divider()])
            content.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                content.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            ])
        }
    }
}
