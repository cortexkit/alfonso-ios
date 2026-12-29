import Observation
import UIKit

package enum AppAppearance: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    package var windowStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The app's store container, as this file sees it: the share extension
/// compiles the file too and has no container.
package protocol AppearanceStores {
    @MainActor var appearance: AppearancePreference { get }
}

@MainActor @Observable
package final class AppearancePreference {
    package static let key = "appAppearance"
    package static var shared: AppearancePreference { (StoresInUse.other as? any AppearanceStores)?.appearance ?? installed }
    /// The one of an installed phone, whichever stores are in use.
    package static let installed = AppearancePreference(
        defaults: (SharedPreferences.injected ?? .installed).store(forKey: key))

    private let defaults: UserDefaults
    private let windows = NSHashTable<UIWindow>.weakObjects()
    @ObservationIgnored private var currentWindows: (() -> [UIWindow])?
    @ObservationIgnored private var windowObserver: WindowObserver?
    @ObservationIgnored private let defaultsObserver: DefaultsObserver
    package private(set) var selection: AppAppearance

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        selection = Self.read(defaults)
        defaultsObserver = DefaultsObserver(defaults: defaults, key: Self.key)
        defaultsObserver.changed = { [weak self] in self?.reload() }
    }

    package func select(_ appearance: AppAppearance) {
        guard selection != appearance else { return }
        defaults.set(appearance.rawValue, forKey: Self.key)
        apply(appearance)
    }

    package func track(_ window: UIWindow) {
        windows.add(window)
        if window.overrideUserInterfaceStyle != selection.windowStyle {
            window.overrideUserInterfaceStyle = selection.windowStyle
        }
    }

    /// The app also owns transient windows that do not pass through scene setup.
    package func followWindows(_ currentWindows: @escaping () -> [UIWindow]) {
        guard windowObserver == nil else { return }
        self.currentWindows = currentWindows
        currentWindows().forEach(trackNewWindow)
        let token = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? UIWindow else { return }
            MainActor.assumeIsolated { self?.trackNewWindow(window) }
        }
        windowObserver = WindowObserver(token: token)
    }

    package func stopFollowingWindows() {
        windowObserver = nil
        currentWindows = nil
        windows.removeAllObjects()
    }

    private func trackNewWindow(_ window: UIWindow) {
        // System leaves UIKit's style alone on windows that already supply their own traits.
        if selection != .system || window.overrideUserInterfaceStyle == .unspecified { track(window) }
    }

    package func reload() {
        let appearance = Self.read(defaults)
        if selection != appearance { apply(appearance) }
    }

    private func apply(_ appearance: AppAppearance) {
        selection = appearance
        windows.allObjects.forEach(track)
        currentWindows?().forEach(track)
    }

    private static func read(_ defaults: UserDefaults) -> AppAppearance {
        defaults.string(forKey: key).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }

    private final class WindowObserver {
        private let token: any NSObjectProtocol

        init(token: any NSObjectProtocol) { self.token = token }

        deinit { NotificationCenter.default.removeObserver(token) }
    }

    private final class DefaultsObserver: NSObject, @unchecked Sendable {
        private let defaults: UserDefaults
        private let key: String
        @MainActor var changed: (() -> Void)?

        init(defaults: UserDefaults, key: String) {
            self.defaults = defaults
            self.key = key
            super.init()
            // UserDefaults.didChangeNotification only reports this process's writes.
            defaults.addObserver(self, forKeyPath: key, options: [], context: nil)
        }

        override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                   change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
            Task { @MainActor [weak self] in self?.changed?() }
        }

        deinit { defaults.removeObserver(self, forKeyPath: key) }
    }
}
