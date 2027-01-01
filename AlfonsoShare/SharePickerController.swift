import Observation
import UIKit

/// The share extension's picker. Tests host it directly, and debug builds of the app
/// host it with test data (`ShareProfileLaunchFixture`, launched with
/// `-share-profile-fixture`) so its speed and memory can be measured without
/// opening the system share sheet.
final class SharePickerController: UIViewController {
    private let model: ShareSheetModel
    private let picture: (String) -> UIImage?
    private let onCancel: () -> Void
    private let onSend: () -> Void
    private let onDone: () -> Void
    private let reduceMotion: () -> Bool
    private let actionForTesting: ((@escaping () -> Void) -> Void)?
    private lazy var form = ShareFormView(content: model.content, picture: picture, onPick: { [weak self] in self?.model.toggle($0) },
        onNote: { [weak self] in self?.model.note = $0 }, onSearch: { [weak self] in self?.model.query = $0 },
        onDraft: { [weak self] in self?.model.refusedDraft = $0 })
    private var success: ShareSuccessPanel?
    private var completion: Task<Void, Never>?
    private var isOnScreen = false
    private let sendButton = ShareSendControl()
    private let keyboardEdge = KeyboardEdge()
    private let cancelButton = ShareCancelControl()
    private lazy var cancelItem = UIBarButtonItem(customView: cancelButton)

    init(model: ShareSheetModel, picture: @escaping (String) -> UIImage?, onCancel: @escaping () -> Void,
         onSend: @escaping () -> Void, onDone: @escaping () -> Void = {},
         reduceMotion: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled },
         actionForTesting: ((@escaping () -> Void) -> Void)? = nil) {
        self.model = model
        self.picture = picture
        self.onCancel = onCancel
        self.onSend = onSend
        self.onDone = onDone
        self.reduceMotion = reduceMotion
        self.actionForTesting = actionForTesting
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func inNavigationController() -> UINavigationController {
        let navigation = UINavigationController(rootViewController: self)
        navigation.navigationBar.prefersLargeTitles = false
        navigation.navigationBar.tintColor = PaperPalette.ink
        return navigation
    }

    override func loadView() {
        let surface = SharePickerRootView()
        surface.onWindowChange = { [weak self] visible in self?.setOnScreen(visible) }
        view = surface
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        form.frame = view.bounds
        form.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(form)
        keyboardEdge.follow(in: view)
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel() }, for: .touchUpInside)
        sendButton.addAction(UIAction { [weak self] _ in self?.sendOrDone() }, for: .touchUpInside)
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: sendButton)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.updateToolbar()
            controller.form.setNeedsLayout()
            controller.success?.setNeedsLayout()
        }
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setOnScreen(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setOnScreen(false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        form.setKeyboardInset(max(0, view.bounds.height - view.safeAreaInsets.bottom - keyboardEdge.top))
    }

    private func observe() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func render() {
        let confirms = model.showsSuccess
        if confirms, success == nil {
            form.endEditing(true)
            form.isHidden = true
            let panel = ShareSuccessPanel(targets: model.successTargets, line: model.successLine,
                                          delivered: model.confirmationDelivered, picture: picture)
            panel.frame = view.bounds
            panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(panel)
            success = panel
            startConfirmationIfVisible()
        }
        if !confirms {
            if let success {
                completion?.cancel()
                completion = nil
                success.disappear()
                success.removeFromSuperview()
                self.success = nil
                form.isHidden = false
            }
            form.apply(model)
        }
        updateToolbar()
    }

    private func startConfirmationIfVisible() {
        guard isOnScreen, let success, completion == nil else { return }
        success.appear(reduceMotion: reduceMotion())
        completion = Task { [model, onDone] in
            await model.completeAfterConfirmation(completion: onDone)
        }
    }

    private func setOnScreen(_ visible: Bool) {
        guard visible != isOnScreen else { return }
        isOnScreen = visible
        if visible {
            actionForTesting? { [weak self] in self?.sendOrDone() }
            startConfirmationIfVisible()
        } else {
            completion?.cancel()
            completion = nil
            success?.disappear()
        }
    }

    private func updateToolbar() {
        navigationItem.title = model.showsSuccess ? nil : String(localized: .AlfonsoShare.shareTitle)
        navigationItem.leftBarButtonItem = model.showsSuccess ? nil : cancelItem
        cancelButton.apply(category: traitCollection.preferredContentSizeCategory)
        sendButton.apply(finished: model.isFinished, sending: model.isSending, canSend: model.canSend,
                         category: traitCollection.preferredContentSizeCategory)
    }

    private func sendOrDone() {
        if model.isFinished {
            model.completeNow(completion: onDone)
        } else {
            form.endEditing(true)
            onSend()
        }
    }
}

private final class SharePickerRootView: UIView {
    var onWindowChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A hosted picker can be attached after its parent has already appeared.
        onWindowChange?(window != nil)
    }
}

final class ShareCancelControl: UIButton {
    private var symbolWidth: CGFloat = 26.667

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        tintColor = PaperPalette.ink
        accessibilityLabel = String(localized: .AlfonsoShare.cancel)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 36), heightAnchor.constraint(equalToConstant: 36)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func apply(category: UIContentSizeCategory) {
        let size = min(21, PaperText.font(.body, category: category).pointSize)
        symbolWidth = 26.667 + (size - 17) * 4 / 3
        setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)), for: .normal)
    }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: (bounds.width - symbolWidth) / 2, dy: 0), in: self) }
        set { super.accessibilityFrame = newValue }
    }
}

/// Send, its progress indicator and Done share the width of the wider title.
final class ShareSendControl: UIButton {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private lazy var width = widthAnchor.constraint(equalToConstant: 54)
    private let barHeight: CGFloat = 36
    private var wasFinished = false

    init() {
        super.init(frame: .zero)
        tintColor = PaperPalette.ink
        setTitleColor(PaperPalette.ink, for: .normal)
        setTitleColor(PaperPalette.ink.withAlphaComponent(0.3), for: .disabled)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([width, heightAnchor.constraint(equalToConstant: barHeight)])
        spinner.color = PaperPalette.ink
        spinner.isUserInteractionEnabled = false
        spinner.accessibilityElementsHidden = true
        spinner.hidesWhenStopped = true
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var intrinsicContentSize: CGSize { CGSize(width: width.constant, height: barHeight) }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds, in: self) }
        set { super.accessibilityFrame = newValue }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func apply(finished: Bool, sending: Bool, canSend: Bool, category: UIContentSizeCategory) {
        let send = String(localized: .AlfonsoShare.shareSend), done = String(localized: .AlfonsoShare.doneCommand)
        let title = finished ? done : send
        // The system toolbar caps title growth separately from the picker text.
        let font = PaperText.font(min(21, PaperText.font(.body, category: category).pointSize), weight: .semibold)
        let titleWidth = [send, done].map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let scale = max(1, traitCollection.displayScale)
        let buttonWidth = ceil(titleWidth * scale) / scale + 12
        if buttonWidth != width.constant {
            width.constant = buttonWidth
            invalidateIntrinsicContentSize()
        }
        titleLabel?.font = font
        if finished != wasFinished, window != nil {
            UIView.transition(with: self, duration: 0.16, options: [.transitionCrossDissolve, .curveEaseInOut]) {
                self.setTitle(title, for: .normal)
            }
        } else {
            setTitle(sending ? nil : title, for: .normal)
        }
        wasFinished = finished
        accessibilityLabel = title
        isEnabled = canSend || finished
        accessibilityTraits = isEnabled ? [.button] : [.button, .notEnabled]
        accessibilityValue = sending ? "1" : nil
        if sending {
            accessibilityTraits.insert(.updatesFrequently)
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }
}
