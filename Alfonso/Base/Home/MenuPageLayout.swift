import CryptoKit
import Observation
import UIKit

/// A measured fragment of a menu page. View creation is deferred until the
/// scroll surface mounts the row, so measuring does not start reads or draw.
@MainActor
public struct MenuBox {
    package nonisolated let size: CGSize
    package let make: () -> UIView
    package private(set) var group: Group?
    package private(set) var viewIdentity: AnyHashable?
    #if DEBUG
    package static var didMeasureText: (() -> Void)?
    #endif

    package struct Group {
        package let rows: [MenuBox]
        package let style: PaperSurface.Style
        package let top: CGFloat

        package init(rows: [MenuBox], style: PaperSurface.Style, top: CGFloat) {
            self.rows = rows
            self.style = style
            self.top = top
        }
    }

    package func retainingView(for identity: some Hashable) -> Self {
        var box = self
        box.viewIdentity = AnyHashable(identity)
        return box
    }

    package init(size: CGSize, make: @escaping () -> UIView) {
        self.size = size
        self.make = make
    }

    /// The card edge remains whole while its measured rows mount as they scroll into view.
    package static func scrollGroup(_ rows: [Self], width: CGFloat, top: CGFloat, style: PaperSurface.Style) -> Self {
        var box = column(rows, gap: 0, width: width).card(style).inset(top: top)
        box.group = Group(rows: rows, style: style, top: top)
        return box
    }

    package static func empty(_ height: CGFloat) -> Self {
        Self(size: CGSize(width: 0, height: height), make: UIView.init)
    }

    package static func text(_ text: String, _ font: UIFont, _ color: UIColor, width: CGFloat,
                     lines: Int = 0, tracking: CGFloat = 0, header: Bool = false,
                     alignment: NSTextAlignment = .natural, middle: Bool = false, selectable: Bool = false,
                     bodyLeading: Bool = false) -> Self {
        let limit = max(1, width)
        let natural = MenuTextSizeCache.size(text, font: font, width: limit, tracking: tracking, wraps: lines != 1)
        let scale = max(1, UITraitCollection.current.displayScale)
        let firstLine = (font.lineHeight * scale).rounded(.up) / scale
        let count = max(1, (natural.height / font.lineHeight).rounded())
        let drawnCount = lines == 0 ? count : min(count, CGFloat(lines))
        let pitch: CGFloat = switch font.pointSize {
        case 12 where bodyLeading: 16
        case 13 where bodyLeading: 18
        case 24...: ceil(font.lineHeight)
        default: firstLine
        }
        let height = firstLine + (drawnCount - 1) * pitch
        let drawnWidth = min(limit, PaperText.drawingWidth(natural.width))
        let size = CGSize(width: drawnWidth, height: height)
        return Self(size: size) {
            if selectable {
                let view = MenuSelectableText()
                view.backgroundColor = .clear
                view.textContainerInset = .zero
                view.textContainer.lineFragmentPadding = 0
                view.textContainer.maximumNumberOfLines = lines
                view.textContainer.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
                view.isScrollEnabled = false
                view.isEditable = false
                view.attributedText = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
                view.accessibilityLabel = text
                view.accessibilityTraits = .staticText
                return view
            }
            let label = PaperText.label(text, color: color, header: header)
            label.font = font
            if tracking != 0 || drawnCount > 1 {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = max(0, pitch - font.lineHeight)
                paragraph.lineBreakStrategy = .standard
                paragraph.alignment = alignment
                var attributes = PaperText.attributes(font: font, tracking: tracking)
                attributes[.paragraphStyle] = paragraph
                label.attributedText = NSAttributedString(string: text, attributes: attributes)
            }
            label.numberOfLines = lines
            label.lineBreakMode = middle ? .byTruncatingMiddle : lines == 0 ? .byWordWrapping : .byTruncatingTail
            label.lineBreakStrategy = .standard
            label.textAlignment = alignment
            return label
        }
    }

    package static func section(_ title: String, width: CGFloat, category: UIContentSizeCategory = .large,
                        scales: Bool = false, header: Bool = false) -> Self {
        let size = PaperSectionHeader.size(for: title, width: width, category: category, scales: scales)
        return Self(size: CGSize(width: PaperText.drawingWidth(size.width), height: size.height)) {
            let label = PaperSectionHeader(title, scales: scales)
            if header { label.accessibilityTraits.insert(.header) }
            return label
        }
    }

    package static func icon(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular,
                     color: UIColor = PaperPalette.inkFaint) -> Self {
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
        return Self(size: image?.size ?? .zero) {
            let view = UIImageView(image: image)
            view.tintColor = color
            view.accessibilityElementsHidden = true
            return view
        }
    }

    /// A picture from the asset catalog in its own size, with its own colors.
    package static func picture(_ name: String) -> Self {
        let image = UIImage(named: name)
        return Self(size: image?.size ?? .zero) {
            let view = UIImageView(image: image)
            view.accessibilityElementsHidden = true
            return view
        }
    }

    package static func workflowIcon() -> Self {
        let image = UIImage(systemName: "flowchart", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .light))
        return Self(size: image?.size ?? .zero) {
            let view = MenuWorkflowSymbol(image: image)
            view.tintColor = PaperPalette.inkFaint
            view.accessibilityLabel = String(localized: .Shared.flowsEmptySign)
            view.accessibilityTraits = .image
            view.isAccessibilityElement = true
            return view
        }
    }

    package static func dot(_ size: CGFloat, color: UIColor, ring: CGFloat = 0) -> Self {
        Self(size: CGSize(width: size, height: size)) {
            let dot = MenuDot(color: color, ring: ring)
            dot.layer.cornerRadius = size / 2
            return dot
        }
    }

    package static func spinner(_ color: UIColor = PaperPalette.inkSoft, category: UIContentSizeCategory = .large) -> Self {
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let side = max(20, UIFontMetrics(forTextStyle: .body).scaledValue(for: 20, compatibleWith: traits))
        return Self(size: CGSize(width: side, height: side)) {
            let view = MenuSpinner(style: side > 25 ? .large : .medium)
            view.color = color
            view.isAccessibilityElement = true
            view.accessibilityValue = "1"
            view.accessibilityTraits = .updatesFrequently
            view.startAnimating()
            return view
        }
    }

    package static func column(_ boxes: [Self], gap: CGFloat, centered: Bool = false, width: CGFloat? = nil) -> Self {
        let width = width ?? boxes.map(\.size.width).max() ?? 0
        var y: CGFloat = 0
        let pieces = boxes.enumerated().map { index, box in
            if index > 0 { y += gap }
            defer { y += box.size.height }
            return (box, CGPoint(x: centered ? (width - box.size.width) / 2 : 0, y: y))
        }
        return positioned(pieces, width: width, height: y)
    }

    package static func line(_ boxes: [Self], gap: CGFloat, centered: Bool = true) -> Self {
        var x: CGFloat = 0
        let height = boxes.map(\.size.height).max() ?? 0
        let pieces = boxes.enumerated().map { index, box in
            if index > 0 { x += gap }
            defer { x += box.size.width }
            return (box, CGPoint(x: x, y: centered ? (height - box.size.height) / 2 : 0))
        }
        return positioned(pieces, width: x, height: height)
    }

    package static func positioned(_ pieces: [(Self, CGPoint)], width: CGFloat, height: CGFloat) -> Self {
        Self(size: CGSize(width: width, height: height)) {
            let container = UIView()
            for (box, origin) in pieces {
                let view = box.make()
                view.frame = CGRect(origin: origin, size: box.size)
                container.addSubview(view)
            }
            container.accessibilityElements = container.subviews
            return container
        }
    }

    package func inset(x: CGFloat = 0, top: CGFloat = 0, bottom: CGFloat = 0, width: CGFloat? = nil, centered: Bool = false) -> Self {
        let width = width ?? (size.width + 2 * x)
        return Self.positioned([(self, CGPoint(x: centered ? (width - size.width) / 2 : x, y: top))],
                               width: width, height: top + size.height + bottom)
    }

    package func card(_ style: PaperSurface.Style) -> Self {
        Self(size: size) { PaperSurface(style: style, content: make()) }
    }

    package func combined(_ label: String, traits: UIAccessibilityTraits = .staticText) -> Self {
        Self(size: size) {
            let view = make()
            view.accessibilityElementsHidden = false
            view.isAccessibilityElement = true
            view.accessibilityLabel = label
            view.accessibilityTraits = traits
            return view
        }
    }

    package func action(_ label: String, value: String? = nil, enabled: Bool = true, selected: Bool = false,
                menu: UIMenu? = nil, perform: @escaping () -> Void = {}) -> Self {
        Self(size: size) {
            let iconAndText = make()
            iconAndText.frame = CGRect(origin: .zero, size: size)
            iconAndText.isUserInteractionEnabled = false
            let button = UIButton(type: .custom)
            button.addSubview(iconAndText)
            button.accessibilityLabel = label
            button.accessibilityValue = value
            button.isEnabled = enabled
            if selected { button.accessibilityTraits.insert(.selected) }
            button.alpha = enabled ? 1 : 0.35
            button.addAction(UIAction { _ in perform() }, for: .touchUpInside)
            if let menu {
                button.menu = menu
                button.showsMenuAsPrimaryAction = true
            }
            return button
        }
    }

    package static func capsule(_ title: String, font: UIFont, width: CGFloat, compact: Bool = false,
                        destructive: Bool = false, fullWidth: Bool = false, enabled: Bool = true,
                        perform: @escaping () -> Void) -> Self {
        let horizontal: CGFloat = compact ? 12 : 18
        let vertical: CGFloat = compact ? 6 : 12
        let ink = destructive ? PaperPalette.brick : PaperPalette.ink
        let text = Self.text(title, font, ink, width: width - 2 * horizontal, alignment: .center)
        let content = text.inset(x: horizontal, top: vertical, bottom: vertical,
                                 width: fullWidth ? width : nil, centered: true)
        return content.card(.init(radius: content.size.height / 2, fill: PaperPalette.card,
            border: .init(width: 1, color: destructive ? PaperPalette.brick.withAlphaComponent(0.45) : PaperPalette.inkFaint.withAlphaComponent(0.6)), shadow: nil))
            .action(title, enabled: enabled, perform: perform)
    }
}

/// Keeps the uncapped text metrics, not views, text strings, or final row frames. Each
/// box still applies its own line cap, leading and display-scale rounding.
@MainActor
private final class MenuTextSizeCache: NSObject {
    private struct Key: Hashable {
        let textDigest: SHA256Digest
        let font: UIFont
        let width: CGFloat
        let tracking: CGFloat
        let wraps: Bool
    }

    private final class Entry {
        let key: Key
        let size: CGSize
        weak var older: Entry?
        var newer: Entry?

        init(key: Key, size: CGSize) {
            self.key = key
            self.size = size
        }
    }

    private static let shared = MenuTextSizeCache()
    private static var reuseInCurrentRender = false
    /// The Catalog can list 2,000 entries with four texts each. A list that is longer than this would be measured
    /// whole at every drawing, because each entry pushes out the one that is needed next.
    private static let capacity = 8_192
    private var entries: [Key: Entry] = [:]
    private var oldest: Entry?
    private var newest: Entry?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(clear),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    static func duringRender<T>(reuse: Bool, _ render: () -> T) -> T {
        let previous = reuseInCurrentRender
        reuseInCurrentRender = reuse
        defer { reuseInCurrentRender = previous }
        return render()
    }

    static func size(_ text: String, font: UIFont, width: CGFloat, tracking: CGFloat, wraps: Bool) -> CGSize {
        func measure() -> CGSize {
            #if DEBUG
            MenuBox.didMeasureText?()
            #endif
            return PaperText.size(text, font: font, width: width, tracking: tracking, wraps: wraps)
        }
        guard reuseInCurrentRender else { return measure() }
        let key = Key(textDigest: SHA256.hash(data: Data(text.utf8)), font: font, width: width,
                      tracking: tracking, wraps: wraps)
        return shared.size(for: key, measure: measure)
    }

    private func size(for key: Key, measure: () -> CGSize) -> CGSize {
        if let entry = entries[key] {
            if entry !== newest {
                unlink(entry)
                append(entry)
            }
            return entry.size
        }
        let entry = Entry(key: key, size: measure())
        if entries.count >= Self.capacity, let oldest {
            unlink(oldest)
            entries.removeValue(forKey: oldest.key)
        }
        entries[key] = entry
        append(entry)
        return entry.size
    }

    private func unlink(_ entry: Entry) {
        if let older = entry.older { older.newer = entry.newer } else { oldest = entry.newer }
        if let newer = entry.newer { newer.older = entry.older } else { newest = entry.older }
    }

    private func append(_ entry: Entry) {
        entry.older = newest
        entry.newer = nil
        newest?.newer = entry
        newest = entry
        if oldest == nil { oldest = entry }
    }

    @objc private func clear() {
        entries.removeAll()
        oldest = nil
        newest = nil
    }
}

/// Labels carry the text once, even when UIKit also exposes an editable value by default.
private final class MenuSelectableText: UITextView {
    override var accessibilityValue: String? {
        get { nil }
        set { }
    }
}

private final class MenuSpinner: UIActivityIndicatorView {
    override var accessibilityLabel: String? {
        get { nil }
        set { }
    }
}

/// The symbol image includes transparent padding; the accessibility box encloses the painted glyph.
private final class MenuWorkflowSymbol: UIImageView {
    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: 3.67, dy: 2.67), in: self) }
        set { }
    }

    override var accessibilityIdentifier: String? {
        get { nil }
        set { }
    }
}

private final class MenuDot: UIView {
    init(color: UIColor, ring: CGFloat) {
        super.init(frame: .zero)
        isAccessibilityElement = false
        if ring > 0 {
            let border = PaperBorder(width: ring, color: color)
            border.apply(to: layer, traits: traitCollection)
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in
                border.apply(to: view.layer, traits: view.traitCollection)
            }
        } else {
            backgroundColor = color
        }
    }
    required init?(coder: NSCoder) { nil }
}

@MainActor
package struct MenuPageClock {
    package var now: () -> Date = Date.init
    package var sleep: (Date) async throws -> Void = { deadline in
        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
    }

    package enum Cadence {
        case minuteBoundary
        case periodic(TimeInterval)

        package func next(after date: Date, opened: Date) -> Date {
            switch self {
            case .minuteBoundary:
                Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / 60) + 1) * 60)
            case .periodic(let seconds):
                opened.addingTimeInterval((floor(max(0, date.timeIntervalSince(opened)) / seconds) + 1) * seconds)
            }
        }
    }

    package init(now: @escaping () -> Date = Date.init, sleep: @escaping (Date) async throws -> Void = { deadline in
        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
    }) {
        self.now = now
        self.sleep = sleep
    }
}

@MainActor
public struct MenuRenderToken: Equatable {
    private let value: Any
    private let matches: (Any) -> Bool

    package init<T: Equatable>(_ value: T) {
        self.value = value
        matches = { ($0 as? T) == value }
    }

    public nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated { lhs.matches(rhs.value) }
    }
}

@MainActor
open class MenuScrollPage: UIViewController, Sendable {
    package static let confirmationForm = PaperConfirmationController.RegularForm(width: 580, bottomBelowWindowCenter: 320)
    package let scroll = MenuRowScrollView()
    package let clock: MenuPageClock
    package let cadence: MenuPageClock.Cadence?
    package private(set) var now: Date
    package private(set) var clockRedraws = 0
    private var clockTask: Task<Void, Never>?
    private var bar: PaperPageTopBar?
    private var barTitle: String?
    private weak var barImage: UIImage?
    /// Counts the drawings, so that only the observer of the newest one draws again.
    private var drawing = 0
    private var width: CGFloat = 0
    private var category: UIContentSizeCategory = .unspecified
    private var previousRender: MenuRenderToken?
    /// Set as the page starts to go away, and cleared when it comes back.
    private var isGoing = false
    /// The page is off the screen, whether it left or lies under another one.
    private var isHidden = true
    /// Something changed while the page was leaving, and wasn't drawn.
    private var missedRefresh = false
    package var snapshotsApplied: Int { scroll.snapshotsApplied }
    package var viewsConfigured: Int { scroll.viewsConfigured }
    open var topPadding: CGFloat { 0 }
    open var bottomPadding: CGFloat { 0 }
    open var sides: CGFloat { 0 }
    open var scrollsUnderBottomSafeArea: Bool { true }
    package var close: (() -> Void)?

    package init(clock: MenuPageClock = MenuPageClock(), cadence: MenuPageClock.Cadence? = nil) {
        self.clock = clock
        self.cadence = cadence
        now = clock.now()
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) { nil }

    open override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.addSubview(scroll)
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .never
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
    }

    open override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let barHeight = bar == nil ? 0 : PaperPageTopBar.height(category: traitCollection.preferredContentSizeCategory)
        if let bar {
            bar.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: barHeight)
            bar.paperExtensionAbove = safe.minY
        }
        let top = safe.minY + barHeight
        let bottom = scrollsUnderBottomSafeArea ? view.bounds.maxY : safe.maxY
        scroll.setFrameKeepingBounce(scrollFrame(in: CGRect(x: safe.minX, y: top, width: safe.width, height: max(0, bottom - top))))
        if scrollsUnderBottomSafeArea {
            // Let rows draw behind the home indicator without obscuring the last row at rest.
            let inset = view.safeAreaInsets.bottom
            if scroll.contentInset.bottom != inset { scroll.contentInset.bottom = inset }
        }
        let newCategory = traitCollection.preferredContentSizeCategory
        if width != scroll.frame.width || category != newCategory {
            width = scroll.frame.width
            category = newCategory
            previousRender = nil
            refresh()
        }
    }

    open func scrollFrame(in content: CGRect) -> CGRect { content }

    open override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isGoing = false
        isHidden = false
        now = clock.now()
        if width > 0 { refresh() }
    }

    open override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // A page under another one, or under a sheet, stays and may be drawn.
        var page: UIViewController? = self
        while let current = page, !isGoing {
            isGoing = current.isLeavingParent || current.isBeingDismissed
            page = current.parent
        }
    }

    open override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if missedRefresh { refresh() }
        startClock()
    }

    open override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clockTask?.cancel()
        clockTask = nil
        isHidden = true
        // What the page gave up on its way out must not stay in its views.
        if missedRefresh { refresh() }
    }

    /// The button at the right end of the bar, for a page that has one only at times.
    package var trailingIsHidden: Bool {
        get { bar?.trailingIsHidden ?? true }
        set { bar?.trailingIsHidden = newValue }
    }

    package func setBar(_ title: String, image: UIImage? = nil, trailing: PaperPageTopBar.Action? = nil) {
        guard barTitle != title || barImage !== image else { return }
        barTitle = title
        barImage = image
        bar?.removeFromSuperview()
        let topBar = PaperPageTopBar(title: title, titleImage: image, trailing: trailing) { [weak self] in self?.close?() }
        view.addSubview(topBar)
        view.accessibilityElements = [topBar, scroll]
        bar = topBar
        view.setNeedsLayout()
    }

    open func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] { [] }

    open func renderToken() -> MenuRenderToken? { nil }

    /// The render reads the observable fields synchronously. Each drawing is
    /// observed anew: what the person chose on the page can make it read other
    /// fields than the drawing before, and the older observer doesn't know them.
    ///
    /// A page that is leaving keeps its last drawing. Leaving often ends what
    /// the page shows (its reads, its choices), and its rows would vanish or
    /// move while it is still sliding away. A cancelled swipe draws the page
    /// again when it is back.
    open func refresh() {
        guard width > 0 else { return }
        missedRefresh = isLeaving
        if missedRefresh { return }
        drawing += 1
        let number = drawing
        withObservationTracking {
            applyRender()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, drawing == number else { return }
                refresh()
            }
        }
    }

    /// True while the page can still be seen but is on its way out. Back takes
    /// it off its stack first, and only the transition that follows reports it
    /// to the page.
    private var isLeaving: Bool {
        if isHidden { return false }
        if isGoing { return true }
        guard let navigationController else { return false }
        var page: UIViewController = self
        while let parent = page.parent, parent !== navigationController { page = parent }
        return !navigationController.viewControllers.contains(page)
    }

    private func applyRender() {
        let token = renderToken()
        if let token, token == previousRender { return }
        previousRender = token
        let boxes = MenuTextSizeCache.duringRender(reuse: reusesTextMeasurements) {
            render(width: max(1, width - 2 * sides), category: category)
        }
        scroll.apply(boxes, width: width, sides: sides, top: topPadding, bottom: bottomPadding)
    }

    /// Whether this page's measured lines stay for its next presentation. No, unless a page says so: transient
    /// pages also show pairing and verification codes.
    open var reusesTextMeasurements: Bool { false }

    private func startClock() {
        guard let cadence, clockTask == nil else { return }
        let clock = clock
        let opened = now
        clockTask = Task { [weak self] in
            var deadline = cadence.next(after: opened, opened: opened)
            while !Task.isCancelled {
                do { try await clock.sleep(deadline) } catch { break }
                guard !Task.isCancelled, let self else { break }
                let date = clock.now()
                guard date >= deadline else { continue }
                clockRedraws += 1
                now = date
                refresh()
                deadline = cadence.next(after: date, opened: opened)
            }
        }
    }
}

/// Only a long list needs to mount rows as it scrolls. Short pages retain
/// their views, including controls that currently sit below the viewport.
package final class MenuRowScrollView: UIScrollView {
    private struct Row {
        let frame: CGRect
        let make: () -> UIView
        let identity: AnyHashable?
    }

    private var rows: [Row] = []
    private var rendered: [Int: UIView] = [:]
    private var backdrops: [UIView] = []
    private var isMounting = false
    private var needsMount = false
    package private(set) var snapshotsApplied = 0
    package private(set) var viewsConfigured = 0
    package var rowGap: CGFloat = 0

    package func apply(_ boxes: [MenuBox], width: CGFloat, sides: CGFloat, top: CGFloat, bottom: CGFloat) {
        backdrops.forEach { $0.removeFromSuperview() }
        backdrops.removeAll(keepingCapacity: true)
        var y = top
        var next: [Row] = []
        for (index, box) in boxes.enumerated() {
            if index > 0 { y += rowGap }
            defer { y += box.size.height }
            if let group = box.group {
                let backdrop = PaperSurface(style: group.style)
                backdrop.frame = CGRect(x: sides, y: y + group.top, width: box.size.width, height: box.size.height - group.top)
                backdrop.isUserInteractionEnabled = false
                backdrop.accessibilityElementsHidden = true
                backdrops.append(backdrop)
                insertSubview(backdrop, at: 0)
                var groupY = y + group.top
                for row in group.rows {
                    next.append(Row(frame: CGRect(origin: CGPoint(x: sides, y: groupY), size: row.size), make: row.make,
                                    identity: row.viewIdentity))
                    groupY += row.size.height
                }
            } else {
                next.append(Row(frame: CGRect(origin: CGPoint(x: sides, y: y), size: box.size), make: box.make,
                                identity: box.viewIdentity))
            }
        }
        var reusable: [AnyHashable: UIView] = [:]
        for (index, view) in rendered {
            if let identity = rows[index].identity {
                // A duplicate identity must not strand the view it displaces.
                if let displaced = reusable.updateValue(view, forKey: identity), displaced !== view {
                    displaced.removeFromSuperview()
                }
            } else {
                view.removeFromSuperview()
            }
        }
        rendered.removeAll(keepingCapacity: true)
        rows = next
        for (index, row) in rows.enumerated() {
            guard let identity = row.identity, let view = reusable.removeValue(forKey: identity) else { continue }
            view.frame = row.frame
            rendered[index] = view
        }
        reusable.values.forEach { $0.removeFromSuperview() }
        accessibilityElements = nil
        snapshotsApplied += 1
        contentSize = CGSize(width: max(width, sides * 2 + (boxes.map(\.size.width).max() ?? 0)), height: y + bottom)
        setNeedsLayout()
        mountRows()
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        mountRows()
    }

    private func mountRows() {
        // Attaching a row can synchronously request another layout. Let the
        // outer pass own the registry; a nested pass would otherwise overwrite
        // its entries and leave the displaced views attached.
        guard !isMounting else {
            needsMount = true
            return
        }
        isMounting = true
        defer {
            isMounting = false
            if needsMount {
                // Honour bounds or visibility changes requested by an attach.
                needsMount = false
                mountRows()
            }
        }
        let margin = max(bounds.height / 2, 80)
        let near = bounds.insetBy(dx: 0, dy: -margin)
        let wanted = rows.indices.filter { rows.count <= 32 || rows[$0].frame.intersects(near) }
        for index in rendered.keys where !wanted.contains(index) {
            rendered.removeValue(forKey: index)?.removeFromSuperview()
        }
        var changed = false
        for index in wanted where rendered[index] == nil {
            let row = rows[index]
            let view = row.make()
            view.frame = row.frame
            addSubview(view)
            rendered[index] = view
            viewsConfigured += 1
            changed = true
        }
        if changed || wanted.isEmpty || accessibilityElements?.count != wanted.count {
            accessibilityElements = wanted.compactMap { rendered[$0] }
        }
    }
}
