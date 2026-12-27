import UIKit

func appBuildPresentation(infoDictionary: [String: Any]) -> String {
    guard let version = infoDictionary["CFBundleShortVersionString"] as? String,
          !version.isEmpty,
          let build = infoDictionary["CFBundleVersion"] as? String,
          !build.isEmpty
    else { return String(localized: .Diagnostics.buildUnknown) }
    return "Alfonso \(version) (\(build))"
}

/// Root of Diagnostics on both navigation stacks.
@MainActor
final class ConnectionSettingsView: MenuScrollPage {
    private struct Rows: Equatable {
        let overview: MenuRenderToken
        let appleAccountCheck: AppleAccountCheckModel.State?
        let appleSignInComparison: AppleSignInComparison.State?
    }

    private static let doneCategory: UIContentSizeCategory = .large
    private let isPushed: Bool
    private let overview: DiagnosticsOverview
    private let appleAccountCheck: AppleAccountCheckModel?
    private let injectedAppleSignInComparison: AppleSignInComparison?
    private let appleSignInVisibility: DiagnosticsVisibility?
    private let makeLiveAppleSignInComparison: AppleSignInComparison.LiveFactory?
    private var liveAppleSignInComparison: AppleSignInComparison?
    private var comparisonLookup: Task<Void, Never>?
    private var appleSignInComparison: AppleSignInComparison? {
        injectedAppleSignInComparison ?? liveAppleSignInComparison
    }
    private var comparisonPageVisible = false
    private weak var appleSignInAlert: UIAlertController?
    private var sceneState: UIScene.ActivationState
    private weak var paperBar: PaperPageTopBar?
    private var doneButton: PaperButton?

    init(overview: DiagnosticsOverview, isPushed: Bool, sceneState: UIScene.ActivationState,
         appleAccountCheck: AppleAccountCheckModel? = nil,
         appleSignInComparison: AppleSignInComparison? = nil, appleSignInVisibility: DiagnosticsVisibility? = nil,
         makeLiveAppleSignInComparison: AppleSignInComparison.LiveFactory? = nil,
         close: @escaping () -> Void) {
        self.overview = overview
        self.isPushed = isPushed
        self.sceneState = sceneState
        self.appleAccountCheck = appleAccountCheck
        self.injectedAppleSignInComparison = appleSignInComparison
        self.appleSignInVisibility = appleSignInVisibility
        self.makeLiveAppleSignInComparison = makeLiveAppleSignInComparison
        super.init()
        appleAccountCheck?.onChange = { [weak self] in self?.refresh() }
        appleSignInComparison?.onChange = { [weak self] in self?.refresh() }
        self.close = close
        navigationItem.title = String(localized: .Diagnostics.setDiagnostics)
    }

    required init?(coder: NSCoder) { nil }

    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func scrollFrame(in content: CGRect) -> CGRect {
        let width = min(content.width, 640)
        return CGRect(x: content.midX - width / 2, y: content.minY, width: width, height: content.height)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 0
        setBar(String(localized: .Diagnostics.setDiagnostics))
        paperBar = view.subviews.compactMap { $0 as? PaperPageTopBar }.first
        if !isPushed { configureSheetBar() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        overview.appear()
        comparisonPageVisible = true
        if isPushed, injectedAppleSignInComparison != nil { appleSignInVisibility?.refreshForAppleSignInComparison() }
        lookUpLiveAppleSignInComparison()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        comparisonPageVisible = false
        comparisonLookup?.cancel()
        comparisonLookup = nil
        clearAppleSignInComparison()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        overview.disappear()
        appleAccountCheck?.clear()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutDoneButton()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        let becameActive = state == .foregroundActive && sceneState != .foregroundActive
        sceneState = state
        if state == .background || state == .unattached { clearAppleSignInComparison() }
        if becameActive { appleSignInComparison?.sceneDidBecomeActive() }
        if becameActive { overview.returnToForeground() }
    }

    private var showsAppleSignInComparison: Bool {
        guard isPushed else { return false }
        if injectedAppleSignInComparison != nil { return appleSignInVisibility?.isEligible == true }
        return liveAppleSignInComparison != nil
    }

    private func lookUpLiveAppleSignInComparison() {
        guard isPushed, comparisonPageVisible, appleSignInComparison == nil, comparisonLookup == nil,
              let makeLiveAppleSignInComparison else { return }
        comparisonLookup = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let comparison = await makeLiveAppleSignInComparison()
            guard !Task.isCancelled, let self, comparisonPageVisible else { return }
            comparisonLookup = nil
            liveAppleSignInComparison = comparison
            comparison?.onChange = { [weak self] in self?.refresh() }
            refresh()
        }
    }

    private func comparisonScene(anchor: UIWindow) -> UIScene.ActivationState? {
        guard showsAppleSignInComparison, comparisonPageVisible, viewIfLoaded?.window === anchor else { return nil }
        return sceneState
    }

    private var appleChecksBusy: Bool {
        appleAccountCheck?.state == .checking || appleSignInComparison?.state.isBusy == true
    }

    private func confirmAppleSignInComparison() {
        guard !appleChecksBusy, let window = view.window, comparisonScene(anchor: window) == .foregroundActive,
              presentedViewController == nil, appleSignInComparison?.beginConfirmation() == true else { return }
        let alert = UIAlertController(title: AppleSignInComparison.confirmationTitle,
                                      message: AppleSignInComparison.confirmationMessage, preferredStyle: .alert)
        let cancel = UIAlertAction(title: String(localized: .Diagnostics.cancel), style: .cancel) { [weak self, weak alert] _ in
            if let alert { self?.respondToAppleSignInAlert(alert, run: false) }
        }
        alert.addAction(cancel)
        alert.addAction(UIAlertAction(title: String(localized: .Diagnostics.appleCheckRun), style: .default) { [weak self, weak alert] _ in
            if let alert { self?.respondToAppleSignInAlert(alert, run: true) }
        })
        alert.preferredAction = cancel
        appleSignInAlert = alert
        present(alert, animated: true)
    }

    func respondToAppleSignInAlert(_ alert: UIAlertController, run: Bool) {
        guard appleSignInAlert === alert else { return }
        appleSignInAlert = nil
        if run, let window = view.window {
            appleSignInComparison?.runConfirmed(anchor: window) { [weak self, weak window] in
                guard let window else { return nil }
                return self?.comparisonScene(anchor: window)
            }
        } else {
            appleSignInComparison?.clear()
        }
    }

    private func clearAppleSignInComparison() {
        let alert = appleSignInAlert
        appleSignInAlert = nil
        appleSignInComparison?.clear()
        alert?.dismiss(animated: false)
    }

    private func configureSheetBar() {
        guard let paperBar else { return }
        paperBar.backIsHidden = true
        paperBar.subviews.compactMap { $0 as? UILabel }.first?.accessibilityTraits = .header
        let done = PaperButton(String(localized: .Diagnostics.diagnosticsDone)) { [weak self] in self?.close?() }
        // Keep the capsule on one line in the fixed-height navigation bar, like its title.
        done.traitOverrides.preferredContentSizeCategory = Self.doneCategory
        doneButton = done
        paperBar.addSubview(done)
        // VoiceOver reads the content before the title and Done in a presented sheet.
        view.accessibilityElements = [scroll, paperBar]
        paperBar.accessibilityElements = paperBar.subviews.compactMap { $0 as? UILabel as Any } + [done]
    }

    private func layoutDoneButton() {
        guard let paperBar, let doneButton else { return }
        let size = PaperButton.size(for: doneButton.title, width: 88, category: Self.doneCategory)
        let width = max(PaperPageTopBar.buttonSide, size.width)
        let height = max(PaperPageTopBar.buttonSide, size.height)
        doneButton.frame = CGRect(x: paperBar.bounds.width - 16 - width,
                                  y: 4 + (PaperPageTopBar.buttonSide - height) / 2,
                                  width: width, height: height)
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(Rows(overview: overview.renderToken(), appleAccountCheck: appleAccountCheck?.state,
                             appleSignInComparison: showsAppleSignInComparison ? appleSignInComparison?.state : nil))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let rows = overview.render(width: width, category: category)
        guard let appleAccountCheck else { return rows }
        let menu = DiagnosticsMenu(width: width, category: category)
        var check = [menu.action(AppleAccountCheck.actionTitle, enabled: !appleChecksBusy) { [weak self] in
            guard let self, !appleChecksBusy, let window = view.window else { return }
            self.appleAccountCheck?.check(anchor: window)
        }]
        check += appleAccountCheck.lines.map { menu.value($0, tone: appleAccountCheck.state == .refused ? .warning : .neutral) }
        if showsAppleSignInComparison, let appleSignInComparison {
            check.append(menu.action(AppleSignInComparison.actionTitle, enabled: !appleChecksBusy) { [weak self] in
                self?.confirmAppleSignInComparison()
            })
            if let line = appleSignInComparison.state.line {
                check.append(menu.value(line, tone: appleSignInComparison.state == .matched ? .neutral : .warning))
            }
        }
        return rows + menu.section(AppleAccountCheck.title, check)
    }
}

/// A presented connection-settings sheet owns its navigation stack; a pushed page uses the root stack.
@MainActor
final class ConnectionSettingsContainer: UINavigationController {
    private let factory: DiagnosticsPageFactory
    private var sceneState: UIScene.ActivationState

    init(factory: DiagnosticsPageFactory, sceneState: UIScene.ActivationState,
         close: (() -> Void)? = nil) {
        self.factory = factory
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
        let page = factory.makeOverview(sceneState: sceneState, isPushed: false,
            onNavigate: { [weak self] in self?.open($0) }, onBack: { [weak self] in
                if let close { close() } else { self?.dismiss(animated: true) }
            })
        setViewControllers([page], animated: false)
        modalPresentationStyle = .pageSheet
    }

    required init?(coder: NSCoder) { nil }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        (viewControllers.first as? ConnectionSettingsView)?.setSceneState(state)
        for case let page as DiagnosticsRepairExplanationPage in viewControllers { page.setSceneState(state) }
        for case let page as ReturningSignInController in viewControllers { page.setSceneState(state) }
    }

    private func open(_ route: DiagnosticsRoute) {
        guard transitionCoordinator == nil,
              let page = factory.makePage(for: route, onNavigate: { [weak self] in self?.open($0) },
                                          onBack: { [weak self] in self?.back() }, sceneState: sceneState) else { return }
        pushViewController(page, animated: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isBeingDismissed else { return }
        onDiagnosticsDismissal(transitionCoordinator) { [weak self] in
            guard let self else { return }
            for case let page as ReturningSignInController in viewControllers { page.endPresentation() }
        }
    }

    private func back() {
        guard transitionCoordinator == nil, viewControllers.count > 1 else { return }
        popViewController(animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setNavigationBarHidden(true, animated: false)
        for gesture in [interactivePopGestureRecognizer, interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
            gesture.delegate = EdgeSwipeBackDelegate.shared
            gesture.isEnabled = true
        }
    }
}
