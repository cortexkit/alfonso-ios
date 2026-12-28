import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ModuleNameRender {
    private static let sizes: [(String, UIContentSizeCategory)] = [
        ("default", .large), ("largest", .accessibilityExtraExtraExtraLarge),
    ]

    static func check(_ name: String, label matches: (String) -> Bool,
                      make: (CGFloat) -> (UIView, CGFloat)) throws {
        for (size, category) in sizes {
            let window = try window(category: category)
            let controller = UIViewController()
            controller.view.backgroundColor = AgentPagePalette.UIColors.paper
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            let width = controller.view.bounds.width
            let (view, height) = make(width)
            view.frame = CGRect(x: 0, y: controller.view.safeAreaInsets.top + 16, width: width, height: height)
            controller.view.addSubview(view)
            try check(window, named: "\(name)-\(size)", category: category, label: matches)
        }
    }

    static func checkScreen<Screen: UIViewController>(_ name: String, label matches: (String) -> Bool,
                            also additionalLabels: Set<String> = [], afterLayout: (Screen) -> Void = { _ in },
                            make: () -> Screen) async throws {
        for (size, category) in sizes {
            let window = try window(category: category)
            let screen = make()
            window.rootViewController = screen
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(300))
            // A slow machine needs longer for a page at the largest text size.
            _ = await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                afterLayout(screen)
                return Self.labels(in: window).contains { $0.text.map(matches) == true }
            }
            try check(window, named: "\(name)-\(size)", category: category, label: matches, also: additionalLabels)
        }
    }

    private static func window(category: UIContentSizeCategory) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        return window
    }

    private static func labels(in view: UIView) -> [UILabel] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return (view as? UILabel).map { [$0] } ?? view.subviews.flatMap(labels)
    }

    private static func check(_ window: UIWindow, named name: String, category: UIContentSizeCategory,
                              label matches: (String) -> Bool, also additionalLabels: Set<String> = []) throws {
        window.layoutIfNeeded()
        let visibleLabels = labels(in: window)
        if !visibleLabels.contains(where: { $0.text.map(matches) == true }), let folder = try TestRenders.folder("light") {
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(try UIKitComparison.capture(window).png, named: name + "-missing")
        }
        let primary = try #require(visibleLabels.first { $0.text.map(matches) == true }, "Missing label in \(name)")
        let required = try additionalLabels.map { text in
            try #require(visibleLabels.first { $0.text == text }, "Missing \(text) in \(name)")
        }
        for label in [primary] + required {
            let frame = label.convert(label.bounds, to: window)
            #expect(!frame.isEmpty && window.bounds.contains(frame), "Label is outside \(name): \(label.text ?? "")")
            #expect(label.traitCollection.preferredContentSizeCategory == category)
        }
        let cuts = UIKitComparison.truncations(in: window).filter { matches($0.text) || additionalLabels.contains($0.text) }
        #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
        if let folder = try TestRenders.folder("light") {
            let capture = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
        }
    }
}
