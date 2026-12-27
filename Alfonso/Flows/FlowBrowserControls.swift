import UIKit

enum FlowBrowserTab: CaseIterable {
    case flows, templates

    var title: String {
        switch self {
        case .flows: String(localized: .Flows.flowsTabFlows)
        case .templates: String(localized: .Flows.flowsTabTemplates)
        }
    }
}

/// Keep the search fields attached while only the result rows change, so the
/// software keyboard and insertion point survive edits.
@MainActor
final class FlowBrowserControls: UIView {
    private static let searchStyle = PaperSurface.Style(radius: 24,
        fill: UIColor(light: UIColor(red: 0.929, green: 0.917, blue: 0.890, alpha: 1),
                      dark: UIColor(red: 0.204, green: 0.196, blue: 0.184, alpha: 1)),
        border: .init(width: 0, color: .clear), shadow: nil)
    private let onQuery: (String) -> Void
    private var searches: [FlowBrowserTab: PaperSearchRow] = [:]
    private let tabs: PaperTabs
    private let filter = UIButton(type: .custom)
    private let filterLabel = UILabel()
    private let filterIcon = UIImageView(image: UIImage(systemName: "line.3.horizontal.decrease"))
    private let filterArrow = UIImageView(image: UIImage(systemName: "chevron.down"))
    private var selected: FlowBrowserTab = .flows
    private var tabHeight: CGFloat = 40
    private var searchHeight: CGFloat = 44
    private var filterHeight: CGFloat = 44
    private var filterWidth: CGFloat = 0
    private var stacked = false
    var searchIsEditing: Bool { searches[selected]?.isEditing == true }

    init(onTab: @escaping (FlowBrowserTab) -> Void, onQuery: @escaping (String) -> Void) {
        self.onQuery = onQuery
        tabs = PaperTabs(FlowBrowserTab.allCases.map(\.title)) { onTab(FlowBrowserTab.allCases[$0]) }
        super.init(frame: .zero)
        addSubview(tabs)
        filter.showsMenuAsPrimaryAction = true
        filter.backgroundColor = PaperPalette.card
        filterLabel.numberOfLines = 0
        filterLabel.lineBreakMode = .byWordWrapping
        filterLabel.textColor = PaperPalette.ink
        filterLabel.isAccessibilityElement = false
        for icon in [filterIcon, filterArrow] {
            icon.tintColor = PaperPalette.ink
            icon.contentMode = .scaleAspectFit
            filter.addSubview(icon)
        }
        filter.addSubview(filterLabel)
        addSubview(filter)
    }

    required init?(coder: NSCoder) { nil }

    private func search(for tab: FlowBrowserTab) -> PaperSearchRow {
        if let search = searches[tab] { return search }
        let prompt = tab == .flows ? String(localized: .Flows.flowsSearchPrompt) : String(localized: .Flows.flowsSearchTemplatesPrompt)
        let search = PaperSearchRow(prompt: prompt, style: Self.searchStyle, compactGlyph: true)
        search.onQuery = onQuery
        searches[tab] = search
        addSubview(search)
        return search
    }

    func configure(layout: FlowBrowserLayout, tab: FlowBrowserTab, query: String, filterTitle: String, menu: UIMenu) -> CGFloat {
        if tab != selected { searches[selected]?.endEditing(true) }
        selected = tab
        let search = search(for: tab)
        let font = layout.font(13, .subheadline, weight: .semibold, rounded: true)
        tabHeight = tabs.configure(selected: FlowBrowserTab.allCases.firstIndex(of: tab) ?? 0, font: font, width: layout.width)
        for (owner, row) in searches { row.isHidden = owner != tab }
        search.configure(query: query, category: layout.category)
        searchHeight = max(44, layout.font(15, .body).lineHeight + 10)

        filter.isHidden = tab == .templates
        filter.menu = menu
        filter.accessibilityLabel = String(localized: .Flows.flowsFilterSpoken(filter: filterTitle))
        filterLabel.text = filterTitle
        filterLabel.font = font
        let natural = (filterTitle as NSString).size(withAttributes: [.font: font]).width + 68
        stacked = layout.category.isAccessibilityCategory || natural > layout.width * 0.52
        filterWidth = min(ceil(natural), stacked ? layout.width : layout.width * 0.52)
        let labelSize = filterLabel.sizeThatFits(CGSize(width: filterWidth - 63, height: .greatestFiniteMagnitude))
        filterHeight = max(44, ceil(labelSize.height) + 12)
        accessibilityElements = tabs.buttons.map { $0 as Any } + [search] + (filter.isHidden ? [] : [filter])
        setNeedsLayout()
        return tabHeight + 10 + (filter.isHidden ? searchHeight : stacked ? searchHeight + 8 + filterHeight : max(searchHeight, filterHeight))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        tabs.frame = CGRect(x: 0, y: 0, width: width, height: tabHeight)
        let y = tabHeight + 10
        let searchWidth = filter.isHidden || stacked ? width : width - 8 - filterWidth
        searches[selected]?.frame = CGRect(x: 0, y: y, width: searchWidth, height: searchHeight)
        filter.frame = CGRect(x: stacked ? 0 : width - filterWidth, y: stacked ? y + searchHeight + 8 : y,
                              width: filterWidth, height: filterHeight)
        filter.layer.cornerRadius = min(22, filterHeight / 2)
        PaperBorder.hairline.apply(to: filter.layer, traits: traitCollection)
        filterIcon.frame = CGRect(x: 14, y: (filterHeight - 15) / 2, width: 15, height: 15)
        filterArrow.frame = CGRect(x: filterWidth - 23, y: (filterHeight - 10) / 2, width: 10, height: 10)
        filterLabel.frame = CGRect(x: 36, y: 0, width: max(1, filterWidth - 63), height: filterHeight)
    }
}
