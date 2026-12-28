import Foundation
import OSLog

/// Stores public pairing and connection preferences in the App Group, or the
/// app's defaults when the group is unavailable. Keychain secrets live elsewhere.
package final class SharedPreferences: @unchecked Sendable {
    @TaskLocal package static var injected: SharedPreferences?
    package static var current: SharedPreferences { injected ?? StoresInUse.other?.sharedPreferences ?? installed }
    /// The preferences of an installed phone, whichever stores are in use.
    // Keep creation lazy even when a test first accesses $injected: binding a
    // test store must not open the real suite or look up the real container.
    package static let installed = makeInstalled()

    package let shared: UserDefaults?
    /// The store read and written when the App Group is unavailable.
    package let legacy: UserDefaults

    package init(shared: UserDefaults?, legacy: UserDefaults) {
        self.shared = shared
        self.legacy = legacy
    }

    private static func makeInstalled() -> SharedPreferences {
        // Checking the container too avoids treating an unentitled suite as a
        // working shared store. Log only at creation, not on every settings read.
        let shared = AppGroup.installedContainer() == nil ? nil : AppGroup.installedDefaults
        if shared == nil {
            Logger(subsystem: "io.cortexkit.alfonso", category: "shared-preferences")
                .error("App Group unavailable; keeping pairing and connection preferences in the app's defaults")
        }
        return SharedPreferences(shared: shared, legacy: .standard)
    }

    package func store(forKey _: String) -> UserDefaults {
        shared ?? legacy
    }

    package func forget(_ key: String) {
        store(forKey: key).removeObject(forKey: key)
    }
}
