import CryptoKit
import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

/// Callosum's `config-consent-v3` samples and Cingulate's config plan
/// samples, read from their source paths.
enum ConfigConsentSamples {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let consent = fixtures.appendingPathComponent("config-consent-v3")
    static let displayConsent = fixtures.appendingPathComponent("config-consent-v5")
    static let keyStatus = fixtures.appendingPathComponent("config-consent-v6.1")
    static let plan = fixtures.appendingPathComponent("config-plan-v2")
    static let localPlan = fixtures.appendingPathComponent("config-plan-local-v1.1")

    static func json(_ folder: URL, _ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))) as? [String: Any])
    }

    static func statements() throws -> [String: Any] { try json(consent, "statements.json") }
    static func filings(_ folder: URL = consent) throws -> [String: [String: Any]] {
        let cases = try #require(json(folder, "filings.json")["cases"] as? [[String: Any]])
        return try Dictionary(uniqueKeysWithValues: cases.map {
            (try #require($0["name"] as? String), try #require($0["params"] as? [String: Any]))
        })
    }

    /// A production filing's plan in the envelope Cingulate serves to the phone.
    static func filingCard(_ name: String, in folder: URL = consent) throws -> [String: Any] {
        var card = try self.card("phone-get")
        card["configPlan"] = try #require(filings(folder)[name]?["config_plan"])
        return card
    }
    static func keyCases() throws -> [String: [String: Any]] {
        let cases = try #require(json(consent, "key-operations.json")["cases"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: cases.map { ($0["name"] as! String, $0) })
    }

    /// The fixed, publicly known test key the statement samples are signed with.
    static func testKeySeed() throws -> Data {
        let key = try #require(statements()["test_key"] as? [String: Any])
        return try #require(Hex.data(key["private_scalar_hex"] as? String ?? "", length: 64))
    }

    /// A Cingulate sample's `result`, edited.
    static func card(_ name: String, edit: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        let reply = try #require(json(plan, name + ".json")["reply"] as? [String: Any])
        var card = try #require(reply["result"] as? [String: Any])
        edit(&card)
        return card
    }

    /// The sample card with no `other_sections`: a plan the phone can show in
    /// full.
    static func typedCard(edit: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        try card("phone-get") { card in
            var plan = card["configPlan"] as! [String: Any]
            plan["other_sections"] = nil
            card["configPlan"] = plan
            edit(&card)
        }
    }

    struct Unreadable: Error {}

    /// Unpadded base64url text decoded, or a test failure.
    static func bytes(_ text: Any?) throws -> Data {
        guard let text = text as? String, let bytes = Base64URL.decode(text) else { throw Unreadable() }
        return bytes
    }

    /// A section sample's card as the phone reads it back.
    static func phoneCard(_ name: String) throws -> [String: Any] {
        try #require(json(plan, name + ".json")["phone"] as? [String: Any])
    }

    static func envelope(_ result: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: ["result": result])
    }

    /// A reply as Connected Devices sends one for an operation it serves
    /// itself: the bare object, with no `result` envelope.
    static func bare(_ reply: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: reply)
    }
}

/// A computer serving scripted replies to Callosum's and Cingulate's
/// operations, and keeping every request's params.
actor ConfigConsentClient: ManagementClient, ConfigConsentSessions, GrantBatchSessionSnapshot {
    /// The sample computer's pinned key, as a paired computer's id is.
    static let sampleComputer = String(repeating: "01", count: 32)
    nonisolated let computerID: String?
    nonisolated let sessionsInstalled: AsyncStream<Void>
    nonisolated let sessionsEnded: AsyncStream<Void>
    nonisolated let catalogsChanged: AsyncStream<Void>
    private let installed: AsyncStream<Void>.Continuation
    private let ended: AsyncStream<Void>.Continuation
    private let catalog: AsyncStream<Void>.Continuation
    enum Reply { case body(Data), refusal(String), refusalFor(String, reason: String), lost, timedOut }
    /// The live session's number; nil when no session is live.
    private let session = Synchronization.Mutex<UInt64?>(1)
    init(computerID: String = ConfigConsentClient.sampleComputer) {
        self.computerID = computerID
        (sessionsInstalled, installed) = AsyncStream.makeStream()
        (sessionsEnded, ended) = AsyncStream.makeStream()
        (catalogsChanged, catalog) = AsyncStream.makeStream()
    }
    func installSession() { installed.yield() }
    func changeCatalog() { catalog.yield() }
    func reportEnded() { ended.yield() }
    func finishEvents() { installed.finish(); ended.finish(); catalog.finish() }
    private(set) var availabilityChecks = 0
    private var beforeNextSessionRead: (@MainActor @Sendable () -> Void)?
    func onNextSessionRead(_ action: @escaping @MainActor @Sendable () -> Void) {
        beforeNextSessionRead = action
    }
    func liveSessionSerial() async -> UInt64? {
        let action = beforeNextSessionRead
        beforeNextSessionRead = nil
        await action?()
        return presenceSessionSerial()
    }
    nonisolated func presenceSessionSerial() -> UInt64? { session.withLock { $0 } }
    func setSession(_ value: UInt64?) { publishSession(value) }
    nonisolated func publishSession(_ value: UInt64?) { session.withLock { $0 = value } }
    private var replies: [String: [Reply]] = [:]
    private var recorded: [String: Data] = [:]
    private(set) var requests: [(method: String, params: [String: any Sendable])] = []
    var offersConsentKeys = true
    private var notOffered: Set<String> = []
    private var beforeReply: [String: @MainActor @Sendable () async -> Void] = [:]

    func setNotOffered(_ methods: [FedOperation]) { notOffered = Set(methods.map(\.rawValue)) }
    /// Runs once, after the next request for `method` arrived and before it's answered.
    func onNextRequest(_ method: FedOperation, _ action: @escaping @MainActor @Sendable () async -> Void) {
        beforeReply[method.rawValue] = action
    }
    private static func refusal(_ code: String, reason: String) -> FedFailure {
        .moduleError(code: code, message: "network wording", detail: .object(["reason": .string(reason)]))
    }

    func script(_ method: FedOperation, _ reply: Reply) { replies[method.rawValue, default: []].append(reply) }
    /// The outcome the transport records for a lost mutation.
    func record(effect: String, _ body: Data) { recorded[effect] = body }
    func setOffersConsentKeys(_ value: Bool) { offersConsentKeys = value }

    func calls(_ method: FedOperation) -> [[String: any Sendable]] {
        requests.filter { $0.method == method.rawValue }.map(\.params)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        availabilityChecks += 1
        if notOffered.contains(method) { return false }
        return method == FedOperation.consentKeyStatus.rawValue ? offersConsentKeys : true
    }

    private func next(_ method: String, _ params: [String: any Sendable]) throws -> Reply {
        requests.append((method, params))
        guard replies[method]?.isEmpty == false else { throw URLError(.notConnectedToInternet) }
        return replies[method]!.removeFirst()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let source = FedManagementClient.moduleSource(for: method)
        let reply = try next(method, params)
        await beforeReply.removeValue(forKey: method)?()
        switch reply {
        case let .refusalFor(code, reason): throw source.attributing(Self.refusal(code, reason: reason))
        case let .body(body): return try FedManagementClient.decodeReply(body: body, method: method, source: source)
        case let .refusal(code): throw source.attributing(FedFailure.moduleError(code: code, message: "network wording"))
        case .lost: throw URLError(.networkConnectionLost)
        case .timedOut: throw URLError(.timedOut)
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let effect = "effect-\(requests.count)"
        let source = FedManagementClient.moduleSource(for: method)
        let reply = try next(method, params)
        await beforeReply.removeValue(forKey: method)?()
        switch reply {
        case let .refusalFor(code, reason):
            throw ManagementTrackedCallError(effect: effect, underlying: source.attributing(Self.refusal(code, reason: reason)))
        case let .body(body):
            return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: body, method: method, source: source), effect: effect)
        case let .refusal(code):
            throw ManagementTrackedCallError(effect: effect,
                underlying: source.attributing(FedFailure.moduleError(code: code, message: "network wording")))
        case .lost:
            throw ManagementTrackedCallError(effect: effect, underlying: URLError(.networkConnectionLost))
        case .timedOut:
            throw ManagementTrackedCallError(effect: effect, underlying: URLError(.timedOut))
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        guard let body = recorded[effect] else { throw FedSettledOutcomeError.unknownEffect }
        return try FedManagementClient.decodeReply(body: body, method: method,
            source: FedManagementClient.moduleSource(for: method))
    }
}

/// Params compared as JSON values, so key order doesn't matter but every
/// member and value does.
func sameJSON(_ lhs: Any, _ rhs: Any) -> Bool {
    let options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
    guard let left = try? JSONSerialization.data(withJSONObject: lhs, options: options),
          let right = try? JSONSerialization.data(withJSONObject: rhs, options: options) else { return false }
    return left == right
}

struct ConfigConsentStatementTests {
    @Test func keyOperationPayloadsAreUnchangedFromV2() throws {
        let previous = ConfigConsentSamples.fixtures.appendingPathComponent("config-consent-v2")
        var old = try ConfigConsentSamples.json(previous, "key-operations.json")
        var current = try ConfigConsentSamples.json(ConfigConsentSamples.consent, "key-operations.json")
        #expect(old.removeValue(forKey: "version") as? Int == 2)
        #expect(current.removeValue(forKey: "version") as? Int == 3)
        #expect(sameJSON(old, current))
    }

    @Test func samplesMatchTheVerifiedManifest() throws {
        let manifest = try Data(contentsOf: ConfigConsentSamples.consent.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: manifest)))
            == "139c022cd61dab9bb931ad75193b09d8559fc01f97b2ef232c02291a89553272")
        let rows = try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline)
        #expect(rows.count == 4)
        for row in rows {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            let bytes = try Data(contentsOf: ConfigConsentSamples.consent.appendingPathComponent(String(try #require(parts.last))))
            #expect(Hex.lowercase(Data(SHA256.hash(data: bytes))) == String(parts[0]))
        }
    }

    @Test func theSamplePhoneFingerprintFollowsThePhonesOwnRule() throws {
        let phone = try #require(ConfigConsentSamples.statements()["phone"] as? [String: String])
        let hex = try #require(phone["static_key_hex"])
        let key = try #require(Hex.data(hex, length: 64))
        #expect(FedManagementClient.localDiscoveryFingerprint(key) == phone["device_fingerprint"])
    }
}

@MainActor
struct ConfigConsentKeyTests {
    static let computer = ConfigConsentClient.sampleComputer
    /// The sample phone's fingerprint.
    static let phone = "75877bb41d393b5fb8455ce60ecd8dda"

    /// A store whose software keys are checked the way the enclave's are:
    /// the public key is worked out again from the stored key bytes.
    static func keyStore(_ maker: SoftwareApprovalKeyMaker,
                         keychain: InMemorySecretKeychain = InMemorySecretKeychain()) -> ConfigConsentKeyStore {
        ConfigConsentKeyStore(
            keychain: keychain, maker: maker,
            derivePublicKey: { try? SecretSoftwareSigner(seed: $0).publicKeyX963() },
            deleteStored: { keychain.remove(service: ConfigConsentKeyStore.service, account: ConfigConsentKeyStore.account) },
            deleteTapKey: {})
    }

    static func registry(enabled: Bool = true, phone: String? = ConfigConsentKeyTests.phone,
                         keychain: InMemorySecretKeychain = InMemorySecretKeychain())
        throws -> (ConfigConsentKeyRegistry, SoftwareApprovalKeyMaker) {
        let maker = SoftwareApprovalKeyMaker(seed: try ConfigConsentSamples.testKeySeed())
        return (ConfigConsentKeyRegistry(keys: keyStore(maker, keychain: keychain), enabled: enabled,
                                         phoneFingerprint: { phone }), maker)
    }

    static func reply(_ name: String) throws -> ConfigConsentClient.Reply {
        .body(ConfigConsentSamples.bare(try #require(ConfigConsentSamples.keyCases()[name]?["reply"])))
    }

    static func request(_ name: String) throws -> [String: Any] {
        let request = try #require(ConfigConsentSamples.keyCases()[name]?["request"] as? [String: Any])
        return try #require(request["params"] as? [String: Any])
    }

    static func facts(_ name: String) throws -> ConfigConsentComputerFacts {
        let reply = try #require(ConfigConsentSamples.keyCases()[name]?["reply"] as? [String: String])
        return ConfigConsentComputerFacts(computer: reply["computer"]!, deviceFingerprint: reply["device_fingerprint"]!,
                                          pairingID: reply["pairing_id"]!)
    }

    @Test func everyKeyReplyReadsThroughTheProductionDecoder() throws {
        let cases = try ConfigConsentSamples.keyCases()
        #expect(cases.count == 8)
        for (name, sample) in cases {
            let reply = try #require(sample["reply"] as? [String: String])
            let request = try #require(sample["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            #expect([FedOperation.consentKeyStatus.rawValue, FedOperation.consentKeyRegister.rawValue].contains(method))
            let body = try FedManagementClient.decodeReply(body: ConfigConsentSamples.bare(reply), method: method)
            let read = try #require(ConfigConsentKeyReply(data: body), "\(name)")
            #expect(read.facts == (try Self.facts(name)))
            #expect(read.state == reply["state"])
            #expect(read.keyFingerprint == reply["fingerprint"])
        }
        var extra = try #require(cases["status_registered"]?["reply"] as? [String: String])
        extra["note"] = "x"
        #expect(ConfigConsentKeyReply(data: try JSONSerialization.data(withJSONObject: extra)) == nil)
        var upper = try #require(cases["status_none"]?["reply"] as? [String: String])
        upper["device_fingerprint"] = upper["device_fingerprint"]!.uppercased()
        #expect(ConfigConsentKeyReply(data: try JSONSerialization.data(withJSONObject: upper)) == nil)
        var missing = try #require(cases["status_registered"]?["reply"] as? [String: String])
        missing["fingerprint"] = nil
        #expect(ConfigConsentKeyReply(data: try JSONSerialization.data(withJSONObject: missing)) == nil)
    }

    @Test func theOperationsGoToCallosumExactlyAsBuilt() {
        for operation in [FedOperation.consentKeyStatus, .consentKeyRegister] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "callosum")
            #expect(FedManagementClient.identityFreeOperations.contains(operation.rawValue))
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
        }
    }

    @Test func aPhoneWithNoKeyRegistersItAndKeepsTheFacts() async throws {
        let (registry, maker) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await client.script(.consentKeyRegister, try Self.reply("register"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(maker.keysMade == 1)
        let status = await client.calls(.consentKeyStatus)
        let register = await client.calls(.consentKeyRegister)
        let statusSample = try Self.request("status_none"), registerSample = try Self.request("register")
        #expect(status.count == 1 && sameJSON(status.first ?? [:], statusSample))
        #expect(register.count == 1 && sameJSON(register.first ?? [:], registerSample))
        let registration = try #require(registry.registration(computerID: Self.computer))
        #expect(registration.facts == (try Self.facts("register")))
        #expect(registration.keyFingerprint == "d12fb2a6953f71ca1db2bb3853709e1afa1835b83c0dd113b64eeadeddeb4913")
        #expect(registry.signer(for: registration) != nil)
        #expect(maker.signatures == 0)
    }

    /// A registration that stops is silent on screen, so each attempt's
    /// outcome goes to the connection log the person can share, under the
    /// computer's name: where it stopped, and a code, never a key or a value.
    @Test func eachRegistrationOutcomeIsWrittenToTheConnectionLog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        func attempt(status: String, phone: String = Self.phone, refusal: SecretSigningKeyState? = nil) async throws {
            let maker = SoftwareApprovalKeyMaker(seed: try ConfigConsentSamples.testKeySeed())
            maker.refusal = refusal
            let registry = ConfigConsentKeyRegistry(keys: Self.keyStore(maker), enabled: true, phoneFingerprint: { phone },
                                                    log: log, computerName: { _ in "Studio" })
            let client = ConfigConsentClient()
            await client.script(.consentKeyStatus, try Self.reply(status))
            await client.script(.consentKeyRegister, try Self.reply("register"))
            await registry.sessionReady(computerID: Self.computer, client: client)
        }
        try await attempt(status: "status_none")
        try await attempt(status: "status_none", phone: String(repeating: "0", count: 32))
        try await attempt(status: "status_none", refusal: .sealedStorageUnavailable)

        let text = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        let rows = try text.split(separator: "\n").compactMap { line in
            try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }.filter { $0["event"] as? String == "approvalKey" }.compactMap { $0["fields"] as? [String: Any] }
        try #require(rows.count == 3)
        #expect(NSDictionary(dictionary: rows[0]) == ["computer": "Studio", "step": "registered"] as NSDictionary)
        #expect(NSDictionary(dictionary: rows[1]) == ["computer": "Studio", "step": "otherPhone"] as NSDictionary)
        #expect(NSDictionary(dictionary: rows[2])
            == ["computer": "Studio", "step": "keyUnavailable", "reason": "sealedStorage"] as NSDictionary)
    }

    /// A status the phone can't use is logged with the check it fails, or the
    /// refusal's code, not reply contents, so the local log says why the key
    /// wasn't registered. Nothing is registered after either.
    @Test func anUnusableStatusIsLoggedWithTheCheckItFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let maker = SoftwareApprovalKeyMaker(seed: try ConfigConsentSamples.testKeySeed())
        let phone = Self.phone
        let registry = ConfigConsentKeyRegistry(keys: Self.keyStore(maker), enabled: true, phoneFingerprint: { phone },
                                                log: log, computerName: { _ in "Studio" })
        let client = ConfigConsentClient()
        var extra = try #require(ConfigConsentSamples.keyCases()["status_none"]?["reply"] as? [String: String])
        extra["note"] = "x"
        await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(extra)))
        await registry.sessionReady(computerID: Self.computer, client: client)
        await client.script(.consentKeyStatus, .refusal("consent_key_unavailable"))
        await registry.sessionReady(computerID: Self.computer, client: client)

        let text = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        let rows = try text.split(separator: "\n").compactMap { line in
            try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }.filter { $0["event"] as? String == "approvalKey" }.compactMap { $0["fields"] as? [String: Any] }
        try #require(rows.count == 2)
        #expect(NSDictionary(dictionary: rows[0]) == ["computer": "Studio", "step": "statusUnreadable",
            "reason": "members computer,device_fingerprint,note,pairing_id,state"] as NSDictionary)
        #expect(NSDictionary(dictionary: rows[1]) == ["computer": "Studio", "step": "statusUnreadable",
            "reason": "refused consent_key_unavailable"] as NSDictionary)
        #expect(await client.calls(.consentKeyRegister).isEmpty)
        #expect(maker.keysMade == 0)
    }

    @Test func aLateConsentCatalogRegistersTheKey() async throws {
        let (registry, maker) = try Self.registry()
        let client = ConfigConsentClient()
        await client.setOffersConsentKeys(false)
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await client.script(.consentKeyRegister, try Self.reply("register"))
        let listener = Task { await registry.followSessions(computerID: Self.computer, client: client) }
        await client.installSession()
        let deadline = ContinuousClock.now + .seconds(30)
        while await client.availabilityChecks == 0, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await client.availabilityChecks == 1, "the install must first see no consent operations")
        #expect(await client.calls(.consentKeyStatus).isEmpty)
        #expect(maker.keysMade == 0)

        await client.setOffersConsentKeys(true)
        await client.changeCatalog()
        await client.finishEvents()
        await listener.value

        #expect(await client.calls(.consentKeyStatus).count == 1)
        #expect(await client.calls(.consentKeyRegister).count == 1)
        #expect(registry.registration(computerID: Self.computer)?.facts == (try Self.facts("register")))
    }

    @Test func aRegisteredKeyIsReadAndNotRegisteredAgain() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.calls(.consentKeyRegister).isEmpty)
        #expect(registry.registration(computerID: Self.computer)?.facts == (try Self.facts("status_registered")))
    }

    @Test func aRegisteredPhoneCanStillSignAfterReconnectingWithFleetStatus() async throws {
        let files = try ConfigConsentSamples.json(ConfigConsentSamples.keyStatus, "key-operations.json")
        let cases = try #require(files["cases"] as? [[String: Any]])
        let (registry, maker) = try Self.registry()
        let client = ConfigConsentClient()
        var pairedReads = Set<String>()
        try #require(cases.count == 13)
        for sample in cases {
            let name = try #require(sample["name"] as? String)
            let reply = try #require(sample["reply"] as? [String: Any])
            let request = try #require(sample["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            let data = try FedManagementClient.decodeReply(body: ConfigConsentSamples.bare(reply), method: method)
            let read = try #require(ConfigConsentKeyReply(data: data), "\(name)")
            #expect(read.keyFingerprint == reply["fingerprint"] as? String)
            guard ["status_registered", "status_reregistered"].contains(name) else { continue }
            pairedReads.insert(name)
            registry.sessionEnded(computerID: Self.computer)
            await client.script(.consentKeyStatus, .body(data))
            await registry.sessionReady(computerID: Self.computer, client: client)
            let registration = try #require(await registry.current(computerID: Self.computer, client: client))
            #expect(registration.facts == (try Self.facts(name)))
            #expect(registry.signer(for: registration) != nil)
        }
        #expect(pairedReads == ["status_registered", "status_reregistered"])
        #expect(await client.calls(.consentKeyRegister).isEmpty)
        #expect(maker.keysMade == 1)
        #expect(maker.signatures == 0)
    }

    @Test func onlyAConsistentPairOfFleetFieldsIsAcceptedOnRegisteredStatus() throws {
        let registered = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: Any])
        let none = try #require(ConfigConsentSamples.keyCases()["status_none"]?["reply"] as? [String: Any])
        func reads(_ original: [String: Any], _ fields: [String: Any]) -> Bool {
            ConfigConsentKeyReply(data: ConfigConsentSamples.bare(original.merging(fields) { _, rhs in rhs })) != nil
        }
        let fleet: [String: Any] = ["fleet_records": true, "fleet_since_ms": 100]
        #expect(reads(registered, fleet))
        #expect(!reads(none, fleet))
        #expect(!reads(registered, ["fleet_records": true]))
        #expect(!reads(registered, ["fleet_since_ms": 100]))
        #expect(!reads(registered, ["fleet_records": 1, "fleet_since_ms": 100]))
        #expect(!reads(registered, ["fleet_records": false, "fleet_since_ms": 100]))
        for bad in [NSNull(), false, -1, 1.5, "100"] as [Any] {
            #expect(!reads(registered, ["fleet_records": true, "fleet_since_ms": bad]))
        }
        #expect(!reads(registered, ["fleet_records": true, "fleet_since_ms": 100, "note": "x"]))
    }

    @Test(arguments: [true, false])
    func anEndNotificationOnlyClearsFactsFromAConnectionThatEnded(alreadyReconnected: Bool) async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.setSession(2)
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        let current = try #require(registry.registration(computerID: Self.computer))
        try #require(current.session == 2)
        if !alreadyReconnected { await client.setSession(nil) }
        // Install and end events have separate streams. An old end notification
        // may reach the listener after a new connection's read has completed.
        await client.reportEnded()
        await client.finishEvents()
        await registry.followSessions(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer) == (alreadyReconnected ? current : nil))
        #expect(await client.calls(.consentKeyStatus).count == 1)
        #expect(await client.calls(.consentKeyRegister).isEmpty)
    }

    @Test func aCatalogChangeKeepsAnExistingRegistrationWithoutCalls() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        let kept = try #require(registry.registration(computerID: Self.computer))
        let listener = Task { await registry.followSessions(computerID: Self.computer, client: client) }
        await client.changeCatalog()
        await client.finishEvents()
        await listener.value
        #expect(await client.calls(.consentKeyStatus).count == 1)
        #expect(await client.calls(.consentKeyRegister).isEmpty)
        #expect(registry.registration(computerID: Self.computer) == kept)
    }

    @Test func aReplacedClientsCatalogDoesNotRegister() async throws {
        let (registry, _) = try Self.registry()
        let old = ConfigConsentClient()
        await old.setOffersConsentKeys(false)
        let oldListener = Task { await registry.followSessions(computerID: Self.computer, client: old) }
        await old.installSession()
        let deadline = ContinuousClock.now + .seconds(30)
        while await old.availabilityChecks == 0, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await old.availabilityChecks == 1)
        oldListener.cancel()
        await oldListener.value
        registry.sessionEnded(computerID: Self.computer)

        let live = ConfigConsentClient()
        await live.script(.consentKeyStatus, try Self.reply("status_none"))
        await live.script(.consentKeyRegister, try Self.reply("register"))
        let listener = Task { await registry.followSessions(computerID: Self.computer, client: live) }
        await old.setOffersConsentKeys(true)
        await old.changeCatalog()
        await live.changeCatalog()
        await live.finishEvents()
        await listener.value
        #expect(await old.requests.isEmpty)
        #expect(await live.calls(.consentKeyStatus).count == 1)
        #expect(await live.calls(.consentKeyRegister).count == 1)
        #expect(registry.registration(computerID: Self.computer) != nil)
    }

    @Test func catalogChangesNeverRegisterWhenSigningIsDisabled() async throws {
        let (registry, maker) = try Self.registry(enabled: false)
        let client = ConfigConsentClient()
        let listener = Task { await registry.followSessions(computerID: Self.computer, client: client) }
        await client.installSession()
        await client.changeCatalog()
        await client.finishEvents()
        await listener.value
        #expect(await client.availabilityChecks == 0)
        #expect(await client.requests.isEmpty)
        #expect(maker.keysMade == 0)
    }

    @Test func anotherKeyOnTheComputerIsReplacedByThisPhonesKey() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        var other = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: String])
        other["fingerprint"] = try #require(ConfigConsentSamples.keyCases()["register_replacement"]?["reply"] as? [String: String])["fingerprint"]
        await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(other)))
        await client.script(.consentKeyRegister, try Self.reply("register_same_key"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.calls(.consentKeyRegister).count == 1)
        #expect(registry.registration(computerID: Self.computer) != nil)
    }

    @Test func aRePairIsReadOnTheNextSessionAndTheKeyRegisteredAgain() async throws {
        let (registry, maker) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer)?.facts.pairingID.hasSuffix(":1") == true)
        await client.script(.consentKeyStatus, try Self.reply("status_after_repair"))
        await client.script(.consentKeyRegister, try Self.reply("register_after_repair"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer)?.facts == (try Self.facts("register_after_repair")))
        let repairSample = try Self.request("register_after_repair")
        #expect(sameJSON(await client.calls(.consentKeyRegister).first ?? [:], repairSample))
        #expect(maker.keysMade == 1)
        // A session whose status read fails keeps nothing from the one before.
        await client.script(.consentKeyStatus, .lost)
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer) == nil)
    }

    @Test func aLostRegistrationReplySettlesByReadingTheStatusNeverByResending() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await client.script(.consentKeyRegister, .lost)
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.calls(.consentKeyRegister).count == 1)
        #expect(await client.calls(.consentKeyStatus).count == 2)
        #expect(registry.registration(computerID: Self.computer)?.facts == (try Self.facts("status_registered")))
    }

    @Test func aLostRegistrationReplyIsReadFromTheTransportsRecord() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await client.script(.consentKeyRegister, .lost)
        // The status read is the first request, so the registration's effect
        // id is `effect-1`.
        let recorded = try #require(ConfigConsentSamples.keyCases()["register"]?["reply"])
        await client.record(effect: "effect-1", ConfigConsentSamples.bare(recorded))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.calls(.consentKeyRegister).count == 1)
        #expect(await client.calls(.consentKeyStatus).count == 1)
        #expect(registry.registration(computerID: Self.computer)?.facts == (try Self.facts("register")))
    }

    @Test func aRefusedRegistrationKeepsNoFacts() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await client.script(.consentKeyRegister, .refusal("forbidden"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.calls(.consentKeyRegister).count == 1)
        #expect(registry.registration(computerID: Self.computer) == nil)
    }

    @Test func aComputerThatDoesntOfferTheStatusIsLeftAlone() async throws {
        let (registry, maker) = try Self.registry()
        let client = ConfigConsentClient()
        await client.setOffersConsentKeys(false)
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.requests.isEmpty)
        #expect(maker.keysMade == 0)
    }

    /// A reply naming another computer, or another phone, keeps nothing.
    @Test func factsNamingAnotherComputerOrPhoneAreNotKept() async throws {
        for edit in [("computer", String(repeating: "02", count: 32)), ("device_fingerprint", String(repeating: "ab", count: 16))] {
            let (registry, _) = try Self.registry()
            let client = ConfigConsentClient()
            var reply = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: String])
            reply[edit.0] = edit.1
            await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(reply)))
            await registry.sessionReady(computerID: Self.computer, client: client)
            #expect(registry.registration(computerID: Self.computer) == nil, "\(edit.0)")
            #expect(await client.calls(.consentKeyRegister).isEmpty, "\(edit.0)")
        }
        // A phone that can't read its own fingerprint keeps nothing either.
        let (registry, _) = try Self.registry(phone: nil)
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer) == nil)
    }

    /// Two paired computers: the second answers with the first one's facts.
    /// Only the first keeps them.
    @Test func aSecondComputerAnsweringWithTheFirstsFactsKeepsNothing() async throws {
        let (registry, _) = try Self.registry()
        let first = ConfigConsentClient()
        let second = ConfigConsentClient(computerID: String(repeating: "03", count: 32))
        await first.script(.consentKeyStatus, try Self.reply("status_registered"))
        await second.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: first)
        await registry.sessionReady(computerID: try #require(second.computerID), client: second)
        #expect(registry.registration(computerID: Self.computer)?.facts == (try Self.facts("status_registered")))
        #expect(registry.registration(computerID: second.computerID) == nil)
        #expect(await registry.current(computerID: second.computerID, client: second) == nil)
    }

    /// A registration belongs to the session it was read over: it is dropped
    /// when that session ends, and isn't current once another session is live.
    @Test func aRegistrationIsOnlyForItsOwnSession() async throws {
        let (registry, _) = try Self.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        let kept = try #require(registry.registration(computerID: Self.computer))
        #expect(kept.session == 1)
        #expect(await registry.current(computerID: Self.computer, client: client) == kept)
        await client.setSession(2)
        #expect(await registry.current(computerID: Self.computer, client: client) == nil)
        await client.setSession(1)
        registry.sessionEnded(computerID: Self.computer)
        #expect(registry.registration(computerID: Self.computer) == nil)
        // No live session: nothing is read or kept.
        await client.setSession(nil)
        await client.script(.consentKeyStatus, try Self.reply("status_registered"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer) == nil)
        // A new live session reads again and keeps what it read.
        await client.setSession(3)
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(registry.registration(computerID: Self.computer) != nil)
        registry.forgetAll()
        #expect(registry.registration(computerID: Self.computer) == nil)
    }

    /// The transport client numbers its sessions and forgets the live one on
    /// a teardown, which is how a disconnect, a network change, a new
    /// credential, new settings and unpairing all end it.
    @Test func theTransportEndsTheLiveSessionOnEveryTeardown() async throws {
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home"), account: FedSettings(),
            dialOverride: { try DisconnectDuringDialTests.makeSession() })
        #expect(await manager.liveSessionSerial() == nil)
        _ = try await manager.ensureClientForTesting()
        #expect(await manager.installedSessionsForTesting == 1)
        await manager.disconnect()
        #expect(await manager.liveSessionSerial() == nil)
        // A session ended, so the app hears of it.
        var ended = 0
        for await _ in manager.sessionsEnded {
            ended += 1
            break
        }
        #expect(ended == 1)
        _ = try await manager.ensureClientForTesting()
        #expect(await manager.installedSessionsForTesting == 2)
        await manager.networkPathDidChange()
        #expect(await manager.liveSessionSerial() == nil)
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "    func disconnect(initiator:"))
        let end = try #require(source.range(of: "\n    }", range: start.upperBound..<source.endIndex))
        #expect(source[start.upperBound..<end.lowerBound].contains("endLiveSession(cause: cause)"))
    }

    /// The app clears what it read when sessions end, and the session that
    /// re-enrollment installs runs the per-session reads too.
    @Test func endedAndReenrolledSessionsReachTheRegistry() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let environment = try String(contentsOf: root.appendingPathComponent("Alfonso/AppEnvironment.swift"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(environment.contains("ConfigConsentKeyRegistry.shared.followSessions(computerID: computerID, client: client)"))
        let registry = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/ConfigConsentKey.swift"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(registry.contains("for await _ in client.sessionsEnded { guard !Task.isCancelled else { break } await self.clearEndedSession(computerID: computerID, client: client) }"))
        #expect(environment.contains("for computer in computerClients { await computer.client.disconnect(initiator: pairingChanged ? .pairing : .settings, cause: pairingChanged ? .pairingChanged : .settingsChanged) } // Every session just ended,"))
        #expect(environment.contains("ConfigConsentKeyRegistry.shared.forgetAll()"))
        let client = try String(contentsOf: root.appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        let start = try #require(client.range(of: "func acknowledgeReenrollment("))
        let end = try #require(client.range(of: "\n    }", range: start.upperBound..<client.endIndex))
        #expect(client[start.upperBound..<end.lowerBound].contains("sessionInstalled.yield()"))
    }

    /// The key lives in an access group only the app holds, named on every
    /// query, and listed after the app's default and shared groups.
    @Test func theKeyIsKeptInAGroupOnlyTheAppHolds() throws {
        let query = ConfigConsentKeychain.baseQuery(service: "s", account: "a")
        #expect(query[kSecAttrAccessGroup as String] as? String == "5R5846NBPW.io.cortexkit.alfonso.consent")
        #expect(ConfigConsentKeychain.accessGroup == "5R5846NBPW.io.cortexkit.alfonso.consent")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/ConfigConsentKey.swift"), encoding: .utf8)
        #expect(source.contains("ConfigConsentKeyStore(keychain: keychain, maker: EnclaveApprovalKeyMaker(),")
            || source.contains("keychain: keychain, maker: EnclaveApprovalKeyMaker(),"))
        #expect(source.contains("let keychain = ConfigConsentKeychain()"))
        for name in ["read", "addIfAbsent", "delete"] {
            let start = try #require(source.range(of: "func \(name)("))
            let body = source[start.upperBound...].prefix(400)
            #expect(body.contains("Self.baseQuery("), "\(name) doesn't start from the group's query")
        }
        let project = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(project.contains("""
                    keychain-access-groups:
                      - 5R5846NBPW.io.cortexkit.alfonso
                      - 5R5846NBPW.io.cortexkit.alfonso.shared
                      - 5R5846NBPW.io.cortexkit.alfonso.consent

            """))
        #expect(project.components(separatedBy: "io.cortexkit.alfonso.consent").count == 2,
                "another target lists the consent group")
        for entitlements in ["AlfonsoShare/AlfonsoShare.entitlements",
                             "AlfonsoNotificationService/AlfonsoNotificationService.entitlements"] {
            let text = try String(contentsOf: root.appendingPathComponent(entitlements), encoding: .utf8)
            #expect(!text.contains("io.cortexkit.alfonso.consent"), "\(entitlements) holds the consent group")
        }
        let app = try String(contentsOf: root.appendingPathComponent("Alfonso/Alfonso.entitlements"), encoding: .utf8)
        #expect(app.contains("<string>5R5846NBPW.io.cortexkit.alfonso.consent</string>"))
    }

    /// A stored item whose public half isn't its key's is never registered:
    /// it is removed and a new key made, and the new key is the one sent.
    @Test func aStoredKeyWhosePublicHalfDoesntMatchIsNeverRegistered() async throws {
        let keychain = InMemorySecretKeychain()
        let foreign = try SecretSoftwareSigner(seed: Data(repeating: 0x33, count: 32)).publicKeyX963()
        _ = keychain.addIfAbsent(foreign + Data(repeating: 0x44, count: 32),
                                 service: ConfigConsentKeyStore.service, account: ConfigConsentKeyStore.account)
        let (registry, maker) = try Self.registry(keychain: keychain)
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await client.script(.consentKeyRegister, try Self.reply("register"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        let sent = try #require(await client.calls(.consentKeyRegister).first)
        #expect(sent["public_key"] as? String != Base64URL.encode(foreign))
        #expect(sameJSON(sent, try Self.request("register")))
        #expect(maker.keysMade == 1)
        #expect(registry.registration(computerID: Self.computer) != nil)
        // Loading never trusts the mismatched item either, even with a signer
        // that, like the enclave's, reports the stored public half as its own.
        let other = InMemorySecretKeychain()
        _ = other.addIfAbsent(foreign + Data(repeating: 0x44, count: 32),
                              service: ConfigConsentKeyStore.service, account: ConfigConsentKeyStore.account)
        let enclaveLike = ConfigConsentKeyStore(
            keychain: other, maker: StoredHalfKeyMaker(inner: maker),
            derivePublicKey: { try? SecretSoftwareSigner(seed: $0).publicKeyX963() }, deleteStored: {}, deleteTapKey: {})
        #expect(try enclaveLike.load() == nil)
        #expect(try Self.keyStore(maker, keychain: other).load() == nil)
    }

    /// Cingulate serves the filing module's dedup key beside the plan. Every
    /// phone read ignores that operator metadata, while the plan stays strict.
    @Test func aDedupKeyBesideThePlanChangesNothing() async throws {
        let folder = ConfigConsentSamples.localPlan
        let recording = try ConfigConsentSamples.json(folder, "dedup-key.json")
        let reads = try #require(recording["operator_reads"] as? [[String: Any]])
            .filter { $0["route"] as? String == "phone" }
        try #require(reads.map { $0["method"] as? String } == [
            FedOperation.consentListPending.rawValue, FedOperation.consentGet.rawValue,
            FedOperation.consentWatchPending.rawValue,
        ])
        let filing = try #require(recording["filing"] as? [String: Any])
        let filingParams = try #require(filing["params"] as? [String: Any])
        let dedupKey = try #require(filingParams["dedup_key"] as? String)
        var records: [ElicitationRecord] = []
        for read in reads {
            let method = try #require(read["method"] as? String)
            let params = try #require(read["params"] as? [String: Any])
            #expect(params["clientFeatures"] as? [String] == [ConfigPlanCard.feature])
            let rawCard: [String: Any]
            switch method {
            case FedOperation.consentListPending.rawValue:
                let reply = try #require(read["reply"] as? [String: Any])
                let data = try JSONSerialization.data(withJSONObject: reply)
                let listed = try await FlowCardStructureReplayClient(data).pendingConsents()
                #expect(listed.revision.hasSuffix(":config-plan"))
                let page = try #require(listed.page)
                #expect(page.unreadable.isEmpty)
                try #require(page.records.count == 1)
                records.append(try #require(page.records.first))
                let result = try #require(reply["result"] as? [String: Any])
                rawCard = try #require((result["records"] as? [[String: Any]])?.first)
            case FedOperation.consentGet.rawValue:
                let reply = try #require(read["reply"] as? [String: Any])
                let data = try JSONSerialization.data(withJSONObject: reply)
                records.append(try #require(try await FlowCardStructureReplayClient(data).elicitation(id: "el_1")))
                rawCard = try #require(reply["result"] as? [String: Any])
            case FedOperation.consentWatchPending.rawValue:
                let item = try #require(read["item"] as? [String: Any])
                let notice = try JSONDecoder().decode(ConsentWatchNotice.self,
                    from: JSONSerialization.data(withJSONObject: item))
                #expect(notice.type == ConsentWatchNotice.changed)
                #expect(ConsentWatchNotice.known.contains(notice.type))
                // A live watch uses only the notice and refreshes the list. Read
                // the carried card too, with the same record reader as a get.
                rawCard = try #require(item["card"] as? [String: Any])
                records.append(try ElicitationRecord(wire: rawCard))
            default:
                throw ConfigConsentSamples.Unreadable()
            }
            var plainWire = rawCard
            #expect(plainWire.removeValue(forKey: "dedupKey") as? String == dedupKey)
            let plain = try ElicitationRecord(wire: plainWire)
            let keyed = try #require(records.last)
            #expect(keyed == plain)
        }
        try #require(records.count == 3)
        #expect(records.dropFirst().allSatisfy { $0 == records[0] })
    }

    /// Simulator builds neither register a key nor advertise signed settings cards.
    @Test func onlyDeviceBuildsMakeRegisterOrAdvertise() async throws {
        #if targetEnvironment(simulator)
        #expect(!ConfigConsentBuild.canSign)
        #expect(!ConfigConsentKeyRegistry.shared.isEnabled)
        #expect(!CingulateClientFeatures.declared.contains("config-plan"))
        #else
        #expect(ConfigConsentBuild.canSign)
        #expect(ConfigConsentKeyRegistry.shared.isEnabled)
        #expect(CingulateClientFeatures.declared.contains("config-plan"))
        #endif
        #expect(ConfigPlanCard.feature == "config-plan")
        let (registry, maker) = try Self.registry(enabled: false)
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try Self.reply("status_none"))
        await registry.sessionReady(computerID: Self.computer, client: client)
        #expect(await client.requests.isEmpty)
        #expect(maker.keysMade == 0)
        #expect(registry.registration(computerID: Self.computer) == nil)
    }
}

struct ConfigPlanRecordTests {
    @Test func theRefusalRepliesReadThroughTheProductionParser() throws {
        for (name, expected) in [("stale-round", ElicitationAnswerOutcome.roundChanged(currentRound: 1)),
                                 ("statement-reused", .statementReused)] {
            let reply = try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, name + ".json")["reply"] as? [String: Any])
            let body = try FedManagementClient.decodeReply(
                body: ConfigConsentSamples.envelope(try #require(reply["result"])), method: FedOperation.consentAnswer.rawValue)
            #expect(try ElicitationReplyParser.answerOutcome(data: body) == expected)
        }
    }

    @Test func theBannerNamesOnlyTheKind() throws {
        let fields: [String: Any] = ["kind": "elicitation", "elicitationId": "el_1", "cardKind": "config_plan",
                                     "subject": "settings.enabled false to true"]
        let body = try #require(PushPayloadReader.cardDeliveryBody(inPlaintext: JSONSerialization.data(withJSONObject: fields)))
        #expect(body == "Approve a settings change")
    }
}

/// A software key maker whose signers report the public key stored beside
/// the key as their own, as the enclave's signer does, so a test can show
/// the stored half is checked against the key itself.
struct StoredHalfKeyMaker: SecretApprovalKeyMaker {
    let inner: SoftwareApprovalKeyMaker

    struct Signer: SecretApprovalSigner {
        let inner: any SecretApprovalSigner
        let publicKey: Data
        func publicKeyX963() throws(SecretFault) -> Data { publicKey }
        func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
            try await inner.sign(bytes, reason: reason)
        }
    }

    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) { try inner.makeKey() }

    func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner {
        Signer(inner: inner.signer(keyData: keyData, publicKey: publicKey), publicKey: publicKey)
    }
}
