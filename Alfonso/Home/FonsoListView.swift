import UIKit

/// Every agent as a row: its creature, its name, and how many asks wait on the reader. It opens in place of the page when the
/// dock is pulled up, so an agent can be found by reading down instead of swiping along a strip.
final class FonsoListView: UIView, UITableViewDataSource, UITableViewDelegate {
    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    /// The list is about to move under a finger.
    var onDrag: (() -> Void)?

    private(set) var items: [DockItem] = []
    /// The paper behind the rows. It fades over the page on its own while the rows arrive.
    let ground = UIView()
    let table = UITableView(frame: .zero, style: .plain)
    /// Stands where the dock's lens was.
    let closeButton = UIButton(configuration: .glassCircle(symbol: "chevron.down", pointSize: 17, weight: .medium, foreground: .label))

    /// Agents whose creature is on its way to or from its row. The row keeps its place empty.
    var travelling: Set<String> = [] {
        didSet { for cell in visibleCells { cell.showsCreature = !travelling.contains(cell.agentID) } }
    }

    static let closeButtonSize: CGFloat = 52
    /// How far past its top the list is pulled down to close it.
    static let pullToClose: CGFloat = 72

    init(items: [DockItem], topInset: CGFloat, bottomInset: CGFloat) {
        super.init(frame: .zero)
        self.items = Self.ordered(items)
        ground.backgroundColor = PaperPalette.paper
        addSubview(ground)
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.contentInsetAdjustmentBehavior = .never
        table.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        table.verticalScrollIndicatorInsets = table.contentInset
        table.rowHeight = FonsoListCell.height(for: traitCollection)
        table.dataSource = self
        table.delegate = self
        table.register(FonsoListCell.self, forCellReuseIdentifier: FonsoListCell.reuseID)
        addSubview(table)
        closeButton.accessibilityLabel = String(localized: .Home.fonsoListClose)
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        addSubview(closeButton)
        accessibilityViewIsModal = false
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: FonsoListView, _) in
            view.table.rowHeight = FonsoListCell.height(for: view.traitCollection)
            view.table.reloadData()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformEscape() -> Bool {
        onClose?()
        return true
    }

    /// Those who wait on the reader come first, the ones that are stopped until they get an answer before the others. All the rest
    /// follow by name, because that is how somebody looks for one.
    static func ordered(_ items: [DockItem]) -> [DockItem] {
        items.sorted { one, other in
            if one.needsAttention != other.needsAttention { return one.needsAttention }
            if one.isBlocking != other.isBlocking { return one.isBlocking }
            if one.waitingCount != other.waitingCount { return one.waitingCount > other.waitingCount }
            return one.displayName.localizedStandardCompare(other.displayName) == .orderedAscending
        }
    }

    /// New counts and pictures go into the rows as they stand. Only when agents came or went, as with another filter, is the list
    /// put in order again: a row never moves away from under a finger.
    func update(_ next: [DockItem]) {
        let byID = Dictionary(next.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        if byID.count == items.count, items.allSatisfy({ byID[$0.agentID] != nil }) {
            items = items.compactMap { byID[$0.agentID] }
            for cell in visibleCells {
                if let item = byID[cell.agentID] { cell.show(item) }
            }
        } else {
            items = Self.ordered(next)
            table.reloadData()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ground.frame = bounds
        table.setFrameKeepingBounce(bounds)
    }

    // MARK: rows

    var visibleCells: [FonsoListCell] { table.visibleCells.compactMap { $0 as? FonsoListCell } }

    /// Where an agent's creature is in its row, in the coordinate space of `target`, whether or not the row is on screen.
    func creatureFrame(of agentID: String, in target: UIView) -> CGRect? {
        guard let row = items.firstIndex(where: { $0.agentID == agentID }) else { return nil }
        let rect = table.rectForRow(at: IndexPath(row: row, section: 0))
        return table.convert(FonsoListCell.creatureFrame(in: rect), to: target)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: FonsoListCell.reuseID, for: indexPath)
        if let cell = cell as? FonsoListCell {
            cell.show(items[indexPath.row])
            cell.showsCreature = !travelling.contains(cell.agentID)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // The table answers a tap inside a transaction that lets nothing animate, so the way back begins right after it.
        let agentID = items[indexPath.row].agentID
        DispatchQueue.main.async { [weak self] in self?.onPick?(agentID) }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { onDrag?() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking, scrollView.isDragging,
              scrollView.contentOffset.y < -scrollView.contentInset.top - Self.pullToClose else { return }
        Haptics.play(.light)
        onClose?()
    }
}

final class FonsoListCell: UITableViewCell {
    static let reuseID = "fonso"
    static let creatureSide: CGFloat = AlfonsoDockView.restingDiameter
    static let sideInset: CGFloat = 20

    private(set) var agentID = ""
    private let face = CreatureImageView(side: creatureSide, shape: .natural)
    private let quiet = QuietMarkView()
    let nameLabel = UILabel()
    let countLabel = UILabel()

    var showsCreature = true {
        didSet {
            face.isHidden = !showsCreature
            quiet.alpha = showsCreature ? 1 : 0
        }
    }

    static func nameFont(for traits: UITraitCollection) -> UIFont {
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
    }

    static func height(for traits: UITraitCollection) -> CGFloat {
        max(creatureSide + 14, ceil(nameFont(for: traits).lineHeight) + 28)
    }

    static func creatureFrame(in row: CGRect) -> CGRect {
        CGRect(x: row.minX + sideInset, y: row.midY - creatureSide / 2, width: creatureSide, height: creatureSide)
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let pressed = UIView()
        pressed.backgroundColor = PaperPalette.hover
        selectedBackgroundView = pressed
        quiet.onFaceAlpha = { [weak face] in face?.alpha = $0 }
        nameLabel.textColor = PaperPalette.ink
        nameLabel.lineBreakMode = .byTruncatingTail
        countLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        countLabel.textColor = PaperPalette.onAmber
        countLabel.textAlignment = .center
        countLabel.clipsToBounds = true
        for view in [face, quiet, nameLabel, countLabel] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ item: DockItem) {
        agentID = item.agentID
        face.image = item.avatar
        face.backgroundColor = item.avatar == nil ? .tertiarySystemFill : nil
        face.layer.cornerRadius = item.avatar == nil ? Self.creatureSide / 2 : 0
        quiet.update(item.quietMark)
        nameLabel.text = item.displayName
        nameLabel.font = Self.nameFont(for: traitCollection)
        countLabel.text = "\(item.waitingCount)"
        countLabel.isHidden = !item.needsAttention
        countLabel.backgroundColor = item.isBlocking ? PaperPalette.brick : PaperPalette.amber
        accessibilityLabel = item.spokenWaiting
        accessibilityValue = item.quietMark?.name
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let row = contentView.bounds
        face.frame = Self.creatureFrame(in: row)
        quiet.place(over: face.frame)
        let count = CGSize(width: max(24, ceil(countLabel.intrinsicContentSize.width) + 14), height: 24)
        countLabel.frame = CGRect(x: row.maxX - Self.sideInset - count.width, y: row.midY - count.height / 2, width: count.width, height: count.height)
        countLabel.layer.cornerRadius = count.height / 2
        let x = face.frame.maxX + 14
        let end = countLabel.isHidden ? row.maxX - Self.sideInset : countLabel.frame.minX - 12
        nameLabel.frame = CGRect(x: x, y: 0, width: max(0, end - x), height: row.height)
    }
}
