import SignedKit
import SubcFed
import UIKit

/// The page on which a person adds a new computer by its code. The shared rules say what stands here (`AddPage.Page`); this only draws it,
/// with the camera and the field for the digits.
final class AddComputerPage: UIViewController, UITextFieldDelegate {
    private let driver: AddComputerDriver
    private let onExit: (AddComputerDriver.Exit) -> Void
    private let paper = AskPagePaper()
    private let scroll = UIScrollView()
    private let column = AskPageColumn()
    private let buttons = AskPageColumn()
    private let topFade = PaperScrollFade(edge: .top, color: PaperPalette.paper)
    private let bottomFade = PaperScrollFade(edge: .bottom, color: PaperPalette.paper)
    private let digits = UITextField()
    private let keyboardEdge = KeyboardEdge()
    private var camera: QRCodeScannerController?
    private var drawn: (page: AddPage.Page, size: UIContentSizeCategory, minute: Int)?
    private var hasClosed = false
    /// From the question on nothing moves under the person's finger: the card keeps its height when its words get fewer, and so does the
    /// place of the second button.
    private var steady: (card: AddComputerSteadyPart?, second: AddComputerSteadyPart?, cardHeight: CGFloat, secondHeight: CGFloat) = (nil, nil, 0, 0)
    /// For tests, which have no camera.
    private let makesCamera: Bool

    init(driver: AddComputerDriver, makesCamera: Bool = true, onExit: @escaping (AddComputerDriver.Exit) -> Void) {
        (self.driver, self.makesCamera, self.onExit) = (driver, makesCamera, onExit)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.prefersGrabberVisible = true
        driver.onChange = { [weak self] in self?.refresh() }
        driver.onExit = { [weak self] in self?.leave($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(column)
        for part in [paper, scroll, topFade, bottomFade, buttons] { view.addSubview(part) }
        keyboardEdge.follow(in: view)
        digits.delegate = self
        digits.keyboardType = .numberPad
        digits.textContentType = .none
        digits.autocorrectionType = .no
        digits.textAlignment = .center
        digits.adjustsFontForContentSizeCategory = true
        digits.addTarget(self, action: #selector(typed), for: .editingChanged)
        scroll.delegate = self
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: Self, _) in page.refresh() }
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wentAway), name: UIScene.willDeactivateNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        askForCamera()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        camera?.setRunning(false)
        guard isBeingDismissed || presentingViewController == nil, !hasClosed else { return }
        hasClosed = true
        // Swiped away. In a question that's a no.
        driver.hear(.closed)
    }

    private func leave(_ exit: AddComputerDriver.Exit) {
        if exit == .openSettings {
            guard let settings = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(settings)
            return
        }
        hasClosed = true
        onExit(exit)
        // From here on the bell shows it, if anything is left to do.
        driver.hear(.closed)
    }

    // MARK: The camera

    private var needsCamera: Bool { driver.page.field == .scanner }

    private func askForCamera() {
        guard needsCamera, makesCamera else { return }
        switch CameraAccess.current {
        case .allowed: break
        case .denied: driver.hear(.cameraForbidden)
        case .notAsked:
            Task { [weak self] in
                let answer = await CameraAccess.request()
                self?.driver.hear(answer == .allowed ? .cameraAllowed : .cameraForbidden)
            }
        }
    }

    @objc private func cameBack() {
        if makesCamera, camera == nil, CameraAccess.current == .allowed { driver.hear(.cameraAllowed) }
        camera?.setRunning(needsCamera)
        refresh()
    }

    @objc private func wentAway() { camera?.setRunning(false) }

    /// It stays while the page asks for a code, so that it doesn't start anew after a code that didn't match.
    private func cameraView() -> UIView {
        guard makesCamera else {
            let place = UIView()
            place.backgroundColor = .black
            return place
        }
        if let camera { return camera.view }
        let new = QRCodeScannerController()
        new.onCode = { [weak self] in self?.scanned($0) }
        new.onUnavailable = { [weak self] in self?.driver.hear(.cameraForbidden) }
        addChild(new)
        camera = new
        new.didMove(toParent: self)
        return new.view
    }

    private func scanned(_ text: String) {
        if text.hasPrefix("ckpair:") { goToTheOlderScanner(text) } else { driver.hear(.scanned(text: text)) }
    }

    /// A code for pairing this phone with a computer isn't for this page. Its own scanner also says what's wrong with it.
    private func goToTheOlderScanner(_ code: String) {
        // Nothing has begun yet, so closing this page says no to nobody.
        driver.hear(.closed)
        leave(.olderCode(code))
    }

    private func endCamera() {
        guard let camera else { return }
        camera.setRunning(false)
        camera.willMove(toParent: nil)
        camera.view.removeFromSuperview()
        camera.removeFromParent()
        self.camera = nil
    }

    // MARK: The digits

    @objc private func typed() {
        guard let text = digits.text else { return }
        let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a whole one, because a keyboard can also bring it letter by letter. One that has run out counts, too.
        if (try? FedPairingQR.parse(code, now: .distantPast)) != nil { return goToTheOlderScanner(code) }
        guard let says = driver.typed(text) else { return }
        if says.inGroups != text { digits.text = says.inGroups }
        drawButtons()
    }

    private var isWholeCode: Bool { driver.typed(digits.text ?? "")?.canContinue ?? false }

    // MARK: What stands there

    func refresh() {
        guard isViewLoaded else { return }
        let page = driver.page, size = traitCollection.preferredContentSizeCategory
        // Times are written relative to today.
        let minute = Int(Date().timeIntervalSince1970 / 60)
        let isSame = drawn.map { $0.page == page && $0.size == size && $0.minute == minute } ?? false
        guard !isSame else { return }
        let before = drawn?.page
        if page.heading == nil || before?.heading == nil || drawn?.size != size { (steady.cardHeight, steady.secondHeight) = (0, 0) }
        drawn = (page, size, minute)
        if page.field == .scanner { camera?.resume() } else { endCamera() }
        if page.field != .digits { digits.text = nil }
        column.setRows(AskPageUI.rows(rows(page), gap: 18))
        drawButtons()
        if page.field == .digits, before?.field != .digits { digits.becomeFirstResponder() }
        camera?.setRunning(page.field == .scanner && view.window != nil)
        if before?.title != page.title {
            scroll.contentOffset = .zero
            if before != nil { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        } else if let note = page.note, before?.note != page.note {
            UIAccessibility.post(notification: .announcement, argument: says(note).text)
        }
        view.setNeedsLayout()
    }

    private func says(_ sentence: SharedSentence) -> PermissionText { PermissionSays(now: Date())(sentence) }

    private func label(_ sentence: SharedSentence, _ font: UIFont, _ color: UIColor = ApprovalUI.Palette.ink) -> UILabel {
        let words = says(sentence)
        let label = ApprovalUI.text(words.text, font, color)
        label.accessibilityLanguage = words.language
        return label
    }

    private func rows(_ page: AddPage.Page) -> [UIView] {
        let body = font(AskPageFonts.body, .body), title = label(page.title, ApprovalQuestion.font(traitCollection))
        title.accessibilityTraits = .header
        var head: [UIView] = [title]
        if let strong = page.strong { head.append(label(strong, font(AskPageFonts.option, .headline))) }
        head += page.texts.map { label($0, body) }
        let column = ApprovalUI.column(head, gap: ApprovalUI.headerGap)
        let isWarning = page.ground == .warning
        let card = AddComputerSteadyPart(AskPageCard(
            column, radius: 22, fill: isWarning ? PaperPalette.brickWash : ApprovalUI.Palette.amberWash,
            stroke: isWarning ? PaperPalette.brickLine : ApprovalUI.Palette.amberLine, inset: ApprovalUI.headerInset), least: steady.cardHeight)
        steady.card = card
        var views: [UIView] = [card]
        switch page.field {
        case .scanner?:
            let picture = AddComputerCameraFrame(cameraView())
            picture.accessibilityLabel = String(localized: .Pairing.scanCamera)
            views.append(picture)
        case .digits?:
            digits.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 28, weight: .medium),
                                                                          maximumPointSize: 44, compatibleWith: traitCollection)
            digits.accessibilityLabel = page.texts.first.map { says($0).text }
            views.append(AskPageCard(AddComputerDigitsField(digits), radius: 18))
        case nil: break
        }
        if let heading = page.heading { views.append(ApprovalUI.block(says(heading).text, page.rows.enumerated().flatMap { row($1, isFirst: $0 == 0) })) }
        views += page.below.map { ApprovalUI.padded(label($0, font(AskPageFonts.meta, .subheadline), ApprovalUI.Palette.inkSoft), horizontally: 4) }
        return views
    }

    private func row(_ row: AddPage.Page.Row, isFirst: Bool) -> [UIView] {
        let name = label(row.name, font(AskPageFonts.option, .headline))
        guard let state = row.says else { return (isFirst ? [] : [AddComputerRule()]) + [name] }
        let says = label(state, font(AskPageFonts.meta, .subheadline), ApprovalUI.Palette.inkSoft)
        let line = AddComputerRow(name: name, says: says)
        return (isFirst ? [] : [AddComputerRule()]) + [line]
    }

    private func font(_ font: UIFont, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: font, compatibleWith: traitCollection)
    }

    private func drawButtons() {
        let page = driver.page
        var views: [UIView] = []
        if let note = page.note { views.append(label(note, font(AskPageFonts.meta, .subheadline), ApprovalUI.Palette.brick)) }
        if let main = page.main { views.append(button(main, isMain: true)) }
        let second = AddComputerSteadyPart(page.second.map { button($0, isMain: false) }, least: steady.secondHeight)
        steady.second = second
        if page.second != nil || steady.secondHeight > 0 { views.append(second) }
        buttons.setRows(AskPageUI.rows(views, gap: 8))
        view.setNeedsLayout()
    }

    /// The main one is as wide as the page and stands on its own ground. The second one is only its words.
    private func button(_ button: AddPage.Page.Button, isMain: Bool) -> UIView {
        let words = says(button.label), works = button.works && (button.press != .continue || isWholeCode)
        let ink = switch button.look {
        case .strong: ApprovalUI.Palette.paper
        case .plain: ApprovalUI.Palette.ink
        case .red: ApprovalUI.Palette.brick
        }
        let face = font(.systemFont(ofSize: 17, weight: isMain ? .semibold : .regular), .body), title = ApprovalUI.text(words.text, face, ink)
        title.textAlignment = .center
        let symbol = button.checks ? DeviceOwnerCheck.current().symbol : nil
        var content: UIView = title
        if let symbol {
            let image = AskPageUI.symbol(symbol, font: face, color: ink)
            image.accessibilityIdentifier = symbol
            let mark = AskPageFixedView(image, width: image.image?.size.width ?? 0, height: face.lineHeight)
            // Large letters need the whole width, so the sign stands above them.
            content = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
                ? AskPageColumn([.init(view: mark, alignment: .center, fillsWidth: false), .init(view: title, before: 6)])
                : AskPageLine(leading: mark, body: title, gap: 10, fitsContent: true, topAligned: true)
        }
        let height: CGFloat = isMain ? 18 : 10
        content = AskPageColumn([.init(view: content, alignment: .center, fillsWidth: false)], padding: .init(top: height, left: 18, bottom: height, right: 18))
        if isMain {
            let card = AskPageCard(content, radius: 20, fill: button.look == .strong ? ApprovalUI.Palette.ink : ApprovalUI.Palette.card,
                                   stroke: button.look == .strong ? .clear : ApprovalUI.Palette.inkFaint.withAlphaComponent(0.6), inset: 0, castsShadow: false)
            card.layer.allowsGroupOpacity = false
            content = card
        }
        let made = AskPageButton(VerificationWords.accessibilityLabel(for: words.text, symbol: symbol), content: content, enabled: works,
                                 disabledOpacity: 0.35) { [weak self] in self?.press(button) }
        made.accessibilityLanguage = words.language
        return made
    }

    private func press(_ button: AddPage.Page.Button) {
        guard button.press == .continue else { return driver.hear(.pressed(button: button.number)) }
        let text = digits.text ?? ""
        // The code is worth nothing from here on, so it doesn't stay in the field.
        digits.text = nil
        digits.resignFirstResponder()
        driver.hear(.typed(text: text))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        paper.frame = view.bounds
        let safe = view.safeAreaLayoutGuide.layoutFrame, side: CGFloat = 18
        let width = max(1, min(safe.width - 2 * side, 560)), x = safe.midX - width / 2
        let bottom = min(safe.maxY, keyboardEdge.top) - 16
        let height = buttons.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        // Large letters can need the whole page. The buttons then scroll with the rest.
        let isTall = height > (bottom - safe.minY) / 2
        let top = safe.minY + 24
        if (buttons.superview === scroll) != isTall { (isTall ? scroll : view).addSubview(buttons) }
        let area = CGRect(x: x, y: top, width: width, height: max(0, bottom - top - (isTall ? 0 : height + 14)))
        scroll.setFrameKeepingBounce(area)
        let content = column.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        column.frame = CGRect(x: 0, y: 0, width: width, height: content)
        buttons.frame = CGRect(x: isTall ? 0 : x, y: isTall ? content + 18 : bottom - height, width: width, height: height)
        scroll.contentSize = CGSize(width: width, height: content + (isTall ? 18 + height : 0))
        if driver.page.heading != nil {
            // Both have their height only once the columns have placed them.
            for part in [column, buttons] { part.layoutIfNeeded() }
            steady.cardHeight = max(steady.cardHeight, steady.card?.frame.height ?? 0)
            steady.secondHeight = max(steady.secondHeight, steady.second?.frame.height ?? 0)
        }
        let fade = CGSize(width: width, height: PaperScrollFade.height)
        topFade.frame = CGRect(origin: area.origin, size: fade)
        bottomFade.frame = CGRect(origin: CGPoint(x: x, y: area.maxY - fade.height), size: fade)
        showFades()
    }

    private func showFades() {
        topFade.show(hidden: scroll.contentOffset.y)
        bottomFade.show(hidden: scroll.contentSize.height - scroll.bounds.maxY)
    }
}

extension AddComputerPage: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { showFades() }
}

/// The camera's picture, as wide as the page and not taller than it's wide.
private final class AddComputerCameraFrame: UIView {
    init(_ picture: UIView) {
        super.init(frame: .zero)
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .image
        addSubview(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: min(size.width, 340)) }
    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
    }
}

private final class AddComputerDigitsField: UIView {
    init(_ field: UITextField) {
        super.init(frame: .zero)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: max(52, ceil((subviews.first as? UITextField)?.font?.lineHeight ?? 0) + 12))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
    }
}

/// Keeps at least the height that this place had before.
private final class AddComputerSteadyPart: UIView {
    private let content: UIView?, least: CGFloat

    init(_ content: UIView?, least: CGFloat) {
        (self.content, self.least) = (content, least)
        super.init(frame: .zero)
        if let content { addSubview(content) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: max(least, content?.sizeThatFits(size).height ?? 0)) }
    override func layoutSubviews() {
        super.layoutSubviews()
        content?.frame = bounds
    }
}

private final class AddComputerRule: UIView {
    init() {
        super.init(frame: .zero)
        backgroundColor = PaperBorder.hairline.color
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: PaperBorder.hairline.width) }
}

/// A computer's name with its state on the right, or below it when both don't fit side by side.
private final class AddComputerRow: UIView {
    private let name: UILabel, says: UILabel

    init(name: UILabel, says: UILabel) {
        (self.name, self.says) = (name, says)
        super.init(frame: .zero)
        for label in [name, says] { addSubview(label) }
        isAccessibilityElement = true
        accessibilityLabel = [name.text, says.text].compactMap { $0 }.joined(separator: ", ")
        accessibilityLanguage = says.accessibilityLanguage
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func frames(_ width: CGFloat) -> (name: CGRect, says: CGRect, height: CGFloat) {
        let free = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), whole = CGSize(width: width, height: .greatestFiniteMagnitude)
        let left = name.sizeThatFits(free), right = says.sizeThatFits(free)
        if left.width + 12 + right.width <= width {
            let height = max(left.height, right.height)
            return (CGRect(x: 0, y: (height - left.height) / 2, width: left.width, height: left.height),
                    CGRect(x: width - right.width, y: (height - right.height) / 2, width: right.width, height: right.height), height)
        }
        let top = name.sizeThatFits(whole).height, below = says.sizeThatFits(whole).height
        return (CGRect(x: 0, y: 0, width: width, height: top), CGRect(x: 0, y: top + 2, width: width, height: below), top + 2 + below)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: frames(size.width).height) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frames = frames(bounds.width)
        (name.frame, says.frame) = (frames.name, frames.says)
    }
}
