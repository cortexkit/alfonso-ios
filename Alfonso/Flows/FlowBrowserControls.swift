import UIKit

/// The search field and the round filter button above the list. They stay attached while only the rows change, so the software keyboard
/// and the insertion point survive edits.
@MainActor
final class FlowBrowserControls: UIView {
    private static let searchStyle = PaperSurface.Style(radius: 22,
        fill: UIColor(light: UIColor(red: 0.929, green: 0.917, blue: 0.890, alpha: 1),
                      dark: UIColor(red: 0.204, green: 0.196, blue: 0.184, alpha: 1)),
        border: .init(width: 0, color: .clear), shadow: nil)
    private static let button: CGFloat = 44, gap: CGFloat = 10
    private let search: PaperSearchRow
    private let filter = UIButton(type: .custom)
    private var searchHeight = FlowBrowserControls.button
    var searchIsEditing: Bool { search.isEditing }

    init(onQuery: @escaping (String) -> Void) {
        search = PaperSearchRow(prompt: String(localized: .Flows.flowsSearchPrompt), style: Self.searchStyle, compactGlyph: true)
        super.init(frame: .zero)
        search.onQuery = onQuery
        filter.showsMenuAsPrimaryAction = true
        filter.setImage(UIImage(systemName: "line.3.horizontal.decrease",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        filter.layer.cornerRadius = Self.button / 2
        addSubview(search)
        addSubview(filter)
        accessibilityElements = [search, filter]
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshShadow() }
        refreshShadow()
    }

    required init?(coder: NSCoder) { nil }

    /// - Parameter filterTitle: Whose automations are listed, for VoiceOver.
    func configure(layout: FlowBrowserLayout, query: String, filterTitle: String, isFiltered: Bool, menu: UIMenu) -> CGFloat {
        search.configure(query: query, category: layout.category)
        searchHeight = max(Self.button, layout.font(15, .body).lineHeight + 10)
        filter.menu = menu
        filter.accessibilityLabel = String(localized: .Flows.flowsFilterSpoken(filter: filterTitle))
        filter.backgroundColor = isFiltered ? PaperPalette.ink : PaperPalette.card
        filter.tintColor = isFiltered ? PaperPalette.paper : PaperPalette.ink
        setNeedsLayout()
        return searchHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        search.frame = CGRect(x: 0, y: 0, width: bounds.width - Self.button - Self.gap, height: searchHeight)
        filter.frame = CGRect(x: bounds.width - Self.button, y: (searchHeight - Self.button) / 2, width: Self.button, height: Self.button)
    }

    private func refreshShadow() { PaperShadow.warm.apply(to: filter.layer, traits: traitCollection) }
}
