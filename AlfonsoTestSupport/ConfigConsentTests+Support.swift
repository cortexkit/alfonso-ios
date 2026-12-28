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
    static let fixtures = TestFolders.fixtures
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
