import UIKit

@MainActor
class DiagnosticsComputerSnapshotPage: DiagnosticsMenuPage {
    let key: String
    let computers: DiagnosticsComputerStore
    private var connectionUpdates: Task<Void, Never>?

    var computer: DiagnosticsComputerFacts? { computers.rows.first { $0.key == key } }

    init(title: String, key: String, computers: DiagnosticsComputerStore, onBack: @escaping () -> Void) {
        self.key = key
        self.computers = computers
        super.init(title: title, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard connectionUpdates == nil else { return }
        // The connection stream delivers an initial event as well as later path changes.
        connectionUpdates = Task { [computers] in
            await computers.observeConnections()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        connectionUpdates?.cancel()
        connectionUpdates = nil
    }

    deinit { connectionUpdates?.cancel() }
}

final class DiagnosticsComputerPage: DiagnosticsComputerSnapshotPage {
    private let checks: DiagnosticsCheckStore
    private let connectionTask = DiagnosticsTapTask()
    private let internetTask = DiagnosticsTapTask()
    private let onNavigate: (DiagnosticsRoute) -> Void

    init(key: String, computers: DiagnosticsComputerStore, checks: DiagnosticsCheckStore,
         onNavigate: @escaping (DiagnosticsRoute) -> Void, onBack: @escaping () -> Void) {
        self.checks = checks
        self.onNavigate = onNavigate
        let name = computers.rows.first { $0.key == key }?.name.flatMap { $0.isEmpty ? nil : $0 }
        super.init(title: name ?? String(localized: .Diagnostics.computerWithoutName), key: key, computers: computers, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if connectionTask.cancel() { computers.cancelCheck(for: key) }
        if internetTask.cancel() { checks.cancelInternetCheck() }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        guard let computer else { return [menu.card([menu.value(DiagnosticsStatus.notPaired.title)])] }

        return [connectionCard(computer, menu: menu), menu.gap]
            + menu.section(String(localized: .Diagnostics.lastAttempt), lastDial(computer, menu: menu))
            + [menu.gap] + menu.section(String(localized: .Diagnostics.moreChecks), moreChecks(menu))
            + [menu.note(String(localized: .Diagnostics.internetTestNote))]
    }

    private func connectionCard(_ computer: DiagnosticsComputerFacts, menu: DiagnosticsMenu) -> MenuBox {
        let live = computer.liveConnection
        let banner: MenuBox
        switch live {
        case .status(.notAnswering):
            let name = computer.name.flatMap { $0.isEmpty ? nil : $0 }
            banner = menu.status(live.title, detail: String(localized: .Diagnostics.makeSureAwake(computer: name)),
                                 symbol: "exclamationmark.triangle.fill", tone: .warning)
        case .status:
            banner = menu.status(live.title, symbol: "info.circle")
        case let .path(_, localNetworkUnavailable):
            banner = menu.status(live.title, detail: localNetworkUnavailable ? String(localized: .Diagnostics.localNetworkUnavailable) : nil,
                                 symbol: "checkmark.circle.fill", tone: .positive)
        }
        let enabled = !connectionTask.isRunning && computer.checkStatus != .checking
        var rows = [banner, menu.action(String(localized: .Diagnostics.checkConnection), enabled: enabled) { [weak self] in self?.check(.connection) }]
        if computer.canCheckDirectConnection {
            rows.append(menu.action(String(localized: .Diagnostics.testDirectConnection), enabled: enabled) { [weak self] in
                self?.check(.directConnection)
            })
        }
        if let attempt = computer.lastAttempt {
            rows.append(menu.value(attempt.title, attempt.result))
            rows.append(menu.value(attempt.outcome.status == .checking ? String(localized: .Diagnostics.startedCheck) : String(localized: .Diagnostics.lastChecked),
                                   DiagnosticsMenu.date(attempt.time)))
        } else {
            rows.append(menu.value(String(localized: .Diagnostics.lastCheck), DiagnosticsStatus.notChecked.title))
        }
        return menu.card(rows)
    }

    private func lastDial(_ computer: DiagnosticsComputerFacts, menu: DiagnosticsMenu) -> [MenuBox] {
        var rows: [MenuBox]
        if case let .recorded(trace)? = computer.timings?.lastDialTrace {
            rows = [menu.value(String(localized: .Diagnostics.attemptStarted), DiagnosticsMenu.date(trace.startedAt))]
            if trace.wasSuspended { rows.append(menu.value(String(localized: .Diagnostics.connectionAttempt), String(localized: .Diagnostics.attemptInterrupted), tone: .warning)) }
            rows += trace.phases.map { phase in
                let duration = DiagnosticsMenu.milliseconds(phase.milliseconds)
                return menu.value(phase.kind.title, phase.failed ? String(localized: .Diagnostics.phaseFailed) + " · " + duration : duration,
                                  tone: phase.failed ? .warning : .neutral)
            }
        } else {
            rows = [menu.value(DiagnosticsStatus.notRecorded.title)]
        }
        rows.append(menu.link(String(localized: .Diagnostics.connectionTiming)) { [onNavigate, key] in onNavigate(.connectionTiming(key)) })
        return rows
    }

    private func moreChecks(_ menu: DiagnosticsMenu) -> [MenuBox] {
        let attempt = checks.internetAttempt
        let enabled = !internetTask.isRunning && attempt.outcome != .status(.checking)
        var rows = [menu.action(String(localized: .Diagnostics.testInternet), symbol: "globe", enabled: enabled) { [weak self] in
            self?.testInternet()
        }]
        switch attempt.outcome {
        case let .status(status):
            rows.append(menu.value(String(localized: .Diagnostics.internetTest), status.title))
        case let .answered(result):
            rows.append(menu.value(String(localized: .Diagnostics.internetAccess), result.https.diagnosticsStatus?.title ?? String(localized: .Diagnostics.reachedCortexkit)))
            rows.append(menu.value(String(localized: .Diagnostics.connectionUpgrade), result.webSocket.diagnosticsStatus?.title ?? String(localized: .Diagnostics.upgradeSucceeded)))
        }
        if let time = attempt.time, attempt.outcome != .status(.checking) {
            rows.append(menu.value(String(localized: .Diagnostics.lastTested), DiagnosticsMenu.date(time)))
        }
        rows.append(menu.link(String(localized: .Diagnostics.diagLog), symbol: "doc.text") { [onNavigate] in onNavigate(.connectionLog) })
        return rows
    }

    private func check(_ kind: DiagnosticsConnectionAttempt.Kind) {
        connectionTask.start { [computers, key] in await computers.checkConnection(for: key, kind: kind) }
    }

    private func testInternet() {
        internetTask.start { [checks] in await checks.testInternetAccess() }
    }
}
