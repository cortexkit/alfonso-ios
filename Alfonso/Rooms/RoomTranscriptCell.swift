import UIKit

@MainActor
final class RoomTranscriptCell: UICollectionViewCell {
    private var row: PreparedRoomRow?
    private var perform: ((RoomRowDrawing.Action) -> Void)?
    private var showProblem: ((String, UIView) -> Void)?
    private var appears = false
    private var drawn: UIView?
    /// What ``drawn`` was made from.
    private var drawing: RoomRowDrawing?
    private var redrawNeeded = true
    private var reusableProse: [SelectableMarkdownTextView] = []
    private var animatesFold = false
    private var foldControl: (action: RoomRowDrawing.Action, button: UIButton)?
    private var postMenu: RoomPostMenu?
    var copyDestination: TextCopyDestination?
    /// Opens the files and artifacts that a post names, on the computer with that machine ID.
    var linkScope: ((String) -> ChatLinkScope?)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (cell: Self, _) in
            if cell.appears { cell.draw() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func prepareForReuse() {
        super.prepareForReuse()
        didEndDisplaying()
        row = nil
        perform = nil
        showProblem = nil
        animatesFold = false
        copyDestination = nil
        linkScope = nil
    }

    func configure(_ row: PreparedRoomRow, showProblem: @escaping (String, UIView) -> Void,
                   perform: @escaping (RoomRowDrawing.Action) -> Void) {
        if appears, self.row?.input.id == row.input.id,
           case .post(let before)? = self.row?.input.content,
           case .post(let after) = row.input.content {
            animatesFold = before.unfolded != after.unfolded
        }
        self.row = row
        self.perform = perform
        self.showProblem = showProblem
        redrawNeeded = true
    }

    func willDisplay() {
        appears = true
        if redrawNeeded { draw() }
    }

    func didEndDisplaying() {
        appears = false
        foldControl = nil
        recycleDrawing()
        redrawNeeded = true
    }

    private func draw() {
        let moves = animatesFold && !UIAccessibility.isReduceMotionEnabled
        animatesFold = false
        guard moves, let before = foldParts else { return replaceDrawing() }
        let card = before.card.frame, words = before.words.frame, oldWords = before.words
        // The new drawing must not take these views, as they are still seen while the post closes.
        oldWords.removeFromSuperview()
        replaceDrawing()
        guard let now = foldParts else { return }
        let grows = now.card.frame.height - card.height
        let wasClipped = now.words.clipsToBounds
        now.words.clipsToBounds = true
        if grows < 0 {
            oldWords.frame.origin = .zero
            oldWords.backgroundColor = now.card.backgroundColor
            oldWords.isUserInteractionEnabled = false
            oldWords.accessibilityElementsHidden = true
            now.words.addSubview(oldWords)
        }
        RoomFoldMotion.run {
            RoomFoldMotion.reshape(now.card, from: card)
            RoomFoldMotion.reshape(now.words, from: words)
            for view in now.below + now.after { RoomFoldMotion.move(view, from: -grows) }
        } after: {
            oldWords.removeFromSuperview()
            now.words.clipsToBounds = wasClipped
        }
    }

    private var foldParts: RoomFoldParts? {
        guard let drawn, let drawing else { return nil }
        return RoomFoldParts(drawing, in: drawn)
    }

    private func replaceDrawing() {
        guard let row, let perform, let showProblem else { return }
        recycleDrawing()
        var scope: ChatLinkScope?
        if case .post(let post) = row.input.content, let machine = post.authorMachine { scope = linkScope?(machine) }
        if case .post(let post) = row.input.content, let seq = post.seq {
            postMenu = RoomPostMenu(agree: post.offersAgree ? { perform(.agree(seq)) } : nil, copy: { [weak self] in
                (self?.copyDestination ?? TextCopyDestination()).copy(post.body)
            }, report: post.offersReport ? { perform(.report(seq)) } : nil)
        }
        let content = RoomRowView.make(row.drawing, traits: traitCollection, makeProse: {
            self.reusableProse.popLast() ?? SelectableMarkdownTextView()
        }, showProblem: showProblem, installPostMenu: { [postMenu] in postMenu?.install(on: $0) },
            foldButton: foldButton, linkScope: scope, perform: perform)
        contentView.addSubview(content)
        drawn = content
        drawing = row.drawing
        redrawNeeded = false
    }

    // VoiceOver can keep the focused button after a cell is reconfigured.
    // Move that same button to the end of the freshly drawn post.
    private func foldButton(_ action: RoomRowDrawing.Action) -> UIButton {
        if let foldControl, foldControl.action == action { return foldControl.button }
        let button = UIButton(type: .custom, primaryAction: UIAction { [weak self] _ in
            guard self?.foldControl?.action == action else { return }
            self?.perform?(action)
        })
        foldControl = (action, button)
        return button
    }

    private func recycleDrawing() {
        guard let drawn else { return }
        func visit(_ view: UIView) {
            if let text = view as? SelectableMarkdownTextView, reusableProse.count < 12 {
                text.clearSelectionForReuse()
                text.linkScope = nil
                text.prefersContainingContextMenu = false
                text.accessibilityCustomActions = nil
                text.removeFromSuperview()
                reusableProse.append(text)
            } else {
                for child in view.subviews { visit(child) }
            }
        }
        visit(drawn)
        drawn.removeFromSuperview()
        self.drawn = nil
        drawing = nil
        postMenu = nil
    }
}

@MainActor
private final class RoomPostMenu: NSObject, UIContextMenuInteractionDelegate {
    private struct Action {
        let title: String
        let symbol: String
        let run: () -> Void
    }

    private let actions: [Action]

    init(agree: (() -> Void)?, copy: @escaping () -> Void, report: (() -> Void)?) {
        var actions: [Action] = []
        if let agree { actions.append(Action(title: String(localized: .Rooms.postMenuAgree), symbol: "hand.thumbsup", run: agree)) }
        actions.append(Action(title: String(localized: .Rooms.postMenuCopy), symbol: "doc.on.doc", run: copy))
        if let report { actions.append(Action(title: String(localized: .Reports.reportAction), symbol: "exclamationmark.bubble", run: report)) }
        self.actions = actions
    }

    func install(on card: UIView) {
        card.addInteraction(UIContextMenuInteraction(delegate: self))
        let customActions = actions.map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in
                action.run()
                return true
            }
        }
        var foundElement = false
        func visit(_ view: UIView) {
            guard !view.accessibilityElementsHidden else { return }
            if let text = view as? SelectableMarkdownTextView {
                text.prefersContainingContextMenu = true
            } else if !view.isAccessibilityElement {
                view.subviews.forEach(visit)
                return
            }
            view.accessibilityCustomActions = customActions
            foundElement = true
        }
        visit(card)
        if !foundElement {
            card.isAccessibilityElement = true
            card.accessibilityCustomActions = customActions
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [actions] _ in
            UIMenu(children: actions.map { action in
                UIAction(title: action.title, image: UIImage(systemName: action.symbol)) { _ in action.run() }
            })
        }
        configuration.preferredMenuElementOrder = .fixed
        return configuration
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        guard let card = interaction.view else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: card.bounds, cornerRadius: card.layer.cornerRadius)
        return UITargetedPreview(view: card, parameters: parameters)
    }
}

@MainActor
enum RoomRowView {
    static func make(_ drawing: RoomRowDrawing, traits: UITraitCollection,
                     makeProse: () -> SelectableMarkdownTextView = { SelectableMarkdownTextView() },
                     showProblem: @escaping (String, UIView) -> Void = { _, _ in },
                     installPostMenu: (UIView) -> Void = { _ in },
                     foldButton: ((RoomRowDrawing.Action) -> UIButton)? = nil,
                     linkScope: ChatLinkScope? = nil,
                     perform: @escaping (RoomRowDrawing.Action) -> Void) -> UIView {
        let view: UIView
        switch drawing.graphic {
        case let .group(fill, border, radius):
            let group = UIView()
            group.backgroundColor = fill
            let halfSide = min(drawing.width, drawing.height) / 2
            group.layer.cornerRadius = min(radius, halfSide)
            group.layer.cornerCurve = radius >= halfSide ? .circular : .continuous
            if let border {
                group.layer.borderWidth = 0.75
                group.layer.borderColor = border.resolvedColor(with: traits).cgColor
            }
            if radius > 0 { group.clipsToBounds = true }
            view = group
        case let .label(text, lines):
            let label = UILabel()
            label.attributedText = text
            label.numberOfLines = lines
            label.lineBreakMode = lines > 0 ? .byTruncatingTail : .byWordWrapping
            view = label
        case .prose(let text):
            let prose = makeProse()
            prose.setLinkedText(DeferredMentionChip.displaying(text, traits: traits), retention: .transient)
            // After the words: a scope asks its computer about the links that are shown.
            // A page that isn't a room draws with this type, too. It leaves `linkScope` nil and
            // gives `makeProse`'s view a scope of its own.
            if let linkScope { prose.linkScope = linkScope }
            view = prose
        case let .symbol(name, color, size):
            let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size))
            let symbol = UIImageView(image: image)
            symbol.tintColor = color
            symbol.contentMode = .scaleAspectFit
            view = symbol
        case .avatar(let author):
            view = avatar(author, size: drawing.width)
        case .spinner:
            let progress = UIActivityIndicatorView(style: .medium)
            progress.startAnimating()
            view = progress
        case let .trouble(id, trouble):
            let mark = SendProblemMarkButton(trouble: trouble)
            mark.addAction(UIAction { [weak mark] _ in
                if let mark { showProblem(id, mark) }
            }, for: .touchUpInside)
            view = mark
        case let .horizontalScroll(width, indicator):
            let scroll = UIScrollView()
            scroll.contentSize = CGSize(width: width, height: drawing.height)
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.showsHorizontalScrollIndicator = indicator
            scroll.showsVerticalScrollIndicator = false
            scroll.isDirectionalLockEnabled = true
            view = scroll
        }
        view.frame = drawing.frame
        for child in drawing.children {
            view.addSubview(make(child, traits: traits, makeProse: makeProse, showProblem: showProblem,
                                 installPostMenu: installPostMenu, foldButton: foldButton, linkScope: linkScope,
                                 perform: perform))
        }
        if let action = drawing.action {
            // Some actions, including Show more, are drawn by a label. Labels
            // ignore touches by default, including touches on their subviews.
            view.isUserInteractionEnabled = true
            view.isAccessibilityElement = false
            let retained: UIButton? = switch action {
            case .fold, .foldPending: foldButton?(action)
            default: nil
            }
            let button = retained ?? UIButton(type: .custom, primaryAction: UIAction { _ in perform(action) })
            button.frame = view.bounds
            button.accessibilityLabel = drawing.accessibilityLabel
            for child in view.subviews { child.accessibilityElementsHidden = true }
            view.addSubview(button)
        } else if let label = drawing.accessibilityLabel {
            view.isAccessibilityElement = true
            view.accessibilityLabel = label
            if case .group = drawing.graphic { view.accessibilityTraits = .staticText }
        }
        if drawing.isPostCard { installPostMenu(view) }
        return view
    }

    static func avatar(_ author: RoomAuthor, size: CGFloat) -> UIView {
        let view: UIView
        if let creature = author.creature {
            // The directory hands out the same raster as the dock, rather
            // than looking up a render tree for each author cell.
            let image = UIImageView(image: creature)
            image.contentMode = .scaleAspectFit
            image.layer.cornerRadius = size * 0.24
            view = image
        } else {
            let initial = UILabel()
            initial.text = String(author.name.prefix(1)).uppercased()
            initial.textAlignment = .center
            let base = UIFont.systemFont(ofSize: size * 0.42, weight: .bold)
            initial.font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: base.pointSize) } ?? base
            initial.textColor = author.tint.accentColor
            initial.backgroundColor = author.tint.washColor
            initial.layer.cornerRadius = size / 2
            view = initial
        }
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        view.accessibilityElementsHidden = true
        return view
    }
}

/// Rows have no estimated dimensions. Installation is the only pass over all
/// heights; a scrolling query starts at the first intersecting frame.
@MainActor
final class RoomRowsLayout: UICollectionViewLayout {
    private var rows: [UICollectionViewLayoutAttributes] = []
    private var size: CGSize = .zero
    private var pending: (rows: [UICollectionViewLayoutAttributes], size: CGSize)?

    override var collectionViewContentSize: CGSize { size }

    func install(_ heights: [CGFloat], width: CGFloat, restingSpace: CGFloat, bottomPadding: CGFloat) {
        let total = heights.reduce(0, +) + bottomPadding
        var y = max(0, restingSpace - total)
        let next = heights.enumerated().map { index, height in
            let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            attributes.frame = CGRect(x: 0, y: y, width: width, height: height)
            y += height
            return attributes
        }
        let nextSize = CGSize(width: width, height: max(total, restingSpace))
        // A diff can lay out the old snapshot before applying the new one.
        // Keep its frames and scroll range together until UIKit switches counts.
        if next.count != rows.count, collectionView != nil {
            pending = (next, nextSize)
        } else {
            pending = nil
            rows = next
            size = nextSize
        }
        invalidateLayout()
    }

    override func prepare() {
        super.prepare()
        guard let pending, let collectionView, collectionView.numberOfSections > 0,
              collectionView.numberOfItems(inSection: 0) == pending.rows.count else { return }
        rows = pending.rows
        size = pending.size
        self.pending = nil
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, rows.indices.contains(indexPath.item) else { return nil }
        return rows[indexPath.item]
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var start = 0
        var end = rows.count
        while start < end {
            let mid = (start + end) / 2
            if rows[mid].frame.maxY <= rect.minY { start = mid + 1 } else { end = mid }
        }
        return Array(rows[start...].prefix { $0.frame.minY < rect.maxY })
    }
}
