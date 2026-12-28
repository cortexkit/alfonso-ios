import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed

@MainActor
enum DeviceApprovalReferenceCapture {
    static let fixtures = TestFolders.fixtures
        .appendingPathComponent("uikit-port/device-approval", isDirectory: true)
    static let artifacts = UIKitComparison.ReviewArtifacts(area: "device-approval").folder

    static func compare(_ name: String, scene: UIWindowScene, removalLabels: [String]? = nil,
                        make: @MainActor () -> UIViewController) async throws {
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry))
        let before = artifacts.appendingPathComponent("before", isDirectory: true)
        let after = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("after", isDirectory: true))
        let review = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("diff", isDirectory: true), referencePNGFolder: before)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: make) { window, controller in
                    let capture = try UIKitComparison.capture(window)
                    let key = "\(name)-\(geometry)-\(style == .dark ? "dark" : "light")\(category == .large ? "" : "-axl")"
                    if FileManager.default.fileExists(atPath: before.path) {
                        try after.writeReferencePNG(capture.png, named: key)
                        try capture.writeAccessibility(to: after.folder, named: key)
                    }
                    checkTaps(in: controller.view, window: window, name: key)
                    if let removalLabels {
                        checkRemovalRowLayout(capture.accessibility, labels: removalLabels, in: controller)
                        let cut = UIKitComparison.truncations(in: window)
                        #expect(cut.isEmpty, "\(key): \(cut.map(\.description))")
                        return
                    }
                    let differences = try UIKitComparison.compare(window, referenceIn: fixtures, named: key, review: review, capture: capture,
                        adjustReference: { reference in
                            if name.hasPrefix("device-04-") || name.hasPrefix("device-06-") {
                                return codeSheetReadingOrder(reference)
                            }
                            return reference
                        })
                    #expect(differences.isEmpty, "\(key): \(differences.joined(separator: "; "))")
                }
            }
        }
    }

    private static func codeSheetReadingOrder(_ recorded: [UIKitComparison.Element]) -> [UIKitComparison.Element] {
        guard let fieldIndex = recorded.firstIndex(where: { $0.value != nil }),
              let warningIndex = recorded.firstIndex(where: { $0.label?.hasPrefix("Only approve if") == true ||
                  $0.label?.hasPrefix("If you didn't ask for this, cancel the request instead.") == true }) else { return recorded }
        var elements = recorded
        let field = elements.remove(at: fieldIndex)
        let warning = warningIndex - (fieldIndex < warningIndex ? 1 : 0)
        elements.insert(field, at: warning + 1)
        if let mismatch = elements.firstIndex(where: { $0.label?.hasPrefix("The code doesn't match.") == true }) {
            let element = elements.remove(at: mismatch)
            let currentField = elements.firstIndex(where: { $0.value != nil })!
            elements.insert(element, at: currentField + 1)
        }
        return elements.enumerated().map { index, element in
            var element = element
            element.readingOrder = index
            return element
        }
    }

    private static func checkRemovalRowLayout(_ elements: [UIKitComparison.Element], labels: [String], in controller: UIViewController) {
        let removal = elements.filter {
            $0.label == DeviceApprovalRemovePhonePresentation.rowTitle || $0.label == "Check again"
                || $0.label == "The removal may not have reached your account. It hasn't been confirmed."
        }
        #expect(removal.compactMap(\.label) == labels, "Only the current removal state should be in the accessibility tree")
        #expect(removal.first?.traits == UIAccessibilityTraits.button.rawValue)
        let anchors = ["Storage"] + labels + ["Alfonso 1.1 (47)"]
        let frames = anchors.compactMap { label in elements.first(where: { $0.label == label })?.frame }
        guard frames.count == anchors.count, let settings = controller as? SettingsPage else {
            Issue.record("The removal card or an adjacent Settings row lost its frame")
            return
        }
        for (first, second) in zip(frames, frames.dropFirst()) {
            // The extra Vault recovery row shifts the touching edges, which
            // can leave their converted coordinates one floating-point step apart.
            #expect(first.maxY <= second.minY.nextUp, "\(first) overlaps \(second) by \(first.maxY - second.minY) pt")
        }
        let scroll = settings.scroll
        let content = CGRect(origin: .zero, size: scroll.contentSize)
        for frame in frames {
            let local = UIAccessibility.convertToScreenCoordinates(.zero, in: scroll).origin
            let scrollFrame = frame.offsetBy(dx: -local.x, dy: -local.y)
            #expect(content.contains(scrollFrame))
        }
    }

    static func checkTaps(in view: UIView, window: UIWindow, name: String) {
        if let control = view as? UIControl, control.isEnabled, control.isUserInteractionEnabled,
           control.accessibilityLabel != nil {
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            var visible = window.bounds.contains(point)
            var ancestor: UIView? = control
            while let candidate = ancestor, visible {
                visible = !candidate.isHidden && candidate.alpha > 0.01 &&
                    (!candidate.clipsToBounds || candidate.bounds.contains(candidate.convert(point, from: window)))
                ancestor = candidate.superview
            }
            if visible {
                let hit = window.hitTest(point, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true, "\(name): \(control.accessibilityLabel ?? "control") misses its center")
            }
        }
        view.subviews.forEach { checkTaps(in: $0, window: window, name: name) }
    }
}
