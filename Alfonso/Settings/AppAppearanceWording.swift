import Foundation

extension AppAppearance {
    /// The raw value stays English, because the choice is saved with it.
    var title: String {
        switch self {
        case .system: String(localized: .Settings.lookSystem)
        case .light: String(localized: .Settings.lookLight)
        case .dark: String(localized: .Settings.lookDark)
        }
    }
}
