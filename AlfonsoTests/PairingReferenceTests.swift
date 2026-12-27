import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct PairingReferenceTests {
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/pairing", isDirectory: true)
    private let artifacts = UIKitComparison.ReviewArtifacts(area: "pairing").folder

    @Test func pairingReferenceMatrix() async throws {
        let writesReview = ProcessInfo.processInfo.environment["ALFONSO_PAIRING_REVIEW"] == "1"
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unexpected geometry: \(geometry)")
        let previous = window.rootViewController
        let style = window.overrideUserInterfaceStyle
        defer {
            window.rootViewController = previous
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        }
        let after = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("after", isDirectory: true))
        let writesDiffs = ProcessInfo.processInfo.environment["ALFONSO_PAIRING_DIFFS"] == "1"
        let diffs = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("diff", isDirectory: true),
            referencePNGFolder: writesDiffs ? artifacts.appendingPathComponent("before", isDirectory: true) : nil)
        for surface in PairingLaunchFixture.Surface.allCases {
            for appearance in [UIUserInterfaceStyle.light, .dark] {
                var regularLeaves: [UIKitComparison.Element] = []
                for size in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                    window.overrideUserInterfaceStyle = appearance
                    window.traitOverrides.preferredContentSizeCategory = size
                    window.rootViewController = PairingLaunchFixture.make(surface)
                    window.makeKeyAndVisible()
                    try await Task.sleep(for: .milliseconds(190))
                    try await Self.waitForCameraReport(in: window)
                    // On a busy machine VoiceOver can still find the previous page, or none, after the pause. A page with a
                    // running animation never stands still, so this waits only a while.
                    _ = await WatchTestSupport.stands(window, seconds: 2)
                    if surface == .addComputer {
                        // The list of the account's computers comes from a read of its own.
                        try #require(await WatchTestSupport.eventually {
                            UIKitComparison.accessibility(in: window).contains { $0.label?.hasPrefix("Workshop") == true }
                        })
                    }
                    let key = "pairing-\(surface.rawValue)-\(geometry)-\(appearance == .dark ? "dark" : "light")\(size == .large ? "" : "-axl")"
                    let capture = writesReview ? try UIKitComparison.capture(window) : nil
                    if let capture {
                        try after.writeReferencePNG(capture.png, named: key)
                        try capture.writeAccessibility(to: after.folder, named: key)
                    }
                    let redesign = Self.redesigns(surface)
                    let actual = capture?.accessibility ?? UIKitComparison.accessibility(in: window)
                    let leaves = Self.labelsOnly(actual)
                    var originalLeaves: [UIKitComparison.Element] = []
                    if size == .large { regularLeaves = leaves }
                    else if redesign {
                        originalLeaves = Self.labelsOnly(try UIKitComparison.readAccessibility(from: fixtures, named: key))
                        #expect(leaves == regularLeaves, "The native reading order changed with text size in \(key)")
                    }
                    let differences = try UIKitComparison.compare(window, referenceIn: fixtures, named: key, review: diffs,
                        capture: capture, select: { elements in
                            guard redesign else { return elements }
                            let leaves = Self.labelsOnly(elements)
                            guard size != .large else { return leaves }
                            // The stock list omits rows it hasn't mounted. The paper layout can
                            // fit them, but must keep the old leaves in their original order.
                            return Self.subsequence(originalLeaves, in: leaves)
                        })
                    #expect(differences.isEmpty, "\(key): \(differences.joined(separator: "; "))")
                    Self.checkTaps(in: try #require(window.rootViewController?.viewIfLoaded), window: window)
                    if size != .large && redesign {
                        try await checkReachability(of: regularLeaves.filter { !originalLeaves.contains($0) },
                                                    surface: surface, in: window)
                    }
                }
            }
        }
        if writesReview && geometry == "402x874" {
            for (surface, name) in [(PairingLaunchFixture.Surface.welcome, "A"), (.email, "B"), (.computers, "C"),
                                    (.words, "D"), (.paired, "E"), (.revoked, "F")] {
                for appearance in [UIUserInterfaceStyle.light, .dark] {
                    window.overrideUserInterfaceStyle = appearance
                    window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
                    window.rootViewController = PairingLaunchFixture.make(surface)
                    window.makeKeyAndVisible()
                    try await Task.sleep(for: .milliseconds(190))
                    let key = "\(name)-largest-\(appearance == .dark ? "dark" : "light")"
                    try after.writeReferencePNG(UIKitComparison.capture(window).png, named: key)
                    #expect(UIKitComparison.truncations(in: window).isEmpty, "Cut text in \(key)")
                }
            }
        }
    }

    /// Waits until a scanning page has heard whether the device has a camera.
    ///
    /// The page shows a live camera view until QRCodeScannerController reports
    /// that there is no camera, which it does from the main queue after it
    /// looks for one. The simulator has none, so the page then removes that
    /// view and shows the no-camera message, as the references expect. Looking
    /// for the camera can hold the main thread for longer than the fixed
    /// 190 ms sleep that pairingReferenceMatrix takes after opening each page
    /// when the machine is busy; the page was then read before the report, and
    /// its regular and largest text sizes listed different elements.
    private static func waitForCameraReport(in window: UIWindow) async throws {
        guard let page = window.rootViewController as? QRPairingController else { return }
        for _ in 0..<100 {
            if !page.children.contains(where: { $0 is QRCodeScannerController }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("The scanner never reported whether this device has a camera")
    }

    private static func labelsOnly(_ elements: [UIKitComparison.Element]) -> [UIKitComparison.Element] {
        elements.map { element in
            var element = element
            element.frame = nil
            element.readingOrder = 0
            return element
        }
    }

    private static func subsequence(_ wanted: [UIKitComparison.Element], in elements: [UIKitComparison.Element]) -> [UIKitComparison.Element] {
        var rest = wanted[...]
        return elements.filter { element in
            guard rest.first == element else { return false }
            rest.removeFirst()
            return true
        }
    }

    private func checkReachability(of leaves: [UIKitComparison.Element], surface: PairingLaunchFixture.Surface, in window: UIWindow) async throws {
        for leaf in leaves where leaf.traits & UIAccessibilityTraits.button.rawValue != 0 {
            let label = try #require(leaf.label)
            let control = try #require(Self.controls(in: window).first { $0.accessibilityLabel == label })
            Self.reveal(control)
            if !control.isEnabled {
                #expect(leaf.traits & UIAccessibilityTraits.notEnabled.rawValue != 0)
                continue
            }
            Self.checkTap(control, in: window)
            if (surface == .welcome && label == "Get started") || (surface == .signedIn && label == "Continue to pairing") {
                let flow = try #require(window.rootViewController as? PairingFlowController)
                control.sendActions(for: .touchUpInside)
                let expected: PairingFlowController.Route = surface == .welcome ? .signIn : .pairComputer
                try await Self.wait { flow.route == expected }
            }
        }
    }

    static func controls(in view: UIView) -> [UIControl] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return (view as? UIControl).map { [$0] } ?? view.subviews.flatMap { controls(in: $0) }
    }

    static func reveal(_ control: UIControl) {
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds, to: scroll), animated: false)
                scroll.layoutIfNeeded()
            }
            ancestor = view.superview
        }
    }

    static func checkTaps(in view: UIView, window: UIWindow) {
        let buttons = controls(in: view).filter {
            $0.isEnabled && ($0.accessibilityLabel != nil || $0 is UITextField)
        }
        for control in (buttons as [UIView]) + selectableRows(in: view) where control.isUserInteractionEnabled {
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            guard window.bounds.contains(point) else { continue }
            var ancestor = control.superview
            var isClipped = false
            while let view = ancestor {
                if view.clipsToBounds, !view.bounds.contains(view.convert(point, from: window)) { isClipped = true; break }
                // A table row can scroll behind the system navigation bar. Check the rows
                // in the visible viewport, not the part of the table underneath the bar.
                if view is UITableView, control is UITableViewCell,
                   view.convert(view.safeAreaLayoutGuide.layoutFrame, to: window).minY > point.y { isClipped = true; break }
                ancestor = view.superview
            }
            if !isClipped { checkTap(control, in: window) }
        }
    }

    private static func selectableRows(in view: UIView) -> [UITableViewCell] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        if let table = view as? UITableView {
            return table.visibleCells.filter { $0.accessibilityTraits.contains(.button) }
        }
        return view.subviews.flatMap { selectableRows(in: $0) }
    }

    static func checkTap(_ control: UIView, in window: UIWindow) {
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        #expect(hit === control || hit?.isDescendant(of: control) == true,
                "\(control.accessibilityLabel ?? String(describing: type(of: control))) misses at \(point): \(String(describing: hit))")
    }

    static func wait(_ condition: () -> Bool) async throws {
        try #require(await WatchTestSupport.eventually { condition() }, "The action did not change the presentation")
    }

    private static func redesigns(_ surface: PairingLaunchFixture.Surface) -> Bool {
        switch surface {
        case .preparing, .remoteEmpty, .connecting, .compare, .waiting, .mismatch, .retry, .checkAgain,
             .noAction, .remoteSaving, .remoteInstructions, .addComputer, .addComputerEmpty, .addComputerFailed:
            return false
        default: return true
        }
    }
}

@MainActor
@Suite(.serialized)
struct PairingNativeControllerTests {
    typealias Fixture = PairingLaunchFixture

    @Test func editingRetainsTheSameFocusedFieldAndDoesNotReconfigureRows() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        for surface in [Fixture.Surface.email, .code] {
            let flow = try #require(Fixture.make(surface) as? PairingFlowController)
            try await AppearanceProbe.withWindow(in: scene, make: { flow }) { window, _ in
                @MainActor func checkField(_ placeholder: String, entering text: String) async throws {
                    let page = try #require(flow.topViewController as? PhoneSignInPage)
                    let fields = PairingReferenceTests.controls(in: page.view).compactMap { $0 as? UITextField }
                    #expect(fields.map { $0.placeholder } == [placeholder], "Only the current page’s field should be present")
                    let field = try #require(fields.first)
                    let parent = try #require(field.superview)
                    PairingReferenceTests.reveal(field)
                    PairingReferenceTests.checkTap(field, in: window)
                    try #require(field.becomeFirstResponder())
                    field.text = ""
                    for key in text {
                        field.insertText(String(key))
                        await Task.yield()
                        page.view.layoutIfNeeded()
                        #expect(field.isFirstResponder)
                        #expect(field.superview === parent)
                        #expect(field.window === window)
                    }
                    #expect(field.text == text)
                    if surface == .code {
                        try await PairingReferenceTests.wait {
                            PairingReferenceTests.controls(in: page.view).contains {
                                $0.accessibilityLabel == "Sign in" && $0.isEnabled
                            }
                        }
                    }
                    let snapshots = page.snapshotsApplied
                    let configurations = page.viewsConfigured
                    for _ in 0..<3 { page.refresh() }
                    #expect(field.isFirstResponder)
                    #expect(field.text == text)
                    #expect(page.snapshotsApplied == snapshots)
                    #expect(page.viewsConfigured == configurations)
                    field.resignFirstResponder()
                }
                if surface == .email {
                    let choice = try #require(flow.topViewController as? PairingSignInController)
                    try await press("This phone: Robin's phone", in: choice.view, window: window)
                    try await Self.waitForSubpage(of: choice, in: flow)
                    try await checkField("e.g. Robin's phone", entering: "a sample name")
                    try await press("Back", in: try #require(flow.topViewController).view, window: window)
                    try await PairingReferenceTests.wait { flow.topViewController === choice && flow.transitionCoordinator == nil }
                    try await press("Sign in with email", in: choice.view, window: window)
                    try await Self.waitForSubpage(of: choice, in: flow)
                    try await checkField("you@example.com", entering: "sample@example.com")
                } else {
                    // The fixture starts at the code step, so the stack adds
                    // the email and code pages after its root has appeared.
                    try await PairingReferenceTests.wait {
                        flow.viewControllers.count == 3 && flow.transitionCoordinator == nil
                            && flow.topViewController?.viewIfLoaded?.window === window
                    }
                    window.layoutIfNeeded()
                    try await checkField("8-digit code", entering: "12345678")
                }
            }
        }
    }

    private static func waitForSubpage(of choice: PairingSignInController, in flow: PairingFlowController) async throws {
        try await PairingReferenceTests.wait {
            flow.topViewController !== choice && flow.transitionCoordinator == nil && flow.topViewController?.viewIfLoaded?.window != nil
        }
    }

    @Test func nativeNavigationControlsActuallyLeave() async throws {
        for (surface, action) in [(Fixture.Surface.scan, "Cancel"), (.qrPaired, "Done"), (.proved, "Done"),
                                  (.cannotProve, "Done"), (.addComputer, "Done")] {
            let presenter = UIViewController()
            try await withWindow(presenter) { window in
                let page = Fixture.make(surface)
                page.modalPresentationStyle = .fullScreen
                await withCheckedContinuation { resume in presenter.present(page, animated: false) { resume.resume() } }
                try await press(action, in: page.view, window: window)
                try await PairingReferenceTests.wait { presenter.presentedViewController == nil }
            }
        }
        for (surface, buttonIndex) in [(Fixture.Surface.remoteInstructions, 0), (.compare, 0), (.mismatch, 1)] {
            let list = UIViewController()
            let navigation = UINavigationController(rootViewController: list)
            navigation.setNavigationBarHidden(true, animated: false)
            try await withWindow(navigation) { window in
                let page = Fixture.make(surface)
                navigation.pushViewController(page, animated: false)
                try await press("Back", index: buttonIndex, in: page.view, window: window)
                try await PairingReferenceTests.wait { navigation.topViewController === list }
            }
        }
    }

    @Test func pasteIsDrawnByTheSystemControlWithoutACustomFace() async throws {
        let screen = Fixture.make(.scanDenied)
        try await withWindow(screen) { _ in
            let paste = try #require(PairingReferenceTests.controls(in: screen.view).compactMap { $0 as? UIPasteControl }.first)
            let container = try #require(paste.superview)
            #expect(!container.subviews.contains { $0 !== paste && $0.frame.intersects(paste.frame) })
        }
    }

    @Test func pasteCapsuleKeepsTheWholeControlUncovered() async throws {
        let edge = try #require(PaperButton.Style(kind: .quiet).border)
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let screen = Fixture.make(.scanDenied)
            screen.traitOverrides.preferredContentSizeCategory = category
            try await withWindow(screen) { window in
                let paste = try #require(PairingReferenceTests.controls(in: screen.view).compactMap { $0 as? UIPasteControl }.first)
                PairingReferenceTests.reveal(paste)
                let capsule = try #require(paste.superview)
                #expect(capsule.subviews == [paste])
                #expect(capsule.layer.borderWidth == edge.width)
                #expect(capsule.layer.borderColor == edge.color.resolvedColor(with: capsule.traitCollection).cgColor)
                #expect(capsule.layer.cornerRadius == min(capsule.bounds.width, capsule.bounds.height) / 2)
                #expect(paste.frame == capsule.bounds.insetBy(dx: edge.width, dy: edge.width))
                #expect(paste.alpha == 1 && !paste.isHidden)
                let frame = paste.convert(paste.bounds, to: window)
                #expect(window.bounds.contains(frame))

                // Hit testing should not depend on what the simulator happens to have copied.
                paste.isEnabled = true
                PairingReferenceTests.checkTap(paste, in: window)
                var child: UIView = paste
                while let ancestor = child.superview {
                    let position = try #require(ancestor.subviews.firstIndex(of: child))
                    for (index, sibling) in ancestor.subviews.enumerated() where !sibling.isHidden && sibling.alpha > 0.01 {
                        let isInFront = sibling.layer.zPosition > child.layer.zPosition
                            || (sibling.layer.zPosition == child.layer.zPosition && index > position)
                        if isInFront {
                            #expect(!sibling.convert(sibling.bounds, to: window).intersects(frame),
                                    "\(type(of: sibling)) overlaps the system Paste control")
                        }
                    }
                    child = ancestor
                }
            }
        }
    }

    @Test func revokingTheFlowDismissesItsScanner() async throws {
        let environment = Fixture.environment()
        let model = Fixture.flow(.pairComputer, environment: environment)
        let flow = PairingFlowController(model: model, environment: environment, sceneState: .foregroundInactive,
                                         fixtureComputers: Fixture.computers(.computers))
        try await withWindow(flow) { window in
            try await press("Scan or paste its pairing code", in: flow.view, window: window)
            try await PairingReferenceTests.wait { flow.presentedViewController is QRPairingController }
            model.markRevoked()
            try await PairingReferenceTests.wait { flow.route == .revoked && flow.presentedViewController == nil }
        }
    }

    @Test func eitherComputerListOpensOneRemoteInstructionsPage() async throws {
        let flow = try #require(Fixture.make(.computers) as? PairingFlowController)
        try await withWindow(flow) { window in
            let list = try #require(flow.topViewController)
            let row = try #require(PairingReferenceTests.controls(in: list.view).first { $0.accessibilityLabel == "Studio, Online" })
            PairingReferenceTests.checkTap(row, in: window)
            row.sendActions(for: .touchUpInside)
            try await PairingReferenceTests.wait { flow.topViewController is RemotePairingInstructions && flow.transitionCoordinator == nil }
            row.sendActions(for: .touchUpInside)
            try await Task.sleep(for: .milliseconds(400))
            #expect(flow.viewControllers.count == 2)
            try await startRemotePairing(in: flow, window: window)
        }
        let sheet = try #require(Fixture.make(.addComputer) as? AddComputerSheet)
        try await withWindow(sheet) { window in
            let page = try #require(sheet.topViewController as? UITableViewController)
            let table = try #require(page.tableView)
            let path = IndexPath(row: 0, section: 1)
            try await PairingReferenceTests.wait { table.cellForRow(at: path)?.accessibilityLabel == "Studio, Online" }
            table.delegate?.tableView?(table, didSelectRowAt: path)
            try await PairingReferenceTests.wait { sheet.topViewController is RemotePairingInstructions && sheet.transitionCoordinator == nil }
            table.delegate?.tableView?(table, didSelectRowAt: path)
            try await Task.sleep(for: .milliseconds(400))
            #expect(sheet.viewControllers.count == 2)
            try await startRemotePairing(in: sheet, window: window)
        }
    }

    private func startRemotePairing(in navigation: UINavigationController, window: UIWindow) async throws {
        let page = try #require(navigation.topViewController as? RemotePairingInstructions)
        let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
        #expect(labels.contains("Confirm on another computer"))
        #expect(!labels.contains("Add Studio"))
        #expect(!labels.contains { $0.hasPrefix("Code: ") })
        page.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        try await press("Continue", in: page.view, window: window)
        try await PairingReferenceTests.wait {
            navigation.topViewController is RemotePairingScreen && navigation.transitionCoordinator == nil
        }
    }

    /// One computer alone has no other that could confirm it, so its row leads nowhere.
    @Test func aLoneComputerStandsOnTheAccountWithoutAWayToConfirmIt() async throws {
        func row(_ digit: String, _ name: String) -> RdvRegistryRow {
            RdvRegistryRow(x25519PubkeyHex: String(repeating: digit, count: 64), ed25519PubkeyHex: String(repeating: "f", count: 64),
                name: name, platform: "linux", candidates: [], lastSeenMs: "1", online: true,
                reenrolledAfterTombstone: false, capabilities: ["fed-serve"])
        }
        for rows in [[row("3", "Studio")], [row("3", "Studio"), row("4", "Workshop")]] {
            let environment = Fixture.environment()
            let page = PairingFlowController(model: Fixture.flow(.pairComputer, environment: environment), environment: environment,
                sceneState: .foregroundInactive,
                fixtureComputers: .init(account: AddComputerModel { rows }, remotePairing: Fixture.remote(.remoteEmpty)))
            let isAlone = rows.count == 1
            try await withWindow(page) { window in
                let spoken = isAlone ? "Studio, Online · Not paired" : "Studio, Online"
                try await PairingReferenceTests.wait { UIKitComparison.accessibility(in: window).contains { $0.label == spoken } }
                let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
                #expect(labels.contains("On your account") == isAlone)
                #expect(labels.contains("Or confirm on another computer") == !isAlone)
                #expect(PairingReferenceTests.controls(in: page.view).contains { $0.accessibilityLabel == spoken } == !isAlone)
            }
        }
    }

    @Test func accountSectionRequiresRemotePairing() async throws {
        for readFails in [false, true] {
            try await checkAccountSectionWithoutRemotePairing(readFails: readFails)
        }
    }

    private func checkAccountSectionWithoutRemotePairing(readFails: Bool) async throws {
        let environment = Fixture.environment()
        let first = Fixture.computers(readFails ? .accountFailed : .computers, remoteAvailable: false)
        let later = Fixture.computers(readFails ? .addComputerFailed : .addComputer, remoteAvailable: false)
        let flow = PairingFlowController(model: Fixture.flow(.pairComputer, environment: environment), environment: environment,
            sceneState: .foregroundInactive, fixtureComputers: first)
        let sheet = AddComputerSheet(environment: environment, fixtureComputers: later)

        for (page, account, scanLabel) in [(flow as UIViewController, first.account, "Scan or paste its pairing code"),
                                          (sheet as UIViewController, later.account, "Scan or paste a pairing code")] {
            try await withWindow(page) { window in
                #expect(account.readState == (readFails ? .failed : .read))
                if !readFails {
                    #expect(account.offered(paired: [], phoneKeyHex: nil).map(\.name) == ["Studio", "Workshop"])
                }
                let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
                #expect(labels.contains(scanLabel))
                #expect(!labels.contains("Or confirm on another computer"))
                #expect(!labels.contains("On your account"))
                #expect(!labels.contains { $0.hasPrefix("Studio,") || $0.hasPrefix("Workshop,") })
                #expect(!labels.contains { $0.hasPrefix("Couldn't check your account") })
            }
        }
    }

    @Test func scannerDuringSaveIgnoresEscape() async throws {
        let presenter = UIViewController()
        try await withWindow(presenter) { window in
            let screen = Fixture.make(.saving)
            screen.modalPresentationStyle = .fullScreen
            await withCheckedContinuation { resume in presenter.present(screen, animated: false) { resume.resume() } }
            try await PairingReferenceTests.wait {
                PairingReferenceTests.controls(in: screen.view).contains { $0.accessibilityLabel == "Cancel" }
            }
            #expect(screen.isModalInPresentation)
            HomeKeyboardEscape.close(in: window)
            #expect(!screen.isBeingDismissed)
        }
    }

    @Test func unchangedNativePairingStatesDoNotReconfigure() async throws {
        for surface in [Fixture.Surface.welcome, .email, .computers, .revoked, .remoteInstructions, .compare, .scan, .paired, .addComputer] {
            let controller = Fixture.make(surface)
            try await withWindow(controller) { _ in
                let page = (controller as? UINavigationController)?.topViewController ?? controller
                if let sheet = controller as? AddComputerSheet {
                    let before = (sheet.snapshotsApplied, sheet.viewsConfigured)
                    try #require(before.0 > 0 && before.1 > 0)
                    for _ in 0..<3 { sheet.refreshForTesting() }
                    #expect(sheet.snapshotsApplied == before.0 && sheet.viewsConfigured == before.1)
                } else if let menu = page as? MenuScrollPage {
                    let before = (menu.snapshotsApplied, menu.viewsConfigured)
                    try #require(before.0 > 0 && before.1 > 0)
                    for _ in 0..<3 { menu.refresh() }
                    #expect(menu.snapshotsApplied == before.0 && menu.viewsConfigured == before.1)
                } else if let qr = page as? QRPairingController {
                    let before = qr.viewsConfigured
                    try #require(before > 0)
                    for _ in 0..<3 { qr.refresh() }
                    #expect(qr.viewsConfigured == before)
                } else if let paired = page as? PairingPairedController {
                    let before = paired.viewsConfigured
                    try #require(before > 0)
                    paired.view.setNeedsLayout()
                    paired.view.layoutIfNeeded()
                    #expect(paired.viewsConfigured == before)
                } else {
                    Issue.record("Missing counters for \(surface)")
                }
            }
        }
    }

    @Test func scannerHeaderKeepsItsSingleRowAtTheLargestTextSize() async throws {
        for (surface, action) in [(Fixture.Surface.words, "Cancel"), (.qrPaired, "Done")] {
            let page = Fixture.make(surface)
            try await withWindow(page) { window in
                let previousSize = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
                    ? window.traitOverrides.preferredContentSizeCategory : nil
                defer {
                    if let previousSize { window.traitOverrides.preferredContentSizeCategory = previousSize }
                    else { window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
                }
                window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
                try await PairingReferenceTests.wait {
                    PairingReferenceTests.controls(in: page.view).contains { $0.accessibilityLabel == action && $0.showsLargeContentViewer }
                }
                let close = try #require(PairingReferenceTests.controls(in: page.view).first { $0.accessibilityLabel == action })
                let label = try #require(close.subviews.compactMap { $0 as? UILabel }.first)
                let font = try #require(label.font)
                let frame = close.convert(close.bounds, to: window)
                let heading = try #require(UIKitComparison.accessibility(in: window)
                    .first { $0.label == "Add a computer" }?.frame)
                let sheet = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
                let width = (action as NSString).size(withAttributes: [.font: font]).width
                #expect(close.traitCollection.preferredContentSizeCategory == .extraExtraExtraLarge)
                #expect(close.largeContentTitle == action)
                #expect(close.superview?.interactions.contains { $0 is UILargeContentViewerInteraction } == true)
                #expect(label.bounds.width >= width - 1 && label.bounds.height <= font.lineHeight + 1)
                #expect(abs(heading.midY - frame.midY) <= 1 && frame.maxX < heading.minX)
                #expect(frame.maxY < sheet.convert(sheet.bounds, to: window).minY)
                PairingReferenceTests.checkTap(close, in: window)
            }
        }
    }

    @Test func longComputerListsReachTheBottomEdge() async throws {
        let environment = Fixture.environment()
        let flow = PairingFlowController(model: Fixture.flow(.pairComputer, environment: environment), environment: environment,
            sceneState: .foregroundInactive, fixtureComputers: Fixture.computers(.computers, extraRows: 45))
        let sheet = AddComputerSheet(environment: environment, fixtureComputers: Fixture.computers(.addComputer, extraRows: 45))
        for container in [flow as UINavigationController, sheet] {
            try await withWindow(container) { window in
                let page = try #require(container.topViewController)
                let scroll = try #require((page as? UITableViewController)?.tableView
                    ?? (page as? MenuScrollPage)?.scroll)
                try #require(scroll.contentSize.height > scroll.bounds.height)
                #expect(abs(scroll.convert(scroll.bounds, to: page.view).maxY - page.view.bounds.maxY) <= 1)
                scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom), animated: false)
                scroll.layoutIfNeeded()
                #expect(scroll.contentOffset.y > 0)
                PairingReferenceTests.checkTaps(in: page.view, window: window)
            }
        }
    }

    private func press(_ title: String, index: Int = 0, in view: UIView, window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(180))
        let matches = PairingReferenceTests.controls(in: view).filter { $0.accessibilityLabel == title }
        try #require(matches.indices.contains(index), "Missing \(title) control; have \(matches.count)")
        let button = matches[index]
        PairingReferenceTests.reveal(button)
        PairingReferenceTests.checkTap(button, in: window)
        button.sendActions(for: .touchUpInside)
    }

    private func withWindow(_ root: UIViewController, _ body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let previous = window.rootViewController
        defer { window.rootViewController = previous }
        window.rootViewController = root
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(180))
        try await body(window)
    }
}
