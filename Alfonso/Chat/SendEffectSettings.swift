import UIKit

/// The send effect's settings, chosen in Experiments: whether
/// a send in an agent's chat runs the effect, how the bubble is coloured while
/// it passes behind the composer's glass, and how fast a one-line send lands.
///
/// Kept in the app's own defaults: the extensions never send through the chat.
/// Every change applies from the next send; the composer listens for
/// `didChange` to switch its glass at once.
@MainActor
final class SendEffectSettings {
    /// How the bubble is coloured while it is behind the composer's glass. Our
    /// bubble is a light grey that barely shows behind white glass.
    enum Colour: String, CaseIterable {
        /// Our bubble colour as it is.
        case ours
        /// Our bubble colour, with the composer's field in the clearer glass
        /// style, which shows more of what is behind it.
        case clearGlass
        /// A deeper grey that fades to our bubble colour as it lands.
        case deeperTint
    }

    static var shared: SendEffectSettings { AppStores.current.sendEffect }
    static let didChange = Notification.Name("SendEffectSettingsDidChange")
    static let defaultLandingTime: TimeInterval = 0.4
    static let landingTimeRange: ClosedRange<TimeInterval> = 0.2...2.0
    static let landingTimeStep: TimeInterval = 0.1

    private enum Key {
        static let isOn = "chat.sendEffect.isOn"
        static let colour = "chat.sendEffect.colour"
        /// Not `chat.sendEffect.landingTime`: what is kept there was chosen while half a second was the fastest.
        static let landingTime = "chat.sendEffect.oneLineTime"
    }

    private let defaults: UserDefaults
    private let visibility: DiagnosticsVisibility

    init(defaults: UserDefaults = AppStores.current.settings, visibility: DiagnosticsVisibility = .shared) {
        self.defaults = defaults
        self.visibility = visibility
    }

    /// Read the saved switch without treating it as proof of eligibility.
    var storedIsOn: Bool { defaults.bool(forKey: Key.isOn) }

    /// Whether the effect is switched on and allowed in this process.
    var isOn: Bool {
        get { visibility.isEligible && storedIsOn }
        set { set(newValue, forKey: Key.isOn) }
    }

    var colour: Colour {
        get {
            guard visibility.isEligible else { return .ours }
            return defaults.string(forKey: Key.colour).flatMap(Colour.init(rawValue:)) ?? .ours
        }
        set { set(newValue.rawValue, forKey: Key.colour) }
    }

    /// The chosen duration for one line, or an attachment with no text.
    var landingTime: TimeInterval {
        get {
            guard visibility.isEligible, let stored = defaults.object(forKey: Key.landingTime) as? Double else {
                return Self.defaultLandingTime
            }
            return Self.roundedLandingTime(stored)
        }
        set { set(Self.roundedLandingTime(newValue), forKey: Key.landingTime) }
    }

    static func roundedLandingTime(_ seconds: TimeInterval) -> TimeInterval {
        guard !seconds.isNaN else { return defaultLandingTime }
        let clamped = min(max(seconds, landingTimeRange.lowerBound), landingTimeRange.upperBound)
        return (clamped * 10).rounded() / 10
    }

    /// The second and the third line add a tenth each. A longer message takes no longer than one of three lines.
    static func landingTime(forLineCount lineCount: Int, oneLineTime: TimeInterval) -> TimeInterval {
        oneLineTime + Double(min(max(1, lineCount), 3) - 1) * 0.1
    }

    /// Whether a send runs the effect now: switched on, and Reduce Motion off.
    var runs: Bool { isOn && !UIAccessibility.isReduceMotionEnabled }

    private func set(_ value: Any, forKey key: String) {
        defaults.set(value, forKey: key)
        publishChange()
    }

    func publishChange() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

/// The "Send effect" section, built from the page's row makers. Only the switch
/// can be used while the effect is off.
@MainActor
struct SendEffectDiagnosticsSection {
    /// The page's row makers.
    struct Rows {
        var section: (String) -> MenuBox
        var card: ([MenuBox]) -> MenuBox
        var row: (MenuBox) -> MenuBox
        /// A quiet label heading a group of choices.
        var label: (String) -> MenuBox
        /// A titled switch: title, whether it is on, and what a change does.
        var toggle: (String, Bool, @escaping (Bool) -> Void) -> MenuBox
        /// A tappable row with a leading symbol: title, symbol, whether it is
        /// enabled, and what a tap does.
        var action: (String, String, Bool, @escaping () -> Void) -> MenuBox
        /// A titled duration stepper: title, seconds, enabled, and what a change does.
        var duration: (String, TimeInterval, Bool, @escaping (TimeInterval) -> Void) -> MenuBox
    }

    static let title = String(localized: .Chat.sendEffectTitle)
    static let switchTitle = String(localized: .Chat.sendEffectSwitch)
    static let colourTitle = String(localized: .Chat.sendEffectColour)
    static let colourChoices: [(SendEffectSettings.Colour, String)] = [
        (.ours, String(localized: .Chat.sendEffectOurs)),
        (.clearGlass, String(localized: .Chat.sendEffectClear)),
        (.deeperTint, String(localized: .Chat.sendEffectDeeper)),
    ]
    static let landingTimeTitle = String(localized: .Chat.sendEffectLanding)

    var settings = SendEffectSettings.shared
    /// Called after every change, for the page to draw the section again.
    var changed: () -> Void

    func boxes(_ rows: Rows) -> [MenuBox] {
        let settings = settings
        let changed = changed
        let on = settings.isOn
        func choice(_ title: String, selected: Bool, choose: @escaping () -> Void) -> MenuBox {
            let box = rows.action(title, selected ? "checkmark.circle.fill" : "circle", on) {
                choose()
                changed()
            }
            return MenuBox(size: box.size) {
                let view = box.make()
                if selected { view.accessibilityTraits.insert(.selected) }
                return view
            }
        }
        let colours = Self.colourChoices.map { colour, title in
            choice(title, selected: settings.colour == colour) { settings.colour = colour }
        }
        let landingTime = rows.duration(Self.landingTimeTitle, settings.landingTime, on) { seconds in
            if settings.isOn { settings.landingTime = seconds }
        }
        return [
            rows.section(Self.title),
            rows.card([rows.row(rows.toggle(Self.switchTitle, on) { isOn in
                settings.isOn = isOn
                changed()
            })]),
            rows.card([rows.row(rows.label(Self.colourTitle))] + colours + [rows.row(landingTime)]),
        ]
    }

    /// What the section shows, for the page to know when to draw it again.
    var renderKey: String {
        "\(settings.isOn) \(settings.colour.rawValue) \(settings.landingTime)"
    }
}
