import UIKit

/// Keeps the search field and the surrounding card in place while the inner list changes.
@MainActor
final class ConfigurationAbilityPickList: UIView, UITableViewDataSource, UITableViewDelegate {
    typealias Section = ConfigurationWire.Choices.Section
    typealias V = ConfigurationViews
    static let visibleRowLimit = 5
    private static let dividerHeight: CGFloat = 1 / 3

    let section: Section
    private let table = UITableView(frame: .zero, style: .plain)
    private let search: PaperSearchRow?
    private let summary: UILabel?
    private var searchHeight: NSLayoutConstraint?
    private lazy var tableHeight = table.heightAnchor.constraint(equalToConstant: CGFloat(min(section.options.count, Self.visibleRowLimit)) * 44)
    private var measuredWidth: CGFloat = 0
    private var measuredCategory: UIContentSizeCategory?
    private var heights: [String: CGFloat] = [:]
    private var options: [Section.Option]
    private var query = ""
    private var picked: Set<String> = []
    private var enabled = true
    private var toggle: ((String) -> Void)?
    var onBuildRow: (() -> Void)?

    init(section: Section) {
        self.section = section
        options = section.options
        search = section.searchable == true ? PaperSearchRow(prompt: "Search", compactGlyph: true) : nil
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

    func configure(picked: Set<String>, enabled: Bool, toggle: @escaping (String) -> Void) {
        self.toggle = toggle
        guard self.picked != picked || self.enabled != enabled else { return }
        self.picked = picked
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
        options = section.matchingOptions(query)
        search?.configure(query: query, category: traitCollection.preferredContentSizeCategory)
        table.reloadData()
        table.setContentOffset(.zero, animated: false)
    }

    private func updateSummary() {
        guard let summary else { return }
        if picked.count == 1, let option = section.options.first(where: { picked.contains($0.id) }) {
            summary.text = option.label
        } else {
            let noun = section.key == "conversation" ? "people" : "\(section.item_noun)s"
            summary.text = "\(picked.count) \(noun) chosen"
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
            heights = Dictionary(section.options.map { ($0.id, Self.rowHeight($0, width: width, category: category)) },
                                 uniquingKeysWith: { first, _ in first })
            tableHeight.constant = section.options.prefix(Self.visibleRowLimit).reduce(0) {
                $0 + heights[$1.id, default: 44]
            }
            searchHeight?.constant = PaperSearchRow.height(category)
            search?.configure(query: query, category: category)
            table.reloadData()
        }
        super.layoutSubviews()
    }

    static func rowHeight(_ option: Section.Option, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let large = category.isAccessibilityCategory
        // The text uses the same insets and gap as the checked row. At accessibility sizes the box sits above it.
        let textWidth = width - (large ? 30 : 58)
        let title = PaperText.font(.subheadline, category: category, weight: .semibold)
        var height = PaperText.size(option.label, font: title, width: textWidth).height
        if let detail = option.detail, !detail.isEmpty {
            let font = PaperText.font(.footnote, category: category)
            height += 3 + PaperText.size(detail, font: font, width: textWidth).height
        }
        return ceil(large ? 64 + height : max(44, 20 + height)) + dividerHeight
    }

    static func row(_ option: Section.Option, picked: Bool, round: Bool, enabled: Bool,
                    toggle: @escaping () -> Void) -> UIView {
        V.row(option.label, lines: [option.detail].compactMap { $0 }, checked: picked,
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
            let row = Self.row(option, picked: picked.contains(option.id), round: section.max == 1, enabled: enabled,
                               toggle: { [weak self] in self?.toggle?(option.id) })
            let content = V.stack([row, V.divider()])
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
