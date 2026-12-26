import Foundation
import WebKit

/// The pages the reader chose to run fully, remembered per sealed bundle.
///
/// A page opens in Lockdown Mode unless the reader chose to run its bundle
/// fully. Lockdown Mode turns off WebGL, WebAssembly and the faster script
/// compiler: the parts of a browser most often used to attack phones. A
/// reader can run one page fully after confirming. The
/// choice is kept for that page's bundle on that computer. The computer
/// returns the same bundle for an unchanged page and a new one when any of
/// its files changes, so a changed page opens in Lockdown Mode and asks
/// again.
@MainActor
final class PageRunFullyStore {
    static var shared: PageRunFullyStore { AppStores.current.pagesRunFully }
    static let key = "pages.runFully"
    /// The most pages remembered; the oldest choice is dropped first.
    static let maximumPages = 200

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func contains(_ page: String) -> Bool {
        remembered.contains(page)
    }

    func remember(_ page: String) {
        var pages = remembered.filter { $0 != page }
        pages.append(page)
        if pages.count > Self.maximumPages { pages.removeFirst(pages.count - Self.maximumPages) }
        defaults.set(pages, forKey: Self.key)
    }

    private var remembered: [String] {
        defaults.stringArray(forKey: Self.key) ?? []
    }

    /// The key for one page: its sealed bundle on one computer.
    static func pageKey(computer: String?, bundle: String) -> String {
        "\(computer ?? "")|\(bundle)"
    }
}

enum PageLockdown {
    /// Whether the phone itself is in Lockdown Mode. A fresh set of web page
    /// preferences starts from the phone's own setting, and a page can't be
    /// run fully while the phone is locked down.
    @MainActor static var phoneIsLockedDown: Bool {
        WKWebpagePreferences().isLockdownModeEnabled
    }

    /// The line under a page whose scripts run in Lockdown Mode.
    enum Line: Equatable {
        /// The page runs locked down, and the reader may run it fully.
        case offer
        /// The phone itself is in Lockdown Mode, so the page can't run fully.
        case phoneLockedDown

        var text: String {
            switch self {
            case .offer: "Lockdown Mode · 3D and WebAssembly off"
            case .phoneLockedDown: "Your phone is in Lockdown Mode, so 3D graphics and WebAssembly are off."
            }
        }
    }
}
