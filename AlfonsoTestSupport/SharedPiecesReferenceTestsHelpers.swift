import AvatarKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum SharedPiecesReferenceTestsHelpers {
    static let confirmationMessage = "The saved draft will be removed from this list."

    static func inWindow(_ style: UIUserInterfaceStyle, category: UIContentSizeCategory = .large,
                         body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        try await body(window)
    }

    static func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(120))
        try layout(window)
    }

    static func layout(_ window: UIWindow) throws {
        window.layoutIfNeeded()
        try #require(window.isKeyWindow)
    }
}
