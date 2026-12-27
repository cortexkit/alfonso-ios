import Testing
import UIKit
@testable import Alfonso

/// Native reference cases for the holder-first Permissions page.
@MainActor @Suite(.serialized)
struct PermissionsReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/permissions")

    private enum State: String, CaseIterable {
        case holders, holdersBottom, holder, workers, search, notAnswering, loading, failed, empty, confirmation

        var label: String {
            switch self {
            case .holders: "Fonsos"
            case .holdersBottom: "Yours"
            case .holder: "Full file access"
            case .workers: "Read files"
            case .search: "Read the shared calendar"
            case .notAnswering: "Not checked since "
            case .loading: "Permissions"
            case .failed: "Studio isn't answering, so its grants aren't listed here."
            case .empty: "No standing permissions from Reports."
            case .confirmation: "Revoke Report 001?"
            }
        }
    }

    @Test func nativePermissionsMatchTheirReferences() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let isPad = scene.traitCollection.userInterfaceIdiom == .pad
        let previous = try #require(scene.keyWindow)
        let window = isPad ? previous : UIWindow(windowScene: scene)
        let previousController = previous.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        let previousCategory = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            ? window.traitOverrides.preferredContentSizeCategory : nil
        let startingSize = scene.effectiveGeometry.coordinateSpace.bounds.size
        let record = ProcessInfo.processInfo.environment["ALFONSO_RECORD_PERMISSION_REFERENCES"] == "1"
        let artifacts = try TestRenders.folder("permissions-reference-matrix")
        if record { try #require(artifacts != nil, "Recording needs MOCK_RENDER_DIR") }
        defer {
            window.overrideUserInterfaceStyle = previousStyle
            if let previousCategory { window.traitOverrides.preferredContentSizeCategory = previousCategory }
            else { window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
            if isPad {
                window.rootViewController = previousController
            } else {
                window.isHidden = true
                window.rootViewController = nil
                previous.makeKey()
            }
        }

        try await captureMatrix(in: window, size: startingSize, artifacts: artifacts, record: record)
    }

    private func captureMatrix(in window: UIWindow, size: CGSize, artifacts: URL?, record: Bool) async throws {
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unsupported reference size: \(geometry)")
        window.frame = CGRect(origin: .zero, size: size)
        let fixtureNow = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 49)))
        let clock = MenuPageClock(now: { fixtureNow })
        let input = try await PermissionsDesignFixture.make(now: fixtureNow)
        let offline = try await PermissionsDesignFixture.make(now: fixtureNow)
        defer {
            try? FileManager.default.removeItem(at: input.folder)
            try? FileManager.default.removeItem(at: offline.folder)
        }
        await offline.studio.stopAnswering()
        await offline.model.reload()
        await input.model.reload()
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let theme = style == .light ? "light" : "dark"
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                window.traitOverrides.preferredContentSizeCategory = category
                let suffix = category == .large ? "" : "-axl"
                for state in State.allCases {
                    let page = try await page(state, input: state == .notAnswering ? offline : input, clock: clock)
                    window.rootViewController = page
                    window.makeKeyAndVisible()
                    try await Task.sleep(for: .milliseconds(200))
                    window.layoutIfNeeded()
                    if state == .confirmation {
                        let button = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                            .first { $0.accessibilityLabel == "Revoke" })
                        button.sendActions(for: .touchUpInside)
                        // The fitted sheet can animate again after its first layout recalculates the detent.
                        try await Task.sleep(for: .milliseconds(700))
                        // Until the sheet has arrived, nothing on it takes a touch, and a slow machine needs longer.
                        _ = await WatchTestSupport.eventually {
                            guard let revoke = WindowAccessibilityTree.elements(in: window).compactMap({ $0 as? UIControl })
                                .last(where: { $0.accessibilityLabel == "Revoke" }) else { return false }
                            let center = revoke.convert(CGPoint(x: revoke.bounds.midX, y: revoke.bounds.midY), to: window)
                            return window.hitTest(center, with: nil)?.isDescendant(of: revoke) == true
                        }
                    }
                    if state == .holdersBottom {
                        let scroll = page.scroll
                        scroll.contentOffset.y = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
                    }
                    if state == .search {
                        let field = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UITextField }.first)
                        field.text = "calendar"
                        field.sendActions(for: .editingChanged)
                    }
                    if state == .notAnswering, let note = WindowAccessibilityTree.elements(in: window)
                        .compactMap({ $0 as? UILabel }).first(where: { $0.text?.hasPrefix("Not checked since ") == true }) {
                        let frame = note.convert(note.bounds, to: page.scroll)
                        if !page.scroll.bounds.contains(frame) {
                            page.scroll.scrollRectToVisible(frame.insetBy(dx: 0, dy: -16), animated: false)
                        }
                    }
                    window.layoutIfNeeded()
                    let capture = try UIKitComparison.capture(window)
                    let labels = capture.accessibility.compactMap(\.label)
                    let name = "permissions-\(state.rawValue)-\(geometry)-\(theme)\(suffix)"
                    #expect(labels.contains { $0.contains(state.label) }, "\(name): \(labels.prefix(18))")
                    checkTaps(in: page.presentedViewController?.view ?? page.view, window: window, name: name)
                    if state == .confirmation, window.traitCollection.userInterfaceIdiom == .pad {
                        try checkConfirmation(page: page, window: window, labels: labels)
                    }
                    if let artifacts {
                        try UIKitComparison.ReviewArtifacts(folder: artifacts).writeReferencePNG(capture.png, named: name)
                        try capture.writeAccessibility(to: artifacts, named: name)
                    }
                    if !record {
                        let diff = try UIKitComparison.compare(window, referenceIn: Self.references, named: name, capture: capture)
                        #expect(diff.isEmpty, "\(name): \(diff.joined(separator: "; "))")
                    }
                    if page.presentedViewController != nil {
                        await withCheckedContinuation { continuation in
                            page.dismiss(animated: false) { continuation.resume() }
                        }
                    }
                }
            }
        }
        print("Permissions references \(geometry): \(State.allCases.count * 4) cases")
    }

    private func checkTaps(in root: UIView, window: UIWindow, name: String) {
        func check(_ view: UIView, clippedTo clip: CGRect) {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            if let control = view as? UIControl, control.isEnabled, let label = control.accessibilityLabel {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if visible.contains(center) {
                    #expect(window.hitTest(center, with: nil)?.isDescendant(of: control) == true, "\(name) cannot tap \(label)")
                }
            }
            let childClip = view.clipsToBounds ? visible : clip
            if !childClip.isEmpty { for child in view.subviews { check(child, clippedTo: childClip) } }
        }
        check(root, clippedTo: window.bounds)
    }

    private func checkConfirmation(page: UIViewController, window: UIWindow, labels: [String]) throws {
        let panel = try #require(page.presentedViewController?.presentationController?.presentedView)
        #expect(panel.accessibilityViewIsModal)
        #expect(!labels.contains("Back"))
        let focused = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIView }
        #expect(!focused.contains { $0.isDescendant(of: page.view) })
        func backgroundControls(in view: UIView) -> [UIControl] {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return [] }
            return ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap { backgroundControls(in: $0) }
        }
        let controls = backgroundControls(in: page.view)
        try #require(controls.contains { $0.accessibilityLabel == "Back" })
        for control in controls where control.isEnabled {
            let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            guard window.bounds.contains(center) else { continue }
            #expect(window.hitTest(center, with: nil)?.isDescendant(of: control) != true,
                    "Can tap \(control.accessibilityLabel ?? "a control") behind the confirmation")
        }
    }

    private func page(_ state: State, input: PermissionsDesignFixture.Input, clock: MenuPageClock) async throws -> MenuScrollPage {
        switch state {
        case .holders, .holdersBottom, .search:
            return PermissionsScreen(model: input.model, sceneState: .foregroundInactive, clock: clock)
        case .holder, .notAnswering, .workers:
            let route: PermissionsRoute = state == .workers ? .workers(.agent("cedar")) : .holder(.agent("cedar"))
            return PermissionsScreen(model: input.model, route: route, sceneState: .foregroundInactive, clock: clock)
        case .confirmation:
            let fixture = try await MenuPagesLaunchFixture.Input(state: .permissionsConfirm)
            return PermissionsScreen(model: fixture.permissions, route: .holder(.agent("fixture-agent")),
                                     sceneState: .foregroundInactive, clock: clock)
        case .loading, .failed, .empty:
            let legacy: MenuPagesLaunchFixture.State = switch state {
            case .loading: .permissionsLoading
            case .failed: .permissionsFailed
            case .empty: .permissionsEmpty
            default: .permissionsEmpty
            }
            return MenuPagesLaunchFixture.page(try await MenuPagesLaunchFixture.Input(state: legacy), clock: clock)
        }
    }
}
