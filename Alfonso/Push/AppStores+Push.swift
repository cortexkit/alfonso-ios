import Foundation

extension AppStores: PushKeyStores {
    // The stores of single keys (`DeviceTokenStore`,
    // `SecretPhoneKeyStore.device` and others) are plain values over
    // `keychain`, made where they are needed.

    package var pushSealingKey: PushSealingKey { keychain.pushSealingKey }

    package var pushTapKey: PushTapKeyStore {
        var store = PushTapKeyStore.installed
        store.calls = keychain.calls
        return store
    }

    package var pushSenderKeys: PushSenderKeyStore {
        self === Self.installed ? .installed : PushSenderKeyStore.installed.using(keychain.calls, named: name)
    }

    var pushWakes: PushWakeLog { store { PushWakeLog(directory: places.own) } }

    /// Clears alerts from the lock screen only for the app's own stores. What
    /// was seen with other ones says nothing about those alerts.
    @MainActor var seenInApp: SeenInApp {
        mainStore {
            self === Self.installed
                ? SeenInApp { await NotificationReconcileRunner.remove(seen: $0) } : SeenInApp { _ in }
        }
    }

    @MainActor var stoppedMessageAlerts: StoppedMessageAlerts {
        mainStore {
            let name: (String) -> String? = { AgentCreatureDirectory.shared.namesByAgentID[$0] }
            return self === Self.installed ? StoppedMessageAlerts.onThisPhone(name: name)
                : StoppedMessageAlerts(name: name, post: { _ in }, remove: { _ in })
        }
    }
}
