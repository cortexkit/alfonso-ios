import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum PermissionSigningPageTestsHelpers {
    /// A controller in a window of its own.
    @MainActor final class Host {
        let window: UIWindow

        init(_ controller: UIViewController, style: UIUserInterfaceStyle = .light, size: UIContentSizeCategory = .large,
             height: CGFloat = 874) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = size
            window.rootViewController = controller
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        private func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
            ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
        }

        var texts: [String] {
            window.layoutIfNeeded()
            return views(UILabel.self, in: window).compactMap(\.text)
        }

        /// The sheet says "Reading…" until it has drawn what was prepared, which can be a moment after the model has it.
        var isDrawn: Bool { !texts.contains("Reading…") }

        func control(_ label: String) -> UIControl? {
            window.layoutIfNeeded()
            return views(UIControl.self, in: window).first { $0.accessibilityLabel == label }
        }

        func tap(_ label: String) throws {
            let control = try #require(control(label), "\(label) in \(texts)")
            try #require(control.isEnabled, "\(label)")
            control.sendActions(for: .touchUpInside)
        }
    }
}
