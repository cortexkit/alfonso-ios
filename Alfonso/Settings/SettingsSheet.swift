import UIKit

/// Settings above the setup pages, for a phone that is on an account and has no computer yet. Home, which opens Settings otherwise,
/// comes only with a computer, and the person can delete the account or take the phone off it before that, too.
@MainActor
final class SettingsSheet: UINavigationController {
    /// After the sheet has gone, however it was closed.
    var didClose: (() -> Void)?

    init(makePage: (UINavigationController) -> UIViewController?) {
        super.init(nibName: nil, bundle: nil)
        setViewControllers([makePage(self)].compactMap(\.self), animated: false)
        modalPresentationStyle = .pageSheet
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setNavigationBarHidden(true, animated: false)
        for gesture in [interactivePopGestureRecognizer, interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
            gesture.delegate = EdgeSwipeBackDelegate.shared
            gesture.isEnabled = true
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { didClose?() }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        for case let page as SettingsPermissionsReaderPage in viewControllers { page.setSceneState(state) }
        for case let page as ConnectionSettingsView in viewControllers { page.setSceneState(state) }
    }
}
