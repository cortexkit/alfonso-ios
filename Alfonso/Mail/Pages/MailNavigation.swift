import Observation
import SignedKit
import UIKit

struct MailRoute: Hashable {
    enum Step: Hashable { case list, pick, rule }
    let fonso: String
    let step: Step

    static func steps(for page: MailPage.Page?) -> [Step] {
        switch page {
        case .list: [.list]
        case .pick: [.list, .pick]
        case .rule(let rule): rule.isNew ? [.list, .pick, .rule] : [.list, .rule]
        case .unassign: [.list, .rule]
        default: []
        }
    }

    static func finishedBack(cancelled: Bool, removed: Bool) -> Bool { !cancelled && removed }
}

/// Keeps covered pages unchanged and matches the stack to the page the shared rules are showing.
@MainActor
final class MailNavigation: NSObject, UIAdaptivePresentationControllerDelegate {
    let driver: MailDriver
    let id: String
    private let mails: Mails
    private let visit: UUID
    private weak var navigation: UINavigationController?
    private let openSignIns: (String) -> Void
    private let onEnd: () -> Void
    var makePage: ((MailRoute) -> MailPageController?)?

    private var pages: [MailRoute.Step: MailPageController] = [:]
    private var panel: MailPageController?
    private var helpPanel: MailPageController?
    private var interactive = false
    private var mayRestoreList = true
    private var ended = false
    private var scheduled = false

    init(driver: MailDriver, mails: Mails, visit: UUID, navigation: UINavigationController,
         openSignIns: @escaping (String) -> Void, end: @escaping () -> Void) {
        self.driver = driver
        id = driver.fonso.id
        self.mails = mails
        self.visit = visit
        self.navigation = navigation
        self.openSignIns = openSignIns
        onEnd = end
    }

    func start() {
        driver.link = { [weak self] in self?.open($0) }
        driver.open()
        observe()
        reconcile()
    }

    func make(_ route: MailRoute) -> MailPageController {
        MailPageController(route, send: { [weak self] in self?.driver.send($0) }, back: { [weak self] in self?.driver.send(.back) })
    }

    func willShow(in navigation: UINavigationController, coordinator: (any UIViewControllerTransitionCoordinator)?) {
        guard navigation === self.navigation, !interactive, let coordinator, coordinator.isInteractive,
              let from = coordinator.viewController(forKey: .from) as? MailPageController, pages[from.route.step] === from else { return }
        interactive = true
        coordinator.animate(alongsideTransition: nil) { [weak self, weak navigation, weak from] context in
            guard let self, let navigation, let from else { return }
            let cancelled = context.isCancelled
            Task { @MainActor in
                let removed = !navigation.viewControllers.contains(where: { $0 === from })
                self.finishedSwipe(from: from.route.step, cancelled: cancelled, removed: removed)
            }
        }
    }

    func didShow(in navigation: UINavigationController) {
        guard navigation === self.navigation, !interactive, !ended else { return }
        // A notification or another route can replace the whole navigation stack without a Back press.
        if !mayRestoreList, let list = pages[.list], !navigation.viewControllers.contains(where: { $0 === list }) {
            finish()
        } else { schedule() }
    }

    func finishedSwipe(from step: MailRoute.Step, cancelled: Bool, removed: Bool) {
        interactive = false
        if MailRoute.finishedBack(cancelled: cancelled, removed: removed) {
            if step == .list { mayRestoreList = true }
            driver.send(.back)
        }
        schedule()
    }

    private func observe() {
        withObservationTracking {
            _ = driver.turn
            _ = driver.available
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                self.observe()
                self.schedule()
            }
        }
    }

    private func schedule() {
        guard !scheduled, !ended else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            reconcile()
        }
    }

    private func reconcile() {
        guard !ended, !interactive, let navigation, navigation.transitionCoordinator == nil else { return }
        let stack = navigation.viewControllers
        let base = pages[.list].flatMap { list in stack.firstIndex { $0 === list } }
        if driver.available, let top = stack.last, base != nil, !(top is MailPageController) { return }
        if driver.available, let helpPanel, helpPanel.presentingViewController != nil { return }
        let page = driver.available ? driver.turn.page : nil
        let wanted = MailRoute.steps(for: page)

        if let panel, case .unassign = page {
            if let page { panel.show(page) }
            return
        }
        if let panel {
            self.panel = nil
            panel.dismiss(animated: true) { [weak self] in self?.schedule() }
            return
        }
        if wanted.isEmpty {
            if let base { navigation.setViewControllers(Array(stack.prefix(base)), animated: true) }
            finish()
            return
        }
        guard base != nil || mayRestoreList else { finish(); return }
        let prefix = base.map { Array(stack.prefix($0)) } ?? stack
        let routePages = wanted.compactMap { step -> MailPageController? in
            if let page = pages[step] { return page }
            let controller = makePage?(MailRoute(fonso: id, step: step))
            pages[step] = controller
            return controller
        }
        guard routePages.count == wanted.count, let top = routePages.last else { finish(); return }
        if let page, case .unassign = page {} else if let page { top.show(page) }
        let proposed = prefix + routePages.map { $0 as UIViewController }
        let changed = stack != proposed
        mayRestoreList = false
        if changed { navigation.setViewControllers(proposed, animated: true) }
        else { top.checkVisibleBoxes() }
        for step in Array(pages.keys) where !wanted.contains(step) {
            pages.removeValue(forKey: step)
        }
        if case .unassign = page, !changed, top.presentedViewController == nil {
            let sheet = MailPageController(top.route, sheet: true, send: { [weak self] in self?.driver.send($0) },
                                           back: { [weak self] in self?.driver.send(.back) })
            if let page { sheet.show(page) }
            panel = sheet
            sheet.presentationController?.delegate = self
            top.present(sheet, animated: true)
        }
    }

    private func open(_ order: MailDriver.Link) {
        guard !ended, let top = navigation?.topViewController as? MailPageController else { return }
        switch order {
        case .gmail(let url): UIApplication.shared.open(url)
        case .signIns(let key): openSignIns(key)
        case .help(let paragraphs):
            guard top.presentedViewController == nil else { return }
            let help = MailPageController(top.route, sheet: true, send: { _ in }, back: { [weak self] in self?.dismissHelp() })
            help.showHelp(paragraphs, heading: top.helpTitle)
            helpPanel = help
            help.presentationController?.delegate = self
            top.present(help, animated: true)
        case .close: schedule()
        }
    }

    private func dismissHelp() {
        guard let helpPanel else { return }
        self.helpPanel = nil
        helpPanel.dismiss(animated: true) { [weak self] in self?.schedule() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === panel {
            panel = nil
            driver.send(.back)
        } else if presentationController.presentedViewController === helpPanel {
            helpPanel = nil
        }
        schedule()
    }

    func finish() {
        guard !ended else { return }
        ended = true
        if let panel { panel.dismiss(animated: false) }
        if let helpPanel { helpPanel.dismiss(animated: false) }
        driver.close()
        for page in pages.values { page.clearText() }
        panel?.clearText()
        helpPanel?.clearText()
        pages.removeAll()
        panel = nil
        helpPanel = nil
        mails.leave(id, token: visit)
        onEnd()
    }
}
