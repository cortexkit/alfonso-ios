import CoreFoundation
import CryptoKit
import Foundation
import SubcFed

package struct SessionSetupTimings: Sendable, Equatable {
    package let helloMs: Int64
    package let appAttestMs: Int64?
    package let localCatalogSentMs: Int64
    package let peerCatalogAppliedMs: Int64
    package let readyMs: Int64
    package let localCatalogBytes: Int
    package let peerCatalogBytes: Int

    package init(_ timings: FedSessionEstablishmentTimings) {
        let start = Int64(clamping: timings.transportReadyAtMs)
        func elapsed(_ milestone: UInt64) -> Int64 { Int64(clamping: milestone) - start }
        helloMs = elapsed(timings.peerHelloReceivedAtMs)
        appAttestMs = timings.appAttestReturnedAtMs.map(elapsed)
        localCatalogSentMs = elapsed(timings.localCatalogSentAtMs)
        peerCatalogAppliedMs = elapsed(timings.peerCatalogAppliedAtMs)
        readyMs = elapsed(timings.readyPublishedAtMs)
        localCatalogBytes = timings.localCatalogBytes
        peerCatalogBytes = timings.peerCatalogBytes
    }
}

/// A private, bounded history of phone-side connection decisions. Recording only
/// hands an event to the queue; encoding, hashing and disk access happen there.
package final class ConnectionLog: @unchecked Sendable {
    package enum Process: String, Sendable { case app, share }
    package enum Phase: String, Sendable { case active, inactive, background }
    package enum Initiator: String, Sendable {
        case path, settings, pairing, enrollment, sdkLoss = "sdk-loss", proof
        /// A change was blocked by an earlier one of unknown outcome.
        case openChange = "open-change"
    }
    package enum Caller: String, Sendable { case watch, poll, screen, answer, readBack = "read-back", send }
    package enum DialStep: String, Sendable { case start, join, reuse, end }
    package enum Kind: String, CaseIterable, Sendable { case lan, bonjour, `public`, relay }
    package enum Source: String, Sendable {
        case learned, mdns, mirrorSelf = "mirror-self", mirrorObserved = "mirror-observed", remembered
    }
    package enum Decision: String, Sendable { case tried, won, failed, skipped }
    package enum Stage: String, Sendable { case rendezvous, relay, lan, `public` }
    package enum Edge: String, Sendable { case start, end }
    package enum Change: String, Sendable { case set, cleared, skipped }
    package enum Session: String, Sendable { case ready, closed }
    package enum Socket: String, Sendable { case new, reused }
    package enum SocketState: String, Sendable {
        case opening, ready, disconnected, failed, awaitingHelloChallenge, awaitingBarrier, resyncing, lockout
        /// The account's deletion has started; the push service refuses this device for good.
        case accountDeleted
    }
    package enum Status: String, Sendable { case satisfied, unsatisfied, requiresConnection, unknown }
    package enum InterfaceKind: String, Sendable { case wifi, cellular, wiredEthernet, loopback, other }
    package enum ShareStage: String, Sendable { case send, uploadPrepare, uploadSend, handToApp }
    /// Why the phone made no App Attest assertion for a session, which the
    /// computer then treats as unproven.
    package enum ProofFailure: String, Sendable { case unsupported, missingKey, invalidKeyID, keychain, appAttest, other }
    /// Where registering this phone's approval key with a computer stopped
    /// (`ConfigConsentKeyRegistry`), or that the computer holds it. Without
    /// the key, the computer can't check the person for a card that asks it
    /// to, so every such card fails; nothing on screen says why.
    package enum ApprovalKeyStep: String, Sendable {
        case notOffered, statusUnreadable, phoneUnknown, otherComputer, otherPhone, keyUnavailable
        case held, registered, refused, unconfirmed
    }
    /// The same for this phone's tap key (`TapKeyRegistry`). `noKey` means
    /// that the phone has none, so nothing was asked of the computer. A
    /// computer without the approval key gets no such line: the approval
    /// key's own line says why.
    package enum TapKeyStep: String, Sendable {
        case noKey, notOffered, statusUnreadable, otherComputer, otherPhone, otherPairing, keyUnavailable
        case held, registered, refused, unconfirmed
    }

    // No associated strings: error descriptions and server messages can carry secrets.
    package enum Cause: String, Sendable {
        case success, cancelled, timeout, unavailable, failed, invalid, noCandidates, noScope
        case suppressed, observedOnly, superseded, notReady, disconnected, refused, noReply
        case pathChanged, settingsChanged, pairingChanged, enrollmentChanged, sdkClosed
        case missingTarget, unsupported, noSession, noReceipt, noUpload, deferred, revoked
        case notEnrolled, noMirrorRow, noPeer, noGrant, probeFailed, probeAnswered, tokenExpired
        case notNeeded, notSelected, handshakeBudget, duplicates, keyMismatch, authenticationFailed
        case transportUnreachable, exhausted, localStore, protocolViolation, unproven
        case outbox, neverRan, mayHaveArrived, alreadyHandedOff, expired, uploadAbandoned
        /// The app was frozen while the attempt was in flight.
        case suspended

        package init(_ error: any Error) {
            if error is CancellationError { self = .cancelled }
            else if error is FedDeadlineError || (error as? URLError)?.code == .timedOut { self = .timeout }
            else if let failure = error as? FedFailure {
                switch failure {
                case .noEligibleCandidates: self = .noCandidates
                case .allCandidatesFailed: self = .exhausted
                case .responderKeyMismatch, .accountKeyMismatch: self = .keyMismatch
                case .relayAuthenticationFailed, .noiseAuthenticationFailed: self = .authenticationFailed
                case .protocolViolation: self = .protocolViolation
                case .noCommonVersion: self = .unsupported
                case .storeLossReenrollmentRequired, .storeCorrupt, .storeUnavailable, .storeMigrationFailed,
                     .storeLocked, .reservationFailed, .persistenceFailed: self = .localStore
                case .moduleError: self = .refused
                default: self = .failed
                }
            }
            else { self = .failed }
        }
    }

    package enum CallOutcome: Sendable {
        case undispatched, replied, noReply, refused(String)
        case settled, fencedLocally, ownEffectUnknown
        /// The computer's catalog lacked the operation, so nothing was tried.
        case notOffered

        package var value: String {
            switch self {
            case .undispatched: return "undispatched"
            case .replied: return "replied"
            case .noReply: return "no-reply"
            case .settled: return "settled"
            case .fencedLocally: return "fenced-locally"
            case .ownEffectUnknown: return "own-effect-unknown"
            case .notOffered: return "not-offered"
            case .refused(let code):
                // Only wire identifiers can be codes, never server prose.
                let parts = code.split(separator: ".", omittingEmptySubsequences: false)
                let safe = code.utf8.count <= 48 && (1...2).contains(parts.count) && parts.allSatisfy { part in
                    part.utf8.first.map { (97...122).contains($0) } == true && part.utf8.allSatisfy {
                        (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
                    }
                }
                return safe ? "refused \(code)" : "refused unknown"
            }
        }
    }

    package struct Interface: Sendable, Hashable {
        package let kind: InterfaceKind
        package let index: Int

        package init(kind: InterfaceKind, index: Int) {
            self.kind = kind
            self.index = index
        }
    }

    package struct Path: Sendable {
        package let interfaces: [Interface]
        package let status: Status

        package init(interfaces: [Interface], status: Status) {
            self.interfaces = interfaces
            self.status = status
        }
    }

    package struct MirrorCounts: Sendable {
        package var lan = 0, bonjour = 0, `public` = 0, relay = 0
        package var selfReported = 0, observed = 0

        package init(lan: Int = 0, bonjour: Int = 0, `public`: Int = 0, relay: Int = 0, selfReported: Int = 0, observed: Int = 0) {
            self.lan = lan
            self.bonjour = bonjour
            self.`public` = `public`
            self.relay = relay
            self.selfReported = selfReported
            self.observed = observed
        }
    }

    package enum Event: Sendable {
        case phase(Phase, protectedDataAvailable: Bool)
        case path(old: Path?, new: Path, hop: Bool)
        case teardown(computer: String, initiator: Initiator, cause: Cause)
        case dial(DialStep, id: UInt64, generation: UInt64, computer: String, caller: Caller,
                  waiters: Int, milliseconds: Int? = nil, result: Cause? = nil)
        case candidate(id: UInt64, kind: Kind, source: Source?, endpoint: String?, decision: Decision,
                       reason: Cause? = nil, suppressionSeconds: Double? = nil)
        case mirror(id: UInt64, socket: Socket? = nil, state: SocketState? = nil, counts: MirrorCounts? = nil,
                    result: Cause? = nil, suppressionSeconds: Double? = nil)
        case backoff(Change, stage: Stage, reason: Cause)
        case relay(id: UInt64, edge: Edge, milliseconds: Int? = nil, result: Cause? = nil)
        case transport(id: UInt64, kind: Kind, edge: Edge, milliseconds: Int? = nil, result: Cause? = nil)
        case session(computer: String, Session, cause: Cause)
        case sessionSetup(computer: String, timings: SessionSetupTimings)
        /// One whole connection, reported with the first answer to a call. The time of failed paths is in it, so
        /// compare only entries of one kind that have no failed paths.
        case connectTime(computer: String, kind: Kind, quantumSafeLink: Bool, failedPaths: Int,
                         readyMs: Int, firstAnswerMs: Int)
        /// `code` is the keychain status or the App Attest error code, never text.
        case sessionProof(computer: String, failure: ProofFailure, code: Int?)
        case call(operation: String, dialID: UInt64?, waitMilliseconds: Int, outcome: CallOutcome, byteCount: Int? = nil)
        /// A reply the phone couldn't read. `failure` comes from
        /// `unreadableFailure(_:)`: where in the reply decoding stopped,
        /// never a value from it.
        case unreadable(operation: String, failure: String)
        /// `reason` is a refusal code or the key's failure kind, never text.
        case approvalKey(computer: String, step: ApprovalKeyStep, reason: String?)
        case tapKey(computer: String, step: TapKeyStep, reason: String?)
        case share(ShareStage, edge: Edge? = nil, computer: String?, offered: [Kind]? = nil,
                   milliseconds: Int? = nil, result: Cause? = nil)

        package static func connectTime(computer: String, _ time: FedConnectTime) -> Self {
            func milliseconds(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }
            let kind: Kind = switch time.candidateClass.connectedRung {
            case .lanDirect: .lan
            case .publicDirect: .public
            case .relay: .relay
            }
            return .connectTime(computer: computer, kind: kind, quantumSafeLink: time.hasQuantumSafeLink,
                                failedPaths: time.failedCandidates, readyMs: milliseconds(time.dialToReady),
                                firstAnswerMs: milliseconds(time.dialToFirstAnswer))
        }

        fileprivate func fields(salt: Data?) -> (String, [String: Any]) {
            var fields: [String: Any] = [:]
            switch self {
            case let .phase(phase, available):
                return ("phase", ["phase": phase.rawValue, "protectedDataAvailable": available])
            case let .path(old, new, hop):
                func interfaces(_ path: Path) -> [[String: Any]] {
                    path.interfaces.map { ["kind": $0.kind.rawValue, "index": $0.index] }
                }
                fields["oldInterfaces"] = old.map(interfaces)
                fields["oldStatus"] = old?.status.rawValue
                fields["newInterfaces"] = interfaces(new)
                fields["newStatus"] = new.status.rawValue
                fields["hop"] = hop
                return ("path", fields)
            case let .teardown(computer, initiator, cause):
                return ("teardown", ["computer": computer, "initiator": initiator.rawValue, "cause": cause.rawValue])
            case let .dial(step, id, generation, computer, caller, waiters, milliseconds, result):
                fields = ["step": step.rawValue, "dialID": id, "generation": generation,
                          "computer": computer, "caller": caller.rawValue, "waiters": waiters]
                fields["milliseconds"] = milliseconds
                fields["result"] = result?.rawValue
                return ("dial", fields)
            case let .candidate(id, kind, source, endpoint, decision, reason, seconds):
                fields = ["dialID": id, "kind": kind.rawValue, "decision": decision.rawValue]
                fields["source"] = source?.rawValue
                fields["reason"] = reason?.rawValue
                fields["suppressionSeconds"] = seconds
                if let salt, let endpoint {
                    let digest = SHA256.hash(data: salt + Data(endpoint.utf8))
                    let label = digest.prefix(3).map { String(format: "%02x", $0) }.joined()
                    fields["endpoint"] = "\(kind.rawValue)-\(label)"
                }
                return ("candidate", fields)
            case let .mirror(id, socket, state, counts, result, seconds):
                fields["dialID"] = id
                fields["socket"] = socket?.rawValue
                fields["state"] = state?.rawValue
                fields["result"] = result?.rawValue
                fields["suppressionSeconds"] = seconds
                if result == .suppressed { fields["decision"] = "skipped" }
                if let counts {
                    fields["countsByKind"] = ["lan": counts.lan, "bonjour": counts.bonjour,
                                              "public": counts.public, "relay": counts.relay]
                    fields["countsByProvenance"] = ["self": counts.selfReported, "observed": counts.observed]
                }
                return ("mirror", fields)
            case let .backoff(change, stage, reason):
                return ("backoff", ["change": change.rawValue, "stage": stage.rawValue, "reason": reason.rawValue])
            case let .relay(id, edge, milliseconds, result):
                fields = ["dialID": id, "edge": edge.rawValue]
                fields["milliseconds"] = milliseconds
                fields["result"] = result?.rawValue
                return ("relay", fields)
            case let .transport(id, kind, edge, milliseconds, result):
                fields = ["dialID": id, "kind": kind.rawValue, "edge": edge.rawValue]
                fields["milliseconds"] = milliseconds
                fields["result"] = result?.rawValue
                return ("transport", fields)
            case let .session(computer, session, cause):
                return ("session", ["computer": computer, "state": session.rawValue, "cause": cause.rawValue])
            case let .sessionSetup(computer, timings):
                fields = ["computer": computer, "helloMs": timings.helloMs,
                          "localCatalogSentMs": timings.localCatalogSentMs,
                          "peerCatalogAppliedMs": timings.peerCatalogAppliedMs, "readyMs": timings.readyMs,
                          "localCatalogBytes": timings.localCatalogBytes, "peerCatalogBytes": timings.peerCatalogBytes]
                fields["appAttestMs"] = timings.appAttestMs
                return ("sessionSetup", fields)
            case let .connectTime(computer, kind, quantumSafeLink, failedPaths, readyMs, firstAnswerMs):
                return ("connectTime", ["computer": computer, "kind": kind.rawValue, "quantumSafeLink": quantumSafeLink,
                                        "failedPaths": failedPaths, "readyMs": readyMs, "firstAnswerMs": firstAnswerMs])
            case let .sessionProof(computer, failure, code):
                fields = ["computer": computer, "failure": failure.rawValue]
                fields["code"] = code
                return ("sessionProof", fields)
            case let .call(operation, dialID, wait, outcome, byteCount):
                fields = ["operation": operation, "waitMilliseconds": wait, "outcome": outcome.value]
                fields["dialID"] = dialID
                fields["byteCount"] = byteCount
                return ("call", fields)
            case let .unreadable(operation, failure):
                return ("unreadable", ["operation": operation, "failure": failure])
            case let .approvalKey(computer, step, reason):
                fields = ["computer": computer, "step": step.rawValue]
                fields["reason"] = reason
                return ("approvalKey", fields)
            case let .tapKey(computer, step, reason):
                fields = ["computer": computer, "step": step.rawValue]
                fields["reason"] = reason
                return ("tapKey", fields)
            case let .share(stage, edge, computer, offered, milliseconds, result):
                fields["stage"] = stage.rawValue
                fields["edge"] = edge?.rawValue
                fields["computer"] = computer
                fields["offered"] = offered?.map(\.rawValue)
                fields["milliseconds"] = milliseconds
                fields["result"] = result?.rawValue
                return ("share", fields)
            }
        }
    }

    package static let app = ConnectionLog(process: .app)

    /// Where decoding a reply stopped, and why, as "missing", "null",
    /// "type" or "corrupt" and the path of keys and indices, such as
    /// "missing modules.3.display_name". A value from the reply is never
    /// included; a key longer than 40 characters is replaced by "?".
    package static func unreadableFailure(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context, _ last: (any CodingKey)? = nil) -> String {
            (context.codingPath + (last.map { [$0] } ?? [])).map { key in
                key.intValue.map(String.init) ?? (key.stringValue.count <= 40 ? key.stringValue : "?")
            }.joined(separator: ".")
        }
        switch error {
        case let .keyNotFound(key, context): return "missing \(path(context, key))"
        case let .valueNotFound(_, context): return "null \(path(context))"
        case let .typeMismatch(_, context): return "type \(path(context))"
        case let .dataCorrupted(context): return "corrupt \(path(context))"
        @unknown default: return "unknown"
        }
    }
    package static let share = ConnectionLog(process: .share)

    fileprivate struct Row {
        let time: Int64
        let bytes: Data
    }

    package struct SnapshotRow {
        fileprivate let raw: Row
        package var time: Int64 { raw.time }
        package let process: Process?
        package let event: String
        package let fields: [String: Any]
    }

    private enum InputError: Error { case malformedEnvelope }

    /// What a report holds at most, and what a rewrite of the file keeps.
    private static let keepMilliseconds: Int64 = 30 * 60 * 1_000
    private static let maxRows = 4_000
    private static let maxBytes = 1_048_576

    /// How far the file may grow before it is rewritten. The gap above the
    /// limits a rewrite trims to lets many batches be appended between two
    /// rewrites. Rows in the gap stay on disk and are never read into a report.
    private static let rewriteMilliseconds: Int64 = 40 * 60 * 1_000
    private static let rewriteRows = 5_000
    private static let rewriteBytes = 1_310_720

    private let process: Process
    private let launchID = String(format: "%08x", UInt32.random(in: .min ... .max))
    private let launched = DispatchTime.now()
    private let queue = DispatchQueue(label: "connection-log", qos: .utility)
    private let container: @Sendable () -> URL?
    private let now: @Sendable () -> Date
    private let observeIO: @Sendable () -> Void

    // These properties belong to the serial queue, never the recording thread.
    private var salt: Data?
    private var pending: [Row] = []
    private var count = 0, bytes = 0
    private var oldest: Int64?
    private var initialized = false
    private var malformed = false
    private var scheduledFlush: DispatchWorkItem?

    /// Writes to the App Group's folder unless told another. Always that one,
    /// whichever stores the app uses: the folder is asked for again on each
    /// write, and a running log mustn't move.
    package init(process: Process, container: @escaping @Sendable () -> URL? = { AppGroup.installedContainer() },
         now: @escaping @Sendable () -> Date = { Date() }, observeIO: @escaping @Sendable () -> Void = {}) {
        self.process = process
        self.container = container
        self.now = now
        self.observeIO = observeIO
        let launch = stamp()
        queue.async { [self] in
            try? openIfNeeded()
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            enqueue("launch", fields: ["version": version ?? "unknown", "build": build ?? "unknown"], stamp: launch)
        }
    }

    package func record(_ event: Event) {
        let stamp = stamp()
        queue.async { [self] in
            try? openIfNeeded()
            let (name, fields) = event.fields(salt: salt)
            enqueue(name, fields: fields, stamp: stamp)
        }
    }

    package func flush() {
        queue.async { [self] in writePending() }
    }

    package func storedBytes() async -> Int64 {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let total: Int64 = logDirectory().map { directory in
                    [Process.app, .share].reduce(0) { total, process in
                        let file = file(for: process, in: directory)
                        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                        return total + Int64(size)
                    }
                } ?? 0
                continuation.resume(returning: total)
            }
        }
    }

    /// Clears both logs from the app and drops its pending batch, keeping the redaction salt.
    /// An independent share process can still flush its own pending batch afterwards.
    package func clear() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                scheduledFlush?.cancel()
                scheduledFlush = nil
                pending.removeAll()
                if let directory = logDirectory() {
                    let ownLog = file(for: process, in: directory)
                    if FileManager.default.fileExists(atPath: ownLog.path) {
                        do { try replace(ownLog, with: []) }
                        catch { initialized = false }
                    } else {
                        initialized = false
                        count = 0
                        bytes = 0
                        oldest = nil
                    }
                    malformed = false
                    if process == .app {
                        let shareLog = file(for: .share, in: directory)
                        if FileManager.default.fileExists(atPath: shareLog.path) {
                            try? Data().write(to: shareLog, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                        }
                    }
                }
                continuation.resume()
            }
        }
    }

    /// Deletes both logs and the salt their computers' names are hashed with,
    /// for a phone that leaves its account. The next event begins a new log.
    package func forgetAll() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                scheduledFlush?.cancel()
                scheduledFlush = nil
                pending.removeAll()
                salt = nil
                count = 0
                bytes = 0
                oldest = nil
                initialized = false
                malformed = false
                if let directory = logDirectory() { try? FileManager.default.removeItem(at: directory) }
                continuation.resume()
            }
        }
    }

    /// Reads each process's file once after flushing this process. The share
    /// extension writes its own file and flushes its own pending events.
    package func withReportSnapshot<Result: Sendable>(
        _ build: @escaping @Sendable ([SnapshotRow]) throws -> Result
    ) async throws -> Result {
        try await withSnapshot(excludeFuture: true, build)
    }

    private func withSnapshot<Result: Sendable>(
        excludeFuture: Bool, _ build: @escaping @Sendable ([SnapshotRow]) throws -> Result
    ) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Swift.Result {
                    let time = wall(now())
                    try flushPending(at: time, retryMalformed: true)
                    guard let directory = logDirectory() else { throw CocoaError(.fileNoSuchFile) }
                    let rows = try [Process.app, .share].flatMap { source in
                        let rows = try read(source, in: directory).filter { !excludeFuture || $0.time <= time }
                        return retained(rows, at: time, row: \.raw)
                    }
                    return try build(rows.sorted { $0.time < $1.time })
                })
            }
        }
    }

    #if DEBUG
    package func rawRowsForTesting() async throws -> Data {
        try await withSnapshot(excludeFuture: false) { rows in
            rows.reduce(into: Data()) { $0.append($1.raw.bytes) }
        }
    }
    #endif

    package static func milliseconds(since start: DispatchTime) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
    }

    private typealias Stamp = (wall: Int64, elapsed: Double)

    private func stamp() -> Stamp {
        (wall(now()), Double(DispatchTime.now().uptimeNanoseconds - launched.uptimeNanoseconds) / 1_000_000_000)
    }

    private func wall(_ time: Date) -> Int64 { Int64((time.timeIntervalSince1970 * 1_000).rounded(.down)) }

    private func enqueue(_ name: String, fields: [String: Any], stamp: Stamp) {
        let value: [String: Any] = ["wallTimeMS": stamp.wall, "elapsedSeconds": stamp.elapsed, "process": process.rawValue,
                                   "launchID": launchID, "event": name, "fields": fields]
        guard var line = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
              line.count < Self.maxBytes else { return }
        line.append(10)
        pending.append(Row(time: stamp.wall, bytes: line))
        // Start the delay for a new batch. If a write failed, another row can
        // also schedule a retry without waking the process while it is idle.
        guard scheduledFlush == nil else { return }
        let flush = DispatchWorkItem { [weak self] in
            self?.scheduledFlush = nil
            self?.writePending()
        }
        scheduledFlush = flush
        queue.asyncAfter(deadline: .now() + .seconds(2), execute: flush)
    }

    private func openIfNeeded(at time: Int64? = nil, retryMalformed: Bool = false) throws {
        guard !initialized else { return }
        if malformed && !retryMalformed { throw InputError.malformedEnvelope }
        guard let directory = logDirectory() else { throw CocoaError(.fileNoSuchFile) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let installedSalt = installSalt(in: directory) else { throw CocoaError(.fileWriteUnknown) }
            salt = installedSalt
            let rows = try read(process, in: directory)
            try replace(file(for: process, in: directory),
                        with: retained(rows.map(\.raw), at: time ?? wall(now()), row: { $0 }))
            initialized = true
            malformed = false
        } catch InputError.malformedEnvelope {
            // Wait for explicit inspection or clearing instead of reparsing on every event.
            malformed = true
            throw InputError.malformedEnvelope
        }
    }

    private func logDirectory() -> URL? {
        dispatchPrecondition(condition: .onQueue(queue))
        observeIO()
        return container()?.appendingPathComponent("Logs", isDirectory: true)
    }

    private func installSalt(in directory: URL) -> Data? {
        let file = directory.appendingPathComponent("connection-salt")
        if let existing = try? Data(contentsOf: file), existing.count == 32 { return existing }
        let random = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        let temporary = directory.appendingPathComponent("salt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (try? random.write(to: temporary, options: .completeFileProtectionUntilFirstUserAuthentication)) != nil else {
            return nil
        }
        // Publish a complete salt only if the other process did not publish one first.
        // No log-file lock or dependence on which process starts first.
        try? FileManager.default.linkItem(at: temporary, to: file)
        guard let installed = try? Data(contentsOf: file), installed.count == 32 else { return nil }
        return installed
    }

    private func file(for process: Process, in directory: URL) -> URL {
        directory.appendingPathComponent("connection-\(process.rawValue).jsonl")
    }

    private func read(_ source: Process, in directory: URL) throws -> [SnapshotRow] {
        let file = file(for: source, in: directory)
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // A dangling link is an existing, unreadable input, not a never-written log.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil { throw error }
            return []
        }
        return try data.split(separator: 10).map { line in
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let time = Self.integer(object["wallTimeMS"]),
                  let process = object["process"] as? String,
                  let event = object["event"] as? String,
                  let fields = object["fields"] as? [String: Any] else { throw InputError.malformedEnvelope }
            var bytes = Data(line)
            bytes.append(10)
            return SnapshotRow(raw: Row(time: time, bytes: bytes),
                               process: process == source.rawValue ? source : nil, event: event, fields: fields)
        }
    }

    package static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int64
    }

    private func retained<Value>(_ rows: [Value], at now: Int64, row: (Value) -> Row) -> [Value] {
        var size = 0
        var keep: [Value] = []
        for value in rows.reversed() {
            let row = row(value)
            guard row.time >= now - Self.keepMilliseconds else { continue }
            guard keep.count < Self.maxRows, size + row.bytes.count <= Self.maxBytes else { break }
            keep.append(value)
            size += row.bytes.count
        }
        return keep.reversed()
    }

    private func replace(_ file: URL, with rows: [Row]) throws {
        let data = rows.reduce(into: Data()) { $0.append($1.bytes) }
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        count = rows.count
        bytes = data.count
        oldest = rows.map(\.time).min()
    }

    private func writePending() {
        try? flushPending(at: wall(now()))
    }

    private func flushPending(at now: Int64, retryMalformed: Bool = false) throws {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        do {
            try openIfNeeded(at: now, retryMalformed: retryMalformed)
            let stale = oldest.map { $0 < now - Self.rewriteMilliseconds } ?? false
            pending.removeAll { $0.time < now - Self.keepMilliseconds }
            guard stale || !pending.isEmpty else { return }
            guard let directory = logDirectory() else { throw CocoaError(.fileNoSuchFile) }
            let destination = file(for: process, in: directory)
            let pendingBytes = pending.reduce(0) { $0 + $1.bytes.count }
            if stale || count + pending.count > Self.rewriteRows || bytes + pendingBytes > Self.rewriteBytes {
                let existing = try read(process, in: directory).map(\.raw)
                try replace(destination, with: retained(existing + pending, at: now, row: { $0 }))
            } else {
                if retryMalformed { _ = try read(process, in: directory) }
                let handle = try FileHandle(forWritingTo: destination)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: pending.reduce(into: Data()) { $0.append($1.bytes) })
                count += pending.count
                bytes += pendingBytes
                oldest = ([oldest].compactMap { $0 } + pending.map(\.time)).min()
            }
            pending.removeAll(keepingCapacity: true)
        } catch {
            // A later batch can retry after protected data becomes available.
            initialized = false
            if error is InputError { malformed = true }
            pending = retained(pending, at: now, row: { $0 })
            throw error
        }
    }
}
