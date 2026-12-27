import SignedKit
import UIKit

/// Everything that one answer allows for good, when that is too long for the page. The answer stands at the end of the list and counts only
/// once the end has been on the screen.
final class ApprovalRowsSheet: UIViewController {
    private let option: String
    private let page: ApprovalPageView

    init(option: String, actions: ApprovalPageView.Actions, now: @escaping () -> ApprovalMachine.Now, directory: AgentCreatureDirectory, ownerCheck: DeviceOwnerCheck) {
        self.option = option
        page = ApprovalPageView(part: .rows(option: option), actions: actions, now: now, directory: directory, ownerCheck: ownerCheck)
        super.init(nibName: nil, bundle: nil)
        page.isInSight = { [weak self] in
            guard let self, let window = viewIfLoaded?.window else { return false }
            return window.windowScene?.activationState == .foregroundActive && !isBeingPresented && !isBeingDismissed && presentedViewController == nil
        }
        sheetPresentationController?.prefersGrabberVisible = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.addSubview(page)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        page.frame = view.bounds
        let inset = UIEdgeInsets(top: 26, left: 0, bottom: view.safeAreaInsets.bottom, right: 0)
        if page.contentInset != inset { page.contentInset = inset }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A list that fits is in sight from the beginning.
        page.setNeedsLayout()
    }

    /// Closes itself when the answer is on its way, or isn't offered any more.
    func show(_ showing: ApprovalDriver.Showing) {
        guard let page = showing.page, case .open = page.state, let offer = page.options.first(where: { $0.id == option }), offer.signs?.rows != nil else {
            if presentingViewController != nil, !isBeingDismissed { dismiss(animated: true) }
            return
        }
        self.page.show(showing)
    }
}
