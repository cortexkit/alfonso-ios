import AuthenticationServices
import Observation
import UIKit

@MainActor
class PhoneSignInPage: MenuScrollPage {
    override var sides: CGFloat { PairingPaperMenu.inset }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 12 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = PairingPaperMenu.gap
        scroll.keyboardDismissMode = .interactive
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    func setPageBar(_ title: String, hasBack: Bool) {
        navigationItem.title = title
        setBar(title)
        if let bar = view.subviews.first(where: { $0 is PaperPageTopBar }) {
            bar.subviews.first { $0.accessibilityLabel == "Back" }?.isHidden = !hasBack
            for label in bar.subviews.compactMap({ $0 as? UILabel }) { label.accessibilityTraits = .header }
        }
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        guard let window = view.window, let end = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let keyboard = view.convert(window.convert(end, from: window.screen.coordinateSpace), from: window)
        let overlap = max(0, min(view.bounds.height, view.bounds.maxY - keyboard.minY))
        additionalSafeAreaInsets.bottom = overlap > 0 ? max(0, overlap - window.safeAreaInsets.bottom) : 0
        view.setNeedsLayout()
    }
}

final class PairingSignInController: PhoneSignInPage {
    private struct State: Equatable {
        let login: PairingLoginSection.State?
        let name: String
        let nameRejected: Bool
        let isContinuing: Bool
        let message: String?
        let removal: AccountDeletionGate.Removal?
        let appearance: UIUserInterfaceStyle
    }

    private let model: PairingFlowModel
    private let removals: AccountDeletionGate?
    /// Says that this phone was removed from its account. The stored copy goes
    /// with the first press on a way to sign in. This one stays until that
    /// attempt has ended, so that nothing moves under the finger.
    private var removal: AccountDeletionGate.Removal?
    private let section: PairingLoginSection?
    private let makePrompt: ((LoginMethod) -> LoginProviderPrompt)?
    private let openWeb: (URL) -> Void
    private var nameRejected = false

    init(model: PairingFlowModel, login: LoginModel?, removals: AccountDeletionGate? = nil,
         makePrompt: ((LoginMethod) -> LoginProviderPrompt)? = nil,
         openWeb: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.openWeb = openWeb
        self.model = model
        self.removals = removals
        removal = removals?.removalToShow
        self.makePrompt = makePrompt
        section = PairingLoginSection.firstUse(login: login, deviceName: { model.deviceName })
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setPageBar(section?.login.step == .done ? String(localized: .Pairing.phoneAdded) : String(localized: .Pairing.signInToCortexkit), hasBack: false)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: Self, _) in page.refresh() }
        observeStep()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Let UIKit finish appearing before adding the email page after a
        // preparing retry, or reconciling the stack after an interactive pop.
        Task { @MainActor [weak self] in self?.syncPages() }
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(State(login: section?.state, name: model.deviceName, nameRejected: nameRejected,
                              isContinuing: model.isEnrolling, message: model.enrollmentMessage, removal: removal,
                              appearance: traitCollection.userInterfaceStyle))
    }

    private func observeStep() {
        withObservationTracking {
            _ = section?.login.step
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observeStep()
                self?.syncPages()
            }
        }
    }

    private func syncPages() {
        guard let section, !section.login.showsApprovalWait, let navigation = navigationController,
              navigation.viewControllers.first === self else { return }
        if let transition = navigation.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
               Task { @MainActor in self?.syncPages() }
           }) { return }

        let step = section.login.step
        if step == .methods, removal != nil, removals?.removalToShow == nil {
            removal = nil
            refresh()
        }
        let current = navigation.viewControllers.dropFirst().compactMap { $0 as? PhoneSignInStepController }
        let pages: [PhoneSignInStepController.Kind] = switch step {
        case .email: [.email]
        case .code(let address): section.login.opensSecondAccount ? [.code(address)] : [.email, .code(address)]
        case .enrolling: section.login.enrollmentIsFromEmail ? [.email, .progress] : [.progress]
        case .addressHasAccount(let refused): [.addressHasAccount(refused, title: String(localized: .Pairing.signInToCortexkit))]
        case .methods: current.first?.kind == .rename ? [.rename] : []
        case .done, .provider: []
        case .accountPreparing, .waitingForApproval: []
        }
        setPageBar(step == .done ? String(localized: .Pairing.phoneAdded) : String(localized: .Pairing.signInToCortexkit), hasBack: false)
        guard current.map(\.kind) != pages else { return }
        let next = pages.map { kind in current.first { $0.kind == kind } ?? makePage(kind, section: section) }
        // Model-driven changes (including the move to progress) do not pop
        // an attempt. Only a removal initiated by navigation sends Back.
        for page in current where !next.contains(where: { $0 === page }) { page.didPopStep = nil }
        navigation.setViewControllers([self] + next.map { $0 as UIViewController }, animated: false)
    }

    private func makePage(_ kind: PhoneSignInStepController.Kind, section: PairingLoginSection) -> PhoneSignInStepController {
        let page = PhoneSignInStepController(kind: kind, section: section, deviceName: model.deviceName) { [weak self] name in
            self?.model.deviceName = name
            self?.nameRejected = false
        }
        page.start = { [weak self, weak page] method, secondAccount in
            guard let self, let page else { return }
            start(method, from: page, secondAccount: secondAccount)
        }
        page.didPopStep = { [weak self, weak section] step in
            guard let self, let section, navigationController?.viewControllers.first === self,
                  !section.login.showsApprovalWait else { return }
            section.handleNavigation(.popped(step))
        }
        return page
    }

    private func rename() {
        guard let section, let navigation = navigationController, navigation.canOpenPairingRoute(from: self),
              section.login.canChooseMethod else { return }
        navigation.pushViewController(makePage(.rename, section: section), animated: true)
    }

    /// `page` is the one the person pressed on: this one, or the page above it
    /// that names the ways an account has.
    private func start(_ method: LoginMethod, from page: UIViewController, secondAccount: Bool = false) {
        guard let section, let navigation = navigationController, navigation.canOpenPairingRoute(from: page),
              section.login.canChooseMethod else { return }
        guard !phoneSignInName(model.deviceName).isEmpty else {
            nameRejected = true
            refresh()
            return
        }
        removals?.forgetShownRemoval()
        if method == .email {
            if secondAccount { section.sendCode(secondAccount: true) }
            else { section.login.chooseEmail() }
            return
        }
        // Moving forward on the same stack, or presenting a system prompt,
        // leaves this controller as the owner until the attempt ends.
        section.startProvider(method, from: self, secondAccount: secondAccount, makePrompt: makePrompt) { [weak self, weak navigation] in
            guard let self, let navigation else { return false }
            return navigation.viewControllers.first === self && navigation.viewIfLoaded?.window != nil && !navigation.isBeingDismissed
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = PairingPaperMenu(width: width, category: category)
        guard let section else { return [] }
        if section.login.step == .done {
            let name = section.login.deviceName.isEmpty ? model.deviceName : section.login.deviceName
            var boxes = [menu.card([menu.status(String(localized: .Pairing.phoneOnAccount(phone: name)), symbol: "checkmark.circle.fill",
                                                color: PaperPalette.moss, textColor: PaperPalette.ink)])]
            let warnings = section.notificationWarningRows(menu)
            if !warnings.isEmpty { boxes.append(menu.card(warnings)) }
            if let message = model.enrollmentMessage {
                boxes.append(menu.card([menu.status(message, symbol: "exclamationmark.triangle", color: PaperPalette.brick)]))
            }
            if model.isEnrolling { return boxes + [MenuBox.spinner(category: category).inset(top: 10, width: width, centered: true)] }
            return menu.advance(boxes, String(localized: .Pairing.continueToPairing), enabled: !section.state.isBusy) { [weak model, weak section] in
                guard section?.login.step == .done else { return }
                Task { await model?.signInContinue() }
            }
        }

        let methods = section.login.availability.methods
        let hasAlternatives = methods.contains { $0 != .email }
        var boxes: [MenuBox] = []
        if let removal {
            boxes.append(menu.row(menu.body(RemovedPhonePresentation.card(removal))).card(.lost))
        }
        if hasAlternatives {
            boxes.append(menu.body(String(localized: .Pairing.signInSameWay), width: width))
        }
        let name = String(localized: .Pairing.thisPhone(phone: model.deviceName))
        let chevron = menu.chevron()
        boxes.append(menu.card([menu.row(menu.trailing(menu.body(name, width: menu.inner - chevron.size.width - 8), chevron))
            .action(name, enabled: section.state.canChooseMethod) { [weak self] in self?.rename() }]))
        boxes += PhoneSignInMethodButton.list(section, menu: menu, dark: traitCollection.userInterfaceStyle == .dark) { [weak self] in
            guard let self else { return }
            start($0, from: self)
        }
        // Below the buttons, so that nothing moves under the finger.
        var notices = section.phoneNoticeRows(menu)
        if nameRejected {
            notices.append(menu.status(PairingFlowModel.deviceNameRequiredMessage,
                                       symbol: "exclamationmark.triangle", color: PaperPalette.brick))
        }
        if !notices.isEmpty { boxes.append(menu.card(notices, retainRows: true)) }
        let introduction = String(localized: .Pairing.newToCortexkit)
        boxes.append(menu.footnote(methods.contains(.passkey)
            ? introduction + " " + String(localized: .Pairing.newWithPasskey) : introduction))
        boxes.append(legalLinks(menu, width: width))
        return boxes
    }

    /// A first sign-in creates an account, so both pages are in reach before it.
    private func legalLinks(_ menu: PairingPaperMenu, width: CGFloat) -> MenuBox {
        let links = [(String(localized: .Pairing.legalPrivacy), SettingsPage.privacyPolicy), (String(localized: .Pairing.legalTerms), SettingsPage.terms)].map { title, page in
            menu.link(title) { [openWeb] in openWeb(page) }
        }
        let fits = links.reduce(0) { $0 + $1.size.width } <= width
        return fits ? .line(links, gap: 0) : .column(links, gap: 0, width: width)
    }
}

class ReturningSignInController: PhoneSignInPage {
    private struct State: Equatable {
        let login: PairingLoginSection.State
        let appearance: UIUserInterfaceStyle
        let attached: Bool
    }

    private let section: PairingLoginSection
    private let deviceName: String
    private let makePrompt: ((LoginMethod) -> LoginProviderPrompt)?
    private let lifetime: DiagnosticsRepairSignInLifetime
    private var releaseAttempt: (() -> Void)?
    private weak var originatingStack: UINavigationController?
    private weak var approval: JoiningApprovalScreen?
    private var openedApproval = false
    private var sceneState: UIScene.ActivationState

    init(login: LoginModel, lifetime: DiagnosticsRepairSignInLifetime? = nil, sceneState: UIScene.ActivationState,
         makePrompt: ((LoginMethod) -> LoginProviderPrompt)? = nil, onBack: @escaping () -> Void) {
        let deviceName = UIDevice.current.name
        section = PairingLoginSection(login: login, recovery: .reopenDiagnostics, deviceName: { deviceName })
        self.deviceName = deviceName
        self.lifetime = lifetime ?? .live(section, deviceName: deviceName)
        self.sceneState = sceneState
        self.makePrompt = makePrompt
        super.init()
        close = onBack
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard releaseAttempt == nil, let navigation = navigationController else { return }
        originatingStack = navigation
        releaseAttempt = lifetime.attach { [weak self] in self?.ownsPresentation == true }
        if releaseAttempt == nil { originatingStack = nil }
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
        onDiagnosticsDismissal(transitionCoordinator) { [weak self] in
            // UIKit can also say "moving" while it opens several pages above this
            // one, which stays in the stack and keeps its sign-in.
            guard let self, isBeingDismissed || navigationController?.isBeingDismissed != false
                || originatingStack?.viewControllers.contains(where: { $0 === self }) != true else { return }
            endPresentation()
        }
    }

    private var ownsPresentation: Bool {
        guard let navigation = originatingStack else { return false }
        // UIKit can drop a page from the stack before the reader cancels a Back swipe.
        if transitionCoordinator?.initiallyInteractive == true
            || navigation.transitionCoordinator?.initiallyInteractive == true { return true }
        return navigation.viewControllers.contains { $0 === self }
            && navigation.viewIfLoaded?.window != nil && !navigation.isBeingDismissed
    }

    func endPresentation() {
        originatingStack = nil
        let release = releaseAttempt
        releaseAttempt = nil
        release?()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { endPresentation() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setPageBar(String(localized: .Pairing.signInAgain), hasBack: true)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: Self, _) in page.refresh() }
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(sceneActivationChanged), name: UIScene.didActivateNotification, object: nil)
        notifications.addObserver(self, selector: #selector(sceneActivationChanged), name: UIScene.willDeactivateNotification, object: nil)
        observeStep()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor [weak self] in self?.syncPages() }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        approval?.setSceneActive(state == .foregroundActive)
    }

    @objc private func sceneActivationChanged(_ notification: Notification) {
        guard let scene = originatingStack?.viewIfLoaded?.window?.windowScene,
              (notification.object as? UIScene) === scene else { return }
        setSceneState(notification.name == UIScene.didActivateNotification ? .foregroundActive : .foregroundInactive)
    }

    private func returnToDiagnostics() {
        guard ownsPresentation, let navigation = originatingStack,
              let diagnostics = navigation.viewControllers.last(where: { $0 is ConnectionSettingsView }),
              navigation.transitionCoordinator == nil else { return }
        endPresentation()
        navigation.popToViewController(diagnostics, animated: true)
    }

    private func observeStep() {
        withObservationTracking {
            _ = section.login.step
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observeStep()
                self?.syncPages()
            }
        }
    }

    private func syncPages() {
        guard ownsPresentation, let navigation = originatingStack,
              let index = navigation.viewControllers.firstIndex(where: { $0 === self }) else { return }
        if let transition = navigation.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
               Task { @MainActor in self?.syncPages() }
           }) { return }

        let suffix = navigation.viewControllers.dropFirst(index + 1)
        let current = suffix.compactMap { $0 as? PhoneSignInStepController }
        guard current.count == suffix.count else { return }
        let login = section.login
        if !login.showsApprovalWait {
            openedApproval = false
            if let approval, approval.presentingViewController != nil, !approval.isBeingDismissed {
                approval.dismiss(animated: true) { [weak self] in self?.syncPages() }
                return
            }
        }

        let pages: [PhoneSignInStepController.Kind] = switch login.step {
        case .email: [.email]
        case .code(let address): login.opensSecondAccount ? [.code(address)] : [.email, .code(address)]
        case .enrolling: login.enrollmentIsFromEmail ? [.email, .progress] : [.progress]
        case .addressHasAccount(let refused): [.addressHasAccount(refused, title: String(localized: .Pairing.signInAgain))]
        case .done: [.result]
        case .methods, .provider, .accountPreparing, .waitingForApproval: []
        }
        if current.map(\.kind) != pages {
            let next = pages.map { kind in current.first { $0.kind == kind } ?? makePage(kind) }
            // Replacing a model step isn't a Back action, even when it removes a page.
            for page in current where !next.contains(where: { $0 === page }) { page.didPopStep = nil }
            navigation.setViewControllers(Array(navigation.viewControllers.prefix(index + 1)) + next, animated: false)
        }
        if login.showsApprovalWait && !openedApproval { showApproval() }
    }

    private func makePage(_ kind: PhoneSignInStepController.Kind) -> PhoneSignInStepController {
        let page = PhoneSignInStepController(kind: kind, section: section, deviceName: deviceName) { _ in }
        page.start = { [weak self, weak page] method, secondAccount in
            guard let self, let page else { return }
            start(method, from: page, secondAccount: secondAccount)
        }
        page.didPopStep = { [weak self] step in
            guard let self, ownsPresentation else { return }
            section.handleNavigation(.popped(step))
        }
        if kind == .result {
            // A one-page swipe would return to sign-in choices, not Diagnostics.
            page.isModalInPresentation = true
            page.close = { [weak self] in self?.returnToDiagnostics() }
        }
        return page
    }

    private func showApproval() {
        guard ownsPresentation, originatingStack?.canOpenPairingRoute(from: self) == true,
              section.login.showsApprovalWait else { return }
        let wait = JoiningApprovalScreen(login: section.login, accountRecovery: .reopenDiagnostics)
        wait.modalPresentationStyle = .pageSheet
        wait.sheetPresentationController?.prefersGrabberVisible = true
        wait.setSceneActive(sceneState == .foregroundActive)
        openedApproval = true
        approval = wait
        present(wait, animated: true)
    }

    /// `page` is the one the person pressed on: this one, or the page above it
    /// that names the ways an account has.
    private func start(_ method: LoginMethod, from page: UIViewController, secondAccount: Bool = false) {
        guard ownsPresentation, originatingStack?.canOpenPairingRoute(from: page) == true else { return }
        if method == .email {
            if secondAccount { section.sendCode(secondAccount: true) }
            else { section.login.chooseEmail() }
        } else {
            section.startProvider(method, from: self, secondAccount: secondAccount, makePrompt: makePrompt) { [weak self] in
                self?.ownsPresentation == true
            }
        }
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(State(login: section.state, appearance: traitCollection.userInterfaceStyle,
                              attached: releaseAttempt != nil))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = PairingPaperMenu(width: width, category: category)
        let login = section.login
        guard releaseAttempt != nil else { return [menu.body(String(localized: .Pairing.signInUnavailable), width: width)] }
        // The warning is about an earlier sign-in, so it stands there before anybody presses anything.
        var introduction = [menu.body(String(localized: .Pairing.signInLinkedAccount), width: width)]
        let warning = section.notificationWarningRows(menu)
        if !warning.isEmpty { introduction.append(menu.card(warning)) }
        let rows = section.phoneNoticeRows(menu)
        let notices = rows.isEmpty ? [] : [menu.card(rows, retainRows: true)]
        if login.showsApprovalWait {
            return menu.advance(introduction + notices, String(localized: .Pairing.showRequest)) { [weak self] in self?.showApproval() }
        }
        let buttons = PhoneSignInMethodButton.list(section, menu: menu, dark: traitCollection.userInterfaceStyle == .dark) { [weak self] in
            guard let self else { return }
            start($0, from: self)
        }
        // Below the buttons, so that nothing moves under the finger.
        return introduction + buttons + notices
    }
}

private func phoneSignInName(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
}

@MainActor
private final class PhoneSignInStepController: PhoneSignInPage {
    enum Kind: Equatable {
        case rename, email, code(String), progress, result
        /// Titled like the list of ways, which Back leads to.
        case addressHasAccount(LoginModel.RefusedSignIn, title: String)

        var title: String {
            switch self {
            case .rename: String(localized: .Pairing.nameTitle)
            case .email: String(localized: .Pairing.signInWithEmail)
            case .code: String(localized: .Pairing.checkYourEmail)
            case .progress: String(localized: .Pairing.signingIn)
            case .result: String(localized: .Pairing.phoneAdded)
            case .addressHasAccount(_, let title): title
            }
        }

        var step: LoginModel.Step? {
            switch self {
            case .rename, .result: nil
            case .email: .email
            case .code(let address): .code(email: address)
            case .progress: .enrolling
            case .addressHasAccount(let refused, _): .addressHasAccount(refused)
            }
        }
    }

    private struct State: Equatable {
        let login: PairingLoginSection.State
        let validCode: Bool
        let nameRejected: Bool
        let canGoBack: Bool
        let appearance: UIUserInterfaceStyle
    }

    let kind: Kind
    /// Begins a way of signing in, or a second account with it.
    var start: ((LoginMethod, _ secondAccount: Bool) -> Void)?
    var didPopStep: ((LoginModel.Step) -> Void)?
    private let section: PairingLoginSection
    private let saveName: (String) -> Void
    private let deviceName: String
    private var draftName: String
    private var nameRejected = false
    private var canGoBack: Bool { kind != .progress || section.login.canPopEnrollmentProgress }

    init(kind: Kind, section: PairingLoginSection, deviceName: String, saveName: @escaping (String) -> Void) {
        self.kind = kind
        self.section = section
        self.deviceName = deviceName
        self.draftName = deviceName
        self.saveName = saveName
        super.init()
        close = { [weak self] in self?.goBack() }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setPageBar(kind.title, hasBack: canGoBack)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: Self, _) in page.refresh() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isMovingFromParent else { return }
        if let transitionCoordinator, transitionCoordinator.isInteractive {
            transitionCoordinator.notifyWhenInteractionChanges { [weak self] context in
                if !context.isCancelled { self?.reportPop() }
            }
        } else {
            reportPop()
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { reportPop() }
    }

    private func reportPop() {
        guard let step = kind.step, let didPopStep else { return }
        self.didPopStep = nil
        didPopStep(step)
    }

    private func goBack() {
        guard canGoBack, let navigation = navigationController, navigation.canOpenPairingRoute(from: self) else { return }
        reportPop()
        view.endEditing(true)
        navigation.popViewController(animated: true)
    }

    private var validCode: Bool {
        let code = section.login.code.trimmingCharacters(in: .whitespaces)
        return code.count == 8 && code.allSatisfy(\.isNumber)
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(State(login: section.state,
                              validCode: kind != .progress && validCode, nameRejected: nameRejected, canGoBack: canGoBack,
                              appearance: traitCollection.userInterfaceStyle))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = PairingPaperMenu(width: width, category: category)
        setPageBar(kind.title, hasBack: canGoBack)
        switch kind {
        case .rename:
            var boxes = [menu.body(String(localized: .Pairing.deviceNameNote), width: width),
                         menu.card([PairingTextEntry.box(.deviceName, menu: menu, value: { [weak self] in self?.draftName ?? "" }) {
                             [weak self] in self?.draftName = $0
                         }], retainRows: true)]
            if nameRejected {
                boxes.append(menu.card([menu.status(PairingFlowModel.deviceNameRequiredMessage,
                                                    symbol: "exclamationmark.triangle", color: PaperPalette.brick)]))
            }
            return menu.advance(boxes, String(localized: .Pairing.doneCommand)) { [weak self] in
                guard let self else { return }
                let name = phoneSignInName(draftName)
                guard !name.isEmpty else {
                    nameRejected = true
                    refresh()
                    return
                }
                saveName(name)
                goBack()
            }
        case .email:
            // Editing the address invalidates the code, not the field being edited.
            let field = PairingTextEntry.box(.email, menu: menu, enabled: section.login.canEditEmail,
                                             value: { [weak section] in section?.login.email ?? "" }) {
                [weak section] in section?.login.editEmail($0)
            }
            var boxes = [menu.body(String(localized: .Pairing.enterAddress), width: width), menu.card([field], retainRows: true)]
            if section.recovery == .gear, section.login.availability.methods.contains(where: { $0 != .email }) {
                boxes.append(menu.footnote(String(localized: .Pairing.otherWayNote)))
            }
            return menu.advance(boxes + noticeBoxes(menu), String(localized: .Pairing.emailCode), enabled: section.login.canEditEmail) { [weak self] in
                guard let self, navigationController?.topViewController === self else { return }
                view.endEditing(true)
                section.sendCode()
            }
        case .code(let address):
            let field = PairingTextEntry.box(.code, menu: menu, version: section.login.codeFieldVersion,
                                             value: { [weak section] in section?.login.code ?? "" }) {
                [weak section] in section?.login.code = $0
            }
            return menu.advance([menu.body(String(localized: .Pairing.enterCode(address: address)), width: width),
                                 menu.card([field], retainRows: true)] + noticeBoxes(menu),
                                String(localized: .Pairing.signIn), enabled: validCode && !section.state.isBusy) { [weak self] in
                guard let self, navigationController?.topViewController === self else { return }
                let name = section.recovery == .gear ? phoneSignInName(deviceName) : deviceName
                guard section.recovery != .gear || !name.isEmpty else {
                    nameRejected = true
                    refresh()
                    return
                }
                view.endEditing(true)
                section.verifyCode(deviceName: name)
            }
        case .progress:
            return [menu.card([menu.row(menu.working(String(localized: .Pairing.addingPhone)))])]
        case .result:
            var boxes = [menu.card([menu.status(String(localized: .Pairing.phoneOnAccount(phone: deviceName)), symbol: "checkmark.circle.fill",
                                                color: PaperPalette.moss, textColor: PaperPalette.ink)])]
            let notices = section.phoneNoticeRows(menu)
            if !notices.isEmpty { boxes.append(menu.card(notices, retainRows: true)) }
            let warning = section.notificationWarningRows(menu)
            if !warning.isEmpty { boxes.append(menu.card(warning)) }
            return menu.advance(boxes, String(localized: .Pairing.doneCommand)) { [weak self] in self?.close?() }
        case .addressHasAccount(let refused, _):
            let canChoose = section.state.canChooseMethod
            var boxes = [menu.body(refused.refusal.sentence, width: width)]
            let ways = PhoneSignInMethodButton.boxes(for: refused.refusal, offered: section.login.availability, menu: menu,
                dark: traitCollection.userInterfaceStyle == .dark, enabled: canChoose) { [weak self] in self?.start?($0, false) }
            boxes += ways.enumerated().map { index, button in index == 0 ? button.inset(top: 10) : button }
            if refused.offersSecondAccount {
                boxes.append(menu.link(String(localized: .Pairing.secondAccountAnyway), enabled: canChoose) { [weak self] in
                    self?.start?(refused.method, true)
                }.inset(top: 10))
            }
            return boxes
        }
    }

    private func noticeBoxes(_ menu: PairingPaperMenu) -> [MenuBox] {
        var rows = section.phoneNoticeRows(menu)
        if nameRejected {
            rows.append(menu.status(PairingFlowModel.deviceNameRequiredMessage, symbol: "exclamationmark.triangle", color: PaperPalette.brick))
        }
        return rows.isEmpty ? [] : [menu.card(rows, retainRows: true)]
    }
}

@MainActor
private final class FocusableAppleSignInButton: ASAuthorizationAppleIDButton {
    override var canBecomeFocused: Bool { isEnabled }
}

@MainActor
private final class FocusablePhoneSignInButton: UIButton {
    override var canBecomeFocused: Bool { isEnabled }
}

/// Holds a sign-in button while its attempt runs, and tells VoiceOver so in
/// the button's place.
@MainActor
private final class PhoneSignInWorkingButton: UIView {
    private let button: UIView

    init(_ button: UIView) {
        self.button = button
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
        addSubview(button)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
    }
}

@MainActor
enum PhoneSignInMethodButton {
    /// One button for each way that this phone offers. The way whose attempt is
    /// under way shows that in its own button, and none of them moves.
    static func list(_ section: PairingLoginSection, menu: PairingPaperMenu, dark: Bool,
                     action: @escaping (LoginMethod) -> Void) -> [MenuBox] {
        let state = section.state
        let working: LoginMethod? = if case .provider(let method) = state.step { method } else { nil }
        return section.login.availability.methods.enumerated().map { index, method in
            let button = box(method, menu: menu, dark: dark, enabled: state.canChooseMethod, isWorking: method == working) { action(method) }
            return index == 0 ? button.inset(top: 10) : button
        }
    }

    /// One button for each way that the account knows and this phone offers.
    static func boxes(for refusal: PhoneLogin.AddressHasAccount, offered: LoginAvailability, menu: PairingPaperMenu, dark: Bool,
                      enabled: Bool, working: LoginMethod? = nil, action: @escaping (LoginMethod) -> Void) -> [MenuBox] {
        boxes(refusal.methods.filter(offered.methods.contains), menu: menu, dark: dark, enabled: enabled, working: working, action: action)
    }

    static func boxes(_ methods: [LoginMethod], menu: PairingPaperMenu, dark: Bool, enabled: Bool, working: LoginMethod? = nil,
                      action: @escaping (LoginMethod) -> Void) -> [MenuBox] {
        methods.map { method in
            box(method, menu: menu, dark: dark, enabled: enabled, isWorking: method == working) { action(method) }
        }
    }

    static func box(_ method: LoginMethod, menu: PairingPaperMenu, dark: Bool, enabled: Bool,
                    isWorking: Bool = false, action: @escaping () -> Void) -> MenuBox {
        let providerSize = CGSize(width: menu.width, height: 44)
        switch method {
        case .apple:
            return MenuBox(size: providerSize) {
                let button = FocusableAppleSignInButton(type: .signIn, style: dark ? .white : .black)
                button.cornerRadius = providerSize.height / 2
                return configure(button, method, title: String(localized: .Pairing.signInApple), ink: dark ? .black : .white, enabled: enabled,
                                 isWorking: isWorking, action: action)
            }
        case .google:
            return MenuBox(size: providerSize) {
                let button = FocusablePhoneSignInButton(type: .custom)
                button.setImage(googleArtwork(size: providerSize, dark: dark), for: .normal)
                return configure(button, method, title: String(localized: .Pairing.signInGoogleButton), enabled: enabled, isWorking: isWorking, action: action)
            }
        case .github, .passkey, .email:
            return localButton(method, menu: menu, dark: dark, enabled: enabled, isWorking: isWorking, action: action)
        }
    }

    private static func localButton(_ method: LoginMethod, menu: PairingPaperMenu, dark: Bool, enabled: Bool,
                                    isWorking: Bool, action: @escaping () -> Void) -> MenuBox {
        let title: String
        let image: UIImage?
        switch method {
        case .github:
            title = String(localized: .Pairing.signInGithubButton)
            image = UIImage(named: dark ? "PhoneSignInGitHubWhite" : "PhoneSignInGitHubBlack").map { mark in
                let size = CGSize(width: 20, height: 20 * mark.size.height / mark.size.width)
                return UIGraphicsImageRenderer(size: size).image { _ in mark.draw(in: CGRect(origin: .zero, size: size)) }
                    .withRenderingMode(.alwaysOriginal)
            }
        case .passkey:
            title = String(localized: .Pairing.usePasskey)
            image = UIImage(systemName: "person.badge.key.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        case .email:
            title = String(localized: .Pairing.signInWithEmail)
            image = UIImage(systemName: "envelope.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        case .apple, .google:
            preconditionFailure("Use the provider’s artwork for Apple and Google")
        }
        let style = PaperButton.Style(kind: .quiet)
        let font = PaperButton.font(menu.category, style: style)
        let available = max(1, menu.width - 2 * style.horizontal - (image?.size.width ?? 0) - 8)
        let height = max(44, max(PaperText.size(title, font: font, width: available).height, image?.size.height ?? 0) + 2 * style.vertical)
        return MenuBox(size: CGSize(width: menu.width, height: height)) {
            var configuration = UIButton.Configuration.plain()
            var label = AttributedString(title)
            label.font = font
            // UIKit's own gray for a disabled button would come on top of
            // the fading that all five buttons share.
            label.foregroundColor = PaperPalette.ink
            configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in PaperPalette.ink }
            configuration.attributedTitle = label
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.titleAlignment = .center
            configuration.image = image
            configuration.imagePadding = 8
            configuration.contentInsets = NSDirectionalEdgeInsets(top: style.vertical, leading: style.horizontal,
                                                                      bottom: style.vertical, trailing: style.horizontal)
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = PaperPalette.ink
            configuration.background.backgroundColor = PaperPalette.card
            configuration.background.strokeWidth = 1
            configuration.background.strokeColor = PaperPalette.inkFaint.withAlphaComponent(0.6)
            return configure(FocusablePhoneSignInButton(configuration: configuration), method, title: title, enabled: enabled,
                             isWorking: isWorking, action: action)
        }
    }

    private static func configure(_ button: UIControl, _ method: LoginMethod, title: String, ink: UIColor = PaperPalette.ink,
                                  enabled: Bool, isWorking: Bool, action: @escaping () -> Void) -> UIView {
        button.isAccessibilityElement = true
        button.accessibilityLabel = title
        button.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        // The button at work keeps its full color, which a disabled one loses.
        button.isEnabled = enabled || isWorking
        button.alpha = enabled || isWorking ? 1 : 0.4
        if isWorking {
            button.isUserInteractionEnabled = false
            addSpinner(to: button, color: ink)
            // Apple's button speaks its own words whatever label it's given.
            button.accessibilityElementsHidden = true
            let spoken = PhoneSignInWorkingButton(button)
            spoken.accessibilityLabel = method.signingIn
            return spoken
        }
        // A focused button fires its primary action when activated from a keyboard.
        button.addAction(UIAction { [weak button] _ in
            guard button?.isEnabled == true else { return }
            action()
        }, for: [.touchUpInside, .primaryActionTriggered])
        return button
    }

    /// The spinner stands at the end of the button: Apple's and Google's marks
    /// may not be covered or replaced, and the words stay where they are.
    private static func addSpinner(to button: UIView, color: UIColor) {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = color
        spinner.isUserInteractionEnabled = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        button.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -16),
        ])
    }

    private static func googleArtwork(size: CGSize, dark: Bool) -> UIImage? {
        guard let art = UIImage(named: dark ? "PhoneSignInGoogleDark" : "PhoneSignInGoogleLight") else { return nil }
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            (dark ? UIColor(red: 19/255, green: 19/255, blue: 20/255, alpha: 1) : UIColor.white).setFill()
            path.fill()
            (dark ? UIColor(red: 142/255, green: 145/255, blue: 143/255, alpha: 1)
                  : UIColor(red: 116/255, green: 119/255, blue: 117/255, alpha: 1)).setStroke()
            path.lineWidth = 2
            path.addClip()
            path.stroke()
            // Extend only the pill’s blank sides. Draw the approved lettering
            // and mark at their original point size, without stretching them.
            let x = (size.width - art.size.width) / 2
            renderer.cgContext.clip(to: CGRect(x: x + 13, y: 6, width: art.size.width - 26, height: 32))
            art.draw(at: CGPoint(x: x, y: 0))
        }.withRenderingMode(.alwaysOriginal)
    }
}
