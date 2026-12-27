import Observation
import UIKit

/// The form owns its fields until it closes. The model owns validation,
/// sealing, which bytes can be retried, and when the draft is wiped.
final class SecretEntryScreen: UIViewController, UIAdaptivePresentationControllerDelegate, GuardedPageDismissal {
    enum Shield { case followsScene, never, always }

    private typealias Palette = AgentPagePalette.UIColors
    private typealias FieldID = SecretEntryLayout.FieldID
    private let model: SecretEntryModel
    private let shield: Shield
    private let onStored: () -> Void
    private let bar = UIView()
    private let scroll = UIScrollView()
    private let form = UIView()
    private let cover = UIView()
    private var fields: [FieldID: SecretTextField] = [:]
    private var bindings: [FieldID: (String) -> Void] = [:]
    /// What happens when the person leaves a field.
    private var leaving: [FieldID: () -> Void] = [:]
    private var decoration: [UIView] = []
    private weak var focusedField: UITextField?
    private var fingerprint: String?
    private var fingerprintRead: Task<Void, Never>?
    private var sceneActive = false
    private var previousLayout: LayoutKey?
    private var state: State?
    private lazy var unsaved = UnsavedForm(self) { [weak self] in self?.model.holdsInput == true }
    private(set) var snapshotsApplied = 0
    private(set) var viewsConfigured = 0

    private struct State: Equatable {
        let kind: SecretEntryModel.Kind
        let place: SecretEntryModel.LocationChoice
        let hosts: [UUID]
        let sites: [UUID]
        let errors: [SecretEntryModel.Field: String]
        let unsupportedAddress: String?
        let phase: SecretEntryModel.Phase
        let pending: Bool
        let hold: RemotePairingVaultHold?
    }
    private struct LayoutKey: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let state: State?
        let fingerprint: String?
    }

    init(model: SecretEntryModel, shield: Shield = .followsScene, onStored: @escaping () -> Void = {}) {
        self.model = model
        self.shield = shield
        self.onStored = onStored
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.paper
        view.addSubview(bar)
        view.addSubview(scroll)
        scroll.addSubview(form)
        view.addSubview(cover)
        view.accessibilityElements = [bar, scroll]
        view.accessibilityViewIsModal = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        cover.backgroundColor = Palette.paper
        cover.isOpaque = true
        cover.accessibilityElementsHidden = true
        updateShield()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardMoved), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Not again once `UnsavedForm` listens for swipes: it is the sheet's delegate then, and passes the calls on to this page.
        if presentationController?.delegate == nil { presentationController?.delegate = self }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        sceneActive = view.window?.windowScene?.activationState == .foregroundActive
        updateShield()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update(busy: model.isBusy)
        readFingerprintIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        fingerprintRead?.cancel()
        fingerprintRead = nil
        model.wipeSecret()
        clearSecureControls()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let category = traitCollection.preferredContentSizeCategory
        let width = max(1, safe.width - 36)
        let key = LayoutKey(width: width, category: category, state: state, fingerprint: fingerprint)
        let barHeight: CGFloat
        if key != previousLayout {
            previousLayout = key
            barHeight = mountBar(width: width, category: category)
            let plan = SecretEntryLayout(model: model, width: width, category: category, fingerprint: fingerprint,
                                        store: { [weak self] in self?.store() }).form()
            mount(plan, category: category)
        } else { barHeight = bar.bounds.height }
        bar.frame = CGRect(x: safe.minX + 18, y: safe.minY + 18, width: width, height: barHeight)
        let top = bar.frame.maxY + 8
        scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: top, width: safe.width, height: max(0, view.bounds.maxY - top)))
        cover.frame = scroll.frame
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        let covered = keyboardTop > 0 ? max(0, view.bounds.maxY - keyboardTop) : 0
        let bottom = max(view.safeAreaInsets.bottom, covered)
        if scroll.contentInset.bottom != bottom {
            scroll.contentInset.bottom = bottom
            scroll.verticalScrollIndicatorInsets.bottom = bottom
            revealFocusedField()
        }
    }

    private func observe() {
        let next = withObservationTracking {
            State(kind: model.kind, place: model.locationChoice, hosts: model.additionalHosts.map(\.id),
                  sites: model.additionalSites.map(\.id), errors: model.errors,
                  unsupportedAddress: model.unsupportedAddress, phase: model.phase,
                  pending: model.pending != nil, hold: model.vaultHold)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard state != next else { return }
        if state?.hold != next.hold {
            fingerprintRead?.cancel()
            fingerprintRead = nil
            fingerprint = nil
        }
        state = next
        unsaved.update(busy: model.isBusy)
        scroll.isScrollEnabled = !model.isBusy
        view.setNeedsLayout()
        readFingerprintIfNeeded()
    }

    private func readFingerprintIfNeeded() {
        guard view.window != nil, model.vaultHold != nil, fingerprint == nil, fingerprintRead == nil else { return }
        fingerprintRead = Task { [weak self] in
            let value = await QRPairingModel.phoneFingerprint()
            guard !Task.isCancelled, let self else { return }
            fingerprint = value
            view.setNeedsLayout()
        }
    }

    private func mountBar(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        bar.subviews.forEach { $0.removeFromSuperview() }
        let style = SecretLayout(category: category)
        let cancel = style.text(String(localized: .Secrets.cancel), .action, Palette.inkSoft, width: width / 2)
            .inset(top: 8, bottom: 8).secretAction(String(localized: .Secrets.cancel), enabled: !model.isBusy) { [weak self] in self?.cancel() }
        let commit = style.button(model.pending != nil ? String(localized: .Secrets.tryAgain) : String(localized: .Secrets.secretStore), .primary,
                                  width: width / 2, compact: true,
                                  enabled: !model.isBusy && (model.pending != nil || model.unsupportedAddress == nil)) { [weak self] in self?.store() }
        let height = max(cancel.size.height, commit.size.height)
        let controls = MenuBox.positioned([(cancel, CGPoint(x: 0, y: (height - cancel.size.height) / 2)),
            (commit, CGPoint(x: width - commit.size.width, y: (height - commit.size.height) / 2))], width: width, height: height)
        let content = controls.make()
        content.frame = CGRect(origin: .zero, size: controls.size)
        bar.addSubview(content)
        return height
    }

    private func mount(_ plan: SecretEntryLayout.Piece, category: UIContentSizeCategory) {
        // Binding edits never replace a field. Structural changes retain inputs
        // directly under the same parent so unrelated edits cannot drop focus.
        decoration.forEach { $0.removeFromSuperview() }
        decoration.removeAll(keepingCapacity: true)
        var order: [UIView] = []
        var used: Set<FieldID> = []
        for piece in plan.parts {
            switch piece.content {
            case let .view(box, isDecoration):
                let view = box.make()
                view.frame = piece.frame
                if isDecoration { view.isUserInteractionEnabled = false; view.accessibilityElementsHidden = true }
                else { order.append(view) }
                form.addSubview(view)
                decoration.append(view)
                viewsConfigured += 1
            case let .field(description):
                let input = field(for: description)
                used.insert(description.id)
                if description.secure && model.pending != nil {
                    // A sealed pending deposit must not leave a second copy in UIKit.
                    input.text = ""
                } else if !input.isFirstResponder || description.secure && model.phase != .editing {
                    let value = description.read()
                    if input.text != value { input.text = value }
                }
                let font = SecretTypography.field.font(category)
                if input.font != font { input.font = font }
                input.isEnabled = !model.areFieldsFrozen
                input.frame = piece.frame
                order.append(input)
            }
        }
        for id in Set(fields.keys).subtracting(used) {
            if let input = fields.removeValue(forKey: id) {
                if input.isSecureTextEntry { input.text = "" }
                input.removeFromSuperview()
            }
            bindings[id] = nil
            leaving[id] = nil
        }
        for field in fields.values { form.bringSubviewToFront(field) }
        form.accessibilityElements = order
        form.frame = CGRect(x: 18, y: 6, width: plan.size.width, height: plan.size.height)
        scroll.contentSize = CGSize(width: plan.size.width + 36, height: plan.size.height + 46)
        snapshotsApplied += 1
    }

    private func field(for description: SecretEntryLayout.Field) -> SecretTextField {
        let id = description.id
        bindings[id] = description.write
        leaving[id] = description.leave
        if let field = fields[id], field.placeholder == description.prompt { return field }
        if let old = fields.removeValue(forKey: id) { old.removeFromSuperview() }
        let field = SecretTextField(prompt: description.prompt, secure: description.secure, form: true, contentType: description.contentType)
        field.addAction(UIAction { [weak self, weak field] _ in
            guard let field, let self, !model.areFieldsFrozen else { return }
            bindings[id]?(field.text ?? "")
            unsaved.update(busy: model.isBusy)
        }, for: .editingChanged)
        field.addAction(UIAction { [weak self, weak field] _ in
            self?.focusedField = field
            self?.revealFocusedField()
        }, for: .editingDidBegin)
        field.addAction(UIAction { [weak self] _ in self?.leaving[id]?() }, for: .editingDidEnd)
        form.addSubview(field)
        fields[id] = field
        viewsConfigured += 1
        return field
    }

    private func store() {
        guard !model.isBusy else { return }
        Task { [weak self] in
            guard let self else { return }
            if await model.store() {
                clearSecureControls()
                onStored()
                dismiss(animated: true)
            }
        }
    }

    /// The secret is wiped as soon as the form has gone (`viewDidDisappear`).
    private func cancel() { unsaved.close() }

    func attemptedGuardedDismissal() { cancel() }

    private func clearSecureControls() {
        for field in fields.values where field.isSecureTextEntry { field.text = "" }
    }

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool { !model.isBusy }

    override func accessibilityPerformEscape() -> Bool {
        guard !model.isBusy else { return false }
        cancel()
        return true
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let scene = view.window?.windowScene, notification.object as? UIScene === scene else { return }
        sceneActive = true
        updateShield()
    }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        guard let scene = view.window?.windowScene, notification.object as? UIScene === scene else { return }
        sceneActive = false
        updateShield()
    }

    private func updateShield() {
        let shielded = switch shield {
        case .followsScene: !sceneActive
        case .always: true
        case .never: false
        }
        // Cover the pixels and hide accessibility separately. Do not hide or
        // detach the field itself: it must keep focus across an interruption.
        cover.isHidden = !shielded
        scroll.accessibilityElementsHidden = shielded
    }

    @objc private func keyboardMoved() { view.setNeedsLayout() }

    private func revealFocusedField() {
        guard let field = focusedField, field.isFirstResponder else { return }
        scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -16), animated: false)
    }
}
