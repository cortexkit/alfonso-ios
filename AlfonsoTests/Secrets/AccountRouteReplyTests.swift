import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the account service's replies mean to this device, read through the real
/// client over a stubbed network.
///
/// A route registration that the service accepted is what licenses deleting a
/// superseded sealing key, so every way a reply can look like acceptance without
/// being one matters.
@Suite("account route replies")
struct AccountRouteReplyTests {
    private func client(host: String) -> AccountClient {
        var client = AccountClient()
        client.rendezvousBaseURL = URL(string: "https://\(host)")!
        client.session = AccountServiceStub.session()
        return client
    }

    /// A success status whose body says it did not register is a failure.
    @Test func anOkFalseReplyIsNotAnAcceptance() async {
        let client = client(host: "ackfalse-\(UUID().uuidString.lowercased()).invalid")
        await #expect(throws: (any Error).self, """
            a reply saying ok:false was counted as an accepted route, which would \
            license deleting the key the account still holds
            """) {
            try await client.registerPushRoute(
                deviceTokenHex: "ab", sealPublicKeyHex: String(repeating: "cd", count: 32),
                bearer: "bearer")
        }
    }

    /// The ordinary acceptance still counts.
    @Test func anOkTrueReplyIsAnAcceptance() async throws {
        let client = client(host: "acktrue-\(UUID().uuidString.lowercased()).invalid")
        try await client.registerPushRoute(
            deviceTokenHex: "ab", sealPublicKeyHex: String(repeating: "cd", count: 32),
            bearer: "bearer")
    }

    /// A refusal carries its code as a value, so recovery can key on it rather
    /// than on the wording, which here does not even contain the code.
    @Test func aRefusalCarriesItsTypedCode() async {
        let client = client(host: "mismatch-\(UUID().uuidString.lowercased()).invalid")
        do {
            try await client.registerPushRoute(
                deviceTokenHex: "ab", sealPublicKeyHex: String(repeating: "cd", count: 32),
                bearer: "bearer")
            Issue.record("a refused registration was reported as accepted")
        } catch {
            #expect((error as? EnrollmentError)?.refusalCode == "key_mismatch")
            let shown = await PushAppDelegate.routeFailure(error)
            #expect(shown.contains("Re-enroll"))
        }
    }
}

/// Enrollment runs one at a time.
///
/// An ordinary enrollment overlapping a key rotation can end with the rotation's
/// cleanup deleting the key the account holds. The first enrollment here is held
/// on the network; a second start while it is running must not reach the network.
@MainActor
@Suite("enrollment single-flight")
struct EnrollmentSingleFlightTests {
    @Test func aSecondEnrollmentWhileOneRunsDoesNothing() async throws {
        let host = "hold-\(UUID().uuidString.lowercased()).invalid"
        var client = try EnrollFlowHarness.client(host: host, device: EnrollFlowSamples.device("joining"))
        client.session = AccountServiceStub.session()
        let storage = EnrollFlowHarness.storage()
        defer { try? storage.clear() }
        let model = LoginModel(client: client, pendingStorage: storage, protectedDataAvailable: { true })
        model.enrollmentPushSealPublicKey = { EnrollFlowHarness.pushSealKeyHex }
        let firstJWT = EnrollFlowSamples.accountJWT("01K00000000000000000000E04")
        let secondJWT = EnrollFlowSamples.accountJWT("01K00000000000000000000E05")

        let first = Task { @MainActor in await model.enrollForTesting(accountJWT: firstJWT) }
        for _ in 0..<400 where AccountServiceStub.requestCount(host: host) == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(AccountServiceStub.requestCount(host: host) == 1, "the first enrollment never reached the network")
        #expect(model.isEnrolling)

        // Started as a task so that, were it to run, it would park on the held
        // network like the first rather than hang the test.
        let second = Task { @MainActor in await model.enrollForTesting(accountJWT: secondJWT) }
        for _ in 0..<40 where AccountServiceStub.requestCount(host: host) == 1 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(AccountServiceStub.requestCount(host: host) == 1, """
            a second enrollment started while the first was still running
            """)

        AccountServiceStub.release(host: host)
        await first.value
        await second.value
        #expect(model.isEnrolling == false)
    }
}

/// Answers account-service requests by host, so concurrent tests never share a
/// script: `ackfalse-*` replies 200 {"ok":false}, `acktrue-*` 200 {"ok":true},
/// `mismatch-*` 409 with a key_mismatch code, and `hold-*` holds every request
/// until released, then fails it.
final class AccountServiceStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var held: [String: [AccountServiceStub]] = [:]
    nonisolated(unsafe) private static var released: Set<String> = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AccountServiceStub.self]
        return URLSession(configuration: configuration)
    }

    static func requestCount(host: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[host] ?? 0
    }

    static func release(host: String) {
        lock.lock()
        released.insert(host)
        let waiting = held.removeValue(forKey: host) ?? []
        lock.unlock()
        for request in waiting { request.reply(status: 500, body: #"{"message":"released"}"#) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.lock.lock()
        Self.counts[host, default: 0] += 1
        let hold = host.hasPrefix("hold-") && Self.released.contains(host) == false
        if hold { Self.held[host, default: []].append(self) }
        Self.lock.unlock()
        if hold { return }

        if host.hasPrefix("ackfalse-") {
            reply(status: 200, body: #"{"ok":false}"#)
        } else if host.hasPrefix("acktrue-") {
            reply(status: 200, body: #"{"ok":true}"#)
        } else if host.hasPrefix("mismatch-") {
            reply(status: 409, body: #"{"code":"key_mismatch","message":"seal key does not match the device record"}"#)
        } else {
            reply(status: 500, body: #"{"message":"unscripted"}"#)
        }
    }

    override func stopLoading() {}

    private func reply(status: Int, body: String) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
