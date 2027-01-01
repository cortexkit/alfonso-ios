import Observation
import SignedKit
import UIKit

@MainActor
final class OperatorPresencePresentation {
    private let computers: () -> [OperatorPresenceService.Computer]
    private let approvals: OperatorPresenceService.Approvals
    private let standings: ApprovalStandings?
    private let standingPage = UUID()
    private weak var root: UIViewController?
    private var phase: UIScene.ActivationState = .unattached
    private var running = true
    private var transitioning = false
    private var retry: Task<Void, Never>?
    private var sheet: OperatorPresenceSheet?
    private weak var notCounted: PresenceNotCountedSheet?
    private let toasts = ToastCenter()
    private var toastHost: ToastHostView?
    private var queuedToast: String?
    private let closedDefaults: UserDefaults
    private let timing: OperatorPresenceService.Timing
    private let confirmationTaps: PendingLink<ConfirmationTap>?
    private let machineIDs: () -> [String: String]
    private lazy var service = OperatorPresenceService(approvals: approvals, timing: timing, closedDefaults: closedDefaults,
                                                       machineIDs: machineIDs, standingOwner: { [weak self] in self?.standings?.owners[$0] }) { [weak self] in
        self?.showToast($0)
    }

    convenience init(environment: AppEnvironment, root: UIViewController,
                     confirmationTaps: PendingLink<ConfirmationTap>? = nil) {
        self.init(root: root, approvals: .registry(.shared), confirmationTaps: confirmationTaps,
                  standings: ConfigConsentKeyRegistry.shared.approvalStandings, computers: {
            environment.computerClients.map(OperatorPresenceService.Computer.init)
        })
    }

    init(root: UIViewController, approvals: OperatorPresenceService.Approvals, closedDefaults: UserDefaults = AppStores.current.settings,
         timing: OperatorPresenceService.Timing = .init(),
         confirmationTaps: PendingLink<ConfirmationTap>? = nil,
         machineIDs: @escaping () -> [String: String] = { ComputerMachineIDs.load() },
         standings: ApprovalStandings? = nil,
         computers: @escaping () -> [OperatorPresenceService.Computer]) {
        self.closedDefaults = closedDefaults
        self.timing = timing
        self.machineIDs = machineIDs
        self.computers = computers
        self.approvals = approvals
        self.standings = standings
        self.root = root
        self.confirmationTaps = confirmationTaps
        // A withdrawal can arrive while a tap still waits in the link.
        if let confirmationTaps { ConfirmationWithdrawals.shared.register(confirmationTaps) }
        observe()
        observeConfirmationTaps()
    }

    func updateState(_ state: UIScene.ActivationState) {
        phase = state
        let foreground = state == .foregroundInactive || state == .foregroundActive
        if !foreground {
            // Do not leave a request in the system's background snapshot.
            sheet?.viewIfLoaded?.isHidden = true
            sheet?.stopCountdown()
            standings?.front(standingPage)
            retry?.cancel()
            retry = nil
            toasts.dismiss()
        }
        service.setForeground(foreground)
        refresh()
        if let message = queuedToast, state == .foregroundActive { showToast(message) }
    }

    func stop() {
        updateState(.background)
        running = false
        service.stop()
        toastHost?.removeFromSuperview()
        toastHost = nil
    }

    private func observe() {
        guard running else { return }
        var update: (OperatorPresencePrompt, ApprovalStanding.Standing, String)?
        let visibleComputers = withObservationTracking {
            if let prompt = service.current {
                _ = machineIDs()
                update = (prompt, standings?.owners[prompt.computer.id]?.standing ?? .notKnown, prompt.computerName)
            }
            _ = service.notCounted
            return computers()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.refresh()
            }
        }
        service.setComputers(visibleComputers)
        if let (prompt, standing, name) = update {
            service.updateStanding(standing, on: prompt, words: .onThisDevice(computer: name))
            sheet?.refresh()
        }
    }

    /// Hands this scene's newest verified alert tap to the service. The tap
    /// changes no tab and pops no screen; it only marks which request the
    /// live watch should bring forward.
    private func observeConfirmationTaps() {
        guard running, let confirmationTaps else { return }
        let tap = withObservationTracking {
            confirmationTaps.value
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeConfirmationTaps() }
        }
        guard let tap else { return }
        confirmationTaps.value = nil
        service.expect(tap)
    }

    private func refresh() {
        guard running, !transitioning else { return }
        let inBackground = phase == .background || phase == .unattached
        let current = inBackground ? nil : service.current
        if let sheet {
            if current === sheet.prompt, sheet.presentingViewController != nil {
                sheet.viewIfLoaded?.isHidden = false
                showStanding(for: sheet.prompt)
                return
            }
            standings?.front(standingPage)
            guard sheet.presentingViewController != nil else {
                self.sheet = nil
                refresh()
                return
            }
            transitioning = true
            sheet.dismiss(animated: !inBackground) { [weak self] in
                self?.sheet = nil
                self?.transitioning = false
                self?.refresh()
            }
            return
        }
        guard phase == .foregroundActive, let root, current != nil || (notCounted == nil && !service.notCounted.isEmpty) else {
            retry?.cancel()
            retry = nil
            return
        }
        guard let presenter = RootPairingBatchPresentation.topPresenter(from: root) else {
            retryPresentation()
            return
        }
        retry?.cancel()
        retry = nil
        guard let current else { return showNotCounted(over: presenter) }
        current.wasPresented = true
        showStanding(for: current)
        let sheet = OperatorPresenceSheet(prompt: current, category: presenter.traitCollection.preferredContentSizeCategory,
                                          window: presenter.view.window) { [weak self, weak current] in
            guard let current else { return }
            self?.service.perform($0, on: current)
        }
        self.sheet = sheet
        transitioning = true
        presenter.present(sheet, animated: true) { [weak self, weak current] in
            self?.transitioning = false
            if let current, self?.service.current === current { self?.service.stands(current) }
            self?.refresh()
        }
    }

    private func showStanding(for prompt: OperatorPresencePrompt) {
        guard let standings else { return }
        // Face ID makes this scene inactive, but the sheet is still in front.
        standings.front(standingPage, computer: prompt.computer.id, page: .verify(request: prompt.request.id))
        service.updateStanding(standings.owners[prompt.computer.id]?.standing ?? .notKnown, on: prompt,
                               words: .onThisDevice(computer: prompt.computerName))
    }

    /// An open question goes first: it has little time, and this waits for the person.
    private func showNotCounted(over presenter: UIViewController) {
        guard let notice = service.notCounted.first else { return }
        let sheet = PresenceNotCountedSheet(notice) { [weak self] in
            self?.service.closeNotCounted()
            self?.refresh()
        }
        notCounted = sheet
        presenter.present(sheet, animated: true)
    }

    private func retryPresentation() {
        guard retry == nil else { return }
        // A system picker or a transition can briefly leave no presenter.
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.retry = nil
            self?.refresh()
        }
    }

    private func showToast(_ message: String) {
        guard phase == .foregroundActive, let window = root?.viewIfLoaded?.window else {
            queuedToast = message
            return
        }
        queuedToast = nil
        // A presence sheet can end above a modal, where the root's ordinary
        // toast host would be covered. Use the same card above the stack.
        let host = toastHost ?? ToastHostView(toasts: toasts, onOpen: { _ in })
        if host.superview !== window {
            host.frame = window.bounds
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(host)
            toastHost = host
        } else {
            window.bringSubviewToFront(host)
        }
        toasts.show(message)
    }
}
