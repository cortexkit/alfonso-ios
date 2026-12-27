import UIKit

@MainActor
enum DiagnosticsRowStyle {
    static var meta: UIFont { PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true) }
    static let spinnerHeight: CGFloat = 20
    static var hairline: CGFloat { 1 / ChatSideText.displayScale }

    static func spinnerSide(_ category: UIContentSizeCategory) -> CGFloat {
        let height = PaperText.font(.body, category: category).lineHeight
        return max(spinnerHeight, height - 4)
    }

    static func spinner(side: CGFloat = spinnerHeight) -> UIActivityIndicatorView {
        let view = ChatSideSpinner(style: .medium)
        view.bounds.size = CGSize(width: spinnerHeight, height: spinnerHeight)
        view.transform = CGAffineTransform(scaleX: side / spinnerHeight, y: side / spinnerHeight)
        view.isAccessibilityElement = true
        view.accessibilityLabel = nil
        view.accessibilityValue = "1"
        view.accessibilityTraits = .updatesFrequently
        view.startAnimating()
        return view
    }

    static func loading(_ message: String, font: UIFont, into view: UIView, y: CGFloat, width: CGFloat, centered: Bool) {
        let text = ChatSideText(text: message, font: font, color: AgentPagePalette.UIColors.inkSoft)
        placeLoading(text, size: text.size(width - 30), into: view, y: y, width: width, centered: centered)
    }

    static func placeLoading(_ text: ChatSideText, size: CGSize, into view: UIView, y: CGFloat, width: CGFloat, centered: Bool) {
        let lead = centered ? (width - size.width - 30) / 2 : 0
        let indicator = spinner()
        indicator.center = CGPoint(x: lead + spinnerHeight / 2, y: y + spinnerHeight / 2)
        view.addSubview(indicator)
        text.add(to: view, x: lead + 30, y: y + (spinnerHeight - size.height) / 2, width: width - lead - 30,
                 measuredSize: centered ? nil : size)
    }
}

private final class ChatSideSpinner: UIActivityIndicatorView {
    override var accessibilityLabel: String? {
        get { nil }
        set { super.accessibilityLabel = newValue }
    }
}

final class SessionContextCard: UIView {
    typealias TextMeasure = @MainActor (ChatSideText, CGFloat) -> CGSize

    /// The list needs the height before it creates a card. Keep its measured
    /// label sizes and positions so creating or reusing a cell only places views.
    @MainActor
    final class Layout {
        private let breakdown: SessionContextReads.Breakdown
        private let providerTotal: Int64?
        private let providerTotalIsEstimate: Bool
        private let summarizer: SummarizerProgress?
        private let reason: Trouble?
        private let measureText: TextMeasure
        private var measured: Measurement?

        init(breakdown: SessionContextReads.Breakdown, providerTotal: Int64?, providerTotalIsEstimate: Bool = false,
             summarizer: SummarizerProgress? = nil, reason: Trouble? = nil,
             measureText: @escaping TextMeasure = { $0.size($1) }) {
            self.breakdown = breakdown
            self.providerTotal = providerTotal
            self.providerTotalIsEstimate = providerTotalIsEstimate
            self.summarizer = summarizer
            self.reason = reason
            self.measureText = measureText
        }

        private func measurement(width: CGFloat) -> Measurement {
            if let measured, measured.width == width { return measured }
            let result = SessionContextCard.measure(breakdown, providerTotal: providerTotal,
                                                    providerTotalIsEstimate: providerTotalIsEstimate, summarizer: summarizer,
                                                   reason: reason, width: width, measureText: measureText)
            measured = result
            return result
        }

        func height(width: CGFloat) -> CGFloat { measurement(width: width).height }

        func draw(in view: UIView, width: CGFloat) {
            for element in measurement(width: width).elements { element.add(to: view) }
        }
    }

    private let drawing: Layout
    private let surface = PaperSurface(style: .warm(radius: 22))
    private var drawnWidth: CGFloat = 0

    convenience init(breakdown: SessionContextReads.Breakdown, providerTotal: Int64?) {
        self.init(layout: Layout(breakdown: breakdown, providerTotal: providerTotal))
    }

    init(layout: Layout) {
        drawing = layout
        super.init(frame: .zero)
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: drawing.height(width: size.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        guard bounds.width != drawnWidth, bounds.width > 0 else { return }
        drawnWidth = bounds.width
        surface.content.subviews.forEach { $0.removeFromSuperview() }
        drawing.draw(in: surface.content, width: bounds.width)
    }

    static func notes(_ row: TokenBreakdown, window: Int64?, estimate: Bool) -> String {
        ContextHeaderSummary.notes(row, window: window, estimate: estimate)
    }

    static func name(_ part: TokenBreakdown.Part) -> String {
        let name = SessionDiagnosticsPresentation.partName(part.part)
        guard let count = part.count, count > 0 else { return name }
        return "\(name) · \(count)"
    }

    static var unattributedColor: UIColor { ContextTone.unattributed.uiColor }
    static func color(for part: String) -> UIColor { ContextTone.of(part).uiColor }

    private enum Element {
        case text(ChatSideText, CGSize, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment)
        case dot(CGRect, UIColor)
        case track(CGRect, [ContextHeaderSummary.Segment])
        case loading(CGRect, y: CGFloat, ChatSideText, CGSize)
        case summarizer(CGPoint, SummarizerProgressView.Layout)
        case box(CGPoint, MenuBox)

        @MainActor func add(to view: UIView) {
            switch self {
            case let .text(text, size, x, y, width, alignment):
                text.add(to: view, x: x, y: y, width: width, alignment: alignment, measuredSize: size)
            case let .dot(frame, color):
                let dot = UIView(frame: frame)
                dot.backgroundColor = color
                dot.layer.cornerRadius = 4
                view.addSubview(dot)
            case let .track(frame, segments):
                let track = UIView(frame: frame)
                track.backgroundColor = ContextTone.track.uiColor
                track.layer.cornerRadius = 6
                track.clipsToBounds = true
                view.addSubview(track)
                var x: CGFloat = 0
                for segment in segments {
                    let width = max(0, CGFloat(segment.fraction) * frame.width - 1.5)
                    let bar = UIView(frame: CGRect(x: x, y: 0, width: width, height: 12))
                    bar.backgroundColor = segment.tone.uiColor
                    track.addSubview(bar)
                    x += width + 1.5
                }
            case let .loading(frame, y, text, size):
                let layout = UIView(frame: frame)
                view.addSubview(layout)
                DiagnosticsRowStyle.placeLoading(text, size: size, into: layout, y: y, width: frame.width, centered: false)
            case let .summarizer(origin, layout):
                let progress = SummarizerProgressView(layout: layout)
                progress.frame.origin = origin
                let rule = UIView(frame: CGRect(x: origin.x, y: origin.y - 8, width: layout.width, height: 1))
                rule.backgroundColor = PaperPalette.hairline
                view.addSubview(rule)
                view.addSubview(progress)
            case let .box(origin, box):
                let made = box.make()
                made.frame = CGRect(origin: origin, size: box.size)
                view.addSubview(made)
            }
        }
    }

    private struct Measurement {
        let width: CGFloat
        let height: CGFloat
        let elements: [Element]
    }

    private static func measure(_ breakdown: SessionContextReads.Breakdown, providerTotal: Int64?, providerTotalIsEstimate: Bool,
                                summarizer: SummarizerProgress?, reason: Trouble?, width: CGFloat, measureText: TextMeasure) -> Measurement {
        let inset: CGFloat = 16
        let inside = max(1, width - 2 * inset)
        let palette = AgentPagePalette.UIColors.self
        var y = inset
        var elements: [Element] = []
        func line(_ value: String, size: CGFloat, color: UIColor) {
            let text = ChatSideText(text: value, font: .systemFont(ofSize: size), color: color)
            let textSize = measureText(text, inside)
            elements.append(.text(text, textSize, x: inset, y: y, width: inside, alignment: .left))
            y += textSize.height
        }
        /// Why there's no breakdown: Magic Context's own reason, or without one the app's sentence.
        func missing(_ sentence: String) {
            guard let reason else { return line(sentence, size: 14, color: palette.inkSoft) }
            // The words of this card have a fixed size, 14 points, which is what this style has at this text size.
            let box = TroubleView.box(reason, look: .line(.subheadline, palette.inkSoft), width: inside, category: .medium)
            elements.append(.box(CGPoint(x: inset, y: y), box))
            y += box.size.height
        }
        func total(_ value: String, trailing: String, percent: String? = nil) {
            let main = ChatSideText(text: value, font: PaperText.font(30, weight: .semibold, design: .rounded))
            let hint = ChatSideText(text: trailing, font: PaperText.font(15, weight: .medium, design: .rounded), color: palette.inkSoft)
            let fraction = percent.map { ChatSideText(text: $0, font: DiagnosticsRowStyle.meta, color: palette.inkSoft) }
            let mainSize = measureText(main, inside)
            let fractionSize = fraction.map { measureText($0, inside) }
            let hintWidth = max(1, inside - mainSize.width - 6 - (fractionSize.map { $0.width + 12 } ?? 0))
            let hintOffset = main.font.ascender - hint.font.ascender
            let hintSize = measureText(hint, hintWidth)
            elements.append(.text(main, mainSize, x: inset, y: y, width: inside, alignment: .left))
            elements.append(.text(hint, hintSize, x: inset + mainSize.width + 6, y: y + hintOffset, width: hintWidth, alignment: .left))
            if let fraction, let fractionSize {
                elements.append(.text(fraction, fractionSize, x: inset, y: y + main.font.ascender - fraction.font.ascender,
                                      width: inside, alignment: .right))
            }
            y += max(mainSize.height, hintOffset + hintSize.height)
        }
        func legend(_ color: UIColor, _ name: String, _ value: String?, faint: Bool, trailingGap: Bool) {
            let title = ChatSideText(text: name, font: .systemFont(ofSize: 14), color: faint ? palette.inkFaint : palette.ink)
            let count = ChatSideText(text: value ?? String(localized: .SessionDiagnostics.contextNotCounted), font: DiagnosticsRowStyle.meta, color: value == nil ? palette.inkFaint : palette.inkSoft)
            let countSize = measureText(count, inside)
            let nameWidth = max(1, inside - 38 - countSize.width)
            let titleSize = measureText(title, nameWidth)
            let height = max(titleSize.height, countSize.height)
            elements.append(.dot(CGRect(x: inset, y: y + (height - 8) / 2, width: 8, height: 8), color))
            elements.append(.text(title, titleSize, x: inset + 18, y: y + (height - titleSize.height) / 2, width: nameWidth, alignment: .left))
            elements.append(.text(count, countSize, x: inset, y: y + (height - countSize.height) / 2, width: inside, alignment: .right))
            y += height + (trailingGap ? 9 : 0)
        }
        switch breakdown {
        case .loading:
            let text = ChatSideText(text: ContextHeaderSummary.loadingLine, font: .systemFont(ofSize: 14), color: palette.inkSoft)
            let frame = CGRect(x: inset, y: 0, width: inside, height: inset + DiagnosticsRowStyle.spinnerHeight)
            elements.append(.loading(frame, y: y, text, measureText(text, inside - 30)))
            y += DiagnosticsRowStyle.spinnerHeight
        case .unavailable: missing(ContextHeaderSummary.unavailableLine)
        case .waitsForNextMessage: missing(ContextHeaderSummary.waitsForNextMessageLine)
        case .failed: missing(ContextHeaderSummary.failedLine)
        case .unmanaged:
            if let providerTotal {
                total(SessionDiagnosticsPresentation.tokens(providerTotal, estimate: providerTotalIsEstimate),
                      trailing: String(localized: .SessionDiagnostics.contextInPrompt))
                y += 14
            }
            line(providerTotal == nil ? ContextHeaderSummary.unmanagedLine
                 : String(localized: .SessionDiagnostics.contextProviderAlone), size: 14, color: palette.inkSoft)
        case let .managed(row):
            let summary = ContextHeaderSummary(row)
            total(summary.total, trailing: summary.trailing, percent: summary.percent)
            y += 14
            if summary.pastWindow {
                line(ContextHeaderSummary.pastWindowWarning, size: 12, color: palette.inkFaint)
                y += 14
            }
            if !summary.notes.isEmpty {
                line(summary.notes, size: 12, color: palette.inkFaint)
                y += 14
            }
            elements.append(.track(CGRect(x: inset, y: y, width: inside, height: 12), summary.segments))
            y += 26
            let unattributed = (row.unattributed ?? 0) > 0 ? row.unattributed : nil
            for (index, part) in row.parts.enumerated() {
                legend(color(for: part.part), name(part), part.tokens.map { SessionDiagnosticsPresentation.tokens($0, estimate: part.estimate) },
                       faint: part.tokens == nil, trailingGap: index < row.parts.count - 1 || unattributed != nil)
            }
            if let unattributed {
                legend(unattributedColor, String(localized: .SessionDiagnostics.contextUnattributed), SessionDiagnosticsPresentation.tokens(unattributed,
                    estimate: SessionDiagnosticsPresentation.totalIsEstimate(row)), faint: true, trailingGap: false)
            }
        }
        if let summarizer {
            let layout = SummarizerProgressView.Layout(summarizer, style: .details, width: inside)
            y += 16
            elements.append(.summarizer(CGPoint(x: inset, y: y), layout))
            y += layout.height
        }
        return Measurement(width: width, height: y + inset, elements: elements)
    }
}

final class SessionCacheSummary: UIView {
    private let steps: [CacheStepRow]
    private let surface = PaperSurface(style: .warm(radius: 22))
    private var drawnWidth: CGFloat = 0
    private static var valueFont: UIFont { PaperText.font(20, weight: .semibold, design: .rounded, monoDigits: true) }
    static var height: CGFloat { 28 + PaperText.lineHeight(valueFont) + 3 + PaperText.lineHeight(DiagnosticsRowStyle.meta) }

    init(steps: [CacheStepRow]) {
        self.steps = steps
        super.init(frame: .zero)
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        guard bounds.width != drawnWidth, bounds.width > 0 else { return }
        drawnWidth = bounds.width
        let view = surface.content
        view.subviews.forEach { $0.removeFromSuperview() }
        let palette = AgentPagePalette.UIColors.self
        let busts = SessionDiagnosticsPresentation.busts(steps)
        let values = [SessionDiagnosticsPresentation.hitRate(steps).map(SessionDiagnosticsPresentation.percent) ?? "–", "\(busts)", "\(steps.count)"]
        let names = [String(localized: .SessionDiagnostics.contextReadFromCache), String(localized: .SessionDiagnostics.contextBustCount(count: busts)), String(localized: .SessionDiagnostics.contextStepCount(count: steps.count))]
        let width = bounds.width / 3
        for (index, value) in values.enumerated() {
            let text = ChatSideText(text: value, font: Self.valueFont, color: index == 1 && busts > 0 ? palette.brick : palette.ink)
            text.add(to: view, x: CGFloat(index) * width, y: 14, width: width, alignment: .center)
        }
        for (index, name) in names.enumerated() {
            let text = ChatSideText(text: name, font: DiagnosticsRowStyle.meta, color: palette.inkFaint)
            text.add(to: view, x: CGFloat(index) * width, y: 17 + PaperText.lineHeight(Self.valueFont), width: width, alignment: .center)
        }
        for index in 1...2 {
            let divider = UIView(frame: CGRect(x: CGFloat(index) * width, y: (bounds.height - 36) / 2, width: DiagnosticsRowStyle.hairline, height: 36))
            divider.backgroundColor = palette.hairline
            view.addSubview(divider)
        }
    }
}

final class SessionStepRow: UIView {
    struct Layout: Sendable {
        let verdict: SessionDiagnosticsPresentation.Verdict
        let time: String
        let retention: String?
        let lines: [ChatSideText]
        let accessibilityLabel: String

        init(step: CacheStepRow, reason: CacheWhyDecision?, now: Date) {
            let palette = AgentPagePalette.UIColors.self
            verdict = .init(step.verdict)
            time = SessionDiagnosticsPresentation.time(ms: step.occurredAtMs, now: now)
            retention = step.retention.map(SessionDiagnosticsPresentation.percent)
            var lines: [ChatSideText] = []
            let figures = SessionDiagnosticsPresentation.figures(step)
            if !figures.isEmpty {
                lines.append(.init(text: figures, font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: palette.inkSoft))
            }
            for note in SessionDiagnosticsPresentation.estimateNotes(step) {
                lines.append(.init(text: note, font: .systemFont(ofSize: 12), color: palette.inkFaint))
            }
            if step.promptDropped {
                lines.append(.init(text: String(localized: .SessionDiagnostics.contextSmaller), font: .systemFont(ofSize: 13, weight: .medium), color: palette.amber))
            }
            if let cause = SessionDiagnosticsPresentation.cacheCause(step) {
                lines.append(.init(text: cause, font: .systemFont(ofSize: 13), color: palette.inkSoft))
            }
            if verdict.isRewritten, step.cause == "view_changed", let reason, reason.viewVersion == step.viewVersion {
                lines.append(.init(text: SessionDiagnosticsPresentation.reason(reason), font: .systemFont(ofSize: 13), color: palette.brick))
            }
            self.lines = lines
            var spokenLines = lines.map(\.text)
            if !figures.isEmpty {
                spokenLines[0] = SessionDiagnosticsPresentation.figures(step, spoken: true)
            }
            accessibilityLabel = ([verdict.label, time] + (retention.map { [$0] } ?? []) + spokenLines).joined(separator: ", ")
        }

        var title: ChatSideText {
            .init(text: verdict.label, font: PaperText.font(14, weight: .semibold, design: .rounded),
                  color: verdict.isBust ? AgentPagePalette.UIColors.brick : AgentPagePalette.UIColors.ink)
        }

        @MainActor func height(width: CGFloat) -> CGFloat { height(width: width, scale: ChatSideText.displayScale) }

        func height(width: CGFloat, scale: CGFloat) -> CGFloat {
            let inside = max(1, width - 32)
            return lines.reduce(22 + title.size(inside, scale: scale).height) { $0 + 5 + $1.size(inside, scale: scale).height }
        }
    }

    private let drawing: Layout
    private var drawnWidth: CGFloat = 0

    init(layout: Layout) {
        drawing = layout
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = layout.accessibilityLabel
    }

    convenience init(step: CacheStepRow, reason: CacheWhyDecision? = nil) {
        self.init(layout: Layout(step: step, reason: reason, now: .now))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: 16, dy: 11), in: self) }
        set { super.accessibilityFrame = newValue }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: drawing.height(width: size.width)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != drawnWidth, bounds.width > 0 else { return }
        drawnWidth = bounds.width
        subviews.forEach { $0.removeFromSuperview() }
        let palette = AgentPagePalette.UIColors.self
        let inner = max(1, bounds.width - 32)
        let title = drawing.title
        let titleSize = title.size(inner)
        let dot = UIView(frame: CGRect(x: 16, y: 11 + (titleSize.height - 7) / 2, width: 7, height: 7))
        dot.backgroundColor = Self.color(drawing.verdict.tone)
        dot.layer.cornerRadius = 3.5
        addSubview(dot)
        let time = ChatSideText(text: drawing.time, font: DiagnosticsRowStyle.meta, color: palette.inkFaint)
        let retention = drawing.retention.map {
            ChatSideText(text: $0, font: DiagnosticsRowStyle.meta, color: drawing.verdict.isBust ? palette.brick : palette.inkSoft)
        }
        let retainedWidth = retention?.size(inner).width ?? 0
        title.add(to: self, x: 29, y: 11, width: inner - 13)
        time.add(to: self, x: 37 + titleSize.width, y: 11 + title.font.ascender - time.font.ascender,
                 width: max(1, inner - titleSize.width - 21 - retainedWidth))
        retention?.add(to: self, x: 16, y: 11 + title.font.ascender - time.font.ascender, width: inner, alignment: .right)
        var y = 11 + titleSize.height
        for line in drawing.lines {
            y += 5
            y = line.add(to: self, x: 16, y: y, width: inner).maxY
        }
    }

    static func color(_ tone: SessionDiagnosticsPresentation.Tone) -> UIColor {
        switch tone {
        case .good: AgentPagePalette.UIColors.moss
        case .caution: AgentPagePalette.UIColors.amber
        case .bad: AgentPagePalette.UIColors.brick
        case .neutral: AgentPagePalette.UIColors.inkSoft
        case .faint: AgentPagePalette.UIColors.inkFaint
        }
    }
}

final class SessionStepsCard: UIView {
    private let layouts: [SessionStepRow.Layout]
    private var drawnWidth: CGFloat = 0

    init(steps: [CacheStepRow], reasons: [UInt64: CacheWhyDecision]) {
        layouts = Self.layouts(steps: steps, reasons: reasons, now: .now)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func layouts(steps: [CacheStepRow], reasons: [UInt64: CacheWhyDecision], now: Date) -> [SessionStepRow.Layout] {
        SessionDiagnosticsPresentation.newestFirst(steps).map { step in
            .init(step: step, reason: step.viewVersion.flatMap { reasons[$0] }, now: now)
        }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let height = layouts.reduce(CGFloat.zero) { $0 + $1.height(width: size.width) }
        return CGSize(width: size.width, height: height + CGFloat(max(0, layouts.count - 1)) * DiagnosticsRowStyle.hairline)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != drawnWidth, bounds.width > 0 else { return }
        drawnWidth = bounds.width
        subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        for (index, layout) in layouts.enumerated() {
            let height = layout.height(width: bounds.width) + (index == 0 ? 0 : DiagnosticsRowStyle.hairline)
            let row = Self.row(layout, first: index == 0, last: index == layouts.count - 1)
            row.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            addSubview(row)
            y += height
        }
    }

    static func row(_ layout: SessionStepRow.Layout, first: Bool, last: Bool) -> UIView {
        StepSurface(content: SessionStepRow(layout: layout), first: first, last: last)
    }
}

private final class StepSurface: UIView {
    let content: UIView
    let first: Bool
    let last: Bool
    private let outline = CAShapeLayer()
    private let divider = CALayer()

    init(content: UIView, first: Bool, last: Bool) {
        self.content = content
        self.first = first
        self.last = last
        super.init(frame: .zero)
        layer.addSublayer(outline)
        layer.addSublayer(divider)
        addSubview(content)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let y = first ? 0 : DiagnosticsRowStyle.hairline
        content.frame = bounds.inset(by: .init(top: y, left: 0, bottom: 0, right: 0))
        var corners: UIRectCorner = []
        if first { corners.formUnion([.topLeft, .topRight]) }
        if last { corners.formUnion([.bottomLeft, .bottomRight]) }
        // Extend straight edges beyond the slice so the border never crosses
        // the join between two step rows.
        let pathBounds = bounds.inset(by: UIEdgeInsets(top: first ? 0.375 : -2, left: 0.375,
                                                      bottom: last ? 0.375 : -2, right: 0.375))
        let path = UIBezierPath(roundedRect: pathBounds, byRoundingCorners: corners, cornerRadii: CGSize(width: 22, height: 22))
        outline.frame = bounds
        outline.masksToBounds = true
        outline.fillColor = AgentPagePalette.UIColors.card.resolvedColor(with: traitCollection).cgColor
        outline.path = path.cgPath
        outline.strokeColor = PaperBorder.hairline.color.resolvedColor(with: traitCollection).cgColor
        outline.lineWidth = PaperBorder.hairline.width
        if !first {
            divider.frame = CGRect(x: 16, y: 0, width: max(0, bounds.width - 16), height: y)
            divider.backgroundColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
        }
    }
}
