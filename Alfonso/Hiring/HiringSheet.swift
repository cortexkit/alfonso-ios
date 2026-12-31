import UIKit

@MainActor
class HiringSheet: UIViewController {
    private let titleBar: PaperSheetBarView
    private let subtitle: String?
    private let scroll = ScrollView()
    let bodyView = UIView()
    /// The page fades into the paper where it goes under the title and the
    /// pinned buttons, so a line isn't cut off there and more to read shows.
    let topFade = PaperScrollFade(edge: .top, color: PaperPalette.paper)
    let bottomFade = PaperScrollFade(edge: .bottom, color: PaperPalette.paper)
    private let keyboardEdge = UIView()
    private var headingNote: UIView?
    private var pinnedHeader: UIView?
    private var content: UIView?
    private var mountedAlternate = false
    private var footer: UIView?
    private var measured: Measurement?
    private var dirty = true
    private static let inset: CGFloat = 20
    private static let top: CGFloat = 10
    private static let headingGap: CGFloat = 20
    private static let footerGap: CGFloat = 16
    private static let bottom: CGFloat = 10

    /// Its delegate belongs to the sheets that build on this one.
    private final class ScrollView: UIScrollView {
        var didMove: (() -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            didMove?()
        }
    }

    @MainActor private struct Measurement {
        let width: CGFloat
        let title: CGFloat
        let subtitle: MenuBox?
        let header: MenuBox?
        let content: MenuBox
        let alternate: MenuBox?
        let footer: MenuBox

        var heading: CGFloat { title + (subtitle.map { 4 + $0.size.height } ?? 0) }
        var fitted: CGFloat {
            HiringSheet.top + heading + HiringSheet.headingGap + (header.map { $0.size.height + 12 } ?? 0)
                + max(content.size.height, alternate?.size.height ?? 0)
                + HiringSheet.footerGap + footer.size.height + HiringSheet.bottom
        }
    }

    /// `closes` puts a cross beside the title, for a sheet without a button that leaves it.
    init(title: String, subtitle: String? = nil, closes: Bool = false) {
        var leave: () -> Void = {}
        titleBar = PaperSheetBarView(title: title, trailing: closes
            ? .init(title: String(localized: .Hiring.verifyClose), symbol: "xmark", style: .init(compact: true)) { leave() } : nil)
        self.subtitle = subtitle
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in
            guard let self else { return 0 }
            return self.measure(width: self.measurementWidth).fitted
        }])
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
        leave = { [weak self] in self?.closePressed() }
    }

    func closePressed() { dismiss(animated: true) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        titleBar.hairline.isHidden = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(bodyView)
        scroll.didMove = { [weak self] in self?.updateFades() }
        view.addSubview(topFade)
        view.addSubview(bottomFade)
        view.addSubview(titleBar)
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardEdge)
        NSLayoutConstraint.activate([
            keyboardEdge.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 0),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 0),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: HiringSheet, _) in
            sheet.redraw()
        }
    }

    func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        (.empty(0), layout.button(String(localized: .Hiring.verifyClose)) { [weak self] in self?.dismiss(animated: true) })
    }

    struct PinnedParts {
        let header: MenuBox
        let alternate: MenuBox
    }

    func boxesWithPinnedParts(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox, pinned: PinnedParts?) {
        let boxes = boxes(layout)
        return (boxes.content, boxes.footer, nil)
    }

    var showsAlternateContent: Bool { false }

    func positionEditors() {}

    func redraw(heading: String) {
        titleBar.heading = heading
        redraw()
    }

    func redraw() {
        dirty = true
        measured = nil
        view.setNeedsLayout()
        sheetPresentationController?.invalidateDetents()
    }

    private var measurementWidth: CGFloat {
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        if width > 2 * Self.inset, view.window != nil { return width }
        let viewport = presentingViewController?.view.bounds.width ?? view.bounds.width
        return min(max(320, viewport), traitCollection.userInterfaceIdiom == .pad ? 540 : .greatestFiniteMagnitude)
    }

    private func measure(width: CGFloat) -> Measurement {
        if let measured, abs(measured.width - width) < 0.5 { return measured }
        let category = traitCollection.preferredContentSizeCategory
        let layout = HiringLayout(width: width - 2 * Self.inset, category: category,
                                  scale: max(1, traitCollection.displayScale))
        titleBar.traitOverrides.preferredContentSizeCategory = category
        let height = titleBar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height - 14
        let boxes = boxesWithPinnedParts(layout)
        let next = Measurement(width: width, title: height, subtitle: subtitle.map { layout.note($0) },
                               header: boxes.pinned?.header, content: boxes.content, alternate: boxes.pinned?.alternate,
                               footer: boxes.footer)
        measured = next
        dirty = true
        return next
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        guard safe.width > 2 * Self.inset else { return }
        let layout = measure(width: safe.width)
        let alternate = showsAlternateContent ? layout.alternate : nil
        let shown = alternate ?? layout.content
        if dirty || mountedAlternate != (alternate != nil) {
            content?.removeFromSuperview()
            let content = shown.make()
            bodyView.insertSubview(content, at: 0)
            self.content = content
            mountedAlternate = alternate != nil
        }
        if dirty {
            footer?.removeFromSuperview()
            headingNote?.removeFromSuperview()
            let header = layout.header?.make()
            if pinnedHeader !== header {
                pinnedHeader?.removeFromSuperview()
                pinnedHeader = header
                if let header { view.addSubview(header) }
            }
            let footer = layout.footer.make()
            footer.accessibilityIdentifier = "Pinned actions"
            view.addSubview(footer)
            self.footer = footer
            headingNote = layout.subtitle?.make()
            if let headingNote { view.addSubview(headingNote) }
            dirty = false
        }

        let top = max(Self.top, safe.minY)
        let left = safe.minX + Self.inset
        let headerHeight = layout.header.map { $0.size.height + 12 } ?? 0
        // Leave most of the sheet for review content even when the heading uses several lines.
        let scrollsTitle = layout.header != nil && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            && layout.heading + Self.headingGap + headerHeight > safe.height / 3
        let titleParent: UIView = scrollsTitle ? scroll : view
        if titleBar.superview !== titleParent { titleParent.addSubview(titleBar) }
        let titleY = scrollsTitle ? 0 : top
        titleBar.frame = CGRect(x: scrollsTitle ? 0 : safe.minX, y: titleY, width: safe.width, height: layout.title + 14)
        headingNote?.frame = CGRect(origin: CGPoint(x: left, y: top + layout.title + 4), size: layout.subtitle?.size ?? .zero)
        let headingHeight = layout.heading + Self.headingGap
        let headerTop = top + (scrollsTitle ? 0 : headingHeight)
        pinnedHeader?.frame = CGRect(origin: CGPoint(x: left, y: headerTop), size: layout.header?.size ?? .zero)
        let origin = headerTop + headerHeight
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        let bottom = (keyboard.height >= 150 ? min(keyboard.minY, safe.maxY) : safe.maxY) - Self.bottom
        let footerTop = bottom - layout.footer.size.height
        footer?.frame = CGRect(origin: CGPoint(x: left, y: footerTop), size: layout.footer.size)
        let available = max(0, footerTop - Self.footerGap - origin)
        scroll.frame = CGRect(x: safe.minX, y: origin, width: safe.width, height: available)
        let bodyTop = scrollsTitle ? headingHeight : 0
        scroll.contentSize = CGSize(width: safe.width, height: bodyTop + shown.size.height)
        scroll.isScrollEnabled = scroll.contentSize.height > available + 0.5
        bodyView.frame = CGRect(x: Self.inset, y: bodyTop, width: safe.width - 2 * Self.inset, height: shown.size.height)
        content?.frame = bodyView.bounds
        if let pinnedHeader, let footer {
            view.accessibilityElements = [titleBar, pinnedHeader, bodyView, footer]
        } else if view.accessibilityElements != nil {
            view.accessibilityElements = nil
        }
        let fade = PaperScrollFade.height
        topFade.frame = CGRect(x: safe.minX, y: origin, width: safe.width, height: fade)
        bottomFade.frame = CGRect(x: safe.minX, y: origin + available - fade, width: safe.width, height: fade)
        updateFades()
        positionEditors()
    }

    private func updateFades() {
        topFade.show(hidden: scroll.contentOffset.y)
        bottomFade.show(hidden: scroll.contentSize.height - scroll.bounds.height - scroll.contentOffset.y)
    }

    func scrollToStart() { scroll.setContentOffset(.zero, animated: false) }

    @discardableResult
    func scrollToEnd() -> Bool {
        view.layoutIfNeeded()
        let end = scroll.contentSize.height - scroll.bounds.height
        guard end > 0 else { return false }
        scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        return true
    }

    func reveal(_ editor: UIView) {
        view.layoutIfNeeded()
        scroll.scrollRectToVisible(editor.convert(editor.bounds, to: scroll).insetBy(dx: 0, dy: -12), animated: true)
    }
}
