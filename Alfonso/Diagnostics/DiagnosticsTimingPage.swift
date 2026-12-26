import UIKit

final class DiagnosticsTimingPage: DiagnosticsComputerSnapshotPage {
    private let readApproval: () -> DiagnosticsApprovalReadiness

    init(key: String, computers: DiagnosticsComputerStore, readApproval: @escaping () -> DiagnosticsApprovalReadiness,
         onBack: @escaping () -> Void) {
        self.readApproval = readApproval
        super.init(title: "Connection timing", key: key, computers: computers, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        guard let computer else { return [menu.card([menu.value(DiagnosticsStatus.notPaired.title)])] }
        let timings = computer.timings
        var sections = menu.section("Connection setup", setupRows(timings?.setup, menu: menu))
        sections += [menu.gap] + menu.section("Last read", requestRows(timings?.lastRead, menu: menu))
        sections += [menu.gap] + menu.section("Last change", requestRows(timings?.lastChange, menu: menu))
        let slowRows = timings?.slowCalls.reversed().map {
            menu.value(DiagnosticsMenu.date($0.finishedAt), DiagnosticsMenu.milliseconds($0.milliseconds))
        } ?? []
        sections += [menu.gap] + menu.section("Slow requests", slowRows.isEmpty
            ? [menu.value(DiagnosticsStatus.notRecorded.title)] : slowRows)
        sections += [menu.gap] + menu.section("Approvals", [menu.value("Approval readiness", readApproval().title)])
        return sections
    }

    private func setupRows(_ setup: DiagnosticsMeasurement<SessionSetupTimings>?, menu: DiagnosticsMenu) -> [MenuBox] {
        guard case let .recorded(timing)? = setup else { return [menu.value(DiagnosticsStatus.notRecorded.title)] }
        return [
            menu.value("Computer replied", DiagnosticsMenu.milliseconds(timing.helloMs)),
            menu.value("App verification", timing.appAttestMs.map { DiagnosticsMenu.milliseconds($0) }
                ?? DiagnosticsStatus.notRecorded.title),
            menu.value("Sent available actions", DiagnosticsMenu.milliseconds(timing.localCatalogSentMs)),
            menu.value("Received available actions", DiagnosticsMenu.milliseconds(timing.peerCatalogAppliedMs)),
            menu.value("Connection ready", DiagnosticsMenu.milliseconds(timing.readyMs)),
        ]
    }

    private func requestRows(_ request: DiagnosticsMeasurement<DiagnosticsCallTiming>?, menu: DiagnosticsMenu) -> [MenuBox] {
        guard case let .recorded(timing)? = request else { return [menu.value(DiagnosticsStatus.notRecorded.title)] }
        return [
            menu.value("Total time", DiagnosticsMenu.milliseconds(timing.totalMilliseconds)),
            menu.value("Wait before sending", DiagnosticsMenu.milliseconds(timing.admissionMilliseconds)),
            menu.value("Round trip", DiagnosticsMenu.milliseconds(timing.roundTripMilliseconds)),
            menu.value("Queued", DiagnosticsMenu.milliseconds(timing.queuedMilliseconds)),
            menu.value("Handling", DiagnosticsMenu.milliseconds(timing.handlingMilliseconds)),
        ]
    }
}
