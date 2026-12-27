import Foundation
import Observation
import SubcFed

/// Only a proven runner reader gives a chat a route.
enum SessionRoute: String, Codable, Sendable, Hashable {
    // Keep the on-disk spelling wherever a session route is persisted.
    case occipital = "thalamus"
}

enum SessionRouteLookup: Sendable, Equatable {
    case failed
    case resolved(SessionRoute?, runner: String? = nil)

    var route: SessionRoute? {
        if case .resolved(let route, _) = self { return route }
        return nil
    }
}

enum SessionRouteResolver {
    private struct Row: Decodable {
        let agentID: String
        let runner: String?

        enum CodingKeys: String, CodingKey { case agentID = "agentId", runner }
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            agentID = try values.decode(String.self, forKey: .agentID)
            runner = try values.decode(String?.self, forKey: .runner)
        }
    }

    /// Only a directory proof of a readable runner opens the chat route.
    static func resolve(
        client: any ManagementClient, agentID: String, harness: String, session: String
    ) async -> SessionRoute? {
        await lookup(client: client, agentID: agentID, harness: harness, session: session).route
    }

    static func lookup(
        client: any ManagementClient, agentID: String, harness: String, session: String
    ) async -> SessionRouteLookup {
        let method = FedOperation.agentSessionForHarness.rawValue
        guard await client.isOperationAvailable(method) else { return .resolved(nil) }
        do {
            let data = try await client.call(method: method, params: ["harness": harness, "session": session])
            try Task.checkCancellation()
            let row = try JSONDecoder().decode(Row.self, from: data)
            guard row.agentID == agentID else { return .failed }
            guard let runner = row.runner else { return .resolved(nil) }
            guard ChatRouting.Runner.readThroughOccipital.contains(runner),
                  ModuleRoutedClient.sessionReader(over: client) != nil else { return .resolved(nil, runner: runner) }
            return .resolved(.occipital, runner: runner)
        } catch {
            if error.managementCode == "not_found" { return .resolved(nil) }
            return .failed
        }
    }
}

@MainActor @Observable
final class ChatReadPresentation {
    var isDenied = false
    /// The computer's own reason why the chat may not be read. It's set before ``isDenied``, which is what the pages go by.
    var refusal: RefusalReason?
    private(set) var fallback: ModelFallbackRound?
    @ObservationIgnored private(set) var headRevision: UInt64 = 0

    /// Full and Simple share one head. Even a second answer of 'no fallback'
    /// supersedes a slower session.details read which might still name one.
    func acceptHead(_ round: ModelFallbackRound?, ifUnchangedSince revision: UInt64? = nil) {
        guard revision == nil || revision == headRevision else { return }
        headRevision &+= 1
        if fallback != round { fallback = round }
    }
}

/// One generation of a chat's work, shared with its client and cache writer.
/// Cancellation alone cannot stop a transport from returning a buffered reply.
final class SessionRouteLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var watchesPaused = false
    private var readMoved = false
    private var readDenied = false
    private var cancellations: [UUID: (watch: Bool, cancel: @Sendable () -> Void)] = [:]
    @MainActor private var storedReadPresentation: ChatReadPresentation?
    @MainActor var onChatNotReadable: (@MainActor @Sendable () async -> Void)? = nil
    /// The directory proved the way that a refusal had put in doubt.
    @MainActor var onWatchesResumed: (@MainActor @Sendable () -> Void)? = nil

    @MainActor var readPresentation: ChatReadPresentation {
        if let storedReadPresentation { return storedReadPresentation }
        let presentation = ChatReadPresentation()
        storedReadPresentation = presentation
        return presentation
    }

    var isActive: Bool { lock.withLock { active } }
    var permitsWatches: Bool { lock.withLock { active && !watchesPaused && !readMoved && !readDenied } }
    var permitsReads: Bool { lock.withLock { active && !readMoved && !readDenied } }
    var readRefusedAfterMove: Bool { lock.withLock { readMoved } }
    var chatNotReadable: Bool { lock.withLock { readDenied } }

    @MainActor func refuseChatReads(because reason: RefusalReason? = nil) async {
        let watches = lock.withLock {
            guard active, !readMoved, !readDenied else { return nil as [@Sendable () -> Void]? }
            readDenied = true
            let watches = cancellations.filter { $0.value.watch }
            for id in watches.keys { cancellations[id] = nil }
            return watches.values.map(\.cancel)
        }
        guard let watches else { return }
        for cancel in watches { cancel() }
        readPresentation.refusal = reason
        readPresentation.isDenied = true
        readPresentation.acceptHead(nil)
        await onChatNotReadable?()
    }

    /// One refusal is enough, even if several reads or watches answer together.
    func refuseReadsAfterMove() -> Bool {
        let watches = lock.withLock {
            guard active, !readMoved, !readDenied else { return nil as [@Sendable () -> Void]? }
            readMoved = true
            let watches = cancellations.filter { $0.value.watch }
            for id in watches.keys { cancellations[id] = nil }
            return watches.values.map(\.cancel)
        }
        guard let watches else { return false }
        for cancel in watches { cancel() }
        return true
    }
    func pauseWatches() { lock.withLock { watchesPaused = true } }
    @MainActor func resumeWatches() {
        let werePaused = lock.withLock { defer { watchesPaused = false }; return watchesPaused }
        if werePaused { onWatchesResumed?() }
    }

    func register(watch: Bool = false, _ cancel: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let closed = lock.withLock {
            guard active, !watch || (!readMoved && !readDenied) else { return true }
            cancellations[id] = (watch, cancel)
            return false
        }
        if closed { cancel() }
        return id
    }

    func remove(_ id: UUID) { lock.withLock { cancellations[id] = nil } }

    func invalidate() {
        let pending = lock.withLock {
            active = false
            let pending = cancellations.values.map(\.cancel)
            cancellations.removeAll()
            return pending
        }
        for cancel in pending { cancel() }
    }
}

/// Read clients never change destination in place. A move closes the old
/// generation before Home constructs a new controller and cache namespace.
struct SessionRouteClient: ManagementClient {
    let base: (any ManagementClient)?
    let lifetime: SessionRouteLifetime
    let computerID: String?
    var allowedSessionOperations: Set<String>? = nil
    var recheckRoute: (@MainActor @Sendable () async -> Void)? = nil
    var onReadMoved: (@MainActor @Sendable () -> Void)? = nil
    var vaultMemberID: String? { base?.vaultMemberID }
    var ownProofReading: OwnProofAnswer.Reading? { base?.ownProofReading }

    private static let supplementalChatReads: Set<String> = [
        FedOperation.usageStepsRead.rawValue, FedOperation.usageStepsSubscribe.rawValue,
        FedOperation.usageCacheSteps.rawValue, FedOperation.usageStepsContext.rawValue, FedOperation.sessionDataRead.rawValue,
        FedOperation.contextCacheWhy.rawValue, FedOperation.contextSearch.rawValue,
        FedOperation.contextStates.rawValue,
        FedOperation.contextWatch.rawValue,
    ]

    private func isChatRead(_ method: String) -> Bool {
        ModuleRoutedClient.sessionReadOperations.contains(method) || Self.supplementalChatReads.contains(method)
    }

    func uploadPayloadLimit() async throws -> Int {
        guard lifetime.isActive, permits(FedOperation.uploadChunk.rawValue), let base else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        let limit = try await base.uploadPayloadLimit()
        guard lifetime.isActive else { throw CancellationError() }
        try Task.checkCancellation()
        return limit
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> Data {
        guard lifetime.isActive, permits(method), let base else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        let task = Task {
            try Task.checkCancellation()
            guard lifetime.isActive else { throw CancellationError() }
            return try await base.uploadCall(method: method, params: params, payload: payload, dispatchAllowed: {
                lifetime.isActive && (dispatchAllowed?() ?? true)
            })
        }
        let id = lifetime.register { task.cancel() }
        defer { lifetime.remove(id) }
        let data = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard lifetime.isActive else { throw CancellationError() }
        try Task.checkCancellation()
        return data
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard lifetime.isActive, permits(method), let base else { throw SessionRoutePending() }
        let isRead = isChatRead(method)
        if isRead, !lifetime.permitsReads { throw CancellationError() }
        let task = Task {
            try Task.checkCancellation()
            guard lifetime.isActive, !isRead || lifetime.permitsReads else { throw CancellationError() }
            do {
                return try await base.call(method: method, params: params)
            } catch {
                if isRead {
                    await noteReadRefusal(error, method: method)
                }
                if await recoverRoute(from: error, method: method) { throw CancellationError() }
                throw error
            }
        }
        let id = lifetime.register { task.cancel() }
        defer { lifetime.remove(id) }
        let data = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard lifetime.isActive, !isRead || lifetime.permitsReads else { throw CancellationError() }
        try Task.checkCancellation()
        return data
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        guard lifetime.isActive, permits(method), let base else { return false }
        if isChatRead(method), lifetime.chatNotReadable { return false }
        let available = await base.isOperationAvailable(method)
        return lifetime.isActive && available
    }

    /// A tracked call goes out as `call` sends it, but is not cancelled when
    /// the route closes: a mutation that may already be on its way keeps its
    /// effect id, so its outcome can still be read back.
    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        guard lifetime.isActive, permits(method), let base else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(SessionRoutePending()))
        }
        return try await base.callTracked(method: method, params: params)
    }

    // Use the same immutable client that sent the call, even after a move.
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        guard let base else { throw FedSettledOutcomeError.unknownEffect }
        return try await base.settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard lifetime.isActive, permits(method), let base else { throw SessionRoutePending() }
        guard lifetime.permitsWatches else { throw CancellationError() }
        let task = Task {
            try Task.checkCancellation()
            guard lifetime.permitsWatches else { throw CancellationError() }
            do {
                return try await base.watch(method: method, params: params)
            } catch {
                await noteReadRefusal(error, method: method)
                if await recoverRoute(from: error, method: method) { throw CancellationError() }
                throw error
            }
        }
        let id = lifetime.register(watch: true) { task.cancel() }
        defer { lifetime.remove(id) }
        let watch = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard lifetime.permitsWatches, !Task.isCancelled else {
            await watch.cancel()
            throw CancellationError()
        }
        return SessionRouteWatch(base: watch, lifetime: lifetime) { end in
            await noteReadRefusal(end, method: method)
            _ = await recoverRoute(from: end, method: method)
        }
    }

    private func noteReadRefusal(_ error: any Error, method: String) async {
        switch ChatLoadProblem(error) {
        case .chatNotReadable where isChatRead(method):
            await lifetime.refuseChatReads(because: RefusalReason(error, from: ChatRouting.readerModule))
        case .agentMoved where ModuleRoutedClient.sessionReadOperations.contains(method): await noteReadMoved()
        default: break
        }
    }

    func noteReadMoved() async {
        guard lifetime.refuseReadsAfterMove() else { return }
        await lifetime.readPresentation.acceptHead(nil)
        await onReadMoved?()
    }

    private func recoverRoute(from error: any Error, method: String) async -> Bool {
        guard lifetime.isActive, !lifetime.readRefusedAfterMove, !lifetime.chatNotReadable, allowedSessionOperations != nil,
              [FedOperation.sessionChatWatch, .sessionChatRead, .sessionTranscriptPage, .sessionDetails, .sessionStop]
                  .map(\.rawValue).contains(method),
               SessionRouteRefusal.requestsLookup(error, codes: method == FedOperation.sessionStop.rawValue
                   ? ["not_found"] : ["session_unknown"]),
              let recheckRoute else { return false }
        // Only the directory's proof may reopen watches on a service that just
        // refused this session. Until then the chat keeps what it has.
        lifetime.pauseWatches()
        // Wait for the directory before allowing a watch loop to try again.
        // The old binding discards late replies if the directory proves a move.
        await recheckRoute()
        return true
    }

    private func permits(_ method: String) -> Bool {
        guard let allowedSessionOperations else { return true }
        if method.hasPrefix("session.") || method.hasPrefix("attachment.") || method.hasPrefix("upload.") {
            return allowedSessionOperations.contains(method)
        }
        return true
    }
}

private struct SessionRouteWatch: ManagementWatch {
    let base: any ManagementWatch
    let events: AsyncStream<ManagementWatchEvent>

    init(base: any ManagementWatch, lifetime: SessionRouteLifetime,
         onEnd: @escaping @Sendable (ManagementWatchEnd) async -> Void) {
        self.base = base
        events = AsyncStream { continuation in
            let task = Task {
                for await event in base.events {
                    guard lifetime.permitsReads, !Task.isCancelled else { break }
                    if case .ended(let end) = event {
                        await onEnd(end)
                        guard lifetime.isActive, !Task.isCancelled else { break }
                    }
                    continuation.yield(event)
                }
                continuation.finish()
                await base.cancel()
            }
            let id = lifetime.register(watch: true) {
                task.cancel()
                continuation.finish()
                Task { await base.cancel() }
            }
            continuation.onTermination = { _ in
                task.cancel()
                lifetime.remove(id)
                Task { await base.cancel() }
            }
        }
    }

    func cancel() async { await base.cancel() }
}

struct SessionRoutePending: Error {}

enum SessionRouteRefusal {


    static func requestsLookup(_ error: any Error, codes: Set<String> = ["session_unknown", "not_found"]) -> Bool {
        if let end = error as? ManagementWatchEnd {
            return end.reason == ManagementWatchEnd.moduleError && codes.contains(end.moduleErrorCode ?? "") && end.routeHint != nil
        }
        return codes.contains(error.managementCode ?? "") && error.managementRouteHint != nil
    }
}

/// Mutations stay with the outbox. A gate closed before dispatch proves nothing
/// was sent. A move during dispatch drops the reply without claiming non-delivery.
struct SessionRouteSender: AlfonChatSender {
    let base: any AlfonChatSender
    let route: SessionRoute?
    let lifetime: SessionRouteLifetime
    var harness: String? = nil
    var confirmedThisLaunch = true

    func resolvedSender() async -> ResolvedChatSender? {
        guard lifetime.isActive, confirmedThisLaunch, let route,
              base.routed(to: route, harness: harness) != nil else { return nil }
        return ResolvedChatSender(route: route, sender: self)
    }

    func availability() async -> AlfonChatAvailability {
        guard lifetime.isActive, confirmedThisLaunch, let route,
              let sender = base.routed(to: route, harness: harness) else { return .unknown }
        return await sender.availability()
    }

    func send(
        _ text: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome {
        guard lifetime.isActive, confirmedThisLaunch, let route,
              let sender = base.routed(to: route, harness: harness) else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        // A cancelled sender task stops waiting, but a chunk may already be on
        // its way to the connection. Pass the route's lifetime check to the
        // writer as well, so a chunk is never written after the route moved.
        let attemptSender: any AlfonChatSender
        if route == .occipital, let live = sender as? LiveAlfonChatSender {
            attemptSender = live.fencingUploads(with: lifetime)
        } else {
            attemptSender = sender
        }
        let attempt = Task {
            try Task.checkCancellation()
            guard lifetime.isActive else { throw CancellationError() }
            return try await attemptSender.send(text, attachments, clientMessageID: clientMessageID)
        }
        let registration = lifetime.register { attempt.cancel() }
        defer { lifetime.remove(registration) }
        let outcome: EnqueueMessageOutcome
        do {
            outcome = try await withTaskCancellationHandler {
                try await attempt.value
            } onCancel: { attempt.cancel() }
        } catch {
            guard lifetime.isActive else { throw CancellationError() }
            if route == .occipital, SessionRouteRefusal.requestsLookup(error) {
                // This service proved it did not run the send. Waiting also
                // asks Home's outbox observer to look the session's route up again.
                throw UndispatchedCallError(SessionRoutePending())
            }
            if route == .occipital, error.managementCode == "session_unknown" {
                throw UndispatchedCallError(SessionRoutePending())
            }
            throw error
        }
        // A definite refusal still tells the outbox nothing reached the agent,
        // even if the directory replaced this route while the reply came back.
        guard lifetime.isActive || outcome.isMoveRefusal else { throw CancellationError() }
        return outcome
    }
}

/// Restored outbox entries can retry before Home has loaded the fleet. The
/// registry contains only route proofs; retry and delivery state stay in the outbox.
@MainActor
@Observable
final class SessionRouteRegistry {
    static var shared: SessionRouteRegistry { AppStores.current.sessionRoutes }
    private struct Key: Hashable { let computer: String?; let session: String }
    private struct ProofKey: Hashable, Codable {
        let computer: String
        let harness: String
        let session: String
    }
    private struct SavedProof: Codable {
        let key: ProofKey
        let route: String
    }
    private var bindings: [Key: SessionRouteBinding] = [:]
    private let proofFile: URL?
    private var proofs: [ProofKey: SessionRoute] = [:]

    init(proofFile: URL? = nil) {
        self.proofFile = proofFile
        if let proofFile, let data = try? Data(contentsOf: proofFile),
           let saved = try? JSONDecoder().decode([SavedProof].self, from: data) {
            for proof in saved { proofs[proof.key] = SessionRoute(rawValue: proof.route) }
        }
    }

    func binding(computer: Int, computerID: String?, harness: String, session: String) -> SessionRouteBinding {
        let saved = computerID.flatMap { proofs[ProofKey(computer: $0, harness: harness, session: session)] }
        return SessionRouteBinding(computer: computer, harness: harness, session: session,
                                   route: saved, confirmedThisLaunch: false)
    }

    func publish(_ binding: SessionRouteBinding, computerID: String?) {
        bindings[Key(computer: computerID, session: binding.session)] = binding
        guard binding.confirmedThisLaunch, let computerID else { return }
        let key = ProofKey(computer: computerID, harness: binding.harness, session: binding.session)
        guard proofs[key] != binding.route else { return }
        proofs[key] = binding.route
        guard let proofFile else { return }
        let saved = proofs.map { SavedProof(key: $0.key, route: $0.value.rawValue) }
        do {
            try FileManager.default.createDirectory(at: proofFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: proofFile, options: .atomic)
        } catch {
            // Losing an optional route hint only makes the next launch wait
            // for the directory; it must never authorize an unverified send.
        }
    }

    func forgetAll() {
        bindings = [:]
        proofs = [:]
        if let proofFile { try? FileManager.default.removeItem(at: proofFile) }
    }

    func magicContextRunner(computerID: String?, harness: String, session: String) -> String? {
        guard let binding = bindings[Key(computer: computerID, session: session)],
              binding.harness == harness, binding.lifetime.isActive else { return nil }
        return binding.magicContextRunner
    }

    func chatReadLifetime(computerID: String?, harness: String, session: String) -> SessionRouteLifetime? {
        guard let binding = bindings[Key(computer: computerID, session: session)],
              binding.harness == harness, binding.lifetime.isActive else { return nil }
        return binding.lifetime
    }

    func gate(
        base: any AlfonChatSender, session: String, computerID: String?
    ) -> SessionRouteSender? {
        guard let binding = bindings[Key(computer: computerID, session: session)] else { return nil }
        return SessionRouteSender(base: base, route: binding.route, lifetime: binding.lifetime,
                                  harness: binding.harness, confirmedThisLaunch: binding.confirmedThisLaunch)
    }

    func shareRoute(computerID: String, session: String, harness: String) -> ShareTargets.Route? {
        guard let binding = bindings[Key(computer: computerID, session: session)],
              binding.confirmedThisLaunch, binding.lifetime.isActive,
              binding.route == .occipital, binding.harness == harness, !harness.isEmpty else { return nil }
        return ShareTargets.Route(module: ModuleRoutedClient.sessionReaderModule, harness: binding.harness)
    }
}

struct SessionRouteOutboxSender: AlfonChatSender {
    let base: any AlfonChatSender
    let session: String
    let computerID: String?
    let registry: SessionRouteRegistry

    @MainActor
    init(
        base: any AlfonChatSender, session: String, computerID: String?,
        registry: SessionRouteRegistry = .shared
    ) {
        self.base = base
        self.session = session
        self.computerID = computerID
        self.registry = registry
    }

    func availability() async -> AlfonChatAvailability {
        guard let gate = await registry.gate(base: base, session: session, computerID: computerID) else {
            return .unknown
        }
        return await gate.availability()
    }

    func resolvedSender() async -> ResolvedChatSender? {
        guard let gate = await registry.gate(base: base, session: session, computerID: computerID) else {
            return nil
        }
        return await gate.resolvedSender()
    }

    func send(
        _ text: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome {
        guard let gate = await registry.gate(base: base, session: session, computerID: computerID) else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        return try await gate.send(text, attachments, clientMessageID: clientMessageID)
    }
}

@MainActor
final class SessionRouteBinding {
    let computer: Int
    let harness: String
    let session: String
    let route: SessionRoute?
    let lifetime = SessionRouteLifetime()
    /// The runner host identity, kept in memory rather than in saved route hints.
    private(set) var runner: String?
    private(set) var confirmedThisLaunch: Bool
    var lookupStartedAt: Date?

    init(computer: Int, harness: String, session: String, route: SessionRoute?, runner: String? = nil,
         confirmedThisLaunch: Bool = true) {
        self.computer = computer
        self.harness = harness
        self.session = session
        self.route = route
        self.runner = runner
        self.confirmedThisLaunch = confirmedThisLaunch
    }

    /// Saved routes can paint a chat before lookup, but cannot guess its Magic Context identity.
    var magicContextRunner: String? {
        guard confirmedThisLaunch, route != nil else { return nil }
        return runner
    }

    func matches(computer: Int, harness: String, session: String) -> Bool {
        self.computer == computer && self.harness == harness && self.session == session
    }

    func reopenedChat() -> SessionRouteBinding {
        SessionRouteBinding(computer: computer, harness: harness, session: session, route: route,
                            runner: runner, confirmedThisLaunch: confirmedThisLaunch)
    }

    func refreshed(with lookup: SessionRouteLookup) -> SessionRouteBinding {
        guard case .resolved(let resolvedRoute, let resolvedRunner) = lookup else {
            guard route == nil, confirmedThisLaunch else { return self }
            lifetime.invalidate()
            let pending = SessionRouteBinding(computer: computer, harness: harness, session: session,
                                              route: nil, confirmedThisLaunch: false)
            pending.lookupStartedAt = lookupStartedAt
            return pending
        }
        let wasConfirmed = confirmedThisLaunch
        confirmedThisLaunch = true
        lifetime.resumeWatches()
        // A saved route hint draws the chat before the lookup, but hints keep no
        // runner. When the first lookup of this launch proves the same route, it
        // only adds the runner: confirm this binding in place, so the chat built
        // on it and its open transcript watch stay, instead of being torn down
        // and rebuilt a moment after opening.
        if !wasConfirmed, route != nil, resolvedRoute == route, runner == nil {
            runner = resolvedRunner
            return self
        }
        guard resolvedRoute != route || resolvedRunner != runner || (!wasConfirmed && route == nil) else { return self }
        lifetime.invalidate()
        let updated = SessionRouteBinding(computer: computer, harness: harness, session: session,
                                          route: resolvedRoute, runner: resolvedRunner)
        updated.lookupStartedAt = lookupStartedAt
        return updated
    }

    func reader(over client: any ManagementClient, allowsStop: Bool = false,
                onReadMoved: (@MainActor @Sendable () -> Void)? = nil,
                 recheckRoute: (@MainActor @Sendable () async -> Void)? = nil) -> SessionRouteClient {
        let reader: (any ManagementClient)?
        switch route {
        case .occipital: reader = allowsStop
            ? ModuleRoutedClient.sessionSender(over: client) : ModuleRoutedClient.sessionReader(over: client)
        case nil: reader = nil
        }
        return SessionRouteClient(
            base: reader, lifetime: lifetime, computerID: client.computerID,
            allowedSessionOperations: route == .occipital
                ? ModuleRoutedClient.sessionReadOperations.union(allowsStop
                    ? [FedOperation.sessionStop.rawValue, FedOperation.sessionChatTakeBack.rawValue] : []) : nil,
            recheckRoute: route == .occipital ? recheckRoute : nil, onReadMoved: onReadMoved)
    }
}
