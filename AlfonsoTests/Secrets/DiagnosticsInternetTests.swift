import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct DiagnosticsInternetTests {
    private let bearer = "fixture-device-token"

    private func client(host: String, load: @escaping @Sendable () -> String?) -> AccountClient {
        AccountClient(rendezvousBaseURL: URL(string: "https://\(host)")!,
                      session: EnrollFlowStub.session(), installedDeviceBearer: load)
    }

    private func script(_ host: String, status: Int) {
        EnrollFlowStub.script(host, [.init(name: "health", method: "GET", path: "/healthz", authorization: nil,
            requestBody: nil, status: status, headers: [:], body: Data("private reply body".utf8))])
    }

    @Test(arguments: [204, 401, 403, 404, 503])
    func typedHTTPSResultDoesNotExposeTheReply(status: Int) async {
        let host = EnrollFlowStub.newHost()
        script(host, status: status)
        let service = client(host: host, load: { nil })
        let result = await service.wanPreflightResult { _ in
            Issue.record("An unenrolled phone attempted an upgrade")
            return .failed
        }
        let expected: [Int: AccountClient.WANLegOutcome] = [204: .succeeded, 401: .refused, 403: .refused,
                                                           404: .failed, 503: .failed]
        #expect(result.https == expected[status])
        #expect(result.webSocket.diagnosticsStatus == .notChecked)
        #expect(!String(reflecting: result).contains("private reply body"))
        #expect(EnrollFlowStub.sent(host) == [.init(method: "GET", path: "/healthz", authorization: nil,
                                                   stepUp: nil, body: nil)])
    }

    @Test(arguments: [(WebSocketProbe.Outcome.succeeded, AccountClient.WANLegOutcome.succeeded),
                      (.refused, .refused), (.failed, .failed), (.timedOut, .failed), (.cancelled, .cancelled)])
    func typedUpgradeUsesOnlyTheExistingRequest(_ response: WebSocketProbe.Outcome,
                                                _ expected: AccountClient.WANLegOutcome) async throws {
        let host = EnrollFlowStub.newHost()
        script(host, status: 204)
        let token = bearer
        let upgrades = LockedValue<[URLRequest]>([])
        let result = await client(host: host, load: { token }).wanPreflightResult { request in
            upgrades.withLock { $0.append(request) }
            return response
        }
        #expect(result == .init(https: .succeeded, webSocket: expected))
        let requests = upgrades.withLock { $0 }
        let sent = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(sent.url?.absoluteString == "wss://\(host)/v1/ws")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer \(bearer)")
        #expect(sent.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == "rdv-v1")
        #expect(sent.timeoutInterval == 15)
        #expect(sent.httpBody == nil)
        #expect(!String(reflecting: result).contains(token))
    }

    @Test func cancelledHTTPSNeverStartsTheUpgrade() async throws {
        let host = EnrollFlowStub.newHost()
        let token = bearer
        let service = client(host: host, load: { token })
        script(host, status: 204)
        EnrollFlowStub.holdNextReply(host, path: "/healthz")
        defer { EnrollFlowStub.releaseReply(host) }
        let check = Task {
            await service.wanPreflightResult { _ in
                Issue.record("A cancelled HTTPS check attempted an upgrade")
                return .succeeded
            }
        }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
        check.cancel()
        #expect(await check.value == .init(https: .cancelled, webSocket: .notChecked))
    }

    @Test func bearerReplacedWhileCheckingHTTPSNeverStartsTheUpgrade() async throws {
        let host = EnrollFlowStub.newHost()
        let token = LockedValue(bearer)
        let service = client(host: host, load: { token.withLock { $0 } })
        script(host, status: 204)
        EnrollFlowStub.holdNextReply(host, path: "/healthz")
        defer { EnrollFlowStub.releaseReply(host) }
        let check = Task {
            await service.wanPreflightResult { _ in
                Issue.record("An upgrade used a superseded credential")
                return .succeeded
            }
        }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
        token.withLock { $0 = "replacement" }
        EnrollFlowStub.releaseReply(host)
        #expect(await check.value == .init(https: .succeeded, webSocket: .cancelled))
    }

    @Test func tapStoreKeepsOnlyTheCurrentInternetAttempt() async throws {
        let host = EnrollFlowStub.newHost()
        let gate = AccountDeletionGate(defaults: try #require(UserDefaults(suiteName: "diagnostics-\(host)")))
        var service = client(host: host, load: { nil })
        service.deletionGate = gate
        service.pinnedAccountID = { "" }
        var clock = Date(timeIntervalSince1970: 18)
        let store = DiagnosticsCheckStore(client: service, now: { clock }, renewalState: { nil })

        #expect(store.internetAttempt == .notChecked)
        #expect(store.readAccountFacts().expiry == .notRecorded)
        #expect(EnrollFlowStub.sent(host).isEmpty)

        script(host, status: 204)
        EnrollFlowStub.holdNextReply(host, path: "/healthz")
        defer { EnrollFlowStub.releaseReply(host) }
        let check = Task { await store.testInternetAccess() }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
        #expect(store.internetAttempt == .init(outcome: .status(.checking), time: clock))
        await store.testInternetAccess()
        #expect(EnrollFlowStub.sent(host).count == 1)

        clock.addTimeInterval(1)
        store.cancelInternetCheck()
        #expect(store.internetAttempt == .init(outcome: .status(.couldntCheck), time: clock))
        script(host, status: 403)
        await store.testInternetAccess()
        EnrollFlowStub.releaseReply(host)
        await check.value
        #expect(store.internetAttempt == .init(outcome: .answered(.init(https: .refused, webSocket: .notChecked)),
                                               time: clock))
        #expect(EnrollFlowStub.sent(host).count == 2)
        #expect(store.accountAttempt == .notChecked)

        gate.finishSigningOut()
        #expect(store.internetAttempt == .notChecked)
    }
}
