import UIKit
import UserNotifications

enum DiagnosticsRoute: Hashable {
    case computer(String)
    case connectionTiming(String)
    case account
    case notifications
    case notificationHistory(DiagnosticsNotificationHistory)
    case messagesAndFiles
    case avatars
    case connectionLog
    case connectionLogPreview(Data)
    case repairOptions
    case repairExplanation(DiagnosticsRepairAction)
    case repairSignIn
}

/// Keep one factory for the diagnostics stack so new pages retain the same check history.
@MainActor
struct DiagnosticsPageFactory {
    let computers: DiagnosticsComputerStore
    let checks: DiagnosticsCheckStore
    let localFacts: DiagnosticsLocalFacts
    var permissions: AppPermissionAccess = .live
    var sceneNotifications: NotificationCenter = .default
    var connectionReport: DiagnosticsConnectionLogAccess = .live
    var repairs = DiagnosticsRepairAccess()
    var showsAppleAccountCheck = false
    var makeAppleSignInComparison: AppleSignInComparison.LiveFactory?
    var readNotificationPermission: () async -> AppPermissionStatus? = {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return AppPermissionStatus(notifications: status)
    }

    static func live(environment: AppEnvironment, activity: UserActivityMonitor, computers: ComputersModel) -> Self {
        Self(computers: DiagnosticsComputerStore(computers: computers, environment: environment),
             checks: DiagnosticsCheckStore(client: AccountClient(deletionGate: environment.deletionGate)),
             localFacts: .live(activity: activity), repairs: .live(login: environment.loginModel),
             showsAppleAccountCheck: true,
             makeAppleSignInComparison: AppleSignInComparison.liveFactory(deletionGate: environment.deletionGate))
    }

    func makeOverview(sceneState: UIScene.ActivationState,
                      isPushed: Bool, onNavigate: @escaping (DiagnosticsRoute) -> Void,
                      onBack: @escaping () -> Void) -> ConnectionSettingsView {
        let version = appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:])
        let overview = DiagnosticsOverview(computers: computers, checks: checks,
            readNotificationPermission: readNotificationPermission,
            build: "\(version)  ·  iOS \(UIDevice.current.systemVersion)", onNavigate: onNavigate)
        return ConnectionSettingsView(overview: overview,
            isPushed: isPushed, sceneState: sceneState,
            appleAccountCheck: showsAppleAccountCheck ? AppleAccountCheckModel() : nil,
            makeLiveAppleSignInComparison: isPushed ? makeAppleSignInComparison : nil, close: onBack)
    }

    func makePage(for route: DiagnosticsRoute, onNavigate: @escaping (DiagnosticsRoute) -> Void,
                  onBack: @escaping () -> Void, sceneState: UIScene.ActivationState = .foregroundActive) -> UIViewController? {
        switch route {
        case let .computer(key):
            return DiagnosticsComputerPage(key: key, computers: computers, checks: checks,
                onNavigate: onNavigate, onBack: onBack)
        case let .connectionTiming(key):
            return DiagnosticsTimingPage(key: key, computers: computers, readApproval: localFacts.approval, onBack: onBack)
        case .account:
            return DiagnosticsAccountPage(checks: checks, onRepair: { onNavigate(.repairOptions) }, onBack: onBack)
        case .notifications:
            return DiagnosticsNotificationsPage(read: localFacts.notifications, permissions: permissions,
                sceneNotifications: sceneNotifications, onHistory: { onNavigate(.notificationHistory($0)) }, onBack: onBack)
        case let .notificationHistory(history):
            return DiagnosticsNotificationHistoryPage(history: history, onBack: onBack)
        case .messagesAndFiles:
            return DiagnosticsMessagesPage(read: localFacts.messages, onBack: onBack)
        case .avatars:
            return DiagnosticsAvatarsPage(read: localFacts.avatarFailures, onBack: onBack)
        case .connectionLog:
            return DiagnosticsConnectionLogPage(access: connectionReport,
                onPreview: { onNavigate(.connectionLogPreview($0)) }, onBack: onBack)
        case let .connectionLogPreview(bytes):
            return DiagnosticsConnectionLogPreviewPage(bytes: bytes, onBack: onBack)
        case .repairOptions:
            return DiagnosticsRepairOptionsPage(access: repairs, onNavigate: onNavigate, onBack: onBack)
        case let .repairExplanation(action):
            return DiagnosticsRepairExplanationPage(action: action, access: repairs, sceneState: sceneState,
                onSignIn: { onNavigate(.repairSignIn) }, onBack: onBack)
        case .repairSignIn:
            guard let login = repairs.login else { return nil }
            return ReturningSignInController(login: login, lifetime: repairs.signInLifetime, sceneState: sceneState,
                                             makePrompt: repairs.makeSignInPrompt, onBack: onBack)
        }
    }
}
