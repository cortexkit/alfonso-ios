import Foundation
import Testing
import UIKit

/// Five-second waits for suites whose observations cross an actor boundary.
@MainActor
protocol AsyncPredicateTestWaits {}

extension AsyncPredicateTestWaits {
    func eventually(_ predicate: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await predicate()
    }
}

/// Room layout observations run synchronously on the main actor.
@MainActor
protocol RoomTestWaits {}

extension RoomTestWaits {
    func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

@MainActor
protocol TwentyYieldTestScheduling {}

extension TwentyYieldTestScheduling {
    func drain() async {
        for _ in 0..<20 { await Task.yield() }
    }
}

@MainActor
protocol TenYieldTestScheduling {}

extension TenYieldTestScheduling {
    func drain() async {
        for _ in 0..<10 { await Task.yield() }
    }
}

/// Outbox tests also allow the persistence and retry tasks twenty milliseconds.
@MainActor
protocol OutboxTestScheduling {}

extension OutboxTestScheduling {
    func drain() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

/// Dark pixels in the middle half of a room window, drawn at one pixel per
/// point. Light paper and cards contribute no ink; visible post text does.
@MainActor
func roomInkPixels(in window: UIWindow) -> Int {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    guard let cg = image.cgImage else { return 0 }
    let width = cg.width, height = cg.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return 0 }
    var count = 0
    for y in (height / 4)..<(height * 3 / 4) {
        for x in 16..<(width - 16) {
            let at = (y * width + x) * 4
            if Int(pixels[at]) + Int(pixels[at + 1]) + Int(pixels[at + 2]) < 300 { count += 1 }
        }
    }
    return count
}

/// A screen that records when it has appeared.
final class AppearanceProbe: UIViewController {
    private(set) var hasAppeared = false

    /// Keep reference captures off the app window. Swapping its root between
    /// samples can start another appearance before the previous one finishes.
    static func withWindow(in scene: UIWindowScene, style: UIUserInterfaceStyle? = nil, category: UIContentSizeCategory? = nil,
                           make: @MainActor () -> UIViewController,
                           capture: @MainActor (UIWindow, UIViewController) async throws -> Void) async throws {
        let previous = try #require(scene.keyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = style ?? previous.overrideUserInterfaceStyle
        if let category { window.traitOverrides.preferredContentSizeCategory = category }
        let controller = make()
        let root = AppearanceProbe()
        defer {
            // Let UIKit finish hiding the window with its root still attached.
            window.isHidden = true
            previous.makeKey()
        }
        try await root.show(controller, in: window)
        let result: Result<Void, Error>
        do { result = .success(try await capture(window, controller)) }
        catch { result = .failure(error) }
        if root.presentedViewController != nil {
            root.dismiss(animated: false)
            try await readTestProgress("The test window did not finish dismissing its sheet") {
                root.presentedViewController == nil && root.transitionCoordinator == nil
            }
        }
        try result.get()
    }

    /// A window can have laid out its contents before UIKit has finished
    /// presenting them. Wait for appearance before capturing or hiding it.
    func show(_ child: UIViewController, in window: UIWindow, firstLayout: (() -> Void)? = nil) async throws {
        window.rootViewController = self
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        window.makeKeyAndVisible()
        // Inspect the first layout before the screen can receive a reply and
        // redraw. Wait for appearance before the test can hide the window.
        if let firstLayout {
            window.layoutIfNeeded()
            firstLayout()
        }
        try await readTestProgress("The window did not finish appearing") {
            self.hasAppeared && child.viewIfLoaded?.window === window
        }
        window.layoutIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
    }
}
