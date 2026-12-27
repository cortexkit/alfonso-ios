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
    private var content: UIView?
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
        let content: MenuBox
        let footer: MenuBox

        var heading: CGFloat { title + (subtitle.map { 4 + $0.size.height } ?? 0) }
        var fitted: CGFloat {
            HiringSheet.top + heading + HiringSheet.headingGap + content.size.height
                + HiringSheet.footerGap + footer.size.height + HiringSheet.bottom
        }
    }

    init(title: String, subtitle: String? = nil) {
        titleBar = PaperSheetBarView(title: title)
        self.subtitle = subtitle
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in
            guard let self else { return 0 }
            return self.measure(width: self.measurementWidth).fitted
        }])
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
    }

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
        let boxes = boxes(layout)
        let next = Measurement(width: width, title: height, subtitle: subtitle.map { layout.note($0) },
                               content: boxes.content, footer: boxes.footer)
        measured = next
        dirty = true
        return next
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        guard safe.width > 2 * Self.inset else { return }
        let layout = measure(width: safe.width)
        if dirty {
            content?.removeFromSuperview()
            footer?.removeFromSuperview()
            headingNote?.removeFromSuperview()
            let content = layout.content.make()
            bodyView.insertSubview(content, at: 0)
            self.content = content
            let footer = layout.footer.make()
            footer.accessibilityIdentifier = "Pinned actions"
            view.addSubview(footer)
            self.footer = footer
            headingNote = layout.subtitle?.make()
            if let headingNote { view.addSubview(headingNote) }
            dirty = false
        }

        let top = max(Self.top, safe.minY)
        titleBar.frame = CGRect(x: safe.minX, y: top, width: safe.width, height: layout.title + 14)
        let left = safe.minX + Self.inset
        headingNote?.frame = CGRect(origin: CGPoint(x: left, y: top + layout.title + 4), size: layout.subtitle?.size ?? .zero)
        let origin = top + layout.heading + Self.headingGap
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        let bottom = (keyboard.height >= 150 ? min(keyboard.minY, safe.maxY) : safe.maxY) - Self.bottom
        let footerTop = bottom - layout.footer.size.height
        footer?.frame = CGRect(origin: CGPoint(x: left, y: footerTop), size: layout.footer.size)
        let available = max(0, footerTop - Self.footerGap - origin)
        scroll.frame = CGRect(x: safe.minX, y: origin, width: safe.width, height: available)
        scroll.contentSize = CGSize(width: safe.width, height: layout.content.size.height)
        scroll.isScrollEnabled = layout.content.size.height > available + 0.5
        bodyView.frame = CGRect(x: Self.inset, y: 0, width: safe.width - 2 * Self.inset, height: layout.content.size.height)
        content?.frame = bodyView.bounds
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
