import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum SendEffectSettingsTestsHelpers {
    /// Runs `body` with the shared settings as given, putting back what was
    /// there before, so the app's own defaults are left as they were.
    static func withSharedSettings<T>(
        isOn: Bool, colour: SendEffectSettings.Colour = .deeperTint,
        landingTime: TimeInterval = SendMorph.Timeline.defaultLandingTime,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let settings = SendEffectSettings.shared
        let saved = (settings.isOn, settings.colour, settings.landingTime)
        settings.isOn = isOn
        settings.colour = colour
        settings.landingTime = landingTime
        defer {
            settings.isOn = saved.0
            settings.colour = saved.1
            settings.landingTime = saved.2
        }
        return try await body()
    }
}
