import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized) struct ReturningSignInTests {
    @Test func returningChoicesAndEmailShowOnlyTheirOwnCopy() async throws {
        let rig = try ReturningSignInRig(availability: AppEnvironment.makeLiveSignIn().0.availability)
        try await rig.withDiagnostics { navigation, diagnostics, window in
            try await rig.openSignInExplanation(in: navigation)
            #expect(navigation.viewControllers[1] === diagnostics)
            #expect(rig.login.reEnrollmentOwner == nil && !rig.login.rotatesPushSealingKeyOnEnrollment)
            #expect(rig.fixture.sent.isEmpty)
            try await rig.confirmSignIn(in: navigation)
            let labels = rig.labels(in: window)
            #expect(labels.contains("Use the CortexKit account already linked to this phone."))
            let all = ["Sign in with Apple", "Sign in with Google", "Sign in with GitHub", "Use a passkey", "Sign in with email"]
            #expect(labels.filter { all.contains($0) } == all)
            let page = try #require(navigation.topViewController)
            let controls = PairingReferenceTests.controls(in: page.view)
            #expect(controls.compactMap(\.accessibilityLabel).filter { all.contains($0) } == all)
            for text in ["This phone:", "New to CortexKit?", "Another method", ReturningSignInRig.mismatch] {
                #expect(!labels.contains { $0.contains(text) })
            }
            try await rig.openEmail(in: navigation)
            let email = rig.labels(in: window)
            #expect(email.contains("Enter the address you use for email sign-in."))
            #expect(email.contains("Email me a code"))
            #expect(!email.contains { $0.hasPrefix("If you usually sign in another way") })
            #expect(rig.fixture.sent.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aDirectOrApprovedRepairEndsOnlyAtDiagnostics(_ needsApproval: Bool) async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        fixture.script([.emailStart, rig.verification, fixture.challenge] +
                       (needsApproval ? [fixture.pending] : [try fixture.direct(), .route()]))
        try await rig.withDiagnostics { navigation, diagnostics, window in
            try await rig.openChoices(in: navigation)
            let choices = try #require(navigation.topViewController)
            try await rig.sendCode(in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(navigation.viewControllers.map(\.navigationItem.title) ==
                    ReturningSignInRig.choicesStack + ["Sign in with email", "Check your email"])

            let enrollReply = needsApproval ? fixture.pending : try fixture.direct()
            EnrollFlowStub.holdNextReply(fixture.host, path: enrollReply.path)
            defer { EnrollFlowStub.releaseReply(fixture.host) }
            let submit = try await rig.codeSubmit(in: navigation)
            submit.sendActions(for: .touchUpInside)
            submit.sendActions(for: .touchUpInside)
            try await rig.waitFor("Signing in", in: navigation)
            #expect(navigation.viewControllers[ReturningSignInRig.choicesStack.count - 1] === choices)
            try await readTestProgress { EnrollFlowStub.hasHeldReply(fixture.host) }
            EnrollFlowStub.releaseReply(fixture.host)

            if needsApproval {
                try await rig.waitForApproval(in: navigation)
                let pair = try #require(fixture.storage.load())
                #expect(pair.record.enrollmentID == rig.login.joining?.record.enrollmentID)
                #expect(!rig.labels(in: window).contains("Continue to pairing"))

                // Close the sheet and pop back to Diagnostics without discarding the pair.
                try await rig.dismissApproval(in: navigation)
                navigation.popToViewController(diagnostics, animated: false)
                try await rig.waitFor("Diagnostics", in: navigation)
                #expect(fixture.storage.load()?.record == pair.record)
                try await rig.openChoices(in: navigation, expectingApproval: true)
                #expect(navigation.topViewController !== choices)
                #expect(rig.login.joining?.record == pair.record)

                fixture.script(try fixture.collect() + [.route()])
                await rig.login.joining?.poll()
            }

            try await rig.waitFor("Phone added", in: navigation)
            let labels = rig.labels(in: window)
            #expect(labels.contains("\(UIDevice.current.name) is now on your account."))
            #expect(!labels.contains("Continue to pairing"))
            #expect(!EdgeSwipeBackDelegate.allowsSwipe(in: navigation))
            #expect(fixture.sent.first { $0.path == fixture.challenge.path }?.bodyObject["device_name"] as? String == UIDevice.current.name)
            #expect(fixture.store.snapshot.credential == fixture.token)
            #expect(fixture.events.filter { $0 == .persistCredential }.count == 1)
            #expect(fixture.events.filter { $0 == .completed }.count == 1)
            #expect(fixture.sent.filter { $0.path == rig.verification.path }.count == 1)

            try rig.press("Done", in: navigation)
            try await rig.waitFor("Diagnostics", in: navigation)
            #expect(navigation.topViewController === diagnostics)
            let sent = fixture.sent.map(\.path)
            try await rig.openChoices(in: navigation)
            #expect(rig.login.step == .methods)
            #expect(fixture.sent.map(\.path) == sent)
            #expect(await rig.warmer.warmCallCount == 0)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: [false, true])
    func aConsumedCodeReturnsToTheExactEmailWithoutAnAutomaticSend(_ afterPreparing: Bool) async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        let refused = fixture.pending.replying(with: Data(#"{"error":"enrollment_refused"}"#.utf8), status: 409)
        let preparing = afterPreparing ? [fixture.challenge, try EnrollFlowSamples.case("preparing: enroll")] : []
        let first = [.emailStart, rig.verification] + preparing + [fixture.challenge, refused]
        fixture.script(first)
        try await rig.withDiagnostics { navigation, _, window in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            if afterPreparing {
                try await rig.waitForApproval(in: navigation)
                rig.clock.advance(seconds: 901)
                await rig.login.retryPreparedEnrollment()
            }
            try await rig.waitFor("Sign in with email", in: navigation)
            try await readTestProgress { rig.labels(in: window).contains("Couldn’t finish adding this phone.") }
            #expect(navigation.viewControllers.map(\.navigationItem.title) == ReturningSignInRig.choicesStack + ["Sign in with email"])
            #expect(try rig.field(in: navigation).text == rig.address)
            #expect(rig.login.code.isEmpty)
            #expect(fixture.sent.map(\.path) == first.map(\.path))

            try rig.press("Back", in: navigation)
            try await rig.waitFor("Sign in again", in: navigation)
            #expect(fixture.sent.map(\.path) == first.map(\.path))
            fixture.script([.emailStart])
            try rig.press("Sign in with email", in: navigation)
            try await rig.waitFor("Sign in with email", in: navigation)
            #expect(try rig.field(in: navigation).text == rig.address)
            try rig.press("Email me a code", in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(fixture.sent.last?.bodyObject["email"] as? String == rig.address)
            #expect(fixture.sent.map(\.path) == first.map(\.path) + [EnrollFlowSamples.Case.emailStart.path])
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func anAddressThatTakesNoEmailStaysForCorrectionHereToo() async throws {
        let rig = try ReturningSignInRig(availability: .all)
        rig.fixture.script([.undeliverableEmail()])
        try await rig.withDiagnostics { navigation, _, window in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await readTestProgress {
                rig.labels(in: window).contains("We can’t send email to this address. Check the spelling, or sign in another way.")
            }
            #expect(rig.login.step == .email)
            #expect(try rig.field(in: navigation).text?.trimmingCharacters(in: .whitespaces) == rig.address)
        }
        rig.expectNoLeftoverRequests()
    }

    enum PoppedPage: CaseIterable { case email, code, progress }

    @Test(arguments: PoppedPage.allCases)
    func poppingAChildPageIgnoresItsLateReplyWhileChoicesStillOwnTheStack(_ popped: PoppedPage) async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        let start = EnrollFlowSamples.Case.emailStart
        let first = switch popped {
        case .email: [start]
        case .code: [start, rig.verification]
        case .progress: [start, rig.verification, fixture.challenge, try fixture.direct()]
        }
        fixture.script(first)
        EnrollFlowStub.holdNextReply(fixture.host, path: try #require(first.last).path)
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await rig.withDiagnostics { navigation, _, _ in
            try await rig.openChoices(in: navigation)
            let choices = try #require(navigation.topViewController)
            try await rig.sendCode(in: navigation)
            if popped != .email { try await rig.verify(in: navigation) }
            if popped == .progress { try await rig.waitFor("Signing in", in: navigation) }
            try await readTestProgress { EnrollFlowStub.hasHeldReply(fixture.host) }
            let previous = try #require(navigation.topViewController)
            #expect(navigation.popViewController(animated: false) === previous)
            try await rig.waitFor(popped == .email ? "Sign in again" : "Sign in with email", in: navigation)
            #expect(navigation.viewControllers[ReturningSignInRig.choicesStack.count - 1] === choices)
            EnrollFlowStub.releaseReply(fixture.host)

            fixture.script([start])
            if popped == .email { try await rig.openEmail(in: navigation) }
            try rig.press("Email me a code", in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(fixture.sent.map(\.path) == first.map(\.path) + [start.path])
            #expect(fixture.store.snapshot.credential != fixture.token)
            #expect(!fixture.events.contains(.completed))
            #expect(fixture.storage.load() == nil)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func aWrongCodeStaysOnTheSameCodePageAndCanBeTriedAgain() async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        fixture.script([.emailStart, rig.verification.replying(with: Data(#"{"status":"invalid"}"#.utf8)),
                        rig.verification, fixture.challenge, try fixture.direct(), .route()])
        try await rig.withDiagnostics { navigation, _, _ in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            let code = try #require(navigation.topViewController)
            try await rig.verify(in: navigation)
            try await readTestProgress {
                guard case .failure = rig.login.message else { return false }
                return !rig.login.isBusy
            }
            #expect(navigation.topViewController === code)
            #expect(rig.login.step == .code(email: rig.address))
            try await rig.verify(in: navigation)
            try await rig.waitFor("Phone added", in: navigation)
            #expect(fixture.sent.filter { $0.path == EnrollFlowSamples.Case.emailStart.path }.count == 1)
            #expect(fixture.store.snapshot.credential == fixture.token)
        }
        rig.expectNoLeftoverRequests()
    }

    enum Refusal: CaseIterable { case differentLogin, malformedLogin, unpinnedLogin, unreadable, differentFinal, unconfirmedFinal, unpinnedFinal, changed }

    @Test(arguments: [false, true], Refusal.allCases)
    func identityRefusalsRemoveCodeAndProgressAndDistinguishProofFromUncertainty(_ fiveMethods: Bool, _ refusal: Refusal) async throws {
        let rig = try ReturningSignInRig(availability: fiveMethods ? .all : .emailOnly)
        let fixture = rig.fixture
        if refusal == .unpinnedFinal || refusal == .unpinnedLogin { rig.setPin("") }
        if refusal == .unreadable { fixture.client.preferences.legacy.set("not settings data", forKey: FedSettings.defaultsKey) }
        let jwt = switch refusal {
        case .differentLogin: EnrollFlowSamples.accountJWT(rig.otherAccount)
        case .malformedLogin, .unpinnedLogin: EnrollFlowSamples.accountJWT("not-canonical")
        default: fixture.jwt
        }
        let verify = EnrollFlowSamples.Case.emailVerify(jwt: jwt)
        var first: [EnrollFlowSamples.Case] = refusal == .unreadable ? [] : [.emailStart, verify]
        if [.differentFinal, .unconfirmedFinal, .unpinnedFinal].contains(refusal) {
            let direct = try fixture.direct()
            var body = direct.object
            body["device_token"] = refusal == .unconfirmedFinal ? "opaque" : StoredFedSettingsTests.AccountPinTests.token(account: rig.otherAccount)
            first += [fixture.challenge, direct.replying(with: try JSONSerialization.data(withJSONObject: body))]
        }
        let notice = switch refusal {
        case .differentLogin, .differentFinal: ReturningSignInRig.mismatch
        case .changed: "Couldn’t verify the code."
        case .unreadable: "Couldn’t email you a code."
        default: ReturningSignInRig.unconfirmed
        }
        fixture.script(first)
        if refusal == .changed { EnrollFlowStub.holdNextReply(fixture.host, path: verify.path) }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await rig.withDiagnostics { navigation, _, window in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            if refusal != .unreadable { try await rig.verify(in: navigation) }
            if refusal == .changed {
                try await readTestProgress { EnrollFlowStub.hasHeldReply(fixture.host) }
                rig.setPin(rig.otherAccount)
                EnrollFlowStub.releaseReply(fixture.host)
            }
            try await rig.waitFor("Sign in again", in: navigation)
            try await readTestProgress { rig.labels(in: window).contains(notice) }
            #expect(navigation.viewControllers.map(\.navigationItem.title) == ReturningSignInRig.choicesStack)
            #expect(rig.login.step == .methods)
            #expect(rig.labels(in: window).contains(ReturningSignInRig.mismatch) == (notice == ReturningSignInRig.mismatch))
            #expect(fixture.sent.map(\.path) == first.map(\.path))
            #expect(!fixture.events.contains(.persistCredential))
            #expect(!fixture.events.contains(.completed))
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func anUnfinishedRouteCanBeRetriedFromChoicesWithoutAnotherEnrollment() async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        fixture.script([.emailStart, rig.verification, fixture.challenge, try fixture.direct(), .route(status: 503)])
        try await rig.withDiagnostics { navigation, _, window in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            try await rig.waitFor("Phone added", in: navigation)
            #expect(rig.login.pushRouteWarning != nil)
            try rig.press("Done", in: navigation)
            try await rig.waitFor("Diagnostics", in: navigation)
            try await rig.openChoices(in: navigation)
            #expect(rig.login.step == .methods)
            let labels = rig.labels(in: window)
            let retry = try #require(labels.firstIndex(of: "Retry notification setup"))
            let email = try #require(labels.firstIndex(of: "Sign in with email"))
            #expect(retry < email)
            fixture.script([.route()])
            EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
            defer { EnrollFlowStub.releaseReply(fixture.host) }
            try rig.press("Retry notification setup", in: navigation)
            try await readTestProgress { EnrollFlowStub.hasHeldReply(fixture.host) }
            #expect(rig.login.isBusy)
            try await rig.backFromChoices(in: navigation)
            try await rig.openChoices(in: navigation)
            #expect(rig.login.isBusy)
            #expect(try !rig.control("Sign in with email", in: navigation).isEnabled)
            EnrollFlowStub.releaseReply(fixture.host)
            try await readTestProgress { rig.login.pushRouteWarning == nil && !rig.login.isBusy }
            #expect(fixture.sent.filter { $0.path == fixture.challenge.path }.count == 1)
            #expect(fixture.routes.count == 2)
            #expect(fixture.events.filter { $0 == .completed }.count == 1)
            // The chooser rebuilds its controls on the main actor after the model changes.
            try await readTestProgress("Email sign-in stayed disabled after notification setup") {
                guard let page = navigation.topViewController?.viewIfLoaded else { return false }
                return PairingReferenceTests.controls(in: page).contains {
                    $0.accessibilityLabel == "Sign in with email" && $0.isEnabled
                }
            }
            try await rig.openEmail(in: navigation)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func aRelaunchResumesTheSavedApprovalBeforeOfferingMethods() async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        fixture.script([.emailStart, rig.verification, fixture.challenge, fixture.pending])
        try await rig.withDiagnostics { navigation, diagnostics, _ in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            try await rig.waitForApproval(in: navigation)
            try await rig.dismissApproval(in: navigation)
            navigation.popToViewController(diagnostics, animated: false)
        }
        let saved = try #require(fixture.storage.load())
        let sent = fixture.sent.map(\.path)
        try await rig.withDiagnostics(relaunch: true) { navigation, diagnostics, window in
            try await rig.openChoices(in: navigation, expectingApproval: true)
            try await rig.dismissApproval(in: navigation)
            try await readTestProgress { rig.labels(in: window).contains("Waiting for your account — show the request") }
            #expect(!rig.labels(in: window).contains("Sign in with email"))
            try await rig.backFromChoices(in: navigation)
            #expect(navigation.topViewController === diagnostics)
            #expect(fixture.storage.load()?.record == saved.record)
            #expect(fixture.storage.load()?.token == saved.token)
            #expect(fixture.sent.map(\.path) == sent)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: [false, true])
    func aProviderOutageOrRefusalReturnsToChoicesWithoutEnrollment(_ outage: Bool) async throws {
        let rig = try ReturningSignInRig(availability: .all)
        let fixture = rig.fixture
        let start = ReturningSignInRig.appleStart
        let replies = outage ? [start.replying(with: Data(#"{"error":"temporarily_unavailable"}"#.utf8), status: 503)] :
            [start, ReturningSignInRig.appleCompletion(account: rig.otherAccount)]
        fixture.script(replies)
        var prompted = 0
        try await rig.withDiagnostics(makePrompt: { _ in .apple(ClosurePhoneLoginPrompt { _ in
            prompted += 1
            return .init(identityToken: "apple-proof", authorizationCode: "apple-code")
        }) }) { navigation, _, window in
            try await rig.openChoices(in: navigation)
            try rig.press("Sign in with Apple", in: navigation)
            let notice = outage ? "Couldn’t sign in with Apple. Try again." : ReturningSignInRig.mismatch
            try await readTestProgress { rig.labels(in: window).contains(notice) }
            #expect(rig.login.step == .methods)
            #expect(navigation.topViewController is ReturningSignInController)
            #expect(prompted == (outage ? 0 : 1))
            #expect(fixture.sent.map(\.path) == replies.map(\.path))
            #expect(fixture.events.isEmpty)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func aSystemPresentationAndSceneInactivityDoNotCancelTheOwningProvider() async throws {
        let rig = try ReturningSignInRig(availability: .all)
        let fixture = rig.fixture
        let pause = HandoverPause()
        defer { pause.resume() }
        fixture.script([ReturningSignInRig.appleStart, ReturningSignInRig.appleCompletion(account: fixture.account),
                        fixture.challenge, try fixture.direct(), .route()])
        try await rig.withDiagnostics(makePrompt: { _ in .apple(ClosurePhoneLoginPrompt { _ in
            await pause.hold()
            return .init(identityToken: "apple-proof", authorizationCode: "apple-code")
        }) }) { navigation, _, _ in
            try await rig.openChoices(in: navigation)
            let button = try rig.control("Sign in with Apple", in: navigation)
            button.sendActions(for: .touchUpInside)
            button.sendActions(for: .touchUpInside)
            try await readTestProgress { pause.reached }
            let page = try #require(navigation.topViewController as? ReturningSignInController)
            let systemPage = UIViewController()
            systemPage.modalPresentationStyle = .fullScreen
            await withCheckedContinuation { done in page.present(systemPage, animated: false) { done.resume() } }
            page.setSceneState(.foregroundInactive)
            #expect(rig.login.step == .provider(.apple))
            await withCheckedContinuation { done in systemPage.dismiss(animated: false) { done.resume() } }
            page.setSceneState(.foregroundActive)
            pause.resume()
            try await rig.waitFor("Phone added", in: navigation)
            #expect(fixture.sent.filter { $0.path == ReturningSignInRig.appleStart.path }.count == 1)
            #expect(fixture.sent.first { $0.path == fixture.challenge.path }?.bodyObject["device_name"] as? String == UIDevice.current.name)
            #expect(fixture.store.snapshot.credential == fixture.token)
        }
        rig.expectNoLeftoverRequests()
    }
}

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
            if let control = PairingReferenceTests.controls(in: page.view).first(where: { $0.accessibilityLabel == label }),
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
        return try #require(PairingReferenceTests.controls(in: page).compactMap { $0 as? UITextField }.first)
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
            return PairingReferenceTests.controls(in: page).contains { $0.accessibilityLabel == "Sign in" && $0.isEnabled }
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
