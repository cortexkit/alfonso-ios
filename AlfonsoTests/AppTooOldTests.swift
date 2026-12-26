import CryptoKit
import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// What each caller of the account service and the push service does when the
/// answer is HTTP 426, "this version of the app is too old". None of them may
/// read it as a word about the account, the sign-in, the device token or the
/// approval key, change what the phone has stored, or ask the same again.
@MainActor
struct AppTooOldTests {
    nonisolated private static let account = "01K00000000000000000000090"
    nonisolated private static let deviceKey = Data(repeating: 0x11, count: 32)

    private let state = AppTooOld()
    private let host = EnrollFlowStub.newHost()

    private var origin: URL { URL(string: "https://\(host)")! }

    private func client(bearer: String? = nil) throws -> AccountClient {
        var client = AccountClient(preferences: EnrollFlowHarness.testPreferences())
        client.accountBaseURL = origin
        client.rendezvousBaseURL = origin
        client.session = EnrollFlowStub.session()
        client.deletionGate = try AccountDeletionVectors.gate()
        client.installedDeviceBearer = { bearer }
        client.pinnedAccountID = { Self.account }
        client.existingDeviceKey = { Self.deviceKey }
        client.appTooOld = state
        return client
    }

    private func refuse(_ method: String, _ path: String, body: String = #"{"error":"client_too_old"}"#) {
        answer(method, path, status: 426, body: body)
    }

    private func answer(_ method: String, _ path: String, status: Int = 200, body: String) {
        EnrollFlowStub.script(host, [.init(name: path, method: method, path: path, authorization: nil, requestBody: nil,
                                           status: status, headers: [:], body: Data(body.utf8))])
    }

    private var sentPaths: [String] { EnrollFlowStub.sent(host).map(\.path) }

    private static func deviceToken() throws -> String {
        let body = try JSONSerialization.data(withJSONObject: [
            "account_id": account, "token_id": "example", "token_version": "1",
            "x25519_pubkey_hex": Hex.lowercase(deviceKey), "expires_at_ms": "1900000000000",
        ])
        return Base64URL.encode(body) + "." + Base64URL.encode(Data(repeating: 0x22, count: 32))
    }

    // MARK: The rule itself

    /// Bodies that mean something else beside another status must not be
    /// believed beside a 426.
    @Test(arguments: [#"{"error":"client_too_old"}"#, #"{"error":"upgrade_required","supported_versions":["rdv-v9"]}"#,
                      #"{"error":"device_token_expired"}"#, #"{"error":"account_deleted"}"#, "<html>gone</html>", ""])
    func theStatusAloneDecides(body: String) async throws {
        refuse("GET", "/v1/device/record", body: body)
        let client = try client()
        await #expect(throws: AppTooOldError()) { try await client.deviceRecord(bearer: "credential") }
        #expect(state.isTooOld)
        #expect(!client.deletionGate.isDeleted)
    }

    @Test func aRefusedRouteIsNotAskedAgainWhateverItsQueryWhileOthersGoOn() async throws {
        refuse("GET", "/v1/device/removals")
        answer("POST", "/v1/device/removals", body: "{}")
        answer("GET", "/v1/device/approvals", body: "{}")
        let client = try client()
        for query in ["", "?cursor=next", ""] {
            await #expect(throws: AppTooOldError()) {
                _ = try await client.exchange(method: "GET", path: "/v1/device/removals\(query)", body: nil, bearer: "credential")
            }
        }
        #expect(sentPaths == ["/v1/device/removals"])
        #expect(try await client.exchange(method: "POST", path: "/v1/device/removals", body: nil, bearer: "credential").status == 200)
        #expect(try await client.exchange(method: "GET", path: "/v1/device/approvals", body: nil, bearer: "credential").status == 200)
        // Another route's success doesn't take back what the first one said.
        #expect(state.isTooOld)
    }

    /// The service's refusal of the connection is the same 426. A 403 is about
    /// the device, and everything else about the connection.
    @Test func onlyThe426OfTheRendezvousConnectionSaysIt() {
        #expect(FedManagementClient.saysThisAppIsTooOld(FedWebSocketError.upgradeRequired))
        for other in [FedWebSocketError.upgradeForbidden, .connectionFailed] {
            #expect(!FedManagementClient.saysThisAppIsTooOld(other))
        }
    }

    @Test func theRendezvousConnectionCanSayItTooWithoutRefusingARoute() async throws {
        state.rendezvousRefusedThisVersion()
        #expect(state.isTooOld)
        answer("GET", "/v1/device/approvals", body: "{}")
        #expect(try await client().exchange(method: "GET", path: "/v1/device/approvals", body: nil, bearer: "credential").status == 200)
    }

    // MARK: Signing in and joining

    @Test func signingInSaysThatTheAppIsTooOld() async throws {
        refuse("POST", "/v1/login/email/start")
        let login = LoginModel(client: try client(), pendingStorage: EnrollFlowHarness.storage(),
                               protectedDataAvailable: { true }, availability: .emailOnly)
        login.email = "person@example.com"
        await login.sendCode()
        guard case let .failure(notice) = login.message else {
            Issue.record("Nothing was said: \(String(describing: login.message))")
            return
        }
        #expect(notice.sentence(accountRecovery: .gear) == AppTooOld.sentence)
        #expect(login.step == .email)
        #expect(login.email == "person@example.com")
    }

    @Test(arguments: ["/v1/device/enroll/challenge", "/v1/device/enroll"])
    func aRefusedEnrollmentStoresNothing(path: String) async throws {
        let challenge = try EnrollFlowSamples.case("off: enroll challenge")
        if path != challenge.path { EnrollFlowStub.script(host, [challenge]) }
        refuse("POST", path)
        let device = try EnrollFlowSamples.device("off")
        var client = try EnrollFlowHarness.client(host: host, device: device)
        client.appTooOld = state
        let storage = EnrollFlowHarness.storage()
        defer { try? storage.clear() }
        let login = LoginModel(client: client, pendingStorage: storage, protectedDataAvailable: { true })
        login.enrollmentPushSealPublicKey = { EnrollFlowHarness.pushSealKeyHex }
        login.persistDeviceToken = { _ in Issue.record("A refused enrollment stored a device token") }
        await login.enrollForTesting(accountJWT: EnrollFlowSamples.accountJWT(try EnrollFlowSamples.account(of: challenge)))
        guard case let .failure(notice) = login.message else {
            Issue.record("Nothing was said: \(String(describing: login.message))")
            return
        }
        #expect(notice.sentence(accountRecovery: .gear) == AppTooOld.sentence)
        #expect(storage.load() == nil)
        #expect(sentPaths.last == path)
        #expect(!client.deletionGate.isDeleted)
    }

    @Test func aWaitForApprovalKeepsItsRequestAndStopsAsking() async throws {
        let clock = EnrollFlowClock(try EnrollFlowSamples.clock())
        let storage = EnrollFlowHarness.storage()
        defer { try? storage.clear() }
        let device = try EnrollFlowSamples.device("joining")
        let reply = try PendingEnrollmentReply.decode(EnrollFlowSamples.case("joining: enroll").body)
        let request = try PendingEnrollment(reply: reply, keys: .init(
            x25519PublicHex: device.x25519PublicHex, ed25519PublicHex: device.ed25519PublicHex,
            pushSealPublicHex: EnrollFlowHarness.pushSealKeyHex), now: clock.now)
        try storage.save(request, token: reply.enrollmentToken)
        var client = try EnrollFlowHarness.client(host: host, device: device)
        client.appTooOld = state
        let wait = try JoiningApprovalModel(
            record: request, storage: storage, calls: JoiningEnrollmentCalls(transport: client, keyStore: try device.keyStore()),
            now: { clock.now }, complete: { _ in Issue.record("A refused wait completed") })
        let status = try EnrollFlowSamples.case("joining: status while pending")
        refuse("GET", status.path)

        await wait.poll()
        await wait.poll()

        #expect(wait.phase == .waiting)
        #expect(wait.notice == .appTooOld)
        #expect(sentPaths == [status.path])
        let saved = try #require(storage.load())
        #expect(saved.record == request)
        #expect(saved.token == reply.enrollmentToken)
    }

    // MARK: The signed-in phone

    @Test(arguments: ["challenge", "renew"])
    func aRefusedRenewalLeavesTheTokenAndItsStateAlone(step: String) async throws {
        let challengePath = "/v1/device/token/renew/challenge"
        if step == "renew" {
            answer("POST", challengePath, body: #"{"challenge_id":"challenge","nonce":"nonce","expires_at_ms":"1900000000000"}"#)
        }
        refuse("POST", step == "renew" ? "/v1/device/token/renew" : challengePath)
        let token = try Self.deviceToken()
        let state = state
        let session = EnrollFlowStub.session()
        let store = RenewalStateStore(defaults: try #require(UserDefaults(suiteName: "too-old-renewal-\(UUID())")))
        let renewal = DeviceTokenRenewal(
            client: DeviceTokenRenewalClient(baseURL: origin, deletionGate: try AccountDeletionVectors.gate(), transport: { request in
                let (data, response) = try await CortexKitServiceCall.data(for: request, over: session, appTooOld: state)
                return (data, try #require(response as? HTTPURLResponse))
            }),
            load: { token }, replace: { _, _ in Issue.record("A refused renewal replaced the token"); return false },
            sign: { _ in Data([1]) }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, stateStore: store)

        await renewal.trigger(force: true)
        let asked = sentPaths
        await renewal.trigger(force: true)

        #expect(sentPaths == asked, "a refused renewal asked again")
        #expect(await renewal.confirmsRemoval() == false)
        let saved = try #require(store.load())
        #expect(saved.stop == nil)
        #expect(saved.outcome == nil)
        #expect(saved.notBefore == nil)
    }

    @Test func theAccountCheckLearnsNothingAboutThisPhone() async throws {
        let token = try Self.deviceToken()
        let client = try client(bearer: token)
        refuse("GET", "/v1/device/account")
        #expect(await client.checkDeviceMembership() == .unconfirmed)
        #expect(await client.deviceAccount(bearer: token) == .unknown)
        #expect(sentPaths == ["/v1/device/account"])
    }

    @Test func theNotificationRouteReportsTheReason() async throws {
        refuse("POST", "/v1/push/route")
        do {
            try await client().registerPushRoute(deviceTokenHex: "ab", sealPublicKeyHex: String(repeating: "cd", count: 32),
                                                 bearer: "credential")
            Issue.record("A refused registration was reported as accepted")
        } catch {
            #expect(error is AppTooOldError)
            #expect(await PushAppDelegate.routeFailure(error).contains(AppTooOld.sentence))
        }
    }

    // MARK: Approvals

    @Test func anApprovalThatCantBeAskedForKeepsTheKeyAndTheCard() async throws {
        let enrollment = "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW"
        refuse("POST", "\(enrollment)/challenge")
        refuse("GET", "/v1/device/approvals")
        let (center, model, keys, log) = try approvals()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)

        let outcome = await center.approve(card)
        #expect(outcome == .failed(.appTooOld))
        #expect(DeviceApprovalCardPresentation.noticeLine(outcome) == AppTooOld.sentence)
        #expect(log.actionSignatures == 0)

        #expect(await center.refresh() == false)
        #expect(model.enrollments.map(\.id) == [card.id])
        #expect(model.actionKey == .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID))
        #expect(try keys.load()?.phoneKeyID == DeviceApprovalVectors.approverKeyID)
        #expect(keys.saves == 0)
    }

    /// The service refused the signed decision unread, so it isn't one that
    /// may have been recorded, and it isn't posted a second time.
    @Test func aRefusedDecisionIsNotAnUnknownOutcome() async throws {
        let enrollment = "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW"
        let challenge = try DeviceApprovalVectors.json(DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        answer("POST", "\(enrollment)/challenge", body: String(decoding: challenge, as: UTF8.self))
        refuse("POST", "\(enrollment)/approve")
        let (center, model, _, _) = try approvals()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        #expect(await center.approve(card) == .failed(.appTooOld))
        #expect(sentPaths == ["\(enrollment)/challenge", "\(enrollment)/approve"])
    }

    private func approvals() throws -> (DeviceApprovalCenter, DeviceApprovalModel, MemoryActionKeyStore, SignerLog) {
        let model = DeviceApprovalModel()
        let keys = DeviceApprovalHarness.registeredKeys()
        let log = SignerLog()
        let center = DeviceApprovalCenter(
            model: model, calls: DeviceApprovalCalls(transport: try client(), bearer: { "credential" }),
            signer: try SoftwareDeviceApprovalSigner.vectors(log: log), keys: keys,
            identity: { DeviceApprovalIdentity(account: DeviceApprovalVectors.account, deviceID: DeviceApprovalVectors.approverDeviceID) },
            interactions: AgentInteractions(deleteAll: {}),
            leaveAccount: { Issue.record("A refusal made this phone leave its account") },
            forgetTapKey: { Issue.record("A refusal deleted this phone's tap key") },
            connectControl: { DeviceApprovalControlState(capabilities: nil, noticesHandled: false) })
        return (center, model, keys, log)
    }

    // MARK: Deleting the account

    @Test func aWaitingDeletionStaysShownWhenItCantBeReadOrCancelled() async throws {
        let read = try AccountDeletionVectors.sample("device-read-pending").http()
        EnrollFlowStub.script(host, [read])
        refuse("POST", "/v1/device/deletion/cancel")
        refuse("GET", read.path)
        let client = try client()
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "credential" }))
        await center.refresh()
        let deletion = try #require(center.pending).deletionID
        await center.cancel()
        #expect(center.pending?.deletionID == deletion)
        #expect(!center.isCancelling)
        #expect(center.failureSentence == AppTooOld.sentence)
        #expect(!client.deletionGate.isDeleted)
    }

    @Test func askingToDeleteTheAccountSaysThatTheAppIsTooOld() async throws {
        refuse("POST", "/v1/login/email/start")
        let flow = AccountDeletionRequestFlow(email: "person@example.com", accountID: Self.account, client: try client(),
                                              toasts: ToastCenter(), readAgain: { false })
        await flow.begin()
        #expect(flow.step == .overview)
        #expect(flow.failureSentence == AppTooOld.sentence)
    }

    // MARK: Diagnostics

    @Test func theInternetTestReportsARefusalAndDoesntRepeatIt() async throws {
        refuse("GET", "/healthz")
        let client = try client(bearer: "credential")
        let upgrades = Mutex(0)
        for _ in 0..<2 {
            let result = await client.wanPreflightResult { _ in
                upgrades.withLock { $0 += 1 }
                return .appTooOld
            }
            #expect(result == .init(https: .refused, webSocket: .refused))
        }
        #expect(sentPaths == ["/healthz"])
        #expect(upgrades.withLock { $0 } == 1)
        #expect(state.isTooOld)
    }

    @Test func theWebSocketProbeTellsA426FromOtherFailedUpgrades() async {
        for (status, expected) in [(426, WebSocketProbe.Outcome.appTooOld), (401, .refused), (500, .failed)] {
            let probe = WebSocketProbe()
            let outcome = await probe.waitForOutcome { @Sendable in
                probe.received(.failure(URLError(.badServerResponse)), code: 0, reason: nil, status: status)
            }
            #expect(outcome == expected)
        }
    }
}

/// Every HTTPS request to the account service and the push service goes
/// through `CortexKitServiceCall`, because a call beside it would take a 426
/// for an unknown failure and repeat it for as long as the app is installed.
struct CortexKitServiceCallOwnershipTests {
    /// The only other files that send requests, and to whom.
    private static let otherServices = [
        "GeminiOfferExchange.swift": "Google's call service",
        "CatalogPublicClient.swift": "the public catalog",
        "CatalogLogoAsset.swift": "the logo files the catalog names",
        "SiteIconFetcher.swift": "web sites, for their icons",
    ]
    private static let helper = "AppTooOld.swift"
    private static let matcher = try! NSRegularExpression(
        pattern: #"[sS]ession(\.shared|\([^)]*\))?\s*\??\.(data|bytes|upload|download|dataTask|uploadTask|downloadTask)\((for|from|with):"#)

    @Test func onlyTheHelperSendsRequestsToCortexKitsServices() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var senders: Set<String> = []
        for directory in ["Alfonso", "AlfonsoShare", "AlfonsoNotificationService"] {
            let walker = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(directory),
                                                                     includingPropertiesForKeys: nil))
            var read = 0
            for case let file as URL in walker where file.pathExtension == "swift" {
                read += 1
                if Self.sendsRequests(try String(contentsOf: file, encoding: .utf8)) { senders.insert(file.lastPathComponent) }
            }
            #expect(read > 0, "the scan reached no sources under \(directory)")
        }
        #expect(senders == Set(Self.otherServices.keys).union([Self.helper]))
    }

    @Test func theMatcherCatchesAPlantedRequest() {
        for line in ["try await session.data(for: request)", "try await URLSession.shared.data(from: url)",
                     "URLSession(configuration: .ephemeral).dataTask(with: request)", "urlSession.upload(for: request, from: body)"] {
            #expect(Self.sendsRequests(line), "not caught: \(line)")
        }
        #expect(!Self.sendsRequests("CortexKitServiceCall.data(for: request, over: session)"))
        #expect(!Self.sendsRequests("libraryLoader.bytes(for: reference)"))
    }

    private static func sendsRequests(_ source: String) -> Bool {
        matcher.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil
    }
}
