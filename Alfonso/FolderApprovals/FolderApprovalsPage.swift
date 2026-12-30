import SignedKit
import UIKit

final class FolderApprovalsPage: MenuScrollPage {
    private let driver: FolderDriver?
    private let computerKey: String
    private let computerLabel: () -> String
    private var sceneState: UIScene.ActivationState
    private var onScreen = false
    private var visit: FolderPageVisit?

    init(driver: FolderDriver?, computerKey: String, computerLabel: @escaping () -> String,
         sceneState: UIScene.ActivationState, navigator: ScreenNavigator) {
        (self.driver, self.computerKey, self.computerLabel, self.sceneState) = (driver, computerKey, computerLabel, sceneState)
        super.init()
        close = { [weak self] in
            self?.closeVisit()
            navigator.close()
        }
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 12 }
    override var bottomPadding: CGFloat { 20 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 8
        setBar(FolderApprovalLayout.title)
    }

    override func viewWillAppear(_ animated: Bool) {
        onScreen = true
        beginVisit()
        super.viewWillAppear(animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // The confirmation can cover this page. Only leaving the route ends the visit.
        guard isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
        if let coordinator = transitionCoordinator, coordinator.isInteractive {
            coordinator.notifyWhenInteractionChanges { [weak self] transition in
                if !transition.isCancelled { self?.closeVisit() }
            }
        } else { closeVisit() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if hasLeftNavigation { closeVisit() }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { closeVisit() }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        let prior = sceneState
        sceneState = state
        if state == .background || state == .unattached {
            endVisit()
            refresh()
        } else if state == .foregroundActive, state != prior {
            if let visit { visit.look() }
            else {
                beginVisit()
                refresh()
            }
        }
    }

    func closeVisit() {
        onScreen = false
        endVisit()
    }

    private func endVisit() {
        visit?.close()
        visit = nil
    }

    private func beginVisit() {
        guard onScreen, visit?.isOpen != true, sceneState != .background, sceneState != .unattached, let driver else { return }
        visit = FolderPageVisit(driver: driver, computer: computerKey)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FolderApprovalLayout(width: width, category: category)
        let label = computerLabel()
        let page = visit?.page
        setBar(page.map { layout.say($0.title) } ?? FolderApprovalLayout.title)
        var boxes = [layout.computer(label), layout.warning(page?.warning)]
        guard let visit, let page else { return boxes + [layout.messages([FolderApprovalLayout.unavailable])] }
        let press: (String) -> Void = { [weak self] key in
            if let self { visit.press(key, from: self) }
        }
        if !page.tapped.isEmpty { boxes.append(layout.group(page.tapped, computer: label, press: press)) }
        if let notes = layout.notes(page, computer: label, look: visit.look) { boxes.append(notes) }
        for (heading, rows) in [(page.workspacesTitle, page.workspaces), (page.projectsTitle, page.projects)] where !rows.isEmpty {
            boxes.append(layout.heading(layout.say(heading)))
            boxes.append(layout.group(rows, computer: label, press: press))
        }
        return boxes
    }
}
