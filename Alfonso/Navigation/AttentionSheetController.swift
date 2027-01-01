import SignedKit
import SubcChatAskSupport
import UIKit

/// A bell route never leaves the sheet; the same value can have a different
/// mapping when opened from a board, room or notification.
enum AttentionRoute: Hashable {
    case ask(AskRoute)
    case elicitation(ElicitationRoute)

    init?(_ item: AgentPagePresentation.NeedsYouItem) {
        switch item.source {
        case let .ask(requestID): self = .ask(AskRoute(requestID: requestID))
        case let .consent(cardKey): self = .elicitation(ElicitationRoute(elicitationID: cardKey))
        case .unreadable: return nil
        }
    }
}

final class AttentionSheetController: UINavigationController, UINavigationControllerDelegate {
    private let model: AttentionModel
    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let openHire: OpenHiringForm?
    private weak var router: RootRouter?
    private var sceneState: UIScene.ActivationState
    private var approvalRefresh: Task<Void, Never>?
    private var didRefresh = false
    /// Runs after the sheet has gone, whoever closed it.
    var didClose: (() -> Void)?
    #if DEBUG
    let clientIdentityAtConstruction: ObjectIdentifier
    #endif

    init(model: AttentionModel, environment: AppEnvironment, activity: UserActivityMonitor,
         sceneState: UIScene.ActivationState, clock: AttentionClock = .live, account: DeviceApprovalScreenModel? = nil,
         openHire: OpenHiringForm? = nil, router: RootRouter? = nil) {
        self.model = model
        self.environment = environment
        self.activity = activity
        self.openHire = openHire
        self.router = router
        self.sceneState = sceneState
        #if DEBUG
        clientIdentityAtConstruction = ObjectIdentifier(environment.managementClient as AnyObject)
        #endif
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        // The centered regular-width sheet leaves space for system chrome.
        preferredContentSize = CGSize(width: 580, height: 586)
        sheetPresentationController?.prefersGrabberVisible = true
        let accountContent = AttentionListController.Account(
            count: { account?.shownCount ?? environment.deviceApprovalAccountCount },
            waiting: { account?.waitingCount ?? environment.deviceApprovalWaitingCount },
            makeScreen: { account ?? environment.deviceApprovalScreen })
        let list = AttentionListController(model: model, account: accountContent,
            accountDeletion: environment.accountDeletion, clock: clock,
            open: { [weak self] item in if let route = AttentionRoute(item) { self?.open(route) } },
            openAgent: { model.onOpenAgent?($0) },
            pressNewComputer: { [weak self] in self?.press($0, on: $1) }, close: { model.isPresented = false })
        delegate = self
        setNavigationBarHidden(true, animated: false)
        setViewControllers([list], animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Constructed with the attention model") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if environment.accountDeletion != nil || openHire != nil {
            let toast = ToastHostView(toasts: environment.toasts, placement: .bottom, onOpen: { _ in })
            toast.frame = view.bounds
            toast.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(toast)
        }
        for gesture in [interactivePopGestureRecognizer, interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
            gesture.delegate = EdgeSwipeBackDelegate.shared
            gesture.isEnabled = true
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didRefresh {
            didRefresh = true
            approvalRefresh = Task { [environment] in
                await environment.refreshDeviceApprovals()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    if !Task.isCancelled, environment.waitsForAnApprovedComputer { await environment.refreshDeviceApprovals() }
                }
            }
        }
        #if DEBUG
        model.openAskForTesting = { [weak self] in self?.open(.ask(AskRoute(requestID: $0))) }
        #endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        approvalRefresh?.cancel()
        environment.forgetEndedDeviceApprovals()
        didClose?()
        #if DEBUG
        model.openAskForTesting = nil
        model.closePageForTesting = nil
        #endif
    }

    private func press(_ button: AddPage.Page.Button, on card: AddComputers.Card) {
        let openComputers = { [weak self] in
            self?.model.isPresented = false
            self?.router?.open(.computers)
        }
        let opening = AddComputerOpening(environment: environment, openComputers: openComputers, openComputer: { [weak self] in self?.model.onOpenComputer?($0) }, openRemoval: { [weak self] in
            self?.model.isPresented = false
            self?.router?.openRemoval(of: $0)
        }, olderScanner: { _ in })
        Task { [weak self, environment] in
            await environment.addComputers.press(button, on: card, openComputers: openComputers) { driver in
                guard let self, self.viewIfLoaded?.window != nil, self.presentedViewController == nil else { return false }
                opening.present(driver, over: self)
                return true
            }
        }
    }

    func open(_ route: AttentionRoute, animated: Bool = true) {
        guard transitionCoordinator == nil else { return }
        let target = WeakPage()
        let close: @MainActor () -> Void = { [weak self] in
            guard let self, let page = target.controller, topViewController === page else { return }
            popViewController(animated: true)
        }
        let navigator = ScreenNavigator(open: { [weak self] route in
            guard let self, let page = target.controller, topViewController === page, transitionCoordinator == nil,
                  case let .permissions(destination) = route else { return }
            router?.open(.permissions(destination), in: self)
        }, close: close)
        let page: UIViewController
        switch route {
        case .ask(let ask):
            page = AskRecordScreen(requestID: ask.requestID, engine: environment.projects.askEngine,
                initial: environment.projects.pendingAsks.first { $0.requestID == ask.requestID },
                computerNames: environment.computerClients.map(\.computer.name), environment: environment,
                activity: activity, sceneState: sceneState, navigator: navigator, underSheetHandle: true, openHire: openHire)
        case .elicitation(let elicitation):
            page = ElicitationScreen(elicitationID: elicitation.elicitationID, store: environment.projects.elicitations,
                computerNames: environment.computerClients.map(\.computer.name), sceneState: sceneState,
                navigator: navigator, underSheetHandle: true)
        }
        target.controller = page
        #if DEBUG
        model.closePageForTesting = close
        #endif
        pushViewController(page, animated: animated)
    }

    func navigationController(_ navigationController: UINavigationController, willShow controller: UIViewController, animated: Bool) {
        setNavigationBarHidden(true, animated: animated)
    }

    func navigationController(_ navigationController: UINavigationController, didShow controller: UIViewController, animated: Bool) {
        #if DEBUG
        if controller is AttentionListController { model.closePageForTesting = nil }
        #endif
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        for case let page as AskRecordScreen in viewControllers { page.setSceneState(state) }
        for case let page as ElicitationScreen in viewControllers { page.setSceneState(state) }
        for case let page as PermissionsScreen in viewControllers { page.setSceneState(state) }
    }

    private final class WeakPage {
        weak var controller: UIViewController?
    }
}
