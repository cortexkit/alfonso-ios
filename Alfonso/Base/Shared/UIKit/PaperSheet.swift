import UIKit

@MainActor
package enum PaperSheetStyle {
    package static let contentDetent = UISheetPresentationController.Detent.Identifier("paper-content")

    package static func apply(to controller: UIViewController, detents: [UISheetPresentationController.Detent] = [.large()]) {
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = detents
        controller.sheetPresentationController?.prefersGrabberVisible = true
        controller.view.backgroundColor = PaperPalette.paper
    }

    /// A sheet as tall as its content, and a form of that size in the middle where the width is regular, as on an iPad. A style has
    /// no effect once the presentation controller has been asked for, so it comes before the detents.
    package static func applyFittedForm(to controller: UIViewController, width: CGFloat, height: @escaping () -> CGFloat) {
        controller.modalPresentationStyle = .formSheet
        controller.sheetPresentationController?.detents = [fittedDetent(height)]
        controller.sheetPresentationController?.prefersGrabberVisible = true
        controller.preferredContentSize = CGSize(width: width, height: height())
        controller.view.backgroundColor = PaperPalette.paper
    }

    package static func fittedDetent(_ height: @escaping () -> CGFloat) -> UISheetPresentationController.Detent {
        .custom(identifier: contentDetent) { min(height(), $0.maximumDetentValue) }
    }

    package static func titleFont(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.title2, category: category, weight: .semibold, design: .rounded)
    }
}

package final class PaperSheetBarView: UIView {
    package struct Action {
        package let title: String
        package var symbol: String? = nil
        package var style = PaperButton.Style()
        package let perform: () -> Void

        package init(title: String, symbol: String? = nil, style: PaperButton.Style = PaperButton.Style(), perform: @escaping () -> Void) {
            self.title = title
            self.symbol = symbol
            self.style = style
            self.perform = perform
        }
    }

    private static let side: CGFloat = 20
    private static let vertical: CGFloat = 14
    private static let gap: CGFloat = 12
    private let title: UILabel
    package var heading: String {
        didSet {
            guard oldValue != heading else { return }
            title.text = heading
            setNeedsLayout()
        }
    }
    private let leading: PaperButton?
    private let trailing: PaperButton?
    private let trailingKeepsNaturalWidth: Bool
    private let wrappedTitleLineSpacing: CGFloat
    private let keepsActionWordsWhole: Bool
    package let hairline = CALayer()

    package init(title: String, leading: Action? = nil, trailing: Action? = nil, trailingKeepsNaturalWidth: Bool = false,
         wrappedTitleLineSpacing: CGFloat = 0, keepsActionWordsWhole: Bool = false) {
        self.title = PaperText.label(title, header: true)
        heading = title
        self.leading = leading.map { PaperButton($0.title, symbol: $0.symbol, iconOnly: $0.symbol != nil, style: $0.style, action: $0.perform) }
        self.trailing = trailing.map { PaperButton($0.title, symbol: $0.symbol, iconOnly: $0.symbol != nil, style: $0.style, action: $0.perform) }
        self.trailingKeepsNaturalWidth = trailingKeepsNaturalWidth
        self.wrappedTitleLineSpacing = wrappedTitleLineSpacing
        self.keepsActionWordsWhole = keepsActionWordsWhole
        super.init(frame: .zero)
        backgroundColor = PaperPalette.paper
        if let button = self.leading { addSubview(button) }
        addSubview(self.title)
        if let button = self.trailing { addSubview(button) }
        layer.addSublayer(hairline)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshEdge() }
        refreshEdge()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    private struct Layout {
        let leading: CGSize
        let trailing: CGSize
        let title: CGSize
        let titleBelowActions: Bool
        let stacksActions: Bool
        var actionHeight: CGFloat {
            stacksActions ? leading.height + 8 + trailing.height : max(leading.height, trailing.height)
        }
        var height: CGFloat {
            (titleBelowActions ? actionHeight + 8 + title.height : max(actionHeight, title.height)) + 2 * vertical
        }
    }

    private static func layout(title: String, width: CGFloat, category: UIContentSizeCategory,
                               leading: Action?, trailing: Action?, trailingKeepsNaturalWidth: Bool,
                               wrappedTitleLineSpacing: CGFloat, keepsActionWordsWhole: Bool) -> Layout {
        let inside = max(1, width - 2 * side)
        let wholeWords = keepsActionWordsWhole && category.isAccessibilityCategory
        func size(_ action: Action?, limit: CGFloat, keepWords: Bool = false) -> CGSize {
            guard let action else { return .zero }
            let minimum = if keepWords && action.symbol == nil {
                action.title.split(whereSeparator: \.isWhitespace).map { word in
                    PaperButton.size(for: String(word), width: .greatestFiniteMagnitude, category: category, style: action.style).width
                }.max() ?? 0
            } else { CGFloat.zero }
            return PaperButton.size(for: action.title, width: max(limit, ceil(minimum)), category: category, style: action.style,
                                     symbol: action.symbol, iconOnly: action.symbol != nil)
        }
        let font = PaperSheetStyle.titleFont(category)
        let idealLeading = wholeWords ? size(leading, limit: inside) : .zero
        let idealTrailing = wholeWords ? size(trailing, limit: inside) : .zero
        let splitsColumns = wholeWords && leading != nil && trailing != nil
            && idealLeading.width + idealTrailing.width + PaperText.size(title, font: font, width: inside).width + 2 * gap > inside
        let actionShare = max(1, (inside - 2 * gap) / 3)
        let a = wholeWords && !splitsColumns ? idealLeading
            : size(leading, limit: wholeWords ? actionShare : inside / 3, keepWords: wholeWords)
        // Keep room for the title and gap even if the action itself is long.
        let trailingLimit = trailingKeepsNaturalWidth ? max(1, inside - a.width - 2 * gap) : inside / 3
        let b = wholeWords && !splitsColumns ? idealTrailing
            : size(trailing, limit: wholeWords ? actionShare : trailingLimit, keepWords: wholeWords)
        let available = inside - a.width - b.width - (leading == nil ? 0 : gap) - (trailing == nil ? 0 : gap)
        let stacksActions = wholeWords && a.width + gap + b.width > inside
        let titleBelowActions = wholeWords && (stacksActions || (splitsColumns && title.split(whereSeparator: \.isWhitespace).contains { word in
            PaperText.size(String(word), font: font, width: inside, wraps: false).width > available
        }))
        var heading = PaperText.size(title, font: font, width: titleBelowActions ? inside : available)
        let gaps = max(0, (heading.height / font.lineHeight).rounded() - 1)
        if !wholeWords { heading.height += gaps * wrappedTitleLineSpacing }
        return Layout(leading: a, trailing: b, title: heading, titleBelowActions: titleBelowActions, stacksActions: stacksActions)
    }

    package static func height(title: String, width: CGFloat, category: UIContentSizeCategory, leading: Action? = nil,
                       trailing: Action? = nil, trailingKeepsNaturalWidth: Bool = false, wrappedTitleLineSpacing: CGFloat = 0,
                       keepsActionWordsWhole: Bool = false) -> CGFloat {
        layout(title: title, width: width, category: category, leading: leading, trailing: trailing,
               trailingKeepsNaturalWidth: trailingKeepsNaturalWidth, wrappedTitleLineSpacing: wrappedTitleLineSpacing,
               keepsActionWordsWhole: keepsActionWordsWhole).height
    }

    private func action(of button: PaperButton?) -> Action? {
        button.map { Action(title: $0.title, symbol: $0.symbol, style: $0.style, perform: {}) }
    }

    package override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: Self.height(title: heading, width: size.width,
            category: traitCollection.preferredContentSizeCategory, leading: action(of: leading), trailing: action(of: trailing),
             trailingKeepsNaturalWidth: trailingKeepsNaturalWidth, wrappedTitleLineSpacing: wrappedTitleLineSpacing,
             keepsActionWordsWhole: keepsActionWordsWhole))
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let layout = Self.layout(title: heading, width: bounds.width, category: category,
                                 leading: action(of: leading), trailing: action(of: trailing), trailingKeepsNaturalWidth: trailingKeepsNaturalWidth,
                                 wrappedTitleLineSpacing: wrappedTitleLineSpacing, keepsActionWordsWhole: keepsActionWordsWhole)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func centered(_ size: CGSize, at x: CGFloat) -> CGRect {
            CGRect(x: rtl ? bounds.width - x - size.width : x, y: (layout.height - size.height) / 2,
                   width: size.width, height: size.height)
        }
        leading?.frame = centered(layout.leading, at: Self.side)
        trailing?.frame = centered(layout.trailing, at: bounds.width - Self.side - layout.trailing.width)
        title.font = PaperSheetStyle.titleFont(category)
        if wrappedTitleLineSpacing > 0, !(keepsActionWordsWhole && category.isAccessibilityCategory), !heading.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = wrappedTitleLineSpacing
            title.attributedText = NSAttributedString(string: heading, attributes: [.font: title.font as UIFont, .paragraphStyle: paragraph])
        } else if wrappedTitleLineSpacing > 0, let attributes = title.attributedText,
                  attributes.length > 0, attributes.attribute(.paragraphStyle, at: 0, effectiveRange: nil) != nil {
            title.text = heading
        }
        title.frame = centered(layout.title, at: Self.side + (leading == nil ? 0 : layout.leading.width + Self.gap))
        if layout.titleBelowActions {
            title.frame = centered(layout.title, at: Self.side)
            title.frame.origin.y = Self.vertical + layout.actionHeight + 8
            leading?.frame.origin.y = Self.vertical + (layout.stacksActions ? 0 : (layout.actionHeight - layout.leading.height) / 2)
            trailing?.frame.origin.y = Self.vertical + (layout.stacksActions ? layout.leading.height + 8 : (layout.actionHeight - layout.trailing.height) / 2)
        }
        hairline.frame = CGRect(x: 0, y: bounds.height - PaperBorder.hairline.width, width: bounds.width, height: PaperBorder.hairline.width)
    }

    private func refreshEdge() { hairline.backgroundColor = PaperBorder.hairline.color.resolvedColor(with: traitCollection).cgColor }
}

package final class PaperConfirmationContent: UIView {
    package struct Prompt {
        package let title: String
        package var message = ""
        package let confirmTitle: String
        package var confirmSymbol: String? = nil
        package var cancelTitle = String(localized: .Shared.cancel)
        package var kind: PaperButton.Kind = .danger
        package var multilineTextSpacing: CGFloat = 0

        package init(title: String, message: String = "", confirmTitle: String, confirmSymbol: String? = nil, cancelTitle: String = String(localized: .Shared.cancel), kind: PaperButton.Kind = .danger, multilineTextSpacing: CGFloat = 0) {
            self.title = title
            self.message = message
            self.confirmTitle = confirmTitle
            self.confirmSymbol = confirmSymbol
            self.cancelTitle = cancelTitle
            self.kind = kind
            self.multilineTextSpacing = multilineTextSpacing
        }
    }

    private let prompt: Prompt
    private let title: UILabel
    private let message: UILabel
    private let confirm: PaperButton
    private let cancel: PaperButton
    private let onCancel: () -> Void

    package init(_ prompt: Prompt, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.onCancel = onCancel
        title = PaperText.label(prompt.title, header: true)
        message = PaperText.label(prompt.message)
        confirm = PaperButton(prompt.confirmTitle, symbol: prompt.confirmSymbol, style: .init(kind: prompt.kind), action: onConfirm)
        cancel = PaperButton(prompt.cancelTitle, action: onCancel)
        super.init(frame: .zero)
        backgroundColor = PaperPalette.paper
        addSubview(title)
        if !prompt.message.isEmpty { addSubview(message) }
        addSubview(confirm)
        addSubview(cancel)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    private static func frames(_ prompt: Prompt, width: CGFloat, category: UIContentSizeCategory)
        -> (title: CGRect, message: CGRect, confirm: CGRect, cancel: CGRect) {
        let x: CGFloat = 20
        let inside = max(1, width - 2 * x)
        var y: CGFloat = 28
        func place(_ size: CGSize, gap: CGFloat) -> CGRect {
            defer { y += size.height + gap }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        let lineSpacing = category.isAccessibilityCategory ? 0 : prompt.multilineTextSpacing
        let title = place(textSize(prompt.title, font: PaperSheetStyle.titleFont(category), width: inside,
            lineSpacing: lineSpacing), gap: 14)
        let message = prompt.message.isEmpty ? .zero : place(textSize(prompt.message,
            font: PaperText.font(.subheadline, category: category), width: inside,
            lineSpacing: lineSpacing), gap: 14)
        y += 8
        let confirm = place(CGSize(width: inside, height: PaperButton.height(for: prompt.confirmTitle, width: inside,
            category: category, style: .init(kind: prompt.kind), symbol: prompt.confirmSymbol)), gap: 10)
        let cancel = place(CGSize(width: inside, height: PaperButton.height(for: prompt.cancelTitle, width: inside,
            category: category)), gap: 0)
        return (title, message, confirm, cancel)
    }

    private static func textSize(_ text: String, font: UIFont, width: CGFloat, lineSpacing: CGFloat) -> CGSize {
        // A label wraps several paragraphs by itself, and draws no last line that lacks a fraction of a point. So it says how high they are.
        if text.contains("\n"), lineSpacing == 0 {
            let label = PaperText.label(text)
            label.font = font
            return CGSize(width: width, height: label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        var size = PaperText.size(text, font: font, width: width)
        if lineSpacing > 0 {
            let lines = (size.height / PaperText.lineHeight(font)).rounded()
            size.height += max(0, lines - 1) * lineSpacing
        }
        return size
    }

    package static func height(for prompt: Prompt, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        frames(prompt, width: width, category: category).cancel.maxY + 16
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let frames = Self.frames(prompt, width: bounds.width, category: category)
        title.font = PaperSheetStyle.titleFont(category)
        title.frame = frames.title
        message.font = PaperText.font(.subheadline, category: category)
        message.frame = frames.message
        if prompt.multilineTextSpacing > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = category.isAccessibilityCategory ? 0 : prompt.multilineTextSpacing
            paragraph.lineBreakStrategy = .standard
            title.attributedText = NSAttributedString(string: prompt.title, attributes: [.font: title.font as UIFont, .paragraphStyle: paragraph])
            message.attributedText = NSAttributedString(string: prompt.message, attributes: [.font: message.font as UIFont, .paragraphStyle: paragraph])
        }
        confirm.frame = frames.confirm
        cancel.frame = frames.cancel
    }

    package override func accessibilityPerformEscape() -> Bool { onCancel(); return true }
}

/// A fitted sheet that scrolls if the safe detent is shorter than its content.
package final class PaperConfirmationController: UIViewController, UIAdaptivePresentationControllerDelegate {
    package struct RegularForm {
        package let width: CGFloat
        package let bottomBelowWindowCenter: CGFloat

        package init(width: CGFloat, bottomBelowWindowCenter: CGFloat) {
            self.width = width
            self.bottomBelowWindowCenter = bottomBelowWindowCenter
        }
    }

    private let prompt: PaperConfirmationContent.Prompt
    private let onConfirm: () -> Void
    package var onCancel: (() -> Void)?
    private let scroll = UIScrollView()
    private lazy var content = PaperConfirmationContent(prompt, onConfirm: { [weak self] in self?.confirmChoice() },
        onCancel: { [weak self] in self?.cancelConfirmation() })
    private var dismissalStarted = false
    private var measuredHeight: CGFloat = 300
    private let regularForm: RegularForm?
    private var formTransition: PaperConfirmationFormTransition?
    private var pageSheetConfigured = false

    package init(_ prompt: PaperConfirmationContent.Prompt, regularForm: RegularForm? = nil, onConfirm: @escaping () -> Void) {
        self.prompt = prompt
        self.onConfirm = onConfirm
        self.regularForm = regularForm
        super.init(nibName: nil, bundle: nil)
        // Getting the sheet controller instantiates it. Leave that choice
        // open until the opt-in form knows how much window width it has.
        if regularForm == nil { configurePageSheet() }
        else { modalPresentationStyle = .pageSheet }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package func present(from presenter: UIViewController, animated: Bool = true, completion: (() -> Void)? = nil) {
        if let regularForm, let window = presenter.view.window, window.bounds.width >= regularForm.width {
            let width = regularForm.width
            measuredHeight = PaperConfirmationContent.height(for: prompt, width: width,
                category: presenter.traitCollection.preferredContentSizeCategory)
            preferredContentSize = CGSize(width: width, height: measuredHeight)
            let transition = PaperConfirmationFormTransition(form: regularForm, scroll: scroll)
            formTransition = transition
            modalPresentationStyle = .custom
            transitioningDelegate = transition
        } else {
            configurePageSheet()
        }
        presenter.present(self, animated: animated, completion: completion)
        if onCancel != nil { presentationController?.delegate = self }
    }

    private func fittedDetents() -> [UISheetPresentationController.Detent] {
        [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 300 }]
    }

    private func configurePageSheet() {
        guard !pageSheetConfigured else { return }
        pageSheetConfigured = true
        PaperSheetStyle.apply(to: self, detents: fittedDetents())
    }

    package override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if formTransition == nil { configurePageSheet() }
    }

    package override var canBecomeFirstResponder: Bool { true }

    package override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    package override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelConfirmation))]
    }

    private func confirmChoice() { dismissChoosing(onConfirm) }

    @objc private func cancelConfirmation() { dismissChoosing(onCancel) }

    package func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onCancel?() }

    private func dismissChoosing(_ completion: (() -> Void)?) {
        guard !dismissalStarted else { return }
        dismissalStarted = true
        dismiss(animated: true, completion: completion)
    }

    package override func accessibilityPerformEscape() -> Bool { cancelConfirmation(); return true }

    package override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        scroll.addSubview(content)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.view.setNeedsLayout() }
    }

    package override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.setFrameKeepingBounce(formTransition == nil ? view.safeAreaLayoutGuide.layoutFrame : view.bounds)
        let width = scroll.bounds.width
        guard width > 0 else { return }
        let height = PaperConfirmationContent.height(for: prompt, width: width, category: traitCollection.preferredContentSizeCategory)
        let size = CGSize(width: width, height: height)
        scroll.contentSize = size
        content.frame = CGRect(origin: .zero, size: size)
        if abs(measuredHeight - height) > 0.5 {
            measuredHeight = height
            if formTransition != nil {
                preferredContentSize = CGSize(width: preferredContentSize.width, height: height)
            } else {
                sheetPresentationController?.invalidateDetents()
            }
        }
    }
}

@MainActor
package final class PaperConfirmationFormTransition: NSObject, UIViewControllerTransitioningDelegate {
    private let form: PaperConfirmationController.RegularForm
    private weak var scroll: UIScrollView?
    private let showsGrabber: Bool
    private let cornerRadius: CGFloat
    package var interaction: UIPercentDrivenInteractiveTransition?

    package init(form: PaperConfirmationController.RegularForm, scroll: UIScrollView, showsGrabber: Bool = true, cornerRadius: CGFloat = 28) {
        self.form = form
        self.scroll = scroll
        self.showsGrabber = showsGrabber
        self.cornerRadius = cornerRadius
    }

    package func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        PaperConfirmationFormPresentation(presented: presented, presenting: presenting,
            form: form, scroll: scroll, transition: self, showsGrabber: showsGrabber, cornerRadius: cornerRadius)
    }

    package func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PaperConfirmationFormAnimation(presenting: true)
    }

    package func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PaperConfirmationFormAnimation(presenting: false)
    }

    package func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        interaction
    }
}

@MainActor
package final class PaperConfirmationFormPresentation: UIPresentationController, UIGestureRecognizerDelegate {
    private let form: PaperConfirmationController.RegularForm
    private weak var scroll: UIScrollView?
    private weak var transition: PaperConfirmationFormTransition?
    private let showsGrabber: Bool
    private let cornerRadius: CGFloat
    private let dimmer = UIControl()
    private lazy var grip = PaperConfirmationFormGrip { [weak self] in self?.cancel() ?? false }
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    fileprivate init(presented: UIViewController, presenting: UIViewController?, form: PaperConfirmationController.RegularForm,
                     scroll: UIScrollView?, transition: PaperConfirmationFormTransition, showsGrabber: Bool, cornerRadius: CGFloat) {
        self.form = form
        self.scroll = scroll
        self.transition = transition
        self.showsGrabber = showsGrabber
        self.cornerRadius = cornerRadius
        super.init(presentedViewController: presented, presenting: presenting)
    }

    package override var shouldPresentInFullscreen: Bool { true }
    package override var shouldRemovePresentersView: Bool { false }

    package override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        let bounds = containerView.bounds
        let safe = containerView.safeAreaLayoutGuide.layoutFrame.intersection(bounds)
        let area = safe.isEmpty ? bounds : safe
        let bottom = min(area.maxY, bounds.midY + form.bottomBelowWindowCenter)
        let width = min(form.width, area.width)
        let height = min(presentedViewController.preferredContentSize.height, max(0, bottom - area.minY))
        let scale = max(1, containerView.traitCollection.displayScale)
        let top = ((bottom - height) * scale).rounded() / scale
        return CGRect(x: bounds.midX - width / 2, y: top, width: width, height: max(0, bottom - top))
    }

    package override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        guard let containerView, let panel = presentedView else { return }
        dimmer.frame = containerView.bounds
        dimmer.backgroundColor = UIColor { .black.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.5 : 0.2) }
        dimmer.accessibilityElementsHidden = true
        dimmer.addTarget(self, action: #selector(tapOutside), for: .touchUpInside)
        dimmer.alpha = 0
        containerView.insertSubview(dimmer, at: 0)

        panel.accessibilityViewIsModal = true
        panel.layer.cornerRadius = cornerRadius
        panel.layer.cornerCurve = .continuous
        // A soft shadow close to the panel, not the system form sheet's much
        // wider halo.
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.09
        panel.layer.shadowRadius = 16.75
        panel.layer.shadowOffset = CGSize(width: 0, height: 8.25)
        scroll?.layer.cornerRadius = panel.layer.cornerRadius
        scroll?.layer.cornerCurve = .continuous
        if showsGrabber { panel.addSubview(grip) }
        pan.delegate = self
        panel.addGestureRecognizer(pan)
        scroll?.panGestureRecognizer.require(toFail: pan)
        updatePanel(in: containerView)
        animateDimmer(to: 1)
    }

    package override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        if let containerView { updatePanel(in: containerView) }
    }

    private func updatePanel(in container: UIView) {
        dimmer.frame = container.bounds
        guard let panel = presentedView else { return }
        let frame = frameOfPresentedViewInContainerView
        panel.bounds.size = frame.size
        panel.center = CGPoint(x: frame.midX, y: frame.midY)
        panel.layer.shadowPath = UIBezierPath(roundedRect: panel.bounds, cornerRadius: panel.layer.cornerRadius).cgPath
        if showsGrabber {
            grip.frame = CGRect(x: panel.bounds.midX - 38, y: -5, width: 76, height: 25)
            let fraction = frame.height / max(1, container.bounds.height)
            grip.accessibilityValue = fraction < 0.3 ? String(localized: .Shared.sheetCollapsed)
                : fraction < 0.75 ? String(localized: .Shared.sheetHalf) : String(localized: .Shared.sheetExpanded)
        }
    }

    package override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        containerView?.setNeedsLayout()
    }

    package override func presentationTransitionDidEnd(_ completed: Bool) {
        super.presentationTransitionDidEnd(completed)
        if !completed { dimmer.removeFromSuperview() }
    }

    package override func dismissalTransitionWillBegin() {
        super.dismissalTransitionWillBegin()
        animateDimmer(to: 0)
    }

    package override func dismissalTransitionDidEnd(_ completed: Bool) {
        super.dismissalTransitionDidEnd(completed)
        if completed {
            dimmer.removeFromSuperview()
            presentedView?.removeGestureRecognizer(pan)
        } else { dimmer.alpha = 1 }
    }

    private func animateDimmer(to alpha: CGFloat) {
        if presentedViewController.transitionCoordinator?.animate(alongsideTransition: { [dimmer] _ in dimmer.alpha = alpha }) != true {
            dimmer.alpha = alpha
        }
    }

    @objc private func tapOutside() { _ = cancel() }

    private func cancel() -> Bool {
        guard !presentedViewController.isModalInPresentation, !presentedViewController.isBeingDismissed else { return false }
        presentedViewController.dismiss(animated: true)
        return true
    }

    package func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let velocity = pan.velocity(in: containerView)
        guard velocity.y > abs(velocity.x), scroll.map({ $0.contentOffset.y <= -$0.adjustedContentInset.top + 0.5 }) ?? true
        else { return false }
        if presentedViewController.isModalInPresentation {
            let page = (presentedViewController as? UINavigationController)?.topViewController ?? presentedViewController
            (page as? GuardedPageDismissal)?.attemptedGuardedDismissal()
            return false
        }
        return true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let containerView else { return }
        let travel = max(1, containerView.bounds.maxY - frameOfPresentedViewInContainerView.minY)
        let progress = min(1, max(0, pan.translation(in: containerView).y / travel))
        switch pan.state {
        case .began: _ = beginDragDismissal()
        case .changed: updateDragDismissal(progress)
        case .ended: endDragDismissal(finish: progress > 0.3 || pan.velocity(in: containerView).y > 900)
        case .cancelled, .failed: endDragDismissal(finish: false)
        default: break
        }
    }

    package func beginDragDismissal() -> Bool {
        guard let transition, transition.interaction == nil,
              !presentedViewController.isModalInPresentation, !presentedViewController.isBeingDismissed else { return false }
        let interaction = UIPercentDrivenInteractiveTransition()
        interaction.completionCurve = .easeOut
        transition.interaction = interaction
        presentedViewController.dismiss(animated: true)
        return true
    }

    package func updateDragDismissal(_ progress: CGFloat) { transition?.interaction?.update(progress) }

    package func endDragDismissal(finish: Bool) {
        guard let interaction = transition?.interaction else { return }
        if finish { interaction.finish() } else { interaction.cancel() }
        transition?.interaction = nil
    }
}

@MainActor
private final class PaperConfirmationFormGrip: UIControl {
    private let bar = UIView()
    private let onEscape: () -> Bool

    init(onEscape: @escaping () -> Bool) {
        self.onEscape = onEscape
        super.init(frame: .zero)
        accessibilityLabel = String(localized: .Shared.sheetGrabber)
        accessibilityTraits = .button
        isAccessibilityElement = true
        bar.isUserInteractionEnabled = false
        bar.backgroundColor = UIColor { traits in
            if traits.userInterfaceStyle == .dark { UIColor(red: 97 / 255, green: 96 / 255, blue: 96 / 255, alpha: 1) }
            else { UIColor(red: 190 / 255, green: 187 / 255, blue: 183 / 255, alpha: 1) }
        }
        bar.layer.cornerRadius = 2.5
        addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x: bounds.midX - 18, y: 10.5, width: 36, height: 5)
    }

    override func accessibilityPerformEscape() -> Bool { onEscape() }
}

@MainActor
private final class PaperConfirmationFormAnimation: NSObject, UIViewControllerAnimatedTransitioning {
    private let presenting: Bool

    init(presenting: Bool) { self.presenting = presenting }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.28 }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        let key: UITransitionContextViewKey = presenting ? .to : .from
        guard let panel = context.view(forKey: key) else { context.completeTransition(false); return }
        let container = context.containerView
        if presenting, let controller = context.viewController(forKey: .to) {
            panel.frame = context.finalFrame(for: controller)
            container.addSubview(panel)
        }
        let travel = max(1, container.bounds.maxY - panel.frame.minY)
        let slide = CGAffineTransform(translationX: 0, y: travel)
        if presenting && context.isAnimated { panel.transform = slide }
        let duration = context.isAnimated ? transitionDuration(using: context) : 0
        let curve: UIView.AnimationOptions = context.isInteractive ? .curveLinear : .curveEaseInOut
        UIView.animate(withDuration: duration, delay: 0, options: curve) {
            panel.transform = self.presenting ? .identity : slide
        } completion: { _ in
            let cancelled = context.transitionWasCancelled
            if cancelled { panel.transform = .identity }
            context.completeTransition(!cancelled)
        }
    }
}
