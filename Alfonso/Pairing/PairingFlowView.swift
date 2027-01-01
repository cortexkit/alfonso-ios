import Observation
import UIKit

/// The setup flow owns its stack independently of the home navigator.
final class PairingFlowController: UINavigationController {
    enum Route: Equatable { case welcome, signIn, approvalWait, whereWordsGo, pairComputer, paired, revoked }

    private let model: PairingFlowModel
    private let environment: AppEnvironment
    private let openDiagnostics: (() -> Void)?
    private let lookAround: (() -> Void)?
    private let removeComputer: OpenComputerRemoval?
    private var sceneState: UIScene.ActivationState
    #if DEBUG
    private let fixtureComputers: PairingComputerList.Fixture?
    #endif
    private(set) var route: Route?
    private var wantsScanner = false

    init(model: PairingFlowModel, environment: AppEnvironment, sceneState: UIScene.ActivationState,
         openDiagnostics: (() -> Void)? = nil, lookAround: (() -> Void)? = nil,
         fixtureComputers: PairingComputerList.Fixture? = nil, removeComputer: OpenComputerRemoval? = nil) {
        self.model = model
        self.environment = environment
        self.openDiagnostics = openDiagnostics
        self.lookAround = lookAround
        self.removeComputer = removeComputer
        self.sceneState = sceneState
        #if DEBUG
        self.fixtureComputers = fixtureComputers
        #endif
        super.init(nibName: nil, bundle: nil)
        environment.loginModel?.useMethodChooserForFirstUse()
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        interactivePopGestureRecognizer?.delegate = EdgeSwipeBackDelegate.shared
        interactiveContentPopGestureRecognizer?.delegate = EdgeSwipeBackDelegate.shared
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        (viewControllers.first as? JoiningApprovalScreen)?.setSceneActive(state == .foregroundActive)
    }

    /// Opens the scanner now, or on the page for adding a computer once the person has signed in.
    func openScanner() {
        wantsScanner = true
        if model.state == .welcome { model.continueFromWelcome() }
        openWantedScanner()
    }

    private func openWantedScanner() {
        guard wantsScanner, let page = viewControllers.first as? PairComputerController else { return }
        wantsScanner = false
        page.openScanner()
    }

    private func refresh() {
        let next: Route = withObservationTracking {
            switch model.state {
            case .welcome: .welcome
            case .signIn: environment.loginModel?.showsApprovalWait == true ? .approvalWait : .signIn
            case .whereWordsGo: .whereWordsGo
            case .pairComputer: .pairComputer
            case .paired: .paired
            case .revoked: .revoked
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        guard next != route else { return }
        route = next
        let page: UIViewController
        switch next {
        case .welcome: page = PairingWelcomeController(model: model, openDiagnostics: openDiagnostics, lookAround: lookAround)
        case .signIn: page = PairingSignInController(model: model, login: environment.loginModel, removals: environment.deletionGate)
        case .approvalWait:
            guard let login = environment.loginModel else { return }
            let screen = JoiningApprovalScreen(login: login, accountRecovery: .gear)
            screen.navigationItem.title = String(localized: .Pairing.addThisPhone)
            screen.setSceneActive(sceneState == .foregroundActive)
            page = screen
        case .whereWordsGo:
            page = WhereWordsGoPage(agree: { [weak model] in model?.agreeWhereWordsGo() },
                                    notNow: { [weak model] in model?.declineWhereWordsGo() })
        case .pairComputer:
            #if DEBUG
            page = PairComputerController(model: model, environment: environment, fixtureComputers: fixtureComputers, removeComputer: removeComputer)
            #else
            page = PairComputerController(model: model, environment: environment, removeComputer: removeComputer)
            #endif
        case .paired: page = PairingPairedController(model: model)
        case .revoked: page = PairingRevokedController(model: model)
        }
        // UIKit can forward the full-screen scanner to the root, which also owns other sheets.
        if let scanner = (topViewController as? PairComputerController)?.pairingScanner,
           let presenter = scanner.presentingViewController {
            presenter.dismiss(animated: false)
        } else if presentedViewController?.presentingViewController === self {
            dismiss(animated: false)
        } else if let topViewController,
                  topViewController.presentedViewController?.presentingViewController === topViewController {
            topViewController.dismiss(animated: false)
        }
        setNavigationBarHidden(next != .approvalWait, animated: false)
        setViewControllers([page], animated: false)
        openWantedScanner()
    }
}

extension UINavigationController {
    func canOpenPairingRoute(from page: UIViewController) -> Bool {
        topViewController === page && page.viewIfLoaded?.window != nil && !isBeingDismissed
            && transitionCoordinator == nil && presentedViewController == nil && page.presentedViewController == nil
    }
}
