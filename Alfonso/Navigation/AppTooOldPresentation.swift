import Observation
import UIKit

/// Decides whether the window shows the strip or the whole screen once a
/// service has said that this version of the app is too old.
@MainActor
final class AppTooOldPresentation {
    /// What the choice depends on, read again each second while it matters.
    struct Facts: Equatable {
        var hasComputers = true
        var isConnected = false
        var isInCall = false
        var accountIsDeleted = false
    }

    /// How long no computer may be connected before the whole screen takes
    /// over. The app connects anew at launch, after the background and at
    /// every change of network, and each time takes a few seconds.
    static let patience: Duration = .seconds(10)

    private let appTooOld: AppTooOld
    private weak var window: AppWindow?
    private let facts: () -> Facts
    private let now: () -> ContinuousClock.Instant
    private var disconnectedSince: ContinuousClock.Instant?
    private var isForeground = false
    private var running = true
    private var watching: Task<Void, Never>?

    convenience init(environment: AppEnvironment, window: AppWindow) {
        self.init(appTooOld: .shared, window: window) {
            let computers = environment.computerClients
            return Facts(hasComputers: !computers.isEmpty,
                         isConnected: computers.contains { $0.client.presenceSessionSerial() != nil },
                         isInCall: CallCoordinator.hasRunningCall,
                         accountIsDeleted: environment.deletionGate.isDeleted)
        }
    }

    init(appTooOld: AppTooOld, window: AppWindow, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
         facts: @escaping () -> Facts) {
        self.appTooOld = appTooOld
        self.window = window
        self.now = now
        self.facts = facts
        observe()
    }

    func updateState(_ state: UIScene.ActivationState) {
        let foreground = state == .foregroundActive
        guard running, foreground != isForeground else { return }
        isForeground = foreground
        // The time spent in the background says nothing about the computers.
        disconnectedSince = nil
        watch()
    }

    func stop() {
        running = false
        watching?.cancel()
        watching = nil
    }

    private func observe() {
        guard running else { return }
        withObservationTracking { _ = appTooOld.isTooOld } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.watch()
            }
        }
    }

    /// Connections aren't observable from the main actor, so they are looked
    /// at each second, and only in this rare state.
    private func watch() {
        watching?.cancel()
        watching = nil
        guard running, isForeground, appTooOld.isTooOld else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func refresh() {
        guard running, appTooOld.isTooOld, let window else { return }
        let facts = facts()
        let time = now()
        if facts.isConnected { disconnectedSince = nil }
        else if disconnectedSince == nil { disconnectedSince = time }
        let waited = disconnectedSince.map { time - $0 >= Self.patience } ?? false
        window.tooOldNotice = Self.notice(facts, waited: waited || window.tooOldNotice == .screen)
    }

    /// `waited` is whether the computers have had their time to connect.
    static func notice(_ facts: Facts, waited: Bool) -> AppWindow.TooOldNotice {
        // A call goes on without these services. The page of a deleted account
        // says something the person has to know, and holds the only way on.
        if facts.isConnected || facts.isInCall || facts.accountIsDeleted { return .bar }
        return waited || !facts.hasComputers ? .screen : .bar
    }
}

/// Where "Update" leads.
@MainActor
enum AppUpdateLink {
    static let appStore = URL(string: "https://apps.apple.com/app/id6794609541")!
    static let testFlight = URL(string: "itms-beta://")!

    /// A TestFlight build updates in TestFlight; the App Store may hold an
    /// older version, or none.
    static func open(
        readReceipt: () async -> ExperimentEligibility.Receipt = ExperimentEligibility.readAppTransaction,
        openURL: (URL) async -> Bool = { await UIApplication.shared.open($0) }
    ) async {
        if await readReceipt() == .sandbox, await openURL(testFlight) { return }
        _ = await openURL(appStore)
    }
}
