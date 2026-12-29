import UIKit

/// Work scoped to one normal root, never to a launch fixture.
@MainActor
final class RootSurfaceDuties {
    @MainActor
    struct Actions {
        let useRichTextMetrics: @MainActor () async -> Void
        let watchNetworkPath: @MainActor (AppEnvironment) async -> Void
        let renewDeviceToken: @MainActor () async -> Void
        let refreshDeviceApprovals: @MainActor (AppEnvironment) async -> Void
        let prefetchModelChoices: @MainActor (AppEnvironment) -> Void
        let migrateKeychain: @MainActor () -> Void

        static let live = Actions(
            useRichTextMetrics: { await OccipitalEngine.shared.useRichTextMetrics() },
            watchNetworkPath: { await $0.watchNetworkPath() },
            renewDeviceToken: { await DeviceTokenRenewal.shared.trigger() },
            refreshDeviceApprovals: { environment in
                async let deletion: Void? = environment.accountDeletion?.refresh()
                await environment.refreshDeviceApprovals()
                _ = await deletion
            },
            prefetchModelChoices: { $0.prefetchModelChoices() },
            migrateKeychain: { PrivateKeychainMigration.startIfUnlocked() })

        /// For a root whose computers are in the app itself: no network to
        /// watch, no account, and no keychain items of earlier versions.
        static let withoutAccountOrNetwork = Actions(
            useRichTextMetrics: live.useRichTextMetrics, watchNetworkPath: { _ in }, renewDeviceToken: {},
            refreshDeviceApprovals: { _ in }, prefetchModelChoices: live.prefetchModelChoices, migrateKeychain: {})
    }

    private let environment: AppEnvironment
    private let actions: Actions
    private var phase: UIScene.ActivationState?
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(environment: AppEnvironment, state: UIScene.ActivationState, actions: Actions) {
        self.environment = environment
        self.actions = actions
        run(actions.useRichTextMetrics)
        run { await actions.watchNetworkPath(environment) }
        refreshAtEntry()
        run { actions.prefetchModelChoices(environment) }
        updateState(state)
    }

    func updateState(_ state: UIScene.ActivationState) {
        let next = state == .unattached ? .background : state
        let previous = phase
        guard previous != next else { return }
        phase = next
        let isActive = next == .foregroundActive
        environment.liveHub.setActive(isActive)
        guard isActive else { return }
        // Protected keys can be read again when the app returns to active.
        actions.migrateKeychain()
        if previous != nil {
            refreshAtEntry()
            actions.prefetchModelChoices(environment)
        }
    }

    private func refreshAtEntry() {
        let environment = environment
        let actions = actions
        run(actions.renewDeviceToken)
        run { await actions.refreshDeviceApprovals(environment) }
    }

    private func run(_ duty: @escaping @MainActor () async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            defer { self?.tasks[id] = nil }
            guard !Task.isCancelled else { return }
            await duty()
        }
    }

    func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
