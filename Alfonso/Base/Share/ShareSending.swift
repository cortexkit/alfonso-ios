import Foundation
import SubcFed

package enum PrefrontalModule {
    package static let id = "prefrontal"
}

/// Keeps blocking share-store file work off Swift's cooperative executor.
/// The ledger's lock can be held by the other process; each closure must
/// include the whole transaction, through its durable write, before resuming.
package enum ShareStoreWork {
    private static let queue = DispatchQueue(label: "io.cortexkit.alfonso.share-store")

    package static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    package static func runThrowing<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await run { Result { try work() } }.get()
    }
}

// How the share extension sends a share by itself, over a short-lived share
// session to the person's computer (SubcFed's `FedShareClient`), beside the
// app's own session. Compiled into both the app and the extension, so the app
// recovers exactly what the extension wrote and tests drive the same code.
//
// A share's id is minted once (`FedShareCodec.mintShareID`) and is at the same
// time its share-session id, the message's `clientMessageId` and the room
// post's `sendId`. It is never replaced: a share whose outcome is unknown is
// never sent again under a new id. The person can only edit it into a new
// message, which gets a new id.

/// The identity fields the app's management client adds to every call
/// (`FedManagementClient.wireParams`). The app publishes them with the share
/// targets, so a share session's call carries exactly what the app's own
/// session would send for the same message.
package struct ShareCaller: Codable, Equatable, Sendable {
    package var harness: String
    package var sessionId: String
    package var callerDirectory: String

    package init(harness: String, sessionId: String, callerDirectory: String) {
        self.harness = harness
        self.sessionId = sessionId
        self.callerDirectory = callerDirectory
    }
}

/// The management call a share becomes: `session.enqueue_user_message` for an
/// agent and `rooms.post` for a room. Confirmed runner destinations name their
/// serving module and target harness; other calls retain the prefrontal parameters.
package enum ShareCall {
    package static let enqueueMethod = "session.enqueue_user_message"
    package static let roomsPostMethod = "rooms.post"

    /// The method and the parameters, before the caller's identity fields.
    /// These are the same parameters the outbox (`enqueueUserMessage`) and the
    /// room post (`roomsPost`) pass to the management client.
    package static func call(for item: ShareInboxItem) -> (method: String, params: [String: any Sendable]) {
        switch item.target {
        case let .agent(_, session, _, _):
            return (enqueueMethod, ["session": session, "text": item.text, "clientMessageId": item.id, "mode": "steer"])
        case let .room(roomId, _):
            return (roomsPostMethod, ["roomId": roomId, "text": item.text, "sendId": item.id])
        }
    }

    /// The parameters with the caller's identity added the way the management
    /// client adds them: only where absent, so the agent's `session` stays the
    /// conversation the message is for.
    package static func params(for item: ShareInboxItem, caller: ShareCaller) -> [String: any Sendable] {
        var params = call(for: item).params
        if case .agent = item.target, let route = item.route { params["harness"] = route.harness }
        if params["harness"] == nil { params["harness"] = caller.harness }
        if params["sessionId"] == nil { params["sessionId"] = caller.sessionId }
        if params["session"] == nil { params["session"] = caller.sessionId }
        if params["callerDirectory"] == nil { params["callerDirectory"] = caller.callerDirectory }
        return params
    }

    /// The exact request body: `{"method":…,"params":{…}}`, compact with sorted
    /// keys, the management request shape share-v1 carries in a `share_call`.
    package static func body(for item: ShareInboxItem, caller: ShareCaller) throws -> Data {
        try FedManagementCallBody.encode(
            method: call(for: item).method, workerParams: params(for: item, caller: caller))
    }

    package static func request(for item: ShareInboxItem, caller: ShareCaller) throws -> FedShareRequest {
        let module: String
        if case .agent = item.target {
            guard let route = item.route, route.module == ChatRouting.readerModule, !route.harness.isEmpty else {
                throw ShareRoutePending()
            }
            module = route.module
        } else {
            module = PrefrontalModule.id
        }
        return try FedShareRequest(shareID: item.id, module: module, body: body(for: item, caller: caller))
    }
}

private struct ShareRoutePending: Error {}

/// The share extension's record of a share it is sending, written before any
/// byte of it can reach a computer. A refused draft is not a pending send.
///
/// It keeps the exact request bytes. A record left `sending` means the
/// extension stopped mid-attempt; the app settles it later from the share
/// ledger. A record marked `mayHaveArrived` is one the app lists for the person
/// to edit or delete.
package struct SharePending: Codable, Equatable, Sendable, Identifiable {
    package enum State: String, Codable, Sendable {
        /// The extension is sending it, or stopped while it was.
        case sending
        /// It may have reached the computer. The app's outbox finds out, and
        /// may repeat it under the same id.
        case mayHaveArrived
        /// The module answered with an error. Keep the draft, not a retry.
        case refused
    }

    /// The exact share-session request. Nil when none could be built, for
    /// example before the app has published its caller identity: such a share
    /// can only be handed to the app.
    package struct Request: Codable, Equatable, Sendable {
        package var module: String
        package var body: Data

        package init(module: String, body: Data) {
            self.module = module
            self.body = body
        }
    }

    package var item: ShareInboxItem
    package var request: Request?
    package var state: State
    package var upload: SharePhotoUpload? = nil
    /// What the files became in a message that may have arrived, in the order
    /// of `upload.photos`. A repeat has to say the same.
    package var given: [SharePhotoUpload.Reference]? = nil
    package var id: String { item.id }

    package static func folder(in root: URL) -> URL { root.appendingPathComponent("Pending", isDirectory: true) }

    package static func file(id: String, in root: URL) -> URL {
        folder(in: root).appendingPathComponent(id + ".json")
    }

    package func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try ShareFolder.writeDurably(encoder.encode(self), to: Self.file(id: id, in: root))
    }

    /// Whether a share is still sent as this upload. The share sheet and the
    /// app can have one in hand at the same time, and the other one can have
    /// given it another upload meanwhile, or have ended it. Asked and acted
    /// on under the share ledger's lock.
    package static func isCurrent(_ upload: String, of id: String, in root: URL) throws -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(SharePending.self, from: Data(contentsOf: file(id: id, in: root))).upload?.id == upload }
        catch CocoaError.fileReadNoSuchFile { return false }
    }

    /// Every record, oldest first. A record that doesn't decode is left alone:
    /// deleting it could lose a share a newer build still understands.
    package static func loadAll(from root: URL, fileManager: FileManager = .default) -> [SharePending] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? fileManager.contentsOfDirectory(
            at: folder(in: root), includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(SharePending.self, from: Data(contentsOf: $0)) }
            .sorted { $0.item.createdAt < $1.item.createdAt }
    }

    package static func remove(id: String, from root: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: file(id: id, in: root))
    }

    package init(item: ShareInboxItem, request: Request? = nil, state: State, upload: SharePhotoUpload? = nil) {
        self.item = item
        self.request = request
        self.state = state
        self.upload = upload
    }
}

/// What a share became, shown as one line under its target on the Send to
/// page (`line`).
package enum ShareSendResult: Hashable, Sendable {
    /// The computer answered the call.
    case sent
    /// Saved for the app: either a proven-safe inbox hand-off or a pending
    /// share-v2 upload that the app resumes through the shared ledger.
    case willSend
    /// It may have reached the computer. It is never sent again; the app lists
    /// it for the person to edit or delete.
    case mayHaveArrived

    case refused
    case moduleRefused(code: String?)

    package var isModuleRefusal: Bool {
        if case .moduleRefused = self { return true }
        return false
    }
}

/// The rule from a share-session outcome to what happens to the share,
/// following SubcFed's share rules: only an outcome proving the call never ran
/// may move the share to the app; anything that may have run is final.
package enum ShareOutcomeRule {
    /// These enqueue replies guarantee no message was stored, even though the share call ran.
    package static func coreSendRefusal(_ outcome: FedShareOutcome) -> FedShareOutcome? {
        guard outcome.disposition == .sent, outcome.kind == "error",
              ["head_moving", "send_through_app_server", "session_moving"].contains(outcome.code ?? "") else { return nil }
        return FedShareOutcome(.refused, kind: outcome.kind, code: outcome.code, body: outcome.body, neverRan: true)
    }

    package enum Next: Equatable, Sendable {
        case sent
        /// Move it to the app's inbox, if the ledger still allows it under
        /// this claim.
        case moveToInbox(claim: UInt64?)
        case mayHaveArrived
        case moduleRefused(code: String?)
    }

    package static func next(for outcome: FedShareOutcome, claim: UInt64?) -> Next {
        if coreSendRefusal(outcome) != nil { return .moveToInbox(claim: claim) }
        switch outcome.disposition {
        case .sent:
            // The ledger knows a call ran, which is not proof that the module
            // accepted its message or post.
            if outcome.code == "fed_share_outcome_withheld" { return .mayHaveArrived }
            return outcome.kind == "error" ? .moduleRefused(code: outcome.code) : .sent
        // Never attempted and never marked: no byte of it was written.
        case .outbox: return .moveToInbox(claim: claim)
        case .refused: return outcome.neverRan ? .moveToInbox(claim: claim) : .mayHaveArrived
        case .unknown, .discarded: return .mayHaveArrived
        }
    }
}

/// Hands a share to the app's inbox under the share ledger's lock, the one way
/// a share may leave the share session for the app's own.
///
/// The ledger is rechecked, the inbox file written and the share marked moved
/// in one locked transaction of file work only, so no other attempt can claim
/// the share in between and a moved share can never travel as a share again.
/// The inbox file is keyed by the share's id, so writing it twice leaves one.
package enum ShareHandOff {
    /// Whether the share is in the app's hands: moved now, or moved earlier.
    /// False when the ledger can't prove the call never ran. With `upload`,
    /// only a share that is still sent as this upload moves, and otherwise it
    /// throws `Superseded`.
    package static func moveToInbox(
        _ item: ShareInboxItem, claim: UInt64?, ledger: FedShareLedger, root: URL, upload: String? = nil,
        restating outcome: FedShareOutcome? = nil, afterRestatement: (() -> Void)? = nil
    ) throws -> Bool {
        try ledger.withLedgerLock { transaction -> Bool in
            if try transaction.entry(shareID: item.id)?.moved == true { return true }
            if let upload, try !SharePending.isCurrent(upload, of: item.id, in: root) { throw Superseded() }
            if let outcome {
                guard let claim else { return false }
                let recorded = try transaction.record(outcome, shareID: item.id, claim: claim)
                guard recorded.disposition != .discarded else { return false }
                // Tests can pause after recording to check that competing ledger work stays locked out.
                afterRestatement?()
            }
            guard try transaction.mayMoveToOutbox(item.id, claim: claim) else { return false }
            try item.save(to: root)
            try transaction.markMoved(item.id, claim: claim)
            return true
        }
    }

    /// The share sheet or the app has gone on with the share in another way.
    package struct Superseded: Error {
        package init() {}
    }

    /// Whether the ledger records the share as moved to the app, by this
    /// process or another.
    package static func isMoved(_ id: String, ledger: FedShareLedger) -> Bool {
        (try? ledger.entry(shareID: id)?.moved) == true
    }
}

/// One call's answer from a share session, with the claim it was made under.
package struct ShareCallAnswer: Equatable, Sendable {
    package var shareID: String
    package var claim: UInt64?
    package var outcome: FedShareOutcome

    package init(shareID: String, claim: UInt64?, outcome: FedShareOutcome) {
        self.shareID = shareID
        self.claim = claim
        self.outcome = outcome
    }

    package init(_ result: FedShareCallResult) {
        self.init(shareID: result.shareID, claim: result.claim, outcome: result.outcome)
    }
}

/// Sends the shares picked on the Send to page, each computer's in one share
/// session, and settles each one: sent, handed to the app, or may have
/// arrived.
///
/// The whole attempt is bounded by `timeLimit`, because the share sheet must
/// never hang: what hasn't been answered by then goes to the app only if the
/// ledger shows it was never written.
package struct ShareSender: Sendable {
    /// One computer's share session: SubcFed's `FedShareClient.send` in the
    /// extension, a stand-in in tests.
    package typealias Session = @Sendable ([FedShareRequest], FedShareDirectoryEntry) async throws -> [ShareCallAnswer]

    /// How long Send may take in all before the page shows its results.
    package static let standardTimeLimit: Duration = .seconds(20)
    /// How old a `sending` record must be before the app takes it as
    /// abandoned: well past any attempt's time limit, so the app never settles
    /// a share the extension is still sending.
    package static let abandonedAfter: TimeInterval = 10 * 60

    package let root: URL
    package let ledger: FedShareLedger
    package let directory: FedShareDirectory
    package let session: Session
    package var uploadSession: SharePhotoUpload.Session? = nil
    package var timeLimit: Duration = Self.standardTimeLimit
    package var now: @Sendable () -> Date = { Date() }
    package var connectionLog: ConnectionLog? = nil
    package var computerNames: [String: String] = [:]

    package func logShare(_ stage: ConnectionLog.ShareStage, computer: String, result: ConnectionLog.Cause) {
        connectionLog?.record(.share(stage, computer: computerNames[computer], result: result))
    }

    /// Writes every share's pending record, so none is lost if the extension
    /// stops. Throws when any can't be written; the records already written
    /// are removed, and nothing has been sent.
    package func record(_ items: [ShareInboxItem], caller: ShareCaller?) throws -> [SharePending] {
        var written: [SharePending] = []
        do {
            for item in items {
                // The original share id is never an upload member id. It remains
                // available for an outbox hand-off after successful abandonment.
                let request = item.attachmentCount == 0
                    ? caller.flatMap { try? ShareCall.request(for: item, caller: $0) } : nil
                var pending = SharePending(
                    item: item,
                    request: request.map { SharePending.Request(module: $0.module, body: $0.body) },
                    state: .sending)
                if let caller, uploadSession != nil, let route = item.route,
                   item.attachmentCount > 0,
                   let key = HexEncoding.decode(item.target.computer),
                   let entry = try directory.entry(forComputerKey: key),
                   entry.advertisedShareV1, !entry.lanCandidates.isEmpty || !entry.publicCandidates.isEmpty,
                   let limit = (entry.payloadDeclarations ?? []).first(where: { $0.module == route.module && $0.method == "upload.chunk" })?.maxBytes,
                   limit > 0 {
                    let start = DispatchTime.now()
                    let name = computerNames[item.target.computer]
                    var result: ConnectionLog.Cause = .failed
                    connectionLog?.record(.share(.uploadPrepare, edge: .start, computer: name))
                    defer {
                        connectionLog?.record(.share(.uploadPrepare, edge: .end, computer: name,
                                                     milliseconds: ConnectionLog.milliseconds(since: start), result: result))
                    }
                    pending.upload = try SharePhotoUpload.prepare(item: item, caller: caller, limit: limit, root: root)
                    if var upload = pending.upload {
                        upload.id = try ledger.withLedgerLock { try $0.createUpload(memberCount: upload.memberCount).id }
                        pending.upload = upload
                    }
                    result = .success
                }
                try pending.save(to: root)
                written.append(pending)
            }
        } catch {
            for pending in written { SharePending.remove(id: pending.id, from: root) }
            throw error
        }
        return written
    }

    /// Sends the recorded shares and settles each, by id.
    package func send(_ pending: [SharePending]) async -> [String: ShareSendResult] {
        let byComputer = Dictionary(grouping: pending.filter { $0.upload == nil }) { $0.item.target.computer }
        return await withTaskGroup(of: [String: ShareSendResult].self) { group in
            for (computer, shares) in byComputer {
                group.addTask {
                    let answers = await self.attempt(shares, computer: computer)
                    let byID = Dictionary(answers.map { ($0.shareID, $0) }, uniquingKeysWith: { first, _ in first })
                    return await ShareStoreWork.run {
                        Dictionary(uniqueKeysWithValues: shares.map { ($0.id, self.settle($0, answer: byID[$0.id])) })
                    }
                }
            }
            for share in pending where share.upload != nil {
                group.addTask {
                    let task = Task { try await self.resumeUpload(share) }
                    let answer = await Self.within(timeLimit, task)
                    if answer == nil {
                        self.logShare(.handToApp, computer: share.item.target.computer, result: .deferred)
                    }
                    let result = answer ?? .willSend
                    task.cancel()
                    return [share.id: result]
                }
            }
            var results: [String: ShareSendResult] = [:]
            for await result in group { results.merge(result) { _, new in new } }
            return results
        }
    }

    /// One computer's shares in one session, within the time limit. Returns
    /// the answers that arrived in time; a share without one is settled from
    /// the ledger alone.
    private func attempt(_ shares: [SharePending], computer: String) async -> [ShareCallAnswer] {
        let requests = await ShareStoreWork.run {
            shares.compactMap { share -> FedShareRequest? in
                guard let request = share.request else { return nil }
                if case .agent = share.item.target, request.module != ChatRouting.readerModule { return nil }
                let module: String
                if case .room = share.item.target {
                    module = PrefrontalModule.id
                    if module != request.module {
                        // A ledger mark binds the original request, including its module.
                        guard (try? ledger.withLedgerLock { try $0.entry(shareID: share.id)?.mark == nil }) == true else { return nil }
                    }
                } else {
                    module = request.module
                }
                return try? FedShareRequest(shareID: share.id, module: module, body: request.body)
            }
        }
        guard !requests.isEmpty,
              let key = HexEncoding.decode(computer), key.count == 32
        else { return [] }
        guard let entry = await ShareStoreWork.run({ try? directory.entry(forComputerKey: key) })
        else { return [] }
        let session = session
        let call = Task { try await session(requests, entry) }
        let answers = await Self.within(timeLimit, call)
        if answers == nil { call.cancel() }
        return answers ?? []
    }

    /// The task's value, or nil when it fails or `limit` passes first. The
    /// task isn't awaited past the limit, so a session that doesn't stop when
    /// cancelled can't hold the page.
    package static func within<T: Sendable>(_ limit: Duration, _ task: Task<T, any Error>) async -> T? {
        let first = FirstAnswer<T?>()
        return await withCheckedContinuation { continuation in
            first.set(continuation)
            Task { first.resume(with: try? await task.value) }
            Task {
                try? await Task.sleep(for: limit)
                first.resume(with: nil)
            }
        }
    }

    /// Settles one share from its answer, or from the ledger alone when it
    /// has none. Never sends anything.
    package func settle(_ share: SharePending, answer: ShareCallAnswer?) -> ShareSendResult {
        let restatement: FedShareOutcome?
        if let received = answer, let refused = ShareOutcomeRule.coreSendRefusal(received.outcome) {
            // The connection library's share client records every module reply as sent.
            // Restate the enqueue's no-write guarantee and move the share under one ledger lock.
            let module = refused.code == "session_moving" ? ChatRouting.readerModule : PrefrontalModule.id
            guard case .agent = share.item.target, share.request?.module == module,
                  received.claim != nil else {
                return markMayHaveArrived(share)
            }
            restatement = refused
        } else {
            restatement = nil
        }
        let next = answer.map { ShareOutcomeRule.next(for: $0.outcome, claim: $0.claim) }
            // No answer: only a share never claimed or marked may move.
            ?? .moveToInbox(claim: nil)
        switch next {
        case .sent:
            SharePending.remove(id: share.id, from: root)
            return .sent
        case let .moduleRefused(code):
            var refused = share
            refused.state = .refused
            try? refused.save(to: root)
            return .moduleRefused(code: code)
        case let .moveToInbox(claim):
            if (try? ShareHandOff.moveToInbox(share.item, claim: claim, ledger: ledger, root: root, restating: restatement)) == true {
                let reason: ConnectionLog.Cause
                if restatement != nil || answer?.outcome.neverRan == true { reason = .neverRan }
                else if answer?.outcome.disposition == .outbox { reason = .outbox }
                else { reason = share.request == nil ? .unsupported : .noReceipt }
                logShare(.handToApp, computer: share.item.target.computer, result: reason)
                SharePending.remove(id: share.id, from: root)
                return .willSend
            }
            return markMayHaveArrived(share)
        case .mayHaveArrived:
            // Another process may have moved it first (the app settling a
            // record it took as abandoned); then the app already has it.
            if ShareHandOff.isMoved(share.id, ledger: ledger) {
                logShare(.handToApp, computer: share.item.target.computer, result: .alreadyHandedOff)
                SharePending.remove(id: share.id, from: root)
                return .willSend
            }
            return markMayHaveArrived(share)
        }
    }

    private func markMayHaveArrived(_ share: SharePending) -> ShareSendResult {
        var marked = share
        marked.state = .mayHaveArrived
        // If this write fails the record stays `sending`; the app later
        // checks the ledger to decide whether to hand the share to the inbox
        // or list it as may-have-arrived, and for a share already marked the
        // ledger only allows the second.
        try? marked.save(to: root)
        return .mayHaveArrived
    }

    package init(root: URL, ledger: FedShareLedger, directory: FedShareDirectory, session: @escaping Session, uploadSession: SharePhotoUpload.Session? = nil, timeLimit: Duration = Self.standardTimeLimit, now: @escaping @Sendable () -> Date = { Date() }, connectionLog: ConnectionLog? = nil, computerNames: [String: String] = [:]) {
        self.root = root
        self.ledger = ledger
        self.directory = directory
        self.session = session
        self.uploadSession = uploadSession
        self.timeLimit = timeLimit
        self.now = now
        self.connectionLog = connectionLog
        self.computerNames = computerNames
    }
}

/// Resumes a continuation once, with whichever answer comes first. The
/// continuation is set before either answering task is started.
private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    func set(_ continuation: CheckedContinuation<T, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(with value: T) {
        let waiting = lock.withLock { () -> CheckedContinuation<T, Never>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: value)
    }
}

extension ShareInboxItem.Target {
    /// The paired computer the share is for (`PairedComputer.id`).
    package var computer: String {
        switch self {
        case let .agent(_, _, _, computer), let .room(_, computer): return computer
        }
    }
    package var isRoom: Bool { if case .room = self { true } else { false } }
}
