import Observation
import UIKit

final class FolderApprovalsPage: MenuScrollPage {
    private let model: FolderApprovalModel?
    private let computerLabel: () -> String
    private var sceneState: UIScene.ActivationState
    private var onScreen = false
    private var visitID: UUID?
    private var readTask: Task<Void, Never>?

    init(model: FolderApprovalModel?, computerLabel: @escaping () -> String, sceneState: UIScene.ActivationState,
         navigator: ScreenNavigator) {
        self.model = model
        self.computerLabel = computerLabel
        self.sceneState = sceneState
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
            // A cancelled swipe returns to the same page, without reading again.
            coordinator.notifyWhenInteractionChanges { [weak self] transition in
                if !transition.isCancelled { self?.closeVisit() }
            }
        } else {
            closeVisit()
        }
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
        sceneState = state
        if state == .background || state == .unattached {
            model?.enterBackground()
            cancelRead()
        } else if state == .foregroundActive {
            beginVisit()
        }
    }

    func closeVisit() {
        model?.close()
        onScreen = false
        cancelRead()
    }

    private func cancelRead() {
        visitID = nil
        readTask?.cancel()
        readTask = nil
    }

    private func beginVisit() {
        guard onScreen, visitID == nil, sceneState != .background, sceneState != .unattached else { return }
        let id = UUID()
        visitID = id
        model?.resume()
        followLabel(for: id)
        read()
    }

    private func followLabel(for id: UUID) {
        guard let model, visitID == id else { return }
        let label = withObservationTracking {
            computerLabel()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followLabel(for: id) }
        }
        model.updateComputerLabel(label)
    }

    private func read() {
        guard let model, visitID != nil else { return }
        readTask?.cancel()
        readTask = Task { await model.refresh() }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FolderApprovalLayout(width: width, category: category)
        let label = model?.computerLabel ?? computerLabel()
        var boxes = [layout.computer(label), layout.warning]
        guard let model, model.isPresented else {
            boxes.append(layout.message(FolderApprovalModel.unreadableMessage))
            return boxes
        }

        // Keep Check status alongside the requested path, even if the latest
        // workspace and project lists are empty or could not be read.
        let presentation = FolderApprovalLayout.Presentation(model: model, rows: model.rows)
        if !presentation.separate.isEmpty {
            boxes.append(layout.statuses(presentation.separate, computer: label) { [weak model] status in
                Task { await model?.checkStatus(status) }
            })
        }
        if let notice = model.notice { boxes.append(layout.message(notice.message)) }

        switch model.state {
        case .idle, .reading:
            boxes.append(layout.message(String(localized: .FolderApprovals.projectReadingFolders)))
        case .unreadable:
            boxes.append(layout.message(FolderApprovalModel.unreadableMessage, action: String(localized: .FolderApprovals.tryAgain)) { [weak self] in
                self?.read()
            })
        case .loaded:
            if let empty = model.emptyMessage { boxes.append(layout.message(empty)) }
        }

        for (heading, rows) in [(String(localized: .FolderApprovals.foldersWorkspaces), model.workspaceRows),
                                (String(localized: .FolderApprovals.foldersProjects), model.projectRows)] where !rows.isEmpty {
            boxes.append(layout.heading(heading))
            boxes.append(layout.group(presentation.entries(rows), computer: label))
        }
        return boxes
    }
}
