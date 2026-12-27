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
        super.init(title: String(localized: .Diagnostics.setNotifications), read: read, onBack: onBack)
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
        case .registered: String(localized: .Diagnostics.registeredWithIos)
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
            menu.link(history.title, value: history.count.map { SentenceValues().count($0) } ?? DiagnosticsStatus.notRecorded.title) { [weak self] in
                self?.onHistory(history)
            }
        }
        return [permission, menu.gap] + menu.section(String(localized: .Diagnostics.deliveryHeading), [
            menu.value(String(localized: .Diagnostics.registrationLabel), registration),
            menu.value(String(localized: .Diagnostics.registrationTime), lastRegistration),
        ] + delivery) + [menu.note(String(localized: .Diagnostics.deliveryNote))]
    }

    private func permissionRows(_ menu: DiagnosticsMenu) -> [MenuBox] {
        switch snapshot?.permission {
        case .notAllowed:
            [menu.status(String(localized: .Diagnostics.notificationsOffTitle), detail: String(localized: .Diagnostics.notificationsOffText),
                         symbol: "exclamationmark.triangle.fill", tone: .warning),
             menu.action(String(localized: .Diagnostics.openIosSettings)) { [weak self] in self?.permissions.openSettings() }]
        case .notAsked:
            [menu.status(AppPermissionStatus.notAsked.title, detail: String(localized: .Diagnostics.notificationsAskText),
                         symbol: "bell"),
             menu.action(String(localized: .Diagnostics.allowNotifications), enabled: !requestTask.isRunning) { [weak self] in self?.requestPermission() }]
        case let permission?:
            [menu.status(permission.title, detail: String(localized: .Diagnostics.permissionNote), symbol: "bell")]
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
        case .delivered: String(localized: .Diagnostics.deliveredTitle)
        case .unreadable: String(localized: .Diagnostics.unreadableTitle)
        case .withdrawn: String(localized: .Diagnostics.withdrawnTitle)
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
            let rows = dates.map { menu.value(String(localized: .Diagnostics.deliveredLabel), DiagnosticsMenu.date($0)) }
            return [menu.card(rows.isEmpty ? [menu.value(String(localized: .Diagnostics.noNotifications))] : rows),
                    menu.note(String(localized: .Diagnostics.notificationCenterNote))]
        case let .unreadable(entries):
            guard let entries else { return [menu.card([menu.value(DiagnosticsStatus.notRecorded.title)])] }
            let rows = entries.map { menu.described(DiagnosticsMenu.date($0.time), detail: $0.reason) }
            return [menu.card(rows.isEmpty ? [menu.value(String(localized: .Diagnostics.noFailures))] : rows)]
        case let .withdrawn(entries):
            let rows = entries.map { menu.value(DiagnosticsMenu.date($0.time), SentenceValues().count($0.count)) }
            return [menu.card(rows.isEmpty ? [menu.value(String(localized: .Diagnostics.noWithdrawals))] : rows)]
        }
    }
}
