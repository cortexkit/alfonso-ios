import UIKit

final class AgentDetailsCell: AgentPageCell<AgentDetailsRow.Action> {
    private let backing = AgentDetailsPinnedBacking()
    private(set) var rowID: AgentDetailsRow.ID?

    func configure(_ row: AgentDetailsRow, tint: CreatureTint, scope: ChatLinkScope,
                   now: Date, openNote: @escaping (AgentPagePresentation.NeedsYouItem) -> Void,
                   perform: @escaping (AgentDetailsRow.Action) -> Void) {
        rowID = row.id
        backing.isHidden = row.id != .tabs
        if row.id == .tabs, backing.superview !== contentView { contentView.insertSubview(backing, at: 0) }
        if let note = row.note {
            showNote(note, before: row.before, width: row.width, height: row.bodyHeight, open: openNote)
            updateNote(note, now: now)
        } else {
            creatureRole = .details
            drawsCardShadow = true
            let canvasHeight = row.bodyHeight + (row.card == nil ? 0 : row.after)
            draw(width: row.width, height: canvasHeight, before: row.before, pieces: row.pieces,
                 card: row.card, radius: row.radius, tabs: row.id == .tabs, action: row.action,
                 accessibility: nil, hint: row.accessibilityHint, tint: tint, scope: scope, stripWidth: row.stripWidth,
                 button: { piece, _ in (piece.buttonStyle ?? .init(), piece.accessibilityLabel, false) }, perform: perform)
            updateClock(row, now: now)
            if row.id == .header { connectCreatureConcealment() }
        }
        contentView.alpha = row.opacity
    }

    func updateClock(_ row: AgentDetailsRow, now: Date) {
        if let note = row.note { updateNote(note, now: now); return }
        for (index, clock) in row.clock {
            if case .shell(let shell) = clock {
                replaceShellMark(ShellsWording.mark(shell, now: now), at: index)
            } else {
                replaceClockText(clock.text(at: now), at: index)
            }
        }
    }

    private func updateNote(_ note: AgentBoardRow.Note, now: Date) {
        let age = note.item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) }
        updateNoteAge(age)
    }

    func setBacking(tint: CreatureTint, topDepth: CGFloat, width: CGFloat, alpha: CGFloat) {
        guard rowID == .tabs else { return }
        let depth = max(0, topDepth)
        backing.frame = CGRect(x: -AgentDetailsLayout.horizontalInset, y: -depth, width: width,
                               height: depth + bounds.height + AgentDetailsPinnedBacking.foot)
        backing.alpha = alpha
        backing.tint = tint
    }
}

/// Pins the tab item without putting the rest of the page in a supplementary
/// view. When its original frame leaves the viewport the layout still asks
/// the collection for the same cell, with the same selected tab and controls.
final class AgentDetailsLayout: UICollectionViewFlowLayout {
    static let horizontalInset: CGFloat = 18
    var tabsIndexPath: IndexPath?

    override init() {
        super.init()
        minimumLineSpacing = 0
        minimumInteritemSpacing = 0
        sectionInset = UIEdgeInsets(top: 10, left: Self.horizontalInset, bottom: 40, right: Self.horizontalInset)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var originalTabFrame: CGRect? { tabsIndexPath.flatMap { super.layoutAttributesForItem(at: $0)?.frame } }
    var pinnedBottom: CGFloat? {
        guard let frame = originalTabFrame, let collectionView else { return nil }
        let edge = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        return edge >= frame.minY ? edge + frame.height : nil
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let attributes = super.layoutAttributesForItem(at: indexPath) else { return nil }
        return indexPath == tabsIndexPath ? pinned(attributes) : attributes
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard var attributes = super.layoutAttributesForElements(in: rect) else { return nil }
        if let index = tabsIndexPath, let original = super.layoutAttributesForItem(at: index) {
            let tabs = pinned(original)
            attributes.removeAll { $0.representedElementCategory == .cell && $0.indexPath == index }
            if rect.intersects(tabs.frame) { attributes.append(tabs) }
        }
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        tabsIndexPath != nil || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }

    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if let index = tabsIndexPath { context.invalidateItems(at: [index]) }
        return context
    }

    private func pinned(_ original: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard let collectionView, let copy = original.copy() as? UICollectionViewLayoutAttributes else { return original }
        var frame = copy.frame
        frame.origin.y = max(frame.minY, collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
        copy.frame = frame
        copy.zIndex = 10
        return copy
    }
}

/// The pinned bar covers the scroll content behind the title without taking
/// any of its touches, and fades into the list over its last few points.
final class AgentDetailsPinnedBacking: UIView {
    static let foot: CGFloat = 18
    static let reveal: CGFloat = 12

    var tint: CreatureTint = .neutral { didSet { if tint != oldValue { setNeedsLayout() } } }
    private let wash = CAGradientLayer()
    private let maskGradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.addSublayer(wash)
        layer.mask = maskGradient
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AgentDetailsPinnedBacking, _) in self.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height > 0 else { return }
        let paper = AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = paper
        wash.frame = CGRect(x: 0, y: 0, width: bounds.width, height: AgentPageGround.washHeight)
        wash.colors = [tint.washColor.resolvedColor(with: traitCollection).cgColor, paper]
        maskGradient.frame = bounds
        maskGradient.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        maskGradient.locations = [0, NSNumber(value: max(0, 1 - Self.foot / bounds.height)), 1]
        CATransaction.commit()
    }

    static func shown(headerTop: CGFloat) -> CGFloat {
        min(max(1 - headerTop / reveal, 0), 1)
    }
}
