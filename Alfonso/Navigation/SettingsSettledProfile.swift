#if DEBUG
import UIKit

/// Measures the first push through the visible controls after Home has laid out.
@MainActor
struct SettingsSettledProfile {
    static let argument = "-settings-settled-home"

    enum Surface: String {
        case settings, lookAndFeel, appPermissions

        var firstRow: String {
            switch self {
            case .settings: "Personalization"
            case .lookAndFeel: "System"
            case .appPermissions: "Local network, Finding paired computers on Wi-Fi"
            }
        }

        var entry: String {
            switch self {
            case .settings: "Settings"
            case .lookAndFeel: "Look & Feel"
            case .appPermissions: "App Permissions"
            }
        }
    }

    private let surface: Surface

    init?(arguments: [String]) {
        guard let flag = arguments.firstIndex(of: Self.argument),
              let name = arguments.dropFirst(flag + 1).first, let surface = Surface(rawValue: name) else { return nil }
        self.surface = surface
    }

    func run(in window: UIWindow, navigation: UINavigationController) async {
        let output = URL.documentsDirectory.appendingPathComponent("settings-settled-\(surface.rawValue).txt")
        let line: String
        do {
            let menu = try await hittableControl("Menu", in: window)
            menu.sendActions(for: .touchUpInside)
            let gear = try await hittableControl("Settings", identifier: "menu.settings", in: window)
            let entry: UIControl
            if surface == .settings {
                entry = gear
            } else {
                gear.sendActions(for: .touchUpInside)
                entry = try await hittableControl(surface.entry, in: window) {
                    navigation.topViewController is SettingsPage && navigation.transitionCoordinator == nil
                }
            }
            let result = try await ScreenOpenProbe.measure(in: window, contentLabel: surface.firstRow) {
                entry.sendActions(for: .touchUpInside)
            }
            line = "\(surface.rawValue) from settled Home: content \(result.contentShows * 1_000) ms; longest iteration \(result.longestIteration * 1_000) ms"
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(25)
            line = "\(error) — accessible labels: \(labels)"
        }
        try? line.write(to: output, atomically: true, encoding: .utf8)
    }

    private func hittableControl(_ title: String, identifier: String? = nil, in window: UIWindow,
                                 ready: () -> Bool = { true }) async throws -> UIControl {
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if ready(), let control = WindowAccessibilityTree.elements(in: window).compactMap({ $0 as? UIControl })
                .first(where: { $0.accessibilityLabel == title && (identifier == nil || $0.accessibilityIdentifier == identifier) }) {
                let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
                if window.hitTest(center, with: nil)?.isDescendant(of: control) == true { return control }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw MissingControl(title: title)
    }

    private struct MissingControl: Error { let title: String }
}
#endif
