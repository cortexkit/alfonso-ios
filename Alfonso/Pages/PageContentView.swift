import Observation
import SignedKit
import UIKit

/// The reader's switch between an HTML file's page and its source, page first.
final class PageModePickerController: UIViewController {
    let model: PageViewModel
    private let page = UIButton(type: .system)
    private let source = UIButton(type: .system)
    private var selection: PageViewModel.Mode?

    init(model: PageViewModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityLabel = String(localized: .Pages.documentShow)
        view.accessibilityElements = [page, source]
        page.addAction(UIAction { [weak self] _ in self?.model.showPage() }, for: .touchUpInside)
        source.addAction(UIAction { [weak self] _ in self?.model.showSource() }, for: .touchUpInside)
        [page, source].forEach(view.addSubview)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.configure()
            controller.view.setNeedsLayout()
            controller.parent?.view.setNeedsLayout()
        }
        observe()
    }

    private var font: UIFont {
        PaperText.font(.footnote, category: traitCollection.preferredContentSizeCategory, weight: .semibold, design: .rounded)
    }

    private func frames(for width: CGFloat) -> (page: CGRect, source: CGRect) {
        func size(_ title: String) -> CGSize {
            let scale = max(1, traitCollection.displayScale)
            let titleWidth = (title as NSString).size(withAttributes: [.font: font]).width
            return CGSize(width: min(max(1, width - 36), PaperText.drawingWidth(titleWidth, scale: scale) + 28),
                          height: PaperText.lineHeight(font) + 16)
        }
        let pageSize = size(String(localized: .Pages.documentPage)), sourceSize = size(String(localized: .Pages.documentSource))
        let page = CGRect(origin: CGPoint(x: 18, y: 0), size: pageSize)
        let wraps = page.maxX + 8 + sourceSize.width + 18 > width
        let source = CGRect(origin: CGPoint(x: wraps ? 18 : page.maxX + 8, y: wraps ? page.maxY + 8 : 0), size: sourceSize)
        return (page, source)
    }

    func height(for width: CGFloat) -> CGFloat { frames(for: width).source.maxY + 10 }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frames = frames(for: view.bounds.width)
        page.frame = frames.page
        source.frame = frames.source
    }

    private func observe() {
        let mode = withObservationTracking { model.mode } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard selection != mode else { return }
        selection = mode
        configure()
    }

    private func configure() {
        let colors = AgentPagePalette.UIColors.self
        for (button, title, selected) in [
            (page, String(localized: .Pages.documentPage), selection == .page),
            (source, String(localized: .Pages.documentSource), selection == .source),
        ] {
            var config = UIButton.Configuration.plain()
            config.attributedTitle = AttributedString(title, attributes: AttributeContainer.font(font))
            config.baseForegroundColor = selected ? colors.ink : colors.inkSoft
            config.contentInsets = .zero
            config.cornerStyle = .capsule
            config.background.backgroundColor = selected ? colors.ink.withAlphaComponent(0.14) : colors.card
            config.background.strokeColor = selected ? colors.ink.withAlphaComponent(0.4) : colors.hairline
            config.background.strokeWidth = selected ? 1 : 0.75
            button.configuration = config
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }
}

/// An HTML file shown as its page, with what the page is missing under it.
final class PageContentController: UIViewController {
    private struct Input: Equatable {
        let phase: PageViewModel.Phase
        let loader: PageResourceLoader?
        let runsFully: Bool
        let lockdown: PageLockdown.Line?
        let omitted: String?

        static func == (lhs: Input, rhs: Input) -> Bool {
            lhs.phase == rhs.phase && lhs.loader === rhs.loader && lhs.runsFully == rhs.runsFully
                && lhs.lockdown == rhs.lockdown && lhs.omitted == rhs.omitted
        }
    }

    private let model: PageViewModel
    private let openAddress: (URL) -> Void
    private var input: Input?
    private var web: PageWebView?
    private var body: UIView?
    private let lockdown = AskPageUI.text("", AskPageFonts.meta, AgentPagePalette.UIColors.inkSoft)
    private let omitted = AskPageUI.text("", AskPageFonts.meta, AgentPagePalette.UIColors.inkSoft)
    private let runFully = UIButton(type: .system)
    private(set) var surfacesReconfigured = 0

    init(model: PageViewModel, openAddress: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.model = model
        self.openAddress = openAddress
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(String(localized: .Pages.pageRunFully), attributes: AttributeContainer.font(Self.runFont))
        configuration.baseForegroundColor = AgentPagePalette.UIColors.ink
        configuration.contentInsets = .zero
        runFully.configuration = configuration
        runFully.addAction(UIAction { [weak self] _ in self?.askToRunFully() }, for: .touchUpInside)
        [lockdown, omitted, runFully].forEach(view.addSubview)
        refresh()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        // A removal announced in willMove can still be cancelled.
        if parent == nil { web?.stop() }
    }

    private static var runFont: UIFont { .systemFont(ofSize: 15, weight: .semibold) }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard input?.phase == .ready else { body?.frame = view.bounds; return }
        let width = max(1, view.bounds.width - 36)
        var bottom = view.bounds.maxY
        if !omitted.isHidden, let text = omitted.text {
            let size = PaperText.size(text, font: AskPageFonts.meta, width: width)
            omitted.frame = CGRect(x: 18, y: bottom - 10 - size.height, width: size.width, height: size.height)
            bottom = omitted.frame.minY - 10
        }
        if !lockdown.isHidden, let text = lockdown.text {
            let action = runFully.isHidden ? CGSize.zero : PaperText.size(String(localized: .Pages.pageRunFully), font: Self.runFont, width: width)
            let free = max(1, width - (action.width == 0 ? 0 : action.width + 12))
            let size = PaperText.size(text, font: AskPageFonts.meta, width: free)
            // The action and first text line share a baseline.
            let offset = action.width == 0 ? 0 : PaperText.drawingWidth(Self.runFont.ascender - AskPageFonts.meta.ascender, scale: 3)
            let height = max(action.height, size.height + offset)
            let top = bottom - 10 - height
            lockdown.frame = CGRect(x: 18, y: top + offset, width: size.width, height: size.height)
            runFully.frame = CGRect(x: view.bounds.width - 18 - action.width, y: top, width: action.width, height: action.height)
            bottom = top - 10
        }
        body?.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, bottom))
    }

    func refresh() {
        let next = withObservationTracking {
            Input(phase: model.phase, loader: model.loader, runsFully: model.runsFully,
                  lockdown: model.lockdownLine, omitted: model.omittedLine)
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        guard next != input else { return }
        let previous = input
        input = next
        surfacesReconfigured += 1
        lockdown.text = next.lockdown?.text
        lockdown.isHidden = next.lockdown == nil
        runFully.isHidden = next.lockdown != .offer
        omitted.text = next.omitted
        omitted.isHidden = next.omitted == nil || next.phase != .ready
        if next.phase != .ready || web == nil || previous?.loader !== next.loader || previous?.runsFully != next.runsFully {
            web?.stop()
            web = nil
            body?.removeFromSuperview()
            body = makeBody(next)
            if let body { view.insertSubview(body, at: 0) }
        }
        view.accessibilityElements = [body, lockdown, runFully, omitted].compactMap { $0 }.filter { !$0.isHidden }
        view.setNeedsLayout()
    }

    private func makeBody(_ next: Input) -> UIView? {
        switch next.phase {
        case .idle, .preparing:
            return AskAttachmentMessage(loading: String(localized: .Pages.pagePreparing(computer: model.computerName)), scalesSpinner: true)
        case .ready:
            guard let loader = next.loader else { return nil }
            let page = PageWebView(loader: loader, allowsScripts: model.allowsWebAccess && loader.manifest.allowsNetwork, lockdown: !next.runsFully,
                offerAddress: { [weak self] in self?.offerAddress($0) }, stopped: { [weak self] in self?.model.webContentStopped() })
            web = page
            return page.view
        case .refused(let message):
            return AskAttachmentMessage(symbol: "nosign", symbolLabel: String(localized: .Pages.symbolStop),
                                        title: String(localized: .Pages.pageCannotShow), detail: message)
        case .failed(let message):
            return problem(String(localized: .Pages.pageNotPrepared), detail: message)
        case .stopped:
            return problem(String(localized: .Pages.pageStopped), detail: String(localized: .Pages.pageStoppedDo))
        }
    }

    private func problem(_ title: String, detail: String?) -> UIView {
        AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Pages.symbolWarning), title: title, detail: detail,
                             retry: { [weak self] in self?.model.prepare() })
    }

    func offerAddress(_ target: PageAddressTarget) {
        guard model.allowsWebAccess, presentedViewController == nil, view.window != nil else { return }
        PageConfirmationController(.address(target)) { [openAddress] in openAddress(target.url) }.present(from: self)
    }

    private func askToRunFully() {
        guard model.lockdownLine == .offer, presentedViewController == nil, view.window != nil else { return }
        PageConfirmationController(.runFully) { [weak self] in self?.model.runFully() }.present(from: self)
    }
}

/// Opening a link or choosing Run fully requires confirmation. Only the
/// confirmation button invokes the action; dismissal never does.
final class PageConfirmationController: UIViewController {
    enum Prompt {
        case address(PageAddressTarget)
        case runFully
        /// A link whose words name another site than the one it leads to.
        case misled(LinkWords)
    }

    private struct Text {
        let value: String
        let font: UIFont
        let color: UIColor
        let gap: CGFloat
        var selectable = false
    }

    private let prompt: Prompt
    private let onConfirm: () -> Void
    private let scroll = UIScrollView()
    private var pieces: [(Text, UIView)] = []
    private lazy var cancel = PaperButton(String(localized: .Pages.cancel), style: .init(kind: .quiet)) { [weak self] in self?.cancelled() }
    private lazy var confirm = PaperButton(actionTitle, style: .init(kind: stacksActions ? .quiet : .primary)) { [weak self] in self?.confirmed() }
    private var measuredHeight: CGFloat = 280
    private var acted = false
    private var formTransition: PaperConfirmationFormTransition?
    private let regularForm = PaperConfirmationController.RegularForm(width: 580, bottomBelowWindowCenter: 320)
    private static let sideInset: CGFloat = 24
    private var actionTitle: String {
        switch prompt {
        case .runFully: String(localized: .Pages.pageRunFully)
        case .address: String(localized: .Pages.pageOpen)
        case .misled(let link): String(localized: .Pages.pageOpenSite(site: link.leads))
        }
    }
    /// The answer with the site's name needs the whole width, and neither of the two stands out.
    private var stacksActions: Bool { if case .misled = prompt { true } else { false } }

    init(_ prompt: Prompt, onConfirm: @escaping () -> Void) {
        self.prompt = prompt
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
    }

    required init?(coder: NSCoder) { nil }

    func present(from presenter: UIViewController, animated: Bool = true) {
        let windowWidth = presenter.view.window?.bounds.width ?? presenter.view.bounds.width
        let width = min(regularForm.width, windowWidth)
        let traits = presenter.traitCollection
        loadViewIfNeeded()
        measuredHeight = layout(width: width, traits: traits).height
        preferredContentSize = CGSize(width: regularForm.width, height: measuredHeight)
        if windowWidth >= regularForm.width {
            let transition = PaperConfirmationFormTransition(form: regularForm, scroll: scroll,
                showsGrabber: false, cornerRadius: 32)
            formTransition = transition
            modalPresentationStyle = .custom
            transitioningDelegate = transition
        } else {
            sheetPresentationController?.detents = [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 280 }]
        }
        presenter.present(self, animated: animated)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let colors = AgentPagePalette.UIColors.self
        let text: [Text]
        switch prompt {
        case .runFully:
            text = [
                .init(value: String(localized: .Pages.pageRunAsk), font: AskPageFonts.option, color: colors.ink, gap: 0),
                .init(value: String(localized: .Pages.pageRunRisk),
                    font: .systemFont(ofSize: 15), color: colors.ink, gap: 16),
                .init(value: String(localized: .Pages.pageRunRemembered),
                    font: AskPageFonts.meta, color: colors.inkSoft, gap: 16),
            ]
        case .address(let target):
            text = [
                .init(value: String(localized: .Pages.pageAddressAsk), font: AskPageFonts.option, color: colors.ink, gap: 0),
                .init(value: target.displayHost, font: .systemFont(ofSize: 17, weight: .semibold), color: colors.ink, gap: 16),
                .init(value: target.url.absoluteString, font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                    color: colors.inkSoft, gap: 6, selectable: true),
                .init(value: String(localized: .Pages.pageAddressNote),
                    font: AskPageFonts.meta, color: colors.inkSoft, gap: 16),
            ]
        case .misled(let link):
            text = [
                .init(value: String(localized: .Pages.pageLinkAsk), font: AskPageFonts.option, color: colors.ink, gap: 0),
                .init(value: String(localized: .Pages.pageLinkDiffers(says: link.says, leads: link.leads)), font: .systemFont(ofSize: 15),
                    color: colors.ink, gap: 12),
                .init(value: link.address, font: .monospacedSystemFont(ofSize: 13, weight: .regular), color: colors.inkSoft, gap: 10,
                    selectable: true),
            ]
        }
        view.backgroundColor = colors.paper
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        view.accessibilityElements = [scroll]
        pieces = text.map { piece in
            let item: UIView = piece.selectable
                ? AskAttachmentTextView(text: piece.value, font: piece.font, color: piece.color)
                : AskPageUI.text(piece.value, piece.font, piece.color)
            scroll.addSubview(item)
            return (piece, item)
        }
        scroll.addSubview(cancel)
        scroll.addSubview(confirm)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.view.setNeedsLayout() }
    }

    private func layout(width: CGFloat, traits: UITraitCollection)
        -> (text: [CGRect], cancel: CGRect, confirm: CGRect, height: CGFloat) {
        let x = Self.sideInset
        let usable = max(1, width - 2 * x)
        let scale = max(1, traits.displayScale)
        var y = x
        let frames = pieces.map { piece, _ in
            y += piece.gap
            var size = PaperText.size(piece.value, font: piece.font, width: usable)
            size.height = ceil(max(size.height, piece.font.lineHeight) * scale) / scale
            defer { y += size.height }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        let buttonWidth = stacksActions ? usable : max(1, (usable - 12) / 2)
        let category = traits.preferredContentSizeCategory
        // The sheet keeps its original fitted height; only the paint and
        // typography within the two action frames use the app's buttons.
        func buttonHeight(_ title: String) -> CGFloat {
            guard category.isAccessibilityCategory else { return 50.5 }
            let font = PaperText.font(.body, category: category)
            let offer = CGSize(width: max(1, buttonWidth - 64), height: .greatestFiniteMagnitude)
            let label = (title as NSString).boundingRect(with: offer, options: [.usesLineFragmentOrigin],
                attributes: [.font: font], context: nil)
            // The fitted row uses the interior text height, not the extra
            // edge pixel in the enclosing rectangle of a wrapped title.
            let height = label.height <= font.lineHeight ? ceil(font.lineHeight) : (ceil(label.height * scale) - 1) / scale
            return height + 30
        }
        let cancelHeight = buttonHeight(String(localized: .Pages.cancel))
        let confirmHeight = buttonHeight(actionTitle)
        let rowHeight = max(cancelHeight, confirmHeight)
        let rowTop = y + 20
        if stacksActions {
            let open = CGRect(x: x, y: rowTop, width: usable, height: confirmHeight)
            let close = CGRect(x: x, y: open.maxY + 12, width: usable, height: cancelHeight)
            return (frames, close, open, close.maxY + x)
        }
        let first = CGRect(x: x, y: rowTop + (rowHeight - cancelHeight) / 2, width: buttonWidth, height: cancelHeight)
        let second = CGRect(x: first.maxX + 12, y: rowTop + (rowHeight - confirmHeight) / 2,
                            width: buttonWidth, height: confirmHeight)
        return (frames, first, second, rowTop + rowHeight + x)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inForm = formTransition != nil
        let safe = inForm ? view.bounds : view.safeAreaLayoutGuide.layoutFrame
        scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: view.bounds.maxY - safe.minY))
        scroll.contentInset.bottom = max(0, view.bounds.maxY - safe.maxY)
        let width = scroll.bounds.width
        guard width > 0 else { return }
        let frames = layout(width: width, traits: traitCollection)
        for ((_, item), frame) in zip(pieces, frames.text) { item.frame = frame }
        cancel.frame = frames.cancel
        confirm.frame = frames.confirm
        scroll.contentSize = CGSize(width: width, height: frames.height)
        if measuredHeight != frames.height {
            measuredHeight = frames.height
            preferredContentSize.height = frames.height
            sheetPresentationController?.invalidateDetents()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        cancelled()
        return true
    }

    private func cancelled() {
        guard !acted else { return }
        acted = true
        dismiss(animated: true)
    }

    private func confirmed() {
        guard !acted, !isBeingDismissed else { return }
        acted = true
        dismiss(animated: true)
        onConfirm()
    }
}
