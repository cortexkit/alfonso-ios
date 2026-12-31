import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ExperimentsActivationTests {
    @Test func debugIsEligibleForEveryReceiptButTheMenuStillNeedsFiveTaps() {
        for result in ExperimentEligibility.Receipt.allCases {
            #expect(ExperimentEligibility.allowsExperiments(.debug, result))
        }
        let run = DiagnosticsVisibility(build: .debug, readReceipt: {
            Issue.record("Debug must not read StoreKit")
            return .absent
        })
        #expect(run.isEligible)
        #expect(run.foregroundDidActivate(hasSavedActivePreference: true) == nil)
        tapFourTimes(run)
        run.tapAbout()
        #expect(run.canOpenExperiments)
        #expect(!run.canAttemptReveal)
        let nextRun = DiagnosticsVisibility(build: .debug)
        #expect(nextRun.isEligible && !nextRun.canOpenExperiments)
        #expect(nextRun.tapCount == 0)
    }

    @Test func releaseEligibilityRequiresTheVerifiedSandboxEnvironment() {
        #expect(ExperimentEligibility.allowsExperiments(.release, .sandbox))
        let denied: [ExperimentEligibility.Receipt] = [.production, .xcode, .unverified, .absent]
        for result in denied {
            #expect(!ExperimentEligibility.allowsExperiments(.release, result), "\(result)")
        }
    }

    @Test(arguments: [ExperimentEligibility.Receipt.absent, .unverified])
    func onlyAnotherFullGestureCanRetryAnInconclusiveRead(result: ExperimentEligibility.Receipt) async {
        var reads = 0
        let run = DiagnosticsVisibility(build: .release, readReceipt: {
            reads += 1
            return reads == 1 ? result : .sandbox
        })
        #expect(run.foregroundDidActivate(hasSavedActivePreference: false) == nil)
        #expect(run.foregroundDidActivate(hasSavedActivePreference: true) == nil)
        tapFourTimes(run)
        #expect(reads == 0)
        await run.tapAbout()?.value
        #expect(reads == 1)
        #expect(!run.isEligible && !run.canOpenExperiments)
        tapFourTimes(run)
        #expect(reads == 1)
        await run.tapAbout()?.value
        #expect(reads == 2)
        #expect(run.isEligible && run.canOpenExperiments)
        for _ in 0..<10 { #expect(run.tapAbout() == nil) }
        #expect(reads == 2)
    }

    @Test func aGestureReusesAnOutstandingFirstForegroundProbe() async throws {
        var reads = 0
        let run = DiagnosticsVisibility(build: .release, readReceipt: {
            reads += 1
            return .sandbox
        })
        let foregroundTask = try #require(run.foregroundDidActivate(hasSavedActivePreference: true))
        #expect(reads == 0)
        #expect(!run.isEligible && !run.canOpenExperiments)
        #expect(run.foregroundDidActivate(hasSavedActivePreference: true) == nil)
        tapFourTimes(run)
        let gestureTask = try #require(run.tapAbout())
        await foregroundTask.value
        await gestureTask.value
        #expect(reads == 1)
        #expect(run.isEligible && run.canOpenExperiments)
    }

    @Test func savedChoicesReactivateSilentlyInSandboxAndStayStoredOnPublicRelaunch() async throws {
        let suite = "experiments-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved: [String: Any] = ["chat.sendEffect.isOn": true, "chat.sendEffect.colour": "clearGlass",
                                    "chat.sendEffect.oneLineTime": 1.4]
        defaults.setPersistentDomain(saved, forName: suite)

        var sandboxReads = 0
        var publish: @MainActor () -> Void = {}
        let sandbox = DiagnosticsVisibility(build: .release, readReceipt: {
            sandboxReads += 1
            return .sandbox
        }, publishEligibility: { publish() })
        let send = SendEffectSettings(defaults: defaults, visibility: sandbox)
        publish = { [weak send] in send?.publishChange() }
        var sendChanges: [Bool] = []
        let center = NotificationCenter.default
        let sent = center.addObserver(forName: SendEffectSettings.didChange, object: send, queue: nil) { _ in
            MainActor.assumeIsolated { sendChanges.append(send.isOn) }
        }
        defer { center.removeObserver(sent) }

        expectSafeDefaults(send)
        let activation = try #require(sandbox.foregroundDidActivate(hasSavedActivePreference: send.storedIsOn))
        expectSafeDefaults(send)
        #expect(sandboxReads == 0)
        await activation.value
        #expect(send.isOn)
        #expect(send.runs == !UIAccessibility.isReduceMotionEnabled)
        #expect(send.colour == .clearGlass && send.landingTime == 1.4)
        #expect(sendChanges == [true])
        #expect(sandboxReads == 1 && !sandbox.canOpenExperiments)
        #expect(sandbox.foregroundDidActivate(hasSavedActivePreference: true) == nil)
        tapFourTimes(sandbox)
        sandbox.tapAbout()
        #expect(sandbox.canOpenExperiments && sandboxReads == 1)
        #expect(sendChanges == [true])
        #expect(NSDictionary(dictionary: saved).isEqual(to: defaults.persistentDomain(forName: suite) ?? [:]))

        var publicReads = 0
        let publicRun = DiagnosticsVisibility(build: .release, readReceipt: {
            publicReads += 1
            return .production
        }, publishEligibility: { Issue.record("Public eligibility must not change") })
        let reopened = try #require(UserDefaults(suiteName: suite))
        let publicSend = SendEffectSettings(defaults: reopened, visibility: publicRun)
        expectSafeDefaults(publicSend)
        await publicRun.foregroundDidActivate(hasSavedActivePreference: publicSend.storedIsOn)?.value
        expectSafeDefaults(publicSend)
        #expect(!publicRun.canOpenExperiments && !publicRun.canAttemptReveal)
        for _ in 0..<10 { #expect(publicRun.tapAbout() == nil) }
        #expect(publicReads == 1)
        #expect(NSDictionary(dictionary: saved).isEqual(to: reopened.persistentDomain(forName: suite) ?? [:]))
    }

    private func expectSafeDefaults(_ send: SendEffectSettings) {
        #expect(send.storedIsOn)
        #expect(!send.isOn && !send.runs)
        #expect(send.colour == .ours && send.landingTime == SendEffectSettings.defaultLandingTime)
    }

    @Test func bothSettingsDestinationsRequireEligibilityAndTheReveal() async throws {
        var probes = 0
        let visibility = DiagnosticsVisibility(build: .release, readReceipt: {
            probes += 1
            return .sandbox
        })
        let environment = AppEnvironment(
            managementClient: ProjectsFixtureClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true), diagnosticsVisibility: visibility)
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        let navigation = router.navigation
        let root = UIViewController()
        navigation.setViewControllers([root], animated: false)
        let routes: [SettingsRoute] = [.experiments, .experimentMeasurement]
        for route in routes { router.open(.settings(route)) }
        #expect(navigation.viewControllers == [root])
        router.open(.settings(.diagnostics))
        let diagnostics = try #require(navigation.topViewController as? ConnectionSettingsView)
        diagnostics.loadViewIfNeeded()
        navigation.popViewController(animated: false)
        await Task.yield()
        #expect(probes == 0)

        await visibility.foregroundDidActivate(hasSavedActivePreference: true)?.value
        #expect(visibility.isEligible && !visibility.canOpenExperiments)
        for route in routes { router.open(.settings(route)) }
        #expect(navigation.viewControllers == [root])
        tapFourTimes(visibility)
        visibility.tapAbout()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        router.open(.settings(.experiments))
        let experiments = try #require(navigation.topViewController as? ExperimentsPage)
        try await PairingReferenceTestsHelpers.wait { experiments.viewIfLoaded?.window === window && navigation.transitionCoordinator == nil }
        let scroll = experiments.scroll
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height
            + scroll.adjustedContentInset.bottom)), animated: false)
        window.layoutIfNeeded()
        let elements = WindowAccessibilityTree.elements(in: window)
        let labels = elements.compactMap(\.accessibilityLabel)
        #expect(!labels.contains("3D creatures on agent pages"))
        #expect(!labels.contains { $0.hasPrefix("3D avatars") })
        #expect(!labels.contains("Quiet mark"))
        let measurement = try #require(elements.compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == "3D robots" })
        let center = measurement.convert(CGPoint(x: measurement.bounds.midX, y: measurement.bounds.midY), to: window)
        try #require(window.hitTest(center, with: nil)?.isDescendant(of: measurement) == true)
        measurement.sendActions(for: .touchUpInside)
        try await PairingReferenceTestsHelpers.wait {
            navigation.topViewController is AvatarStageMeasurementController && navigation.transitionCoordinator == nil
        }
        let stage = try #require(navigation.topViewController as? AvatarStageMeasurementController)
        stage.view.layoutIfNeeded()
        #expect(stage.view.convert(stage.view.bounds, to: window) == window.bounds)
        #expect(navigation.popViewController(animated: false) is AvatarStageMeasurementController)
        #expect(navigation.topViewController === experiments)
        #expect(probes == 1)
    }

    private func tapFourTimes(_ run: DiagnosticsVisibility) {
        for tap in 1...4 {
            #expect(run.tapAbout() == nil)
            #expect(!run.canOpenExperiments)
            #expect(run.tapCount == tap)
        }
    }
}
