import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Replies that the account service's `GET /v1/device/account` route gave,
/// recorded in the service's own repository (cortexkit-cloud) at the tag
/// `device-account-vectors-v1` and copied here byte for byte, pinned by
/// digest, so the phone is tested against what the service really sends.
/// The phone shows the email at the bottom of the home screen's menu.
private enum DeviceAccountCorpus {
    static let file = TestFolders.fixtures
        .appendingPathComponent("device-account-vectors-v1/replies.json")

    struct Reply {
        var name: String
        var status: Int
        var body: Data
    }

    static func replies() throws -> [Reply] {
        let data = try Data(contentsOf: file)
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try array.map { entry in
            Reply(
                name: try #require(entry["name"] as? String),
                status: try #require(entry["status"] as? Int),
                body: Data(try #require(entry["body"] as? String).utf8))
        }
    }
}

@MainActor
struct DeviceMembershipTests {
    private static let key = Data(repeating: 0x11, count: 32)
    private static let account = "01K00000000000000000000090"
    private static let path = "/v1/device/account"

    private static func token(_ account: String) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: [
            "account_id": account, "token_id": "example", "token_version": "1",
            "x25519_pubkey_hex": Hex.lowercase(key), "expires_at_ms": "1900000000000",
        ])
        return Base64URL.encode(body) + "." + Base64URL.encode(Data(repeating: 0x22, count: 32))
    }

    private func client(host: String, pin: String, bearer: @escaping @Sendable () -> String?) throws -> AccountClient {
        var client = AccountClient()
        client.rendezvousBaseURL = try #require(URL(string: "https://\(host)"))
        client.deletionGate = AccountDeletionGate(defaults: try #require(UserDefaults(suiteName: "membership-\(host)")))
        client.preferences = EnrollFlowHarness.testPreferences()
        client.session = EnrollFlowStub.session()
        client.installedDeviceBearer = bearer
        client.pinnedAccountID = { pin }
        let key = Self.key
        client.existingDeviceKey = { key }
        return client
    }

    private func script(_ host: String, _ row: DeviceAccountCorpus.Reply) {
        EnrollFlowStub.script(host, [.init(name: row.name, method: "GET", path: Self.path,
            authorization: nil, requestBody: nil, status: row.status, headers: ["Cache-Control": "no-store"], body: row.body)])
    }

    @Test func onlyAnActiveDeviceOnTheSameAccountConfirmsMembership() async throws {
        let expected: [String: AccountClient.DeviceMembership] = [
            "active_email": .confirmed, "active_email_null": .confirmed, "revoked_device": .signInRequired,
            "inactive_account": .inactive, "account_service_unreachable": .unconfirmed,
        ]
        let replies = try DeviceAccountCorpus.replies()
        try #require(Set(replies.map(\.name)) == Set(expected.keys))
        for row in replies {
            let host = EnrollFlowStub.newHost()
            let pin = row.name == "active_email_null" ? "01K00000000000000000000091" : Self.account
            let token = try Self.token(pin)
            let client = try client(host: host, pin: pin, bearer: { token })
            script(host, row)
            let result = await client.checkDeviceMembership()
            #expect(result == expected[row.name])
            #expect(EnrollFlowStub.sent(host) == [.init(method: "GET", path: Self.path,
                authorization: "Bearer \(token)", stepUp: nil, body: nil)])
        }
    }

    @Test func checkingDoesNotGenerateOrRepairAnIdentity() async throws {
        let host = EnrollFlowStub.newHost()
        let pin = Self.account
        let token = try Self.token(pin)
        var service = try client(host: host, pin: pin, bearer: { token })
        service.existingDeviceKey = { nil }
        #expect(await service.checkDeviceMembership() == .unconfirmed)
        service.existingDeviceKey = { throw CancellationError() }
        #expect(await service.checkDeviceMembership() == .unconfirmed)
        service.existingDeviceKey = { Data(repeating: 2, count: 32) }
        #expect(await service.checkDeviceMembership() == .unconfirmed)
        for other in ["", pin + " ", pin.lowercased(), "01K00000000000000000000091", pin.replacingOccurrences(of: "K", with: "\u{212A}")] {
            let candidate = try Self.token(other)
            let mismatch = try client(host: host, pin: pin, bearer: { candidate })
            #expect(await mismatch.checkDeviceMembership() == .unconfirmed)
        }
        #expect(EnrollFlowStub.sent(host).isEmpty)
    }

    @Test func aReplacedDeviceOrAccountCannotInheritAnEarlierAnswer() async throws {
        let response = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        enum Change: CaseIterable { case token, account, key, deletion, signOut }
        for change in Change.allCases {
            let host = EnrollFlowStub.newHost()
            let installed = LockedValue<String?>(try Self.token(Self.account))
            let pin = LockedValue(Self.account)
            let key = LockedValue(Self.key)
            var service = try client(host: host, pin: Self.account, bearer: { installed.withLock { $0 } })
            service.pinnedAccountID = { pin.withLock { $0 } }
            service.existingDeviceKey = { key.withLock { $0 } }
            script(host, response)
            EnrollFlowStub.holdNextReply(host, path: Self.path)
            defer { EnrollFlowStub.releaseReply(host) }
            let checking = Task { [service] in await service.checkDeviceMembership() }
            try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
            switch change {
            case .token: installed.withLock { $0 = nil }
            case .account: pin.withLock { $0 = "01K00000000000000000000091" }
            case .key: key.withLock { $0 = Data(repeating: 3, count: 32) }
            case .deletion, .signOut:
                let gate = service.deletionGate
                gate.reportDeleted(accountID: Self.account, generation: try gate.activeGeneration())
                if change == .signOut { gate.finishSigningOut() }
            }
            EnrollFlowStub.releaseReply(host)
            #expect(await checking.value == .unconfirmed, "\(change)")
            if change == .signOut { #expect(await service.checkDeviceMembership() == .unconfirmed) }
            #expect(EnrollFlowStub.sent(host).count == 1)
        }
    }

    @Test func anUnrelatedOrIncompleteAccountReplyDoesNotConfirmThisPhone() async throws {
        let token = try Self.token(Self.account)
        for json in [#"{"account_id":"01K00000000000000000000091","email":null}"#,
                     // A Kelvin sign compares equal to K as a Swift String, not as protocol bytes.
                     #"{"account_id":"01\u212A00000000000000000000090","email":null}"#,
                     #"{"account_id":"01K00000000000000000000090"}"#,
                     #"{"account_id":"01K00000000000000000000090","email":null,"error":"revoked"}"#] {
            let host = EnrollFlowStub.newHost()
            script(host, .init(name: "wrong", status: 200, body: Data(json.utf8)))
            let service = try client(host: host, pin: Self.account, bearer: { token })
            #expect(await service.checkDeviceMembership() == .unconfirmed)
            #expect(EnrollFlowStub.sent(host).count == 1)
        }
    }

    @Test func diagnosticsUsesOnlyTheTappedMembershipReplyAndLocalDates() async throws {
        let host = EnrollFlowStub.newHost()
        let token = try Self.token(Self.account)
        let service = try client(host: host, pin: Self.account, bearer: { token })
        let renewed = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = renewed
        let store = DiagnosticsCheckStore(client: service, now: { clock }, renewalState: {
            RenewalState(tokenID: "example", outcome: .renewed(renewed))
        })

        #expect(store.accountAttempt == .notChecked)
        #expect(store.internetAttempt == .notChecked)
        let local = store.readAccountFacts()
        #expect(local.expiry == .recorded(Date(timeIntervalSince1970: 1_900_000_000)))
        #expect(local.lastRenewal == .recorded(renewed))
        #expect(EnrollFlowStub.sent(host).isEmpty)
        #expect(DiagnosticsAccountFacts(token: token,
            renewal: .init(tokenID: "earlier-token", outcome: .renewed(renewed))).lastRenewal == .notRecorded)

        let outcomes: [String: DiagnosticsCheckAttempt<AccountClient.DeviceMembership>.Outcome] = [
            "active_email": .answered(.confirmed), "revoked_device": .answered(.signInRequired),
            "inactive_account": .answered(.inactive), "account_service_unreachable": .status(.couldntCheck),
            "expired": .answered(.expired),
        ]
        let replies = try DeviceAccountCorpus.replies().filter { $0.name != "active_email_null" } + [
            .init(name: "expired", status: 401, body: Data(#"{"error":"device_token_expired"}"#.utf8)),
        ]
        #expect(Set(replies.map(\.name)) == Set(outcomes.keys))
        for (index, row) in replies.enumerated() {
            clock.addTimeInterval(60)
            script(host, row)
            await store.checkAccount()
            #expect(store.accountAttempt.outcome == outcomes[row.name])
            #expect(store.accountAttempt.time == clock)
            #expect(store.internetAttempt == .notChecked)
            #expect(store.readAccountFacts() == local)
            #expect(EnrollFlowStub.sent(host).count == index + 1)
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func unavailableTokenDoesNotReadTheKeyOrSendARequest(unreadable: Bool) async throws {
        let host = EnrollFlowStub.newHost()
        let tokenStore = DeviceTokenStore(backing: UnavailableBearerBacking(unreadable: unreadable))
        var service = try client(host: host, pin: Self.account, bearer: { tokenStore.load() })
        service.existingDeviceKey = {
            Issue.record("Membership read the identity without a readable token")
            return nil
        }
        let store = DiagnosticsCheckStore(client: service, renewalState: { nil })
        #expect(store.accountAttempt == .notChecked)
        #expect(store.readAccountFacts().expiry == .notRecorded)
        await store.checkAccount()
        #expect(store.accountAttempt.outcome == .status(.couldntCheck))
        #expect(EnrollFlowStub.sent(host).isEmpty)
    }

    @Test func cancelledMembershipCannotPublishAReplyAfterThePageLeaves() async throws {
        let host = EnrollFlowStub.newHost()
        let token = try Self.token(Self.account)
        let service = try client(host: host, pin: Self.account, bearer: { token })
        let store = DiagnosticsCheckStore(client: service)
        let response = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        script(host, response)
        EnrollFlowStub.holdNextReply(host, path: Self.path)
        defer { EnrollFlowStub.releaseReply(host) }
        let checking = Task { await store.checkAccount() }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
        #expect(store.accountAttempt.outcome == .status(.checking))
        checking.cancel()
        await checking.value
        #expect(store.accountAttempt.outcome == .status(.couldntCheck))
        #expect(EnrollFlowStub.sent(host).count == 1)
    }

    @Test func reopeningSetupChecksThePreviousEnrollmentWithoutRepeatingIt() async throws {
        for sample in try DeviceAccountCorpus.replies() {
            let host = EnrollFlowStub.newHost()
            let bearer = try Self.token(Self.account)
            let account = try client(host: host, pin: Self.account, bearer: { bearer })
            script(host, sample)
            let login = makeLogin(account)
            let warmer = FixtureLocalNetworkPermissionWarmer()
            let store = InMemoryPairingStateStore()
            let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
                enrollmentService: LiveEnrollmentService { login.step == .done }, localNetworkWarmer: warmer,
                pairingStateStore: store, loginModel: login, deletionGate: account.deletionGate)
            let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
            defer { root.dismantle() }
            root.loadViewIfNeeded()
            try await PairingReferenceTestsHelpers.wait { root.pairingModel != nil }
            let setup = try #require(root.pairingModel)
            let confirmed = sample.name == "active_email"
            // The email-null case is active on a *different* account than this pin.
            #expect(setup.state == .signIn)
            #expect((login.step == .done) == confirmed, "\(sample.name)")
            #expect(root.router.home == nil)
            #expect(await warmer.warmCallCount == 0)
            #expect(await !store.isPaired())
            await setup.signInContinue()
            #expect(setup.state == (confirmed ? .pairComputer : .signIn))
            #expect(await warmer.warmCallCount == (confirmed ? 1 : 0))
            #expect(EnrollFlowStub.sent(host) == [.init(method: "GET", path: Self.path,
                authorization: "Bearer \(bearer)", stepUp: nil, body: nil)])
        }
    }

    @Test func aPairedPhoneOpensHomeWithoutTheSetupCheck() async throws {
        let host = EnrollFlowStub.newHost()
        let bearer = try Self.token(Self.account)
        let account = try client(host: host, pin: Self.account, bearer: { bearer })
        let login = makeLogin(account)
        let store = InMemoryPairingStateStore(paired: true)
        let environment = AppEnvironment(managementClient: ProjectsFixtureClient(), transportDescription: "Fixture",
            enrollmentService: LiveEnrollmentService { login.step == .done }, localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: store, loginModel: login, deletionGate: account.deletionGate)
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive)
        defer { root.dismantle(); environment.projects.stopPolling() }
        root.loadViewIfNeeded()
        try await PairingReferenceTestsHelpers.wait { root.router.home != nil }
        #expect(root.pairingModel == nil)
        #expect(EnrollFlowStub.sent(host).isEmpty)
        #expect(await store.isPaired())
    }

    /// The last computer leaves the phone: the app goes on with the pairing
    /// page, without a new sign-in and without showing sample data.
    @Test func removingTheLastComputerLeadsToThePairingPageStillSignedIn() async throws {
        let host = EnrollFlowStub.newHost()
        let bearer = try Self.token(Self.account)
        let account = try client(host: host, pin: Self.account, bearer: { bearer })
        script(host, try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" }))
        let login = makeLogin(account)
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                AppStores.use(AppStores(temporaryFolder: folder))
                let studio = PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "Studio")
                PairedComputerList.save([studio])
                let link = PhoneLink(stateStoreNamespace: FedSettings.legacyPeerLabel, deletionGate: account.deletionGate)
                let away = try FedManagementClient(
                    computer: studio, account: FedSettings(), dialOverride: { throw FedFailure.disconnected },
                    handshakePacer: HandshakePacer(), link: link, connectionLog: OwnProofTestsHelpers.quietLog())
                let environment = AppEnvironment(managementClient: away, transportDescription: "Studio",
                    enrollmentService: LiveEnrollmentService { login.step == .done },
                    localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                    pairingStateStore: DevProvisionedPairingStateStore(), loginModel: login,
                    computerClients: [.init(computer: studio, client: away)], link: link, deletionGate: account.deletionGate)
                environment.clearCopies = {}
                let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive)
                defer { root.dismantle() }
                root.loadViewIfNeeded()
                try await PairingReferenceTestsHelpers.wait { root.router.home != nil }

                let left = await PhoneAppAttestKeys.$injected.withValue(MemoryPhoneAppAttestKeys()) {
                    await environment.removePairedComputer(key: studio.id)
                }
                #expect(left.isEmpty)
                try await PairingReferenceTestsHelpers.wait { root.pairingModel != nil }
                #expect(root.pairingModel?.state == .pairComputer)
                #expect(login.step == .done)
                #expect(root.router.home == nil, "home stayed open over sample data")
                #expect(root.children.contains { $0 is PairingFlowController })
                #expect(EnrollFlowStub.sent(host).map(\.path) == [Self.path], "one check of the sign-in, and no new one")
            }
        }
    }

    @Test func anAddedPhoneCanResumeFromTheMethodChooserButNotAfterChoosingEmail() async throws {
        let response = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        let token = try Self.token(Self.account)
        for choseEmail in [false, true] {
            let host = EnrollFlowStub.newHost()
            let service = try client(host: host, pin: Self.account, bearer: { token })
            let login = makeLogin(service, availability: .all)
            try #require(login.step == .methods)
            if choseEmail { login.chooseEmail() }
            script(host, response)
            await login.resumeBeforeFirstPairing()
            #expect(login.step == (choseEmail ? .email : .done))
            #expect(EnrollFlowStub.sent(host).map(\.path) == (choseEmail ? [] : [Self.path]))
        }
    }

    @Test func aLateMembershipReplyCannotFinishAnotherSignIn() async throws {
        let active = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        let host = EnrollFlowStub.newHost()
        let token = try Self.token(Self.account)
        let login = try makeLogin(client(host: host, pin: Self.account, bearer: { token }))
        script(host, active)
        EnrollFlowStub.holdNextReply(host, path: Self.path)
        defer { EnrollFlowStub.releaseReply(host) }
        let task = Task { await login.resumeBeforeFirstPairing() }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
        login.editEmail("new@example.test")
        login.editEmail("")
        EnrollFlowStub.releaseReply(host)
        await task.value
        #expect(login.step == .email)
        #expect(EnrollFlowStub.sent(host).count == 1)
    }

    @Test func aReconnectedSceneChecksAgainEvenIfTheFirstSceneFinishedSetup() async throws {
        let response = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        let host = EnrollFlowStub.newHost()
        let installed = LockedValue<String?>(try Self.token(Self.account))
        let service = try client(host: host, pin: Self.account, bearer: { installed.withLock { $0 } })
        let login = makeLogin(service)
        let warmer = FixtureLocalNetworkPermissionWarmer()
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: LiveEnrollmentService { login.step == .done }, localNetworkWarmer: warmer,
            pairingStateStore: InMemoryPairingStateStore(), loginModel: login, deletionGate: service.deletionGate)
        func launch() async throws -> RootViewController {
            let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
            root.loadViewIfNeeded()
            try await PairingReferenceTestsHelpers.wait { root.pairingModel != nil }
            return root
        }
        script(host, response)
        let first = try await launch()
        try #require(login.step == .done)
        first.dismantle()
        script(host, response)
        let second = try await launch()
        #expect(login.step == .done)
        #expect(EnrollFlowStub.sent(host).count == 2)
        second.dismantle()
        installed.withLock { $0 = nil }
        let reopened = try await launch()
        defer { reopened.dismantle() }
        let setup = try #require(reopened.pairingModel)
        #expect(login.step == .methods && login.canChooseMethod)
        #expect(login.availability.methods == [.email])
        await setup.signInContinue()
        #expect(setup.state == .signIn)
        #expect(await warmer.warmCallCount == 0)
        #expect(EnrollFlowStub.sent(host).count == 2)
    }

    @Test func interruptedEnrollmentWithoutAPinOpensSignInWithoutCheckingTheBearer() async throws {
        let host = EnrollFlowStub.newHost()
        let token = try Self.token(Self.account)
        let service = try client(host: host, pin: "", bearer: { token })
        let login = makeLogin(service)
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: LiveEnrollmentService { login.step == .done }, localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(), loginModel: login, deletionGate: service.deletionGate)
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        defer { root.dismantle() }
        root.loadViewIfNeeded()
        try await PairingReferenceTestsHelpers.wait { root.pairingModel != nil }
        #expect(root.pairingModel?.state == .signIn)
        #expect(login.step == .methods && login.canChooseMethod)
        login.chooseEmail()
        #expect(login.step == .email && login.canEditEmail)
        #expect(EnrollFlowStub.sent(host).isEmpty)
        let fresh = try client(host: host, pin: "", bearer: { nil })
        #expect(!makeLogin(fresh).hasPreviousEnrollment)
    }

    @Test func expiredAndInvalidTokensLeaveEnrollmentUntouched() async throws {
        let token = try Self.token(Self.account)
        for (error, expected) in [("device_token_expired", AccountClient.DeviceMembership.expired),
                                  ("auth_failed", .signInRequired)] {
            let host = EnrollFlowStub.newHost()
            let service = try client(host: host, pin: Self.account, bearer: { token })
            let refusal = DeviceAccountCorpus.Reply(name: error, status: 401,
                body: try JSONSerialization.data(withJSONObject: ["error": error]))
            script(host, refusal)
            #expect(await service.checkDeviceMembership() == expected)
            let login = makeLogin(service)
            script(host, refusal)
            await login.resumeBeforeFirstPairing()
            #expect(login.step == .email)
            #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET", "GET"])
        }
    }

    @Test func aSavedRequestTakesPrecedenceEvenIfItAppearsDuringTheCheck() async throws {
        let active = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        for savedAtLaunch in [true, false] {
            let host = EnrollFlowStub.newHost()
            let token = try Self.token(Self.account)
            let service = try client(host: host, pin: Self.account, bearer: { token })
            let storage = PendingEnrollmentStorage(file: EnrollFlowHarness.storage().file,
                tokens: .init(account: "fixture", keychain: .init(calls: FakeKeychain())))
            defer { try? storage.clear() }
            let device = try EnrollFlowSamples.device("joining")
            let reply = try PendingEnrollmentReply.decode(EnrollFlowSamples.case("joining: enroll").body)
            let request = try PendingEnrollment(reply: reply,
                keys: .init(x25519PublicHex: device.x25519PublicHex, ed25519PublicHex: device.ed25519PublicHex,
                            pushSealPublicHex: EnrollFlowHarness.pushSealKeyHex), now: EnrollFlowSamples.clock())
            if savedAtLaunch { try storage.save(request, token: reply.enrollmentToken) }
            let login = LoginModel(client: service, pendingStorage: storage)
            if savedAtLaunch {
                await login.resumeBeforeFirstPairing()
                #expect(login.showsApprovalWait)
                #expect(EnrollFlowStub.sent(host).isEmpty)
            } else {
                script(host, active)
                EnrollFlowStub.holdNextReply(host, path: Self.path)
                defer { EnrollFlowStub.releaseReply(host) }
                let task = Task { await login.resumeBeforeFirstPairing() }
                try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
                try storage.save(request, token: reply.enrollmentToken)
                EnrollFlowStub.releaseReply(host)
                await task.value
                #expect(login.step == .email)
            }
            guard case let .resumable(record, saved) = storage.observe().state else {
                Issue.record("The approval wait was lost")
                return
            }
            #expect(record == request)
            #expect(saved == reply.enrollmentToken)
        }
    }

    @Test func aDisconnectedSceneCannotUseALateKeyRead() async throws {
        let host = EnrollFlowStub.newHost()
        let token = try Self.token(Self.account)
        var service = try client(host: host, pin: Self.account, bearer: { token })
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let reads = LockedValue(0)
        let key = Self.key
        service.existingDeviceKey = {
            if reads.withLock({ $0 += 1; return $0 }) == 2 {
                for await _ in gate { break }
            }
            return key
        }
        let login = makeLogin(service)
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: LiveEnrollmentService { login.step == .done }, localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(), loginModel: login, deletionGate: service.deletionGate)
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        let response = try #require(try DeviceAccountCorpus.replies().first { $0.name == "active_email" })
        script(host, response)
        root.loadViewIfNeeded()
        try await PairingReferenceTestsHelpers.wait { reads.withLock { $0 } == 2 }
        root.dismantle()
        release.finish()
        script(host, response)
        let next = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        defer { next.dismantle() }
        next.loadViewIfNeeded()
        try await PairingReferenceTestsHelpers.wait { next.pairingModel != nil }
        #expect(root.pairingModel == nil)
        #expect(root.router.home == nil)
        #expect(login.step == .done)
        #expect(EnrollFlowStub.sent(host).count == 2)
    }

    @Test func aTransportFailureDoesNotFinishSignIn() async throws {
        let token = try Self.token(Self.account)
        var service = try client(host: EnrollFlowStub.newHost(), pin: Self.account, bearer: { token })
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineMembershipRequest.self]
        service.session = URLSession(configuration: config)
        let login = makeLogin(service)
        await login.resumeBeforeFirstPairing()
        #expect(login.step == .email)
        #expect(!service.deletionGate.isDeleted)
    }

    private func makeLogin(_ client: AccountClient, availability: LoginAvailability = .emailOnly) -> LoginModel {
        let storage = PendingEnrollmentStorage(file: EnrollFlowHarness.storage().file,
                                              tokens: .init(account: "fixture", keychain: .init(calls: FakeKeychain())))
        let login = LoginModel(client: client, pendingStorage: storage, availability: availability)
        login.onCredentialChanged = { Issue.record("Resuming must not replace the device identity") }
        login.onEnrollmentComplete = { _ in Issue.record("Resuming must not complete enrollment twice") }
        login.persistDeviceToken = { _ in Issue.record("Resuming must not save a new device token") }
        return login
    }
}

private final class OfflineMembershipRequest: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

private struct UnavailableBearerBacking: TokenKeychainBacking {
    let unreadable: Bool
    func read() -> Data? { unreadable ? Data([0xff]) : nil }
    func update(_ data: Data) -> OSStatus {
        Issue.record("Diagnostics attempted a Keychain write")
        return errSecInteractionNotAllowed
    }
    func add(_ data: Data) -> OSStatus {
        Issue.record("Diagnostics attempted a Keychain write")
        return errSecInteractionNotAllowed
    }
}

/// Counts the asks that reached the account service.
private actor FetchLog {
    private(set) var count = 0
    func record() { count += 1 }
}

@MainActor
struct AccountEmailTests {
    @Test func theSamplesMatchThePinnedDigest() throws {
        let data = try Data(contentsOf: DeviceAccountCorpus.file)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            == "fa0fe9189a0d62d0e45721b35d7d8f3c5f5e244e5ec10d97d0f5e65b370727c4")
    }

    /// Only the two answers about the email change what the menu shows. A
    /// revoked device, an inactive account and an unreachable account check
    /// all leave it as it was.
    @Test func eachSampleReadsAsTheServiceMeantIt() throws {
        let expected: [String: AccountClient.DeviceAccountReply] = [
            "active_email": .email("mira@example.test"),
            "active_email_null": .email(nil),
            "revoked_device": .unknown,
            "inactive_account": .unknown,
            "account_service_unreachable": .unknown,
        ]
        let replies = try DeviceAccountCorpus.replies()
        #expect(Set(replies.map(\.name)) == Set(expected.keys), "the samples changed shape")
        for reply in replies {
            #expect(AccountClient.deviceAccountReply(status: reply.status, body: reply.body)
                == expected[reply.name], "\(reply.name)")
        }
    }

    /// Until the service deploys `/v1/device/account` it answers 404. That,
    /// and any reply that doesn't carry the account and its email, is no
    /// answer, and leaves the email the menu shows as it was.
    @Test func repliesThatDontAnswerChangeNothing() {
        func reply(_ status: Int, _ body: String) -> AccountClient.DeviceAccountReply {
            AccountClient.deviceAccountReply(status: status, body: Data(body.utf8))
        }
        #expect(reply(404, #"{"error":"not_found"}"#) == .unknown)
        #expect(reply(200, "not json") == .unknown)
        #expect(reply(200, #"{"email":"mira@example.test"}"#) == .unknown, "a reply without the account")
        #expect(reply(200, #"{"account_id":"01K"}"#) == .unknown, "a reply without the email")
        #expect(reply(200, #"{"account_id":"01K","email":7}"#) == .unknown)
        #expect(reply(200, #"{"account_id":"01K","email":"  "}"#) == .email(nil))
    }

    // MARK: Refreshing

    private func isolatedStore() -> (AccountEmailStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "account-email-tests-\(UUID().uuidString)")!
        return (AccountEmailStore(defaults: defaults), defaults)
    }

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    @Test func anEmailAnswerIsStoredAndShown() async {
        let (store, _) = isolatedStore()
        let refresher = AccountEmailRefresher(
            store: store, bearer: { "token" }, fetch: { _ in .email("mira@example.test") })
        #expect(await refresher.refresh() == "mira@example.test")
        #expect(store.email == "mira@example.test")
        #expect(refresher.email == "mira@example.test")
    }

    /// A refusal or failure keeps the email shown; only the service saying
    /// the account has none clears it.
    @Test func noAnswerKeepsTheEmailAndANullAnswerClearsIt() async {
        let (store, _) = isolatedStore()
        store.save("old@example.test")
        let clock = Clock()
        nonisolated(unsafe) var next: AccountClient.DeviceAccountReply = .unknown
        let refresher = AccountEmailRefresher(
            store: store, bearer: { "token" }, fetch: { _ in next }, now: { clock.now })

        #expect(await refresher.refresh() == "old@example.test", "a refusal cleared the email")
        clock.now += AccountEmailRefresher.minimumInterval + 1
        next = .email(nil)
        #expect(await refresher.refresh() == nil)
        #expect(store.email == nil)
    }

    @Test func itAsksAtMostOnceAMinute() async {
        let (store, _) = isolatedStore()
        let clock = Clock()
        let log = FetchLog()
        let refresher = AccountEmailRefresher(
            store: store, bearer: { "token" },
            fetch: { _ in await log.record(); return .email("mira@example.test") },
            now: { clock.now })

        _ = await refresher.refresh()
        clock.now += 30
        _ = await refresher.refresh()
        #expect(await log.count == 1, "the menu asked again within a minute")
        clock.now += 31
        _ = await refresher.refresh()
        #expect(await log.count == 2)
    }

    @Test func withoutADeviceTokenItNeverAsks() async {
        let (store, _) = isolatedStore()
        let log = FetchLog()
        let refresher = AccountEmailRefresher(
            store: store, bearer: { nil },
            fetch: { _ in await log.record(); return .email("mira@example.test") })
        #expect(await refresher.refresh() == nil)
        #expect(await log.count == 0)
    }

    /// A menu opened while the first ask is in flight shows that ask's
    /// answer, not the email stored before it.
    @Test func aMenuOpenedDuringAnAskSharesItsAnswer() async {
        let (store, _) = isolatedStore()
        let log = FetchLog()
        let refresher = AccountEmailRefresher(
            store: store, bearer: { "token" },
            fetch: { _ in
                await log.record()
                try? await Task.sleep(for: .milliseconds(100))
                return .email("mira@example.test")
            })
        async let first = refresher.refresh()
        async let second = refresher.refresh()
        let answers = await [first, second]
        #expect(answers == ["mira@example.test", "mira@example.test"])
        #expect(await log.count == 1)
    }

    // MARK: The menu's footer

    @Test func theOpenMenuShowsTheLatestAnswer() {
        let menu = MenuDrawerViewController(account: nil)
        menu.loadViewIfNeeded()
        #expect(menu.accountLabel.isHidden)

        menu.setAccount("mira@example.test")
        #expect(!menu.accountLabel.isHidden)
        #expect(menu.accountLabel.text == "mira@example.test")
        #expect(menu.accountLabel.accessibilityLabel == "Signed in as mira@example.test")

        menu.setAccount(nil)
        #expect(menu.accountLabel.isHidden)
    }
}
