import UIKit

final class DiagnosticsAccountPage: DiagnosticsMenuPage {
    private let checks: DiagnosticsCheckStore
    private let onRepair: () -> Void
    private let checkTask = DiagnosticsTapTask()
    private var accountFacts = DiagnosticsAccountFacts(token: nil, renewal: nil)

    init(checks: DiagnosticsCheckStore, onRepair: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.checks = checks
        self.onRepair = onRepair
        super.init(title: String(localized: .Diagnostics.accountTitle), onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        accountFacts = checks.readAccountFacts()
        super.viewWillAppear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if checkTask.cancel() { checks.cancelAccountCheck() }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let attempt = checks.accountAttempt
        let checking = attempt.outcome == .status(.checking)
        let checkAgain = attempt.time != nil && !checking
        let card = menu.card([
            membership(attempt, menu: menu),
            menu.action(checkAgain ? String(localized: .Diagnostics.deviceCheckAgain) : String(localized: .Diagnostics.checkAccount), enabled: !checkTask.isRunning && !checking) {
                [weak self] in self?.checkAccount()
            },
        ])
        let signIn = menu.section(String(localized: .Diagnostics.signInHeading), [
            menu.value(String(localized: .Diagnostics.lastRenewal), date(accountFacts.lastRenewal)),
            menu.value(String(localized: .Diagnostics.nextExpiry), date(accountFacts.expiry)),
        ])
        let repair = menu.link(String(localized: .Diagnostics.repairOptions), symbol: "wrench.and.screwdriver", onTap: onRepair)
        return [card, menu.gap] + signIn + [menu.note(String(localized: .Diagnostics.renewsSignIn)),
                                           menu.gap, menu.card([repair])]
    }

    private func membership(_ attempt: DiagnosticsCheckAttempt<AccountClient.DeviceMembership>, menu: DiagnosticsMenu) -> MenuBox {
        let lastChecked = attempt.time.map { String(localized: .Diagnostics.lastCheckedAt(time: DiagnosticsMenu.date($0))) }
        switch attempt.outcome {
        case let .status(status):
            return menu.status(status.title, detail: status == .checking ? nil : lastChecked, symbol: "info.circle")
        case let .answered(result):
            let confirmed = result == .confirmed
            return menu.status(result.diagnosticsTitle, detail: lastChecked,
                symbol: confirmed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                tone: confirmed ? .positive : .warning)
        }
    }

    private func checkAccount() {
        checkTask.start { [weak self, checks] in
            await checks.checkAccount()
            guard !Task.isCancelled, let self else { return }
            accountFacts = checks.readAccountFacts()
            refresh()
        }
    }

    private func date(_ fact: DiagnosticsMeasurement<Date>) -> String {
        if case let .recorded(value) = fact { return DiagnosticsMenu.date(value) }
        return DiagnosticsStatus.notRecorded.title
    }
}
