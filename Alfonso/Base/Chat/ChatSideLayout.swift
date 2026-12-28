import UIKit

/// A measured row contains no views until the collection asks for a visible cell.
@MainActor
package struct ChatSideRow {
    package let id: String
    package let height: CGFloat
    package let makeView: (() -> UIView)?

    package init(id: String, height: CGFloat, makeView: (() -> UIView)?) {
        self.id = id
        self.height = height
        self.makeView = makeView
    }
}

/// A row whose controls can reach past its edge, where its cell takes no taps.
@MainActor
package protocol ChatSideOverhang: UIView {
    /// The control at `point`, which may be outside the row.
    func overhang(at point: CGPoint) -> UIView?
}

@MainActor
package final class ChatSideList: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private var rows: [ChatSideRow] = []
    private var installingMeasurements = false
    package var gap: CGFloat = 0
    package var onScroll: (() -> Void)?
    package private(set) var snapshotsApplied = 0
    package private(set) var rowsConfigured = 0
    #if DEBUG
    package private(set) weak var accessibilityScrollTarget: NSObject?
    #endif

    package init() {
        let layout = UICollectionViewFlowLayout()
        layout.estimatedItemSize = .zero
        super.init(frame: .zero, collectionViewLayout: layout)
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        dataSource = self
        delegate = self
        register(ChatSideCell.self, forCellWithReuseIdentifier: "row")
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package func replace(with rows: [ChatSideRow], keeping anchor: String? = nil) {
        let oldY = anchor.flatMap { position(of: $0) }
        self.rows = rows
        snapshotsApplied += 1
        reloadData()
        layoutIfNeeded()
        if let anchor, let oldY, let newY = position(of: anchor) {
            contentOffset.y += newY - oldY
        }
    }

    /// Adds an exact offscreen suffix without replacing the already installed cells.
    package func appendMeasuredRows(_ suffix: [ChatSideRow]) {
        guard !suffix.isEmpty else { return }
        let first = rows.count
        let indices = suffix.indices.map { IndexPath(item: first + $0, section: 0) }
        UIView.performWithoutAnimation {
            performBatchUpdates {
                rows.append(contentsOf: suffix)
                insertItems(at: indices)
            }
        }
        snapshotsApplied += 1
    }

    package var firstViewportRow: (id: String, y: CGFloat)? { viewportAnchor(measuredOnly: false) }

    private func viewportAnchor(measuredOnly: Bool) -> (id: String, y: CGFloat)? {
        let top = bounds.minY + contentInset.top
        let bottom = bounds.maxY - contentInset.bottom
        for path in indexPathsForVisibleItems.sorted(by: { $0.item < $1.item }) {
            guard rows.indices.contains(path.item),
                  !measuredOnly || rows[path.item].makeView != nil,
                  let frame = collectionViewLayout.layoutAttributesForItem(at: path)?.frame,
                  frame.maxY > top, frame.minY < bottom else { continue }
            return (rows[path.item].id, frame.minY - contentOffset.y)
        }
        return nil
    }

    package func installMeasurements(_ measured: [(Int, ChatSideRow)]) {
        let anchor = viewportAnchor(measuredOnly: true) ?? firstViewportRow
        let anchorIndex = anchor.flatMap { anchor in rows.firstIndex { $0.id == anchor.id } }
        let originalOffset = contentOffset.y
        var delta: CGFloat = 0
        for (index, row) in measured {
            if let anchorIndex, index < anchorIndex { delta += row.height - rows[index].height }
            rows[index] = row
        }
        // Adjust the offset in the same layout pass as the heights. Existing
        // cells are kept so an on-screen control keeps its focus and state.
        installingMeasurements = true
        defer { installingMeasurements = false }
        let context = UICollectionViewFlowLayoutInvalidationContext()
        context.invalidateFlowLayoutDelegateMetrics = true
        context.contentOffsetAdjustment.y = delta
        collectionViewLayout.invalidateLayout(with: context)
        layoutIfNeeded()
        if let anchor, let y = position(of: anchor.id) {
            let first = -contentInset.top
            let last = max(first, contentSize.height - bounds.height + contentInset.bottom)
            // Preserve the small edge offset used when centering short threads.
            if originalOffset >= first - 1, originalOffset <= last + abs(delta) + 1 {
                contentOffset.y = min(last, max(first - 0.5, y - anchor.y))
            }
        }
        for path in indexPathsForVisibleItems {
            if let cell = cellForItem(at: path) as? ChatSideCell { fillMeasuredCell(cell, at: path) }
        }
    }

    private func position(of id: String) -> CGFloat? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return collectionViewLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame.minY
    }

    package func center(_ id: String, at viewportY: CGFloat? = nil) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        layoutIfNeeded()
        let path = IndexPath(item: index, section: 0)
        if let viewportY, let layout = collectionViewLayout.layoutAttributesForItem(at: path) {
            let first = -contentInset.top
            let last = max(first, contentSize.height - bounds.height + contentInset.bottom)
            // A short thread stays at its leading edge even when it has a focus.
            contentOffset.y = last == first ? first - 0.5 : min(last, max(first, layout.frame.midY - viewportY))
        } else {
            scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
        return true
    }

    package func scrollToEnd() {
        layoutIfNeeded()
        contentOffset.y = max(-contentInset.top, contentSize.height - bounds.height + contentInset.bottom)
    }

    package override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        for case let cell as ChatSideCell in visibleCells {
            guard let row = cell.overhang else { continue }
            if let control = row.overhang(at: convert(point, to: row)) { return control }
        }
        return hit
    }

    package override var accessibilityElements: [Any]? {
        get {
            // The reuse pool can insert a recycled cell ahead of its logical
            // predecessor even though the two are drawn in the right order.
            indexPathsForVisibleItems.sorted { $0.item < $1.item }.compactMap { cellForItem(at: $0) }
        }
        set { super.accessibilityElements = newValue }
    }

    package override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let sign: CGFloat
        switch direction {
        case .down, .next: sign = 1
        case .up, .previous: sign = -1
        default: return super.accessibilityScroll(direction)
        }
        let first = -contentInset.top
        let last = max(first, contentSize.height - bounds.height + contentInset.bottom)
        // Leave one row of overlap so a partially visible row cannot be
        // skipped between accessibility pages.
        let overlap = visibleCells.map(\.bounds.height).max() ?? 0
        let page = bounds.height - contentInset.top - contentInset.bottom
        let step = max(page / 2, page - overlap)
        let target = min(last, max(first, contentOffset.y + sign * step))
        guard abs(target - contentOffset.y) > 0.5 else { return false }
        let before = accessibilityVisibleIndices()
        setContentOffset(CGPoint(x: contentOffset.x, y: target), animated: false)
        layoutIfNeeded()
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        let after = accessibilityVisibleIndices()
        let next = sign > 0 ? after.first { $0.item > (before.last?.item ?? -1) }
                            : after.last { $0.item < (before.first?.item ?? rows.count) }
        let focus = next.flatMap { cellForItem(at: $0) }.flatMap { firstAccessibleChild(of: $0) }
        #if DEBUG
        accessibilityScrollTarget = focus
        #endif
        if let focus { UIAccessibility.post(notification: .layoutChanged, argument: focus) }
        return true
    }

    private func accessibilityVisibleIndices() -> [IndexPath] {
        let top = bounds.minY + contentInset.top
        let bottom = bounds.maxY - contentInset.bottom
        return indexPathsForVisibleItems.filter { path in
            guard let frame = cellForItem(at: path)?.frame else { return false }
            return frame.midY >= top && frame.midY < bottom
        }.sorted { $0.item < $1.item }
    }

    private func firstAccessibleChild(of view: UIView) -> NSObject? {
        guard !view.isHidden, !view.accessibilityElementsHidden, view.alpha > 0.01 else { return nil }
        if view.isAccessibilityElement { return view }
        if let children = view.accessibilityElements, let first = children.first as? NSObject { return first }
        return view.subviews.lazy.compactMap { self.firstAccessibleChild(of: $0) }.first
    }

    package func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

    package func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = dequeueReusableCell(withReuseIdentifier: "row", for: indexPath) as! ChatSideCell
        cell.show(rows[indexPath.item].makeView?())
        rowsConfigured += 1
        return cell
    }

    package func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let cell = cell as? ChatSideCell { fillMeasuredCell(cell, at: indexPath) }
    }

    private func fillMeasuredCell(_ cell: ChatSideCell, at path: IndexPath) {
        guard cell.isPlaceholder, rows.indices.contains(path.item), let view = rows[path.item].makeView else { return }
        cell.show(view())
        rowsConfigured += 1
    }

    package func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: bounds.width, height: rows[indexPath.item].height)
    }

    package func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { gap }

    package func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !installingMeasurements { onScroll?() }
    }
}

private final class ChatSideCell: UICollectionViewCell {
    private var shown: UIView?

    var isPlaceholder: Bool { shown == nil }
    var overhang: (any ChatSideOverhang)? { shown as? any ChatSideOverhang }

    func show(_ view: UIView?) {
        shown?.removeFromSuperview()
        shown = view
        guard let view else { return }
        view.frame = contentView.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(view)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        shown?.removeFromSuperview()
        shown = nil
    }
}

/// The bar covers the top of the scroll view. Safe areas are content insets so
/// rows can scroll under the fade and all the way to the bottom of the screen.
@MainActor
open class ChatSidePage: UIViewController {
    package enum RowStart {
        case top, bottom, row(String, at: CGFloat)
    }

    package enum RowMeasurement<Input, Layout> {
        case detached(@Sendable (Input) -> Layout)
        case batched(@MainActor (Input) -> Layout)

        @MainActor package func measure(_ input: Input) -> Layout {
            switch self {
            case let .detached(measure): measure(input)
            case let .batched(measure): measure(input)
            }
        }
    }

    package let list = ChatSideList()
    package var bar: UIView? { didSet { mount(bar, replacing: oldValue) } }
    package var footer: UIView? { didSet { mount(footer, replacing: oldValue) } }
    package var topPadding: CGFloat = 0
    package var bottomPadding: CGFloat = 0
    open var bottomSafeInset: CGFloat { view.safeAreaInsets.bottom }
    private var lastSize = CGSize.zero
    private var lastCategory: UIContentSizeCategory?
    private var needsRows = true
    private var rowWorker: Task<Void, Never>?
    private var rowRequest = 0
    package var isMeasuringRows: Bool { rowWorker != nil }
    #if DEBUG
    package private(set) var rowsMeasuredSynchronously = 0
    package private(set) var longestMeasurementBatch: Duration = .zero
    #endif

    deinit { rowWorker?.cancel() }

    open override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.addSubview(list)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: UIView, _) in
            self?.invalidateRows()
        }
    }

    open override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if rowWorker != nil { invalidateRows() }
    }

    open override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if needsRows { view.setNeedsLayout() }
    }

    private func mount(_ overlay: UIView?, replacing old: UIView?) {
        old?.removeFromSuperview()
        if let overlay { view.addSubview(overlay) }
        view.accessibilityElements = [bar, list, footer].compactMap { $0 }
        view.setNeedsLayout()
    }

    package final func invalidateRows() {
        cancelRowMeasurement()
        needsRows = true
        viewIfLoaded?.setNeedsLayout()
    }

    private func cancelRowMeasurement() {
        rowRequest += 1
        rowWorker?.cancel()
        rowWorker = nil
    }

    open override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var safe = view.safeAreaInsets
        safe.bottom = bottomSafeInset
        let width = max(1, view.bounds.width - safe.left - safe.right)
        let size = CGSize(width: width, height: view.bounds.height)
        let category = view.traitCollection.preferredContentSizeCategory
        list.setFrameKeepingBounce(CGRect(x: safe.left, y: 0, width: width, height: size.height))
        let barHeight = bar is PaperPageTopBar ? PaperPageTopBar.height(category: category) : bar?.sizeThatFits(size).height ?? 0
        bar?.frame = CGRect(x: safe.left, y: safe.top, width: width, height: barHeight)
        let footerHeight = footer?.sizeThatFits(size).height ?? 0
        footer?.frame = CGRect(x: safe.left, y: size.height - footerHeight - safe.bottom, width: width, height: footerHeight)
        let insets = UIEdgeInsets(top: safe.top + barHeight + topPadding, left: 0,
                                  bottom: safe.bottom + footerHeight + bottomPadding, right: 0)
        if list.contentInset != insets {
            let wasAtTop = abs(list.contentOffset.y + list.contentInset.top) < 1
            list.contentInset = insets
            list.verticalScrollIndicatorInsets = UIEdgeInsets(top: safe.top + barHeight, left: 0,
                                                              bottom: safe.bottom + footerHeight, right: 0)
            if wasAtTop { list.contentOffset.y = -insets.top }
        }
        let geometryChanged = lastSize != size || lastCategory != category
        guard needsRows || geometryChanged else { return }
        cancelRowMeasurement()
        needsRows = false
        lastSize = size
        lastCategory = category
        placeRows(width: width, category: category, geometryChanged: geometryChanged)
    }

    open func placeRows(width: CGFloat, category: UIContentSizeCategory, geometryChanged: Bool) {}

    /// Install exact heights for the entry viewport and one screen of scroll
    /// room. The rest contribute estimated heights but do not create views.
    package final func placeMeasuredRows<Input: Sendable, Layout: Sendable>(
        before: [ChatSideRow] = [], inputs: [Input], after: [ChatSideRow] = [],
        id: (Input) -> String, estimate: CGFloat, startingAt start: RowStart? = nil, keeping anchor: String? = nil,
        measurement: RowMeasurement<Input, Layout>,
        draw: @escaping @MainActor @Sendable (Input, Layout) -> ChatSideRow
    ) {
        let ids = inputs.map(id)
        let gap = list.gap
        let usableHeight = max(1, list.bounds.height - list.contentInset.top - list.contentInset.bottom)
        let budget = list.bounds.height + usableHeight
        let visible = list.firstViewportRow
        let selection = start ?? visible.map { .row($0.id, at: $0.y) } ?? .top
        let pivot: (Int, CGFloat)? = if case let .row(id, y) = selection {
            ids.firstIndex(of: id).map { ($0, y) }
        } else { nil }
        var measured: [Int: ChatSideRow] = [:]
        func take(_ index: Int) -> CGFloat {
            let input = inputs[index]
            let row = draw(input, measurement.measure(input))
            measured[index] = row
            return row.height + gap
        }
        func span(_ rows: [ChatSideRow]) -> CGFloat { rows.reduce(0) { $0 + $1.height + gap } }

        if let (pivot, y) = pivot {
            let height = take(pivot)
            var above = max(0, y) + usableHeight / 2
            var below = max(0, budget - above - height)
            var low = pivot - 1, high = pivot + 1
            while low >= 0, above > 0 { above -= take(low); low -= 1 }
            below += max(0, above - span(before))
            while high < inputs.count, below > 0 { below -= take(high); high += 1 }
            var remaining = below - span(after)
            while low >= 0, remaining > 0 { remaining -= take(low); low -= 1 }
        } else if case .bottom = selection {
            var remaining = budget - span(after)
            for index in inputs.indices.reversed() {
                guard remaining > 0 else { break }
                remaining -= take(index)
            }
        } else {
            var remaining = budget - span(before)
            for index in inputs.indices {
                guard remaining > 0 else { break }
                remaining -= take(index)
            }
        }
        #if DEBUG
        rowsMeasuredSynchronously = measured.count
        longestMeasurementBatch = .zero
        #endif

        let pending = inputs.indices.filter { measured[$0] == nil }
        let estimatedHeight = measured.isEmpty ? estimate : measured.values.reduce(0) { $0 + $1.height } / CGFloat(measured.count)
        let rows = ids.enumerated().map { index, id in
            measured[index] ?? ChatSideRow(id: id, height: max(1, estimatedHeight), makeView: nil)
        }
        list.replace(with: before + rows + after, keeping: anchor ?? (start == nil ? visible?.id : nil))
        guard !pending.isEmpty else { return }
        let request = rowRequest
        let prefixCount = before.count
        switch measurement {
        case let .detached(measure):
            rowWorker = Task.detached(priority: .userInitiated) { [weak self] in
                var layouts: [(Int, Layout)] = []
                layouts.reserveCapacity(pending.count)
                for index in pending {
                    guard !Task.isCancelled else { return }
                    layouts.append((index, measure(inputs[index])))
                }
                guard !Task.isCancelled else { return }
                await self?.finishRowMeasurement(request) {
                    layouts.map { index, layout in (prefixCount + index, draw(inputs[index], layout)) }
                }
            }
        case let .batched(measure):
            // Some transcript measurements use UIKit text views. Keep them on
            // the main actor and yield between small batches so scrolling can run.
            rowWorker = Task { [weak self] in
                var layouts: [(Int, ChatSideRow)] = []
                layouts.reserveCapacity(pending.count)
                for start in stride(from: 0, to: pending.count, by: 6) {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                    guard !Task.isCancelled, let self, request == rowRequest else { return }
                    #if DEBUG
                    let began = ContinuousClock.now
                    #endif
                    for index in pending[start..<min(start + 6, pending.count)] {
                        let input = inputs[index]
                        layouts.append((prefixCount + index, draw(input, measure(input))))
                    }
                    #if DEBUG
                    longestMeasurementBatch = max(longestMeasurementBatch, began.duration(to: .now))
                    #endif
                }
                self?.finishRowMeasurement(request) { layouts }
            }
        }
    }

    private func finishRowMeasurement(_ request: Int, rows: @MainActor () -> [(Int, ChatSideRow)]) {
        guard !Task.isCancelled, request == rowRequest else { return }
        list.installMeasurements(rows())
        rowWorker = nil
    }
}

/// Places drawn labels at their measured bounds; padding stays on the row or card.
package struct ChatSideText: Sendable {
    package let text: String
    package var font: UIFont
    package var color: UIColor = AgentPagePalette.UIColors.ink
    package var tracking: CGFloat = 0
    package var wraps = true

    @MainActor package static var displayScale: CGFloat { max(2, UITraitCollection.current.displayScale) }

    @MainActor package static func lineHeight(_ font: UIFont) -> CGFloat { ceil(font.lineHeight * displayScale - 0.00001) / displayScale }

    @MainActor package func size(_ width: CGFloat) -> CGSize { size(width, scale: Self.displayScale) }

    package func size(_ width: CGFloat, scale: CGFloat) -> CGSize {
        Self.measure(text, font: font, width: width, scale: scale, tracking: tracking, wraps: wraps)
    }

    package nonisolated static func measure(_ text: String, font: UIFont, width: CGFloat, scale: CGFloat,
                                   tracking: CGFloat = 0, wraps: Bool = true) -> CGSize {
        var size = PaperText.size(text, font: font, width: width, tracking: tracking, wraps: wraps)
        let height = size.height < font.lineHeight + 1 ? font.lineHeight : size.height
        size.height = ceil(height * scale - 0.00001) / scale
        return size
    }

    @MainActor @discardableResult
    package func add(to view: UIView, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment = .left,
             measuredSize: CGSize? = nil) -> CGRect {
        let size = measuredSize ?? size(width)
        let label = PaperText.label(text, color: color)
        label.font = font
        label.textAlignment = alignment
        label.numberOfLines = wraps ? 0 : 1
        label.lineBreakStrategy = .standard
        if tracking != 0 { label.attributedText = NSAttributedString(string: text, attributes: PaperText.attributes(font: font, tracking: tracking)) }
        let drawn = min(width, PaperText.drawingWidth(size.width, scale: view.traitCollection.displayScale))
        let left = alignment == .right ? x + width - drawn : alignment == .center ? x + (width - drawn) / 2 : x
        label.frame = CGRect(x: left, y: y, width: drawn, height: size.height)
        view.addSubview(label)
        return label.frame
    }

    package init(text: String, font: UIFont, color: UIColor = AgentPagePalette.UIColors.ink, tracking: CGFloat = 0, wraps: Bool = true) {
        self.text = text
        self.font = font
        self.color = color
        self.tracking = tracking
        self.wraps = wraps
    }
}
