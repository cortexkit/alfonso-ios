import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct DiagnosticsCorePagesTests {
    @Test func computerShowsObservedAttemptAndRoutesByThePairedKey() async throws {
        let other = PageComputer(key: String(repeating: "a", count: 64), name: "Laptop")
        let laptop = PageComputer(key: String(repeating: "b", count: 64), name: "Laptop", outcome: .status(.refused))
        await laptop.installTrace()
        let fixture = try Fixture(computers: [other, laptop], unreachable: [1])
        var routes: [DiagnosticsRoute] = []
        var wentBack = false
        let page = try #require(fixture.factory.makePage(for: .computer(laptop.key), onNavigate: { routes.append($0) },
            onBack: { wentBack = true }) as? DiagnosticsComputerPage)
        let window = try await host(page)
        defer { window.isHidden = true }

        try await waitFor { self.text(in: page).contains("Failed · 42 ms") }
        let labels = text(in: page)
        #expect(labels.contains("Not answering"))
        #expect(labels.contains("Interrupted"))
        let discovery = try #require(labels.firstIndex(of: "Local discovery"))
        let otherStep = try #require(labels.firstIndex(of: "Other connection step"))
        #expect(discovery < otherStep)
        #expect(!labels.joined().contains("private"))
        #expect(!labels.joined().contains(laptop.key))
        #expect(!labels.contains("No reply"))
        #expect(!labels.contains("Timed out"))
        #expect(await laptop.checkCount == 0)
        #expect(await other.checkCount == 0)

        try button("Connection timing", in: page).sendActions(for: .touchUpInside)
        #expect(routes == [.connectionTiming(laptop.key)])
        #expect(await laptop.checkCount == 0)
        try button("Check connection", in: page).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("Refused") }
        #expect(text(in: page).contains("Not answering"))
        #expect(await laptop.checkCount == 1)
        #expect(await other.checkCount == 0)
        try button("Back", in: page).sendActions(for: .touchUpInside)
        #expect(wentBack)
    }

    @Test func directCheckBecomesPastAfterRelayAndInternetTestIsSeparate() async throws {
        let computer = PageComputer(key: String(repeating: "d", count: 64), name: "Studio")
        await computer.setPath(.wanDirect)
        let internetCalls = LockedValue(0)
        let fixture = try Fixture(computers: [computer], internetRead: { _ in
            internetCalls.withLock { $0 += 1 }
            return .init(https: .succeeded, webSocket: .notChecked)
        })
        let page = try fixture.page(.computer(computer.key))
        let window = try await host(page)
        defer { window.isHidden = true }
        try await waitFor { self.findButton("Test current direct connection", in: page) != nil }
        #expect(text(in: page).contains("Direct internet"))
        let directCheck = try button("Test current direct connection", in: page)
        directCheck.sendActions(for: .touchUpInside)
        directCheck.sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("Answered") }
        #expect(await computer.checkCount == 1)
        #expect(internetCalls.withLock { $0 } == 0)

        let originalTime = fixture.factory.computers.rows.first?.lastAttempt?.time
        await computer.setPath(.relay)
        try await waitFor { self.text(in: page).contains("Past direct check") }
        #expect(text(in: page).contains("Relay"))
        #expect(findButton("Test current direct connection", in: page) == nil)
        #expect(fixture.factory.computers.rows.first?.lastAttempt?.time == originalTime)

        let reopened = try fixture.page(.computer(computer.key))
        try await AppearanceProbe().show(reopened, in: window)
        #expect(text(in: reopened).contains("Past direct check"))
        #expect(text(in: reopened).contains("Last checked"))
        try button("Test internet access", in: reopened).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: reopened).contains("Reached CortexKit") }
        #expect(text(in: reopened).contains("Not checked"))
        #expect(internetCalls.withLock { $0 } == 1)
        #expect(await computer.checkCount == 1)
    }

    @Test func timingShowsLocalMeasurementsAndHonestMissingValues() async throws {
        let computer = PageComputer(key: "paired-key", name: "Studio")
        await computer.setPath(.lanDirect)
        await computer.installTrace()
        let fixture = try Fixture(computers: [computer])
        let page = try fixture.page(.connectionTiming(computer.key))
        let window = try await host(page, size: CGSize(width: 720, height: 1_500))
        defer { window.isHidden = true }
        try await waitFor { self.text(in: page).contains("701 ms") }
        let labels = text(in: page)
        #expect(labels.contains("Total time"))
        #expect(labels.contains("Round trip"))
        #expect(labels.contains("3 ms"))
        #expect(labels.contains("2300 ms"))
        #expect(labels.contains("Not recorded"))
        #expect(labels.contains("Approval readiness"))
        #expect(labels.contains("Ready"))
        #expect(!labels.joined().contains("fleet.status"))
        #expect(!labels.joined().contains("private"))
        #expect(!labels.contains("Refresh interval"))
        #expect(await computer.checkCount == 0)
    }

    @Test func anUnpairedPageDoesNotOfferAComputerCheck() async throws {
        let fixture = try Fixture()
        let page = try fixture.page(.computer("removed-pairing"))
        let window = try await host(page)
        defer { window.isHidden = true }
        #expect(text(in: page).filter { $0 == "Not paired" }.count == 1)
        #expect(findButton("Check connection", in: page) == nil)
        #expect(findButton("Connection timing", in: page) == nil)
    }

    @Test func longComputerNamesWrapAtAccessibilitySizeInDarkMode() async throws {
        let name = String(repeating: "A very long computer name ", count: 7).trimmingCharacters(in: .whitespaces)
        let computer = PageComputer(key: "paired-key", name: name)
        let fixture = try Fixture(computers: [computer], unreachable: [0])
        let page = try fixture.page(.computer(computer.key))
        let window = try await host(page, size: CGSize(width: 320, height: 1_100), category: .accessibilityExtraExtraExtraLarge,
                              style: .dark)
        defer { window.isHidden = true }
        let detail = try #require(views(in: page.view).compactMap { $0 as? UILabel }.first { $0.text?.hasPrefix("Make sure") == true })
        #expect(detail.text?.contains(name) == true)
        #expect(detail.numberOfLines == 0)
        #expect(detail.bounds.height > detail.font.lineHeight * 3)
        #expect(detail.bounds.width <= page.view.bounds.width - 32)
        #expect(detail.traitCollection.userInterfaceStyle == .dark)
        #expect(accessibilityText(in: page).contains { $0.contains(name) })
    }

    @Test(arguments: [
        (AccountClient.DeviceMembership.confirmed, "This phone is on your account"),
        (.signInRequired, "Sign in again"), (.expired, "Sign-in renewal needed"), (.unconfirmed, "Couldn't check"),
    ])
    func accountRendersOnlyTheTappedResult(result: AccountClient.DeviceMembership, title: String) async throws {
        let calls = LockedValue(0)
        let token = try Fixture.token()
        let fixture = try Fixture(bearer: { token }, membershipRead: { _ in calls.withLock { $0 += 1 }; return result })
        let page = try fixture.page(.account)
        let window = try await host(page)
        defer { window.isHidden = true }

        #expect(text(in: page).contains("Not checked"))
        #expect(text(in: page).contains("Next expiry"))
        #expect(calls.withLock { $0 } == 0)
        let check = try button("Check account", in: page)
        check.sendActions(for: .touchUpInside)
        check.sendActions(for: .touchUpInside)
        try await waitFor {
            self.text(in: page).contains(title) && self.findButton("Check again", in: page)?.isEnabled == true
        }
        #expect(accessibilityText(in: page).contains { $0.hasPrefix(title) })
        #expect(!text(in: page).joined().localizedCaseInsensitiveContains("removed"))
        #expect(findButton("Check again", in: page)?.isEnabled == true)
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func unreadableSettingsDoNotConfirmAnAccountChange() async throws {
        let fixture = try Fixture()
        let preferences = SharedPreferences(shared: nil, legacy: fixture.defaults)
        let damaged = Data("not settings".utf8)
        fixture.defaults.set(damaged, forKey: FedSettings.defaultsKey)
        try await SharedPreferences.$injected.withValue(preferences) {
            var factory = fixture.factory
            factory.repairs = .live(login: nil)
            let page = try #require(factory.makePage(for: .repairExplanation(.allowDifferentAccount),
                                                     onNavigate: { _ in }, onBack: {}))
            let window = try await host(page)
            defer { window.isHidden = true }
            try button("Allow a different account", in: page).sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            #expect(!text(in: page).contains("You can use a different account the next time you sign in."))
            #expect(text(in: page).contains("Couldn’t change the account setting on this phone."))
            #expect(fixture.defaults.data(forKey: FedSettings.defaultsKey) == damaged)
        }
    }

    @Test func inactiveMembershipOverridesTheConflictingCachedAccount() async throws {
        let hostName = EnrollFlowStub.newHost()
        let token = try Fixture.token()
        let key = Fixture.deviceKey
        let cachedEmail = "cached-active@example.invalid"
        let fixture = try Fixture(host: hostName, bearer: { token }, membershipRead: { client in
            var service = client
            service.existingDeviceKey = { key }
            return await service.checkDeviceMembership()
        })
        let cache = AccountEmailStore(defaults: fixture.defaults)
        cache.save(cachedEmail)
        EnrollFlowStub.script(hostName, [.init(name: "inactive", method: "GET", path: "/v1/device/account",
            authorization: nil, requestBody: nil, status: 403, headers: ["Cache-Control": "no-store"],
            body: Data(#"{"error":"account_not_active"}"#.utf8))])

        let page = try fixture.page(.account)
        let window = try await host(page)
        defer { window.isHidden = true }
        #expect(text(in: page).contains("Not checked"))
        #expect(EnrollFlowStub.sent(hostName).isEmpty)
        try button("Check account", in: page).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("This account is inactive") }
        let spoken = accessibilityText(in: page)
        #expect(spoken.contains { $0.hasPrefix("This account is inactive") })
        #expect(EnrollFlowStub.sent(hostName).count == 1)
        #expect(cache.email == cachedEmail)
        let allCopy = (text(in: page) + spoken).joined(separator: " ")
        for forbidden in [cachedEmail, Fixture.pin, "account_not_active", "This phone is on your account"] {
            #expect(!allCopy.contains(forbidden))
        }
    }

    @Test func noTokenDoesNotCheckTheNetworkOrReadAnIdentity() async throws {
        let hostName = EnrollFlowStub.newHost()
        let fixture = try Fixture(host: hostName, membershipRead: { client in
            var service = client
            service.existingDeviceKey = {
                Issue.record("Membership read the identity without a token")
                return nil
            }
            return await service.checkDeviceMembership()
        })
        let page = try fixture.page(.account)
        let window = try await host(page)
        defer { window.isHidden = true }
        #expect(text(in: page).contains("Not checked"))
        try button("Check account", in: page).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("Couldn't check") }
        #expect(EnrollFlowStub.sent(hostName).isEmpty)
        #expect(!accessibilityText(in: page).joined().contains("Sign in again"))
    }

    @Test func accountStatusComesFromTheMembershipResultNotTokenEmailOrProse() async throws {
        let hostName = EnrollFlowStub.newHost()
        let token = try Fixture.token()
        let key = Fixture.deviceKey
        let fixture = try Fixture(host: hostName, bearer: { token }, membershipRead: { client in
            var service = client
            service.existingDeviceKey = { key }
            return await service.checkDeviceMembership()
        })
        let cachedEmail = "cached-active@example.invalid"
        let replyEmail = "reply-active@example.invalid"
        let prose = "This phone is on your account. Signature verified."
        let cache = AccountEmailStore(defaults: fixture.defaults)
        cache.save(cachedEmail)
        let body = try JSONSerialization.data(withJSONObject: ["email": replyEmail, "account_id": Fixture.pin, "message": prose])
        EnrollFlowStub.script(hostName, [503, 200].map { status in
            .init(name: "membership \(status)", method: "GET", path: "/v1/device/account", authorization: nil,
                requestBody: nil, status: status, headers: ["Cache-Control": "no-store"], body: body)
        })

        let page = try fixture.page(.account)
        let window = try await host(page)
        defer { window.isHidden = true }
        #expect(text(in: page).contains("Not checked"))
        #expect(EnrollFlowStub.sent(hostName).isEmpty)
        try button("Check account", in: page).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("Couldn't check") }
        #expect(!text(in: page).contains("This phone is on your account"))
        #expect(!accessibilityText(in: page).contains { $0.hasPrefix("This phone is on your account") })

        // The same local token, email and returned prose only produce a
        // positive status when the actual membership result confirms it.
        try button("Check again", in: page).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("This phone is on your account") }
        #expect(accessibilityText(in: page).contains { $0.hasPrefix("This phone is on your account") })
        #expect(EnrollFlowStub.sent(hostName).map(\.path) == ["/v1/device/account", "/v1/device/account"])
        let allCopy = (text(in: page) + accessibilityText(in: page)).joined(separator: " ")
        for forbidden in [cachedEmail, replyEmail, Fixture.pin, prose, token] { #expect(!allCopy.contains(forbidden)) }
    }

    @Test func backingOutInvalidatesAnInFlightAccountCheck() async throws {
        let reply = AsyncStream<AccountClient.DeviceMembership>.makeStream()
        defer { reply.continuation.finish() }
        let fixture = try Fixture(membershipRead: { _ in
            var iterator = reply.stream.makeAsyncIterator()
            return await iterator.next() ?? .unconfirmed
        })
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.setNavigationBarHidden(true, animated: false)
        let destination = fixture.factory.makePage(for: .account, onNavigate: { _ in }, onBack: { [weak navigation] in
            _ = navigation?.popViewController(animated: false)
        })
        let page = try #require(destination)
        let window = try await host(navigation)
        defer { window.isHidden = true }
        navigation.pushViewController(page, animated: false)
        window.layoutIfNeeded()
        try button("Check account", in: page).sendActions(for: .touchUpInside)
        try await waitFor { self.text(in: page).contains("Checking") }
        #expect(findButton("Check account", in: page)?.isEnabled == false)
        try button("Back", in: page).sendActions(for: .touchUpInside)
        #expect(navigation.topViewController !== page)
        try await waitFor { fixture.factory.checks.accountAttempt.outcome == .status(.couldntCheck) }
        reply.continuation.yield(.confirmed)
        let reopened = try fixture.page(.account)
        navigation.pushViewController(reopened, animated: false)
        window.layoutIfNeeded()
        #expect(text(in: reopened).contains("Couldn't check"))
        #expect(!text(in: reopened).contains("This phone is on your account"))
    }

    private func host(_ page: UIViewController, size: CGSize = CGSize(width: 402, height: 900),
                      category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = category
        window.overrideUserInterfaceStyle = style
        try await AppearanceProbe().show(page, in: window)
        return window
    }

    private func button(_ label: String, in page: UIViewController) throws -> UIButton {
        try #require(findButton(label, in: page), "Missing button: \(label)")
    }

    private func findButton(_ label: String, in page: UIViewController) -> UIButton? {
        views(in: page.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == label }
    }

    private func text(in page: UIViewController) -> [String] {
        views(in: page.view).compactMap { ($0 as? UILabel)?.text }
    }

    private func accessibilityText(in page: UIViewController) -> [String] {
        views(in: page.view).flatMap { view in
            [view.accessibilityLabel, view.accessibilityValue, view.accessibilityHint].compactMap { $0 }
        }
    }

    private func views(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views(in:)) }

    private func waitFor(_ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while !predicate(), clock.now < deadline { await Task.yield() }
        try #require(predicate(), "The hosted page did not update")
    }
}

@MainActor
private struct Fixture {
    static let deviceKey = Data(repeating: 0x11, count: 32)
    static let pin = "01K00000000000000000000090"

    let defaults: UserDefaults
    let factory: DiagnosticsPageFactory

    init(computers: [PageComputer] = [], unreachable: Set<Int> = [], host: String? = nil,
         bearer: @escaping @Sendable () -> String? = { nil },
         internetRead: @escaping @Sendable (AccountClient) async -> AccountClient.WANPreflightResult = { _ in
             Issue.record("Unexpected internet test")
             return .init(https: .failed, webSocket: .notChecked)
         }, membershipRead: @escaping @Sendable (AccountClient) async -> AccountClient.DeviceMembership = { _ in
             Issue.record("Unexpected membership check")
             return .unconfirmed
         }) throws {
        defaults = try #require(UserDefaults(suiteName: "diagnostics-page-\(UUID())"))
        let generation = UUID()
        let model = ComputersModel()
        model.update(ComputerStatus.statuses(computers: computers.map { ($0.key, $0.name) }, polled: true,
                                              unreachable: unreachable, lastAnswered: [:], holders: [:]))
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let store = DiagnosticsComputerStore(computers: model, sources: {
            .init(account: generation, computers: computers.map { $0.source })
        }, now: { at })
        var client = AccountClient()
        client.deletionGate = AccountDeletionGate(defaults: defaults)
        client.installedDeviceBearer = bearer
        let pin = Self.pin
        client.pinnedAccountID = { pin }
        client.session = EnrollFlowStub.session()
        if let host { client.rendezvousBaseURL = try #require(URL(string: "https://\(host)")) }
        let checks = DiagnosticsCheckStore(client: client, now: { at }, renewalState: {
            .init(tokenID: "fixture-token", outcome: .renewed(at))
        }, internetRead: internetRead, membershipRead: membershipRead)
        factory = DiagnosticsPageFactory(computers: store, checks: checks, localFacts: .init(
            approval: { .ready }, messages: {
                Issue.record("Unexpected messages read")
                return .init(timeToAppearMilliseconds: .notRecorded, sendHistoryBytes: .notRecorded,
                             refreshInterval: .notRecorded, attachmentRefusals: [])
            }, avatarFailures: { [] }, notifications: {
                Issue.record("Unexpected notifications read")
                return .init(permission: nil, registration: .status(.notChecked), currentlyListed: [], unreadable: .unavailable,
                             withdrawn: [])
            }))
    }

    func page(_ route: DiagnosticsRoute) throws -> UIViewController {
        try #require(factory.makePage(for: route, onNavigate: { _ in }, onBack: {}))
    }

    static func token() throws -> String {
        let body = try JSONSerialization.data(withJSONObject: [
            "account_id": pin, "token_id": "fixture-token", "token_version": "1",
            "x25519_pubkey_hex": Hex.lowercase(deviceKey), "expires_at_ms": "1900000000000",
        ])
        return Base64URL.encode(body) + "." + Base64URL.encode(Data(repeating: 0x22, count: 32))
    }
}

private actor PageComputer {
    let key: String
    let name: String
    let outcome: DiagnosticsConnectionAttempt.Outcome
    private var changes: AsyncStream<Void>.Continuation?
    private(set) var checkCount = 0
    private var path: FedManagementClient.ConnectionPath?
    private var serial: UInt64 = 0
    private var trace: DialTrace?

    init(key: String, name: String, outcome: DiagnosticsConnectionAttempt.Outcome = .answered) {
        self.key = key
        self.name = name
        self.outcome = outcome
    }

    nonisolated var source: DiagnosticsComputerSource {
        .init(key: key, name: name, identity: ObjectIdentifier(self), read: { await self.read() },
              changes: { await self.observe() }, check: { await self.check() })
    }

    func setPath(_ path: FedManagementClient.ConnectionPath) {
        self.path = path
        serial += 1
        changes?.yield()
    }

    func installTrace() {
        trace = DialTrace(startedAt: Date(timeIntervalSince1970: 42), phases: [
            .init(name: "local discovery", milliseconds: 30, failure: nil),
            .init(name: "private-phase", milliseconds: 42, failure: "private-error"),
        ], outcome: "private-outcome", attemptedCandidates: [], winningCandidate: nil, counters: [], wasSuspended: true)
    }

    private func check() -> DiagnosticsConnectionAttempt.Outcome {
        checkCount += 1
        return outcome
    }

    private func observe() -> AsyncStream<Void> {
        let update = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = update.continuation
        update.continuation.yield()
        return update.stream
    }

    private func read() -> DiagnosticsComputerReading {
        let call = FedCallTimings(method: "fleet.status", isMutation: false, admitMs: 3, roundTripMs: 690,
            queuedMs: 1, terminalMs: 7, totalMs: 701,
            reply: .init(kind: "response", errorCode: nil, bodyOmitted: false, bodyBytes: 512))
        return .init(snapshot: .init(isReady: path != nil, connectedVia: path),
            readySession: path.map { _ in .init(serial: serial, transport: ObjectIdentifier(self), readyID: "fixture-session") },
            timings: .init(trace: trace, slowCalls: trace.map {
                [.init(method: "private-op", milliseconds: 2_300, finishedAt: $0.startedAt)]
            } ?? [], setup: nil, read: path == nil ? nil : call, change: nil))
    }
}
