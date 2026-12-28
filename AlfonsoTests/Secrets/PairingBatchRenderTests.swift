import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct PairingBatchRenderTests {
    @Test func renderStatesAndCheckLargestTextDoesNotTruncate() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let environment = ProcessInfo.processInfo.environment
        let folder = (environment["TEST_RUNNER_MOCK_RENDER_DIR"] ?? environment["MOCK_RENDER_DIR"])
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let tablet = window.traitCollection.userInterfaceIdiom == .pad
        let stages: [PairingBatchLaunchFixture.Stage] = tablet ? [.offer] : PairingBatchLaunchFixture.Stage.allCases
        let variants: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = tablet ? [
            ("ipad", .light, .large),
        ] : [("light", .light, .large), ("dark", .dark, .large),
             ("largest", .light, .accessibilityExtraExtraExtraLarge)]
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for stage in stages {
            for (variant, appearance, size) in variants {
                window.overrideUserInterfaceStyle = appearance
                window.traitOverrides.preferredContentSizeCategory = size
                let host = PairingBatchLaunchFixture(stage: stage, animate: false)
                window.rootViewController = host
                window.makeKeyAndVisible()
                try #require(await WatchTestSupport.eventually {
                    host.sheet?.viewIfLoaded?.window === window && (host.sheet?.view.bounds.height ?? 0) > 0
                })
                let sheet = try #require(host.sheet)
                let scroll = try #require(sheet.view.subviews.compactMap { $0 as? UIScrollView }.first)
                // Let the fitted detent settle before comparing what the user sees.
                try await Task.sleep(for: .milliseconds(210))
                window.layoutIfNeeded()
                let name = "\(stage.rawValue)-\(variant)"
                if let folder {
                    let capture = try UIKitComparison.capture(window)
                    try capture.png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
                    try capture.writeAccessibility(to: folder, named: name)
                }
                let maximum = max(0, scroll.contentSize.height - scroll.bounds.height)
                let step = max(1, scroll.bounds.height * 0.8)
                if size.isAccessibilityCategory && stage == .offer { #expect(maximum > 0) }
                for offset in Array(stride(from: 0.0, to: maximum, by: step)) + [maximum] {
                    scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                    window.layoutIfNeeded()
                    let cuts = UIKitComparison.truncations(in: window)
                    #expect(cuts.isEmpty, "\(name) at \(offset): \(cuts)")
                }
                let elements = UIKitComparison.accessibility(in: window)
                if stage == .offer {
                    #expect(elements.contains { $0.label == "Pair with 3 computers" })
                    #expect(elements.contains { $0.label == "Not now" })
                }
                if stage == .some { #expect(elements.contains { $0.label == "Check again" }) }
                if tablet {
                    let frame = sheet.view.convert(sheet.view.bounds, to: window)
                    #expect(abs(frame.midX - window.bounds.midX) < 3)
                    #expect(abs(frame.midY - window.bounds.midY) < 35)
                    #expect(frame.width < window.bounds.width)
                }
                sheet.dismiss(animated: false)
            }
        }
    }
}
