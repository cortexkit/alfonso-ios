import UIKit
import OSLog

/// The live reporter has no simulator implementation: paired simulators are not phones.
@MainActor
final class PhonePresenceReporter {
    #if targetEnvironment(simulator)
    init(computers: @escaping () -> [PresenceDelivery.Computer]) {}
    func setSceneActive(_ active: Bool) {}
    func setLocked(_ locked: Bool) {}
    func setChat(agentID: String?) {}
    func setCovered(_ covered: Bool) {}
    #else
    private var decision = PhonePresenceDecision()
    private var covered = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundTimeout: Task<Void, Never>?
    private var backgroundWindowID: UUID?
    private let delivery: PresenceDelivery
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "Presence")

    init(computers: @escaping () -> [PresenceDelivery.Computer]) {
        delivery = PresenceDelivery(computers: computers, refusal: { code in
            Self.log.debug("Presence refused: \(code, privacy: .public)")
        }, attempt: { computer, report in
            let data = try await computer.client.call(method: FedOperation.presenceReport.rawValue, params: report.params)
            _ = try JSONDecoder().decode(PhonePresenceReceipt.self, from: data)
        })
        delivery.onIdle = { [weak self] in self?.endBackgroundWindow() }
    }

    func setSceneActive(_ active: Bool) {
        let wasActive = decision.sceneActive
        decision.sceneActive = active
        if active {
            decision.locked = !UIApplication.shared.isProtectedDataAvailable
            endBackgroundWindow()
        } else if wasActive {
            beginBackgroundWindow()
        }
        report()
    }

    func setLocked(_ locked: Bool) {
        decision.locked = locked
        if locked { beginBackgroundWindow() }
        report()
    }

    func setChat(agentID: String?) {
        decision.focusedAgentID = agentID
        decision.chatPageOnScreen = agentID != nil
        report()
    }

    func setCovered(_ covered: Bool) {
        self.covered = covered
        report()
    }

    private func report() {
        var visible = decision
        if covered { visible.chatPageOnScreen = false }
        delivery.update(visible.report)
    }

    private func beginBackgroundWindow() {
        guard backgroundTask == .invalid else { return }
        let windowID = UUID()
        backgroundWindowID = windowID
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Presence") { [weak self] in
            Task { @MainActor in
                self?.expireBackgroundWindow(windowID)
            }
        }
        backgroundTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireBackgroundWindow(windowID)
        }
    }

    private func expireBackgroundWindow(_ windowID: UUID) {
        // An expiry queued before reactivation must not stop foreground refreshes.
        guard backgroundWindowID == windowID,
              !decision.sceneActive || decision.locked else { return }
        delivery.cancelPending()
        endBackgroundWindow()
    }

    private func endBackgroundWindow() {
        backgroundTimeout?.cancel()
        backgroundTimeout = nil
        backgroundWindowID = nil
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif
}
