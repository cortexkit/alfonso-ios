import Foundation

/// The names of the two ways to keep a Fonso quiet, kept apart from what the computer sends about them.
extension AgentQuiet.Kind {
    var title: String { self == .sleep ? String(localized: .Fleet.quietNameSleep) : String(localized: .Fleet.quietNameDisturb) }
}
