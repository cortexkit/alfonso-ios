import UIKit

enum DiagnosticsRepairAction: Hashable {
    case signIn, allowDifferentAccount, approval, retryNotifications
}

@MainActor
struct DiagnosticsRepairAccess {
    var login: LoginModel?
    var allowDifferentAccount: (() -> Bool)?
    var retryNotifications: (() async -> Bool)?
    var signInLifetime: DiagnosticsRepairSignInLifetime?
    var makeSignInPrompt: ((LoginMethod) -> LoginProviderPrompt)?

    static func live(login: LoginModel?) -> Self {
        Self(login: login, allowDifferentAccount: { AccountClient.forgetAccountPin() },
             retryNotifications: login.map { login in
                 {
                     guard !login.isBusy, !login.isEnrolling, login.pushRouteWarning != nil else { return false }
                     await login.retryPushRoute()
                     return login.pushRouteWarning == nil
                 }
             })
    }

    var approval: DiagnosticsRepairPrompt? {
        guard let login else { return nil }
        switch login.step {
        case .accountPreparing:
            let presentation = JoiningApprovalPresentation.preparing(retryAt: login.preparingRetryAt,
                clock: DeviceApprovalClock(now: login.now()))
            return .init(title: presentation.title, detail: presentation.lead, confirm: String(localized: .Diagnostics.showProgress), symbol: presentation.symbol)
        case .waitingForApproval:
            guard let joining = login.joining else { return nil }
            if joining.phase == .waiting {
                return .init(title: String(localized: .Diagnostics.waitingTitle),
                    detail: String(localized: .Diagnostics.waitingDetail),
                    confirm: String(localized: .Diagnostics.openRequest), symbol: "checkmark.shield")
            }
            let presentation = JoiningApprovalPresentation.make(phase: joining.phase, notice: nil, view: joining.view,
                code: joining.comparisonCode, nextPollAt: joining.nextPollAt, clock: DeviceApprovalClock(now: login.now()))
            return .init(title: presentation.title, detail: presentation.lead, confirm: String(localized: .Diagnostics.showDetails), symbol: presentation.symbol)
        default:
            return nil
        }
    }
}

struct DiagnosticsRepairPrompt: Equatable {
    let title: String
    let detail: String
    let confirm: String
    let symbol: String

    static let signIn = Self(title: String(localized: .Diagnostics.repairSignInTitle),
        detail: String(localized: .Diagnostics.repairSignInText),
        confirm: String(localized: .Diagnostics.repairSignInYes), symbol: "person.crop.circle")
    static let allowDifferentAccount = Self(title: String(localized: .Diagnostics.repairOtherAccountTitle),
        detail: String(localized: .Diagnostics.repairOtherAccountText),
        confirm: String(localized: .Diagnostics.repairOtherAccountYes), symbol: "lock.open")
    static let retryNotifications = Self(title: String(localized: .Diagnostics.repairNotificationsTitle),
        detail: String(localized: .Diagnostics.repairNotificationsText),
        confirm: String(localized: .Diagnostics.repairNotificationsYes), symbol: "bell")
}

final class DiagnosticsRepairOptionsPage: DiagnosticsMenuPage {
    private let access: DiagnosticsRepairAccess
    private let onNavigate: (DiagnosticsRoute) -> Void

    init(access: DiagnosticsRepairAccess, onNavigate: @escaping (DiagnosticsRoute) -> Void, onBack: @escaping () -> Void) {
        self.access = access
        self.onNavigate = onNavigate
        super.init(title: String(localized: .Diagnostics.repairOptions), onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    private var offersNotificationRetry: Bool { access.login?.pushRouteWarning != nil }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken([access.approval?.title ?? "", offersNotificationRetry ? DiagnosticsRepairPrompt.retryNotifications.title : ""])
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        var boxes = [menu.card([menu.status(String(localized: .Diagnostics.repairBeforeTitle),
            detail: String(localized: .Diagnostics.repairBeforeText),
            symbol: "info.circle")])]
        func add(_ action: DiagnosticsRepairAction, _ prompt: DiagnosticsRepairPrompt) {
            boxes.append(contentsOf: [menu.gap, menu.card([menu.link(prompt.title, symbol: prompt.symbol) { [onNavigate] in
                onNavigate(.repairExplanation(action))
            }]), menu.note(prompt.detail)])
        }
        add(.signIn, .signIn)
        add(.allowDifferentAccount, .allowDifferentAccount)
        if let approval = access.approval { add(.approval, approval) }
        if offersNotificationRetry { add(.retryNotifications, .retryNotifications) }
        return boxes
    }
}

final class DiagnosticsRepairExplanationPage: DiagnosticsMenuPage {
    private let action: DiagnosticsRepairAction
    private let access: DiagnosticsRepairAccess
    private let onSignIn: () -> Void
    private var sceneState: UIScene.ActivationState
    private weak var approvalScreen: JoiningApprovalScreen?
    private var allowedDifferentAccount: Bool?
    private var retrying = false
    private var retrySucceeded: Bool?

    init(action: DiagnosticsRepairAction, access: DiagnosticsRepairAccess, sceneState: UIScene.ActivationState,
         onSignIn: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.action = action
        self.access = access
        self.onSignIn = onSignIn
        self.sceneState = sceneState
        let title: String = switch action {
        case .signIn: DiagnosticsRepairPrompt.signIn.title
        case .allowDifferentAccount: DiagnosticsRepairPrompt.allowDifferentAccount.title
        case .approval: String(localized: .Diagnostics.repairOptions)
        case .retryNotifications: DiagnosticsRepairPrompt.retryNotifications.title
        }
        super.init(title: title, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        approvalScreen?.setSceneActive(state == .foregroundActive)
    }

    private var prompt: DiagnosticsRepairPrompt? {
        switch action {
        case .signIn: .signIn
        case .allowDifferentAccount: .allowDifferentAccount
        case .approval: access.approval
        case .retryNotifications: .retryNotifications
        }
    }

    private var canConfirm: Bool {
        switch action {
        case .signIn: access.login != nil
        case .allowDifferentAccount: access.allowDifferentAccount != nil && allowedDifferentAccount == nil
        case .approval: access.approval != nil
        case .retryNotifications: access.retryNotifications != nil && access.login?.pushRouteWarning != nil
            && access.login?.isBusy == false && access.login?.isEnrolling == false && !retrying
        }
    }

    private struct State: Equatable {
        let prompt: DiagnosticsRepairPrompt?
        let canConfirm: Bool
        let allowedDifferentAccount: Bool?
        let retrying: Bool
        let retrySucceeded: Bool?
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(State(prompt: prompt, canConfirm: canConfirm, allowedDifferentAccount: allowedDifferentAccount,
            retrying: retrying, retrySucceeded: retrySucceeded))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        var boxes: [MenuBox] = []
        if let prompt {
            boxes.append(menu.card([menu.status(prompt.title, detail: prompt.detail, symbol: prompt.symbol)]))
            if canConfirm {
                boxes += [menu.gap, menu.card([menu.action(prompt.confirm) { [weak self] in self?.confirm() }])]
            }
        }
        if action == .signIn, access.login == nil { boxes.append(menu.note(String(localized: .Diagnostics.signInUnavailable))) }
        if let allowedDifferentAccount {
            boxes.append(menu.note(allowedDifferentAccount
                ? String(localized: .Diagnostics.otherAccountAllowed)
                : String(localized: .Diagnostics.otherAccountFailed)))
        }
        if retrying { boxes.append(.spinner(category: category)) }
        if let retrySucceeded {
            boxes.append(menu.note(retrySucceeded ? String(localized: .Diagnostics.notificationsFinished) : String(localized: .Diagnostics.notificationsUnfinished)))
        }
        return boxes
    }

    private func confirm() {
        guard canConfirm else { return }
        switch action {
        case .signIn:
            onSignIn()
        case .allowDifferentAccount:
            allowedDifferentAccount = access.allowDifferentAccount?()
            refresh()
        case .approval:
            guard let login = access.login, presentedViewController == nil, view.window != nil else { return }
            let screen = JoiningApprovalScreen(login: login, accountRecovery: .reopenDiagnostics)
            screen.modalPresentationStyle = .pageSheet
            screen.sheetPresentationController?.prefersGrabberVisible = true
            screen.setSceneActive(sceneState == .foregroundActive)
            approvalScreen = screen
            present(screen, animated: true)
        case .retryNotifications:
            guard let retry = access.retryNotifications else { return }
            retrying = true
            retrySucceeded = nil
            refresh()
            Task { [weak self] in
                let succeeded = await retry()
                self?.retrying = false
                self?.retrySucceeded = succeeded
                self?.refresh()
            }
        }
    }
}

/// A sign-in page owns an attempt until it leaves the stack. The shared sign-in
/// flow decides whether a dismissal can still cancel the operation.
@MainActor
struct DiagnosticsRepairSignInLifetime {
    let attach: (@escaping () -> Bool) -> (() -> Void)?

    static func live(_ section: PairingLoginSection, deviceName: String) -> Self {
        Self { ownsAttempt in
            let login = section.login
            guard login.reEnrollmentOwner?() != true else { return nil }
            let id = UUID()
            login.openReturningSignIn(presentation: id, deviceName: deviceName, isOwner: ownsAttempt)
            return { section.closeReturningSignIn(presentation: id) }
        }
    }
}

@MainActor
func onDiagnosticsDismissal(_ coordinator: (any UIViewControllerTransitionCoordinator)?, perform: @escaping () -> Void) {
    if let coordinator, coordinator.isInteractive {
        // A swipe can return the page to the stack. Do not take its attempt
        // away until UIKit knows whether the swipe actually committed.
        coordinator.notifyWhenInteractionChanges { transition in
            if !transition.isCancelled { perform() }
        }
    } else {
        perform()
    }
}
