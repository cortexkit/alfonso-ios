import UIKit

final class DiagnosticsNotificationsPage: DiagnosticsLocalSnapshotPage<DiagnosticsNotificationFacts> {
    private let permissions: AppPermissionAccess
    private let sceneNotifications: NotificationCenter
    private let onHistory: (DiagnosticsNotificationHistory) -> Void
    private let requestTask = DiagnosticsTapTask()
    private var visible = false

    init(read: @escaping () async -> DiagnosticsNotificationFacts, permissions: AppPermissionAccess,
         sceneNotifications: NotificationCenter,
         onHistory: @escaping (DiagnosticsNotificationHistory) -> Void, onBack: @escaping () -> Void) {
        self.permissions = permissions
        self.sceneNotifications = sceneNotifications
        self.onHistory = onHistory
        super.init(title: "Notifications", read: read, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        sceneNotifications.addObserver(self, selector: #selector(sceneActivated(_:)),
            name: UIScene.didActivateNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        if snapshot != nil && !requestTask.isRunning { readSnapshot() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        visible = false
        requestTask.cancel()
        super.viewDidDisappear(animated)
    }

    @objc private func sceneActivated(_ notification: Notification) {
        guard visible, let scene = view.window?.windowScene, notification.object as? UIScene === scene,
              !requestTask.isRunning else { return }
        readSnapshot()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let permission = menu.card(permissionRows(menu))
        guard let snapshot else { return [permission] }

        let registration: String = switch snapshot.registration {
        case .registered: "Registered with iOS"
        case let .status(status): status.title
        }
        let lastRegistration: String = switch snapshot.registrationTime {
        case .notRecorded: DiagnosticsStatus.notRecorded.title
        case let .recorded(date): DiagnosticsMenu.date(date)
        }
        let unreadable: [DiagnosticsNotificationFacts.Unreadable]? =
            if case let .entries(entries) = snapshot.unreadable { entries } else { nil }
        let histories: [DiagnosticsNotificationHistory] = [
            .delivered(snapshot.currentlyListed),
            .unreadable(unreadable),
            .withdrawn(snapshot.withdrawn),
        ]
        let delivery = histories.map { history in
            menu.link(history.title, value: history.count?.formatted() ?? DiagnosticsStatus.notRecorded.title) { [weak self] in
                self?.onHistory(history)
            }
        }
        return [permission, menu.gap] + menu.section("Delivery", [
            menu.value("Registration", registration),
            menu.value("Registration time", lastRegistration),
        ] + delivery) + [menu.note("Delivery history stays on this phone. It isn’t part of the connection log.")]
    }

    private func permissionRows(_ menu: DiagnosticsMenu) -> [MenuBox] {
        switch snapshot?.permission {
        case .notAllowed:
            [menu.status("Notifications are off", detail: "Allow notifications in iOS Settings to get alerts while Alfonso is closed.",
                         symbol: "exclamationmark.triangle.fill", tone: .warning),
             menu.action("Open iOS Settings") { [weak self] in self?.permissions.openSettings() }]
        case .notAsked:
            [menu.status(AppPermissionStatus.notAsked.title, detail: "Allow notifications to get alerts while Alfonso is closed.",
                         symbol: "bell"),
             menu.action("Allow notifications", enabled: !requestTask.isRunning) { [weak self] in self?.requestPermission() }]
        case let permission?:
            [menu.status(permission.title, detail: "Permission doesn’t show whether notifications have been delivered.", symbol: "bell")]
        case nil:
            [menu.status(DiagnosticsStatus.notChecked.title, symbol: "bell")]
        }
    }

    private func requestPermission() {
        guard visible, snapshot?.permission == .notAsked else { return }
        requestTask.start { [weak self, permissions] in
            await permissions.request(.notifications)
            guard !Task.isCancelled else { return }
            self?.readSnapshot()
        }
    }
}

enum DiagnosticsNotificationHistory: Hashable {
    case delivered([Date])
    case unreadable([DiagnosticsNotificationFacts.Unreadable]?)
    case withdrawn([DiagnosticsNotificationFacts.Withdrawal])

    var title: String {
        switch self {
        case .delivered: "Recently delivered"
        case .unreadable: "Unreadable notifications"
        case .withdrawn: "Withdrawn notifications"
        }
    }

    var count: Int? {
        switch self {
        case let .delivered(dates): dates.count
        case let .unreadable(entries): entries?.count
        case let .withdrawn(entries): entries.reduce(0) { $0 + $1.count }
        }
    }
}

final class DiagnosticsNotificationHistoryPage: DiagnosticsMenuPage {
    private let history: DiagnosticsNotificationHistory

    init(history: DiagnosticsNotificationHistory, onBack: @escaping () -> Void) {
        self.history = history
        super.init(title: history.title, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        switch history {
        case let .delivered(dates):
            let rows = dates.map { menu.value("Delivered", DiagnosticsMenu.date($0)) }
            return [menu.card(rows.isEmpty ? [menu.value("No notifications currently listed")] : rows),
                    menu.note("Only notifications still listed in Notification Center are shown.")]
        case let .unreadable(entries):
            guard let entries else { return [menu.card([menu.value(DiagnosticsStatus.notRecorded.title)])] }
            let rows = entries.map { menu.described(DiagnosticsMenu.date($0.time), detail: $0.reason) }
            return [menu.card(rows.isEmpty ? [menu.value("No failures recorded")] : rows)]
        case let .withdrawn(entries):
            let rows = entries.map { menu.value(DiagnosticsMenu.date($0.time), $0.count.formatted()) }
            return [menu.card(rows.isEmpty ? [menu.value("No withdrawals recorded")] : rows)]
        }
    }
}
