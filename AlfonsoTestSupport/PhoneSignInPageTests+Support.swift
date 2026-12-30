import AuthenticationServices
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
final class FirstUseSignInRig {
    typealias Reply = EnrollFlowSamples.Case

    static let mismatch = "That’s a different account. This phone is still linked to the original one."
    let otherAccount = "01K00000000000000000000E05"
    let address = "Alex.Example@sign-in.invalid"
    let host = EnrollFlowStub.newHost()
    let store = EnrollmentHandoverStore()
    let warmer = FixtureLocalNetworkPermissionWarmer()
    let pairing = InMemoryPairingStateStore()
    let clock: EnrollFlowClock
    let challenge: Reply
    let pending: Reply
    let account: String
    let token: String
    let deletionGate: AccountDeletionGate
    private let defaults: UserDefaults
    private let suite = "first-use-pages-\(UUID())"
    private let client: AccountClient
    private let availability: LoginAvailability

    lazy var login: LoginModel = {
        let login = LoginModel(client: client, pendingStorage: store.storage, pushSealingKey: store.keys,
                               publicationExclusion: PushRoutePublicationExclusion(),
                               protectedDataAvailable: { [store] in !store.snapshot.locked },
                               approvalTrust: { .proof(.testing(.current)) }, readAPNsToken: { nil }, readDeviceToken: { nil },
                               availability: availability)
        login.now = { [clock] in clock.now }
        login.sleep = { _ in throw CancellationError() }
        login.accountEmails = AccountEmailStore(defaults: defaults)
        login.persistDeviceToken = { [store] token in store.edit { $0.credential = token } }
        return login
    }()

    private lazy var enrollment = LiveEnrollmentService { [weak self] in self?.login.step == .done }
    lazy var model: PairingFlowModel = {
        let model = PairingFlowModel(enrollmentService: enrollment, localNetworkWarmer: warmer, stateStore: pairing, deviceName: "Test iPhone")
        model.continueFromWelcome()
        return model
    }()

    init(availability: LoginAvailability = .emailOnly) throws {
        self.availability = availability
        challenge = try EnrollFlowSamples.case("joining: enroll challenge")
        pending = try EnrollFlowSamples.case("joining: enroll")
        account = try EnrollFlowSamples.account(of: challenge)
        token = AccountPinTestsHelpers.token(account: account)
        clock = EnrollFlowClock(try EnrollFlowSamples.clock())
        defaults = try #require(UserDefaults(suiteName: suite))
        deletionGate = AccountDeletionGate(defaults: defaults)
        var client = try EnrollFlowHarness.client(host: host, device: EnrollFlowSamples.device("joining"))
        client.preferences = SharedPreferences(shared: nil, legacy: defaults)
        client.deletionGate = deletionGate
        self.client = client
    }

    isolated deinit { defaults.removePersistentDomain(forName: suite) }

    var requests: [EnrollFlowStub.Sent] { EnrollFlowStub.sent(host) }
    func script(_ replies: [Reply]) { EnrollFlowStub.script(host, replies) }

    func expectNoLeftoverRequests() {
        #expect(EnrollFlowStub.unscripted(host).isEmpty)
        #expect(EnrollFlowStub.remaining(host) == 0)
    }

    func emailVerify(account: String? = nil) -> Reply {
        .emailVerify(jwt: EnrollFlowSamples.accountJWT(account ?? self.account))
    }

    private func providerReply(_ path: String, _ body: String) -> Reply {
        Reply(name: path, method: "POST", path: path, authorization: nil, requestBody: nil,
              status: 200, headers: [:], body: Data(body.utf8))
    }

    var appleStart: Reply {
        let handle = String(repeating: "A", count: 43)
        let nonce = String(repeating: "N", count: 43)
        return providerReply("/v1/login/apple/native/start", #"{"login_handle":"\#(handle)","nonce":"\#(nonce)","expires_in":600}"#)
    }

    func appleCompletion(account: String? = nil) -> Reply {
        let jwt = EnrollFlowSamples.accountJWT(account ?? self.account)
        return providerReply("/v1/login/apple/native/complete", #"{"status":"complete","account_jwt":"\#(jwt)","signin_context":"test-context"}"#)
    }

    func direct() throws -> Reply { try issuingToken(token, in: EnrollFlowSamples.case("off: enroll")) }

    func collect(token: String? = nil) throws -> [Reply] {
        let challenge = try EnrollFlowSamples.case("joining: after approval: collect challenge")
        let oldExpiry = try #require(challenge.object["expires_at_ms"] as? String)
        let expiry = String(Int64(clock.now.addingTimeInterval(60).timeIntervalSince1970 * 1_000))
        let body = String(decoding: challenge.body, as: UTF8.self).replacingOccurrences(of: oldExpiry, with: expiry)
        return [try EnrollFlowSamples.case("joining: status after collect"), challenge.replying(with: Data(body.utf8)),
                try issuingToken(token ?? self.token, in: EnrollFlowSamples.case("joining: collect retried after installation"))]
    }

    private func issuingToken(_ token: String, in reply: Reply) throws -> Reply {
        var body = reply.object
        body["device_token"] = token
        return reply.replying(with: try JSONSerialization.data(withJSONObject: body))
    }

    func setUpRefusal(_ refusal: PhoneSignInPageTestsHelpers.Refusal, provider: Bool = false) -> String {
        switch refusal {
        case .unreadable:
            defaults.set("not settings data", forKey: FedSettings.defaultsKey)
            return provider ? "Couldn’t sign in with Apple. Try again." : "Couldn’t email you a code."
        case .mismatch, .pinnedUnconfirmed:
            var settings = FedSettings.load(preferences: client.preferences)
            settings.accountULID = refusal == .mismatch ? otherAccount : account
            settings.save(preferences: client.preferences)
        case .unpinnedUnconfirmed:
            break
        }
        return refusal == .mismatch ? Self.mismatch : "This phone couldn’t confirm the account. Sign in again."
    }

    func expectRefusal(_ notice: String, in navigation: UINavigationController, window: UIWindow) async throws {
        try await waitFor("Sign in to CortexKit", in: navigation)
        try await readTestProgress { labels(in: window).contains(notice) }
        #expect(navigation.viewControllers.count == 1)
        #expect(login.step == .methods)
        #expect(store.snapshot.events.isEmpty)
    }

    func withFlow(_ body: @MainActor (UINavigationController, UIWindow) async throws -> Void) async throws {
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: enrollment, localNetworkWarmer: warmer, pairingStateStore: pairing,
            loginModel: login, deletionGate: deletionGate)
        let flow = PairingFlowController(model: model, environment: environment, sceneState: .foregroundInactive)
        try await withWindow(flow, body)
    }

    @MainActor final class PromptHold {
        var release: (() -> Void)?
        func apple() async -> PhoneLogin.AppleProof {
            await withCheckedContinuation { continuation in
                release = { [weak self] in
                    self?.release = nil
                    continuation.resume(returning: .init(identityToken: "apple-proof", authorizationCode: "apple-code"))
                }
            }
        }
    }

    func withPromptFlow(_ body: @MainActor (UINavigationController, UIWindow, PromptHold) async throws -> Void) async throws {
        let prompt = PromptHold()
        defer { prompt.release?() }
        try await withPages(makePrompt: { _ in .apple(ClosurePhoneLoginPrompt { _ in await prompt.apple() }) }) { navigation, window in
            try await body(navigation, window, prompt)
        }
    }

    func withPages(makePrompt: @escaping (LoginMethod) -> LoginProviderPrompt,
                   _ body: @MainActor (UINavigationController, UIWindow) async throws -> Void) async throws {
        login.useMethodChooserForFirstUse()
        let page = PairingSignInController(model: model, login: login, makePrompt: makePrompt)
        let navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        try await withWindow(navigation, body)
    }

    private func withWindow(_ navigation: UINavigationController,
                            _ body: @MainActor (UINavigationController, UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, make: { navigation }) { window, _ in
            try await body(navigation, window)
        }
    }

    func labels(in window: UIWindow) -> [String] { UIKitComparison.accessibility(in: window).compactMap(\.label) }

    func waitFor(_ title: String, in navigation: UINavigationController) async throws {
        do {
            try await readTestProgress("Expected \(title)") {
                guard navigation.transitionCoordinator == nil,
                      let page = navigation.topViewController?.viewIfLoaded, page.window != nil,
                      let bar = page.subviews.first(where: { $0 is PaperPageTopBar }) else { return false }
                return bar.subviews.compactMap { $0 as? UILabel }.contains { $0.text == title }
            }
        } catch {
            Issue.record("Instead of \"\(title)\": \(state(of: navigation))")
            throw error
        }
    }

    /// What a page that didn't come leaves to look at. A slow machine shows it only once.
    func state(of navigation: UINavigationController) -> String {
        """
        step \(login.step), \(navigation.viewControllers.count) pages, the top one \
        \(navigation.topViewController?.viewIfLoaded?.window == nil ? "not shown" : "shown"), \
        \(navigation.transitionCoordinator == nil ? "no transition" : "in a transition"), \(login.canChooseMethod ? "can" : "can't") choose, \
        message \(String(describing: login.message)), requests \(requests.map(\.path))
        """
    }

    /// How things stood right before the last press, for a page that never came after it.
    private(set) var lastPress = "none"

    func press(_ label: String, in navigation: UINavigationController) async throws {
        let page = try #require(navigation.topViewController?.viewIfLoaded)
        let control = try #require(PairingReferenceTestsHelpers.controls(in: page).first { $0.accessibilityLabel == label }, "Missing \(label)")
        try #require(control.isEnabled && control.isUserInteractionEnabled, "Disabled \(label)")
        let presented = navigation.presentedViewController ?? navigation.topViewController?.presentedViewController
        lastPress = """
        "\(label)" with \(presented.map { "\(type(of: $0))" } ?? "nothing") on top, \(navigation.viewControllers.count) pages, \(state(of: navigation)), \
        scene \(page.window?.windowScene.map { "\($0.activationState.rawValue)" } ?? "none")
        """
        control.sendActions(for: .touchUpInside)
    }

    func field(in navigation: UINavigationController) throws -> UITextField {
        let page = try #require(navigation.topViewController?.viewIfLoaded)
        return try #require(PairingReferenceTestsHelpers.controls(in: page).compactMap { $0 as? UITextField }.first)
    }

    func fill(_ text: String, in navigation: UINavigationController) throws {
        let field = try field(in: navigation)
        field.text = text
        field.sendActions(for: .editingChanged)
    }

    func openEmail(in navigation: UINavigationController) async throws {
        try await press("Sign in with email", in: navigation)
        try await waitFor("Sign in with email", in: navigation)
        try fill(address, in: navigation)
    }

    func sendCode(in navigation: UINavigationController) async throws {
        try await openEmail(in: navigation)
        try await press("Email me a code", in: navigation)
    }

    func verify(in navigation: UINavigationController) async throws {
        try await waitFor("Check your email", in: navigation)
        try fill("01234567", in: navigation)
        try await readTestProgress {
            guard let page = navigation.topViewController?.viewIfLoaded else { return false }
            return PairingReferenceTestsHelpers.controls(in: page).contains { $0.accessibilityLabel == "Sign in" && $0.isEnabled }
        }
        try await press("Sign in", in: navigation)
    }

    func rename(_ name: String, in navigation: UINavigationController) async throws {
        try await press("This phone: Test iPhone", in: navigation)
        try await waitFor("Device name", in: navigation)
        try fill("  \(name)  ", in: navigation)
        try await press("Done", in: navigation)
        try await waitFor("Sign in to CortexKit", in: navigation)
    }
}
