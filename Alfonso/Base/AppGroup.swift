import Foundation
import Synchronization

/// The container shared by the app and its extensions. Both targets claim it
/// in project.yml; an unsigned build may not have access to it.
package enum AppGroup {
    package static let identifier = "group.io.cortexkit.alfonso"

    /// The shared settings of the stores in use.
    package static var defaults: UserDefaults? {
        if let other = StoresInUse.other { return other.groupSettings }
        return installedDefaults
    }

    /// The shared folder of the stores in use.
    package static func container(fileManager: FileManager = .default) -> URL? {
        if let other = StoresInUse.other { return other.groupFolder }
        return installedContainer(fileManager: fileManager)
    }

    /// The settings iOS shares between the app and its extensions, whichever
    /// stores are in use.
    package static var installedDefaults: UserDefaults? { UserDefaults(suiteName: identifier) }

    /// The folder iOS shares between the app and its extensions, whichever
    /// stores are in use.
    package static func installedContainer(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}

/// What a file that is compiled into the extensions too may ask of the app's
/// store container. The container itself (`AppStores`) is only in the app.
package protocol AppGroupStores: AnyObject, Sendable {
    /// The app's ordinary settings.
    var settings: UserDefaults { get }
    var groupSettings: UserDefaults? { get }
    var groupFolder: URL? { get }
    var sharedPreferences: SharedPreferences { get }
}

/// Which store container this process uses.
///
/// Nil stands for the process's own places: the real folders, settings and
/// keychain. That is what an extension always has, since nothing there makes
/// a container, and what the app has unless it was given another.
package final class StoresInUse: Sendable {
    /// Lets a test exchange containers without changing them for the tests
    /// that run at the same time.
    @TaskLocal package static var injected: StoresInUse?
    private static let process = StoresInUse()

    private let held = Synchronization.Mutex<(any AppGroupStores)?>(nil)

    /// The container in use when it isn't the process's own.
    package static var other: (any AppGroupStores)? { (injected ?? process).held.withLock { $0 } }

    package static func use(_ stores: (any AppGroupStores)?) {
        // The former container is let go only after the lock is released, as
        // its stores may ask for the one in use while they end.
        let former = (injected ?? process).held.withLock { held in
            defer { held = stores }
            return held
        }
        withExtendedLifetime(former) {}
    }

    /// The app's ordinary settings of the stores in use.
    package static var settings: UserDefaults { other?.settings ?? .standard }

    package init() {}
}
