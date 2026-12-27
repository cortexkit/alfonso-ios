import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum AccountDeletionVectors {
    struct Corpus: Decodable { let cases: [Sample] }
    struct Sample: Decodable {
        struct Request: Decodable {
            let method: String
            let path: String
            let body: String?
            let headers: [String: String]
        }
        struct Reply: Decodable {
            let status: Int
            let body: String
            let headers: [String: String]
            var data: Data { Data(body.utf8) }
        }
        let name: String
        let request: Request?
        let reply: Reply?
        let body: String?
        let signingPublicKey: String?

        func http() throws -> EnrollFlowSamples.Case {
            let request = try #require(request)
            let reply = try #require(reply)
            return .init(name: name, method: request.method, path: request.path,
                         authorization: request.headers["Authorization"] ?? request.headers["authorization"],
                         requestBody: request.body, status: reply.status, headers: reply.headers, body: reply.data)
        }
    }

    static func sample(_ name: String, from service: String = "rendezvous") throws -> Sample {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/account-deletion-v1")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let vectors = try decoder.decode(Corpus.self, from: Data(contentsOf: folder.appendingPathComponent("\(service).json")))
        return try #require(vectors.cases.first { $0.name == name })
    }

    static func client(gate: AccountDeletionGate, cases: [EnrollFlowSamples.Case]) -> (AccountClient, String) {
        let host = EnrollFlowStub.newHost()
        let url = URL(string: "https://\(host)")!
        EnrollFlowStub.script(host, cases)
        var client = AccountClient(accountBaseURL: url, rendezvousBaseURL: url, session: EnrollFlowStub.session(), deletionGate: gate)
        client.keyProof = .testing(client.preferences)
        return (client, host)
    }

    static func gate() throws -> AccountDeletionGate {
        AccountDeletionGate(defaults: try #require(UserDefaults(suiteName: "account-deletion-\(UUID())")))
    }
}

@MainActor @Suite(.serialized)
struct AccountDeletionTests {
    @Test func freshReadSuppliesBothSurfacesAndCancelClearsThem() async throws {
        let read = try AccountDeletionVectors.sample("device-read-pending").http()
        let cancel = try AccountDeletionVectors.sample("device-cancel-pending").http()
        let (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [read, cancel])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        defer { center.reset() }
        let toast = ToastCenter()
        center.onCancelled = { toast.show(AccountDeletionPresentation.cancelled, placement: .bottom) }

        #expect(center.presentation == nil)
        await center.refresh()
        let view = try #require(center.pending)
        let copy = try #require(AccountDeletionPresentation(view, isCancelling: false, failureSentence: nil,
                                                            timeZone: TimeZone(secondsFromGMT: 0)!, locale: Locale(identifier: "en_GB")))
        #expect(copy.starts == "Deletion starts Sun 17 Jan at 08:00 at the earliest.")
        #expect(copy.asked == "Fri 15 Jan at 08:00")
        let american = try #require(AccountDeletionPresentation(view, isCancelling: false, failureSentence: nil,
                                                                timeZone: TimeZone(secondsFromGMT: 0)!, locale: Locale(identifier: "en_US")))
        #expect(american.asked.replacingOccurrences(of: "\u{202F}", with: " ") == "Fri, Jan 15 at 8:00 AM")
        #expect(copy.method == "Email code")
        let bell = copy.approvalCard(width: 350, cancel: {}).make()
        #expect(labels(in: bell).contains("\(copy.starts) Any device can cancel it."))
        let settings = SettingsPage(content: .init(email: "person@example.com", phoneName: "Harbor", build: "Alfonso"),
                                    phoneRemoval: UIViewController(), accountDeletion: center)
        let card = try #require(settings.render(width: 350, category: .large).first).make()
        #expect(labels(in: card).contains(try #require(center.presentation).starts))

        await center.cancel()
        #expect(center.presentation == nil)
        #expect(toast.current?.text == "Deletion cancelled.")
        #expect(toast.current?.placement == .bottom)
        let requests = EnrollFlowStub.sent(host)
        #expect(requests.map(\.method) == ["GET", "POST"])
        #expect(requests.map(\.path) == ["/v1/device/deletion", "/v1/device/deletion/cancel"])
        #expect(requests.map(\.authorization) == ["Bearer test-credential", "Bearer test-credential"])
        #expect(requests.last?.body == Data("{}".utf8))
        #expect(labels(in: settings.render(width: 350, category: .large)[0].make()).allSatisfy { !$0.hasPrefix("Deletion starts") })
    }

    // MARK: A cancellation that failed

    nonisolated static let cancelUnreachable = "Couldn't reach the account service. The deletion isn't cancelled. Try again."
    nonisolated static let cancelRefused = "The account service refused this. The deletion isn't cancelled. "
        + "Try again, or cancel it on another device."
    nonisolated static let cancelUnanswered = "The account service didn't answer. The deletion may be cancelled already. Try again."

    @Test(arguments: [(429, "rate_limited"), (503, "approval_unavailable"), (409, "a_code_of_tomorrow")], [true, false])
    func aRefusedCancellationIsASentenceAndNeverItsCode(_ refusal: (status: Int, code: String), _ canReadAgain: Bool) async throws {
        let center = try await waitingCenter(then: try cancelReplies(status: refusal.status, body: #"{"error":"\#(refusal.code)"}"#)
            + (canReadAgain ? [AccountDeletionVectors.sample("device-read-pending").http()] : [])).center
        await center.cancel()
        try await expectOnBothPages(Self.cancelRefused, code: refusal.code, center)
    }

    @Test func aCancellationThatNeverLeftThePhoneCancelledNothing() async throws {
        let (center, host) = try await waitingCenter(then: [])
        EnrollFlowStub.failNextCall(host, path: "/v1/device/deletion/cancel", with: .notConnectedToInternet)
        await center.cancel()
        try await expectOnBothPages(Self.cancelUnreachable, code: "not_sent", center)
    }

    /// The state decides after a lost answer. Without it nobody knows, until a later read says it.
    @Test(arguments: [true, false])
    func aLostAnswerToACancellationIsSettledByReadingAgain(_ canReadAgain: Bool) async throws {
        let pending = try AccountDeletionVectors.sample("device-read-pending").http()
        let (center, host) = try await waitingCenter(then: canReadAgain ? [pending] : [])
        EnrollFlowStub.failNextCall(host, path: "/v1/device/deletion/cancel", with: .timedOut)
        await center.cancel()
        try await expectOnBothPages(canReadAgain ? Self.cancelUnreachable : Self.cancelUnanswered, code: "unscripted", center)
        guard !canReadAgain else { return }

        // A refusal of the next one doesn't settle the first.
        EnrollFlowStub.script(host, try cancelReplies(status: 429, body: #"{"error":"rate_limited"}"#))
        await center.cancel()
        #expect(center.failureSentence == Self.cancelUnanswered)
        EnrollFlowStub.script(host, [pending])
        await center.refresh()
        #expect(center.failureSentence == Self.cancelUnreachable)
        EnrollFlowStub.script(host, [try AccountDeletionVectors.sample("device-read-cancelled").http()])
        await center.refresh()
        #expect(center.presentation == nil && center.failureSentence == nil)
    }

    @Test func anUnreadableAnswerToACancellationCountsAsLost() async throws {
        let center = try await waitingCenter(then: try cancelReplies(status: 502, body: "<html>Bad gateway</html>")).center
        await center.cancel()
        try await expectOnBothPages(Self.cancelUnanswered, code: "502", center)
    }

    @Test(arguments: [true, false])
    func aDeletionThatHasBegunSaysNothingBesideItsButton(_ cancelIsAnswered: Bool) async throws {
        let deleted = #"{"error":"account_deleted"}"#
        let read = try AccountDeletionVectors.sample("device-read-pending").http().replying(with: Data(deleted.utf8), status: 403)
        let (center, host) = try await waitingCenter(then: (cancelIsAnswered ? try cancelReplies(status: 403, body: deleted) : []) + [read])
        if !cancelIsAnswered { EnrollFlowStub.failNextCall(host, path: "/v1/device/deletion/cancel", with: .timedOut) }
        await center.cancel()
        #expect(center.failureSentence == nil && !center.isCancelling)
    }

    private func cancelReplies(status: Int, body: String) throws -> [EnrollFlowSamples.Case] {
        [try AccountDeletionVectors.sample("device-cancel-pending").http().replying(with: Data(body.utf8), status: status)]
    }

    private func waitingCenter(then replies: [EnrollFlowSamples.Case]) async throws -> (center: AccountDeletionCenter, host: String) {
        let (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(),
            cases: [try AccountDeletionVectors.sample("device-read-pending").http()] + replies)
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        await center.refresh()
        try #require(center.pending != nil)
        return (center, host)
    }

    /// Settings has its own row. The bell and the pairing page draw the approval card.
    private func expectOnBothPages(_ sentence: String, code: String, _ center: AccountDeletionCenter) async throws {
        let card = try #require(center.presentation).approvalCard(width: 350, cancel: {})
        let host = UIViewController()
        host.view.addSubview(card.make())
        host.view.subviews.last?.frame = CGRect(origin: CGPoint(x: 20, y: 80), size: card.size)
        let settings = AccountDeletionRenderTests().settings(try AccountDeletionRenderTests.approvalScreen(), center: center)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        for page in [host, settings] {
            try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
                let shown = UIKitComparison.accessibility(in: window).compactMap(\.label)
                #expect(shown.contains { $0.contains(sentence) }, "\(shown)")
                #expect(!shown.contains { $0.contains(code) })
                #expect(shown.contains("Cancel deletion"))
            }
        }
    }

    /// Such a phone has no bell.
    @Test func thePairingPageOfAPhoneWithoutAComputerSaysItAndCancels() async throws {
        let gate = try AccountDeletionVectors.gate()
        let (client, _) = AccountDeletionVectors.client(gate: gate, cases: [
            try AccountDeletionVectors.sample("device-read-pending").http(),
            try AccountDeletionVectors.sample("device-cancel-pending").http(),
        ])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        defer { center.reset() }
        await center.refresh()
        let page = Self.pairingPage(center: center, gate: gate)
        func words() -> [String] { page.render(width: 350, category: .large).flatMap { labels(in: $0.make()) } }

        #expect(words().contains("Your account will be deleted"))
        #expect(words().contains("You can pair a computer once the deletion is cancelled."))
        #expect(!words().contains("Scan or paste its pairing code"), "the account refuses a new pairing until then")

        await center.cancel()
        #expect(!words().contains("Your account will be deleted"))
        #expect(words().contains("Scan or paste its pairing code"))
    }

    static func pairingPage(center: AccountDeletionCenter, gate: AccountDeletionGate) -> PairComputerController {
        let store = InMemoryPairingStateStore(paired: false)
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: store, accountDeletion: center, deletionGate: gate)
        let flow = PairingFlowModel(enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), stateStore: store, deviceName: "Harbor")
        return PairComputerController(model: flow, environment: environment,
                                      fixtureComputers: PairingLaunchFixture.computers(.noComputers))
    }

    @Test func theAccountDeletionCenterDoesNotScheduleTimedReads() throws {
        // Screen clocks can update a label, but the shared reader must not own a timer.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/DeviceApproval/AccountDeletionCenter.swift"), encoding: .utf8)
        #expect(!source.contains("Task.sleep("))
        #expect(!source.contains("Timer.scheduledTimer("))
    }

    @Test func failedReadKeepsTheLastKnownDeletionWarning() async throws {
        let read = try AccountDeletionVectors.sample("device-read-pending").http()
        let unavailable = EnrollFlowSamples.Case(name: "unavailable", method: read.method, path: read.path,
            authorization: nil, requestBody: nil, status: 503, headers: read.headers,
            body: Data(#"{"error":"approval_unavailable","retry_after_s":60}"#.utf8))
        let (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [read, unavailable])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        await center.refresh()
        let warning = try #require(center.presentation)
        await center.refresh()
        #expect(center.presentation == warning)
        #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET", "GET"])
    }

    @Test func aNoticeDuringCancellationReadsAgainAndKeepsTheNewWarningOnDisk() async throws {
        let pending = try AccountDeletionVectors.sample("device-read-pending").http()
        let cancelled = try AccountDeletionVectors.sample("device-cancel-pending").http()
        let nextID = "01KDY02188DE1E720000000006"
        let next = EnrollFlowSamples.Case(name: "next-deletion", method: pending.method, path: pending.path,
            authorization: nil, requestBody: nil, status: pending.status, headers: pending.headers,
            body: Data(String(decoding: pending.body, as: UTF8.self)
                .replacingOccurrences(of: "01KDY02188DE1E720000000003", with: nextID).utf8))
        let (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [pending, cancelled, next])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("accepted")
        let retained = directory.appendingPathComponent("view")
        let calls = AccountDeletionCalls(transport: client, bearer: { "test-credential" })
        let center = AccountDeletionCenter(calls: calls, marker: marker, retained: retained)
        await center.refresh()
        let accountID = try #require(center.pending?.account)
        EnrollFlowStub.holdNextReply(host, path: cancelled.path)
        let cancel = Task { await center.cancel() }
        defer { EnrollFlowStub.releaseReply(host) }
        try await waitFor { EnrollFlowStub.hasHeldReply(host) }
        try Data("notice".utf8).write(to: marker)
        await center.refresh()
        #expect(FileManager.default.fileExists(atPath: marker.path))
        EnrollFlowStub.releaseReply(host)
        await cancel.value
        #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET", "POST", "GET"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let offline = AccountDeletionCenter(calls: calls, marker: marker, retained: retained, accountID: { accountID })
        #expect(offline.pending?.deletionID == nextID)
    }

    @Test func bellReadsOnEntryToACardTabButNotOnClockTicks() async throws {
        let read = try AccountDeletionVectors.sample("device-read-pending").http()
        let updated = EnrollFlowSamples.Case(name: "clock-final", method: read.method, path: read.path,
            authorization: nil, requestBody: nil, status: read.status, headers: read.headers,
            body: Data(String(decoding: read.body, as: UTF8.self)
                .replacingOccurrences(of: "\"coverage_incomplete\"", with: "null")
                .replacingOccurrences(of: "\"state_version\":\"1\"", with: "\"state_version\":\"2\"")
                .replacingOccurrences(of: "1800172800000", with: "1800176400000").utf8))
        let (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [read, updated])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "deletion-bell-\(UUID())")))
        model.tab = .asks
        let tick = AsyncStream<Void>.makeStream()
        defer { tick.continuation.finish() }
        var sleeps = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = AttentionClock(now: { now }, sleep: { _ in
            sleeps += 1
            for await _ in tick.stream { return }
            throw CancellationError()
        })
        let list = AttentionListController(model: model, accountDeletion: center, clock: clock, open: { _ in }, openAgent: { _ in })
        list.loadViewIfNeeded()
        list.beginAppearanceTransition(true, animated: false)
        list.endAppearanceTransition()
        defer {
            list.beginAppearanceTransition(false, animated: false)
            list.endAppearanceTransition()
        }
        try await waitFor { sleeps == 1 }
        #expect(EnrollFlowStub.sent(host).isEmpty)

        model.tab = .approvals
        try await waitFor { center.pending?.automaticHold == .coverageIncomplete }
        #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET"])
        now = now.addingTimeInterval(60)
        tick.continuation.yield()
        try await waitFor { sleeps == 2 }
        #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET"])

        model.tab = .all
        try await waitFor { center.pending?.executeAfterMS == "1800176400000" }
        #expect(center.pending?.automaticHold == nil)
        #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET", "GET"])
    }

    @Test(arguments: ["enroll-deletion-pending", "pair-deletion-pending"])
    func joiningRefusalUsesTheApprovedSentence(name: String) throws {
        let http = try AccountDeletionVectors.sample(name).http()
        let error = try #require(FedPushServiceRefusal.classify(statusCode: http.status, body: http.body))
        #expect(error == .accountDeletionPending)
        let expected = "This account is waiting to be deleted. No device can join it until the deletion is cancelled."
        #expect(EnrollmentFailureNotice(error, while: .enroll).sentence(accountRecovery: .gear) == expected)
        #expect(RemotePairingMessage.failure(.refused(code: error.rawValue), target: "Harbor")?.text == expected)
        #expect(FedQRPairingAttempt.decision(for: FedFailure.moduleError(code: error.rawValue)) == .accountDeletionPending)
    }

    @Test func signedFramesAreTakenAndReceiptedButOnlyReadsSetTheTime() async throws {
        let pendingFrame = try AccountDeletionVectors.sample("account_deletion_pending")
        let cancelledFrame = try AccountDeletionVectors.sample("account_deletion_resolved")
        let receipt = try AccountDeletionVectors.sample("account_deletion_ack")
        let pendingRead = try AccountDeletionVectors.sample("device-read-pending").http()
        let cancelledRead = try AccountDeletionVectors.sample("device-read-cancelled").http()
        // The signed warning still has its original hold and provisional time.
        let finalRead = EnrollFlowSamples.Case(name: pendingRead.name, method: pendingRead.method, path: pendingRead.path,
            authorization: nil, requestBody: nil, status: pendingRead.status, headers: pendingRead.headers,
            body: Data(String(decoding: pendingRead.body, as: UTF8.self)
                .replacingOccurrences(of: "\"coverage_incomplete\"", with: "null")
                .replacingOccurrences(of: "\"state_version\":\"1\"", with: "\"state_version\":\"2\"")
                .replacingOccurrences(of: "1800172800000", with: "1800176400000").utf8))
        let gate = try AccountDeletionVectors.gate()
        let (http, host) = AccountDeletionVectors.client(gate: gate, cases: [finalRead, cancelledRead])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: http, bearer: { "test-credential" }))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { center.reset(); try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("accepted")
        let inbox = AccountDeletionNoticeInbox(file: file, refresh: { await center.refresh() })
        let (client, socket) = try await connect(signingKey: try #require(pendingFrame.signingPublicKey), inbox: inbox, gate: gate)
        await socket.push(try #require(pendingFrame.body))
        try await waitFor { await socket.acks.count == 1 && center.pending != nil }
        #expect(center.pending?.executeAfterMS == "1800176400000")
        #expect(center.pending?.automaticHold == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "01KDY02188DE1E720000000004")
        await socket.push(try #require(cancelledFrame.body))
        try await waitFor { await socket.acks.count == 2 && center.pending == nil }
        #expect(try String(contentsOf: file, encoding: .utf8) == "01KDY02188DE1E720000000005")
        let sent = try #require(await socket.acks.last)
        // The recorded resolved receipt was the first receipt after hello.
        // This connection has already receipted the pending frame.
        let expected = try #require(receipt.body).replacingOccurrences(of: #""seq":"2""#, with: #""seq":"3""#)
        let actualFields = try RdvJSONValue.parseObject(Data(sent.utf8))
        let expectedFields = try RdvJSONValue.parseObject(Data(expected.utf8))
        #expect(actualFields == expectedFields)
        let first = try #require(await socket.acks.first)
        #expect(try RdvJSONValue.parseObject(Data(first.utf8))["seq"] == .string("2"))
        #expect(EnrollFlowStub.sent(host).map(\.method) == ["GET", "GET"])
        await client.disconnect()
    }

    @Test func recordedControlRefusalStopsNewDialsAndShowsTheRoot() async throws {
        let read = try AccountDeletionVectors.sample("control-connect-account-deleted").http()
        let notice = try AccountDeletionVectors.sample("account_deletion_pending")
        let gate = try AccountDeletionVectors.gate()
        let (client, socket) = try await connect(signingKey: try #require(notice.signingPublicKey), inbox: nil, gate: gate)
        let settings = FedSettings()
        let link = PhoneLink(stateStoreNamespace: settings.stateStoreNamespace, deletionGate: gate)
        let dials = DialCounter()
        let peer = PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "Harbor")
        let manager = try FedManagementClient(computer: peer,
            account: settings, dialOverride: { await dials.record(); throw CancellationError() }, link: link)
        let environment = AppEnvironment(managementClient: manager, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: false), link: link, deletionGate: gate)
        var paired = [peer]
        var recordedPin = "01KDY02188DE1E720000000001"
        let defaults = try #require(UserDefaults(suiteName: "account-deletion-kept-\(UUID())"))
        let outbox = Data("unsent message".utf8)
        defaults.set(outbox, forKey: "outbox")
        var forgottenNames: [Data] = []
        environment.deletionSignOutForTesting = .init(pairs: { paired }, forgetPeerName: { forgottenNames.append($0) },
            unpair: { id in
                #expect(gate.isDeleted, "unpairing must not restore cloud calls")
                paired.removeAll { $0.id == id }
                return paired
            }, forgetPins: { recordedPin = "" })
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        root.loadViewIfNeeded()
        defer { root.dismantle() }

        await manager.retryConnection()
        #expect(await dials.count == 1)

        #expect(await client.handlePushServiceReply(statusCode: read.status, body: read.body) == .accountDeleted)
        #expect(await client.state == .accountDeleted)
        #expect(await socket.closed)
        try await waitFor { root.children.contains { $0 is AccountDeletedPage } }
        for _ in 0..<2 { await manager.retryConnection() }
        #expect(await dials.count == 1)
        #expect(!recordedPin.isEmpty)
        #expect(paired == [peer])

        let page = try #require(root.children.compactMap { $0 as? AccountDeletedPage }.first)
        try signInButton(on: page).sendActions(for: .touchUpInside)
        try await waitFor { root.pairingModel?.state == .signIn }
        #expect(recordedPin.isEmpty)
        #expect(paired.isEmpty)
        #expect(forgottenNames == [Data(repeating: 0xab, count: 32)])
        #expect(defaults.data(forKey: "outbox") == outbox)
        #expect(!gate.allowsCredential(accountID: "01KDY02188DE1E720000000001"))
        await manager.retryConnection()
        #expect(await dials.count == 1)
    }

    @Test(arguments: [EnrollmentHandoverStore.Event.deleteFile, .deletePendingToken])
    func aFailedPendingClearInvalidatesTheWaitAndKeepsDeletionLatched(_ failure: EnrollmentHandoverStore.Event) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(login)
        let wait = try #require(login.joining)
        let saved = try #require(fixture.storage.load())
        let gate = fixture.client.deletionGate
        gate.reportDeleted(accountID: fixture.account, generation: try gate.activeGeneration())
        fixture.store.edit { $0.locked = true }
        var relaunchedClient = fixture.client
        relaunchedClient.deletionGate = AccountDeletionGate(defaults: fixture.client.preferences.legacy)
        let relaunched = fixture.login(client: relaunchedClient)
        #expect(relaunched.step == .email && relaunched.joining == nil)
        #expect(!relaunched.approvalWaitIsGated)
        fixture.store.edit { $0.locked = false; $0.failure = failure; $0.events = [] }

        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let link = PhoneLink(stateStoreNamespace: "deletion-pending", deletionGate: gate, stateStoreBaseURL: support)
        let environment = deletionEnvironment(gate: gate, link: link, login: login)
        environment.deletionSignOutForTesting = .init(pairs: { [] }, forgetPeerName: { _ in }, unpair: { _ in [] },
            forgetPins: { fixture.client.preferences.forget(FedSettings.defaultsKey) })
        await #expect(throws: (any Error).self) { try await environment.signInAfterAccountDeletion() }

        #expect(gate.isDeleted && relaunchedClient.deletionGate.isDeleted)
        #expect(login.joining == nil && login.step == .email)
        #expect(fixture.storage.file.load()?.enrollmentID == (failure == .deleteFile ? saved.record.enrollmentID : nil))
        #expect(fixture.storage.tokens.load() == saved.token)
        #expect(fixture.events == (failure == .deleteFile ? [.deleteFile] : [.deleteFile, .deletePendingToken]))
        let sent = fixture.sent
        login.approvalStorageDidBecomeAvailable()
        relaunched.approvalStorageDidBecomeAvailable()
        await wait.poll()
        await relaunched.runApprovalWait()
        await fixture.enroll(login)
        #expect(fixture.sent == sent)
        #expect(relaunched.joining == nil)
        #expect(fixture.events.filter { [.persistCredential, .recordKey, .completed, .route, .deleteSlot].contains($0) }.isEmpty)

        fixture.store.edit { $0.failure = nil }
        try await environment.signInAfterAccountDeletion()
        #expect(!gate.isDeleted)
        #expect(fixture.storage.observe().file.value == nil && fixture.storage.tokens.load() == nil)
        login.editEmail("new@example.invalid")
        fixture.script([.emailStart])
        await login.sendCode()
        #expect(login.step == .code(email: "new@example.invalid"))
        #expect(fixture.sent.count == sent.count + 1)
    }

    @Test func theDeletionLatchStopsHandoverBeforeTheResetCanClearThePair() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(login)
        let wait = try #require(login.joining)
        let handover = HandoverPause()
        let reset = HandoverPause()
        login.onCredentialChanged = { fixture.store.note(.credentialChanged); await handover.hold() }
        fixture.script(try fixture.collect())
        fixture.store.edit { $0.failure = .deleteFile }
        let collect = Task { await wait.poll() }
        defer { handover.resume(); reset.resume() }
        try await waitFor { handover.reached }
        let gate = fixture.client.deletionGate
        gate.reportDeleted(accountID: fixture.account, generation: try gate.activeGeneration())
        let peer = PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "Fixture")
        let link = PhoneLink(stateStoreNamespace: "deletion-before-clear", deletionGate: gate)
        let environment = deletionEnvironment(gate: gate, link: link, login: login)
        environment.deletionSignOutForTesting = .init(pairs: { [peer] }, forgetPeerName: { _ in await reset.hold() },
            unpair: { _ in [] }, forgetPins: {})
        let signOut = Task { try await environment.signInAfterAccountDeletion() }
        try await waitFor { reset.reached }
        #expect(login.joining === wait, "the reset has not reached LoginModel")
        handover.resume()
        await collect.value
        #expect(login.step != .done && login.pushRouteWarning == nil)
        #expect(fixture.events == [.addSlot, .persistCredential, .deleteFile, .credentialChanged])
        #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
        reset.resume()
        await #expect(throws: (any Error).self) { try await signOut.value }
        #expect(gate.isDeleted && login.joining == nil && login.step == .email)
    }

    @Test func signInReplacesBothKeysAndKeepsLocalData() async throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shareRoot = base.appendingPathComponent("Share")
        let support = base.appendingPathComponent("Application Support")
        let keys = FedKeychainPrivateKeyStore(service: "io.cortexkit.alfonso.tests.deletion-identity.\(UUID())")
        defer {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keys.service,
                kSecUseDataProtectionKeychain as String: true,
            ] as CFDictionary)
            try? files.removeItem(at: base)
        }
        let oldNoise = try await keys.staticPublicKey()
        try DeviceKeys.replaceCompanionKey(service: keys.service)
        let oldCompanion = try await companionPublicKey(keys)
        let gate = try AccountDeletionVectors.gate()
        let link = PhoneLink(stateStoreNamespace: "deletion-old", deletionGate: gate, stateStoreBaseURL: support)
        let oldStore = try await link.stateStore()
        _ = try await oldStore.open(localPublicKey: oldNoise)
        try await oldStore.observePeerHello(responderStaticPublicKey: Data(repeating: 6, count: 32),
                                           peerIncarnation: "old-incarnation", peerLedgerEpoch: "old-epoch")
        let directory = FedShareDirectory(directoryURL: shareRoot)
        let ledger = FedShareLedger(directoryURL: shareRoot)
        _ = try await directory.update(computers: [], ownPublicKey: oldNoise, stateStore: oldStore)
        _ = try await ledger.createUpload(memberCount: 2)
        try #require(files.fileExists(atPath: directory.fileURL.path))
        try #require(files.fileExists(atPath: ledger.fileURL.path))

        let chatsURL = support.appendingPathComponent("Alfonso/SentMessages")
        let chat = SentMessage(text: "A previous conversation")
        _ = await SentMessageStore(directory: chatsURL).append(chat, forSession: "chat")
        let outbox = OutboxPersistence(directory: support.appendingPathComponent("Alfonso/Outbox"))
        let queued = OutboxPersistence.Stored(recordID: "waiting", session: "chat", text: "Unsent text",
            createdAt: Date(), attachments: [], phase: .held, problem: nil, mayHaveArrived: false)
        try #require(await outbox.save(queued, attachments: []) != nil)
        let photo = SharePhoto(file: "refused.jpg")
        let photoBytes = Data([1, 2, 3])
        try ShareFolder.writeDurably(photoBytes, to: photo.url(in: shareRoot))
        let pendingItem = ShareInboxItem(id: "pending", createdAt: Date(timeIntervalSince1970: 1),
            target: .agent(agentId: "agent", session: "chat", harness: nil, computer: "old"), text: "Photo draft",
            state: .accountDeleted, photos: [photo])
        let pending = SharePending(item: pendingItem, request: nil, state: .refused)
        try pending.save(to: shareRoot)
        let inbox = ShareInboxItem(id: "inbox", createdAt: Date(timeIntervalSince1970: 2),
            target: .room(roomId: "room", computer: "old"), text: "Room draft", state: .accountDeleted)
        try inbox.save(to: shareRoot)

        let environment = deletionEnvironment(gate: gate, link: link)
        environment.deletionSignOutForTesting = .init(pairs: { [] }, forgetPeerName: { _ in }, unpair: { _ in [] },
            forgetPins: {}, resetIdentity: { stateStore in
                try await AppEnvironment.resetDeletedAccountIdentity(stateStore: stateStore, shareRoot: shareRoot, keyStore: keys)
            })
        gate.reportDeleted(accountID: "deleted-account", generation: try gate.activeGeneration())
        try await environment.signInAfterAccountDeletion()

        #expect(!gate.isDeleted)
        let newNoise = try await keys.staticPublicKey()
        #expect(newNoise != oldNoise)
        #expect(try await companionPublicKey(keys) != oldCompanion)
        let reopened = try FedSQLiteStateStore(applicationSupportBaseURL: support, identityNamespace: link.stateStoreNamespace)
        let state = try await reopened.open(localPublicKey: newNoise)
        #expect(!state.created, "Reset must have installed the new identity before another client opens the store")
        #expect(state.document.localPublicKey == newNoise)
        #expect(state.document.destinations.isEmpty)
        try await reopened.close()
        #expect(!files.fileExists(atPath: directory.fileURL.path))
        #expect(!files.fileExists(atPath: ledger.fileURL.path))
        #expect(await SentMessageStore(directory: chatsURL).messages(forSession: "chat").map(\.id) == [chat.id])
        #expect(await outbox.loadAll().map(\.message.text) == [queued.text])
        #expect(ShareInboxItem.loadAll(from: shareRoot) == [inbox])
        #expect(SharePending.loadAll(from: shareRoot) == [pending])
        #expect(try photo.read(in: shareRoot) == photoBytes)
    }

    @Test func failedIdentityResetKeepsDeletedScreenUntilSecondTap() async throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keys = FedKeychainPrivateKeyStore(service: "io.cortexkit.alfonso.tests.deletion-retry.\(UUID())")
        let gate = try AccountDeletionVectors.gate()
        let link = PhoneLink(stateStoreNamespace: "deletion-retry", deletionGate: gate, stateStoreBaseURL: support)
        let blockingStore = try FedSQLiteStateStore(applicationSupportBaseURL: support, identityNamespace: link.stateStoreNamespace)
        let oldNoise = try await keys.staticPublicKey()
        _ = try await blockingStore.open(localPublicKey: oldNoise)
        let release = AsyncStream<Void>.makeStream()
        let environment = deletionEnvironment(gate: gate, link: link)
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        defer {
            release.continuation.finish()
            root.dismantle()
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keys.service,
                kSecUseDataProtectionKeychain as String: true,
            ] as CFDictionary)
            try? FileManager.default.removeItem(at: support)
        }
        var attempts = 0
        var failure: FedIdentityResetError?
        environment.deletionSignOutForTesting = .init(pairs: { [] }, forgetPeerName: { _ in }, unpair: { _ in [] },
            forgetPins: {}, resetIdentity: { stateStore in
                attempts += 1
                if attempts == 2 { for await _ in release.stream { break } }
                do {
                    try await AppEnvironment.resetDeletedAccountIdentity(stateStore: stateStore, shareRoot: nil, keyStore: keys)
                } catch let error as FedIdentityResetError {
                    failure = error
                    throw error
                }
            })
        gate.reportDeleted(accountID: "deleted-account", generation: try gate.activeGeneration())
        root.loadViewIfNeeded()
        try await waitFor { root.children.contains { $0 is AccountDeletedPage } }
        let page = try #require(root.children.compactMap { $0 as? AccountDeletedPage }.first)
        try signInButton(on: page).sendActions(for: .touchUpInside)
        try await waitFor { failure != nil && (try? signInButton(on: page).isEnabled) == true }
        #expect(failure == .stateStoreInUse)
        #expect(gate.isDeleted)
        #expect(root.children.contains { $0 === page })
        #expect(try await keys.staticPublicKey() == oldNoise)

        try await blockingStore.close()
        try signInButton(on: page).sendActions(for: .touchUpInside)
        try await waitFor { attempts == 2 }
        #expect(gate.isDeleted)
        #expect(try signInButton(on: page).isEnabled == false)
        #expect(root.pairingModel?.state != .signIn)
        let (account, host) = AccountDeletionVectors.client(gate: gate, cases: [])
        await #expect(throws: FedFailure.accountDeleted) {
            _ = try await account.enroll(accountJWT: "unused", deviceName: "Phone")
        }
        #expect(EnrollFlowStub.sent(host).isEmpty)
        release.continuation.finish()
        try await waitFor { root.pairingModel?.state == .signIn }
        #expect(!gate.isDeleted)
        #expect(try await keys.staticPublicKey() != oldNoise)
    }

    private func companionPublicKey(_ keys: FedKeychainPrivateKeyStore) async throws -> Data {
        let bytes = try #require(try await keys.companionSigningPrivateKey())
        return try Curve25519.Signing.PrivateKey(rawRepresentation: bytes).publicKey.rawRepresentation
    }

    private func deletionEnvironment(gate: AccountDeletionGate, link: PhoneLink, login: LoginModel? = nil) -> AppEnvironment {
        AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: false), loginModel: login, link: link, deletionGate: gate)
    }

    private func signInButton(on page: AccountDeletedPage) throws -> PaperButton {
        func button(in view: UIView) -> PaperButton? {
            (view as? PaperButton) ?? view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        let view = try #require(page.render(width: 350, category: .large).last).make()
        return try #require(button(in: view))
    }

    private actor DialCounter {
        var count = 0
        func record() { count += 1 }
    }

    @Test func refusalsBelongOnlyToTheInstalledAccount() throws {
        let gate = try AccountDeletionVectors.gate()
        let installed = "01KDY02188DE1E720000000001"
        let foreign = "01KDY02188DE1E720000000002"
        let refusal = try AccountDeletionVectors.sample("enroll-account-deleted").http()
        var client = AccountClient(deletionGate: gate)
        client.pinnedAccountID = { installed }
        let generation = try gate.activeGeneration()
        #expect(client.observeAccountDeletion(status: refusal.status, data: refusal.body,
            bearer: EnrollFlowSamples.accountJWT(foreign), generation: generation))
        #expect(client.observeAccountDeletion(status: refusal.status, data: refusal.body,
            bearer: "opaque-joining-token", generation: generation))
        #expect(!gate.isDeleted)
        #expect(gate.allowsCredential(accountID: foreign))
        #expect(client.observeAccountDeletion(status: refusal.status, data: refusal.body,
            bearer: EnrollFlowSamples.accountJWT(installed), generation: generation))
        #expect(gate.isDeleted)
    }

    @Test func anOldCredentialCannotStartNewRenewalOrRelatchTheGate() async throws {
        let gate = try AccountDeletionVectors.gate()
        let installed = "01KDY02188DE1E720000000001"
        let generation = try gate.activeGeneration()
        gate.reportDeleted(accountID: installed, generation: generation)
        gate.finishSigningOut()
        let refusal = try AccountDeletionVectors.sample("renewal-challenge-account-deleted").http()
        let body = refusal.body
        let status = refusal.status
        let dials = DialCounter()
        let client = DeviceTokenRenewalClient(deletionGate: gate, transport: { request in
            await dials.record()
            return (body, HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: nil, headerFields: nil)!)
        })
        let token = try #require(try EnrollFlowSamples.case("off: enroll").object["device_token"] as? String)
        await #expect(throws: FedFailure.accountDeleted) { try await client.challenge(token: token, generation: generation) }
        #expect(await dials.count == 0)
        gate.reportDeleted(accountID: installed, generation: generation)
        #expect(!gate.isDeleted)
        gate.reportDeleted(accountID: installed, generation: try gate.activeGeneration())
        #expect(!gate.isDeleted)
    }

    @Test func unreadableTrustDoesNotSurviveSignOut() throws {
        let defaults = try #require(UserDefaults(suiteName: "deletion-unreadable-\(UUID())"))
        let preferences = SharedPreferences(shared: nil, legacy: defaults)
        let broken = Data("not JSON".utf8)
        defaults.set(broken, forKey: FedSettings.defaultsKey)
        defaults.set(broken, forKey: PairedComputerList.defaultsKey)
        defaults.set("untouched", forKey: "other")
        FedSettings.forgetDeletedAccountTrust(preferences: preferences)
        PairedComputerList.forgetDeletedAccountTrust(preferences: preferences)
        #expect(defaults.object(forKey: FedSettings.defaultsKey) == nil)
        #expect(defaults.object(forKey: PairedComputerList.defaultsKey) == nil)
        #expect(defaults.string(forKey: "other") == "untouched")
    }

    @Test func signOutClearsLastAccountEmailAndApprovalModel() throws {
        let email = AccountEmailStore(defaults: try #require(UserDefaults(suiteName: "deletion-email-\(UUID())")))
        email.save("old@example.test")
        let refresher = AccountEmailRefresher(store: email)
        DeviceApprovalModel.shared.ownDeviceID = "old-device"
        DeviceApprovalModel.forgetDeletedAccount()
        refresher.forgetDeletedAccount()
        #expect(DeviceApprovalModel.shared.ownDeviceID == nil)
        #expect(refresher.email == nil)
        #expect(email.email == nil)
    }

    private func waitFor(_ predicate: () async -> Bool) async throws {
        for _ in 0..<150 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await predicate(), "The expected account state never arrived")
    }

    private func connect(signingKey: String, inbox: AccountDeletionNoticeInbox?, gate: AccountDeletionGate) async throws
        -> (FedRendezvousClient, DeviceApprovalNoticeStoreTests.ScriptedControlSocket)
    {
        let accountID = "01KDY02188DE1E720000000001"
        let keyID = "0011223344556677"
        let signer = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 17, count: 32))
        #expect(HexEncoding.encode(signer.publicKey.rawRepresentation) == signingKey)
        let identity = try FedRendezvousIdentity(accountId: accountID, tokenId: "token", tokenVersion: "1", deviceToken: "fixture",
            x25519Key: FedNoiseKeyPair(privateKey: Data(repeating: 5, count: 32)), ed25519PrivateKey: Data(repeating: 6, count: 32))
        var config = FedRendezvousClient.Configuration(controlURL: URL(string: "wss://rdv.test.invalid/v1/ws")!, identity: identity,
            signingKeyPin: try RdvAccountSigningKeyPin(keyId: keyID, ed25519PubkeyHex: signingKey))
        let generation = try gate.activeGeneration()
        config.onAccountDeleted = { gate.reportDeleted(accountID: accountID, generation: generation) }
        if let inbox { config.accountDeletionNotice = { try inbox.accept($0) } }
        let socket = DeviceApprovalNoticeStoreTests.ScriptedControlSocket()
        let client = FedRendezvousClient(configuration: config) { _ in socket }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let challenge = RdvJSONObject([
            "type": .string("hello_challenge"), "challenge_id": .string("01HZTESTCHALLENGE"),
            "nonce": .string(String(repeating: "ab", count: 32)), "expires_at_ms": .string("4102444800000"),
            "server_eph_x25519_pubkey": .string(HexEncoding.encode(ephemeral.publicKey.rawRepresentation)),
        ])
        await socket.push(try RdvCanonicalJSON.canonicalString(.object(challenge)))
        let snapshot = RdvJSONObject(["type": .string("registry_snapshot"), "server_seq": .string("1"), "devices": .array([])])
        let digest = Data(SHA256.hash(data: try RdvCanonicalJSON.canonicalize(.object(snapshot))))
        let envelope = RdvJSONObject(["type": .string("signed"), "key_id": .string(keyID), "payload": .object(snapshot),
            "sig_hex": .string(HexEncoding.encode(try signer.signature(for: digest)))])
        await socket.push(try RdvCanonicalJSON.canonicalString(.object(envelope)))
        try await client.connect()
        return (client, socket)
    }

    private func labels(in view: UIView) -> [String] {
        ((view as? UILabel)?.text).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
    }
}
