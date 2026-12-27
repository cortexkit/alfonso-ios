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

    private static func validCase() throws -> [String: Any] {
        let cases = try #require(ConfigConsentSamples.statements()["cases"] as? [[String: Any]])
        return try #require(cases.first { $0["name"] as? String == "valid_approval" })
    }

    private static func sampleStatement(round: UInt64 = 0, issuedAt: UInt64 = 1_763_100_004_000) throws -> ConfigConsentStatement {
        let file = try ConfigConsentSamples.statements()
        let card = try #require(file["card"] as? [String: String])
        let phone = try #require(file["phone"] as? [String: String])
        let facts = ConfigConsentComputerFacts(
            computer: try #require(file["computer"] as? String),
            deviceFingerprint: try #require(phone["device_fingerprint"]), pairingID: try #require(phone["pairing_id"]))
        let binding = ConfigPlanCard.Binding(
            elicitationID: try #require(card["elicitation_id"]), round: round,
            planDigest: try #require(card["plan_digest"]), baseRevision: try #require(card["base_revision"]))
        return ConfigConsentStatement(facts: facts, card: binding, decision: .approved, issuedAtMs: issuedAt)
    }

    @Test func theStatementBytesMatchTheValidApprovalAndItsSignatureVerifies() async throws {
        let valid = try Self.validCase()
        let expected = try ConfigConsentSamples.bytes(valid["statement_b64url"])
        let bytes = try #require(try Self.sampleStatement().canonicalBytes)
        #expect(bytes == expected)
        #expect(ConfigConsentStatement.version == "ck-config-consent/v3")
        let key = try #require(ConfigConsentSamples.statements()["test_key"] as? [String: Any])
        let publicKey = try ConfigConsentSamples.bytes(key["public_key_sec1_b64url"])
        let signer = try SecretSoftwareSigner(seed: ConfigConsentSamples.testKeySeed())
        #expect(try signer.publicKeyX963() == publicKey)
        #expect(ConfigConsentKeyStore.fingerprint(publicKey: publicKey) == key["fingerprint"] as? String)
        let sampleSignature = try ConfigConsentSamples.bytes(valid["signature_b64url"])
        #expect(SecretSignature.isValid(sampleSignature, for: bytes, publicKey: publicKey))
        // The production signer's DER signature over the same bytes verifies too.
        #expect(SecretSignature.isValid(try await signer.sign(bytes, reason: "test"), for: bytes, publicKey: publicKey))
    }

    @Test func roundTwoStatementBytesAndSignatureMatchTheSample() throws {
        let cases = try #require(ConfigConsentSamples.statements()["cases"] as? [[String: Any]])
        let sample = try #require(cases.first { $0["name"] as? String == "round_two_approval" })
        let bytes = try #require(try Self.sampleStatement(round: 2).canonicalBytes)
        #expect(bytes == (try ConfigConsentSamples.bytes(sample["statement_b64url"])))
        let publicKey = try SecretSoftwareSigner(seed: ConfigConsentSamples.testKeySeed()).publicKeyX963()
        #expect(SecretSignature.isValid(try ConfigConsentSamples.bytes(sample["signature_b64url"]), for: bytes, publicKey: publicKey))
    }

    /// Every refused sample is either one the statement builder can't emit
    /// (a `parse` refusal) or one whose exact bytes it emits from the
    /// sample's members. The second kind is kept off the wire by checks
    /// outside the statement, tested in `ConfigConsentKeyTests` and
    /// `ConfigPlanCardTests`: facts only from a reply naming this computer
    /// and this phone over the live session, the card read before and after
    /// Face ID, and a DER signature checked before sending.
    @Test func everyRefusalIsAParseCaseTheBuilderCantEmitOrOneItReproduces() throws {
        let cases = try #require(ConfigConsentSamples.statements()["cases"] as? [[String: Any]])
        #expect(cases.count == 27)
        var producible: [String] = []
        for sample in cases {
            let name = try #require(sample["name"] as? String)
            let bytes = try ConfigConsentSamples.bytes(sample["statement_b64url"])
            let rebuilt = Self.rebuild(bytes)
            if sample["check"] as? String == "parse" {
                // The builder can't emit these bytes from any members.
                #expect(rebuilt == nil || rebuilt != bytes, "\(name) is a parse refusal the builder emits")
            } else {
                #expect(rebuilt == bytes, "\(name) rebuilt to other bytes")
                producible.append(name)
            }
        }
        #expect(producible.sorted() == [
            "binding_wrong_elicitation_id", "binding_wrong_plan", "binding_wrong_revision", "computer_other",
            "decision_declined", "decision_option_mismatch", "device_not_paired", "device_stale_pairing",
            "key_not_registered", "round_mismatch", "round_two_approval", "signature_missing", "signature_not_der",
            "signature_wrong_key", "time_future", "time_stale", "valid_approval",
        ])
    }

    /// What the builder emits from a sample's members, or nil when they
    /// aren't members it could be given: exactly the eleven string members,
    /// this version, a known decision and canonical decimal round and time.
    private static func rebuild(_ bytes: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let members = object as? [String: String],
              Set(members.keys) == ["v", "computer", "device_fingerprint", "pairing_id", "elicitation_id",
                                    "round", "plan_digest", "base_revision", "decision", "issued_at_ms"],
              members["v"] == ConfigConsentStatement.version,
              let decision = ConfigConsentStatement.Decision(rawValue: members["decision"]!),
              let time = members["issued_at_ms"], time.range(of: #"\A(0|[1-9][0-9]*)\z"#, options: .regularExpression) != nil,
              let issued = UInt64(time),
              let roundText = members["round"], roundText.range(of: #"\A(0|[1-9][0-9]*)\z"#, options: .regularExpression) != nil,
              let round = UInt64(roundText) else { return nil }
        let statement = ConfigConsentStatement(
            facts: ConfigConsentComputerFacts(computer: members["computer"]!, deviceFingerprint: members["device_fingerprint"]!,
                                              pairingID: members["pairing_id"]!),
            card: ConfigPlanCard.Binding(elicitationID: members["elicitation_id"]!, round: round,
                                         planDigest: members["plan_digest"]!, baseRevision: members["base_revision"]!),
            decision: decision, issuedAtMs: issued)
        return statement.canonicalBytes
    }

    /// Escapes and non-ASCII text follow RFC 8785: quote, backslash and C0
    /// controls escaped (short forms where JSON has them, else lowercase
    /// \u00xx), everything else as raw UTF-8, members sorted by UTF-16 units.
    @Test func escapedAndNonASCIIValuesAreCanonical() throws {
        let statement = ConfigConsentStatement(
            facts: ConfigConsentComputerFacts(computer: "c", deviceFingerprint: "d", pairingID: "p:1"),
            card: ConfigPlanCard.Binding(elicitationID: "q\"b\\n\nt\u{1}x\u{7f}", round: 0,
                                         planDigest: "caf\u{e9}\u{1F600}", baseRevision: "r\u{2028}"),
            decision: .approved, issuedAtMs: 7)
        let expected = #"{"base_revision":"r"# + "\u{2028}" + #"","computer":"c","decision":"approved","#
            + #""device_fingerprint":"d","elicitation_id":"q\"b\\n\nt\u0001x"# + "\u{7f}" + #"","#
            + #""issued_at_ms":"7","pairing_id":"p:1","plan_digest":"caf"# + "\u{e9}\u{1F600}" + #"","#
            + #""round":"0","v":"ck-config-consent/v3"}"#
        #expect(statement.canonicalBytes == Data(expected.utf8))
    }

    /// The sample phone's fingerprint follows the rule this phone uses for
    /// its own (`SecretVaultSession.thisPhoneFingerprint`).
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
        var getReply: Data?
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
                getReply = data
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
            #expect(keyed.configPlan == plain.configPlan)
            #expect(ConfigPlanCard.binding(keyed) == ConfigPlanCard.binding(plain))
            #expect(ConfigPlanCard.isFullyShown(try #require(keyed.configPlan)))
        }
        try #require(records.count == 3)
        #expect(records.dropFirst().allSatisfy { $0 == records[0] })

        // The dedup recording answers only on Alfonso Desktop's local route,
        // whose statement kind a phone never emits. Its paired-approve
        // counterpart records the same plan's phone statement.
        let paired = try ConfigConsentSamples.json(folder, "paired-approve.json")
        let pairedFiling = try #require(paired["filing"] as? [String: Any])
        let pairedParams = try #require(pairedFiling["params"] as? [String: Any])
        #expect(sameJSON(try #require(pairedParams["config_plan"]), try #require(filingParams["config_plan"])))
        let answer = try #require(paired["answer"] as? [String: Any])
        let expectedParams = try #require(answer["params"] as? [String: Any])
        let expectedBytes = try ConfigConsentSamples.bytes(expectedParams["statement"])
        let expected = try #require(JSONSerialization.jsonObject(with: expectedBytes) as? [String: String])
        let computer = try #require(expected["computer"])
        let phone = try #require(expected["device_fingerprint"])
        let pairing = try #require(expected["pairing_id"])
        let (registry, maker) = try Self.registry(phone: phone)
        let client = ConfigConsentClient(computerID: computer)
        var status = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: String])
        status["computer"] = computer
        status["device_fingerprint"] = phone
        status["pairing_id"] = pairing
        await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(status)))
        await registry.sessionReady(computerID: computer, client: client)
        let clock = ConfigConsentClock()
        clock.date = Date(timeIntervalSince1970: 10)
        let store = ElicitationStore(clients: [client], now: { clock.date }, configConsent: registry)
        let card = records[1]
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        let model = store.configPlanModel(for: card)
        #expect(model.offersApprove(card, store: store))
        for _ in 0..<2 {
            await client.script(.consentGet, .body(try #require(getReply)))
        }
        let answerReply = try #require(answer["reply"] as? [String: Any])
        await client.script(.consentAnswer, .body(try JSONSerialization.data(withJSONObject: answerReply)))
        await model.approve(card, store: store)

        #expect(maker.signatures == 1)
        let answers = await client.calls(.consentAnswer)
        try #require(answers.count == 1)
        let sent = try #require(answers.first)
        for key in ["elicitationId", "choiceId", "expectedRound"] {
            #expect(sameJSON(try #require(sent[key]), try #require(expectedParams[key])), "\(key)")
        }
        let recordedFeatures = try #require(expectedParams["clientFeatures"] as? [String])
        #expect(sameJSON(try #require(sent["clientFeatures"]), ConsentFixture.answerFeatures(recordedFeatures)))
        let bytes = try ConfigConsentSamples.bytes(sent["statement"])
        #expect(bytes == expectedBytes)
        let statement = String(decoding: bytes, as: UTF8.self)
        #expect(!statement.contains("dedup"))
        #expect(!statement.contains(dedupKey))
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    /// Simulator builds never make or register the key, never declare the
    /// card feature and never offer Approve; device builds do.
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
        // A typed plan on a store using a build that can't sign offers no
        // Approve, only the plain line.
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 20) }, configConsent: registry)
        let card = try ElicitationRecord(wire: ConfigConsentSamples.typedCard())
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        let model = store.configPlanModel(for: card)
        #expect(model.approveBlocker(card, store: store) == ConfigPlanCard.noKeyLine(computer: "the computer"))
        #expect(!model.offersApprove(card, store: store))
    }
}

/// A clock a test moves by hand.
final class ConfigConsentClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 20)
}

@MainActor
struct ConfigPlanCardTests {
    struct Harness {
        let client: ConfigConsentClient
        let store: ElicitationStore
        let maker: SoftwareApprovalKeyMaker
        let clock: ConfigConsentClock
    }

    static func harness(registered: Bool = true) async throws -> Harness {
        let (registry, maker) = try ConfigConsentKeyTests.registry()
        let client = ConfigConsentClient()
        if registered {
            await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
            await registry.sessionReady(computerID: ConfigConsentKeyTests.computer, client: client)
        }
        let clock = ConfigConsentClock()
        let store = ElicitationStore(clients: [client], now: { clock.date }, configConsent: registry)
        return Harness(client: client, store: store, maker: maker, clock: clock)
    }

    static func show(_ card: [String: Any], in harness: Harness) throws -> ElicitationRecord {
        let record = try ElicitationRecord(wire: card)
        harness.store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return record
    }

    static func reply(_ name: String) throws -> ConfigConsentClient.Reply {
        .body(ConfigConsentSamples.envelope(try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, name + ".json")["reply"] as? [String: Any])["result"]!))
    }

    static func params(_ name: String) throws -> [String: Any] {
        try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, name + ".json")["params"] as? [String: Any])
    }

    /// The sample's params plus the phone's reader features and displayed round.
    static func sent(_ name: String, round: UInt64 = 0) throws -> [String: Any] {
        var params = try ConsentFixture.answerParams(params(name))
        if params["expectedRound"] == nil { params["expectedRound"] = round }
        return params
    }

    /// The statement a sent answer carries, decoded from the answer's params.
    static func sentStatement(_ params: [String: Any]) throws -> (bytes: Data, signature: Data) {
        (try ConfigConsentSamples.bytes(params["statement"]),
         try ConfigConsentSamples.bytes(params["signature_b64url"]))
    }

    @Test(arguments: [UInt64(0), 2])
    func approvalSendsTheSampleStatementForTheShownRound(round: UInt64) async throws {
        let harness = try await Self.harness(registered: false)
        let file = try ConfigConsentSamples.statements()
        let phone = try #require(file["phone"] as? [String: String])
        var status = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: String])
        // The statement corpus uses a later pairing than the key-operation corpus.
        status["pairing_id"] = try #require(phone["pairing_id"])
        await harness.client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(status)))
        await harness.store.configConsent.sessionReady(computerID: ConfigConsentKeyTests.computer, client: harness.client)
        let binding = try #require(file["card"] as? [String: String])
        let cases = try #require(file["cases"] as? [[String: Any]])
        let name = round == 0 ? "valid_approval" : "round_two_approval"
        let sample = try #require(cases.first { $0["name"] as? String == name })
        let wrong = try #require(cases.first { $0["name"] as? String == "round_mismatch" })
        let card = try ConfigConsentSamples.typedCard { card in
            card["elicitationId"] = binding["elicitation_id"]
            if round > 0 { card["round"] = round }
            card["expiresAtMs"] = UInt64(binding["expires_at_ms"]!)!
            var plan = card["configPlan"] as! [String: Any]
            plan["plan_digest"] = binding["plan_digest"]
            plan["base_revision"] = binding["base_revision"]
            card["configPlan"] = plan
        }
        harness.clock.date = Date(timeIntervalSince1970: 1_763_100_004)
        let shown = try Self.show(card, in: harness)
        for _ in 0..<2 { await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(card))) }
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await harness.store.configPlanModel(for: shown).approve(shown, store: harness.store)
        let answers = await harness.client.calls(.consentAnswer)
        #expect(answers.count == 1)
        let sent = try #require(answers.first)
        #expect(sent["expectedRound"] as? UInt64 == round)
        let (bytes, signature) = try Self.sentStatement(sent)
        #expect(bytes == (try ConfigConsentSamples.bytes(sample["statement_b64url"])))
        #expect(bytes != (try ConfigConsentSamples.bytes(wrong["statement_b64url"])))
        let publicKey = try SecretSoftwareSigner(seed: ConfigConsentSamples.testKeySeed()).publicKeyX963()
        #expect(SecretSignature.isValid(signature, for: bytes, publicKey: publicKey))
    }

    @Test func aRoundChangedDuringFaceIDSendsNothing() async throws {
        let harness = try await Self.harness()
        let shown = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentGet, try Self.served { $0["round"] = 1 })
        await harness.store.configPlanModel(for: shown).approve(shown, store: harness.store)
        #expect(harness.maker.signatures == 1)
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
        let current = try #require(harness.store.records[shown.id])
        #expect(current.round == 1)
        #expect(harness.store.configPlanModel(for: current).notice == ConfigPlanCard.changed)
    }

    @Test func theServedSamplesDecodeAndAPlanWithOtherSectionsIsDeclineOnly() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.card("phone-get"), in: harness)
        let plan = try #require(record.configPlan)
        #expect(record.isConfigPlan && plan.planDigest == "fake-plan-digest" && plan.baseRevision == "42")
        #expect(plan.hasOtherSections)
        #expect(plan.changes == [ConfigPlanCard.Change(
            moduleID: "example-module", projectID: "example-project", path: "settings.enabled",
            old: .shown("false"), new: .shown("true"), oldSource: "default", newSource: "project", apply: "live")])
        let model = harness.store.configPlanModel(for: record)
        #expect(model.approveBlocker(record, store: harness.store) == ConfigPlanCard.declineOnlyLine)
        #expect(!model.offersApprove(record, store: harness.store))
        #expect(model.offersDecline)
        let listed = try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, "phone-list.json")["reply"] as? [String: Any])
        let page = try ElicitationReplyParser.page(from: try #require(listed["result"]))
        #expect(page.records.first?.configPlan == plan)
    }

    @Test func everyProductionFilingDecodesDrawsAndOffersOnlyItsAllowedDecision() async throws {
        let filings = try ConfigConsentSamples.filings()
        #expect(Set(filings.keys) == ["plain-change", "change-all-sections", "program-only", "layer-file-only", "rollback", "unknown-transition"])
        for name in filings.keys.sorted() {
            let harness = try await Self.harness()
            let record = try Self.show(ConfigConsentSamples.filingCard(name), in: harness)
            let plan = try #require(record.configPlan)
            let model = harness.store.configPlanModel(for: record)
            #expect(!plan.sections.unreadable && !plan.hasUnknownMembers, "\(name)")
            let approvable = ["plain-change", "program-only", "layer-file-only"].contains(name)
            #expect(ConfigPlanCard.isFullyShown(plan) == approvable, "\(name)")
            #expect(model.offersApprove(record, store: harness.store) == approvable, "\(name)")
            #expect(model.offersDecline, "\(name)")
            #expect(model.approveBlocker(record, store: harness.store) == (approvable ? nil : ConfigPlanCard.declineOnlyLine), "\(name)")
            #expect(plan.changes.count == (["program-only", "layer-file-only"].contains(name) ? 0 : 1), "\(name)")
            if let change = plan.changes.first {
                #expect(change == ConfigPlanCard.Change(
                    moduleID: "example-module", projectID: "example-project", path: "settings.enabled",
                    old: .shown("false"), new: .shown("true"), oldSource: "default", newSource: "project", apply: "live"))
            }
            let blocks = ConfigPlanCard.sectionBlocks(plan.sections, computer: "Studio") { $0 }
            var labels = name == "layer-file-only" ? ["Projects affected"] : ["How it applies", "Projects affected"]
            let hasPolicy = ["change-all-sections", "rollback", "unknown-transition"].contains(name)
            if hasPolicy || name == "layer-file-only" { labels.append("Permissions and programs") }
            if name != "plain-change" && name != "layer-file-only" { labels.append("How modules start") }
            #expect(blocks.map(\.label) == labels, "\(name)")
            let text = blocks.flatMap { $0.rows.flatMap { $0.lines.map(\.text) } }
            #expect(text.contains("example-project"), "\(name)")
            #expect(text.contains("Restarts the module") == !["unknown-transition", "layer-file-only"].contains(name), "\(name)")
            #expect(text.contains("Rolls the settings back to revision 41.") == (name == "rollback"), "\(name)")
            #expect(text.contains("bin/tool: not set → bin/tool --safe") == !["plain-change", "layer-file-only"].contains(name), "\(name)")
            #expect(text.contains("42 bytes (aaaaaaaa…) → removed") == (name == "layer-file-only"), "\(name)")
            #expect(text.contains("read: not set → true") == hasPolicy, "\(name)")
            #expect(text.contains("Changes. Its contents are hidden, so they can't be shown here.") == hasPolicy, "\(name)")
            #expect(!text.contains("Allow project reads") && !text.contains("Restart the module to apply its new settings."))
            #expect(plan.hasOtherSections == (name == "unknown-transition"), "\(name)")
            if name == "unknown-transition" { #expect(plan.sections.apply?.modules.isEmpty == true) }
            if hasPolicy {
                let body = try #require(filings[name]?["config_plan"] as? [String: Any])
                #expect(body["policy_changes"] is [Any])
                #expect(plan.sections.policyChanges.count == 3)
                #expect(plan.sections.policyChanges.contains(.ownSettings(nil)))
            }
            // Even an otherwise showable plan is Decline-only with an untyped section.
            var body = try #require(filings[name]?["config_plan"] as? [String: Any])
            body["other_sections"] = ["future": ["change": true]]
            #expect(!ConfigPlanCard.isFullyShown(try #require(ConfigPlanCard.plan(wire: body))))
            if !approvable {
                await model.approve(record, store: harness.store)
                #expect(harness.maker.signatures == 0)
                #expect(await harness.client.calls(.consentAnswer).isEmpty)
            }
        }

        let cases = try #require(ConfigConsentSamples.json(ConfigConsentSamples.displayConsent, "filings.json")["cases"] as? [[String: Any]])
        let verdicts: [String: Bool] = [
            "plain-change": true, "change-all-sections": false, "program-only": true,
            "layer-file-only": true, "rollback": false, "unknown-transition": false,
            "target-flag": false, "active-flag": false, "flag-only": true, "route-rebind": false,
            "json-object": true, "json-boolean": true, "string-or-number": true, "number-layout": true,
        ]
        let names = try cases.map { try #require($0["name"] as? String) }
        #expect(cases.count == verdicts.count)
        #expect(Set(names) == Set(verdicts.keys))
        for sample in cases {
            let name = try #require(sample["name"] as? String)
            let approvable = try #require(verdicts[name], "Unexpected filing: \(name)")
            let params = try #require(sample["params"] as? [String: Any])
            let body = try #require(params["config_plan"] as? [String: Any])
            var card = try ConfigConsentSamples.card("phone-get")
            card["configPlan"] = body
            let harness = try await Self.harness()
            let record = try Self.show(card, in: harness)
            let plan = try #require(record.configPlan, "\(name)")
            let model = harness.store.configPlanModel(for: record)
            #expect(ConfigPlanCard.isFullyShown(plan) == approvable, "\(name)")
            #expect(model.offersApprove(record, store: harness.store) == approvable, "\(name)")
            #expect(model.offersDecline, "\(name)")
            #expect(model.approveBlocker(record, store: harness.store) == (approvable ? nil : ConfigPlanCard.declineOnlyLine), "\(name)")

            let manifests = body["launch_manifests"] as? [[String: Any]] ?? []
            let target = manifests.contains { $0["program_changed_since_target"] as? Bool == true }
            let active = manifests.contains { $0["program_changed_since_active"] as? Bool == true }
            let apply = try #require(body["apply"] as? [String: Any])
            let modules = try #require(apply["modules"] as? [[String: Any]])
            let rebind = modules.contains { $0["transition"] as? String == "route_rebind" }
            let rollback = (apply["rollback_programs"] as? [Any])?.isEmpty == false
            #expect(target == ["rollback", "target-flag"].contains(name), "\(name)")
            #expect(active == ["rollback", "active-flag", "flag-only"].contains(name), "\(name)")
            #expect(rebind == (name == "route-rebind"), "\(name)")
            #expect(rollback == (name == "rollback"), "\(name)")
            let blocks = ConfigPlanCard.sectionBlocks(plan.sections, computer: "Studio") { $0 }
            let text = blocks.flatMap { block in [block.label] + block.rows.flatMap { [$0.title].compactMap { $0 } + $0.lines.map(\.text) } }
            #expect(text.contains("Its program changed since that version. It restarts on the program now on disk.") == target, "\(name)")
            #expect(text.contains("It is running an older program. It restarts on this plan's program.") == active, "\(name)")
            #expect(text.contains("This module's open connections close and reopen under the new settings.") == rebind, "\(name)")
            #expect(text.contains("Programs on rollback") == rollback, "\(name)")
        }
    }

    @Test(arguments: ["json-object", "json-boolean", "string-or-number", "number-layout"])
    func filingDisplaysEveryJSONNumber(_ name: String) throws {
        let folder = ConfigConsentSamples.displayConsent
        let display = try #require(ConfigConsentSamples.json(folder, "display.json")[name] as? [String: String])
        let record = try ElicitationRecord(wire: ConfigConsentSamples.filingCard(name, in: folder))
        let plan = try #require(record.configPlan)
        #expect(ConfigPlanCard.isFullyShown(plan))
        let prefix = "/params/config_plan/changes"
        switch name {
        case "json-object":
            let change = try #require(plan.changes.first)
            let a = "\(prefix)/0/new/z/1/a"
            let b = "\(prefix)/0/new/z/1/b"
            #expect(Set(display.keys) == [a, b])
            let first = try #require(display[a])
            let second = try #require(display[b])
            #expect(change.old == .json("{\n  \"previous\": true\n}"))
            #expect(change.new == .json("""
                {
                  "a": {
                    "nested": false
                  },
                  "z": [
                    true,
                    {
                      "a": \(first),
                      "b": \(second)
                    }
                  ]
                }
                """))
        case "json-boolean":
            #expect(display.isEmpty)
            #expect(plan.changes.map(\.old) == [.shown("false")])
            #expect(plan.changes.map(\.new) == [.shown("true")])
        default:
            let rendered = try plan.changes.enumerated().map { index, change in
                guard case let .shown(text) = change.new else { throw ConfigConsentSamples.Unreadable() }
                return ("\(prefix)/\(index)/new", text)
            }
            #expect(Dictionary(uniqueKeysWithValues: rendered) == display)
        }
    }

    @Test func formatterUsesECMAScriptNumberLayout() {
        #expect(ConfigPlanCard.jcsNumber(1e21) == "1e+21")
        #expect(ConfigPlanCard.jcsNumber(-0.0) == "0")
        #expect(ConfigPlanCard.jcsNumber(.leastNonzeroMagnitude) == "5e-324")
        #expect(ConfigPlanCard.jcsNumber(.infinity) == nil)
    }

    @Test func formatterMatchesRFC8785AppendixB() {
        // https://www.rfc-editor.org/rfc/rfc8785#appendix-B
        let vectors: [(UInt64, String?)] = [
            (0x0000000000000000, "0"),
            (0x8000000000000000, "0"),
            (0x0000000000000001, "5e-324"),
            (0x8000000000000001, "-5e-324"),
            (0x7fefffffffffffff, "1.7976931348623157e+308"),
            (0xffefffffffffffff, "-1.7976931348623157e+308"),
            (0x4340000000000000, "9007199254740992"),
            (0xc340000000000000, "-9007199254740992"),
            (0x4430000000000000, "295147905179352830000"),
            (0x7fffffffffffffff, nil),
            (0x7ff0000000000000, nil),
            (0x44b52d02c7e14af5, "9.999999999999997e+22"),
            (0x44b52d02c7e14af6, "1e+23"),
            (0x44b52d02c7e14af7, "1.0000000000000001e+23"),
            (0x444b1ae4d6e2ef4e, "999999999999999700000"),
            (0x444b1ae4d6e2ef4f, "999999999999999900000"),
            (0x444b1ae4d6e2ef50, "1e+21"),
            (0x3eb0c6f7a0b5ed8c, "9.999999999999997e-7"),
            (0x3eb0c6f7a0b5ed8d, "0.000001"),
            (0x41b3de4355555553, "333333333.3333332"),
            (0x41b3de4355555554, "333333333.33333325"),
            (0x41b3de4355555555, "333333333.3333333"),
            (0x41b3de4355555556, "333333333.3333334"),
            (0x41b3de4355555557, "333333333.33333343"),
            (0xbecbf647612f3696, "-0.0000033333333333333333"),
            (0x43143ff3c1cb0959, "1424953923781206.2"),
        ]
        for (bits, expected) in vectors {
            #expect(ConfigPlanCard.jcsNumber(Double(bitPattern: bits)) == expected, "0x\(String(bits, radix: 16))")
        }
    }

    @Test func jsonKeysUseUTF16OrderAndStringsUseJCSEscapes() throws {
        let raw = try JSONSerialization.jsonObject(with: Data(#"{"ｚ": [], "😀": {}, "a": "\"\\/", "null": null}"#.utf8))
        // A supplementary character sorts before U+FF5A in UTF-16, after it in UTF-8.
        let expected = "{\n  \"a\": \"\\\"\\\\/\",\n  \"null\": null,\n  \"😀\": {},\n  \"ｚ\": []\n}"
        let rendered = ConfigPlanCard.value(raw)
        #expect(rendered.isBoxed)
        #expect(Array(ConfigPlanCard.words(rendered).utf8) == Array(expected.utf8))
    }

    private func planChangingValue(to raw: Any) throws -> ConfigPlanCard.Plan {
        var wire = try #require(ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])
        var changes = try #require(wire["changes"] as? [[String: Any]])
        changes[0]["new"] = raw
        wire["changes"] = changes
        return try #require(ConfigPlanCard.plan(wire: wire))
    }

    /// `settings.enabled` could apply at once, but this plan also restarts its
    /// module, which holds the setting until then. The change's own line must
    /// say so, as "How it applies" does, instead of "Applies right away".
    @Test func aLiveSettingHeldForItsModulesRestartSaysWhenItApplies() throws {
        let wire = try #require(ConfigConsentSamples.filingCard("change-all-sections")["configPlan"] as? [String: Any])
        let plan = try #require(ConfigPlanCard.plan(wire: wire))
        let change = try #require(plan.changes.first { $0.path == "settings.enabled" })
        #expect(change.apply == "live")
        let row = ConfigPlanChangeRow(change: change, computer: "Studio", apply: plan.sections.apply).view(traits: .init())
        let drawn = row.subviews.compactMap { ($0 as? UILabel)?.text }
        #expect(drawn.contains("Applies when the module restarts"))
        #expect(!drawn.contains("Applies right away"))
    }

    @Test func inlineChangeDrawsMarkdownLiterally() throws {
        let plan = try planChangingValue(to: "[x](https://a) a_b_c")
        let change = try #require(plan.changes.first)
        #expect(!change.new.isBoxed)
        let line = ConfigPlanChangeRow(change: change, computer: "Studio").inlineValueText
        #expect(line == "false → “[x](https://a) a_b_c”")
        let row = ConfigPlanChangeRow(change: change, computer: "Studio").view(traits: .init())
        let drawn = row.subviews.compactMap { ($0 as? UILabel)?.text }
        #expect(drawn.contains(line))
    }

    @Test func exactIdentifiersWrapWithoutInsertingHyphens() throws {
        let plan = try planChangingValue(to: true)
        let change = try #require(plan.changes.first)
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        let setting = ConfigPlanChangeRow(change: change, computer: "Studio").view(traits: traits)
        let program = "example.module.veryLongExecutableIdentifier"
        let section = ConfigPlanSectionRow(row: .init(title: nil, lines: [.init(text: program, style: .code)])).view(traits: traits)
        @MainActor func code(in view: UIView) -> ApprovalLiteralText? {
            if let literal = view as? ApprovalLiteralText { return literal }
            return view.subviews.lazy.compactMap { code(in: $0) }.first
        }
        for (row, value) in [(setting, change.path), (section, program)] {
            let literal = try #require(code(in: row))
            #expect(literal.text == value)
            let style = try #require(literal.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            #expect(style.hyphenationFactor == 0)
            #expect(style.lineBreakMode == .byCharWrapping)
            #expect(literal.textContainer.lineBreakMode == .byCharWrapping)
        }
    }

    @Test func defaultIgnorablesAndNonASCIISpacesAreNotShown() throws {
        let invisible: [Unicode.Scalar] = [
            "\u{FE00}", "\u{FE0F}", "\u{E0100}", "\u{E01EF}", "\u{034F}", "\u{180B}", "\u{180F}",
            "\u{17B4}", "\u{17B5}", "\u{115F}", "\u{1160}", "\u{3164}", "\u{FFA0}", "\u{00A0}", "\u{2002}", "\u{3000}",
        ]
        for scalar in invisible {
            let spelling = "allow\(scalar)"
            #expect(ConfigPlanCard.value(spelling) == .notShown, "U+\(String(scalar.value, radix: 16))")
            #expect(ConfigPlanCard.value(["outer": [spelling: true]]) == .notShown, "U+\(String(scalar.value, radix: 16))")
        }
        let plan = try planChangingValue(to: ["allow": false, "allow\u{FE00}": true])
        #expect(plan.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(plan))
        #expect(ConfigPlanCard.value("a b") == .shown("“a b”"))
    }

    @Test func decomposedKeyOrStringIsNotShownEvenWithoutAnotherSpelling() throws {
        #expect(ConfigPlanCard.value("é") == .shown("“é”"))
        #expect(ConfigPlanCard.value("e\u{301}") == .notShown)
        #expect(ConfigPlanCard.value(["outer": ["e\u{301}"]]) == .notShown)
        let plan = try planChangingValue(to: ["outer": ["e\u{301}": 1]])
        #expect(plan.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(plan))
    }

    @Test func inlineDelimitersMoveShortStringsIntoBoxes() throws {
        for (text, json) in [("a“b", #""a“b""#), ("a”b", #""a”b""#), ("a\"b", #""a\"b""#), ("a→b", #""a→b""#)] {
            let plan = try planChangingValue(to: text)
            #expect(plan.changes[0].new == .json(json))
            #expect(ConfigPlanCard.isFullyShown(plan))
        }
    }

    @Test func valueNestingIsLimitedTo32Containers() throws {
        func nested(_ depth: Int) -> Any {
            (0..<depth).reduce(true as Any) { value, _ in [value] }
        }
        #expect(ConfigPlanCard.value(nested(32)).isBoxed)
        let plan = try planChangingValue(to: nested(33))
        #expect(plan.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(plan))
    }

    @Test func prettyPrintedValueMustFit16KiBWithoutTruncating() throws {
        func nestedArray(_ count: Int) -> Any {
            (0..<16).reduce(Array(repeating: true, count: count) as Any) { value, _ in [value] }
        }
        #expect(ConfigPlanCard.value(nestedArray(350)).isBoxed)
        let wide = nestedArray(450)
        #expect(try JSONSerialization.data(withJSONObject: wide).count < 4_096)
        let plan = try planChangingValue(to: wide)
        #expect(plan.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(plan))
    }

    @Test func indistinguishableKeysLeaveTheCardDeclineOnly() throws {
        func body(_ json: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(json.utf8))
        }
        var wire = try #require(ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])
        var changes = try #require(wire["changes"] as? [[String: Any]])
        changes[0]["new"] = try body(#"{"outer": [{"é": 1, "e\u0301": 2}]}"#)
        wire["changes"] = changes
        let nested = try #require(ConfigPlanCard.plan(wire: wire))
        #expect(nested.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(nested))

        wire["changes"] = [] as [Any]
        wire["policy_changes"] = try body(#"[{"kind":"declaration","module_id":"example-module","old":{"é": 1},"new":{"e\u0301": 2}}]"#)
        let declaration = try #require(ConfigPlanCard.plan(wire: wire))
        guard case let .declaration(_, entries) = declaration.sections.policyChanges.first else {
            Issue.record("Expected the declaration to remain visible")
            return
        }
        #expect(entries.map { Array($0.key.utf16) } == [[101, 769], [233]])
        #expect(entries.map(\.old) == [.shown("not set"), .notShown])
        #expect(entries.map(\.new) == [.notShown, .shown("not set")])
        #expect(!ConfigPlanCard.isFullyShown(declaration))
    }

    @Test func aStructuredDeclarationUsesTheSameReaderAndBoxLayout() throws {
        var wire = try #require(ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])
        wire["changes"] = [] as [Any]
        wire["policy_changes"] = [["kind": "declaration", "module_id": "example-module",
                                   "old": NSNull(), "new": ["scope": ["path", 0.5]]] as [String: Any]]
        let plan = try #require(ConfigPlanCard.plan(wire: wire))
        #expect(ConfigPlanCard.isFullyShown(plan))
        let block = try #require(ConfigPlanCard.sectionBlocks(plan.sections, computer: "Studio") { $0 }
            .first { $0.label == "Permissions and programs" })
        #expect(block.rows.first?.lines == [
            .init(text: "scope", style: .valuePair(old: .shown("not set"), new: .json("[\n  \"path\",\n  0.5\n]"))),
        ])
    }

    private func declarationPlan(old: Any, new: Any) throws -> ConfigPlanCard.Plan {
        var wire = try #require(ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])
        wire["changes"] = [] as [Any]
        wire["policy_changes"] = [["kind": "declaration", "module_id": "example-module", "old": old, "new": new]]
        return try #require(ConfigPlanCard.plan(wire: wire))
    }

    @Test func anEmptyDeclarationDoesNotCountAsShown() throws {
        let plan = try declarationPlan(old: NSNull(), new: [String: Any]())
        #expect(!ConfigPlanCard.isFullyShown(plan))
    }

    @Test func declarationDistinguishesExplicitNullFromAnAbsentKey() throws {
        let plan = try declarationPlan(old: NSNull(), new: ["scope": NSNull()])
        #expect(ConfigPlanCard.isFullyShown(plan))
        let block = try #require(ConfigPlanCard.sectionBlocks(plan.sections, computer: "Studio") { $0 }
            .first { $0.label == "Permissions and programs" })
        #expect(block.rows.first?.lines == [.init(text: "scope: not set → null", style: .value)])
    }

    @Test func duplicateDeclarationSpellingIsRejectedWithoutATrap() {
        let entries: [(key: String, value: Any)] = [("scope", NSNull()), ("scope", true)]
        #expect(ConfigPlanCard.declarationValues(entries) == nil)
        #expect(ConfigPlanCard.declarationValues([entries[0]])?.count == 1)
    }

    @Test func consentGetPreservesEveryAllowedKeyAndRefusesAmbiguousKeys() async throws {
        func get(_ json: String) async throws -> ConfigPlanCard.Plan {
            let reply = Data(#"""
                {"result":{"elicitationId":"el_1","prompt":"Review the settings.","subject":{"label":"Settings"},
                "kind":"config_plan","state":"pending","configPlan":{"plan_digest":"digest","base_revision":"42",
                "apply":{"modules":[],"operation":"change","review":null,"rollback_to":null},
                "changes":[{"module_id":"example-module","path":"settings.json","old":null,"new":\#(json),
                "old_source":"default","new_source":"project","apply":"live"}]}}}
                """#.utf8)
            let client = FlowCardStructureReplayClient(reply)
            let record = try #require(try await client.elicitation(id: "el_1"))
            return try #require(record.configPlan)
        }
        let ambiguous = try await get(#"{"outer":[{"é":1,"e\u0301":2}]}"#)
        #expect(ambiguous.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(ambiguous))
        let decomposed = try await get(#"{"outer":[{"e\u0301":1}]}"#)
        #expect(decomposed.changes[0].new == .notShown)
        #expect(!ConfigPlanCard.isFullyShown(decomposed))
        let valid = try await get(#"{"outer":[{"snake_case":1,"snakeCase":2,"é":3,"😀":4}]}"#)
        #expect(ConfigPlanCard.isFullyShown(valid))
        #expect(valid.changes[0].new == .json("""
            {
              "outer": [
                {
                  "snakeCase": 2,
                  "snake_case": 1,
                  "é": 3,
                  "😀": 4
                }
              ]
            }
            """))
    }

    @Test func exactIntegerRangeEndsAtTwoToThe53MinusOne() throws {
        for value in [9_007_199_254_740_991, -9_007_199_254_740_991] {
            let plan = try planChangingValue(to: value)
            #expect(plan.changes[0].new == .shown(String(value)))
            #expect(ConfigPlanCard.isFullyShown(plan))
        }
        for value in [9_007_199_254_740_992, -9_007_199_254_740_992] {
            let plan = try planChangingValue(to: value)
            #expect(plan.changes[0].new == .notShown)
            #expect(!ConfigPlanCard.isFullyShown(plan))
            #expect(ConfigPlanCard.value(["nested": Double(value)]) == .notShown)
        }
    }

    @Test func onlyAPlanShownInFullCanBeApproved() throws {
        func plan(_ edit: (inout [String: Any]) -> Void) throws -> ConfigPlanCard.Plan? {
            var change = try #require((ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])?["changes"] as? [[String: Any]])[0]
            edit(&change)
            let apply = try #require((ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])?["apply"])
            return ConfigPlanCard.plan(wire: ["plan_digest": "d", "base_revision": "1", "changes": [change], "apply": apply])
        }
        let unchanged = try #require(try plan { _ in })
        #expect(ConfigPlanCard.isFullyShown(unchanged))
        #expect(ConfigPlanCard.isFullyShown(try #require(try plan { $0["apply"] = "new_sessions" })))
        #expect(try plan { $0["new"] = NSNull() }?.changes.first?.new == .shown("not set"))
        #expect(try plan { $0["new"] = 42 }?.changes.first?.new == .shown("42"))
        #expect(try plan { $0["new"] = "fast" }?.changes.first?.new == .shown("\u{201C}fast\u{201D}"))
        let structured = try #require(try plan { $0["old"] = [1, 2]; $0["new"] = ["nested": true] })
        #expect(ConfigPlanCard.isFullyShown(structured))
        #expect(structured.changes.first?.old == .json("[\n  1,\n  2\n]"))
        #expect(structured.changes.first?.new == .json("{\n  \"nested\": true\n}"))
        for edit: (inout [String: Any]) -> Void in [
            { $0["new"] = "two\nlines" },
            { $0["apply"] = "someday" }, { $0["new_source"] = "elsewhere" },
        ] {
            let edited = try #require(try plan(edit))
            #expect(!ConfigPlanCard.isFullyShown(edited))
        }
        #expect(try plan { $0["path"] = nil } == nil)
        #expect(try plan { $0["old"] = nil } == nil)
        #expect(ConfigPlanCard.plan(wire: ["plan_digest": "d", "base_revision": 1, "changes": []]) == nil)
        #expect(!ConfigPlanCard.isFullyShown(try #require(try plan { _ in }.map { plan in
            ConfigPlanCard.Plan(planDigest: "d", baseRevision: "1", changes: [], hasOtherSections: false,
                                hasUnknownMembers: false, sections: plan.sections, canonical: plan.canonical)
        })))
        // A plan from before the apply summary existed can only be declined.
        let older = try #require((ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])?["changes"] as? [Any])
        #expect(!ConfigPlanCard.isFullyShown(try #require(
            ConfigPlanCard.plan(wire: ["plan_digest": "d", "base_revision": "1", "changes": older]))))
    }

    /// Text that could read differently from what it is, numbers that can't
    /// be shown exactly, identifiers that aren't plain, and members this
    /// build doesn't know all leave the card Decline-only.
    @Test func anythingThePhoneCantShowExactlyIsDeclineOnly() throws {
        func plan(_ edit: (inout [String: Any]) -> Void, plan editPlan: (inout [String: Any]) -> Void = { _ in })
            throws -> ConfigPlanCard.Plan {
            var body = try #require(ConfigConsentSamples.typedCard()["configPlan"] as? [String: Any])
            var change = try #require(body["changes"] as? [[String: Any]])[0]
            edit(&change)
            body["changes"] = [change]
            editPlan(&body)
            return try #require(ConfigPlanCard.plan(wire: body))
        }
        let shown: [(String, (inout [String: Any]) -> Void)] = [
            ("64 scalars", { $0["new"] = String(repeating: "x", count: 64) }),
            ("2^53 - 1", { $0["new"] = 9_007_199_254_740_991 }),
            ("-(2^53 - 1)", { $0["new"] = -9_007_199_254_740_991 }),
            ("accented", { $0["new"] = "caf\u{e9}" }),
            ("no project", { $0["project_id"] = NSNull() }),
        ]
        for (name, edit) in shown { #expect(ConfigPlanCard.isFullyShown(try plan(edit)), "\(name)") }
        #expect(try plan { $0["new"] = 1.5 }.changes[0].new == .shown("1.5"))
        #expect(try plan { $0["new"] = 1.0 }.changes[0].new == .shown("1"))
        let long = String(repeating: "x", count: 65)
        let boxed = try plan { $0["new"] = long }
        #expect(boxed.changes[0].new == .json("\"\(long)\""))
        #expect(ConfigPlanCard.isFullyShown(boxed))
        let atCap = String(repeating: "x", count: 4_094)
        #expect(ConfigPlanCard.value(atCap) == .json("\"\(atCap)\""))
        let hidden: [(String, (inout [String: Any]) -> Void)] = [
            ("bidi override", { $0["new"] = "on\u{202E}ffo" }),
            ("bidi isolate", { $0["new"] = "a\u{2066}b" }),
            ("zero-width space", { $0["new"] = "tr\u{200B}ue" }),
            ("zero-width joiner", { $0["new"] = "a\u{200D}b" }),
            ("line separator", { $0["new"] = "a\u{2028}b" }),
            ("long string with a zero-width space", { $0["new"] = long + "\u{200B}" }),
            ("nested string with a zero-width space", { $0["new"] = ["outer": ["a\u{200B}b"]] }),
            ("nested key with a zero-width space", { $0["new"] = ["outer": ["a\u{200B}b": true]] }),
            ("oversized value", { $0["new"] = String(repeating: "x", count: 4_095) }),
            ("2^53 + 1", { $0["new"] = 9_007_199_254_740_993 }),
            ("integral double above 2^53", { $0["new"] = 1e21 }),
            ("Int64.max", { $0["new"] = Int64.max }),
            ("past 64 bits", { $0["new"] = UInt64.max }),
            ("huge", { $0["new"] = 1e300 }),
            ("module bidi", { $0["module_id"] = "mod\u{202E}" }),
            ("module too long", { $0["module_id"] = String(repeating: "m", count: 129) }),
            ("path newline", { $0["path"] = "a\nb" }),
            ("path too long", { $0["path"] = String(repeating: "p", count: 257) }),
            ("project zero-width", { $0["project_id"] = "pro\u{200B}ject" }),
            ("unknown change member", { $0["scope"] = "everything" }),
        ]
        for (name, edit) in hidden { #expect(!ConfigPlanCard.isFullyShown(try plan(edit)), "\(name)") }
        #expect(!ConfigPlanCard.isFullyShown(try plan({ _ in }, plan: { $0["policy"] = ["allow": true] })))
        #expect(!ConfigPlanCard.isFullyShown(try plan({ _ in }, plan: { $0["other_sections"] = "policy" })))
        #expect(try plan({ _ in }, plan: { $0["policy"] = 1 }).hasUnknownMembers)
        // A plan that can't be shown in full offers Decline only.
        #expect(!ConfigPlanCard.isFullyShown(try plan({ $0["new"] = "on\u{202E}ffo" })))
    }

    @Test func aDuplicatedProjectIdShowsTheIdNotAName() {
        let directory = AgentCreatureDirectory()
        func agent(_ id: String) -> AgentCreatureDirectory.Agent {
            .init(agentID: id, name: id, harness: "h", session: id, creature: nil)
        }
        directory.update([agent("a"), agent("b"), agent("c")], projects: [
            "a": ProjectInformation(id: "shared", name: "Website"),
            "b": ProjectInformation(id: "shared", name: "Other site"),
            "c": ProjectInformation(id: "spoof", name: "Web\u{202E}site"),
        ])
        #expect(ConfigPlanCard.projectName("shared", directory: directory) == "shared")
        #expect(ConfigPlanCard.projectName("spoof", directory: directory) == "spoof")
    }

    @Test func approveSignsTheShownCardAndAnswersAsTheSampleDoes() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        let model = harness.store.configPlanModel(for: record)
        #expect(model.offersApprove(record, store: harness.store))
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await model.approve(record, store: harness.store)
        #expect(model.notice == nil)
        #expect(harness.maker.signatures == 1)
        let answers = await harness.client.calls(.consentAnswer)
        #expect(answers.count == 1)
        let sent = try #require(answers.first)
        let sample = try Self.sent("approve")
        #expect(Set(sent.keys) == Set(sample.keys))
        for key in ["elicitationId", "choiceId", "clientFeatures", "expectedRound"] {
            #expect(sameJSON(sent[key]!, sample[key]!), "\(key)")
        }
        let (bytes, signature) = try Self.sentStatement(sent)
        let facts = try ConfigConsentKeyTests.facts("status_registered")
        let expected = ConfigConsentStatement(
            facts: facts, card: .init(elicitationID: "el_1", round: 0, planDigest: "fake-plan-digest", baseRevision: "42"),
            decision: .approved, issuedAtMs: 20_000)
        #expect(bytes == expected.canonicalBytes)
        let publicKey = try SecretSoftwareSigner(seed: ConfigConsentSamples.testKeySeed()).publicKeyX963()
        #expect(SecretSignature.isValid(signature, for: bytes, publicKey: publicKey))
        #expect(harness.store.localState(id: record.id) == .answeredHere)
    }

    @Test func aRoundChangedBeforeFaceIDSendsNothing() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        let model = harness.store.configPlanModel(for: record)
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard { $0["round"] = 1 })))
        await model.approve(record, store: harness.store)
        #expect(harness.maker.signatures == 0)
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
        // The notice is on the model the card draws now, for the new round.
        let reopened = try #require(harness.store.records[record.id])
        #expect(reopened.round == 1)
        #expect(harness.store.configPlanModel(for: reopened).notice == ConfigPlanCard.changed)
    }

    @Test func aDigestChangedDuringFaceIDSendsNothing() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        let model = harness.store.configPlanModel(for: record)
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard { card in
            var plan = card["configPlan"] as! [String: Any]
            plan["plan_digest"] = "another-plan-digest"
            card["configPlan"] = plan
        })))
        await model.approve(record, store: harness.store)
        #expect(harness.maker.signatures == 1)
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
        #expect(model.notice == ConfigPlanCard.changed)
    }

    @Test func withoutAKeyRegistrationThereIsNoApprove() async throws {
        let harness = try await Self.harness(registered: false)
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        let model = harness.store.configPlanModel(for: record)
        #expect(model.approveBlocker(record, store: harness.store) == ConfigPlanCard.noKeyLine(computer: "the computer"))
        #expect(!model.offersApprove(record, store: harness.store))
        await model.approve(record, store: harness.store)
        #expect(await harness.client.requests.isEmpty)
        #expect(harness.maker.signatures == 0)
    }

    @Test func aLostApprovalReplySettlesFromTheTransportsRecord() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentAnswer, .lost)
        // Status, then two card reads: the answer is the fourth request.
        let approved = try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, "approve.json")["reply"] as? [String: Any])
        await harness.client.record(effect: "effect-3", ConfigConsentSamples.envelope(try #require(approved["result"])))
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        #expect(harness.store.localState(id: record.id) == .answeredHere)
    }

    @Test func aLostApprovalReplyWithNoRecordSettlesByReadingTheCard() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        await harness.client.script(.consentAnswer, .lost)
        let approved = try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, "approve.json")["reply"] as? [String: Any])
        let settled = try #require((approved["result"] as? [String: Any])?["elicitation"])
        await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(settled)))
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        #expect(harness.store.localState(id: record.id) == .answeredHere)
    }

    @Test func declineFollowsTheSampleWithoutFaceID() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.card("phone-get"), in: harness)
        await harness.client.script(.consentAnswer, try Self.reply("decline"))
        await harness.store.declineConfigPlan(record)
        let answers = await harness.client.calls(.consentAnswer)
        let sample = try Self.sent("decline")
        #expect(answers.count == 1 && sameJSON(answers.first ?? [:], sample))
        #expect(harness.maker.signatures == 0)
        #expect(await harness.client.calls(.consentGet).isEmpty)
        #expect(ConfigPlanCard.status(record, store: harness.store) == ConfigPlanCard.declined)
    }

    @Test func aReopenedCardOffersApproveAgainWithANewSignatureAndTime() async throws {
        let harness = try await Self.harness()
        let initial = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        for _ in 0..<2 {
            await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard())))
        }
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await harness.store.configPlanModel(for: initial).approve(initial, store: harness.store)
        #expect(!harness.store.configPlanModel(for: initial).offersApprove(initial, store: harness.store))
        // The computer couldn't verify it and the card reopened.
        let reopenedCard = try ConfigConsentSamples.typedCard { card in
            card["round"] = 1
            card["answerSeq"] = 1
            card["unverified"] = ["code": "signature", "reported_at_ms": 10_000]
        }
        let reopened = try Self.show(reopenedCard, in: harness)
        let model = harness.store.configPlanModel(for: reopened)
        #expect(model.round == 1)
        #expect(model.offersApprove(reopened, store: harness.store))
        harness.clock.date = Date(timeIntervalSince1970: 30)
        for _ in 0..<2 { await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(reopenedCard))) }
        await harness.client.script(.consentAnswer, try Self.reply("second-answer"))
        await model.approve(reopened, store: harness.store)
        #expect(harness.maker.signatures == 2)
        let answers = await harness.client.calls(.consentAnswer)
        #expect(answers.count == 2)
        let first = try Self.sentStatement(answers[0]), second = try Self.sentStatement(answers[1])
        #expect(first.signature != second.signature)
        // Each answer names the round it was approved in.
        #expect(answers.map { $0["expectedRound"] as? UInt64 } == [0, 1])
        let signedRounds = try [first.bytes, second.bytes].map { bytes in
            try #require((JSONSerialization.jsonObject(with: bytes) as? [String: String])?["round"])
        }
        #expect(signedRounds == ["0", "1"])
        let issued = try [first.bytes, second.bytes].map { bytes in
            try #require((JSONSerialization.jsonObject(with: bytes) as? [String: String])?["issued_at_ms"])
        }
        #expect(issued == ["20000", "30000"])
        #expect(harness.store.localState(id: reopened.id) == .answeredHere)
    }

    static func served(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> ConfigConsentClient.Reply {
        .body(ConfigConsentSamples.envelope(try ConfigConsentSamples.typedCard(edit: edit)))
    }

    /// The same digest and revision with a different change drawn: before
    /// Face ID nothing is signed, after it nothing is sent.
    @Test func aChangeRedrawnUnderTheSameDigestSendsNothing() async throws {
        func edited(_ card: inout [String: Any]) {
            var plan = card["configPlan"] as! [String: Any]
            var changes = plan["changes"] as! [[String: Any]]
            changes[0]["new"] = false
            plan["changes"] = changes
            card["configPlan"] = plan
        }
        let before = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: before)
        await before.client.script(.consentGet, try Self.served(edited))
        await before.store.configPlanModel(for: record).approve(record, store: before.store)
        #expect(before.maker.signatures == 0)
        #expect(await before.client.calls(.consentAnswer).isEmpty)

        let after = try await Self.harness()
        let shown = try Self.show(ConfigConsentSamples.typedCard(), in: after)
        await after.client.script(.consentGet, try Self.served())
        await after.client.script(.consentGet, try Self.served(edited))
        await after.store.configPlanModel(for: shown).approve(shown, store: after.store)
        #expect(after.maker.signatures == 1)
        #expect(await after.client.calls(.consentAnswer).isEmpty)
        #expect(after.store.configPlanModel(for: shown).notice == ConfigPlanCard.changed)
    }

    /// A change in the settings files waits until somebody answers it, so its
    /// card comes without an end.
    @Test func aCardWithoutAnEndCanBeApproved() async throws {
        let harness = try await Self.harness()
        let card = try ConfigConsentSamples.typedCard { $0["expiresAtMs"] = nil }
        let record = try Self.show(card, in: harness)
        #expect(record.expiresAtMs == nil && !harness.store.configPlanExpired(record))
        #expect(ConfigPlanCard.status(record, store: harness.store) == nil)
        let model = harness.store.configPlanModel(for: record)
        #expect(model.offersApprove(record, store: harness.store))
        for _ in 0..<2 { await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(card))) }
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await model.approve(record, store: harness.store)
        #expect(harness.maker.signatures == 1)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        #expect(harness.store.localState(id: record.id) == .answeredHere)
    }

    @Test func aCardExpiredAtTheSecondReadSendsNothing() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentGet, try Self.served { $0["expiresAtMs"] = 1_000 })
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(harness.maker.signatures == 1)
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
    }

    /// The card is read again before signing and after it. A card the
    /// computer no longer has is closed at either read, so its choices can't
    /// be sent; a read that times out only stops this approval and leaves the
    /// card open as it was shown.
    @Test(arguments: [false, true], [false, true])
    func aCardGoneOrUnreadAtAReadSendsNothing(afterSigning: Bool, gone: Bool) async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        if afterSigning { await harness.client.script(.consentGet, try Self.served()) }
        await harness.client.script(.consentGet, gone ? .refusal("elicitation_not_found") : .timedOut)
        let model = harness.store.configPlanModel(for: record)
        await model.approve(record, store: harness.store)
        #expect(harness.maker.signatures == (afterSigning ? 1 : 0))
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
        if gone {
            #expect(harness.store.localState(id: record.id) == .gone)
            #expect(!harness.store.pending.contains { $0.id == record.id })
            #expect(!harness.store.canAnswer(record))
        } else {
            #expect(harness.store.localState(id: record.id) == .none)
            #expect(harness.store.records[record.id] == record)
            #expect(harness.store.canAnswer(record))
            #expect(model.offersApprove(record, store: harness.store))
        }
    }

    @Test func aCancelledFaceIDOrAFailedSignerSendsNothing() async throws {
        for (refusal, notice) in [(SecretSigningKeyState.authenticationRefused, ConfigPlanCard.cancelled),
                                  (.corruptStoredKey, ConfigPlanCard.keyFailed)] {
            let harness = try await Self.harness()
            let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
            harness.maker.signingRefusal = refusal
            await harness.client.script(.consentGet, try Self.served())
            let model = harness.store.configPlanModel(for: record)
            model.ownerCheck = .faceID
            await model.approve(record, store: harness.store)
            #expect(await harness.client.calls(.consentAnswer).isEmpty)
            #expect(model.notice == notice)
            #expect(model.offersApprove(record, store: harness.store))
        }
    }

    /// Cingulate's refusal is shown on the card; the signed bytes are never resent.
    @Test func aBusyStoreRefusalIsNotResent() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentAnswer, .refusal("store_busy"))
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await harness.client.script(.consentGet, try Self.served())
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        #expect(harness.store.failure?.text == ConfigPlanCard.notAccepted)
        #expect(harness.store.localState(id: record.id) != .answeredHere)
    }

    /// When no facts are kept for the live session (the keychain was locked
    /// when it started), the card reads the status again.
    @Test func missingFactsAreReadAgainWhenTheCardNeedsThem() async throws {
        let harness = try await Self.harness(registered: false)
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        #expect(!harness.store.configPlanModel(for: record).offersApprove(record, store: harness.store))
        await harness.client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        #expect(await harness.store.currentConfigPlanRegistration(record) != nil)
        #expect(harness.store.configPlanModel(for: record).offersApprove(record, store: harness.store))
        // A registration from an older session is read again, not signed with.
        await harness.client.setSession(2)
        #expect(await harness.store.currentConfigPlanRegistration(record, refreshing: false) == nil)
        await harness.client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        #expect(await harness.store.currentConfigPlanRegistration(record)?.session == 2)
    }

    /// Settings may send only the card's own decline: the `decline`
    /// id, served as a decline, among the card's options.
    @Test func settingsSendOnlyTheCardsOwnDecline() async throws {
        func option(_ id: String, _ effect: String) throws -> ElicitationRecord.Option {
            let card = try ConfigConsentSamples.typedCard { $0["options"] = [["id": id, "effect": effect, "label": id]] }
            return try #require(try ElicitationRecord(wire: card).options.first)
        }
        let refused: [(String, [String: Any], ElicitationRecord.Option)] = [
            ("approve served as a decline", ["options": [["id": "approve", "effect": "decline", "label": "Approve"],
                                                          ["id": "decline", "effect": "decline", "label": "Decline"]]],
             try option("approve", "decline")),
            ("another id served as a decline", ["options": [["id": "other", "effect": "decline", "label": "Other"]]],
             try option("other", "decline")),
            ("a decline the card doesn't offer", ["options": [["id": "approve", "effect": "choose", "label": "Approve"]]],
             try option("decline", "decline")),
            ("decline served as a choice", ["options": [["id": "decline", "effect": "choose", "label": "Decline"]]],
             try option("decline", "choose")),
        ]
        for (name, edit, tapped) in refused {
            let harness = try await Self.harness()
            let card = try Self.show(ConfigConsentSamples.typedCard { card in
                for (key, value) in edit { card[key] = value }
            }, in: harness)
            await harness.client.script(.consentAnswer, try Self.reply("decline"))
            #expect(!ElicitationStore.isConfigPlanDecline(tapped, on: card), "\(name)")
            expectSpecializedApprovalScreen(card, in: harness.store, body: ConfigPlanCardView.self)
            if card.option(id: "decline")?.effect != .decline {
                await harness.store.declineConfigPlan(card)
            }
            #expect(await harness.client.calls(.consentAnswer).isEmpty, "\(name)")
        }
        let harness = try await Self.harness()
        let card = try Self.show(ConfigConsentSamples.card("phone-get"), in: harness)
        await harness.client.script(.consentAnswer, try Self.reply("decline"))
        await harness.store.declineConfigPlan(card)
        let answers = await harness.client.calls(.consentAnswer)
        let sample = try Self.sent("decline")
        #expect(answers.count == 1)
        #expect(sameJSON(try #require(answers.first), sample))
    }

    /// A disabled signing registry doesn't add to this build's reader features.
    @Test func aDisabledRegistryDeclinesWithTheReaderFeatures() async throws {
        let (registry, _) = try ConfigConsentKeyTests.registry(enabled: false)
        let client = ConfigConsentClient()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 20) }, configConsent: registry)
        let card = try ElicitationRecord(wire: ConfigConsentSamples.card("phone-get"))
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        await client.script(.consentAnswer, try Self.reply("decline"))
        await store.declineConfigPlan(card)
        let sent = try #require(await client.calls(.consentAnswer).first)
        #expect(sameJSON(try #require(sent["clientFeatures"]), CingulateClientFeatures.declared))
        #if targetEnvironment(simulator)
        #expect(!((sent["clientFeatures"] as? [String]) ?? []).contains(ConfigPlanCard.feature))
        #endif
    }

    /// The typed-section samples read through the production decoder.
    @Test func theSectionSamplesDecode() throws {
        let all = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("change-all-sections")).configPlan)
        let sections = all.sections
        #expect(!sections.unreadable && !all.hasUnknownMembers)
        #expect(sections.apply == ConfigPlanCard.Apply(rollbackTo: nil, modules: [ConfigPlanCard.ModuleApply(
            moduleID: "example-module", transition: .moduleRestart, wholeGeneration: true, waitsForNextStart: false,
            waitsForDaemonRestart: false, deferredLiveFields: ["settings.enabled"])], reviewReconciles: true))
        #expect(sections.affectedProjects == ["example-project"])
        #expect(sections.policyChanges == [
            .declaration(moduleID: "example-module", entries: [.init(key: "read", old: .shown("not set"), new: .shown("true"))]),
            .ownSettings(nil),
            .reviewedProgram(moduleID: "example-module", old: nil, new: "bin/tool"),
        ])
        #expect(sections.launchManifests == [ConfigPlanCard.LaunchManifest(
            moduleID: "example-module", origin: "project", programs: [ConfigPlanCard.ProgramChange(
                input: "bin/tool", old: nil, new: ConfigPlanCard.Launch(program: "bin/tool", arguments: ["--safe"]))])])
        // Subconscious's own settings file can't be shown, so these are Decline-only.
        #expect(!ConfigPlanCard.isFullyShown(all))
        let rollback = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("rollback")).configPlan)
        #expect(rollback.sections.apply?.rollbackTo == "41")
        #expect(!ConfigPlanCard.isFullyShown(rollback))
        // A program-only or settings-file-only plan can be shown in full.
        let program = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("program-only")).configPlan)
        #expect(program.changes.isEmpty && ConfigPlanCard.isFullyShown(program))
        let layer = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("layer-file-only")).configPlan)
        #expect(layer.sections.policyChanges == [.layerFile(
            moduleID: "example-module", layer: "user",
            old: .file(bytes: 42, sha256: String(repeating: "a", count: 64)), new: .absent)])
        #expect(ConfigPlanCard.isFullyShown(layer))
        // Without the hidden file, the all-sections plan can be approved.
        var body = try #require(ConfigConsentSamples.phoneCard("change-all-sections")["configPlan"] as? [String: Any])
        body["policy_changes"] = (body["policy_changes"] as! [[String: Any]]).filter { $0["kind"] as? String != "subc_jsonc" }
        #expect(ConfigPlanCard.isFullyShown(try #require(ConfigPlanCard.plan(wire: body))))
    }

    /// The plans Cingulate refuses to file are Decline-only here too, in
    /// case one ever reaches the phone.
    @Test func everyRefusedFilingIsDeclineOnly() throws {
        for name in ["unknown-transition", "over-cap-list", "missing-apply", "empty-plan", "malformed-layer-file-old"] {
            let params = try ConfigConsentSamples.json(ConfigConsentSamples.plan, name + ".json")["params"] as? [String: Any]
            let plan = ConfigPlanCard.plan(wire: params?["config_plan"])
            #expect(plan.map { !ConfigPlanCard.isFullyShown($0) } ?? true, "\(name)")
        }
        // Any other_sections left on a typed plan keeps it Decline-only.
        var body = try #require(ConfigConsentSamples.phoneCard("program-only")["configPlan"] as? [String: Any])
        body["other_sections"] = ["future": ["x": 1]]
        #expect(!ConfigPlanCard.isFullyShown(try #require(ConfigPlanCard.plan(wire: body))))
        // So does an unknown member inside a section.
        var apply = try #require(body["apply"] as? [String: Any])
        body["other_sections"] = nil
        apply["scope"] = "all"
        body["apply"] = apply
        #expect(!ConfigPlanCard.isFullyShown(try #require(ConfigPlanCard.plan(wire: body))))
    }

    @Test func theSectionsReadInPlainWords() throws {
        let plan = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("change-all-sections")).configPlan)
        let blocks = ConfigPlanCard.sectionBlocks(plan.sections, computer: "Studio") { $0 == "example-project" ? "Website" : $0 }
        #expect(blocks.map(\.label) == ["How it applies", "Projects affected", "Permissions and programs", "How modules start"])
        let text = blocks.flatMap { block in block.rows.flatMap { [$0.title].compactMap { $0 } + $0.lines.map(\.text) } }
        #expect(text == [
            "Example module", "Restarts the module", "All of the module's new settings take effect together.",
            "Held until then: settings.enabled",
            "Afterwards, the computer applies the new module settings. Modules may start, stop or restart to match them.",
            "Website",
            "Example module permissions", "read: not set → true",
            "CortexKit's own settings", "Changes. Its contents are hidden, so they can't be shown here.",
            "Example module approved program", "none → bin/tool",
            "Example module, from Project setting", "bin/tool: not set → bin/tool --safe",
        ])
        let rollback = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("rollback")).configPlan)
        #expect(ConfigPlanCard.sectionBlocks(rollback.sections, computer: "Studio") { $0 }.first?.rows.first?.lines.first?.text
            == "Rolls the settings back to revision 41.")
        let layer = try #require(try ElicitationRecord(wire: ConfigConsentSamples.phoneCard("layer-file-only")).configPlan)
        let layerBlock = ConfigPlanCard.sectionBlocks(layer.sections, computer: "Studio") { $0 }
            .first { $0.label == "Permissions and programs" }
        #expect(layerBlock?.rows == [ConfigPlanCard.Row(title: "Example module user settings file", lines: [
            .init(text: "42 bytes (aaaaaaaa…) → removed", style: .value), .init(text: "No setting changes.", style: .detail),
        ])])
        #expect(ConfigPlanCard.transitionWords(.daemonRestart, computer: "Studio") == "Restarts CortexKit on Studio")
        #expect(ConfigPlanCard.transitionWords(.nextStart, computer: "Studio") == "Applies the next time the module starts")
    }

    /// A program-only card is approved through the same path, naming its round.
    @Test func aProgramOnlyCardCanBeApproved() async throws {
        let harness = try await Self.harness()
        let card = try ConfigConsentSamples.phoneCard("program-only")
        let record = try Self.show(card, in: harness)
        let model = harness.store.configPlanModel(for: record)
        #expect(model.offersApprove(record, store: harness.store))
        for _ in 0..<2 { await harness.client.script(.consentGet, .body(ConfigConsentSamples.envelope(card))) }
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await model.approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).first?["expectedRound"] as? UInt64 == 0)
    }

    /// `round_changed`: nothing more is sent, the card is read again, and
    /// the sentence lands on the model for the round the card is in now.
    @Test func aChangedRoundSendsNothingMoreAndRereadsTheCard() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentAnswer, try Self.reply("stale-round"))
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await harness.client.script(.consentGet, try Self.served { $0["round"] = 1 })
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        #expect(await harness.client.calls(.consentGet).count == 3)
        let current = try #require(harness.store.records[record.id])
        #expect(current.round == 1)
        #expect(harness.store.configPlanModel(for: current).notice == ConfigPlanCard.changed)
        #expect(harness.store.localState(id: record.id) != .answeredHere)
        #expect(harness.store.configPlanModel(for: current).offersApprove(current, store: harness.store))
    }

    /// `statement_reused` is final for that attempt: nothing is sent again,
    /// and the card is read again.
    @Test func aReusedStatementIsNotSentAgain() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentAnswer, try Self.reply("statement-reused"))
        await harness.client.script(.consentAnswer, try Self.reply("approve"))
        await harness.client.script(.consentGet, try Self.served())
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        #expect(await harness.client.calls(.consentGet).count == 3)
        #expect(harness.store.configPlanModel(for: record).notice == ConfigPlanCard.statementReused)
        #expect(harness.store.localState(id: record.id) != .answeredHere)
    }

    /// A lost reply the transport recorded as `round_changed` settles the
    /// same way, by reading, never by sending again.
    @Test func aLostReplyRecordedAsAChangedRoundIsNotResent() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.typedCard(), in: harness)
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentGet, try Self.served())
        await harness.client.script(.consentAnswer, .lost)
        await harness.client.script(.consentGet, try Self.served { $0["round"] = 1 })
        let stale = try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, "stale-round.json")["reply"] as? [String: Any])
        // Status, then two card reads: the answer is the fourth request.
        await harness.client.record(effect: "effect-3", ConfigConsentSamples.envelope(try #require(stale["result"])))
        await harness.store.configPlanModel(for: record).approve(record, store: harness.store)
        #expect(await harness.client.calls(.consentAnswer).count == 1)
        let current = try #require(harness.store.records[record.id])
        #expect(harness.store.configPlanModel(for: current).notice == ConfigPlanCard.changed)
    }

    /// A decline names the round it was shown in, too.
    @Test func aDeclineNamesItsRound() async throws {
        let harness = try await Self.harness()
        let record = try Self.show(ConfigConsentSamples.card("phone-reopened"), in: harness)
        #expect(record.round == 1)
        await harness.client.script(.consentAnswer, try Self.reply("decline"))
        await harness.store.declineConfigPlan(record)
        #expect(await harness.client.calls(.consentAnswer).first?["expectedRound"] as? UInt64 == 1)
    }

    @Test func theRefusalRepliesReadThroughTheProductionParser() throws {
        for (name, expected) in [("stale-round", ElicitationAnswerOutcome.roundChanged(currentRound: 1)),
                                 ("statement-reused", .statementReused)] {
            let reply = try #require(ConfigConsentSamples.json(ConfigConsentSamples.plan, name + ".json")["reply"] as? [String: Any])
            let body = try FedManagementClient.decodeReply(
                body: ConfigConsentSamples.envelope(try #require(reply["result"])), method: FedOperation.consentAnswer.rawValue)
            #expect(try ElicitationReplyParser.answerOutcome(data: body) == expected)
        }
    }

    @Test func theWordsNameTheComputerAndTheProject() {
        #expect(ConfigPlanCard.noKeyLine(computer: "Studio")
            == "This phone isn't set up to approve settings changes on Studio yet. You can still decline.")
        #expect(ConfigPlanCard.applyWords("daemon_restart", computer: "Studio") == "Applies when CortexKit restarts on Studio")
        #expect(ConfigPlanCard.applyWords("next_supervision", computer: "Studio") == "Applies the next time the module starts")
        #expect(ConfigPlanCard.applyWords("route_rebind", computer: "Studio") == "Applies when the module reconnects")
        #expect(ConfigPlanCard.applyWords("new_sessions", computer: "Studio") == "Applies to new chats")
        #expect(ConfigPlanCard.sourceWords("user") == "Your setting")
        let directory = AgentCreatureDirectory()
        func agent(_ id: String) -> AgentCreatureDirectory.Agent {
            .init(agentID: id, name: id, harness: "h", session: id, creature: nil)
        }
        directory.update([agent("a"), agent("b")], projects: [
            "a": ProjectInformation(id: "named", name: "Website", roots: ["/work/site"]),
            "b": ProjectInformation(id: "folder", roots: ["/work/api-server"]),
        ])
        #expect(ConfigPlanCard.projectName("named", directory: directory) == "Website")
        #expect(ConfigPlanCard.projectName("folder", directory: directory) == "api-server")
        #expect(ConfigPlanCard.projectName("unknown-project", directory: directory) == "unknown-project")
    }

    /// The line above the card names the computer, like the title, and
    /// never the card's requester text.
    @Test func theLineAboveTheCardNamesTheComputer() throws {
        #expect(ConfigPlanCard.fromLine(computer: "Studio") == "From Studio")
        #expect(ConfigPlanCard.fromLine(computer: nil) == "From the computer")
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Alfonso/Elicitations/ElicitationScreen.swift"),
            encoding: .utf8)
        #expect(source.contains("""
                    if record.isConfigPlan {
                        return AskAsker(title: ConfigPlanCard.fromLine(computer: computerName(record, in: computerNames)), creature: nil, tint: .neutral)
                    }
            """))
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
