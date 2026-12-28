import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor final class ReturningSignInRig {
    static let choicesStack = ["Home", "Diagnostics", "Repair options", "Sign in again", "Sign in again"]
    static let mismatch = "That’s a different account. This phone is still linked to the original one."
    static let unconfirmed = "This phone couldn’t confirm the account. Sign in again."
    let address = "Verified.phone+repair@example.com"
    let otherAccount = "01K00000000000000000000E05"
    let fixture: HandoverFixture
    let clock: EnrollFlowClock
    let warmer = FixtureLocalNetworkPermissionWarmer()
    let login: LoginModel
    private let enrollment: LiveEnrollmentService
    private let availability: LoginAvailability

    init(availability: LoginAvailability = .emailOnly) throws {
        let fixture = try HandoverFixture()
        let clock = EnrollFlowClock(fixture.clock)
        self.fixture = fixture
        self.clock = clock
        self.availability = availability
        (login, enrollment) = Self.makeSignIn(fixture: fixture, clock: clock, availability: availability)
    }

    private static func makeSignIn(fixture: HandoverFixture, clock: EnrollFlowClock, availability: LoginAvailability)
        -> (LoginModel, LiveEnrollmentService) {
        AppEnvironment.makeLiveSignIn(availability: availability) { available in
            let store = fixture.store
            let login = LoginModel(client: fixture.client, pendingStorage: store.storage, pushSealingKey: store.keys,
                                   publicationExclusion: fixture.publicationExclusion,
                                   protectedDataAvailable: { !store.snapshot.locked }, approvalTrust: { .proof(.testing(.current)) },
                                   readAPNsToken: { fixture.apns }, readDeviceToken: { store.snapshot.credential },
                                   availability: available)
            login.now = { clock.now }
            login.accountEmails = AccountEmailStore(defaults: fixture.client.preferences.legacy)
            login.persistDeviceToken = { token in store.edit { $0.events.append(.persistCredential); $0.credential = token } }
            login.onCredentialChanged = { store.note(.credentialChanged) }
            login.onEnrollmentComplete = { _ in store.note(.completed) }
            return login
        }
    }

    var verification: EnrollFlowSamples.Case { .emailVerify(jwt: fixture.jwt) }

    static var appleStart: EnrollFlowSamples.Case {
        let handle = String(repeating: "A", count: 43)
        let nonce = String(repeating: "N", count: 43)
        return reply("/v1/login/apple/native/start", #"{"login_handle":"\#(handle)","nonce":"\#(nonce)","expires_in":600}"#)
    }

    static func appleCompletion(account: String) -> EnrollFlowSamples.Case {
        let jwt = EnrollFlowSamples.accountJWT(account)
        return reply("/v1/login/apple/native/complete", #"{"status":"complete","account_jwt":"\#(jwt)","signin_context":"test-context"}"#)
    }

    private static func reply(_ path: String, _ body: String) -> EnrollFlowSamples.Case {
        .init(name: path, method: "POST", path: path, authorization: nil, requestBody: nil,
              status: 200, headers: [:], body: Data(body.utf8))
    }

    func setPin(_ account: String) {
        let preferences = fixture.client.preferences
        var settings = FedSettings.load(preferences: preferences)
        settings.accountULID = account
        settings.save(preferences: preferences)
    }

    func withDiagnostics(relaunch: Bool = false, asSheet: Bool = false, makePrompt: ((LoginMethod) -> LoginProviderPrompt)? = nil,
                         _ body: @MainActor (UINavigationController, ConnectionSettingsView, UIWindow) async throws -> Void) async throws {
        let (login, enrollment) = relaunch ? Self.makeSignIn(fixture: fixture, clock: clock, availability: availability) : (self.login, self.enrollment)
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixtures",
            enrollmentService: enrollment, localNetworkWarmer: warmer, pairingStateStore: InMemoryPairingStateStore(paired: true),
            loginModel: login, deletionGate: fixture.client.deletionGate)
        var factory = try DiagnosticsRoutingFixture(paired: true, login: login).factory
        factory.repairs.makeSignInPrompt = makePrompt
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, defaults: fixture.client.preferences.legacy, onAddComputer: {}, onUncoverHome: {},
            onRevealCallHome: {}, onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        router.useDiagnosticsPagesForTesting(factory)
        defer { router.stop() }
        let root = UIViewController()
        root.navigationItem.title = "Home"
        let navigation: UINavigationController
        if asSheet { navigation = ConnectionSettingsContainer(factory: factory, sceneState: .foregroundInactive) }
        else {
            navigation = router.navigation
            navigation.setViewControllers([root], animated: false)
            navigation.setNavigationBarHidden(true, animated: false)
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, make: { asSheet ? root : navigation }) { window, _ in
            if asSheet { await withCheckedContinuation { done in root.present(navigation, animated: false) { done.resume() } } }
            else { router.open(.settings(.diagnostics)) }
            try await waitFor("Diagnostics", in: navigation)
            let page = try #require(navigation.topViewController as? ConnectionSettingsView)
            try await body(navigation, page, window)
        }
    }

    func labels(in window: UIWindow) -> [String] { UIKitComparison.accessibility(in: window).compactMap(\.label) }

    func waitFor(_ title: String, in navigation: UINavigationController) async throws {
        try await readTestProgress("Expected \(title) on the Diagnostics stack") {
            navigation.transitionCoordinator == nil && navigation.presentedViewController == nil &&
            navigation.topViewController?.navigationItem.title == title && navigation.topViewController?.viewIfLoaded?.window != nil
        }
    }

    func waitForApproval(in navigation: UINavigationController) async throws {
        try await readTestProgress("Expected the saved approval wait") { self.approval(in: navigation)?.viewIfLoaded?.window != nil }
    }

    private func approval(in navigation: UINavigationController) -> JoiningApprovalScreen? {
        (navigation.presentedViewController ?? navigation.topViewController?.presentedViewController) as? JoiningApprovalScreen
    }

    func dismissApproval(in navigation: UINavigationController) async throws {
        let wait = try #require(approval(in: navigation))
        await withCheckedContinuation { done in wait.dismiss(animated: false) { done.resume() } }
    }

    func control(_ label: String, in navigation: UINavigationController) throws -> UIControl {
        let page = try #require(navigation.topViewController as? MenuScrollPage)
        let scroll = page.scroll
        for _ in 0..<40 {
            page.view.layoutIfNeeded()
            scroll.layoutIfNeeded()
            if let control = PairingReferenceTestsHelpers.controls(in: page.view).first(where: { $0.accessibilityLabel == label }),
               page.view.bounds.intersects(control.convert(control.bounds, to: page.view)) { return control }
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let next = min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.65)
            if next == scroll.contentOffset.y { break }
            scroll.setContentOffset(CGPoint(x: 0, y: next), animated: false)
        }
        Issue.record("Missing \(label) on \(page.navigationItem.title ?? "page")")
        throw ReadTestFailure.noProgress
    }

    func press(_ label: String, in navigation: UINavigationController) throws {
        let control = try control(label, in: navigation)
        try #require(control.isEnabled, "Disabled \(label)")
        control.sendActions(for: .touchUpInside)
    }

    func openChoices(in navigation: UINavigationController, expectingApproval: Bool = false) async throws {
        try await openSignInExplanation(in: navigation)
        try await confirmSignIn(in: navigation, expectingApproval: expectingApproval)
    }

    func openSignInExplanation(in navigation: UINavigationController) async throws {
        try press("Repair options", in: navigation)
        try await waitFor("Repair options", in: navigation)
        try press("Sign in again", in: navigation)
        try await waitFor("Sign in again", in: navigation)
        try #require(navigation.topViewController is DiagnosticsRepairExplanationPage)
    }

    func confirmSignIn(in navigation: UINavigationController, expectingApproval: Bool = false) async throws {
        try press("Continue to sign in", in: navigation)
        if expectingApproval { try await waitForApproval(in: navigation) }
        else { try await waitFor("Sign in again", in: navigation) }
        try #require(navigation.topViewController is ReturningSignInController)
    }

    func backFromChoices(in navigation: UINavigationController) async throws {
        try press("Back", in: navigation)
        try await waitFor("Sign in again", in: navigation)
        try #require(navigation.topViewController is DiagnosticsRepairExplanationPage)
        try press("Back", in: navigation)
        try await waitFor("Repair options", in: navigation)
        try press("Back", in: navigation)
        try await waitFor("Diagnostics", in: navigation)
    }

    func field(in navigation: UINavigationController) throws -> UITextField {
        let page = try #require(navigation.topViewController?.viewIfLoaded)
        return try #require(PairingReferenceTestsHelpers.controls(in: page).compactMap { $0 as? UITextField }.first)
    }

    func openEmail(in navigation: UINavigationController) async throws {
        try press("Sign in with email", in: navigation)
        try await waitFor("Sign in with email", in: navigation)
        let field = try field(in: navigation)
        field.text = "  \(address)  "
        field.sendActions(for: .editingChanged)
    }

    func sendCode(in navigation: UINavigationController) async throws {
        try await openEmail(in: navigation)
        try press("Email me a code", in: navigation)
    }

    func codeSubmit(in navigation: UINavigationController) async throws -> UIControl {
        try await waitFor("Check your email", in: navigation)
        let field = try field(in: navigation)
        field.text = "01234567"
        field.sendActions(for: .editingChanged)
        try await readTestProgress {
            guard let page = navigation.topViewController?.viewIfLoaded else { return false }
            return PairingReferenceTestsHelpers.controls(in: page).contains { $0.accessibilityLabel == "Sign in" && $0.isEnabled }
        }
        return try control("Sign in", in: navigation)
    }

    func verify(in navigation: UINavigationController) async throws {
        try await codeSubmit(in: navigation).sendActions(for: .touchUpInside)
    }

    func expectNoLeftoverRequests() {
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
        #expect(EnrollFlowStub.remaining(fixture.host) == 0)
    }
}
