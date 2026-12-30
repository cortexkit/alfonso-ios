import UIKit

/// Only file rows in the scroll viewport own controls and layers. The rest
/// share the measured row plan, including their accessibility positions.
final class AskEvidenceRowsView: UIView {
    struct Input {
        enum Kind {
            case link(title: String, address: String)
            case missingLink(title: String, explanation: String)
            case file(title: String, digest: String, enabled: Bool, explanation: String?,
                      failure: String?, label: String, notes: String? = nil, news: String? = nil)
        }
        let kind: Kind
    }

    private let inputs: [Input]
    private let makeRow: (Int) -> UIView
    private let sizeDidChange: (AskEvidenceRowsView) -> Void
    private var request: Geometry?
    private var worker: Task<Void, Never>?
    private var prepared: [RowPlan] = []
    private var exactHeights: [Int: CGFloat] = [:]
    private var frames: [CGRect] = []
    private var separators: [Int: UIView] = [:]
    private var visibleRows: [Int: UIView] = [:]
    private var cachedAccessibility: [Any]?
    private var updating = false
    private(set) var rowsBuilt = 0

    init(inputs: [Input], makeRow: @escaping (Int) -> UIView, sizeDidChange: @escaping (AskEvidenceRowsView) -> Void) {
        self.inputs = inputs
        self.makeRow = makeRow
        self.sizeDidChange = sizeDidChange
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    var mountedRowCount: Int { visibleRows.count }
    var preparedRowCount: Int { prepared.count }

    private var divider: CGFloat { 1 / (request?.scale ?? max(1, traitCollection.displayScale)) }

    private func height(of index: Int) -> CGFloat {
        if let exact = exactHeights[index] { return exact }
        if prepared.indices.contains(index) { return prepared[index].height }
        return 42
    }

    private func totalHeight() -> CGFloat {
        inputs.indices.reduce(CGFloat(max(0, inputs.count - 1)) * (20 + divider)) { $0 + height(of: $1) }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        prepare(width: size.width)
        return CGSize(width: size.width, height: totalHeight())
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        prepare(width: bounds.width)
        positionRows()
        updateViewport()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setNeedsLayout() }
        else {
            Task { @MainActor [weak self] in
                guard let self, self.window == nil, self.prepared.isEmpty else { return }
                self.worker?.cancel()
                self.worker = nil
                self.request = nil
            }
        }
    }

    private func positionRows() {
        var y: CGFloat = 0
        frames = inputs.indices.map { index in
            let step = height(of: index)
            defer { y += step + 20 + divider }
            return CGRect(x: 0, y: y, width: bounds.width, height: step)
        }
        for (index, view) in visibleRows { view.frame = frames[index] }
        for (index, view) in separators { view.frame = dividerFrame(before: index) }
        cachedAccessibility = nil
    }

    private func dividerFrame(before index: Int) -> CGRect {
        CGRect(x: 0, y: frames[index].minY - 10 - divider, width: bounds.width, height: divider)
    }

    private var outerScroll: UIScrollView? {
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { return scroll }
            ancestor = view.superview
        }
        return nil
    }

    func updateViewport() {
        guard !updating, let window, frames.count == inputs.count, !frames.isEmpty else { return }
        let area = outerScroll.map { convert($0.bounds, from: $0) } ?? convert(window.bounds, from: window)
        updating = true
        defer { updating = false }
        let desired = frames.indices.filter { frames[$0].intersects(area) }
        let retained = Set(desired)
        let animating = UIView.inheritedAnimationDuration > 0
        var changed = false
        for index in visibleRows.keys.filter({ !retained.contains($0) && !animating }) {
            visibleRows.removeValue(forKey: index)?.removeFromSuperview()
            cachedAccessibility = nil
        }
        for index in desired {
            let existing = visibleRows[index]
            let view = existing ?? makeRow(index)
            if exactHeights[index] == nil {
                let fitted = view.sizeThatFits(CGSize(width: frames[index].width, height: .greatestFiniteMagnitude)).height
                changed = changed || abs(fitted - frames[index].height) > 0.01
                exactHeights[index] = fitted
            }
            if existing == nil {
                UIView.performWithoutAnimation {
                    view.frame = CGRect(origin: frames[index].origin, size: CGSize(width: frames[index].width, height: height(of: index)))
                    addSubview(view)
                    view.layoutIfNeeded()
                }
                visibleRows[index] = view
                rowsBuilt += 1
                AskPageUI.nameProse(in: view)
                cachedAccessibility = nil
            }
        }
        if changed {
            positionRows()
            sizeDidChange(self)
        }
        let dividers = Set(frames.indices.dropFirst().filter { dividerFrame(before: $0).intersects(area) })
        for index in separators.keys.filter({ !dividers.contains($0) }) { separators.removeValue(forKey: index)?.removeFromSuperview() }
        for index in dividers where separators[index] == nil {
            let line = UIView(frame: dividerFrame(before: index))
            line.backgroundColor = AskPageUI.Palette.hairline
            line.isUserInteractionEnabled = false
            addSubview(line)
            separators[index] = line
        }
    }

    override var accessibilityElements: [Any]? {
        get {
            if let cachedAccessibility { return cachedAccessibility }
            let values: [Any] = inputs.indices.flatMap { index -> [Any] in
                if let visible = visibleRows[index] { return [visible] }
                if !prepared.indices.contains(index) || !frames.indices.contains(index) { return [] }
                return prepared[index].leaves.map { leaf in
                    let frame = leaf.frame.offsetBy(dx: frames[index].minX, dy: frames[index].minY)
                    return VirtualLeaf(owner: self, index: index, leaf: leaf, frame: frame)
                }
            }
            cachedAccessibility = values
            return values
        }
        set { super.accessibilityElements = newValue }
    }

    private func focus(_ index: Int) {
        guard let scroll = outerScroll, frames.indices.contains(index) else { return }
        scroll.scrollRectToVisible(scroll.convert(frames[index], from: self), animated: false)
        updateViewport()
    }

    private func activate(_ index: Int, label: String) -> Bool {
        focus(index)
        func find(_ view: UIView) -> UIControl? {
            if let control = view as? UIControl, control.accessibilityLabel == label { return control }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let row = visibleRows[index], let control = find(row) else { return false }
        return control.accessibilityActivate()
    }

    private final class VirtualLeaf: UIAccessibilityElement {
        weak var rows: AskEvidenceRowsView?
        let index: Int

        init(owner: AskEvidenceRowsView, index: Int, leaf: Leaf, frame: CGRect) {
            rows = owner
            self.index = index
            super.init(accessibilityContainer: owner)
            isAccessibilityElement = true
            accessibilityLabel = leaf.label
            accessibilityHint = leaf.hint
            accessibilityValue = leaf.value
            accessibilityTraits = leaf.traits
            accessibilityFrameInContainerSpace = frame
        }

        override func accessibilityElementDidBecomeFocused() {
            super.accessibilityElementDidBecomeFocused()
            rows?.focus(index)
        }

        override func accessibilityActivate() -> Bool {
            guard accessibilityTraits.contains(.button), !accessibilityTraits.contains(.notEnabled), let accessibilityLabel else { return false }
            return rows?.activate(index, label: accessibilityLabel) ?? false
        }
    }
}

private extension AskEvidenceRowsView {
    struct Geometry: Equatable, Sendable {
        let width: CGFloat
        let scale: CGFloat
        let category: UIContentSizeCategory
    }

    struct Fonts: @unchecked Sendable {
        let body: UIFont
        let caption: UIFont
    }

    struct Measurement: @unchecked Sendable {
        let inputs: [Input]
        let geometry: Geometry
        let fonts: Fonts
    }

    struct Leaf: Sendable {
        let label: String
        var hint: String? = nil
        var value: String? = nil
        let traits: UIAccessibilityTraits
        let frame: CGRect
    }

    struct RowPlan: Sendable {
        let height: CGFloat
        let leaves: [Leaf]
    }

    func prepare(width: CGFloat) {
        let geometry = Geometry(width: width, scale: max(1, traitCollection.displayScale),
                                category: traitCollection.preferredContentSizeCategory)
        guard width > 0, request != geometry else { return }
        request = geometry
        worker?.cancel()
        prepared.removeAll()
        exactHeights.removeAll()
        let plan = measurement(for: geometry, inputs: inputs)
        worker = Task.detached(priority: .utility) { [weak self] in
            let rows = Self.measure(plan)
            guard !Task.isCancelled else { return }
            await self?.install(rows, for: geometry)
        }
    }

    func measurement(for geometry: Geometry, inputs: [Input]) -> Measurement {
        let fonts = Fonts(body: .preferredFont(forTextStyle: .body, compatibleWith: traitCollection),
                          caption: .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection))
        return Measurement(inputs: inputs, geometry: geometry, fonts: fonts)
    }

    func install(_ rows: [RowPlan], for geometry: Geometry) {
        guard !Task.isCancelled, request == geometry, rows.count == inputs.count else { return }
        let oldHeight = totalHeight()
        prepared = rows
        worker = nil
        positionRows()
        if abs(totalHeight() - oldHeight) > 0.01 { sizeDidChange(self) }
        updateViewport()
    }

    nonisolated static func measure(_ plan: Measurement) -> [RowPlan] {
        let meter = RoomRowTextMeter()
        let width = plan.geometry.width
        let scale = plan.geometry.scale
        let fonts = plan.fonts
        func fit(_ title: String, font: UIFont, width: CGFloat) -> CGSize {
            // A one-line UIKit label uses its font's line height. The scratch
            // text view adds leading that the native attachment labels do not.
            let singleLine = (title as NSString).size(withAttributes: [.font: font])
            if !title.contains("\n"), singleLine.width <= width {
                return CGSize(width: min(width, ceil(singleLine.width * scale) / scale),
                              height: ceil(font.lineHeight * scale) / scale)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakStrategy = .standard
            let text = NSAttributedString(string: title, attributes: [.font: font, .paragraphStyle: paragraph])
            let size = meter.size(text, width: width, rounds: false)
            return CGSize(width: min(width, ceil(size.width * scale) / scale), height: ceil(size.height * scale) / scale)
        }
        func fileButtonHeight(title: String, detail: String) -> CGFloat {
            let width = max(1, width - 52)
            return fit(title, font: fonts.body, width: width).height + 2 + fit(detail, font: fonts.caption, width: width).height
        }
        return plan.inputs.compactMap { input in
            guard !Task.isCancelled else { return nil }
            switch input.kind {
            case let .link(title, address):
                let height = fileButtonHeight(title: title, detail: address)
                let frame = CGRect(x: 0, y: 0, width: width, height: height)
                return RowPlan(height: height, leaves: [.init(label: String(localized: .Asks.attachmentOpenBrowser(title: title)), hint: address,
                                                               traits: [.button, .link], frame: frame)])
            case let .missingLink(title, explanation):
                let caption = fit(title, font: fonts.body, width: max(1, width - 28))
                let line = fit(explanation, font: fonts.caption, width: width)
                let leaves: [Leaf] = [
                    .init(label: title, traits: .staticText,
                          frame: CGRect(x: 1.5, y: 2, width: min(width, caption.width + 28), height: caption.height)),
                    .init(label: explanation, traits: .staticText,
                          frame: CGRect(origin: CGPoint(x: 0, y: 6 + caption.height), size: line)),
                ]
                return RowPlan(height: 8 + caption.height + line.height, leaves: leaves)
            case let .file(title, digest, enabled, explanation, failure, label, notes, news):
                var buttonHeight = fileButtonHeight(title: title, detail: digest)
                if let news { buttonHeight += 2 + fit(news, font: fonts.caption, width: max(1, width - 52)).height }
                if let failure { buttonHeight += 2 + fit(failure, font: fonts.caption, width: max(1, width - 52)).height }
                var leaves: [Leaf] = [.init(label: label, value: AskDetailView.rowValue(news: news, notes: notes, failure: failure), traits: enabled ? .button : [.button, .notEnabled],
                                           frame: CGRect(x: 0, y: 2, width: width, height: buttonHeight))]
                var y = 2 + buttonHeight
                if let explanation {
                    y += 8
                    let fitted = fit(explanation, font: fonts.caption, width: width)
                    leaves.append(.init(label: explanation, traits: .staticText,
                                        frame: CGRect(origin: CGPoint(x: 0, y: y), size: fitted)))
                    y += fitted.height
                }
                return RowPlan(height: y + 2, leaves: leaves)
            }
        }
    }
}
