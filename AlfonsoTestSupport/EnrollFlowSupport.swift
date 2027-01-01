import CryptoKit
import Foundation
import Security
import Testing
@testable import Alfonso
import SubcFed

/// The account service's recorded joining-device replies, copied from
/// cortexkit-cloud's `test-vectors/device-approval-server/enroll-flow.json`
/// (see `Fixtures/enroll-flow-v1/PROVENANCE.md`) and read from their source
/// path.
enum EnrollFlowSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("enroll-flow-v1")
    static let file = folder.appendingPathComponent("enroll-flow.json")

    struct Case {
        let name: String
        let method: String
        let path: String
        let authorization: String?
        let requestBody: String?
        let status: Int
        let headers: [String: String]
        let body: Data

        var bearer: String? {
            authorization.map { String($0.dropFirst("Bearer ".count)) }
        }

        var object: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        }
    }

    struct Device {
        let name: String
        let ed25519Seed: Data
        let ed25519PublicHex: String
        let x25519Private: Data
        let x25519PublicHex: String

        func keyStore() throws -> FedMemoryPrivateKeyStore {
            try FedMemoryPrivateKeyStore(noisePrivateKey: x25519Private, companionSigningPrivateKey: ed25519Seed)
        }
    }

    static func root() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    /// The samples' fixed clock.
    static func clock() throws -> Date {
        let ms = try #require(try root()["clock_ms"] as? NSNumber).int64Value
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1_000)
    }

    static func `case`(_ name: String) throws -> Case {
        let cases = try #require(try root()["cases"] as? [[String: Any]])
        let entry = try #require(cases.first { $0["name"] as? String == name }, "no sample named \(name)")
        let request = try #require(entry["request"] as? [String: Any])
        let reply = try #require(entry["reply"] as? [String: Any])
        return Case(
            name: name,
            method: try #require(request["method"] as? String),
            path: try #require(request["path"] as? String),
            authorization: request["authorization"] as? String,
            requestBody: request["body"] as? String,
            status: try #require(reply["status"] as? Int),
            headers: reply["headers"] as? [String: String] ?? [:],
            body: Data(try #require(reply["body"] as? String).utf8))
    }

    static func device(_ key: String) throws -> Device {
        let devices = try #require(try root()["devices"] as? [String: [String: Any]])
        let device = try #require(devices[key], "no sample device \(key)")
        func hex(_ field: String) throws -> Data {
            let text = try #require(device[field] as? String)
            return try #require(HexEncoding.decode(text))
        }
        return Device(
            name: try #require(device["name"] as? String),
            ed25519Seed: try hex("ed25519_seed_hex"),
            ed25519PublicHex: try #require(device["ed25519_pubkey_hex"] as? String),
            x25519Private: try hex("x25519_private_hex"),
            x25519PublicHex: try #require(device["x25519_pubkey_hex"] as? String))
    }

    /// An account token naming `account`, shaped as the client reads one. The
    /// samples' own bearer is the harness's `fake:<account>`, which isn't a JWT.
    static func accountJWT(_ account: String) -> String {
        func encode(_ text: String) -> String {
            Data(text.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return encode(#"{"alg":"none"}"#) + "." + encode(#"{"sub":"\#(account)","account_id":"\#(account)"}"#) + ".sig"
    }

    /// The account a case's `fake:<account>` bearer names.
    static func account(of sample: Case) throws -> String {
        try #require(sample.bearer.flatMap { $0.hasPrefix("fake:") ? String($0.dropFirst(5)) : nil })
    }
}

extension EnrollFlowSamples.Case {
    func replying(with body: Data, status: Int = 200) -> Self {
        Self(name: name, method: method, path: path, authorization: authorization,
             requestBody: requestBody, status: status, headers: headers, body: body)
    }

    static var emailStart: Self {
        Self(name: "email start", method: "POST", path: "/v1/login/email/start", authorization: nil,
             requestBody: nil, status: 200, headers: [:],
             body: Data(#"{"login_handle":"fixture-handle","status":"sent"}"#.utf8))
    }

    static func undeliverableEmail(status: Int = 422) -> Self {
        emailStart.replying(with: Data(#"{"error":"email_undeliverable"}"#.utf8), status: status)
    }

    static func emailVerify(jwt: String) -> Self {
        Self(name: "email verify", method: "POST", path: "/v1/login/verify", authorization: nil,
             requestBody: nil, status: 200, headers: [:],
             body: Data(#"{"status":"complete","account_jwt":"\#(jwt)","signin_context":"test-context"}"#.utf8))
    }
}

/// Serves the recorded replies, in order, for one host, and records what the
/// phone sent. Each test uses its own host, so tests never share a script. A
/// request that doesn't match the next recorded method and path is answered
/// with a 599 and kept as unscripted.
final class EnrollFlowStub: URLProtocol, @unchecked Sendable {
    struct Sent: Equatable {
        let method: String
        let path: String
        let authorization: String?
        let stepUp: String?
        let body: Data?
        /// The service answers some routes with a page for a browser, unless the request asks for JSON.
        var accept: String? = "application/json"

        var bodyObject: [String: Any] {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var scripts: [String: [EnrollFlowSamples.Case]] = [:]
    nonisolated(unsafe) private static var sentByHost: [String: [Sent]] = [:]
    nonisolated(unsafe) private static var unscriptedByHost: [String: [String]] = [:]
    nonisolated(unsafe) private static var featuresByHost: [String: [String?]] = [:]
    nonisolated(unsafe) private static var holdPathByHost: [String: String] = [:]
    nonisolated(unsafe) private static var heldReplyByHost: [String: () -> Void] = [:]
    nonisolated(unsafe) private static var failureByHost: [String: (path: String, code: URLError.Code)] = [:]

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EnrollFlowStub.self]
        return URLSession(configuration: configuration)
    }

    static func newHost() -> String { "enroll-flow-\(UUID().uuidString.lowercased()).invalid" }

    static func script(_ host: String, _ cases: [EnrollFlowSamples.Case]) {
        lock.withLock { scripts[host, default: []] += cases }
    }

    static func sent(_ host: String) -> [Sent] { lock.withLock { sentByHost[host] ?? [] } }
    /// What each request said that the app can do.
    static func deviceFeatures(_ host: String) -> [String?] { lock.withLock { featuresByHost[host] ?? [] } }
    static func unscripted(_ host: String) -> [String] { lock.withLock { unscriptedByHost[host] ?? [] } }
    static func remaining(_ host: String) -> Int { lock.withLock { scripts[host]?.count ?? 0 } }

    /// The next call of `path` gets no reply but this network error.
    static func failNextCall(_ host: String, path: String, with code: URLError.Code) {
        lock.withLock { failureByHost[host] = (path, code) }
    }
    static func holdNextReply(_ host: String, path: String) { lock.withLock { holdPathByHost[host] = path } }
    static func hasHeldReply(_ host: String) -> Bool { lock.withLock { heldReplyByHost[host] != nil } }
    static func releaseReply(_ host: String) {
        let reply = lock.withLock { heldReplyByHost.removeValue(forKey: host) }
        reply?()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let sent = Sent(method: method, path: path, authorization: request.value(forHTTPHeaderField: "Authorization"),
                        stepUp: request.value(forHTTPHeaderField: "CK-Step-Up"), body: Self.body(of: request),
                        accept: request.value(forHTTPHeaderField: "Accept"))
        let failure: URLError.Code? = Self.lock.withLock {
            Self.featuresByHost[host, default: []].append(request.value(forHTTPHeaderField: "CK-Device-Features"))
            guard let failure = Self.failureByHost[host], failure.path == path else { return nil }
            Self.failureByHost.removeValue(forKey: host)
            Self.sentByHost[host, default: []].append(sent)
            return failure.code
        }
        if let failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let next: EnrollFlowSamples.Case? = Self.lock.withLock {
            Self.sentByHost[host, default: []].append(sent)
            guard let first = Self.scripts[host]?.first, first.method == method, first.path == path else {
                Self.unscriptedByHost[host, default: []].append("\(method) \(path)")
                return nil
            }
            Self.scripts[host]?.removeFirst()
            return first
        }
        guard let next else {
            return reply(status: 599, headers: ["content-type": "application/json"], body: Data(#"{"error":"unscripted"}"#.utf8))
        }
        // Like the service, which adds the certificate only when it's asked for.
        let isProof = request.value(forHTTPHeaderField: FedAccountKeyCheck.requestHeaderField) == FedAccountKeyCheck.requestHeaderValue
        let body = isProof ? AccountKeyProof.TestKeys.certified(next.body, authorization: sent.authorization) : next.body
        let deliver = { [self] in reply(status: next.status, headers: next.headers, body: body) }
        let held = Self.lock.withLock {
            guard Self.holdPathByHost[host] == path else { return false }
            Self.holdPathByHost.removeValue(forKey: host)
            Self.heldReplyByHost[host] = deliver
            return true
        }
        if !held { deliver() }
    }

    override func stopLoading() {}

    private func reply(status: Int, headers: [String: String], body: Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// A clock a test moves by hand.
@MainActor
final class EnrollFlowClock {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// Device tokens a completion stored, in order.
final class TokenCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String] = []
    var stored: [String] { lock.withLock { tokens } }
    func store(_ token: String) { lock.withLock { tokens.append(token) } }
}

/// A pending pair and sealing slots backed by memory, with faults at individual
/// storage operations. Enrollment still uses the real storage and key code.
final class EnrollmentHandoverStore: KeychainCalls, @unchecked Sendable {
    enum Event: Equatable {
        case writeFile, deleteFile, writePendingToken, deletePendingToken
        case addSlot, recordKey, keepOldKey, deleteSlot
        case persistCredential, credentialChanged, completed, route
    }

    struct State {
        var file: Data?
        var pendingToken: Data?
        var credential: String?
        var keys: [String: Data] = [:]
        var locked = false
        var refuseNextSealingRead = false
        var failure: Event?
        var events: [Event] = []
    }

    private let lock = NSLock()
    private var state = State()
    var snapshot: State { lock.withLock { state } }
    func edit(_ body: (inout State) -> Void) { lock.withLock { body(&state) } }
    func note(_ event: Event) { edit { $0.events.append(event) } }

    var keys: PushSealingKey {
        PushSealingKey(service: "scripted-sealing", account: "sealing", accessGroup: nil, calls: self)
    }

    var storage: PendingEnrollmentStorage {
        let access = PendingEnrollmentFile.Access(read: { _ in
            let current = self.snapshot
            if current.locked { throw CocoaError(.fileReadNoPermission) }
            guard let file = current.file else { throw CocoaError(.fileReadNoSuchFile) }
            return file
        }, write: { _, file in
            try self.withState { state in
                state.events.append(.writeFile)
                if state.failure == .writeFile { throw CocoaError(.fileWriteNoPermission) }
                state.file = file
            }
        }, remove: { _ in
            try self.withState { state in
                state.events.append(.deleteFile)
                if state.locked || state.failure == .deleteFile { throw CocoaError(.fileWriteNoPermission) }
                guard state.file != nil else { throw CocoaError(.fileNoSuchFile) }
                state.file = nil
            }
        })
        return PendingEnrollmentStorage(file: .init(url: URL(fileURLWithPath: "/scripted-enrollment.json"), access: access),
                                        tokens: .init(account: "scripted-enrollment", keychain: .init(calls: self)))
    }

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        try lock.withLock { try body(&state) }
    }

    func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        let service = query[kSecAttrService as String] as? String
        return withState { state in
            if service == AppPrivateKeychain.markerService { return (errSecSuccess, Data([1])) }
            let bytes: Data?
            if service == AppPrivateKeychain.bearerService {
                if state.locked { return (errSecInteractionNotAllowed, nil) }
                bytes = state.pendingToken
            } else {
                if state.refuseNextSealingRead {
                    state.refuseNextSealingRead = false
                    return (errSecInteractionNotAllowed, nil)
                }
                bytes = (query[kSecAttrAccount as String] as? String).flatMap { state.keys[$0] }
            }
            return bytes.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
        }
    }

    func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) {
        guard query[kSecAttrService as String] as? String == "scripted-sealing" else { return (errSecItemNotFound, []) }
        let accounts = snapshot.keys.keys.sorted()
        return accounts.isEmpty ? (errSecItemNotFound, []) : (errSecSuccess, accounts)
    }

    func add(_ attributes: [String: Any]) -> OSStatus { write(attributes, data: attributes, adding: true) }
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus { write(query, data: changes, adding: false) }

    private func write(_ query: [String: Any], data: [String: Any], adding: Bool) -> OSStatus {
        withState { state in
            guard let key = query[kSecAttrAccount as String] as? String,
                  let bytes = data[kSecValueData as String] as? Data else { return errSecParam }
            if query[kSecAttrService as String] as? String == AppPrivateKeychain.bearerService {
                if !adding, state.pendingToken == nil { return errSecItemNotFound }
                state.events.append(.writePendingToken)
                if state.failure == .writePendingToken { return errSecInteractionNotAllowed }
                state.pendingToken = bytes
            } else {
                if !adding, state.keys[key] == nil { return errSecItemNotFound }
                let earlier = key.hasPrefix("sealing.earlier.")
                let event: Event = key.hasSuffix(".enrolled") ? .recordKey : earlier ? .keepOldKey : .addSlot
                state.events.append(event)
                if state.failure == event { return errSecInteractionNotAllowed }
                if adding, earlier, state.keys[key] != nil { return errSecDuplicateItem }
                state.keys[key] = bytes
            }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        withState { state in
            if query[kSecAttrService as String] as? String == AppPrivateKeychain.bearerService {
                state.events.append(.deletePendingToken)
                if state.locked || state.failure == .deletePendingToken { return errSecInteractionNotAllowed }
                state.pendingToken = nil
            } else if let key = query[kSecAttrAccount as String] as? String {
                state.events.append(.deleteSlot)
                if state.failure == .deleteSlot { return errSecInteractionNotAllowed }
                state.keys[key] = nil
            }
            return errSecSuccess
        }
    }
}

enum EnrollFlowHarness {
    /// A client that talks to the stub on `host` and enrolls with `device`'s keys.
    static func client(host: String, device: EnrollFlowSamples.Device) throws -> AccountClient {
        var client = AccountClient(preferences: SharedPreferences.injected ?? testPreferences())
        client.deletionGate = AccountDeletionGate(defaults: client.preferences.legacy)
        client.installedDeviceBearer = { nil }
        client.accountBaseURL = URL(string: "https://\(host)")!
        client.rendezvousBaseURL = URL(string: "https://\(host)")!
        client.session = EnrollFlowStub.session()
        client.keyProof = .testing(client.preferences)
        client.deviceKeyStore = try device.keyStore()
        return client
    }

    /// Storage in a fresh folder and a Keychain item of its own.
    static func storage() -> PendingEnrollmentStorage {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("enroll-flow-\(UUID().uuidString)", isDirectory: true)
        return PendingEnrollmentStorage(
            file: PendingEnrollmentFile(url: folder.appendingPathComponent("pending-enrollment.json")),
            tokens: EnrollmentTokenStore(account: "enroll-flow-test-\(UUID().uuidString)"))
    }

    /// The notification key the client registers; the stub doesn't read it.
    static let pushSealKeyHex = String(repeating: "5a", count: 32)

    /// Enrolls through the real client with the recorded challenge and
    /// enroll replies.
    static func enroll(
        challenge: String, enroll: String, device: String, named name: String? = nil, storage: PendingEnrollmentStorage,
        host: String, clock: Date, persistToken: @escaping @Sendable (String) throws -> Void = { _ in }
    ) async throws -> AccountClient.EnrollResult {
        let challengeCase = try EnrollFlowSamples.case(challenge)
        EnrollFlowStub.script(host, [challengeCase, try EnrollFlowSamples.case(enroll)])
        let sample = try EnrollFlowSamples.device(device)
        let client = try client(host: host, device: sample)
        return try await client.enroll(
            accountJWT: EnrollFlowSamples.accountJWT(try EnrollFlowSamples.account(of: challengeCase)),
            deviceName: name ?? sample.name,
            pushSealPublicKeyHex: pushSealKeyHex,
            persistToken: persistToken,
            persistPending: { try storage.save($0, token: $1) },
            now: { clock })
    }

    /// The wait for a saved request, completing through
    /// `AccountClient.completeCollected` with the token captured.
    @MainActor
    static func model(
        record: PendingEnrollment, storage: PendingEnrollmentStorage, host: String, device: String,
        clock: EnrollFlowClock, captured: TokenCapture
    ) throws -> JoiningApprovalModel {
        let sample = try EnrollFlowSamples.device(device)
        let client = try client(host: host, device: sample)
        let calls = JoiningEnrollmentCalls(transport: client, keyStore: try sample.keyStore())
        let baseline = try client.enrollmentIdentityBaseline(protectedDataAvailable: true)
        let requirement = try baseline.requirement(expectedAccount: record.expectedAccountID)
        return try JoiningApprovalModel(
            record: record, storage: storage, calls: calls, now: { clock.now },
            preferences: client.preferences,
            checkIdentity: { try client.checkEnrollmentIdentity(baseline, protectedDataAvailable: true) },
            trust: { client.collectTrust() },
            complete: { body in
                _ = try AccountClient.completeCollected(body, identity: requirement, preferences: client.preferences,
                                                         protectedDataAvailable: true, persistToken: { captured.store($0) })
            })
    }

    static func testPreferences() -> SharedPreferences {
        SharedPreferences(shared: nil, legacy: UserDefaults(suiteName: "enrollment-tests-\(UUID())")!)
    }

    /// Gives every client in `body` the same initially empty settings store.
    @MainActor
    static func withoutPins(_ body: () async throws -> Void) async rethrows {
        let preferences = testPreferences()
        defer { preferences.forget(FedSettings.defaultsKey) }
        try await SharedPreferences.$injected.withValue(preferences, operation: body)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
