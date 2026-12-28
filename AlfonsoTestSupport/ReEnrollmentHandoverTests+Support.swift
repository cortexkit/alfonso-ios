import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
final class HandoverPause {
    private(set) var reached = false
    private var continuation: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            reached = true
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class HandoverFixture {
    typealias Samples = EnrollFlowSamples
    let host = EnrollFlowStub.newHost()
    let store = EnrollmentHandoverStore()
    let publicationExclusion = PushRoutePublicationExclusion()
    let client: AccountClient
    let challenge: Samples.Case
    let pending: Samples.Case
    let device: Samples.Device
    let clock: Date
    let originalKey: String
    let account: String
    let token: String
    let apns = String(repeating: "78", count: 32)
    /// How often the login said that the notification key was replaced.
    private(set) var replacements = 0
    var storage: PendingEnrollmentStorage { store.storage }
    var keys: PushSealingKey { store.keys }
    var sent: [EnrollFlowStub.Sent] { EnrollFlowStub.sent(host) }
    var routes: [EnrollFlowStub.Sent] { sent.filter { $0.path == "/v1/push/route" } }
    var events: [EnrollmentHandoverStore.Event] { store.snapshot.events.filter { $0 != .writeFile && $0 != .writePendingToken } }
    var jwt: String { Samples.accountJWT(account) }

    init() throws {
        device = try Samples.device("joining")
        challenge = try Samples.case("joining: enroll challenge")
        pending = try Samples.case("joining: enroll")
        clock = try Samples.clock()
        account = try Samples.account(of: challenge)
        token = AccountPinTestsHelpers.token(account: account)
        var client = try EnrollFlowHarness.client(host: host, device: device)
        let preferences = client.preferences
        let store = self.store
        client.pinnedAccountID = { FedSettings.load(preferences: preferences).accountULID }
        client.installedDeviceBearer = { store.snapshot.credential }
        self.client = client
        originalKey = try store.keys.publicKeyHex()
        try store.keys.recordEnrolled(publicKeyHex: originalKey)
        var settings = FedSettings.load(preferences: preferences)
        settings.accountULID = account
        settings.save(preferences: preferences)
        store.edit {
            $0.credential = "previous-device-credential"
            $0.events = []
        }
    }

    func login(client override: AccountClient? = nil, availability: LoginAvailability = .emailOnly) -> LoginModel {
        let login = LoginModel(client: override ?? client, pendingStorage: storage, pushSealingKey: keys,
                                publicationExclusion: publicationExclusion,
                               protectedDataAvailable: { !self.store.snapshot.locked }, approvalTrust: { .proof(.testing(.current)) },
                               readAPNsToken: { self.apns }, readDeviceToken: {
                                   self.store.note(.route)
                                   return self.store.snapshot.credential
                               }, availability: availability)
        let store = self.store
        login.persistDeviceToken = { token in store.edit { $0.events.append(.persistCredential); $0.credential = token } }
        login.onCredentialChanged = { store.note(.credentialChanged) }
        login.onEnrollmentComplete = { _ in store.note(.completed) }
        login.onSealingKeyReplaced = { [weak self] in self?.replacements += 1 }
        login.accountEmails = AccountEmailStore(defaults: client.preferences.legacy)
        login.now = { self.clock }
        login.deviceName = device.name
        return login
    }

    func pushDelegate() -> PushAppDelegate {
        PushAppDelegate(environment: AppEnvironment(
            managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(), deletionGate: client.deletionGate))
    }

    func publish(_ apns: String, on delegate: PushAppDelegate,
                 report: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
        delegate.startPushRoutePublication(tokenHex: apns, publicationExclusion: publicationExclusion,
                                            keys: keys, client: client, readDeviceToken: { self.store.snapshot.credential },
                                            report: report)
    }

    func latchDeletion() throws {
        let gate = client.deletionGate
        gate.reportDeleted(accountID: account, generation: try gate.activeGeneration())
    }

    func open(_ login: LoginModel) {
        login.rotatesPushSealingKeyOnEnrollment = true
        login.reEnrollmentOwner = { true }
    }

    func close(_ login: LoginModel) {
        _ = login.cancelSignIn()
        login.rotatesPushSealingKeyOnEnrollment = false
    }

    func script(_ cases: [Samples.Case]) { EnrollFlowStub.script(host, cases) }
    func enroll(_ login: LoginModel) async { await login.enrollForTesting(accountJWT: jwt) }

    func send(_ request: LoginModel.EnrollmentRequest, afterToken: (@MainActor @Sendable () -> Void)? = nil,
              afterPending: (@MainActor @Sendable () -> Void)? = nil) async throws -> AccountClient.EnrollResult {
        try await client.enroll(accountJWT: request.accountJWT, signinContext: request.signinContext,
                                deviceName: request.deviceName, pushSealPublicKeyHex: request.pushSealPublicKeyHex,
                                persistToken: {
                                    try request.persistToken($0)
                                    MainActor.assumeIsolated { afterToken?() }
                                }, persistPending: { record, token in
                                    try request.persistPending(record, token)
                                    MainActor.assumeIsolated { afterPending?() }
                                }, now: request.now, protectedDataAvailable: { !store.snapshot.locked },
                                checkAttempt: request.checkAttempt)
    }

    func direct() throws -> Samples.Case { try finalToken(try Samples.case("off: enroll")) }

    func collect() throws -> [Samples.Case] {
        [try Samples.case("joining: status after collect"),
         try Samples.case("joining: after approval: collect challenge"),
         try finalToken(try Samples.case("joining: collect retried after installation"))]
    }

    private func finalToken(_ sample: Samples.Case) throws -> Samples.Case {
        var object = sample.object
        object["device_token"] = token
        return sample.replying(with: try JSONSerialization.data(withJSONObject: object))
    }

    func replacement(for record: PendingEnrollment) throws -> (PendingEnrollment, String) {
        var replacement = record
        replacement.enrollmentID = "01K00000000000000000000E05"
        replacement.viewJSON = record.viewJSON.replacingOccurrences(of: record.enrollmentID, with: replacement.enrollmentID)
        try #require(record.enrollmentID != replacement.enrollmentID)
        return (replacement, "replacement-enrollment-token")
    }

    func expectRotation(_ login: LoginModel, prefix: [EnrollmentHandoverStore.Event]) throws {
        #expect(events == prefix + [.credentialChanged, .recordKey, .completed, .route, .keepOldKey, .deleteSlot])
        let acceptedKey = try #require(try keys.storedPublicKeyHexes().only)
        #expect(acceptedKey != originalKey)
        #expect(replacements == 1)
        let route = try #require(routes.only)
        #expect(route.authorization == "Bearer \(token)")
        #expect(route.bodyObject["platform_token"] as? String == apns)
        #expect(route.bodyObject["seal_key_fingerprint"] as? String == AccountClient.sealKeyFingerprint(acceptedKey))
        #expect(login.pushRouteWarning == nil)
        #expect(login.step == .done)
        #expect(EnrollFlowStub.unscripted(host).isEmpty)
    }
}

extension Collection {
    var only: Element? { count == 1 ? first : nil }
}

extension EnrollFlowSamples.Case {
    static func route(status: Int = 200, body: String = #"{"ok":true}"#) -> Self {
        Self(name: "register route", method: "POST", path: "/v1/push/route", authorization: nil,
             requestBody: nil, status: status, headers: [:], body: Data(body.utf8))
    }
}
