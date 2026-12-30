import Observation
import SignedKit
import UIKit

/// A replacement value stays in one secure control, covered when its scene stops being active.
final class KeyReplaceSheet: UIViewController, UIAdaptivePresentationControllerDelegate, GuardedPageDismissal {
    private typealias Palette = KeyEditDrawing.Palette
    private let visit: KeyEditVisit
    private let shield: SecretEntryScreen.Shield
    private let scroll = UIScrollView()
    private let content = UIView()
    private let cover = UIView()
    private let field: SecretTextField
    private var decoration: [UIView] = []
    private var sceneActive = false
    private var keyClears: Int
    private var fittedHeight: CGFloat
    private var lastLayout: Layout?
    private lazy var unsaved = UnsavedForm(self) { [weak self] in self?.visit.hasKeyInput == true }

    private struct Layout: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let page: KeyEditRules.Page
    }

    init(visit: KeyEditVisit, width: CGFloat, shield: SecretEntryScreen.Shield = .followsScene) {
        self.visit = visit
        self.shield = shield
        keyClears = visit.keyClears
        field = SecretTextField(prompt: PermissionSays(now: .now)(visit.page.newValue).text, secure: true, form: true)
        fittedHeight = 1
        super.init(nibName: nil, bundle: nil)
        fittedHeight = plan(width: max(1, width - 36), category: traitCollection.preferredContentSizeCategory).height
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.fittedHeight ?? 1 }])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.paper
        view.addSubview(scroll)
        scroll.addSubview(content)
        content.addSubview(field)
        view.addSubview(cover)
        view.accessibilityElements = [scroll]
        view.accessibilityViewIsModal = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        cover.backgroundColor = Palette.paper
        cover.isOpaque = true
        cover.accessibilityElementsHidden = true
        updateShield()
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            visit.changeKey(field.text ?? "")
            unsaved.update(busy: visit.page.replaceKey.underWay)
        }, for: .editingChanged)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardMoved), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if presentationController?.delegate == nil { presentationController?.delegate = self }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        sceneActive = view.window?.windowScene?.activationState == .foregroundActive
        updateShield()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update(busy: visit.page.replaceKey.underWay)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { closed() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { closed() }
    func attemptedGuardedDismissal() { unsaved.close() }

    override func accessibilityPerformEscape() -> Bool {
        guard !visit.page.replaceKey.underWay else { return false }
        attemptedGuardedDismissal()
        return true
    }

    private func closed() {
        field.text = ""
        if visit.page.replaceOpen && !visit.page.replaceKey.underWay { visit.closeReplace() }
    }

    private func observe() {
        withObservationTracking {
            if visit.keyClears != keyClears {
                keyClears = visit.keyClears
                field.text = ""
            }
            unsaved.update(busy: visit.page.replaceKey.underWay)
            if !visit.page.replaceOpen, presentingViewController != nil, !isBeingDismissed {
                dismiss(animated: true)
            } else {
                view.setNeedsLayout()
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let category = traitCollection.preferredContentSizeCategory
        let width = max(1, safe.width - 36)
        let layout = Layout(width: width, category: category, page: visit.page)
        if layout != lastLayout {
            lastLayout = layout
            let plan = plan(width: width, category: category)
            mount(plan, width: width, category: category)
            if fittedHeight != plan.height {
                fittedHeight = plan.height
                sheetPresentationController?.invalidateDetents()
            }
        }
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        let bottom = keyboardTop > 0 ? min(safe.maxY, keyboardTop) : safe.maxY
        scroll.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: max(0, bottom - safe.minY))
        cover.frame = view.bounds
        if field.isFirstResponder {
            scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -10), animated: false)
        }
    }

    private struct Plan {
        var boxes: [(MenuBox, CGFloat)] = []
        var field = CGRect.zero
        var height: CGFloat = 18

        mutating func add(_ box: MenuBox, gap: CGFloat = 10) {
            boxes.append((box, height))
            height += box.size.height + gap
        }
    }

    private func plan(width: CGFloat, category: UIContentSizeCategory) -> Plan {
        let page = visit.page
        let drawing = KeyEditDrawing(style: SecretLayout(category: category))
        let busy = page.replaceKey.underWay
        var plan = Plan()
        plan.add(drawing.line(page.replaceTitle, font: .cardTitle, color: Palette.ink, width: width, heading: true))
        plan.add(drawing.line(page.replacementGoes, font: .row, color: Palette.ink, width: width))
        let fieldHeight = max(46, ceil(SecretTypography.field.font(category).lineHeight) + 22)
        let background = MenuBox(size: CGSize(width: width, height: fieldHeight), make: UIView.init).card(.paper)
        plan.field = CGRect(x: 12, y: plan.height, width: max(1, width - 24), height: fieldHeight)
        plan.add(background)
        if let problem = page.keyProblem { plan.add(drawing.line(problem, color: Palette.brick, width: width)) }
        if let keeps = page.replacementKeeps {
            plan.add(drawing.line(keeps, font: .detail, color: Palette.ink, width: max(1, width - 24))
                .inset(x: 12, top: 10, bottom: 10, width: width).card(.paper))
        }
        for note in drawing.notes(page.replaceKey, width: width) { plan.add(note) }
        plan.add(drawing.button(page.labels.replaceKey, kind: .primary, width: width, fullWidth: true,
            enabled: page.replaceKey.blocked == nil, busy: busy, holdsMark: true) { [weak self] in
                self?.field.resignFirstResponder()
                self?.visit.press(.key)
            })
        plan.add(drawing.button(page.labels.cancel, kind: .secondary, width: width, fullWidth: true,
                                enabled: !busy) { [weak self] in self?.attemptedGuardedDismissal() })
        return plan
    }

    private func mount(_ plan: Plan, width: CGFloat, category: UIContentSizeCategory) {
        decoration.forEach { $0.removeFromSuperview() }
        decoration = []
        var order: [UIView] = []
        for (box, y) in plan.boxes {
            let node = box.make()
            node.frame = CGRect(x: 0, y: y, width: box.size.width, height: box.size.height)
            content.addSubview(node)
            decoration.append(node)
            if y == plan.field.minY {
                node.isUserInteractionEnabled = false
                node.accessibilityElementsHidden = true
                order.append(field)
            } else { order.append(node) }
        }
        let words = PermissionSays(now: .now)
        let label = words(visit.page.newValue)
        field.formLabel = label.text
        field.accessibilityLanguage = label.language
        field.accessibilityHint = visit.page.keyProblem.map { words($0).text }
        field.font = SecretTypography.field.font(category)
        field.isEnabled = visit.page.canType
        field.frame = plan.field
        content.bringSubviewToFront(field)
        content.accessibilityElements = order
        content.frame = CGRect(x: 18, y: 0, width: width, height: plan.height)
        scroll.contentSize = CGSize(width: width + 36, height: plan.height)
    }

    private func updateShield() {
        let hidden = switch shield {
        case .never: false
        case .always: true
        case .followsScene: !sceneActive
        }
        cover.isHidden = !hidden
        scroll.accessibilityElementsHidden = hidden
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

    @objc private func keyboardMoved() { view.setNeedsLayout() }
}
