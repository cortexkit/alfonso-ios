import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor @Suite
struct LoginAttemptTests {
    nonisolated private static let providers: [LoginMethod] = [.apple, .google, .github, .passkey]

    @Test func defaultAvailabilityCannotStartAProvider() async throws {
        let rig = try AttemptFixture(availability: .emailOnly)
        #expect(rig.login.availability.methods == [.email])
        rig.login.handleNavigation(.popped(.email))
        #expect(rig.login.canChooseMethod)
        await rig.login.signIn(with: rig.prompt(.apple) { Issue.record("Ran an unavailable prompt") }) { true }
        #expect(rig.sent.isEmpty)
        #expect(rig.login.step == .methods)
    }

    @Test(arguments: providers)
    func aPromptRunsOnlyForItsPresentingOwnerAndCancellationMakesNoNotice(_ method: LoginMethod) async throws {
        let rig = try AttemptFixture()
        #expect(rig.login.availability.methods == [.apple, .google, .github, .passkey, .email])
        let prompt = rig.prompt(method) { throw CancellationError() }
        await rig.login.signIn(with: prompt) { false }
        #expect(rig.sent.isEmpty)
        try rig.script([rig.start(method)])
        await rig.login.signIn(with: prompt) { true }
        #expect(rig.sent.count == 1)
        #expect(rig.login.step == .methods)
        #expect(rig.login.message == nil)
        #expect(rig.login.canChooseMethod)
    }

    enum Failure: CaseIterable { case disabled, malformed, prompt, refused, expired }

    @Test(arguments: providers, Failure.allCases)
    func aProviderFailureNamesTheMethodAndEndsTheAttempt(_ method: LoginMethod, failure: Failure) async throws {
        let rig = try AttemptFixture()
        let start = try rig.start(method)
        let completion = try rig.completion(method)
        switch failure {
        case .disabled:
            try rig.script([start.replying(with: Data(#"{"error":"not_found"}"#.utf8), status: 404)])
        case .malformed:
            try rig.script([start.replying(with: Data("{}".utf8))])
        case .prompt, .expired:
            try rig.script([start])
        case .refused:
            try rig.script([start, completion[0].replying(with: Data(#"{"error":"bad_request"}"#.utf8), status: 400)])
        }
        await rig.login.signIn(with: rig.prompt(method) {
            switch failure {
            case .disabled, .malformed: Issue.record("Unexpected prompt after failed start")
            case .prompt: throw PhoneLogin.Failure.invalidProof
            case .expired: throw PhoneLogin.Failure.expired
            case .refused: break
            }
        }) { true }
        #expect(rig.sent.count == (failure == .refused ? 2 : 1))
        #expect(rig.login.step == .methods)
        #expect(try rig.notice().sentence(accountRecovery: .gear).contains(
            method != .passkey ? method.name : failure == .expired ? "Passkey sign-in expired" : "with your passkey"))
        #expect(rig.login.canChooseMethod)
        #expect(rig.store.snapshot.events.isEmpty)
    }

    @Test(arguments: [LoginMethod.apple, .google, .github], [false, true])
    func theDeadlineStartsAtReceiptAndOnlyFencesTheSend(_ method: LoginMethod, atDeadline: Bool) async throws {
        let rig = try AttemptFixture()
        let start = try rig.start(method)
        let completion = try rig.completion(method)
        let completionPath = try #require(completion.first?.path)
        try rig.script([start] + (atDeadline ? [] : completion) + (atDeadline ? [] : [rig.challenge, rig.direct()]))
        EnrollFlowStub.holdNextReply(rig.host, path: start.path)
        let task = Task { await rig.login.signIn(with: rig.prompt(method) {
            rig.clock.advance(seconds: atDeadline ? 600 : 599.999)
        }) { true } }
        defer { EnrollFlowStub.releaseReply(rig.host); task.cancel() }
        try await rig.waitForReply()
        rig.clock.advance(seconds: 1_000)
        if !atDeadline { EnrollFlowStub.holdNextReply(rig.host, path: completionPath) }
        EnrollFlowStub.releaseReply(rig.host)

        if atDeadline {
            await task.value
            #expect(rig.sent == [start.path])
            #expect(rig.login.step == .methods)
            #expect(try rig.notice().sentence(accountRecovery: .gear) == "\(method.name) sign-in expired. Sign in again.")
            #expect(rig.store.snapshot.events.isEmpty)
        } else {
            try await rig.waitForReply()
            #expect(rig.sent == [start.path, completionPath])
            rig.clock.advance(seconds: 900)
            EnrollFlowStub.releaseReply(rig.host)
            await task.value
            #expect(rig.login.step == .done)
            #expect(rig.store.snapshot.credential == rig.token)
        }
        rig.expectNoUnscriptedRequests()
    }

    enum Interruption: CaseIterable { case cancel, back, supersede, deletion }

    @Test(arguments: Interruption.allCases)
    func aLateProviderResultCannotEnterAReplacementOnTheSameMethod(_ interruption: Interruption) async throws {
        let rig = try AttemptFixture()
        let start = try rig.start(.apple)
        try rig.script([start, start])
        rig.login.reEnrollmentOwner = { true }
        let old = PromptHold()
        let next = PromptHold()
        let first = Task { await rig.login.signIn(with: rig.prompt(.apple) { await old.wait() }) { true } }
        defer { old.release(); next.release() }
        try await PairingReferenceTests.wait { old.isWaiting }
        #expect(rig.login.step == .provider(.apple))
        #expect(!rig.login.canChooseMethod)
        await rig.login.signIn(with: rig.prompt(.google) { Issue.record("Accepted a second method") }) { true }
        rig.login.chooseEmail()
        #expect(rig.login.step == .provider(.apple))
        #expect(rig.sent == [start.path])

        switch interruption {
        case .cancel: #expect(rig.login.cancelSignIn())
        case .back: #expect(rig.login.handleNavigation(.popped(.methods)))
        case .supersede: rig.login.reEnrollmentOwner = { true }
        case .deletion:
            rig.gate.reportDeleted(accountID: rig.account, generation: try rig.gate.activeGeneration())
            try rig.login.restartAfterAccountDeletion()
            await rig.login.signIn(with: rig.prompt(.apple) { Issue.record("Deletion allowed a replacement") }) { true }
            #expect(rig.sent == [start.path])
            rig.gate.finishSigningOut()
        }
        #expect(rig.login.canChooseMethod)
        let replacement = Task { await rig.login.signIn(with: rig.prompt(.apple) {
            await next.wait()
            throw CancellationError()
        }) { true } }
        try await PairingReferenceTests.wait { next.isWaiting }
        old.release()
        await first.value
        #expect(rig.login.step == .provider(.apple))
        #expect(rig.login.isBusy)
        #expect(rig.sent == [start.path, start.path])
        next.release()
        await replacement.value
        #expect(rig.login.step == .methods)
        #expect(rig.login.message == nil)
        rig.expectNoUnscriptedRequests()
    }

    @Test(arguments: providers)
    func pushingOrGoingInactiveDoesNotInterruptTheProvider(_ method: LoginMethod) async throws {
        let rig = try AttemptFixture()
        try rig.script([rig.start(method)] + rig.completion(method) + [rig.challenge, rig.direct()])
        await rig.login.signIn(with: rig.prompt(method) {
            #expect(!rig.login.handleNavigation(.pushed))
            #expect(!rig.login.handleNavigation(.sceneInactive))
            #expect(rig.login.step == .provider(method))
        }) { true }
        #expect(rig.login.step == .done)
        #expect(rig.store.snapshot.credential == rig.token)
        if method == .passkey {
            #expect(rig.sent.prefix(3) == ["/v1/login/passkey/start", "/v1/login/passkey/callback", "/v1/login/verify"])
        }
        rig.expectNoUnscriptedRequests()
    }

    @Test(arguments: [false, true])
    func poppingEmailOrCodeStopsTheSuspendedReply(_ verifying: Bool) async throws {
        let rig = try AttemptFixture()
        let start = try rig.emailReply("email-start")
        let verify = try rig.emailReply("verify-complete")
        rig.script(verifying ? [start, verify, start] : [start, start])
        let page: LoginModel.Step
        let path: String
        let task: Task<Void, Never>
        rig.enterEmail()
        if verifying {
            await rig.login.sendCode()
            rig.login.code = "01234567"
            page = .code(email: rig.address)
            path = verify.path
            task = Task { await rig.login.verifyCode() }
        } else {
            page = .email
            path = start.path
            task = Task { await rig.login.sendCode() }
        }
        EnrollFlowStub.holdNextReply(rig.host, path: path)
        defer { EnrollFlowStub.releaseReply(rig.host); task.cancel() }
        try await rig.waitForReply()
        #expect(rig.login.handleNavigation(.popped(page)))
        #expect(rig.login.step == (verifying ? .email : .methods))
        rig.login.chooseEmail()
        await rig.login.sendCode()
        EnrollFlowStub.releaseReply(rig.host)
        await task.value
        #expect(rig.login.step == .code(email: rig.address))
        #expect(rig.sent == (verifying ? [start.path, verify.path, start.path] : [start.path, start.path]))
        #expect(rig.store.snapshot.events.isEmpty)
        rig.expectNoUnscriptedRequests()
    }

    @Test(arguments: [false, true], [false, true])
    func changingOrClearingThePinDuringThePromptOrVerifyCannotAuthorizeTheOldAttempt(provider: Bool, clear: Bool) async throws {
        let rig = try AttemptFixture()
        rig.setPin(rig.otherAccount)
        rig.login.rotatesPushSealingKeyOnEnrollment = true
        rig.login.preflightBeforeEnroll = true
        let path: String
        if provider {
            let start = try rig.start(.apple)
            rig.script([start])
            await rig.login.signIn(with: rig.prompt(.apple) { rig.setPin(clear ? "" : rig.account) }) { true }
            path = start.path
        } else {
            let verify = try rig.emailReply("verify-complete")
            try rig.script([rig.emailReply("email-start"), verify])
            rig.enterEmail()
            await rig.login.sendCode()
            rig.login.code = "01234567"
            EnrollFlowStub.holdNextReply(rig.host, path: verify.path)
            let task = Task { await rig.login.verifyCode() }
            defer { EnrollFlowStub.releaseReply(rig.host); task.cancel() }
            try await rig.waitForReply()
            rig.setPin(clear ? "" : rig.account)
            EnrollFlowStub.releaseReply(rig.host)
            await task.value
            path = verify.path
        }
        #expect(rig.sent == (provider ? [path] : ["/v1/login/email/start", path]))
        #expect(rig.login.step == .methods)
        #expect(try rig.notice().sentence(accountRecovery: .gear) ==
                (provider ? "Couldn’t sign in with Apple. Try again." : "Couldn't verify the code."))
        #expect(rig.store.snapshot.keys.isEmpty)
        #expect(rig.store.snapshot.events.isEmpty)
        #expect(rig.login.preflightPackage == nil)
        #expect(rig.login.accountEmails.email == nil)
        rig.expectNoUnscriptedRequests()
    }

    @Test func aProviderMustMatchThePinButASeparateAttemptAfterForgetCanEnroll() async throws {
        let rig = try AttemptFixture()
        rig.setPin(rig.otherAccount)
        let exchange = try [rig.start(.google)] + rig.completion(.google)
        rig.script(exchange)
        await rig.login.signIn(with: rig.prompt(.google)) { true }
        #expect(rig.login.step == .methods)
        #expect(try rig.notice().sentence(accountRecovery: .gear) ==
                "This phone is linked to a different account. To switch, tap the gear, then Repair options, then Allow a different account.")
        #expect(rig.store.snapshot.events.isEmpty)

        rig.setPin("")
        try rig.script(exchange + [rig.challenge, rig.direct()])
        await rig.login.signIn(with: rig.prompt(.google)) { true }
        #expect(rig.login.step == .done)
        #expect(rig.store.snapshot.credential == rig.token)
        rig.expectNoUnscriptedRequests()
    }

    enum EnrollmentFailure: CaseIterable { case refused, invalidRecord, failedSave }

    @Test(arguments: EnrollmentFailure.allCases, [false, true])
    func preCommitFailureCanNeverLeaveAProviderAtEmailCode(_ failure: EnrollmentFailure, retry: Bool) async throws {
        let rig = try AttemptFixture()
        let failedReply: EnrollFlowSamples.Case
        switch failure {
        case .refused:
            failedReply = rig.pending.replying(with: Data(#"{"error":"refused"}"#.utf8), status: 400)
        case .invalidRecord:
            failedReply = rig.pending.replying(with: Data(String(decoding: rig.pending.body, as: UTF8.self)
                .replacingOccurrences(of: rig.device.x25519PublicHex, with: String(repeating: "9a", count: 32)).utf8))
        case .failedSave:
            rig.store.edit { $0.failure = .writeFile }
            failedReply = rig.pending
        }
        let retries = retry ? [rig.challenge, try EnrollFlowSamples.case("preparing: enroll")] : []
        try rig.script([rig.start(.apple)] + rig.completion(.apple) + retries + [rig.challenge, failedReply])
        await rig.login.signIn(with: rig.prompt(.apple)) { true }
        if retry {
            try #require(rig.login.step == .accountPreparing)
            #expect(!rig.login.canChooseMethod)
            rig.clock.advance(seconds: 900)
            await rig.login.retryPreparedEnrollment()
        }
        #expect(rig.sent.last == rig.pending.path)
        #expect(rig.login.step == .methods)
        _ = try rig.notice()
        #expect(rig.login.canChooseMethod)
        #expect(rig.store.snapshot.credential == nil)
        #expect(rig.store.snapshot.file == nil)
        rig.expectNoUnscriptedRequests()
    }

    @Test func anImmediateEnrollmentFailureLetsEmailRequestAFreshCode() async throws {
        try await expectFreshEmailCodeAfterEnrollmentFailure(afterPreparing: false)
    }

    @Test func aPreparingRetryFailureLetsEmailRequestAFreshCode() async throws {
        try await expectFreshEmailCodeAfterEnrollmentFailure(afterPreparing: true)
    }

    private func expectFreshEmailCodeAfterEnrollmentFailure(afterPreparing: Bool) async throws {
        let rig = try AttemptFixture(availability: .emailOnly)
        let start = try rig.emailReply("email-start")
        let verify = try rig.emailReply("verify-complete")
        let refusal = rig.pending.replying(with: Data(#"{"error":"enrollment_refused"}"#.utf8), status: 409)
        let preparing = afterPreparing ? [rig.challenge, try EnrollFlowSamples.case("preparing: enroll")] : []
        let first = [start, verify] + preparing + [rig.challenge, refusal]
        let freshHandle = "replacement-email-handle"
        let freshStart = try rig.emailReply("email-start", handle: freshHandle)
        rig.script(first + [freshStart, verify, rig.challenge, try rig.direct()])

        rig.enterEmail()
        await rig.login.sendCode()
        try #require(rig.login.step == .code(email: rig.address))
        rig.login.email = "unverified@example.invalid"
        rig.login.code = "01234567"
        await rig.login.verifyCode()
        if afterPreparing {
            try #require(rig.login.step == .accountPreparing)
            rig.clock.advance(seconds: 901)
            await rig.login.retryPreparedEnrollment()
        }

        try #require(rig.login.step == .email)
        #expect(rig.login.email == rig.address)
        #expect(rig.login.code.isEmpty)
        #expect(rig.login.canEditEmail)
        #expect(rig.login.preparingRetryAt == nil)
        #expect(try rig.notice().sentence(accountRecovery: .gear) == "Couldn't finish adding this phone.")
        #expect(rig.login.accountEmails.email == nil)
        #expect(rig.store.snapshot.credential == nil)
        #expect(rig.sent == first.map(\.path))
        #expect(EnrollFlowStub.remaining(rig.host) == 4)

        await rig.login.verifyCode()
        await rig.login.retryPreparedEnrollment()
        #expect(rig.sent == first.map(\.path))
        #expect(try rig.notice().sentence(accountRecovery: .gear) == "Couldn't finish adding this phone.")

        await rig.login.sendCode()
        try #require(rig.login.step == .code(email: rig.address))
        #expect(rig.login.code.isEmpty)
        rig.login.code = "87654321"
        await rig.login.verifyCode()
        let requests = EnrollFlowStub.sent(rig.host)
        let starts = requests.filter { $0.path == start.path }
        let verifications = requests.filter { $0.path == verify.path }
        #expect(starts.compactMap { $0.bodyObject["email"] as? String } == [rig.address, rig.address])
        let oldHandle = try #require(start.object["login_handle"] as? String)
        #expect(verifications.compactMap { $0.bodyObject["login_handle"] as? String } == [oldHandle, freshHandle])
        #expect(verifications.compactMap { $0.bodyObject["code"] as? String } == ["01234567", "87654321"])
        #expect(rig.login.step == .done)
        #expect(rig.login.accountEmails.email == rig.address)
        #expect(rig.store.snapshot.credential == rig.token)
        rig.expectNoUnscriptedRequests()
    }

    @Test(arguments: [false, true])
    func aFailedEmailAttemptDoesNotDonateItsAddressToTheProvider(_ collected: Bool) async throws {
        let rig = try AttemptFixture()
        let refusal = rig.pending.replying(with: Data(#"{"error":"refused"}"#.utf8), status: 400)
        try rig.script([rig.emailReply("email-start"), rig.emailReply("verify-complete"), rig.challenge, refusal])
        await rig.emailSignIn()
        try #require(rig.login.step == .email)
        #expect(rig.login.accountEmails.email == nil)
        #expect(rig.login.handleNavigation(.popped(.email)))

        try rig.script([rig.start(.github)] + rig.completion(.github) + [rig.challenge, collected ? rig.pending : rig.direct()])
        await rig.login.signIn(with: rig.prompt(.github)) { true }
        if collected {
            try #require(rig.login.step == .waitingForApproval)
            let wait = try #require(rig.login.joining)
            let saved = try #require(rig.store.snapshot.file)
            #expect(!String(decoding: saved, as: UTF8.self).contains(rig.address))
            #expect(!rig.login.handleNavigation(.popped(.methods)))
            #expect(!rig.login.cancelSignIn())
            #expect(rig.store.snapshot.file == saved)
            rig.clock.advance(seconds: 901)
            try rig.script(rig.collect())
            #expect(rig.login.joining === wait)
            await rig.login.runApprovalWait()
        }
        #expect(rig.login.step == .done)
        #expect(rig.login.accountEmails.email == nil)
        #expect(rig.store.snapshot.credential == rig.token)
        rig.expectNoUnscriptedRequests()
    }

    @Test(arguments: ["verify-too-many-attempts", "verify-expired-handle"])
    func emailUsesServerOutcomesEvenAfterTheStartDeadline(_ terminal: String) async throws {
        let rig = try AttemptFixture(availability: .emailOnly)
        try rig.script([rig.emailReply("email-address-rate-limited"), rig.emailReply("email-start"),
                        rig.emailReply("verify-wrong-code"), rig.emailReply(terminal), rig.emailReply("email-start"),
                        rig.emailReply("verify-complete"), rig.challenge, rig.direct()])
        rig.enterEmail()
        await rig.login.sendCode()
        #expect(rig.login.step == .email)
        #expect(try rig.notice().sentence(accountRecovery: .gear) == "Couldn't email you a code.")
        await rig.login.sendCode()
        try #require(rig.login.step == .code(email: rig.address))
        rig.clock.advance(seconds: 901)
        rig.login.code = "01234567"
        await rig.login.verifyCode()
        #expect(rig.login.step == .code(email: rig.address))
        #expect(try rig.notice().sentence(accountRecovery: .gear) == "That code didn't match. Check the digits and try again.")
        await rig.login.verifyCode()
        #expect(rig.login.step == .email)
        #expect(rig.login.code.isEmpty)
        #expect(try rig.notice().sentence(accountRecovery: .gear) ==
                (terminal == "verify-expired-handle" ? "That code expired. Request a new one." : "Too many attempts. Request a new code."))
        await rig.emailSignIn()
        #expect(rig.login.step == .done)
        #expect(rig.login.accountEmails.email == rig.address)
        rig.expectNoUnscriptedRequests()
    }

    @Test(arguments: [false, true])
    func anEmailAddressWaitsForItsOwnCommitAndIsNeverStoredInThePair(_ restore: Bool) async throws {
        let rig = try AttemptFixture()
        try rig.script([rig.emailReply("email-start"), rig.emailReply("verify-complete"), rig.challenge, rig.pending])
        await rig.emailSignIn()
        try #require(rig.login.step == .waitingForApproval)
        #expect(rig.login.accountEmails.email == nil)
        let saved = try #require(rig.store.snapshot.file)
        #expect(!String(decoding: saved, as: UTF8.self).contains(rig.address))

        rig.clock.advance(seconds: 901)
        let login = restore ? rig.makeLogin() : rig.login
        try #require(login.step == .waitingForApproval)
        try rig.script(rig.collect())
        await login.runApprovalWait()
        #expect(login.step == .done)
        #expect(login.accountEmails.email == (restore ? nil : rig.address))
        #expect(rig.store.snapshot.credential == rig.token)
        rig.expectNoUnscriptedRequests()
    }
}

@MainActor
private final class PromptHold {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() {
        let held = continuation
        continuation = nil
        held?.resume()
    }
}

@MainActor
private final class AttemptFixture {
    private typealias Samples = EnrollFlowSamples

    let host = EnrollFlowStub.newHost()
    let store = EnrollmentHandoverStore()
    let clock: EnrollFlowClock
    let account: String
    let token: String
    let otherAccount = "01K00000000000000000000E05"
    let address = "account-login-vectors@example.test"
    let challenge: EnrollFlowSamples.Case
    let pending: EnrollFlowSamples.Case
    let device: EnrollFlowSamples.Device
    let gate: AccountDeletionGate
    private let defaults: UserDefaults
    private let domain = "login-attempts-\(UUID())"
    private let availability: LoginAvailability
    private let client: AccountClient
    private let handle = String(repeating: "A", count: 43)
    private let nonce = String(repeating: "N", count: 43)
    private let githubCode = String(repeating: "X", count: 43)
    lazy var login: LoginModel = makeLogin()

    init(availability: LoginAvailability = .all) throws {
        self.availability = availability
        challenge = try Samples.case("joining: enroll challenge")
        pending = try Samples.case("joining: enroll")
        device = try Samples.device("joining")
        account = try Samples.account(of: challenge)
        token = StoredFedSettingsTests.AccountPinTests.token(account: account)
        clock = EnrollFlowClock(try Samples.clock())
        defaults = try #require(UserDefaults(suiteName: domain))
        gate = AccountDeletionGate(defaults: defaults)
        var client = try EnrollFlowHarness.client(host: host, device: device)
        client.preferences = SharedPreferences(shared: nil, legacy: defaults)
        client.deletionGate = gate
        self.client = client
    }

    isolated deinit { defaults.removePersistentDomain(forName: domain) }

    func makeLogin() -> LoginModel {
        let login = LoginModel(client: client, pendingStorage: store.storage, pushSealingKey: store.keys,
                               publicationExclusion: PushRoutePublicationExclusion(),
                               protectedDataAvailable: { [store] in !store.snapshot.locked },
                               approvalTrust: { .proof(.testing(.current)) }, availability: availability)
        login.now = { [clock] in clock.now }
        login.sleep = { _ in throw CancellationError() }
        login.deviceName = device.name
        login.accountEmails = AccountEmailStore(defaults: defaults)
        login.persistDeviceToken = { [store] token in store.edit { $0.credential = token } }
        return login
    }

    func setPin(_ account: String) {
        var settings = FedSettings.load(preferences: client.preferences)
        settings.accountULID = account
        settings.save(preferences: client.preferences)
    }

    func enterEmail() {
        login.chooseEmail()
        login.editEmail(address)
    }

    func emailSignIn() async {
        enterEmail()
        await login.sendCode()
        login.code = "01234567"
        await login.verifyCode()
    }

    var sent: [String] { EnrollFlowStub.sent(host).map(\.path) }
    func script(_ samples: [EnrollFlowSamples.Case]) { EnrollFlowStub.script(host, samples) }
    func waitForReply() async throws { try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(host) } }
    func expectNoUnscriptedRequests() {
        #expect(EnrollFlowStub.unscripted(host).isEmpty)
        #expect(EnrollFlowStub.remaining(host) == 0)
    }

    func notice() throws -> EnrollmentFailureNotice {
        let failure: EnrollmentFailureNotice? = if case let .failure(notice) = login.message { notice } else { nil }
        return try #require(failure)
    }

    func direct() throws -> EnrollFlowSamples.Case { try withToken(Samples.case("off: enroll")) }

    func collect() throws -> [EnrollFlowSamples.Case] {
        let challenge = try Samples.case("joining: after approval: collect challenge")
        let originalExpiry = try #require(challenge.object["expires_at_ms"] as? String)
        let expiry = String(Int64(clock.now.addingTimeInterval(60).timeIntervalSince1970 * 1_000))
        // The collect challenge is fresh at the new clock time. Its expiry is
        // also part of the proof transcript.
        let laterChallenge = String(decoding: challenge.body, as: UTF8.self)
            .replacingOccurrences(of: originalExpiry, with: expiry)
        return [try Samples.case("joining: status after collect"), challenge.replying(with: Data(laterChallenge.utf8)),
                try withToken(Samples.case("joining: collect retried after installation"))]
    }

    private func withToken(_ sample: EnrollFlowSamples.Case) throws -> EnrollFlowSamples.Case {
        var body = sample.object
        body["device_token"] = token
        return sample.replying(with: try JSONSerialization.data(withJSONObject: body))
    }

    func start(_ method: LoginMethod) throws -> EnrollFlowSamples.Case {
        switch method {
        case .apple: try reply("Apple returning start")
        case .google: try reply("Google native start")
        case .github: try reply("GitHub phone start")
        case .passkey: try reply("Passkey phone start")
        case .email: try emailReply("email-start")
        }
    }

    func completion(_ method: LoginMethod) throws -> [EnrollFlowSamples.Case] {
        switch method {
        case .apple: [try reply("Apple phone sign-in")]
        case .google: [try reply("Google phone sign-in")]
        case .github: [try reply("GitHub phone sign-in")]
        case .passkey: [try reply("Passkey phone callback"), try reply("Passkey phone sign-in")]
        case .email: [try emailReply("verify-complete")]
        }
    }

    func prompt(_ method: LoginMethod, act: @escaping @MainActor () async throws -> Void = {}) -> LoginProviderPrompt {
        switch method {
        case .apple:
            return .apple(ClosurePhoneLoginPrompt { [nonce] start in
                #expect(start.nonce == nonce)
                try await act()
                return .init(identityToken: "apple-proof", authorizationCode: "apple-code")
            })
        case .google:
            return .google(ClosurePhoneLoginPrompt { [nonce] start in
                #expect(start.nonce == nonce)
                try await act()
                return .init(idToken: "google-proof")
            })
        case .github:
            return .github(ClosurePhoneLoginPrompt { [host, githubCode] start in
                try await act()
                return try #require(URL(string: "https://\(host)/v1/login/app-return?login_handle=\(start.loginHandle)&code=\(githubCode)"))
            })
        case .passkey:
            return .passkey(ClosurePhoneLoginPrompt { _ in
                try await act()
                return .init(credentialID: Data([1]), clientDataJSON: Data([2]), authenticatorData: Data([3]), signature: Data([4]))
            })
        case .email:
            preconditionFailure("Email does not use a provider prompt")
        }
    }

    private struct Vector: Decodable {
        struct Request: Decodable {
            let method: String
            let path: String
        }
        let name: String
        let request: Request
        let status: Int
        let headers: [String: String]
        let body: String
    }

    func emailReply(_ name: String, handle: String? = nil) throws -> EnrollFlowSamples.Case {
        try reply(name, file: "replies.json", handle: handle)
    }

    private func reply(_ name: String, file: String = "phone-replies.json", handle: String? = nil) throws -> EnrollFlowSamples.Case {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/account-login-v3")
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: folder.appendingPathComponent(file)))
        let entry = try #require(vectors.first { $0.name == name })
        let fields = ["<login_handle>": handle ?? self.handle, "<nonce>": nonce, "<account_jwt>": Samples.accountJWT(account),
                      "<signin_context>": "attempt-signin-context", "<code>": "01234567", "<webauthn_challenge>": "AA"]
        let body = fields.reduce(entry.body) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return EnrollFlowSamples.Case(name: name, method: entry.request.method, path: entry.request.path,
                                   authorization: nil, requestBody: nil, status: entry.status, headers: entry.headers,
                                   body: Data(body.utf8))
    }
}
