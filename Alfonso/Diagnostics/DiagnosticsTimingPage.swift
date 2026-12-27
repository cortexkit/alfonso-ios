import UIKit

final class DiagnosticsTimingPage: DiagnosticsComputerSnapshotPage {
    private let readApproval: () -> DiagnosticsApprovalReadiness

    init(key: String, computers: DiagnosticsComputerStore, readApproval: @escaping () -> DiagnosticsApprovalReadiness,
         onBack: @escaping () -> Void) {
        self.readApproval = readApproval
        super.init(title: String(localized: .Diagnostics.connectionTiming), key: key, computers: computers, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        guard let computer else { return [menu.card([menu.value(DiagnosticsStatus.notPaired.title)])] }
        let timings = computer.timings
        var sections = menu.section(String(localized: .Diagnostics.connectionSetup), setupRows(timings?.setup, menu: menu))
        sections += [menu.gap] + menu.section(String(localized: .Diagnostics.lastRead), requestRows(timings?.lastRead, menu: menu))
        sections += [menu.gap] + menu.section(String(localized: .Diagnostics.lastChange), requestRows(timings?.lastChange, menu: menu))
        let slowRows = timings?.slowCalls.reversed().map {
            menu.value(DiagnosticsMenu.date($0.finishedAt), DiagnosticsMenu.milliseconds($0.milliseconds))
        } ?? []
        sections += [menu.gap] + menu.section(String(localized: .Diagnostics.slowRequests), slowRows.isEmpty
            ? [menu.value(DiagnosticsStatus.notRecorded.title)] : slowRows)
        sections += [menu.gap] + menu.section(String(localized: .Diagnostics.approvalsHeading), [menu.value(String(localized: .Diagnostics.approvalReadiness), readApproval().title)])
        return sections
    }

    private func setupRows(_ setup: DiagnosticsMeasurement<SessionSetupTimings>?, menu: DiagnosticsMenu) -> [MenuBox] {
        guard case let .recorded(timing)? = setup else { return [menu.value(DiagnosticsStatus.notRecorded.title)] }
        return [
            menu.value(String(localized: .Diagnostics.timingReplied), DiagnosticsMenu.milliseconds(timing.helloMs)),
            menu.value(String(localized: .Diagnostics.timingVerified), timing.appAttestMs.map { DiagnosticsMenu.milliseconds($0) }
                ?? DiagnosticsStatus.notRecorded.title),
            menu.value(String(localized: .Diagnostics.timingSentActions), DiagnosticsMenu.milliseconds(timing.localCatalogSentMs)),
            menu.value(String(localized: .Diagnostics.timingReceivedActions), DiagnosticsMenu.milliseconds(timing.peerCatalogAppliedMs)),
            menu.value(String(localized: .Diagnostics.timingReady), DiagnosticsMenu.milliseconds(timing.readyMs)),
        ]
    }

    private func requestRows(_ request: DiagnosticsMeasurement<DiagnosticsCallTiming>?, menu: DiagnosticsMenu) -> [MenuBox] {
        guard case let .recorded(timing)? = request else { return [menu.value(DiagnosticsStatus.notRecorded.title)] }
        return [
            menu.value(String(localized: .Diagnostics.timingTotal), DiagnosticsMenu.milliseconds(timing.totalMilliseconds)),
            menu.value(String(localized: .Diagnostics.timingWait), DiagnosticsMenu.milliseconds(timing.admissionMilliseconds)),
            menu.value(String(localized: .Diagnostics.timingRoundTrip), DiagnosticsMenu.milliseconds(timing.roundTripMilliseconds)),
            menu.value(String(localized: .Diagnostics.timingQueued), DiagnosticsMenu.milliseconds(timing.queuedMilliseconds)),
            menu.value(String(localized: .Diagnostics.timingHandling), DiagnosticsMenu.milliseconds(timing.handlingMilliseconds)),
        ]
    }
}
