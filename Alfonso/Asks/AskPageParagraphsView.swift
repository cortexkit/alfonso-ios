import UIKit

/// Plain paragraphs share the page's scroll view. Keep a small window of
/// labels, and keep the full text in reading order for VoiceOver.
final class AskPageParagraphsView: UIView {
    private let paragraphs: [String]
    private let style: ProseStyle
    private let mentions: MentionDisplaySnapshot
    private var request: Geometry?
    private var worker: Task<Void, Never>?
    private var prepared: [Paragraph] = []
    private var visibleMeasurements: [Int: Paragraph] = [:]
    private var drawnLabels: [Int: UILabel] = [:]
    private var frames: [CGRect] = []
    private var elements: [Int: ParagraphElement] = [:]
    private var transitioning = false
    var sizeDidChange: ((AskPageParagraphsView) -> Void)?

    init(_ paragraphs: [String], style: ProseStyle, mentions: MentionDisplaySnapshot) {
        self.paragraphs = paragraphs
        self.style = style
        self.mentions = mentions
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    var preparedParagraphCount: Int { prepared.count }
    var mountedParagraphCount: Int { drawnLabels.count }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let parameters = Geometry(width: size.width, scale: max(1, traitCollection.displayScale))
        if parameters != request { startPreparation(parameters) }
        return CGSize(width: size.width, height: totalHeight())
    }

    private func totalHeight() -> CGFloat {
        let gap = CGFloat(max(0, paragraphs.count - 1)) * MarkdownProseView.blockSpacing
        return paragraphs.indices.reduce(gap) { $0 + estimate(at: $1).height }
    }

    private func estimate(at index: Int) -> CGSize {
        if prepared.indices.contains(index) { return prepared[index].size }
        if let measured = visibleMeasurements[index] { return measured.size }
        let width = request?.width ?? bounds.width
        let lineHeight = style.font.lineHeight
        let textLength = CGFloat(paragraphs[index].utf16.count)
        let lines = max(1, ceil(textLength * style.font.pointSize * 0.5 / max(1, width)))
        return CGSize(width: width, height: lines * lineHeight)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            Task { @MainActor [weak self] in
                guard let self, self.window == nil, self.prepared.isEmpty else { return }
                self.cancelPreparation()
                self.request = nil
            }
        } else { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let parameters = Geometry(width: bounds.width, scale: max(1, traitCollection.displayScale))
        if parameters != request { startPreparation(parameters) }
        positionParagraphs()
        updateViewport()
    }

    private func positionParagraphs() {
        var y: CGFloat = 0
        frames = paragraphs.indices.map { index in
            let size = estimate(at: index)
            defer { y += size.height + MarkdownProseView.blockSpacing }
            return CGRect(origin: CGPoint(x: 0, y: y), size: size)
        }
        for (index, label) in drawnLabels { label.frame = frames[index] }
        for (index, element) in elements { element.accessibilityFrameInContainerSpace = frames[index] }
    }

    private var outerScroll: UIScrollView? {
        var parent = superview
        while let view = parent {
            if let scroll = view as? UIScrollView { return scroll }
            parent = view.superview
        }
        return nil
    }

    func updateViewport() {
        guard !transitioning, let window, let parameters = request, frames.count == paragraphs.count else { return }
        let drawable: CGRect
        if let scroll = outerScroll {
            drawable = convert(scroll.bounds, from: scroll)
        } else { drawable = convert(window.bounds, from: window) }
        guard drawable.height > 0 else { return }
        transitioning = true
        defer { transitioning = false }
        let desired = frames.indices.filter { frames[$0].intersects(drawable) }
        let retained = Set(desired)
        for index in drawnLabels.keys.filter({ !retained.contains($0) }) {
            drawnLabels.removeValue(forKey: index)?.removeFromSuperview()
        }
        var changedHeight = false
        var memo: [String: Paragraph] = [:]
        for index in desired where drawnLabels[index] == nil {
            let data: Paragraph
            if prepared.indices.contains(index) { data = prepared[index] }
            else if let measure = visibleMeasurements[index] { data = measure }
            else {
                let paragraph = paragraphs[index]
                if let existing = memo[paragraph] { data = existing }
                else {
                    let typed = Self.attributed(paragraph, style: style, mentions: mentions)
                    let size = label(for: typed).sizeThatFits(CGSize(width: parameters.width, height: .greatestFiniteMagnitude))
                    data = Paragraph(text: typed, size: size)
                    memo[paragraph] = data
                }
                visibleMeasurements[index] = data
                changedHeight = changedHeight || abs(data.size.height - frames[index].height) > 0.01
            }
            let label = label(for: data.text)
            label.frame = CGRect(origin: frames[index].origin, size: data.size)
            addSubview(label)
            drawnLabels[index] = label
        }
        if changedHeight {
            positionParagraphs()
            sizeDidChange?(self)
        }
    }

    override func accessibilityElementCount() -> Int { prepared.count }

    override func accessibilityElement(at index: Int) -> Any? {
        guard prepared.indices.contains(index), frames.indices.contains(index) else { return nil }
        if let existing = elements[index] { return existing }
        let element = ParagraphElement(owner: self, index: index, label: prepared[index].text.string)
        element.accessibilityFrameInContainerSpace = frames[index]
        elements[index] = element
        return element
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
        guard let paragraph = element as? ParagraphElement, paragraph.paragraphs === self else { return NSNotFound }
        return paragraph.index
    }

    private func label(for text: NSAttributedString) -> UILabel {
        let label = AskPageProseLabel()
        label.numberOfLines = 0
        label.font = style.font
        label.lineBreakStrategy = .standard
        label.attributedText = text
        label.isAccessibilityElement = false
        return label
    }

    private func focus(_ index: Int) {
        guard let scroll = outerScroll, frames.indices.contains(index) else { return }
        let target = scroll.convert(frames[index], from: self)
        scroll.scrollRectToVisible(target, animated: false)
        updateViewport()
    }

    private final class ParagraphElement: UIAccessibilityElement {
        weak var paragraphs: AskPageParagraphsView?
        let index: Int

        init(owner: AskPageParagraphsView, index: Int, label: String) {
            self.paragraphs = owner
            self.index = index
            super.init(accessibilityContainer: owner)
            isAccessibilityElement = true
            accessibilityLabel = label
            accessibilityTraits = .staticText
        }

        override func accessibilityElementDidBecomeFocused() {
            super.accessibilityElementDidBecomeFocused()
            paragraphs?.focus(index)
        }
    }
}

private extension AskPageParagraphsView {
    struct Geometry: Equatable, Sendable {
        let width: CGFloat
        let scale: CGFloat
    }

    struct Paragraph: @unchecked Sendable {
        let text: NSAttributedString
        let size: CGSize
    }

    // The worker has immutable font/text inputs and a scratch TextKit stack;
    // it never reads or makes a view.
    struct Plan: @unchecked Sendable {
        let paragraphs: [String]
        let geometry: Geometry
        let style: ProseStyle
        let mentions: MentionDisplaySnapshot
    }

    func cancelPreparation() {
        worker?.cancel()
        worker = nil
    }

    func startPreparation(_ parameters: Geometry) {
        guard parameters.width > 0 else { return }
        cancelPreparation()
        request = parameters
        prepared.removeAll()
        visibleMeasurements.removeAll()
        let plan = Plan(paragraphs: paragraphs, geometry: parameters, style: style, mentions: mentions)
        worker = Task.detached(priority: .utility) { [weak self] in
            let measured = Self.measure(plan)
            guard !Task.isCancelled else { return }
            await self?.install(measured, for: parameters)
        }
    }

    func install(_ measured: [Paragraph], for parameters: Geometry) {
        guard !Task.isCancelled, request == parameters, measured.count == paragraphs.count else { return }
        let oldHeight = totalHeight()
        prepared = measured
        worker = nil
        positionParagraphs()
        if abs(totalHeight() - oldHeight) > 0.01 { sizeDidChange?(self) }
        updateViewport()
    }

    nonisolated static func measure(_ plan: Plan) -> [Paragraph] {
        let meter = RoomRowTextMeter()
        var memo: [String: Paragraph] = [:]
        return plan.paragraphs.compactMap { source in
            guard !Task.isCancelled else { return nil }
            if let existing = memo[source] { return existing }
            let text = attributed(source, style: plan.style, mentions: plan.mentions)
            let fitted = meter.size(text, width: plan.geometry.width, rounds: false)
            let scale = plan.geometry.scale
            let width = min(plan.geometry.width, ceil(fitted.width * scale) / scale)
            let height = ceil(fitted.height * scale) / scale
            let result = Paragraph(text: text, size: CGSize(width: width, height: height))
            memo[source] = result
            return result
        }
    }

    nonisolated static func attributed(_ text: String, style: ProseStyle, mentions: MentionDisplaySnapshot) -> NSAttributedString {
        AskPageUI.standardParagraphs(MarkdownAttributedText.inline(text, font: style.font,
            lineSpacing: style.lineSpacing, keepingLinks: true, mentions: mentions, color: style.color,
            linkColor: style.linkColor, underlineLinks: true, preservingBaseFont: true))
    }
}
