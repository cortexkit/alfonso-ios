import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct DiagnosticsVisualVerificationTests: AsyncPredicateTestWaits {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/diagnostics-typed", isDirectory: true)
    private static let referenceNames: Set<String> = [
        "overview-setup-unpaired-iphone-402x874-light", "connection-log-iphone-402x874-light",
        "overview-setup-unpaired-ipad-820x1180-light", "connection-log-ipad-820x1180-light",
    ]

    @Test(arguments: [false, true], [false, true])
    func typedPagesKeepTheirContentInEachLayout(dark: Bool, largestText: Bool) async throws {
        let scene = try activeScene()
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let category: UIContentSizeCategory = largestText ? .accessibilityExtraExtraExtraLarge : .large
        let phone = scene.traitCollection.userInterfaceIdiom == .phone
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        // The shipping iPhone app is portrait-only. A wide hosted window still
        // exercises its layout. On iPad the scene starts in the test orientation.
        let environment = ProcessInfo.processInfo.environment
        let tabletOrientation = environment["ALFONSO_DIAGNOSTICS_IPAD_ORIENTATION"]
            ?? environment["TEST_RUNNER_ALFONSO_DIAGNOSTICS_IPAD_ORIENTATION"]
        let actualLandscape = scene.effectiveGeometry.interfaceOrientation.isLandscape
        if !phone, let tabletOrientation {
            try #require(["portrait", "landscape"].contains(tabletOrientation))
            try #require(actualLandscape == (tabletOrientation == "landscape"),
                "The iPad scene did not start in \(tabletOrientation)")
        }
        for landscape in phone ? [false, true] : [actualLandscape] {
            let size = viewport(in: scene, landscape: landscape)
            window.frame = CGRect(origin: .zero, size: size)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            if phone { window.traitOverrides.verticalSizeClass = landscape ? .compact : .regular }
            let geometry = "\(phone ? "iphone" : "ipad")-\(Int(size.width))x\(Int(size.height))"
            let variants = "\(geometry)-\(dark ? "dark" : "light")\(largestText ? "-axxxl" : "")"
            try await captureMatrix(in: window, variants: variants)
        }
    }

    private func captureMatrix(in window: UIWindow, variants: String) async throws {
        let populated = SettingsDiagnosticsFixture(.sample)
        let empty = SettingsDiagnosticsFixture(.empty)
        let failed = SettingsDiagnosticsFixture(.failure)
        let busy = SettingsDiagnosticsFixture(.busy)
        let factory = populated.factory
        let noNavigation: (DiagnosticsRoute) -> Void = { _ in Issue.record("Capture navigated without a tap") }
        let navigation = RootNavigationController()
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()

        func push(_ page: UIViewController) async throws {
            navigation.setViewControllers([UIViewController(), page], animated: false)
            try #require(await eventually { page.viewIfLoaded?.window === window && navigation.transitionCoordinator == nil })
        }

        func page(_ route: DiagnosticsRoute, in fixture: SettingsDiagnosticsFixture? = nil) throws -> UIViewController {
            try #require((fixture ?? populated).factory.makePage(for: route, onNavigate: noNavigation, onBack: {}))
        }

        func capture(_ name: String, _ page: UIViewController, ready: () -> Bool = { true }) async throws {
            try await push(page)
            try #require(await eventually {
                window.layoutIfNeeded()
                return ready()
            }, "\(name) did not finish loading")
            try save(page, in: window, name: "\(name)-\(variants)")
        }

        let overview = factory.makeOverview(sceneState: .foregroundActive, isPushed: true,
            onNavigate: noNavigation, onBack: {})
        try await capture("overview-paired", overview) {
            self.element("Studio", in: window)?.accessibilityValue == "Local network"
        }
        let setup = ConnectionSettingsContainer(factory: empty.factory, sceneState: .foregroundActive)
        navigation.present(setup, animated: false)
        let setupOverview = try #require(setup.topViewController as? ConnectionSettingsView)
        try #require(await eventually {
            !setup.isBeingPresented && setupOverview.viewIfLoaded?.window === window
                && self.element("Notifications", in: window)?.accessibilityValue == AppPermissionStatus.notAsked.title
        })
        try save(setupOverview, in: window, name: "overview-setup-unpaired-\(variants)")
        await withCheckedContinuation { continuation in setup.dismiss(animated: false) { continuation.resume() } }

        try await capture("overview-unpaired", empty.factory.makeOverview(sceneState: .foregroundActive,
            isPushed: true, onNavigate: noNavigation, onBack: {}))
        try await capture("computer-direct", page(.computer(SettingsDiagnosticsFixture.studio)))
        try await capture("computer-offline", page(.computer(SettingsDiagnosticsFixture.laptop)))
        try await capture("timing", page(.connectionTiming(SettingsDiagnosticsFixture.studio)))
        try await capture("account-not-checked", page(.account))

        let notifications = try #require(try page(.notifications) as? DiagnosticsNotificationsPage)
        try await capture("notifications", notifications) { notifications.snapshot?.listedCount == 1 }
        for history in populated.history {
            let name = history.title.lowercased().replacingOccurrences(of: " ", with: "-")
            try await capture(name, page(.notificationHistory(history)))
        }
        let denied = try #require(try page(.notifications, in: failed) as? DiagnosticsNotificationsPage)
        try await capture("notifications-denied", denied) { denied.snapshot?.permission == .notAllowed }
        let undetermined = try #require(try page(.notifications, in: empty) as? DiagnosticsNotificationsPage)
        try await capture("notifications-undetermined", undetermined) { undetermined.snapshot?.permission == .notAsked }

        for fixture in [populated, empty] {
            let state = fixture === empty ? "-empty" : ""
            let messages = try #require(try page(.messagesAndFiles, in: fixture) as? DiagnosticsMessagesPage)
            try await capture("messages\(state)", messages) { messages.snapshot != nil }
            let avatars = try #require(try page(.avatars, in: fixture) as? DiagnosticsAvatarsPage)
            try await capture("avatars\(state)", avatars) { avatars.snapshot != nil }
        }
        for (name, fixture) in [("connection-log", populated), ("connection-log-empty", empty), ("connection-log-failed", failed)] {
            let log = try #require(try page(.connectionLog, in: fixture) as? DiagnosticsConnectionLogPage)
            try await capture(name, log) { log.snapshot != nil }
        }
        try await capture("connection-log-preview", page(.connectionLogPreview(SettingsDiagnosticsFixture.reportBytes)))
        try await capture("settings", SettingsPage(content: .init(email: "reader@example.invalid", phoneName: "Reader’s phone",
            build: "Alfonso 1.1 (47)", storageTotal: "412 MB"), phoneRemoval: UIViewController(),
            statuses: [.speech: .notAllowed], diagnosticsVisibility: DiagnosticsVisibility(build: .release,
                readReceipt: { Issue.record("Opening Settings must not check StoreKit"); return .production })))
        try await captureRepairsAndExperiments { try await capture($0, $1) }

        // Idle navigation above reads local facts, but never fires a check, shares,
        // opens Settings, requests permission, or runs a repair.
        for fixture in [populated, empty, failed, busy] {
            #expect(fixture.calls.actions.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: fixture.exportDirectory.path))
        }

        let account = try page(.account, in: failed)
        try await push(account)
        try tap("Check account", in: account, window: window)
        try #require(await eventually {
            failed.factory.checks.accountAttempt.outcome == .answered(.inactive) && self.checkAgainEnabled(in: window)
        })
        try save(account, in: window, name: "account-failed-\(variants)")
        #expect(failed.calls.actions == [.membership])

        let confirmed = try page(.account)
        try await push(confirmed)
        try tap("Check account", in: confirmed, window: window)
        try #require(await eventually {
            factory.checks.accountAttempt.outcome == .answered(.confirmed) && self.checkAgainEnabled(in: window)
        })
        try save(confirmed, in: window, name: "account-confirmed-\(variants)")
        #expect(populated.calls.actions == [.membership])

        let checkingAccount = try page(.account, in: busy)
        try await push(checkingAccount)
        try tap("Check account", in: checkingAccount, window: window)
        try #require(await eventually { busy.calls.actions == [.membership] })
        #expect(busy.factory.checks.accountAttempt.outcome == .status(.checking))
        try save(checkingAccount, in: window, name: "account-busy-\(variants)")
        navigation.setViewControllers([UIViewController()], animated: false)
        try #require(await eventually { busy.calls.actions == [.membership, .membershipCancelled] })
        #expect(busy.factory.checks.accountAttempt.outcome == .status(.couldntCheck))

        await factory.computers.checkConnection(for: SettingsDiagnosticsFixture.studio, kind: .directConnection)
        let direct = try #require(factory.computers.rows.first?.lastAttempt)
        #expect(direct.isCurrentDirectConnection && direct.outcome == .answered)
        populated.useRelay()
        await factory.computers.refresh()
        let stale = try #require(factory.computers.rows.first?.lastAttempt)
        #expect(!stale.isCurrentDirectConnection && stale.time == direct.time)
        try await capture("computer-stale", page(.computer(SettingsDiagnosticsFixture.studio)))
        try await capture("overview-stale", overview)
    }

    private func captureRepairsAndExperiments(capture: (String, UIViewController) async throws -> Void) async throws {
        let login = LoginModel(pendingStorage: EnrollFlowHarness.storage())
        let fixture = SettingsDiagnosticsFixture(.sample, login: login)
        func make(_ route: DiagnosticsRoute) throws -> UIViewController {
            try #require(fixture.factory.makePage(for: route, onNavigate: { _ in }, onBack: {}))
        }
        login.setFixtureStep(.accountPreparing)
        try await capture("repair-options", make(.repairOptions))
        try await capture("repair-approval", make(.repairExplanation(.approval)))
        try await capture("repair-sign-in-explanation", make(.repairExplanation(.signIn)))
        try await capture("repair-different-account", make(.repairExplanation(.allowDifferentAccount)))
        login.setFixtureStep(.done, warning: EnrollmentFailureNotice(PushSealingKeyRotationFailure.missingAPNsToken,
            while: .setUpNotifications))
        try await capture("repair-notifications", make(.repairExplanation(.retryNotifications)))
        login.setFixtureStep(.email)
        try await capture("repair-sign-in", make(.repairSignIn))

        let name = "diagnostics-experiments-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let send = SendEffectSettings(defaults: defaults, visibility: DiagnosticsVisibility(build: .debug))
        let navigator = ScreenNavigator(open: { _ in }, close: {})
        try await capture("experiments", ExperimentsPage(navigator: navigator, sendEffect: send))
        try await capture("experiment-3d-robots", AvatarStageMeasurementController(heldAgentIDs: { [] }, close: {}))
        #expect(fixture.calls.actions.isEmpty)
    }

    private func activeScene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func viewport(in scene: UIWindowScene, landscape: Bool) -> CGSize {
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let sides = (min(size.width, size.height), max(size.width, size.height))
        return landscape ? CGSize(width: sides.1, height: sides.0) : CGSize(width: sides.0, height: sides.1)
    }

    private func element(_ label: String, in window: UIWindow) -> NSObject? {
        window.layoutIfNeeded()
        return WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == label }
    }

    private func checkAgainEnabled(in window: UIWindow) -> Bool {
        (element("Check again", in: window) as? UIControl)?.isEnabled == true
    }

    private func tap(_ label: String, in page: UIViewController, window: UIWindow) throws {
        window.layoutIfNeeded()
        let control = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == label && $0.isEnabled })
        #expect(control.isDescendant(of: page.view))
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        try #require(window.hitTest(center, with: nil)?.isDescendant(of: control) == true)
        control.sendActions(for: .touchUpInside)
    }

    private func save(_ page: UIViewController, in window: UIWindow, name: String) throws {
        window.layoutIfNeeded()
        let scroll = (page as? MenuScrollPage)?.scroll
        let offset = scroll?.contentOffset
        defer { if let offset { scroll?.setContentOffset(offset, animated: false) } }
        try record(page, in: window, name: name)
        if let scroll {
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            if bottom > scroll.contentOffset.y + 1 {
                scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                scroll.layoutIfNeeded()
                try record(page, in: window, name: "\(name)-bottom")
            }
        }
    }

    private func record(_ page: UIViewController, in window: UIWindow, name: String) throws {
        let accessibility = UIKitComparison.accessibility(in: window)
        try #require(!accessibility.isEmpty, "\(name) has no accessibility tree")
        if Self.referenceNames.contains(name) {
            let reference = try UIKitComparison.readAccessibility(from: Self.references, named: name)
            #expect(semanticElements(accessibility) == semanticElements(reference), "\(name) accessibility changed")
        }
        let spoken = accessibility.flatMap { [$0.label, $0.value].compactMap { $0 } }
        let visible = UIKitComparison.visibleTexts(in: page.view)
        let prohibited = [SettingsDiagnosticsFixture.rawToken, SettingsDiagnosticsFixture.rawAccount,
            "Copy public key", "Show push sealing key", "Account signing key ID", "Restore account key",
            "Treat unstamped replies as rich", "Verify enrollment (device record)", "Save & reconnect"]
        for token in prohibited {
            #expect(!(spoken + visible).contains { $0.localizedCaseInsensitiveContains(token) }, "\(name): \(token)")
        }
        guard let folder = try TestRenders.folder("matrix") else { return }
        let snapshot = try UIKitComparison.capture(window)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(snapshot.png, named: name)
        try snapshot.writeAccessibility(to: folder, named: name)
    }

    private func semanticElements(_ elements: [UIKitComparison.Element]) -> [UIKitComparison.Element] {
        elements.map { recorded in
            var element = recorded
            // Geometry is preserved for review, but a simulator OS or build number
            // change must not look like a changed Diagnostics accessibility label.
            element.frame = nil
            if element.label?.contains("  ·  iOS ") == true { element.label = "Version, build and iOS" }
            return element
        }
    }
}
