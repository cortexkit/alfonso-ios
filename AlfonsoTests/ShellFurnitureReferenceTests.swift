import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ShellFurnitureReferenceTests: AsyncPredicateTestWaits {
    @Test func shellFurniture() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        try #require([CGSize(width: 402, height: 874), CGSize(width: 820, height: 1180),
                      CGSize(width: 1180, height: 820)].contains(size), "Reference geometry: \(size)")
        try #require(await eventually { scene.keyWindow != nil })
        let previous = scene.keyWindow
        // The regular-width scene window keeps its visible iPad accessibility
        // container and system insets. Rotate the simulator before launching.
        let useSceneWindow = scene.traitCollection.userInterfaceIdiom == .pad
        let window = try useSceneWindow ? #require(previous) : UIWindow(windowScene: scene)
        let previousRoot = window.rootViewController
        let previousFrame = window.frame
        let previousStyle = window.overrideUserInterfaceStyle
        let previousSize = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            ? window.traitOverrides.preferredContentSizeCategory : nil
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = .large
        defer {
            if useSceneWindow {
                window.rootViewController = previousRoot
                window.frame = previousFrame
                window.overrideUserInterfaceStyle = previousStyle
                if let previousSize { window.traitOverrides.preferredContentSizeCategory = previousSize }
                else { window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
            } else {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKey()
            }
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            for paired in [false, true] {
                let env = AppEnvironment(
                    managementClient: ProjectsFixtureClient(), transportDescription: "fixtures",
                    enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                    localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                    pairingStateStore: InMemoryPairingStateStore(paired: paired))
                let root = RootViewController(environment: env, activity: UserActivityMonitor(),
                    sceneState: .foregroundInactive, pushReport: PushRegistrationReport())
                window.rootViewController = root
                window.makeKeyAndVisible()
                defer { root.dismantle() }
                if paired {
                    try #require(await eventually { root.router.home != nil })
                    env.toasts.show("A short update from the computer.")
                    try await capture(window, named: "toast-info", size: size, style: style,
                                      label: "A short update from the computer.")
                    let ask = try JSONDecoder().decode(AskRequest.self,
                        from: Data(LiveUpdateTestRecords.pending(id: "ask_reference", session: "isolated_fixture").utf8))
                    var subject = ToastSubject(ask, headline: "New ask")
                    subject.question = "Should I ship the new release with the compact layout and the revised settings?"
                    subject.note = "The note was kept."
                    env.toasts.show("New ask waiting.", route: .forRecord(ask), subject: subject, tone: .needsYou)
                    try await capture(window, named: "toast-ask", size: size, style: style,
                                      label: "New ask waiting.")
                } else {
                    try #require(await eventually { root.pairingModel != nil })
                    try await capture(window, named: "setup-gear", size: size, style: style, label: "Settings")
                    if style == .light { try await checkPairingControls(in: window, root: root) }
                }
            }
        }
    }

    private func checkPairingControls(in window: UIWindow, root: RootViewController) async throws {
        let gear = try #require(root.view.subviews.compactMap { $0 as? SetupGear }.first)
        let elements = WindowAccessibilityTree.elements(in: window)
        let controls = elements.filter { $0.accessibilityTraits.contains(.button) || $0.accessibilityLabel == "How it works" }
        #expect(Set(["Settings", "Get started", "How it works"]).isSubset(of: Set(controls.compactMap(\.accessibilityLabel))))
        for control in controls {
            let frame = window.screen.coordinateSpace.convert(control.accessibilityFrame, to: window)
            let hit = try #require(window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil))
            if control.accessibilityLabel == "Settings" {
                #expect(hit === gear || hit.isDescendant(of: gear))
            } else {
                #expect(!hit.isDescendant(of: gear))
                #expect(root.children.contains { hit.isDescendant(of: $0.view) })
            }
        }
        gear.sendActions(for: .touchUpInside)
        try #require(await eventually { root.coverage.connectionSettings })
        root.router.revealHomeForCall()
        try #require(await eventually { root.currentCover == nil })
    }

    private func capture(_ window: UIWindow, named name: String, size: CGSize, style: UIUserInterfaceStyle,
                         label: String) async throws {
        try await Task.sleep(for: .milliseconds(650))
        let geometryAndStyle = "\(Int(size.width))x\(Int(size.height))-\(style == .light ? "light" : "dark")"
        let stem = "\(name)-\(geometryAndStyle)"
        try #require(window.bounds.size == size, "Wrong window bounds for \(stem): \(window.bounds.size)")
        let snapshot = try UIKitComparison.capture(window)
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/uikit-port/shell-furniture", isDirectory: true)
        let artifacts = UIKitComparison.ReviewArtifacts(area: "s02e-furniture-client")
        let before = UIKitComparison.ReviewArtifacts(folder: artifacts.folder.appendingPathComponent("before"))
        let after = UIKitComparison.ReviewArtifacts(folder: artifacts.folder.appendingPathComponent("after"))
        let diff = UIKitComparison.ReviewArtifacts(folder: artifacts.folder.appendingPathComponent("diff"),
            referencePNGFolder: before.folder)
        try after.writeReferencePNG(snapshot.png, named: stem)
        try snapshot.writeAccessibility(to: after.folder, named: stem)
        // The original phone toast ends the question at its second line.
        let originalCuts: Set<String> = name == "toast-ask" && size.width == 402
            ? ["Should I ship the new release with the compact layout and the revised settings?"] : []
        // The welcome page has references of its own. Here only the gear above it counts.
        let restyledWelcomeLabels: Set<String>
        if name == "setup-gear" {
            let pairing = folder.deletingLastPathComponent().appendingPathComponent("pairing", isDirectory: true)
            restyledWelcomeLabels = Set(try UIKitComparison.readAccessibility(
                from: pairing, named: "pairing-welcome-\(geometryAndStyle)").compactMap(\.label))
        } else {
            restyledWelcomeLabels = []
        }
        var differences = try UIKitComparison.compare(window, referenceIn: folder, named: stem, review: diff,
            capture: snapshot, allowTruncationOf: originalCuts, select: { elements in
                elements.map { element in
                    guard let label = element.label, restyledWelcomeLabels.contains(label) else { return element }
                    var element = element
                    element.frame = nil
                    return element
                }
            })
        if name.hasPrefix("toast-") {
            let reference = try UIKitComparison.readAccessibility(from: folder, named: stem)
            let index = try #require(reference.firstIndex { $0.label?.contains(label) == true })
            let element = try #require(snapshot.accessibility.first { $0.label?.contains(label) == true })
            #expect(element.accessibilityIdentifier == "live-update-toast")
            // The SwiftUI dump omitted the explicitly declared identifier.
            if reference[index].accessibilityIdentifier == nil, let referenceLabel = reference[index].label {
                differences.removeAll { $0 == "Element \(index) (\(referenceLabel)): accessibilityIdentifier" }
            }
        }
        #expect(differences.isEmpty, "\(stem): \(differences.joined(separator: "; "))")
        #expect(snapshot.accessibility.contains { $0.label?.contains(label) == true },
                "\(stem): \(snapshot.accessibility.compactMap(\.label))")
    }
}
