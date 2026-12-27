import UIKit

/// A search field and adaptive grid shared by room creation and invitations.
@MainActor
final class RoomAgentPicker {
    private enum Row: Equatable {
        case header, search, message(String), footer(String, card: Bool)
        case agent(String, RoomAuthor, selected: Bool, enabled: Bool)
    }

    private let header: UIView
    private let searchBar: RoomAgentSearchView
    private let choose: (String) -> Void
    private lazy var collection = RoomsCollection<Row> { [weak self] row in self?.make(row) ?? UIView() }
    var view: UICollectionView { collection.view }
    var snapshotsApplied: Int { collection.snapshotsApplied }
    var viewsConfigured: Int { collection.viewsConfigured }

    init(header: UIView, search: String, didSearch: @escaping (String) -> Void, choose: @escaping (String) -> Void) {
        self.header = header
        self.choose = choose
        searchBar = RoomAgentSearchView(search: search, changed: didSearch)
    }

    func render(width: CGFloat, category: UIContentSizeCategory, headerHeight: CGFloat, candidates: [RoomsViewModel.InviteCandidate],
                emptyText: String = String(localized: .Rooms.newRoomNoFonsos), search: String, selected: Set<String>, enabled: Bool, footer: [(String, Bool)]) {
        guard width > 40 else { return }
        let bodyWidth = width - 40
        var rows: [RoomsCollection<Row>.Item] = []
        var frames: [CGRect] = []
        func add(_ id: String, _ row: Row, _ frame: CGRect) {
            rows.append(.init(id: id, row: row)); frames.append(frame)
        }
        var y: CGFloat = 20
        if headerHeight > 0 { add("header", .header, CGRect(x: 20, y: y, width: bodyWidth, height: headerHeight)); y += headerHeight }
        let font = RoomFormFont.body(category)
        let searchHeight = RoomAgentSearchView.height(search: search, category: category)
        add("search", .search, CGRect(x: 20, y: y, width: bodyWidth, height: searchHeight))
        y += searchHeight + 14
        let filtered = Self.filtered(candidates, search: search)
        if filtered.isEmpty {
            let text = candidates.isEmpty ? emptyText : String(localized: .Rooms.newRoomNoMatch)
            let size = RoomsUI.textSize(text, font: font, width: bodyWidth)
            add("empty", .message(text), RoomsUI.place(size, x: 20, y: y)); y += size.height + 14
        }
        let columns = max(1, Int((bodyWidth + 10) / 106))
        let tileWidth = (bodyWidth - CGFloat(columns - 1) * 10) / CGFloat(columns)
        let nameFont = PaperText.font(.subheadline, category: category, weight: .semibold)
        for start in stride(from: 0, to: filtered.count, by: columns) {
            let agents = filtered[start..<min(start + columns, filtered.count)]
            let height = agents.map { RoomPickerTile.height(name: $0.name, font: nameFont, width: tileWidth,
                scale: view.traitCollection.displayScale) }.max() ?? 144
            for (column, candidate) in agents.enumerated() {
                add("agent-\(candidate.agentID)", .agent(candidate.agentID, candidate.author,
                    selected: selected.contains(candidate.agentID), enabled: enabled),
                    CGRect(x: 20 + CGFloat(column) * (tileWidth + 10), y: y, width: tileWidth, height: height))
            }
            y += height + 10
        }
        for (index, line) in footer.enumerated() {
            let footnote = index == 0
            let font = footnote ? RoomFormFont.footnote(category) : RoomFormFont.body(category)
            let inset: CGFloat = line.1 ? 16 : 0
            let size = RoomsUI.textSize(line.0, font: font, width: bodyWidth - 2 * inset)
            y += index == 0 ? 2 : 20
            add("footer-\(index)", .footer(line.0, card: line.1),
                CGRect(x: 20, y: y, width: line.1 ? bodyWidth : size.width, height: size.height + 2 * inset))
            y += size.height + 2 * inset
        }
        collection.render(rows, frames: frames, size: CGSize(width: width, height: max(0, y + 20)))
    }

    static func filtered(_ candidates: [RoomsViewModel.InviteCandidate], search: String) -> [RoomsViewModel.InviteCandidate] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return candidates }
        return candidates.filter { $0.name.localizedCaseInsensitiveContains(wanted) }
    }

    private func make(_ row: Row) -> UIView {
        let category = view.traitCollection.preferredContentSizeCategory
        switch row {
        case .header: return header
        case .search: return searchBar
        case let .message(text): return RoomsUI.label(text, font: RoomFormFont.body(category), color: RoomsUI.Ink.inkSoft)
        case let .footer(text, card):
            let label = RoomsUI.label(text, font: card ? RoomFormFont.body(category) : RoomFormFont.footnote(category), color: RoomsUI.Ink.inkSoft)
            guard card else { return label }
            label.accessibilityIdentifier = "room-create-failure"
            return PaperSurface(style: .warm(radius: 18), content: label,
                                insets: .init(top: 16, left: 16, bottom: 16, right: 16))
        case let .agent(id, author, selected, enabled):
            return RoomPickerTile(author: author, selected: selected, enabled: enabled) { [weak self] in self?.choose(id) }
        }
    }
}

private final class RoomAgentSearchView: UIView {
    private let field = UITextField()
    private let symbol = RoomsUI.symbol("magnifyingglass", size: 15, color: RoomsUI.Ink.inkFaint, weight: .regular)
    private lazy var searchIcon = UIAccessibilityElement(accessibilityContainer: symbol)
    private lazy var clear = RoomsUI.iconButton(String(localized: .Rooms.fonsoSearchClear), symbol: "xmark.circle.fill") { [weak self] in
        self?.field.text = ""
        self?.notify()
    }
    private let surface = PaperSurface(style: .warm(radius: 14))
    private let changed: (String) -> Void

    init(search: String, changed: @escaping (String) -> Void) {
        self.changed = changed
        super.init(frame: .zero)
        field.text = search
        field.placeholder = String(localized: .Rooms.newRoomSearch)
        field.accessibilityLabel = String(localized: .Rooms.deskSearchFonsos)
        field.accessibilityValue = search.isEmpty ? String(localized: .Rooms.newRoomSearch) : search
        field.textColor = RoomsUI.Ink.ink
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.addTarget(self, action: #selector(notify), for: .editingChanged)
        [symbol, field, clear].forEach(surface.content.addSubview)
        searchIcon.accessibilityLabel = String(localized: .Rooms.fonsoSearchIcon)
        searchIcon.accessibilityTraits = .image
        symbol.accessibilityElements = [searchIcon]
        symbol.isAccessibilityElement = false
        addSubview(surface)
        clear.isHidden = search.isEmpty
    }

    required init?(coder: NSCoder) { nil }

    @objc private func notify() {
        let text = field.text ?? ""
        clear.isHidden = text.isEmpty
        field.accessibilityValue = text.isEmpty ? String(localized: .Rooms.newRoomSearch) : text
        setNeedsLayout()
        changed(text)
    }

    static func height(search: String, category: UIContentSizeCategory) -> CGFloat {
        fieldHeight(search: search, category: category) + 28
    }

    private static func fieldHeight(search: String, category: UIContentSizeCategory) -> CGFloat {
        let line = PaperText.lineHeight(RoomFormFont.body(category))
        return max(line, search.isEmpty ? 22 : 19.67)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        let font = RoomFormFont.body(traitCollection.preferredContentSizeCategory)
        field.font = font
        let scale = font.pointSize / 15
        let symbolWidth = 14.33 * scale, symbolHeight = 14.67 * scale
        let symbolX = 14 + 1.67 * scale
        symbol.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize))
        clear.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(font: font), forImageIn: .normal)
        let category = traitCollection.preferredContentSizeCategory
        let alignment: CGFloat = category.isAccessibilityCategory || traitCollection.displayScale <= 2 ? 0.5 : 0
        symbol.frame = CGRect(x: symbolX, y: bounds.midY - symbolHeight / 2 + alignment, width: symbolWidth, height: symbolHeight)
        searchIcon.accessibilityFrameInContainerSpace = symbol.bounds
        let fieldX = 14 + 17.67 * scale + 8
        let clearWidth = 17.67 * scale
        field.frame = CGRect(x: fieldX, y: 14, width: max(0, bounds.width - fieldX - 14 - (clear.isHidden ? 0 : 8 + clearWidth)), height: bounds.height - 28)
        clear.frame = CGRect(x: bounds.width - 14 - clearWidth, y: bounds.midY - 8.5 * scale, width: clearWidth, height: 17 * scale)
    }
}

private final class RoomPickerTile: UIControl {
    private let surface: PaperSurface
    private let face: UIView
    private let name: UILabel
    private let mark: UIImageView

    init(author: RoomAuthor, selected: Bool, enabled: Bool, action: @escaping () -> Void) {
        let border: PaperBorder = selected ? .init(width: 1.5, color: RoomsUI.Ink.ink.withAlphaComponent(0.5)) : .hairline
        surface = PaperSurface(style: .warm(radius: 20, border: border))
        face = RoomRowView.avatar(author, size: 48)
        name = RoomsUI.label(author.name, font: .systemFont(ofSize: 15, weight: .semibold), lines: 2)
        mark = RoomsUI.symbol(selected ? "checkmark.circle.fill" : "plus.circle", size: 18, color: selected ? RoomsUI.Ink.ink : RoomsUI.Ink.inkFaint, weight: .regular)
        super.init(frame: .zero)
        name.textAlignment = .center
        surface.isUserInteractionEnabled = false
        surface.accessibilityElementsHidden = true
        [face, name, mark].forEach(surface.content.addSubview)
        addSubview(surface)
        isAccessibilityElement = true
        accessibilityLabel = author.name
        accessibilityValue = selected ? String(localized: .Rooms.catSelected) : String(localized: .Rooms.catNotSelected)
        accessibilityTraits = .button
        if selected { accessibilityTraits.insert(.selected) }
        if !enabled { accessibilityTraits.insert(.notEnabled) }
        isEnabled = enabled
        alpha = enabled ? 1 : 0.5
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    static func height(name: String, font: UIFont, width: CGFloat, scale: CGFloat) -> CGFloat {
        max(128, 48 + 20 + 18 + nameSize(name, font: font, width: width - 16, scale: scale).height) + 16
    }

    private static func nameSize(_ name: String, font: UIFont, width: CGFloat, scale: CGFloat) -> CGSize {
        var size = RoomsUI.textSize(name, font: font, width: width, lines: 2)
        if size.height > PaperText.lineHeight(font) { size.height += scale > 2 ? 2.67 : 2 }
        return size
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        let category = traitCollection.preferredContentSizeCategory
        let font = PaperText.font(.subheadline, category: category, weight: .semibold)
        let size = Self.nameSize(name.text ?? "", font: font, width: bounds.width - 16, scale: traitCollection.displayScale)
        let y = (bounds.height - 48 - 20 - 18 - size.height) / 2
        face.frame = CGRect(x: bounds.midX - 24, y: y, width: 48, height: 48)
        name.font = font
        name.frame = RoomsUI.place(size, x: bounds.midX - size.width / 2, y: y + 58)
        mark.frame = CGRect(x: bounds.midX - 14, y: name.frame.maxY + 10, width: 28, height: 18)
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

@MainActor
enum RoomFormFont {
    static func title(_ category: UIContentSizeCategory) -> UIFont { PaperSheetStyle.titleFont(category) }
    static func cardTitle(_ category: UIContentSizeCategory) -> UIFont { PaperText.font(.title3, category: category, weight: .semibold, design: .rounded) }
    static func body(_ category: UIContentSizeCategory) -> UIFont { PaperText.font(.subheadline, category: category) }
    static func footnote(_ category: UIContentSizeCategory) -> UIFont { PaperText.font(.footnote, category: category) }
}
