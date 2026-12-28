import AuthenticationServices
import Security
import Synchronization
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Apple sign-in comparison", .serialized)
@MainActor
struct AppleSignInComparisonTests {
    @Test(arguments: [false, true])
    func comparesTheOrdinaryAccountWithoutChangingSignIn(different: Bool) async throws {
        let rig = try Rig()
        try rig.script([.start(), .complete(account: different ? Rig.other : Rig.account)])
        rig.confirm()
        await rig.model.pendingCheck?.value

        #expect(rig.model.state == (different ? .different : .matched))
        #expect(rig.model.state.line == (different ? "Apple sign-in returned a different account."
                                                   : "Apple sign-in matched this phone’s account."))
        #expect(rig.prompt.calls == 1)
        rig.expectRequests(start: true, complete: true)
        rig.expectUnchangedSignIn()
    }

    @Test(arguments: ["missing context", "contradictory claim", "deletion attestation", "account_deleted"])
    func doesNotTreatRefusalsOrNonOrdinaryRepliesAsDifferent(kind: String) async throws {
        let rig = try Rig()
        let reply: Reply = switch kind {
        case "missing context": try .complete(account: Rig.account, claims: ["signin_context": NSNull()])
        case "contradictory claim": try .complete(account: Rig.account, claims: ["account_id": Rig.other])
        case "deletion attestation": try .complete(account: Rig.account, claims: ["attestation": NSNull()])
        default: .init(path: .complete, status: 403, body: Data(#"{"error":"account_deleted"}"#.utf8))
        }
        try rig.script([.start(), reply])
        rig.confirm()
        await rig.model.pendingCheck?.value

        #expect(rig.model.state.line == "Couldn’t verify Apple sign-in.")
        #expect(rig.prompt.calls == 1)
        rig.expectRequests(start: true, complete: true)
        rig.expectUnchangedSignIn()
    }

    @Test(arguments: ["no pin", "noncanonical pin", "no bearer", "malformed bearer", "unrelated bearer"])
    func requiresCanonicalPinAndMatchingInstalledBearer(kind: String) throws {
        let pin = switch kind {
        case "no pin": ""
        case "noncanonical pin": Rig.account.lowercased()
        default: Rig.account
        }
        let bearer: String? = switch kind {
        case "no bearer": nil
        case "malformed bearer": "not a device token"
        case "unrelated bearer": Rig.bearer(Rig.other)
        default: Rig.bearer(Rig.account)
        }
        let rig = try Rig(pin: pin, bearer: bearer)
        rig.confirm()
        #expect(rig.model.pendingCheck == nil)
        #expect(rig.model.state == .failed)
        #expect(rig.prompt.calls == 0)
        rig.expectRequests(start: false, complete: false)
        rig.expectUnchangedSignIn()
    }

    @Test(arguments: ["", ".", ".A", ".AA=", ".+/", ".AA.AA"])
    func incompleteInstalledBearerDoesNotStartNetwork(suffix: String) async throws {
        let body = try #require(Rig.bearer(Rig.account).split(separator: ".").first)
        let bearer = String(body) + suffix
        #expect(AccountClient.accountULID(fromDeviceToken: bearer) == Rig.account)
        let rig = try Rig(bearer: bearer)

        rig.confirm()
        let pending = rig.model.pendingCheck
        #expect(pending == nil)
        await pending?.value

        #expect(rig.model.state == .failed)
        #expect(rig.prompt.calls == 0)
        #expect(EnrollFlowStub.sent(rig.host).isEmpty)
        #expect(EnrollFlowStub.sent(rig.rendezvousHost).isEmpty)
        rig.expectUnchangedSignIn()
    }

    @Test func cancelingAppleClearsAfterOnlyTheStartRequest() async throws {
        let rig = try Rig()
        rig.prompt.mode = .cancel
        try rig.script([.start()])
        rig.confirm()
        await rig.model.pendingCheck?.value

        #expect(rig.model.state == .idle)
        #expect(rig.prompt.calls == 1)
        rig.expectRequests(start: true, complete: false)
        rig.expectUnchangedSignIn()
    }

    @Test(arguments: [nil, 0, -1] as [Int?])
    func missingOrInvalidLifetimeDoesNotOpenApple(expiresIn: Int?) async throws {
        let rig = try Rig()
        try rig.script([.start(expiresIn: expiresIn)])
        rig.confirm()
        await rig.model.pendingCheck?.value

        #expect(rig.model.state == .failed)
        #expect(rig.prompt.calls == 0)
        rig.expectRequests(start: true, complete: false)
    }

    @Test func startRequestTimeCountsAgainstChallengeLife() async throws {
        let rig = try Rig()
        try rig.script([.start(expiresIn: 2)])
        EnrollFlowStub.holdNextReply(rig.host, path: Reply.Path.start.rawValue)
        defer { EnrollFlowStub.releaseReply(rig.host) }
        rig.confirm()
        try await rig.waitForHeldReply()
        rig.clock.now = rig.clock.now.advanced(by: .seconds(2))
        EnrollFlowStub.releaseReply(rig.host)
        await rig.model.pendingCheck?.value

        #expect(rig.model.state == .failed)
        #expect(rig.prompt.calls == 0)
        rig.expectRequests(start: true, complete: false)
    }

    @Test(arguments: ["expire", "pin changes", "bearer changes", "generation changes", "clear"])
    func rechecksTheAttemptAndDeadlineWhenAppleReturns(change: String) async throws {
        let rig = try Rig()
        rig.prompt.mode = .hold
        try rig.script([.start(expiresIn: 2)])
        rig.confirm()
        let task = try #require(rig.model.pendingCheck)
        try await eventually { rig.prompt.hasPendingProof }
        defer { rig.prompt.resolve() }

        switch change {
        case "expire": rig.clock.now = rig.clock.now.advanced(by: .seconds(2))
        case "pin changes": rig.setPin(Rig.other)
        case "bearer changes": rig.backing.replaceForTest(with: Rig.bearer(Rig.other))
        case "generation changes": rig.gate.finishSigningOut()
        default: rig.model.clear()
        }
        rig.prompt.resolve()
        await task.value

        #expect(rig.model.state == (change == "expire" ? .failed : .idle))
        rig.expectRequests(start: true, complete: false)
    }

    @Test(arguments: ["pin changes", "generation changes", "clear"])
    func doesNotDrawACompletionForAnInvalidatedAttempt(change: String) async throws {
        let rig = try Rig()
        try rig.script([.start(), .complete(account: Rig.account)])
        EnrollFlowStub.holdNextReply(rig.host, path: Reply.Path.complete.rawValue)
        defer { EnrollFlowStub.releaseReply(rig.host) }
        rig.confirm()
        let task = try #require(rig.model.pendingCheck)
        try await rig.waitForHeldReply()

        switch change {
        case "pin changes": rig.setPin(Rig.other)
        case "generation changes": rig.gate.finishSigningOut()
        default: rig.model.clear()
        }
        EnrollFlowStub.releaseReply(rig.host)
        await task.value

        #expect(rig.model.state == .idle)
        rig.expectRequests(start: true, complete: true)
    }

    @Test func sessionDisablesCookiesCacheAndCredentialStorage() {
        let config = AppleSignInComparison.sessionConfiguration()
        #expect(!config.httpShouldSetCookies)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCache == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(config.urlCredentialStorage == nil)
    }

    #if !ALFONSO_PRIVATE_APPLE_CHECK
    @Test func ordinaryBuildDoesNotProvideLiveComparisonFactory() throws {
        let rig = try Rig()
        #expect(AppleSignInComparison.liveFactory(deletionGate: rig.gate) == nil)
    }
    #endif

    @Test(arguments: ExperimentEligibility.Receipt.allCases)
    func optedInFactoryCreatesComparisonOnlyForVerifiedSandbox(receipt: ExperimentEligibility.Receipt) async throws {
        let rig = try Rig()
        var creations = 0
        let factory = AppleSignInComparison.verifiedSandboxFactory(readReceipt: { receipt }) {
            creations += 1
            return rig.model
        }

        #expect(creations == 0)
        let comparison = await factory()
        #expect((comparison === rig.model) == (receipt == .sandbox))
        #expect(creations == (receipt == .sandbox ? 1 : 0))
        rig.expectRequests(start: false, complete: false)
    }

    @Test func alertDefaultsToCancelAndIgnoresDuplicateOrStaleActions() async throws {
        let rig = try Rig()
        try rig.script([.start(), .complete(account: Rig.account)])
        try await withPage(rig) { page, local, localPrompt in
            rig.model.runConfirmed(anchor: rig.window) { .foregroundActive }
            let first = try tapComparison(on: page)
            #expect(first.title == "Check Apple sign-in?")
            #expect(first.message == "CortexKit will count a sign-in. If it doesn’t recognize your Apple account, it may create an account. It may also update your email. This phone will stay signed in as it is.")
            #expect(first.actions.map(\.title) == ["Cancel", "Run check"])
            #expect(first.actions.map(\.style) == [.cancel, .default])
            #expect(first.preferredAction === first.actions.first)

            try tap(AppleAccountCheck.actionTitle, on: page)
            #expect(try tapComparison(on: page) === first)
            #expect(local.state == .idle)
            #expect(localPrompt.calls == 0)
            #expect(rig.prompt.calls == 0)
            #expect(EnrollFlowStub.sent(rig.host).isEmpty)
            page.respondToAppleSignInAlert(first, run: false)
            first.dismiss(animated: false)
            try await eventually { page.presentedViewController == nil }
            #expect(rig.model.state == .idle)
            #expect(EnrollFlowStub.sent(rig.host).isEmpty)

            let retired = try tapComparison(on: page)
            try await eventually { !retired.isBeingPresented }
            page.setSceneState(.background)
            #expect(rig.model.state == .idle)
            page.setSceneState(.foregroundActive)
            try await eventually { page.presentedViewController == nil }
            let current = try tapComparison(on: page)
            try #require(current !== retired)
            page.respondToAppleSignInAlert(retired, run: true)
            #expect(rig.model.state == .confirming)
            #expect(EnrollFlowStub.sent(rig.host).isEmpty)

            rig.prompt.mode = .hold
            page.respondToAppleSignInAlert(current, run: true)
            current.dismiss(animated: false)
            page.respondToAppleSignInAlert(current, run: true)
            try await eventually { rig.prompt.hasPendingProof }
            defer { rig.prompt.resolve() }
            try await eventually { page.presentedViewController == nil }
            try tap(AppleAccountCheck.actionTitle, on: page)
            try tap(AppleSignInComparison.actionTitle, on: page)
            #expect(page.presentedViewController == nil)
            #expect(localPrompt.calls == 0)
            rig.prompt.resolve()
            await rig.model.pendingCheck?.value
            #expect(rig.model.state == .matched)
            #expect(rig.prompt.calls == 1)
            rig.expectRequests(start: true, complete: true)
            rig.expectUnchangedSignIn()
        }
    }

    @Test func localApplePromptAlsoBlocksTheServiceAction() async throws {
        let rig = try Rig()
        try await withPage(rig) { page, local, localPrompt in
            try tap(AppleAccountCheck.actionTitle, on: page)
            let task = try #require(local.pendingCheck)
            try await eventually { localPrompt.continuation != nil }
            defer { localPrompt.cancel() }
            try tap(AppleSignInComparison.actionTitle, on: page)
            #expect(page.presentedViewController == nil)
            #expect(rig.model.state == .idle)
            localPrompt.cancel()
            await task.value
            #expect(local.state == .idle)
            #expect(rig.prompt.calls == 0)
            rig.expectRequests(start: false, complete: false)
        }
    }

    @Test(arguments: ["background before proof", "background after submission", "leave after submission"])
    func leavingThePageOrBackgroundingDiscardsPendingWork(point: String) async throws {
        let rig = try Rig()
        let submitted = point != "background before proof"
        try rig.script(submitted ? [.start(), .complete(account: Rig.account)] : [.start()])
        if submitted {
            EnrollFlowStub.holdNextReply(rig.host, path: Reply.Path.complete.rawValue)
        } else {
            rig.prompt.mode = .hold
        }
        defer { EnrollFlowStub.releaseReply(rig.host); rig.prompt.resolve() }
        try await withPage(rig) { page, _, _ in
            let alert = try tapComparison(on: page)
            page.respondToAppleSignInAlert(alert, run: true)
            alert.dismiss(animated: false)
            let task = try #require(rig.model.pendingCheck)
            if submitted {
                try await rig.waitForHeldReply()
            } else {
                try await eventually { rig.prompt.hasPendingProof }
            }
            if point == "leave after submission" {
                page.beginAppearanceTransition(false, animated: false)
                page.endAppearanceTransition()
            } else {
                page.setSceneState(.background)
            }
            #expect(rig.model.state == .idle)
            EnrollFlowStub.releaseReply(rig.host)
            rig.prompt.resolve()
            await task.value
            #expect(rig.model.state.line == nil)
            rig.expectRequests(start: true, complete: submitted)
            rig.expectUnchangedSignIn()
        }
    }

    @Test(arguments: [false, true])
    func stalePageOrInactiveSceneAfterStartDoesNotPresentApple(leavesPage: Bool) async throws {
        let rig = try Rig()
        try rig.script([.start()])
        EnrollFlowStub.holdNextReply(rig.host, path: Reply.Path.start.rawValue)
        defer { EnrollFlowStub.releaseReply(rig.host) }
        try await withPage(rig) { page, _, _ in
            let task = try startFromAlert(on: page, rig: rig)
            try await rig.waitForHeldReply()
            if leavesPage {
                page.beginAppearanceTransition(false, animated: false)
                page.endAppearanceTransition()
            } else {
                page.setSceneState(.foregroundInactive)
            }
            EnrollFlowStub.releaseReply(rig.host)
            await task.value
            #expect(rig.prompt.calls == 0)
            #expect(rig.model.state == .idle)
            rig.expectRequests(start: true, complete: false)
        }
    }

    @Test(arguments: ["resume", "expire", "background"])
    func appleProofWaitsForActiveSceneWithoutExtendingDeadline(next: String) async throws {
        let rig = try Rig()
        rig.prompt.mode = .hold
        try rig.script(next == "resume" ? [.start(), .complete(account: Rig.account)] : [.start()])
        try await withPage(rig) { page, _, _ in
            let task = try startFromAlert(on: page, rig: rig)
            try await eventually { rig.prompt.hasPendingProof }
            defer { rig.prompt.resolve() }
            page.setSceneState(.foregroundInactive)
            rig.prompt.resolve()
            try await eventually { rig.model.isWaitingForForeground }
            #expect(EnrollFlowStub.sent(rig.host).map(\.path) == [Reply.Path.start.rawValue])
            if next == "expire" { rig.clock.now = rig.clock.now.advanced(by: .seconds(60)) }
            page.setSceneState(next == "background" ? .background : .foregroundActive)
            await task.value
            #expect(rig.model.state == (next == "resume" ? .matched : next == "expire" ? .failed : .idle))
            rig.expectRequests(start: true, complete: next == "resume")
        }
    }

    @Test func remainingDeadlineCancelsUnansweredPromptAndRestoresBothButtons() async throws {
        let rig = try Rig()
        rig.prompt.mode = .timeout
        try rig.script([.start(expiresIn: 2)])
        EnrollFlowStub.holdNextReply(rig.host, path: Reply.Path.start.rawValue)
        defer { EnrollFlowStub.releaseReply(rig.host) }
        try await withPage(rig) { page, _, _ in
            let titles = [AppleAccountCheck.actionTitle, AppleSignInComparison.actionTitle]
            let task = try startFromAlert(on: page, rig: rig)
            defer { rig.model.clear() }
            try await rig.waitForHeldReply()
            for title in titles { #expect(control(title, on: page)?.isEnabled == false) }
            rig.clock.now = rig.clock.now.advanced(by: .seconds(2) - .nanoseconds(1))
            EnrollFlowStub.releaseReply(rig.host)
            try await eventually { rig.prompt.timerCancellations == 1 }
            await task.value

            #expect(rig.prompt.lastTimeout == .nanoseconds(1))
            #expect(rig.prompt.calls == 1)
            #expect(rig.prompt.timerCancellations == 1)
            #expect(rig.model.state == .failed)
            for title in titles { #expect(control(title, on: page)?.isEnabled == true) }
            rig.expectRequests(start: true, complete: false)
        }
    }

    @Test func pairingDiagnosticsNeverShowsComparisonEvenWhenEligible() async throws {
        let rig = try Rig()
        try await withPage(rig, isPushed: false) { page, _, _ in
            #expect(control(AppleAccountCheck.actionTitle, on: page) != nil)
            #expect(control(AppleSignInComparison.actionTitle, on: page) == nil)
        }
    }

    @Test(arguments: [ExperimentEligibility.Receipt.production, .xcode, .unverified, .absent])
    func settingsDiagnosticsDoesNotShowComparisonForIneligibleReceipts(receipt: ExperimentEligibility.Receipt) async throws {
        let rig = try Rig()
        let visibility = DiagnosticsVisibility(build: .release, readReceipt: { receipt })
        await visibility.refreshForAppleSignInComparison()?.value
        try await withPage(rig, visibility: visibility) { page, _, _ in
            #expect(control(AppleAccountCheck.actionTitle, on: page) != nil)
            #expect(control(AppleSignInComparison.actionTitle, on: page) == nil)
        }
    }

    @Test func settingsDiagnosticsShowsComparisonAfterVerificationWithoutRevealingExperiments() async throws {
        let rig = try Rig()
        let probe = ReceiptProbe()
        let visibility = DiagnosticsVisibility(build: .release, readReceipt: probe.read)
        try await withPage(rig, visibility: visibility) { page, _, _ in
            try await eventually { probe.pending != nil }
            defer { probe.resolve(.absent) }
            #expect(control(AppleSignInComparison.actionTitle, on: page) == nil)
            probe.resolve(.sandbox)
            try await eventually { control(AppleSignInComparison.actionTitle, on: page) != nil }
            #expect(visibility.isEligible)
            #expect(!visibility.canOpenExperiments)
            #expect(visibility.tapCount == 0)
            rig.expectRequests(start: false, complete: false)
        }
    }

    @Test func settingsDiagnosticsInstallsLiveComparisonAfterVerification() async throws {
        let rig = try Rig()
        let probe = ReceiptProbe()
        let factory = AppleSignInComparison.verifiedSandboxFactory(readReceipt: probe.read) { rig.model }
        try await withPage(rig, makeLiveComparison: factory) { page, _, _ in
            try await eventually { probe.pending != nil }
            defer { probe.resolve(.absent) }
            #expect(control(AppleAccountCheck.actionTitle, on: page) != nil)
            #expect(control(AppleSignInComparison.actionTitle, on: page) == nil)
            probe.resolve(.sandbox)
            try await eventually { control(AppleSignInComparison.actionTitle, on: page) != nil }
            rig.expectRequests(start: false, complete: false)
        }
    }

    @Test func settingsDiagnosticsDiscardsLateFactoryResultAfterDisappearance() async throws {
        let rig = try Rig()
        let probe = ReceiptProbe()
        var didFinishLookup = false
        try await withPage(rig, makeLiveComparison: {
            _ = await probe.read()
            #expect(Task.isCancelled)
            didFinishLookup = true
            return rig.model
        }) { page, _, _ in
            try await eventually { probe.pending != nil }
            defer { probe.resolve(.absent) }
            page.beginAppearanceTransition(false, animated: false)
            page.endAppearanceTransition()
            probe.resolve(.sandbox)

            try await eventually { didFinishLookup }
            #expect(rig.model.onChange == nil)
            #expect(control(AppleSignInComparison.actionTitle, on: page) == nil)
            rig.expectRequests(start: false, complete: false)
        }
    }

    private func startFromAlert(on page: ConnectionSettingsView, rig: Rig) throws -> Task<Void, Never> {
        let alert = try tapComparison(on: page)
        page.respondToAppleSignInAlert(alert, run: true)
        alert.dismiss(animated: false)
        return try #require(rig.model.pendingCheck)
    }

    private func withPage(_ rig: Rig, isPushed: Bool = true, visibility: DiagnosticsVisibility? = nil,
                          makeLiveComparison: AppleSignInComparison.LiveFactory? = nil,
                          _ test: @MainActor (ConnectionSettingsView, AppleAccountCheckModel, LocalPrompt) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let oldKey = scene.keyWindow
        let animations = UIView.areAnimationsEnabled
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        UIView.setAnimationsEnabled(false)
        defer {
            window.isHidden = true
            oldKey?.makeKey()
            UIView.setAnimationsEnabled(animations)
        }
        let environment = AppEnvironment(
            managementClient: ProjectsFixtureClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let localPrompt = LocalPrompt()
        let local = AppleAccountCheckModel(notifications: NotificationCenter()) { _ in
            localPrompt.calls += 1
            return await withCheckedContinuation { localPrompt.continuation = $0 }
        }
        let overview = DiagnosticsOverview(computers: .init(computers: ComputersModel(), environment: environment),
            checks: DiagnosticsCheckStore(client: rig.client), readNotificationPermission: { nil },
            build: "Alfonso", onNavigate: { _ in })
        let page = ConnectionSettingsView(overview: overview, isPushed: isPushed, sceneState: .foregroundActive,
            appleAccountCheck: local, appleSignInComparison: makeLiveComparison == nil ? rig.model : nil,
            appleSignInVisibility: visibility ?? DiagnosticsVisibility(build: .debug),
            makeLiveAppleSignInComparison: makeLiveComparison, close: {})
        // The confirmation requires an appeared page, not just a laid-out window.
        try await AppearanceProbe().show(page, in: window)
        try await test(page, local, localPrompt)
    }

    private func tap(_ title: String, on page: ConnectionSettingsView) throws {
        try #require(control(title, on: page)).sendActions(for: .touchUpInside)
    }

    private func control(_ title: String, on page: ConnectionSettingsView) -> UIControl? {
        page.view.layoutIfNeeded()
        return PairingReferenceTestsHelpers.controls(in: page.view).first { $0.accessibilityLabel == title }
    }

    private func tapComparison(on page: ConnectionSettingsView) throws -> UIAlertController {
        try tap(AppleSignInComparison.actionTitle, on: page)
        return try #require(page.presentedViewController as? UIAlertController)
    }
}

private extension AppleSignInComparisonTests {
    @MainActor
    final class Rig {
        static let account = "01K00000000000000000000E04"
        static let other = "01K00000000000000000000E05"

        let host = EnrollFlowStub.newHost()
        let rendezvousHost = EnrollFlowStub.newHost()
        let domain = "apple-sign-in-comparison-\(UUID())"
        let defaults: UserDefaults
        let preferences: SharedPreferences
        let gate: AccountDeletionGate
        let generation: UUID
        let backing: Custody
        let initialDefaults: [String: Any]
        let initialBearer: String?
        let client: AccountClient
        let clock = Clock()
        let prompt = Prompt()
        let window = UIWindow(frame: .zero)
        let model: AppleSignInComparison

        init(pin: String = Rig.account, bearer: String? = Rig.bearer(Rig.account)) throws {
            defaults = try #require(UserDefaults(suiteName: domain))
            let preferences = SharedPreferences(shared: nil, legacy: defaults)
            self.preferences = preferences
            gate = AccountDeletionGate(defaults: defaults)
            generation = try gate.activeGeneration()
            var settings = FedSettings()
            settings.accountULID = pin
            settings.accountKeyId = "installed-signing-key-id"
            settings.save(preferences: preferences)
            initialDefaults = defaults.persistentDomain(forName: domain) ?? [:]
            initialBearer = bearer
            let backing = Custody(bearer)
            self.backing = backing
            let tokenStore = DeviceTokenStore(backing: backing)
            var client = AccountClient(accountBaseURL: URL(string: "https://\(host)")!,
                                       rendezvousBaseURL: URL(string: "https://\(rendezvousHost)")!,
                                       session: EnrollFlowStub.session(), deletionGate: gate)
            client.pinnedAccountID = { FedSettings.load(preferences: preferences).accountULID }
            client.installedDeviceBearer = { tokenStore.load() }
            client.preferences = preferences
            client.existingDeviceKey = {
                Issue.record("Apple comparison must not read or generate enrollment keys")
                return nil
            }
            self.client = client
            model = AppleSignInComparison(client: client, now: { [clock] in clock.now }) { [prompt] anchor, start, timeout in
                try await AppleLoginPrompt(anchor: anchor).run(start, timeout: timeout, performTimed: prompt.perform)
            }
        }

        isolated deinit { defaults.removePersistentDomain(forName: domain) }

        static func bearer(_ account: String) -> String {
            Data(#"{"account_id":"\#(account)"}"#.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "") + ".AQID"
        }

        func setPin(_ pin: String) {
            var settings = FedSettings.load(preferences: preferences)
            settings.accountULID = pin
            settings.save(preferences: preferences)
        }

        func script(_ replies: [Reply]) { EnrollFlowStub.script(host, replies.map(\.stub)) }

        func confirm() {
            #expect(model.beginConfirmation())
            model.runConfirmed(anchor: window) { .foregroundActive }
        }

        func waitForHeldReply() async throws {
            try await AppleSignInComparisonTests().eventually { EnrollFlowStub.hasHeldReply(host) }
        }

        func expectRequests(start: Bool, complete: Bool) {
            let requests = EnrollFlowStub.sent(host)
            let paths = (start ? [Reply.Path.start.rawValue] : []) + (complete ? [Reply.Path.complete.rawValue] : [])
            #expect(requests.map(\.path) == paths)
            #expect(requests.allSatisfy { $0.method == "POST" && $0.authorization == nil && $0.stepUp == nil })
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
            #expect(EnrollFlowStub.remaining(host) == 0)
            #expect(EnrollFlowStub.sent(rendezvousHost).isEmpty)
            if start {
                #expect(requests.first?.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String] == [:])
            }
            if complete {
                #expect(requests.last?.bodyObject as? [String: String] == [
                    "login_handle": "fixture-handle", "identity_token": "fixture-identity-token",
                    "authorization_code": "fixture-authorization-code",
                ])
            }
        }

        func expectUnchangedSignIn() {
            #expect(NSDictionary(dictionary: initialDefaults).isEqual(to: defaults.persistentDomain(forName: domain) ?? [:]))
            #expect(client.installedDeviceBearer() == initialBearer)
            #expect(backing.writes == 0)
            #expect(!gate.isDeleted)
            #expect((try? gate.activeGeneration()) == generation)
        }
    }

    @MainActor final class Clock { var now = ContinuousClock().now }

    @MainActor
    final class ReceiptProbe {
        var pending: CheckedContinuation<ExperimentEligibility.Receipt, Never>?

        func read() async -> ExperimentEligibility.Receipt {
            await withCheckedContinuation { pending = $0 }
        }

        func resolve(_ receipt: ExperimentEligibility.Receipt) {
            let waiting = pending
            pending = nil
            waiting?.resume(returning: receipt)
        }
    }

    @MainActor
    final class LocalPrompt {
        var calls = 0
        var continuation: CheckedContinuation<AppleIDCheckResult, Never>?

        func cancel() {
            let pending = continuation
            continuation = nil
            pending?.resume(returning: .canceled)
        }
    }

    @MainActor
    final class Prompt {
        enum Mode { case answer, hold, cancel, timeout }

        var calls = 0
        var timerCancellations = 0
        var lastTimeout: Duration?
        var mode: Mode = .answer
        private let proof = PhoneLogin.AppleProof(identityToken: "fixture-identity-token", authorizationCode: "fixture-authorization-code")
        private var continuation: CheckedContinuation<PhoneLogin.AppleProof, Never>?
        var hasPendingProof: Bool { continuation != nil }

        func perform(_ request: ASAuthorizationAppleIDRequest, _ anchor: UIWindow,
                     _ timeout: Duration) async throws -> PhoneLogin.AppleProof {
            calls += 1
            lastTimeout = timeout
            #expect(request.nonce == "fixture-apple-nonce")
            switch mode {
            case .answer: return proof
            case .hold: return await withCheckedContinuation { continuation = $0 }
            case .cancel: throw CancellationError()
            case .timeout:
                return try await SystemLoginSession<PhoneLogin.AppleProof>().run(timeout: timeout, start: { true }, cancel: {
                    self.timerCancellations += 1
                })
            }
        }

        func resolve() {
            let pending = continuation
            continuation = nil
            pending?.resume(returning: proof)
        }
    }

    final class Custody: TokenKeychainBacking {
        private struct State: Sendable { var bytes: Data?; var writes = 0 }
        private let state: Synchronization.Mutex<State>

        init(_ value: String?) { state = Synchronization.Mutex(State(bytes: value.map { Data($0.utf8) })) }
        var writes: Int { state.withLock { $0.writes } }
        func read() -> Data? { state.withLock { $0.bytes } }
        func replaceForTest(with value: String) { state.withLock { $0.bytes = Data(value.utf8) } }
        func update(_ data: Data) -> OSStatus {
            state.withLock { $0.writes += 1; $0.bytes = data }
            return errSecSuccess
        }
        func add(_ data: Data) -> OSStatus { update(data) }
        func delete() { state.withLock { $0.writes += 1; $0.bytes = nil } }
    }

    struct Reply {
        enum Path: String {
            case start = "/v1/login/apple/native/start"
            case complete = "/v1/login/apple/native/complete"
        }

        let path: Path
        var status = 200
        let body: Data
        var stub: EnrollFlowSamples.Case {
            .init(name: path.rawValue, method: "POST", path: path.rawValue, authorization: nil, requestBody: nil,
                  status: status, headers: ["content-type": "application/json"], body: body)
        }

        static func start(expiresIn: Int? = 60) throws -> Self {
            var object: [String: Any] = ["login_handle": "fixture-handle", "nonce": "fixture-apple-nonce"]
            object["expires_in"] = expiresIn
            return Self(path: .start, body: try JSONSerialization.data(withJSONObject: object))
        }

        static func complete(account: String, claims: [String: Any] = [:]) throws -> Self {
            let object: [String: Any] = ["status": "complete", "account_jwt": EnrollFlowSamples.accountJWT(account),
                                         "account_id": account, "signin_context": "fixture-context"]
            let body = try JSONSerialization.data(withJSONObject: object.merging(claims) { _, override in override })
            return Self(path: .complete, body: body)
        }
    }

    func eventually(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "Expected the simulated check to reach its hold point")
    }
}
