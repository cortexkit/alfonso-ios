import Observation
import UIKit

@MainActor @Observable
final class DiagnosticsOverview {
    private struct Rows: Equatable {
        let computers: [DiagnosticsComputerFacts]
        let account: String
        let notifications: AppPermissionStatus?
    }

    private let computers: DiagnosticsComputerStore
    private let checks: DiagnosticsCheckStore
    private let readNotificationPermission: () async -> AppPermissionStatus?
    private let onNavigate: (DiagnosticsRoute) -> Void
    private let build: String
    private var notificationPermission: AppPermissionStatus?
    @ObservationIgnored private var connectionUpdates: Task<Void, Never>?
    @ObservationIgnored private var permissionRead: Task<Void, Never>?

    init(computers: DiagnosticsComputerStore, checks: DiagnosticsCheckStore,
         readNotificationPermission: @escaping () async -> AppPermissionStatus?,
         build: String, onNavigate: @escaping (DiagnosticsRoute) -> Void) {
        self.computers = computers
        self.checks = checks
        self.readNotificationPermission = readNotificationPermission
        self.build = build
        self.onNavigate = onNavigate
    }

    func appear() {
        guard connectionUpdates == nil else { return }
        // The stream delivers the initial local snapshot and subsequent transport changes.
        connectionUpdates = Task { [computers] in await computers.observeConnections() }
        readPermission()
    }

    func returnToForeground() {
        if connectionUpdates != nil { readPermission() }
    }

    func disappear() {
        connectionUpdates?.cancel()
        connectionUpdates = nil
        permissionRead?.cancel()
        permissionRead = nil
    }

    private func readPermission() {
        permissionRead?.cancel()
        permissionRead = Task { [weak self, readNotificationPermission] in
            let permission = await readNotificationPermission()
            guard !Task.isCancelled else { return }
            self?.notificationPermission = permission
        }
    }

    private var rows: Rows {
        let account = switch checks.accountAttempt.outcome {
        case let .status(status): status.title
        case let .answered(result): result.diagnosticsTitle
        }
        return Rows(computers: computers.rows, account: account, notifications: notificationPermission)
    }

    func renderToken() -> MenuRenderToken { MenuRenderToken(rows) }

    func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let rows = self.rows
        let computers = rows.computers.isEmpty ? [menu.value(DiagnosticsStatus.notPaired.title)] : rows.computers.map { computer in
            let detail = computer.lastAttempt.map { "\($0.title): \($0.result) · \(DiagnosticsMenu.date($0.time))" }
            return menu.link(computer.name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: .Diagnostics.computerWithoutName), symbol: "desktopcomputer",
                detail: detail, value: computer.liveConnection.title,
                valueTone: computer.liveConnection == .status(.notAnswering) ? .warning : .neutral) { [onNavigate] in
                    onNavigate(.computer(computer.key))
                }
        }
        let notifications = switch rows.notifications {
        case .notAllowed?: String(localized: .Diagnostics.notificationsOff)
        case let permission?: permission.title
        case nil: DiagnosticsStatus.notChecked.title
        }
        let phone = [
            menu.link(String(localized: .Diagnostics.accountTitle), symbol: "person.crop.circle", value: rows.account) { [onNavigate] in onNavigate(.account) },
            menu.link(String(localized: .Diagnostics.setNotifications), symbol: "bell", value: notifications,
                      valueTone: rows.notifications == .notAllowed ? .warning : .neutral) { [onNavigate] in onNavigate(.notifications) },
            menu.link(String(localized: .Diagnostics.messagesAndFiles), symbol: "bubble.left.and.bubble.right") { [onNavigate] in onNavigate(.messagesAndFiles) },
            menu.link(String(localized: .Diagnostics.avatarsTitle), symbol: "face.smiling") { [onNavigate] in onNavigate(.avatars) },
        ]
        let log = menu.link(String(localized: .Diagnostics.diagLog), symbol: "doc.text", detail: String(localized: .Diagnostics.logRowText)) {
            [onNavigate] in onNavigate(.connectionLog)
        }
        let repair = menu.link(String(localized: .Diagnostics.repairOptions), symbol: "wrench.and.screwdriver") {
            [onNavigate] in onNavigate(.repairOptions)
        }
        let footer = SettingsRows.text(build, font: SettingsRows.detailFont(category), color: PaperPalette.inkSoft,
                                      width: width, alignment: .center)
        let ruleInset = SettingsRows.inset + SettingsRows.iconColumn
        return menu.section(String(localized: .Diagnostics.computersHeading), computers, ruleInset: ruleInset) + [menu.gap]
            + menu.section(String(localized: .Diagnostics.onThisPhone), phone, ruleInset: ruleInset) + [menu.gap]
            + menu.section(String(localized: .Diagnostics.supportHeading), [log, repair], ruleInset: ruleInset)
            + [footer.inset(top: 16, bottom: 8, width: width, centered: true)]
    }

    deinit {
        connectionUpdates?.cancel()
        permissionRead?.cancel()
    }
}
