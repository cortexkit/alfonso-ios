import UIKit

/// Frames are prepared before applying the snapshot. A changed frame does not
/// replace its view; in particular it doesn't take focus from an editing field.
@MainActor
final class RoomsCollection<Row: Equatable> {
    struct Item: Equatable {
        let id: String
        let row: Row
    }

    let view: UICollectionView
    private let layout = RoomCollectionLayout()
    private var items: [Item] = []
    private var rows: [String: Row] = [:]
    private var make: (Row) -> UIView
    private lazy var dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: view) {
        [weak self] collection, path, id in
        guard let cell = collection.dequeueReusableCell(withReuseIdentifier: "room-row", for: path) as? RoomCollectionCell else {
            preconditionFailure("Room cell registration returned the wrong type")
        }
        if let self, let row = rows[id] {
            viewsConfigured += 1
            cell.install(make(row))
        }
        return cell
    }
    private(set) var snapshotsApplied = 0
    private(set) var viewsConfigured = 0

    init(make: @escaping (Row) -> UIView) {
        self.make = make
        view = RoomCollectionView(frame: .zero, collectionViewLayout: layout)
        view.register(RoomCollectionCell.self, forCellWithReuseIdentifier: "room-row")
        view.contentInsetAdjustmentBehavior = .never
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.allowsSelection = false
    }

    func render(_ next: [Item], frames: [CGRect], size: CGSize, animated: Bool = false) {
        layout.setFrames(frames, size: size)
        guard next != items else { return }
        let changed = next.filter { old in rows[old.id].map { $0 != old.row } ?? false }.map(\.id)
        items = next
        rows = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0.row) })
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(next.map(\.id))
        snapshot.reloadItems(changed)
        snapshotsApplied += 1
        dataSource.apply(snapshot, animatingDifferences: animated)
    }
}

private final class RoomCollectionCell: UICollectionViewCell {
    func install(_ content: UIView) {
        contentView.subviews.forEach { $0.removeFromSuperview() }
        content.frame = contentView.bounds
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(content)
    }
}

private final class RoomCollectionView: UICollectionView {
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        if super.accessibilityScroll(direction) { return true }
        switch direction {
        case .next, .previous:
            guard let layout = collectionViewLayout as? RoomCollectionLayout,
                  let path = layout.nextRow(outside: bounds, forward: direction == .next),
                  let target = layout.layoutAttributesForItem(at: path) else { return false }
            scrollRectToVisible(target.frame, animated: false)
            layoutIfNeeded()
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .layoutChanged, argument: cellForItem(at: path))
            }
            return true
        default: return false
        }
    }
}

private final class RoomCollectionLayout: UICollectionViewLayout {
    private var frames: [CGRect] = []
    private var size: CGSize = .zero

    func setFrames(_ frames: [CGRect], size: CGSize) {
        guard frames != self.frames || size != self.size else { return }
        self.frames = frames
        self.size = size
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize { size }

    func nextRow(outside viewport: CGRect, forward: Bool) -> IndexPath? {
        let index = forward ? frames.firstIndex { $0.midY >= viewport.maxY }
            : frames.lastIndex { $0.midY < viewport.minY }
        return index.map { IndexPath(item: $0, section: 0) }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.indices.compactMap { index in
            guard frames[index].intersects(rect) else { return nil }
            return layoutAttributesForItem(at: IndexPath(item: index, section: 0))
        }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard frames.indices.contains(path.item) else { return nil }
        let item = UICollectionViewLayoutAttributes(forCellWith: path)
        item.frame = frames[path.item]
        return item
    }
}

@MainActor
enum RoomsUI {
    typealias Ink = AgentPagePalette.UIColors

    static func label(_ text: String, font: UIFont, color: UIColor = Ink.ink, lines: Int = 0) -> UILabel {
        let label = PaperText.label(text, color: color)
        label.font = font
        label.numberOfLines = lines
        label.isAccessibilityElement = true
        return label
    }

    static func symbol(_ name: String, size: CGFloat, color: UIColor, weight: UIImage.SymbolWeight = .semibold) -> UIImageView {
        let image = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight)))
        image.tintColor = color
        image.contentMode = .center
        return image
    }

    static func iconButton(_ label: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system, primaryAction: UIAction { _ in action() })
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.tintColor = Ink.ink
        button.accessibilityLabel = label
        return button
    }

    static func place(_ size: CGSize, x: CGFloat, y: CGFloat) -> CGRect {
        CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    static func placeSheetList(_ list: UIScrollView, in view: UIView) {
        var frame = view.safeAreaLayoutGuide.layoutFrame
        frame.size.height = max(0, view.bounds.maxY - frame.minY)
        list.setFrameKeepingBounce(frame)
        // Rows draw under the home indicator as they scroll, but the last
        // row can still come to rest above it.
        let bottom = view.safeAreaInsets.bottom
        if list.contentInset.bottom != bottom { list.contentInset.bottom = bottom }
    }

    static func unit(_ value: CGFloat) -> CGFloat { (value * 3).rounded() / 3 }

    static func textSize(_ text: String, font: UIFont, width: CGFloat, lines: Int = 0) -> CGSize {
        let size = PaperText.size(text, font: font, width: width, wraps: lines != 1)
        let height = lines == 0 ? size.height : min(size.height, CGFloat(lines) * PaperText.lineHeight(font))
        // A label that is a fraction of a point too low for its last line leaves that line out, so several lines are never rounded down.
        let wraps = height > PaperText.lineHeight(font) + 1
        return CGSize(width: min(max(1, width), PaperText.drawingWidth(size.width)),
            height: wraps ? (height * 3 - 0.001).rounded(.up) / 3 : unit(height))
    }
}
