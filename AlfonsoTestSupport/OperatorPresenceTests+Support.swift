import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

enum PresenceWireFixture {
    static let id = "00000000000000000000000000000010"
    static let computer = String(repeating: "01", count: 32)
    static let fingerprint = "75877bb41d393b5fb8455ce60ecd8dda"
    static let pairing = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1"
    static let expiry: UInt64 = 4_102_444_800_000
    static let facts = ConfigConsentComputerFacts(computer: computer, deviceFingerprint: fingerprint, pairingID: pairing)
    static let asker = "example-module"
    static let summary = "Confirm this action ✓"

    static func cases() throws -> [String: Any] {
        let url = TestFolders.fixtures
            .appendingPathComponent("callosum-presence-v1/cases.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func request(id: String? = nil, summary: String? = nil, expiryText: String? = nil) throws -> Data {
        var notice = try #require(cases()["notice"] as? [String: Any])
        if let id { notice["request_id"] = id }
        if let summary { notice["summary"] = summary }
        if let expiryText { notice["expires_at_ms"] = expiryText }
        return try JSONSerialization.data(withJSONObject: notice)
    }

    static func ended(id: String? = nil, reason: String? = nil) throws -> Data {
        var notice = try #require(cases()["end_notice"] as? [String: Any])
        if let id { notice["request_id"] = id }
        if let reason { notice["ended"] = reason }
        return try JSONSerialization.data(withJSONObject: notice)
    }

    static func replay() throws -> [Data] {
        let opened = try #require(cases()["reopened_watch"] as? [String: Any])
        let notices = try #require(opened["notices"] as? [[String: Any]])
        return try notices.map { try JSONSerialization.data(withJSONObject: $0) }
    }

    static func answer(_ name: String) throws -> [String: String] {
        try #require(cases()[name] as? [String: String])
    }

    /// A refusal as SubcFed delivers one: Connected Devices answers a
    /// refused operation it serves itself with an error frame, which SubcFed
    /// throws as a module error before any body, keeping the frame's detail.
    struct Refusal {
        let error: FedFailure
        let code: String
        let sentence: String
        let message: String
        let reason: String?
    }

    static func refusals() throws -> [Refusal] {
        let cases = try #require(cases()["answer_refusals"] as? [String: [String: Any]])
        #expect(Set(cases.keys) == ["canonical", "expired", "members", "signature", "unknown", "value"])
        let published: [Refusal] = try cases.keys.sorted().map { name in
            let frame = try #require(cases[name]?["error"] as? [String: Any])
            let code = try #require(frame["code"] as? String)
            let message = try #require(frame["message"] as? String)
            let detail = try frame["detail"].map {
                try JSONDecoder().decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: $0))
            }
            let error = FedFailure.moduleError(code: code, message: message, detail: detail)
            switch name {
            case "expired":
                return Refusal(error: error, code: "fed_presence_expired", sentence: "The request expired before your answer arrived.",
                               message: message, reason: nil)
            case "unknown":
                return Refusal(error: error, code: "fed_presence_unknown", sentence: "This request was already answered or withdrawn.",
                               message: message, reason: nil)
            default:
                return Refusal(error: error, code: "fed_presence_bad_statement", sentence: "Studio couldn't check this phone's answer.",
                               message: message, reason: name)
            }
        }
        return published + [Refusal(error: .moduleError(code: "fed_busy", message: "server words must not be used"),
                                    code: "fed_busy", sentence: "Couldn't send your answer.",
                                    message: "server words must not be used", reason: nil)]
    }
}

actor PresenceTestComputer: ManagementClient {
    struct Call: Equatable {
        let method: String
        let keys: [String]
        let text: [String: String]
    }

    private let updates = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let session = Synchronization.Mutex<UInt64?>(1)
    /// What this computer lists in its hello on each session.
    private let features: [UInt64: Set<String>]
    private var offered: Bool
    private var refusals: [FedSubscriptionFailure] = []
    private let opener = PresenceWatchOpener()
    // Connected Devices answers `presence.answer` with the bare object.
    private var answer: Result<Data, any Error> = .success(Data("{}".utf8))
    private var outcomes: [Result<Data, any Error>] = []
    private var replacementAtDispatch: UInt64?
    private(set) var catalogChecks = 0
    private(set) var watches: [ScriptedWatch] = []
    private(set) var opens: [Call] = []
    private(set) var writes: [Call] = []
    private(set) var attempts = 0
    private(set) var lookups: [String] = []
    private(set) var dispatchVetoes = 0
    private(set) var untrackedCalls = 0

    init(offered: Bool = true, features: [UInt64: Set<String>] = [:]) {
        self.offered = offered
        self.features = features
    }

    func setOffered(_ offered: Bool) {
        self.offered = offered
        updates.continuation.yield()
    }

    private func availability() -> OperatorPresenceWatchAvailability {
        catalogChecks += 1
        return offered ? .offered : .notOffered
    }

    nonisolated func computer(id: String = PresenceWireFixture.computer, name: String = "Studio") -> OperatorPresenceService.Computer {
        .init(id: id, name: name, identity: ObjectIdentifier(self), client: self,
              availability: { await self.availability() }, changes: { self.updates.stream },
              openWatch: { try await self.openPresenceWatch() }, liveSession: { self.liveSession() })
    }

    nonisolated func liveSession() -> UInt64? { session.withLock { $0 } }

    func refuseOpens(_ errors: [FedSubscriptionFailure]) { refusals = errors }
    func reconnect() { session.withLock { $0 = 2 } }

    private func openPresenceWatch() async throws -> OperatorPresenceSubscription {
        guard let session = liveSession() else { throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost) }
        return try await opener.open(session: session, peerFeatures: features[session] ?? [],
                                     current: { self.liveSession() }) { params in
            try await self.watch(method: FedOperation.presenceWatch.rawValue, params: params)
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        opens.append(Call(method: method, keys: params.keys.sorted(), text: params.compactMapValues { $0 as? String }))
        if !refusals.isEmpty { throw refusals.removeFirst() }
        let watch = ScriptedWatch()
        watches.append(watch)
        return watch
    }

    private var statusReply: Data?
    private(set) var statusReads: [Call] = []
    func expectStatus(_ reply: Data) { statusReply = reply }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        untrackedCalls += 1
        if let statusReply, method == FedOperation.presenceRequestStatus.rawValue {
            self.statusReply = nil
            statusReads.append(Call(method: method, keys: params.keys.sorted(), text: params.compactMapValues { $0 as? String }))
            return try FedManagementClient.decodeReply(body: statusReply, method: method)
        }
        throw ManagementCallError(message: "Unexpected untracked call")
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        attempts += 1
        if let replacementAtDispatch { session.withLock { $0 = replacementAtDispatch } }
        guard dispatchAllowed?() == true else {
            dispatchVetoes += 1
            throw UndispatchedCallError(ManagementDispatchVeto())
        }
        if case .failure(let error) = answer,
           ((error as? ManagementTrackedCallError)?.underlying ?? error).provedNotSent { throw error }
        writes.append(Call(method: method, keys: params.keys.sorted(), text: params.compactMapValues { $0 as? String }))
        let body = try FedManagementClient.decodeReply(body: answer.get(), method: method)
        return ManagementTrackedReply(body: body, effect: nil)
    }

    func settle(_ outcomes: [Result<Data, any Error>]) { self.outcomes = outcomes }
    func respond(_ answer: Result<Data, any Error>) { self.answer = answer }
    func replaceSessionAtDispatch() { replacementAtDispatch = 2 }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append(effect)
        guard !outcomes.isEmpty else { throw FedFailure.indeterminateMutation }
        return try outcomes.removeFirst().get()
    }
}

/// The phone's date and its monotonic clock, each moved by hand and without
/// moving the other.
final class PresenceTestClock: Sendable {
    private let date: Synchronization.Mutex<Date>
    private let monotonic = Synchronization.Mutex(ContinuousClock.now)
    /// Sleepers parked before they read the clock, while `holdSleepers()` is on.
    private let parked = Synchronization.Mutex<[CheckedContinuation<Void, Never>]?>(nil)
    private let sleeping = Synchronization.Mutex<[Date]>([])

    init(now: Date) { date = .init(now) }
    func now() -> Date { date.withLock { $0 } }
    func set(_ now: Date) { date.withLock { $0 = now } }
    func count(_ time: Duration) { monotonic.withLock { $0 += time } }

    /// Whether somebody has begun to sleep until this moment.
    func hasSleeper(until date: Date) -> Bool { sleeping.withLock { $0.contains(date) } }

    /// Makes every later sleeper wait before it reads the clock, as one that
    /// starts late on a busy machine does.
    func holdSleepers() { parked.withLock { $0 = [] } }
    var parkedSleepers: Int { parked.withLock { $0?.count ?? 0 } }
    func releaseSleepers() {
        let waiting = parked.withLock { list -> [CheckedContinuation<Void, Never>] in
            defer { list = nil }
            return list ?? []
        }
        for sleeper in waiting { sleeper.resume() }
    }

    private func waitIfHeld() async {
        await withCheckedContinuation { continuation in
            let held = parked.withLock { list -> Bool in
                guard list != nil else { return false }
                list?.append(continuation)
                return true
            }
            if !held { continuation.resume() }
        }
    }

    var timing: OperatorPresenceService.Timing {
        .init(now: { self.now() }, monotonicNow: { self.monotonic.withLock { $0 } }, sleepUntilCountdown: { end in
            while self.monotonic.withLock({ $0 }) < end { try await Task.sleep(for: .milliseconds(5)) }
        }, sleep: { duration in
            await self.waitIfHeld()
            let parts = duration.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            let wake = self.now().addingTimeInterval(seconds)
            while self.now() < wake { try await Task.sleep(for: .milliseconds(5)) }
        }, sleepUntil: { date in
            await self.waitIfHeld()
            self.sleeping.withLock { $0.append(date) }
            while self.now() < date { try await Task.sleep(for: .milliseconds(5)) }
        })
    }
}

actor RecordingPresenceSigner: ContextualApprovalSigner {
    private let signer: SecretSoftwareSigner
    private let hold: Bool
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var signed: [(statement: Data, signature: Data)] = []
    private(set) var finishedCancelled = false
    private(set) var reviewContext: ApprovalAuthenticationContext?
    var signingIsHeld: Bool { waiting != nil }

    init(hold: Bool = false) throws {
        signer = try SecretSoftwareSigner(seed: Data(repeating: 1, count: 32))
        self.hold = hold
    }

    nonisolated func publicKeyX963() throws(SecretFault) -> Data { try signer.publicKeyX963() }

    func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data {
        reviewContext = context
        return try await sign(bytes, reason: context.value.localizedReason)
    }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        if hold { await withCheckedContinuation { waiting = $0 } }
        let signature = try await signer.sign(bytes, reason: reason)
        finishedCancelled = Task.isCancelled
        signed.append((bytes, signature))
        return signature
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}
