import Observation
import SignedKit
import SubcFed
import UIKit

/// Native root surface: pairing gate, the one home navigation stack, root
/// sheets, and the toast layer above that stack but below presentations.
@MainActor
final class RootViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    struct PresenceLifecycle {
        let setSceneActive: @MainActor (AppEnvironment, Bool) -> Void
        let setLocked: @MainActor (AppEnvironment, Bool) -> Void
        let setCovered: @MainActor (AppEnvironment, Bool) -> Void

        init(
            setSceneActive: @escaping @MainActor (AppEnvironment, Bool) -> Void = { $0.presence.setSceneActive($1) },
            setLocked: @escaping @MainActor (AppEnvironment, Bool) -> Void = { $0.presence.setLocked($1) },
            setCovered: @escaping @MainActor (AppEnvironment, Bool) -> Void = { $0.presence.setCovered($1) }
        ) {
            self.setSceneActive = setSceneActive
            self.setLocked = setLocked
            self.setCovered = setCovered
        }

        static let live = Self()
        static let unavailable = Self(setSceneActive: { _, _ in }, setLocked: { _, _ in }, setCovered: { _, _ in })
    }

    enum Cover {
        case connectionSettings
        case addComputer
        case removeComputer
        case securityNotice
        case bell
    }

    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let pushReport: PushRegistrationReport
    private let pendingAgentCall: PendingLink<String>
    private let presenceLifecycle: PresenceLifecycle
    private let projectsPollSleep: (@MainActor (Duration) async -> Void)?
    private let homeCover = HomeCover()
    /// Verified waiting-confirmation taps for this scene's presence presenter,
    /// which is created with the root, before its view and router load.
    let confirmationTaps = PendingLink<ConfirmationTap>()

    private(set) var router: RootRouter!
    #if DEBUG
    // The scene delegate installs this controller directly. Tests wait for
    // UIKit to finish showing it before disconnecting the scene.
    private(set) var hasAppearedForTesting = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppearedForTesting = true
    }
    #endif
    private(set) var pairingModel: PairingFlowModel?
    private(set) var currentCover: Cover?
    private(set) var coverage = RootPresenceCoverage()
    private var sceneState: UIScene.ActivationState
    private var contentController: UIViewController?
    private var toastHost: ToastHostView?
    private var setupGear: SetupGear?
    private var approvalsBeforePairing: ApprovalsBeforePairing?
    private var homeClient: ObjectIdentifier?
    private var homeComputerClients: [ObjectIdentifier] = []
    private var homeHasComputers = false
    private var coverController: UIViewController?
    private var spinner: UIActivityIndicatorView?
    private var pairingTask: Task<Void, Never>?
    /// Runs while a phone that was removed from its account deletes what it
    /// holds of it.
    private var leaving: Task<Void, Never>?
    private var observesPairing = false
    private var observesBell = false
    private var dismissingCover = false
    private var dismissalCompletions: [() -> Void] = []
    /// Tries a cover again that nothing could present yet.
    private var coverRetry: Task<Void, Never>?
    private var pairingBatchPresentation: RootPairingBatchPresentation?
    private var pairingBatchLocked = false
    /// Somebody has scanned a new computer's code with the Camera app, and no page that opens the scanner stands yet.
    private var wantsScanner = false
    private let wayToLookAround: @MainActor () async -> (() -> Void)?
    private let answers: ProviderConsent?

    var showsFirstPage: Bool {
        (contentController as? PairingFlowController)?.route == .welcome && currentCover == nil
    }

    /// Whether this phone is on an account. The key is in the Keychain, which tests don't share with the app.
    var isOnAccount: () -> Bool = { DeviceTokenStore().load() != nil }

    #if DEBUG
    var diagnosticsFixture: DiagnosticsPageFactory?
    #endif

    init(
        environment: AppEnvironment,
        activity: UserActivityMonitor,
        sceneState: UIScene.ActivationState,
        pushReport: PushRegistrationReport = .shared,
        pendingAgentCall: PendingLink<String> = PendingLink(),
        presenceLifecycle: PresenceLifecycle = .live,
        projectsPollSleep: (@MainActor (Duration) async -> Void)? = nil,
        wayToLookAround: @escaping @MainActor () async -> (() -> Void)? = { nil },
        consent: ProviderConsent? = nil
    ) {
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        self.pushReport = pushReport
        self.pendingAgentCall = pendingAgentCall
        self.presenceLifecycle = environment.pages.account ? presenceLifecycle : .unavailable
        self.projectsPollSleep = projectsPollSleep
        self.wayToLookAround = wayToLookAround
        answers = consent
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("The root is constructed by its scene.") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: RootViewController, _) in
            self.view.setNeedsLayout()
        }
        router = RootRouter(
            environment: environment,
            activity: activity,
            sceneState: sceneState,
            pushReport: pushReport,
            pendingAgentCall: pendingAgentCall,
            homeCover: homeCover,
            projectsPollSleep: projectsPollSleep,
            confirmationTaps: confirmationTaps,
            catalogAccountID: environment.pages.account ? { RemotePairingScope.accountID(account: FedSettings.load()) } : { "" },
            onAddComputer: { [weak self] in self?.showAddComputer() },
            onRemoveComputer: { [weak self] target, didRemove in self?.offerComputerRemoval(target, didRemove: didRemove) },
            onUncoverHome: { [weak self] in self?.uncoverHome() },
            onRevealCallHome: { [weak self] in self?.dismissAllCovers() },
            onPresentSecurityNotice: { [weak self] in self?.showSecurityNotice() },
            isSecurityNoticePresented: { [weak self] in self?.currentCover == .securityNotice },
            onCoverageChanged: { [weak self] depth in
                self?.coverage.stackDepth = depth
                self?.updatePresenceCoverage()
            })
        #if DEBUG
        if let diagnosticsFixture { router.useDiagnosticsPagesForTesting(diagnosticsFixture) }
        #endif
        showSpinner()
        observeProtectedData()
        if environment.pages.account {
            environment.addComputers.openComputers = { [weak self] in self?.router.open(.computers) }
            environment.addComputers.openComputer = { [weak self] in self?.router.open(.computer(.computer(computerKey: $0))) }
            environment.addComputers.bringBack = { [weak self] driver in
                // Over anything else the bell has it.
                guard let self, sceneState == .foregroundActive, presentedViewController == nil else { return }
                AddComputerOpening(environment: environment, openRemoval: { [weak self] in self?.offerComputerRemoval($0, didRemove: {}) },
                                   olderScanner: { _ in }).present(driver, over: self)
            }
            environment.addComputers.openRemoval = { [weak self] in
                guard let self, sceneState == .foregroundActive, presentedViewController == nil else { return false }
                offerComputerRemoval($0, didRemove: {})
                return true
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(accountWasDeleted),
            name: AccountDeletionGate.didDelete, object: environment.deletionGate)
        startPairingBatchPresentation()
        presenceLifecycle.setSceneActive(environment, sceneState == .foregroundActive)
        if environment.deletionGate.isDeleted { showAccountDeleted() } else { startPairingGate() }
    }

    private func showSpinner() {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        self.spinner = spinner
    }

    /// `afterRemoval` says that the person has just removed the last computer.
    private func startPairingGate(afterRemoval: Bool = false) {
        pairingTask?.cancel()
        pairingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let paired = await environment.pairingStateStore.isPaired()
            guard !Task.isCancelled else { return }
            if paired {
                // A cold start has no pairing scan to ask for Local Network
                // access, and iOS blocks the first local dial until that
                // prompt was raised. Until one warm-up has finished on this
                // install, finish it before home starts polling the
                // computers. After that, home doesn't wait for it.
                let warmer = environment.localNetworkWarmer
                let warmedBefore = await warmer.hasFinishedBefore()
                if !warmedBefore { await warmer.warm() }
                guard !Task.isCancelled else { return }
                if consent?.isGiven(.words) == false { askWhereWordsGo() } else { showHome() }
                if warmedBefore { await warmer.warm() }
            } else {
                let login = environment.loginModel
                let returning = login?.hasPreviousEnrollment == true
                if returning { await login?.resumeBeforeFirstPairing() }
                guard !Task.isCancelled else { return }
                var model: PairingFlowModel?
                if afterRemoval, login?.step == .done {
                    // The page before this one says that the phone was added to
                    // the account. Someone who was using the app until now
                    // goes past it.
                    let signedIn = makePairingModel()
                    signedIn.continueFromWelcome()
                    await signedIn.signInContinue()
                    guard !Task.isCancelled else { return }
                    model = signedIn
                }
                // The sign-in page still has to say that the phone was removed.
                let signIn = returning || environment.deletionGate.removalToShow != nil
                let lookAround = !signIn && model == nil && login?.showsApprovalWait != true ? await wayToLookAround() : nil
                guard !Task.isCancelled else { return }
                showPairing(model, signIn: signIn, lookAround: lookAround)
            }
        }
    }

    private func makePairingModel() -> PairingFlowModel {
        PairingFlowModel(
            enrollmentService: environment.enrollmentService,
            localNetworkWarmer: environment.localNetworkWarmer,
            stateStore: environment.pairingStateStore,
            consent: consent)
    }

    /// What the person has agreed to, or nil in the demo and on fixtures, from
    /// which nothing reaches a provider.
    private var consent: ProviderConsent? {
        environment.pages.account && environment.loginModel != nil ? answers : nil
    }

    /// A phone that got its computers before the app asked shows the question
    /// once at each start until the person agrees. Nothing waits for the answer.
    private func askWhereWordsGo() {
        installContent(WhereWordsGoPage(agree: { [weak self] in
            self?.consent?.give(.words)
            self?.showHome()
        }, notNow: { [weak self] in self?.showHome() }))
    }

    private func showPairing(_ started: PairingFlowModel? = nil, signIn: Bool = false, lookAround: (() -> Void)? = nil) {
        guard !environment.deletionGate.isDeleted else { return }
        let model = started ?? makePairingModel()
        if started == nil, signIn || environment.loginModel?.showsApprovalWait == true {
            model.continueFromWelcome()
        }
        pairingModel = model
        let host = PairingFlowController(
            model: model,
            environment: environment,
            sceneState: sceneState,
            openDiagnostics: { [weak self] in self?.showConnectionSettings() }, lookAround: lookAround,
            removeComputer: { [weak self] target, didRemove in self?.offerComputerRemoval(target, didRemove: didRemove) })
        installContent(host)
        let gear = SetupGear { [weak self] in self?.openSettingsBeforePairing() }
        setupGear = gear
        view.addSubview(gear)
        view.accessibilityElements = [host.view as UIView, gear]
        view.setNeedsLayout()
        observePairingState(model)
        openWantedScanner()
        guard environment.pages.account else { return }
        let approvals = ApprovalsBeforePairing(work: .init(
            refresh: { [environment] in await environment.refreshDeviceApprovals() },
            waiting: { [environment] in environment.deviceApprovalScreen.pendingSubjects },
            takeTaps: { [pushReport] in pushReport.takeTaps() },
            canShow: { [weak self] in
                guard let self else { return false }
                return isOnAccount() && sceneState == .foregroundActive && contentController is PairingFlowController
                    && currentCover == nil && presentedViewController == nil && !pairingBatchLocked
            },
            show: { [weak self] opening in
                self?.environment.deviceApprovalScreen.model.pushOpening = opening
                self?.showSecurityNotice()
            }))
        approvalsBeforePairing = approvals
        approvals.start()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let gear = setupGear else { return }
        gear.frame = PaperPageTopBar.actionFrame(in: view.bounds.inset(by: view.safeAreaInsets),
                                                 rightToLeft: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }

    private func observePairingState(_ model: PairingFlowModel) {
        observesPairing = true
        withObservationTracking {
            _ = model.state
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.observesPairing else { return }
                if model.state == .paired {
                    self.observesPairing = false
                    self.showHome()
                } else {
                    self.observePairingState(model)
                }
            }
        }
    }

    private func showHome() {
        guard !environment.deletionGate.isDeleted, contentController !== router.navigation else { return }
        pairingModel = nil
        observesPairing = false
        router.startHome()
        installContent(router.navigation)
        installToast()
        observeBellPresentation()
        updateHostedSceneState(in: router.navigation)
        observeHomeClient()
        openWantedScanner()
    }

    private func installToast() {
        toastHost?.removeFromSuperview()
        let host = ToastHostView(toasts: environment.toasts, onOpen: { [weak self] route in
                guard let self else { return }
                router.links.ask.value = NotificationTapRouting(claim: .ask(route.ask.requestID))
                uncoverHome()
            })
        toastHost = host
        host.frame = view.bounds
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host)
    }

    private func observeHomeClient() {
        let (client, computers) = withObservationTracking {
            (ObjectIdentifier(environment.managementClient as AnyObject),
             environment.computerClients.map { ObjectIdentifier($0.client) } + [ObjectIdentifier(environment.connections.accountVisit)])
        } onChange: { [weak self] in
            Task { @MainActor in self?.replaceHomeAfterTransition() }
        }
        let hadComputers = homeHasComputers
        homeHasComputers = !environment.computerClients.isEmpty
        if hadComputers, !homeHasComputers {
            leaveHomeWithoutComputer()
            return
        }
        defer { homeClient = client; homeComputerClients = computers }
        guard let homeClient, homeClient != client || homeComputerClients != computers else { return }
        router.replaceHome()
        installToast()
        if homeClient != client { replaceClientBoundCover() }
    }

    /// The last computer was removed. Without one the app has only sample data
    /// for the home screen, so home closes before it can read any, and the app
    /// goes on as at a launch without a computer.
    private func leaveHomeWithoutComputer() {
        homeClient = nil
        observesBell = false
        environment.toasts.dismiss()
        // Keep the removal result available to read even when the last pairing closes home.
        if currentCover != .removeComputer || !(presentedViewController is RemoveComputerSheet) {
            dismissCurrentCover(animated: false)
            if presentedViewController != nil { dismiss(animated: false) }
        }
        router.stop()
        removeContent()
        showSpinner()
        startPairingGate(afterRemoval: true)
    }

    private func replaceHomeAfterTransition() {
        guard !environment.deletionGate.isDeleted, homeClient != nil else { return }
        if let transition = router.navigation.transitionCoordinator ?? coverController?.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
               Task { @MainActor in self?.replaceHomeAfterTransition() }
           }) { return }
        observeHomeClient()
    }

    private func installContent(_ controller: UIViewController) {
        removeContent()
        contentController = controller
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
    }

    private func removeContent() {
        spinner?.removeFromSuperview()
        spinner = nil
        toastHost?.removeFromSuperview()
        toastHost = nil
        setupGear?.removeFromSuperview()
        setupGear = nil
        approvalsBeforePairing?.stop()
        approvalsBeforePairing = nil
        view.accessibilityElements = nil
        if let old = contentController {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        contentController = nil
    }

    @objc nonisolated private func accountWasDeleted() {
        Task { @MainActor [weak self] in self?.showAccountDeleted() }
    }

    private func showAccountDeleted() {
        guard environment.deletionGate.isDeleted, !(contentController is AccountDeletedPage), leaving == nil else { return }
        pairingTask?.cancel()
        pairingModel = nil
        observesPairing = false
        observesBell = false
        homeClient = nil
        pairingBatchPresentation?.stop()
        pairingBatchPresentation = nil
        environment.pairingBatches.setForeground(false)
        environment.pairingBatches.setPeers([])
        environment.toasts.dismiss()
        dismissCurrentCover(animated: false)
        if presentedViewController != nil { dismiss(animated: false) }
        router.stop()
        if environment.deletionGate.reason?.isRemoval == true {
            leaveRemovedAccount()
            return
        }
        let page = AccountDeletedPage { [weak self] in
            guard let self else { return }
            try await environment.signInAfterAccountDeletion()
            showPairing(signIn: true)
            startPairingBatchPresentation()
        }
        installContent(page)
        Task { [environment] in await environment.quiesceDeletedAccount() }
    }

    /// A phone that its account removed goes on to the sign-in page by itself.
    /// Only if it can't delete everything does a page stay, to try again.
    private func leaveRemovedAccount() {
        removeContent()
        showSpinner()
        leaving = Task { [weak self, environment] in
            let left: Bool
            do {
                try await environment.leaveRemovedAccount()
                left = true
            } catch { left = false }
            guard let self else { return }
            leaving = nil
            guard !Task.isCancelled else { return }
            if left { showSignInAfterRemoval() } else { showRemovalFailed() }
        }
    }

    private func showSignInAfterRemoval() {
        showPairing(signIn: true)
        startPairingBatchPresentation()
    }

    private func showRemovalFailed() {
        installContent(AccountDeletedPage(words: environment.deletionGate.reason == .newPhone ? .newPhone : .removed) { [weak self] in
            guard let self else { return }
            try await environment.leaveRemovedAccount()
            showSignInAfterRemoval()
        })
    }

    private func observeBellPresentation() {
        guard !observesBell else { return }
        observesBell = true
        let attention = router.attentionList
        withObservationTracking({
            _ = (attention.isPresented, attention.openings)
        }, onChange: { [weak self, weak attention] in
            Task { @MainActor in
                guard let self, let attention, self.observesBell else { return }
                self.observesBell = false
                if attention.isPresented {
                    self.showBell()
                } else if self.currentCover == .bell {
                    self.dismissCurrentCover()
                }
                self.observeBellPresentation()
            }
        })
        if attention.isPresented { showBell() }
    }

    /// The gear above the setup pages. Without an account there's nothing to set, so it leads to Diagnostics alone.
    private func openSettingsBeforePairing() {
        guard isOnAccount() else { return showConnectionSettings() }
        let sheet = router.makeSettingsSheet()
        sheet.didClose = { [weak self] in
            Task { @MainActor in self?.finishDismissalIfDetached() }
        }
        presentCover(.connectionSettings, controller: sheet)
    }

    func showConnectionSettings() {
        let host = ConnectionSettingsContainer(
            factory: router.diagnosticsPages, sceneState: sceneState,
            close: { [weak self] in self?.dismissCurrentCover() })
        presentCover(.connectionSettings, controller: host)
    }

    func showAddComputer(scanning: Bool = false) {
        guard environment.pages.account else { return }
        if scanning, currentCover == .addComputer, let open = coverController as? AddComputerSheet {
            open.openScanner()
            return
        }
        let host = AddComputerSheet(environment: environment, close: { [weak self] in self?.dismissCurrentCover() },
            removeComputer: { [weak self] target, didRemove in self?.offerComputerRemoval(target, didRemove: didRemove) },
            openComputer: { [weak self] key in
                self?.dismissCurrentCover()
                self?.router.open(.computer(.computer(computerKey: key)))
            })
        if scanning { host.openScanner() }
        presentCover(.addComputer, controller: host, animated: !scanning)
    }

    /// Opens the scanner on the page that can add a computer: over the home screen, or in the first-run pages after the sign-in.
    func openScanner() {
        guard environment.pages.account else { return }
        wantsScanner = true
        openWantedScanner()
    }

    private func openWantedScanner() {
        guard wantsScanner, let contentController else { return }
        if let setup = contentController as? PairingFlowController {
            wantsScanner = false
            setup.openScanner()
        } else if contentController === router.navigation {
            wantsScanner = false
            showAddComputer(scanning: true)
        }
    }

    private func offerComputerRemoval(_ target: RemoveComputerTarget, didRemove: @escaping () -> Void) {
        let client = AccountClient()
        guard currentCover != .removeComputer, RemoveComputerOffer.allowed(in: environment, client: client),
              let scope = client.removalScope else { return }
        let environment = environment
        Task { [weak self] in
            let stores = client.removalOfferStores
            var removedFromList: Set<String> = []
            let approvals = environment.deviceApprovals
            let work = RemoveComputerVisit.Work(hasKey: approvals.hasActionKey,
                request: { await client.removeOther($0, body: $1, scope: scope) },
                check: { DeviceOwnerCheck.passcodeIsSet() ? .once(reason: DeviceApprovalPromptReason.removeComputer($0.name)) : nil },
                makeKey: { check, again in
                    guard client.removalScope == scope else { return .refused }
                    return await approvals.keyForRemoval(check: check, again: again)
                }, sign: { challenge, target, check in
                    guard client.removalScope == scope else { return .refused }
                    return await approvals.signRemoval(challenge, target: target.id, name: target.name, account: scope.account, check: check)
                }, removed: { entry in
                    guard client.removalScope == scope else { return [] }
                    if entry.id == target.id { didRemove() }
                    if PairedComputerList.load().contains(where: { $0.id == entry.id }) {
                        await environment.removePairedComputer(key: entry.id)
                    }
                    guard client.removalScope == scope else { return [] }
                    removedFromList.insert(entry.id)
                    // The account may be busy telling the other devices, and without this list the page can't name what is left.
                    for pause in [Duration.seconds(1), .seconds(4), .zero] {
                        let rows = try? await FedManagementClient.accountDevices(
                            account: FedSettings.load(preferences: stores.sharedPreferences), link: environment.linkForPairing())
                        guard client.removalScope == scope else { return [] }
                        if let rows { return rows.filter { !removedFromList.contains($0.x25519PubkeyHex) } }
                        try? await Task.sleep(for: pause)
                    }
                    return []
                })
            @MainActor func open(_ target: RemoveComputerTarget, nameForPage: String? = nil) async -> RemoveComputerVisit? {
                let losses = await environment.accountLosses(computer: target.id)
                guard client.removalScope == scope else { return nil }
                let keys = PairedComputerList.load().map(\.id)
                let fleet = stores.agentFleet.load(computerKeys: keys)
                let fonsos = fleet?.rows.compactMap { row -> String? in
                    guard let index = fleet?.holders[row.agentId], keys.indices.contains(index), keys[index] == target.id else { return nil }
                    return row.displayName
                } ?? []
                let computers = environment.computerClients.map {
                    SecretHomeComputer(key: $0.computer.id, name: $0.computer.name, client: $0.client)
                }
                let vault = stores.removedComputerKeyLists.map { lists in
                    RemoveComputerVisit.VaultWork(lists: lists, findHome: { removing in
                        await SecretCopiesVault.findHome(in: computers, main: computers.first?.key, removing: removing)
                    }, register: { await ElicitationStore.deviceSecretSession($0).prepare() }, isCurrent: { client.removalScope == scope }, isPaired: { key in
                        PairedComputerList.load().contains { $0.id == key }
                    })
                }
                return try? RemoveComputerVisit(target: target, nameForPage: nameForPage, fonsos: fonsos,
                    losses: RemovedPhonePresentation.lostLines(losses), work: work, vault: vault)
            }
            let originalName = PairedComputerList.load().first { $0.id == target.id }?.name ?? target.name
            guard let visit = await open(.init(id: target.id, name: originalName), nameForPage: target.name),
                  let self, currentCover != .removeComputer,
                  RemoveComputerOffer.allowed(in: environment, client: client) else { return }
            let sheet = RemoveComputerSheet(visit: visit, openEntry: { other in
                await open(.init(id: other.row.x25519PubkeyHex, name: other.row.name), nameForPage: other.name)
            }, canOpenKeys: { !environment.computerClients.isEmpty }, openKeys: { [weak self] in
                self?.router.open(.signIns)
            }, openKeyList: { [weak self] key in
                guard client.removalScope == scope else { return }
                self?.router.open(.removedComputerKeys(.init(computerKey: key)))
            })
            presentComputerRemoval(sheet)
        }
    }

    func presentComputerRemoval(_ sheet: RemoveComputerSheet) {
        sheet.didClose = { [weak self] in self?.finishDismissalIfDetached() }
        presentCover(.removeComputer, controller: sheet)
    }

    private func showBell() {
        guard router.home != nil else { return }
        let bell = makeBell()
        if let route = router.attentionList.initialRoute {
            router.attentionList.initialRoute = nil
            bell.open(route, animated: false)
        }
        presentCover(.bell, controller: bell)
    }

    private func makeBell() -> AttentionSheetController {
        let bell = AttentionSheetController(
            model: router.attentionList,
            environment: environment,
            activity: activity,
            sceneState: sceneState, openHire: router.hiringOpener(), router: router)
        // A sheet under the bell takes the bell with it when it closes, and
        // UIKit doesn't tell the root. After this turn a planned dismissal has
        // run its own completion, and a replacement bell is in place.
        bell.didClose = { [weak self] in
            Task { @MainActor in self?.finishDismissalIfDetached() }
        }
        return bell
    }

    func showSecurityNotice() {
        guard currentCover != .securityNotice else { return }
        presentCover(.securityNotice, controller: makeSecurityNotice())
    }

    private func makeSecurityNotice() -> DeviceApprovalOpeningSheet {
        DeviceApprovalOpeningSheet(screen: environment.deviceApprovalScreen, client: environment.managementClient as AnyObject,
            close: { [weak self] in self?.dismissCurrentCover() })
    }

    private func replaceClientBoundCover() {
        finishDismissalIfDetached()
        if pairingBatchPresentation?.afterDismissal({ [weak self] in self?.replaceClientBoundCover() }) == true { return }
        // Bell and security belong to home. A transport change rebuilds the
        // controller, not the presentation request or its pending notice.
        guard let cover = currentCover, let old = coverController,
              let presenter = old.presentingViewController, !dismissingCover else { return }
        guard cover == .bell || cover == .securityNotice else { return }
        presenter.dismiss(animated: false) { [weak self, weak old] in
            guard let self, homeClient != nil, coverController === old, !dismissingCover else {
                self?.finishDismissalIfDetached()
                return
            }
            let replacement: UIViewController = cover == .bell ? makeBell() : makeSecurityNotice()
            coverController = replacement
            present(replacement, animated: false)
            replacement.presentationController?.delegate = self
        }
    }

    private func presentCover(_ cover: Cover, controller: UIViewController, animated: Bool = true) {
        guard !environment.deletionGate.isDeleted else { return }
        if let sheet = coverController as? RemoveComputerSheet, !sheet.canDismiss { return }
        coverRetry?.cancel()
        coverRetry = nil
        finishDismissalIfDetached()
        guard currentCover != cover else { return }
        if pairingBatchPresentation?.afterDismissal({ [weak self] in
            self?.presentCover(cover, controller: controller, animated: animated)
        }) == true { return }
        if currentCover != nil {
            dismissCurrentCover(animated: false) { [weak self] in
                self?.presentCover(cover, controller: controller, animated: animated)
            }
            return
        }
        if cover == .removeComputer, presentedViewController != nil {
            presentLater(cover, controller: controller, animated: animated)
            return
        }
        // A page can have a sheet of its own open, such as a chat's panel, when
        // a tapped alert asks for the bell. The root can't present then, and
        // the cover goes above that sheet.
        guard let presenter = presentedViewController == nil
            ? self : RootPairingBatchPresentation.topPresenter(from: self) else {
            presentLater(cover, controller: controller, animated: animated)
            return
        }
        currentCover = cover
        coverController = controller
        homeCover.isCovered = true
        if cover == .bell { router.attentionList.isPresented = true }
        presenter.present(controller, animated: animated) { [weak self] in
            guard let self, coverController === controller else { return }
            setCoverage(cover, true)
            (controller as? AddComputerSheet)?.openWantedScanner()
        }
        controller.presentationController?.delegate = self
    }

    /// Another sheet is still closing, or one is open that nothing may cover,
    /// such as the photo picker. UIKit doesn't report when that ends.
    private func presentLater(_ cover: Cover, controller: UIViewController, animated: Bool) {
        coverRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            coverRetry = nil
            guard cover != .bell || router.attentionList.isPresented else { return }
            presentCover(cover, controller: controller, animated: animated)
        }
    }

    private func dismissCurrentCover(animated: Bool = true, completion: (() -> Void)? = nil) {
        coverRetry?.cancel()
        coverRetry = nil
        finishDismissalIfDetached()
        if pairingBatchPresentation?.afterDismissal({ [weak self] in
            self?.dismissCurrentCover(animated: animated, completion: completion)
        }) == true { return }
        guard let cover = currentCover else {
            homeCover.isCovered = false
            completion?()
            return
        }
        guard !dismissingCover else {
            if let completion { dismissalCompletions.append(completion) }
            return
        }
        guard let controller = coverController, let presenter = controller.presentingViewController else {
            finishDismissal(of: cover)
            completion?()
            return
        }
        dismissingCover = true
        let closeCover = { [weak self] in
            presenter.dismiss(animated: animated) { [weak self] in
                // The same kind of cover may already be open again.
                if let self, coverController === controller { finishDismissal(of: cover) }
                completion?()
            }
        }
        // The full-screen scanner hid the sheet. Let UIKit finish returning
        // to it before the sheet starts its own disappearance.
        if let sheet = coverController as? AddComputerSheet,
           sheet.presentedViewController is QRPairingController {
            sheet.dismiss(animated: false, completion: closeCover)
        } else {
            closeCover()
        }
    }

    private func finishDismissalIfDetached() {
        // UIKit does not call the presentation delegate for programmatic dismissals.
        guard let cover = currentCover, let controller = coverController,
              controller.presentingViewController == nil, !controller.isBeingPresented else { return }
        finishDismissal(of: cover)
    }

    private func finishDismissal(of cover: Cover) {
        guard currentCover == cover else { return }
        setCoverage(cover, false)
        currentCover = nil
        coverController = nil
        dismissingCover = false
        homeCover.isCovered = false
        switch cover {
        case .bell:
            router.attentionList.isPresented = false
        case .securityNotice:
            environment.deviceApprovalScreen.model.pushOpening = nil
            environment.forgetEndedDeviceApprovals()
        case .connectionSettings, .addComputer, .removeComputer:
            break
        }
        let completions = dismissalCompletions
        dismissalCompletions.removeAll()
        for completion in completions { completion() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        (presentationController.presentedViewController as? RemoveComputerSheet)?.dismissedInteractively()
        if presentationController.presentedViewController === coverController, let cover = currentCover {
            finishDismissal(of: cover)
        }
    }

    private func setCoverage(_ cover: Cover, _ covered: Bool) {
        switch cover {
        case .connectionSettings: coverage.connectionSettings = covered
        case .addComputer: coverage.addComputer = covered
        case .removeComputer: coverage.otherRootSheet = covered
        case .securityNotice: coverage.securityNotice = covered
        case .bell: coverage.bell = covered
        }
        updatePresenceCoverage()
    }

    private func updatePresenceCoverage() {
        presenceLifecycle.setCovered(environment, coverage.isCovered)
    }

    private func uncoverHome() {
        environment.toasts.dismiss()
        switch currentCover {
        case .connectionSettings, .bell:
            dismissCurrentCover()
        case .addComputer, .removeComputer, .securityNotice, nil:
            break
        }
        router.attentionList.isPresented = false
        if currentCover == nil { homeCover.isCovered = false }
    }

    private func dismissAllCovers() {
        router.attentionList.isPresented = false
        if let sheet = coverController as? RemoveComputerSheet, !sheet.canDismiss { return }
        dismissCurrentCover()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        if state == .background {
            approvalsBeforePairing?.enteredBackground()
            if environment.pages.account { environment.addComputers.wentAway() }
        }
        updatePairingBatchScene()
        router?.setSceneState(state)
        if let contentController { updateHostedSceneState(in: contentController) }
        if let bell = coverController as? AttentionSheetController { bell.setSceneState(state) }
        if let diagnostics = coverController as? ConnectionSettingsContainer { diagnostics.setSceneState(state) }
        (coverController as? SettingsSheet)?.setSceneState(state)
        presenceLifecycle.setSceneActive(environment, state == .foregroundActive)
        if state == .foregroundActive, environment.pages.account { Task { [environment] in await environment.addComputers.cameToFront() } }
        // If the app ended in the middle of a round of updates, making the account's `ComputerVersions` lets the round go on, without its page.
        if state == .foregroundActive { Task { [environment, router] in _ = await environment.computerVersions(for: router.computersList) } }
    }

    private func updateHostedSceneState(in controller: UIViewController) {
        (controller as? PairingFlowController)?.setSceneState(sceneState)
        (controller as? ElicitationScreen)?.setSceneState(sceneState)
        for child in controller.children { updateHostedSceneState(in: child) }
        if let presented = controller.presentedViewController { updateHostedSceneState(in: presented) }
    }

    private func observeProtectedData() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(protectedDataWillLock),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(protectedDataDidUnlock),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil)
    }

    @objc private func protectedDataWillLock() {
        pairingBatchLocked = true
        presenceLifecycle.setLocked(environment, true)
    }

    @objc private func protectedDataDidUnlock() {
        pairingBatchLocked = false
        pairingBatchPresentation?.refresh()
        presenceLifecycle.setLocked(environment, false)
        rereadApprovalStorage()
    }

    func rereadApprovalStorage() { environment.loginModel?.approvalStorageDidBecomeAvailable() }

    private func startPairingBatchPresentation() {
        guard environment.pages.account else { return }
        pairingBatchLocked = !UIApplication.shared.isProtectedDataAvailable
        let presentation = RootPairingBatchPresentation(batches: environment.pairingBatches, root: self) { [weak self] in
            guard let self else { return false }
            return sceneState == .foregroundActive && !pairingBatchLocked && !dismissingCover && currentCover != .removeComputer
        }
        pairingBatchPresentation = presentation
        presentation.start()
        followPairingBatchPeers()
        updatePairingBatchScene()
    }

    private func followPairingBatchPeers() {
        guard pairingBatchPresentation != nil else { return }
        let peers = withObservationTracking { environment.computerClients } onChange: { [weak self] in
            Task { @MainActor in self?.followPairingBatchPeers() }
        }
        environment.pairingBatches.setPeers(peers.map(PairingBatchPeer.init))
    }

    private func updatePairingBatchScene() {
        guard pairingBatchPresentation != nil else { return }
        switch sceneState {
        case .foregroundActive: environment.pairingBatches.setForeground(true)
        case .background, .unattached: environment.pairingBatches.setForeground(false)
        case .foregroundInactive: break
        @unknown default: environment.pairingBatches.setForeground(false)
        }
        pairingBatchPresentation?.refresh()
    }

    func dismantle() {
        coverRetry?.cancel()
        coverRetry = nil
        if let pairingBatchPresentation {
            pairingBatchPresentation.stop()
            self.pairingBatchPresentation = nil
            environment.pairingBatches.setForeground(false)
            environment.pairingBatches.setPeers([])
        }
        homeClient = nil
        observesPairing = false
        observesBell = false
        pairingTask?.cancel()
        pairingTask = nil
        // Leaving itself goes on: only this window no longer shows its end.
        leaving?.cancel()
        leaving = nil
        toastHost?.removeFromSuperview()
        toastHost = nil
        router?.stop()
        NotificationCenter.default.removeObserver(self)
    }
}
