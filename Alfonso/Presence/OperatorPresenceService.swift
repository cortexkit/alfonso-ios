import Foundation
import LocalAuthentication
import Observation
import SignedKit

enum OperatorPresenceWatchAvailability { case offered, notOffered, retry }

@MainActor @Observable
final class OperatorPresencePrompt {
    enum Stage: Equatable { case choosing, authenticating, approving, declining, settingUp, awaitingEnd }
    enum Setup: Equatable { case checking, ready, missing }

    enum Request {
        case legacy(OperatorPresenceRequest)
        case review(OperatorPresenceReviewRequest)
        case unavailable(OperatorPresenceReviewRequest.Unavailable)

        var legacy: OperatorPresenceRequest? { if case let .legacy(value) = self { value } else { nil } }
        var review: OperatorPresenceReviewRequest? { if case let .review(value) = self { value } else { nil } }
        var unavailable: OperatorPresenceReviewRequest.Unavailable? {
            if case let .unavailable(value) = self { value } else { nil }
        }
        var id: String {
            switch self {
            case .legacy(let value): value.id
            case .review(let value): value.id
            case .unavailable(let value): value.id
            }
        }
        var isShared: Bool { legacy?.isShared ?? (reviewScope == .any) }
        var reviewScope: OperatorPresenceReviewRequest.Scope? { review?.scope ?? unavailable?.scope }
        var reviewFacts: ConfigConsentComputerFacts? { review?.facts ?? unavailable?.facts }
        var reviewAsker: String? { review?.askedBy ?? unavailable?.askedBy }
    }

    /// A repeated request can shorten its deadline but must not refresh it. The
    /// transport checks the same bound even after waiting for admission to send.
    final class Lifetime: Sendable {
        private let storage: LockedValue<OperatorPresenceDeadline>
        init(_ deadline: OperatorPresenceDeadline) { storage = LockedValue(deadline) }
        var deadline: OperatorPresenceDeadline { storage.withLock { $0 } }
        func tighten(_ deadline: OperatorPresenceDeadline) { storage.withLock { $0 = $0.tightened(to: deadline) } }
    }

    /// How long after its deadline a request may still wait for the computer's
    /// last word. Nothing can be answered in that time.
    static let endGrace: Duration = .seconds(10)

    let request: Request
    let computer: OperatorPresenceService.Computer
    let session: UInt64
    let lifetime: Lifetime
    let now: @Sendable () -> OperatorPresenceMoment
    var stage: Stage = .choosing
    var setup: Setup = .checking
    var refusal: OperatorPresenceRefusal?
    var pastDeadline = false
    var signatureRefused = false
    var reviewDeclineAvailable = false
    var keyStanding: ApprovalStanding.Verify?
    @ObservationIgnored var reviewEndSeen = false
    @ObservationIgnored var reviewExpiredDuringAuthentication = false
    /// Set once a sheet has shown this prompt. A tap never moves another
    /// request in front of it after that.
    @ObservationIgnored var wasPresented = false
    /// Face ID begins once the sheet stands, because the person has just pressed for this on the page that sent the change.
    @ObservationIgnored fileprivate(set) var startsByItself = false
    /// Whether its sheet has come in completely.
    @ObservationIgnored fileprivate var stands = false
    private(set) var computerName: String

    var canSign: Bool {
        setup == .ready && !signatureRefused && (!isReview || request.review != nil)
    }

    convenience init(_ request: OperatorPresenceRequest, computer: OperatorPresenceService.Computer, session: UInt64) {
        self.init(.legacy(request), deadline: request.deadline, computer: computer, session: session, now: { .now })
    }

    init(_ request: Request, deadline: OperatorPresenceDeadline, computer: OperatorPresenceService.Computer,
         session: UInt64, now: @escaping @Sendable () -> OperatorPresenceMoment) {
        self.request = request
        self.computer = computer
        self.session = session
        lifetime = Lifetime(deadline)
        self.now = now
        computerName = Self.displayName(nil, fallback: computer.name, request: request.legacy)
    }

    /// Whether this request came with a full review, even one this phone can't show.
    var isReview: Bool { request.legacy == nil }

    /// The end of the grace time as a date on the phone's clock. Only for what
    /// is saved to disk; ask `awaitsEnd` whether that time has passed.
    var hardEnd: Date { lifetime.deadline.wallEnd(at: now()).addingTimeInterval(Self.endGrace / .seconds(1)) }

    var awaitsEnd: Bool { lifetime.deadline.isOpen(at: now(), grace: Self.endGrace) }

    func updateComputerName(_ label: String?, fallback: String) {
        let name = Self.displayName(label, fallback: fallback, request: request.legacy)
        if computerName != name { computerName = name }
    }

    private static func displayName(_ label: String?, fallback: String, request: OperatorPresenceRequest?) -> String {
        if let label { return label }
        let name = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (request?.broadcastComputerName ?? String(localized: .Presence.hireUnnamedComputer)) : name
    }

    var canClose: Bool {
        if keyStanding?.maySayYes == false { return true }
        return switch stage {
        case .choosing: isReview || request.isShared || setup == .missing || refusal != nil
        case .settingUp, .awaitingEnd: true
        case .authenticating, .approving, .declining: false
        }
    }

    var canAnswer: Bool { stage == .choosing && !pastDeadline && lifetime.deadline.isOpen(at: now()) }
}

/// A separate data watch from the phone's foreground/attention report. Requests
/// only live in this queue and are answered through the client that delivered them.
@MainActor @Observable
final class OperatorPresenceService {
    struct Computer: Sendable {
        let id: String
        let name: String
        let identity: ObjectIdentifier
        let client: any ManagementClient
        let availability: @MainActor () async -> OperatorPresenceWatchAvailability
        let changes: @MainActor () async -> AsyncStream<Void>
        let openWatch: @Sendable () async throws -> OperatorPresenceSubscription
        let liveSession: @Sendable () -> UInt64?

        var pairedKey: String? { HexEncoding.decode(id)?.count == 32 ? id : nil }

        init(_ value: AppEnvironment.ComputerClient) {
            let client = value.client
            self.init(id: value.computer.id, name: value.computer.name, identity: ObjectIdentifier(client), client: client,
                      availability: { await client.presenceWatchAvailability() },
                      changes: { await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) },
                      openWatch: { try await client.openPresenceWatch() }, liveSession: { client.presenceSessionSerial() })
        }

        init(id: String, name: String, identity: ObjectIdentifier, client: any ManagementClient,
             availability: @escaping @MainActor () async -> OperatorPresenceWatchAvailability,
             changes: @escaping @MainActor () async -> AsyncStream<Void>,
             openWatch: @escaping @Sendable () async throws -> OperatorPresenceSubscription,
             liveSession: @escaping @Sendable () -> UInt64?) {
            self.id = id
            self.name = name
            self.identity = identity
            self.client = client
            self.availability = availability
        self.changes = changes
        self.openWatch = openWatch
        self.liveSession = liveSession
        }
    }

    struct Approvals {
        let current: @MainActor (Computer) async -> ConfigConsentKeyRegistry.Registration?
        let facts: @MainActor (Computer, UInt64) async -> ConfigConsentComputerFacts?
        let signer: @MainActor (ConfigConsentKeyRegistry.Registration) -> (any SecretApprovalSigner)?
        let setUp: @MainActor (Computer) async -> Void
        var makeReviewContext: @MainActor () -> LAContext = { LAContext() }

        static func registry(_ registry: ConfigConsentKeyRegistry) -> Self {
            Self(current: { await registry.current(computerID: $0.id, client: $0.client) },
                 facts: { await registry.currentFacts(computerID: $0.id, client: $0.client, session: $1) },
                 signer: { registry.signer(for: $0) },
                 setUp: { await registry.sessionReady(computerID: $0.id, client: $0.client) })
        }
    }

    enum Action { case approve, decline, setUp, close }

    struct Timing: Sendable {
        var now: @Sendable () -> Date = Date.init
        var monotonicNow: @Sendable () -> ContinuousClock.Instant = { .now }
        var sleepUntilCountdown: @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// Waits until the clock reaches `date`. Deadlines are absolute: a
        /// duration worked out first and slept later wakes late by however long
        /// the sleeper took to start, because calling this closure leaves the
        /// main actor.
        var sleepUntil: @Sendable (Date) async throws -> Void = { date in
            let seconds = date.timeIntervalSinceNow
            if seconds > 0 { try await Task.sleep(for: .seconds(seconds)) }
        }
        var readBackDelay: Duration = .seconds(3)

        var moment: OperatorPresenceMoment { .init(monotonic: monotonicNow(), wall: now()) }
    }

    /// Also checked by the transport just before writing, after any connection
    /// or admission wait. A closed or expired prompt can no longer send.
    private final class DispatchFence: Sendable {
        private let isOpen: @Sendable () -> Bool
        private let liveSession: @Sendable () -> UInt64?
        private let session: UInt64
        private let open = LockedValue(true)

        init(isOpen: @escaping @Sendable () -> Bool,
             liveSession: @escaping @Sendable () -> UInt64?, session: UInt64) {
            self.isOpen = isOpen
            self.liveSession = liveSession
            self.session = session
        }
        func close() { open.withLock { $0 = false } }
        func allowsDispatch() -> Bool { open.withLock { $0 && isOpen() && liveSession() == session } }
    }

    private struct WatchRun {
        let identity: ObjectIdentifier
        let generation: UUID
        let task: Task<Void, Never>
    }

    private let approvals: Approvals
    private let timing: Timing
    private let toast: (String) -> Void
    private let machineIDs: () -> [String: String]
    private let standingOwner: (String) -> ApprovalStandingOwner?
    private let changes: CheckedChanges
    @ObservationIgnored private var computers: [Computer] = []
    @ObservationIgnored private var runs: [String: WatchRun] = [:]
    @ObservationIgnored private var retired: [String: WatchRun] = [:]
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var registrationTask: Task<Void, Never>?
    @ObservationIgnored private var answerTask: Task<Void, Never>?
    @ObservationIgnored private var fence: DispatchFence?
    @ObservationIgnored private var known = OperatorPresenceKnownDeadlines()
    // Keep the rejection on an identical watch replay, not on other requests
    // from that computer. No statement or signature survives the prompt.
    @ObservationIgnored private var refusedSignatures: [String: OperatorPresenceDeadline] = [:]
    private let closedDefaults: UserDefaults?
    private static let closedKey = "presence.closedUntil"
    @ObservationIgnored private(set) var unreadableNotices = 0
    @ObservationIgnored private var openWatches: [String: ObjectIdentifier] = [:]
    @ObservationIgnored private let tapSettlement: ConfirmationTapSettlement
    private var queue: [OperatorPresencePrompt] = []
    /// What each computer says about the signed answers of this phone. Kept while the app runs, because a result can come after the watch
    /// was lost and opened again.
    @ObservationIgnored private var results: [String: Results] = [:]
    /// Answers that didn't count, the oldest first. Each stays until the person has closed it.
    private(set) var notCounted: [NotCounted] = []

    private struct Results {
        /// The pairing and the key that the answers belong to.
        var binding: ConfigConsentComputerFacts?
        var rules = PresenceResults()
        /// The question that each answer was for.
        var requests: [UInt64: String] = [:]
    }

    struct NotCounted: Equatable {
        let computer: String
        let answer: UInt64
        let reason: PresenceResults.Reason
        let words: PresenceResults.Words
        /// What the person calls the computer.
        let computerName: String
    }

    var current: OperatorPresencePrompt? { queue.first }
    #if DEBUG
    /// The queued request ids in order, so tests can see where a tap put one.
    var queuedRequestIDsForTesting: [String] { queue.map(\.request.id) }
    #endif

    init(approvals: Approvals, timing: Timing = Timing(), closedDefaults: UserDefaults? = nil,
         machineIDs: @escaping () -> [String: String] = { ComputerMachineIDs.load() },
         standingOwner: @escaping (String) -> ApprovalStandingOwner? = { _ in nil },
         changes: CheckedChanges = .shared,
         toast: @escaping (String) -> Void) {
        self.approvals = approvals
        self.timing = timing
        self.closedDefaults = closedDefaults
        self.machineIDs = machineIDs
        self.standingOwner = standingOwner
        self.changes = changes
        self.toast = toast
        tapSettlement = ConfirmationTapSettlement(timing: timing, toast: toast)
        ConfirmationWithdrawals.shared.register(self)
    }

    /// A closed request can replay on a new watch, even after relaunch. Only
    /// explicit, local closes belong here, never approvals or server outcomes.
    private func closedRequests(at now: Date) -> [String: Date] {
        guard let saved = closedDefaults?.dictionary(forKey: Self.closedKey) as? [String: Date] else { return [:] }
        let live = saved.filter { $0.value > now }
        if live.count != saved.count {
            if live.isEmpty { closedDefaults?.removeObject(forKey: Self.closedKey) }
            else { closedDefaults?.set(live, forKey: Self.closedKey) }
        }
        return live
    }

    private func close(_ prompt: OperatorPresencePrompt) {
        guard current === prompt, prompt.canClose else { return }
        guard let request = prompt.request.legacy else { finish(prompt); return }
        var closed = closedRequests(at: timing.now())
        closed[request.dismissalID(from: prompt.computer.id)] = prompt.hardEnd
        closedDefaults?.set(closed, forKey: Self.closedKey)
        removePrompts { $0 === prompt }
        updateDeadlines()
    }

    func setComputers(_ computers: [Computer]) {
        let bindingsChanged = !self.computers.elementsEqual(computers) { $0.id == $1.id && $0.identity == $1.identity }
        self.computers = computers
        if bindingsChanged {
            if let tap = tapSettlement.tap {
                tapSettlement.computerChanged(to: computers.first { $0.id == tap.computerID })
            }
            reconcileWatches()
        }
        guard !queue.isEmpty else { return }
        let names = computerDisplayNames
        for prompt in queue {
            guard let current = computers.first(where: { $0.id == prompt.computer.id }) else { continue }
            prompt.updateComputerName(names.label(for: current.id), fallback: current.name)
        }
    }

    private var computerDisplayNames: ComputerDisplayNames {
        .init(names: Dictionary(computers.compactMap { computer in
            computer.pairedKey.map { ($0, computer.name) }
        }, uniquingKeysWith: { first, _ in first }), machineIDs: machineIDs())
    }

    func setForeground(_ foreground: Bool) {
        guard self.foreground != foreground else { return }
        self.foreground = foreground
        // Leaving the foreground forgets a waiting tap and its read.
        if !foreground { tapSettlement.drop() }
        reconcileWatches()
    }

    func stop() {
        setForeground(false)
        tapSettlement.drop()
        cancelCurrentWork()
        expiryTask?.cancel()
        expiryTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        refusedSignatures.removeAll()
    }

    private func reconcileWatches() {
        // Settings and pairing changes can replace every client. Keep watches
        // on unchanged clients; on replacements, the new watches replay open requests.
        for (id, run) in runs where !foreground || !computers.contains(where: { $0.id == id && $0.identity == run.identity }) {
            run.task.cancel()
            runs[id] = nil
            retired[id] = run
            openWatches[id] = nil
        }
        removePrompts { prompt in
            !foreground || runs[prompt.computer.id]?.identity != prompt.computer.identity
        }
        updateDeadlines()
        guard foreground else { return }
        for computer in computers where runs[computer.id] == nil {
            let id = computer.id
            let previous = retired[id]?.task
            let generation = UUID()
            let task = Task { [weak self] in
                // A quick replacement must not open two watches to one computer.
                await previous?.value
                if !Task.isCancelled { await self?.watch(computer, generation: generation) }
                if self?.retired[id]?.generation == generation { self?.retired[id] = nil }
                if self?.runs[id]?.generation == generation { self?.runs[id] = nil }
            }
            runs[id] = WatchRun(identity: computer.identity, generation: generation, task: task)
        }
    }

    private func watch(_ computer: Computer, generation: UUID) async {
        let changes = await computer.changes()
        var updates = changes.makeAsyncIterator()
        var retrySeconds = 1
        while !Task.isCancelled {
            let availability = await computer.availability()
            guard !Task.isCancelled else { return }
            switch availability {
            case .notOffered:
                guard await updates.next() != nil else { return }
                retrySeconds = 1
                continue
            case .retry:
                break
            case .offered:
                let openedAt = Date()
                let end = await readWatch(computer, generation: generation)
                guard !Task.isCancelled else { return }
                if Date().timeIntervalSince(openedAt) >= WatchLoop.healthyOpenTime { retrySeconds = 1 }
                if end == ManagementWatchEnd.notExposed || end == ManagementWatchEnd.revoked
                    || WatchLoop.sessionDecidedReasons.contains(end) {
                    guard await updates.next() != nil else { return }
                    retrySeconds = 1
                    continue
                }
            }
            // An idle screen may not make any reads to reestablish a lost
            // session. Try again with a bounded delay, but do not poll a catalog
            // that has already said it doesn't offer the watch.
            do { try await Task.sleep(for: .seconds(retrySeconds)) } catch { return }
            retrySeconds = min(30, retrySeconds * 2)
        }
    }

    private func readWatch(_ computer: Computer, generation: UUID) async -> String {
        let opened: OperatorPresenceSubscription
        do { opened = try await computer.openWatch() }
        catch { return (error as? ManagementWatchEnd)?.reason ?? ManagementWatchEnd.sessionLost }
        var reason = ManagementWatchEnd.sessionLost
        if !Task.isCancelled, runs[computer.id]?.generation == generation {
            openWatches[computer.id] = computer.identity
            tapSettlement.watchOpened(computer)
            for await event in opened.watch.events {
                guard !Task.isCancelled, runs[computer.id]?.generation == generation,
                      computer.liveSession() == opened.session else { break }
                switch event {
                case .notice(let bytes):
                    // Only an ordinary notice is a question or the end of one. A result is never read as an end.
                    guard readResult(bytes, from: computer) else { continue }
                    if let notice = try? OperatorPresenceNotice.decode(bytes, receivedAt: timing.moment) {
                        if case let .request(request) = notice, request.isShared, !opened.includesShared { continue }
                        receive(notice, from: computer, session: opened.session)
                        continue
                    }
                    unreadableNotices += 1
                    if let id = OperatorPresenceNotice.malformedBroadcastID(bytes), find(id, computer: computer) == nil {
                        continue
                    }
                    reason = ManagementWatchEnd.undecodable
                case .ended(let end): reason = end.reason
                }
                break
            }
            if runs[computer.id]?.generation == generation {
                // Nothing from a lost stream is carried into its replacement.
                openWatches[computer.id] = nil
                removePrompts { $0.computer.identity == computer.identity }
                updateDeadlines()
            }
        }
        await opened.watch.cancel()
        return reason
    }

    /// False if `notice` says whether an answer of this phone counted, or tries to.
    private func readResult(_ notice: Data, from computer: Computer) -> Bool {
        let known = results[computer.id] ?? Results()
        results[computer.id] = known
        switch known.rules.notice(notice, now: AppApprovalHands.steady(timing.moment.monotonic)) {
        case .ordinary: return true
        case .ignored: return false
        case .matched(let answer, let reason):
            // The computer has the answer, even if the call that took it there hasn't come back.
            if let request = known.requests[answer], let prompt = find(request, computer: computer) { finish(prompt) }
            guard let reason else { return false }
            let name = computerDisplayNames.label(for: computer.id) ?? computers.first { $0.id == computer.id }?.name ?? computer.name
            guard let words = known.rules.words(reason, computer: name, languages: Bundle.main.preferredLocalizations) else { return false }
            notCounted.append(.init(computer: computer.id, answer: answer, reason: reason, words: words, computerName: name))
            return false
        }
    }

    /// Notes a signed answer before it goes out, so that the computer's result finds it.
    private func note(_ params: [String: any Sendable], of prompt: OperatorPresencePrompt) {
        guard let statement = params["statement"] as? String, let signature = (params["signature"] as? String).flatMap({ Data(base64Encoded: $0) })
        else { return }
        let binding = prompt.request.legacy?.facts ?? prompt.request.reviewFacts
        var known = results[prompt.computer.id] ?? Results()
        if known.binding != binding { known = Results(binding: binding) }
        if let answer = known.rules.sent(request: prompt.request.id, statement: Data(statement.utf8), signature: signature,
                                         now: AppApprovalHands.steady(timing.moment.monotonic)) {
            known.requests[answer] = prompt.request.id
        }
        results[prompt.computer.id] = known
    }

    /// The person has closed the oldest notice. Nothing is sent.
    func closeNotCounted() {
        if !notCounted.isEmpty { notCounted.removeFirst() }
    }

    private func receive(_ notice: OperatorPresenceNotice, from computer: Computer, session: UInt64) {
        let timing = self.timing
        switch notice {
        case .request(let request):
            let now = timing.moment
            if request.isShared, request.facts.computer != computer.id { return }
            let isNew = !known.has(request: request.id, computer: computer.id)
            guard let deadline = known.tighten(request.deadline, request: request.id, computer: computer.id, at: now)
            else { return }
            if let previous = find(request.id, computer: computer) {
                previous.lifetime.tighten(deadline)
                updateDeadlines()
                return
            }
            if request.isShared, !deadline.isOpen(at: now) { return }
            refusedSignatures = refusedSignatures.filter { $0.value.isOpen(at: now) }
            let identity = request.dismissalID(from: computer.id)
            guard deadline.isOpen(at: now, grace: OperatorPresencePrompt.endGrace),
                  closedRequests(at: now.wall)[identity] == nil else { return }
            let prompt = OperatorPresencePrompt(.legacy(request), deadline: deadline, computer: computer, session: session,
                                                now: { timing.moment })
            let currentName = computers.first { $0.id == computer.id }?.name ?? computer.name
            prompt.updateComputerName(computerDisplayNames.label(for: computer.id), fallback: currentName)
            if refusedSignatures[identity] != nil {
                prompt.signatureRefused = true
                prompt.refusal = .badStatement
            }
            // A question to this phone alone comes from a call of this phone: CortexKit sends every other one to all of the person's devices.
            // One that has come before is older than this change.
            // A change matches only one question, even if that one has to wait behind another.
            if isNew, !request.isShared, changes.take(computer: computer.id, session: session, kind: request.kind) {
                prompt.startsByItself = queue.isEmpty && !prompt.signatureRefused
            }
            queue.append(prompt)
            if let tap = tapSettlement.tap, tap.matches(request, from: computer.id) {
                tapSettlement.drop()
                bringForward(prompt)
            }
            updateDeadlines()
            checkRegistration()
        case .review(let request):
            receiveReview(.review(request), deadline: request.deadline, from: computer, session: session)
        case .reviewUnavailable(let id, _, let fallback):
            if let fallback {
                receiveReview(.unavailable(fallback), deadline: fallback.deadline, from: computer, session: session)
            } else if let id, let previous = find(id, computer: computer) {
                // A broken replacement cannot leave the previous text answerable.
                removePrompts { $0 === previous }
                updateDeadlines()
            }
        case .replayed:
            // The phone shows each request as it arrives, so it has no use for
            // the end of the list.
            break
        case .ended(let id, let reason):
            known.end(request: id, computer: computer.id, at: timing.moment)
            guard let prompt = find(id, computer: computer) else { return }
            if reason == "expired", prompt.isReview,
               prompt.stage == .authenticating || prompt.reviewExpiredDuringAuthentication {
                expire(prompt)
                updateDeadlines()
                return
            }
            let message: String? = switch reason {
            case "expired": String(localized: .Presence.verifyExpired)
            // A cancellation and an answer on a different device both withdraw the request.
            case "withdrawn": prompt.request.isShared
                ? String(localized: .Presence.verifyNoLongerOpen) : String(localized: .Presence.verifyWithdrawn)
            default: nil
            }
            finish(prompt, toast: message)
        }
    }

    private func receiveReview(_ request: OperatorPresencePrompt.Request, deadline received: OperatorPresenceDeadline,
                               from computer: Computer, session: UInt64) {
        let timing = self.timing
        let now = timing.moment
        guard let deadline = known.tighten(received, request: request.id, computer: computer.id, at: now) else { return }
        let previous = find(request.id, computer: computer)
        if let previous, previous.session == session {
            let sameReview = request.review != nil && previous.request.review?.digest == request.review?.digest
                && previous.request.reviewFacts == request.reviewFacts && previous.request.reviewScope == request.reviewScope
            let sameFallback = request.unavailable != nil && previous.request.unavailable != nil
                && previous.request.reviewAsker == request.reviewAsker && previous.request.reviewFacts == request.reviewFacts
                && previous.request.reviewScope == request.reviewScope
            if sameReview || sameFallback {
                previous.lifetime.tighten(deadline)
                updateDeadlines()
                return
            }
        }
        guard deadline.isOpen(at: now) else {
            if let previous { removePrompts { $0 === previous }; updateDeadlines() }
            return
        }
        let prompt = OperatorPresencePrompt(request, deadline: deadline, computer: computer, session: session,
                                            now: { timing.moment })
        let currentName = computers.first { $0.id == computer.id }?.name ?? computer.name
        prompt.updateComputerName(computerDisplayNames.label(for: computer.id), fallback: currentName)
        if let previous, let index = queue.firstIndex(where: { $0 === previous }) {
            if current === previous { cancelCurrentWork() }
            // Replace the prompt, not its contents, so an old sheet or a check
            // still returning from Face ID can never answer the new review.
            queue[index] = prompt
        } else {
            queue.append(prompt)
        }
        if let tap = tapSettlement.tap, matches(tap, prompt) {
            tapSettlement.drop()
            bringForward(prompt)
        }
        updateDeadlines()
        checkRegistration()
    }

    private func find(_ id: String, computer: Computer) -> OperatorPresencePrompt? {
        queue.first { $0.computer.identity == computer.identity && $0.request.id == id }
    }

    /// A verified tap on a waiting-confirmation alert. It only marks which
    /// request should come next: a request already queued from that
    /// computer's live watch with the same reference and expiry is brought
    /// forward, and otherwise the tap waits for the watch (see
    /// `ConfirmationTapSettlement`). Never a reason to create, answer or
    /// unlock a prompt.
    func expect(_ tap: ConfirmationTap) {
        if let prompt = queue.first(where: { matches(tap, $0) }) {
            tapSettlement.drop()
            bringForward(prompt)
            return
        }
        let computer = computers.first { $0.id == tap.computerID }
        tapSettlement.hold(tap, computer: computer,
                           watchOpen: computer.map { openWatches[$0.id] == $0.identity } ?? false)
    }

    private func matches(_ tap: ConfirmationTap, _ prompt: OperatorPresencePrompt) -> Bool {
        if let request = prompt.request.legacy { return tap.matches(request, from: prompt.computer.id) }
        guard let review = prompt.request.review, review.scope == .any else { return false }
        return prompt.computer.id == tap.computerID && review.facts.computer == tap.computerID
            && review.confirmationReference == tap.reference && review.expiresAtMs == tap.expiresAtMs
    }

    /// An authenticated withdrawal of an alert drops a tap still waiting on it.
    func withdraw(computerID: String, requestRef: String) {
        guard let reference = ConfirmationReference(requestRef) else { return }
        tapSettlement.withdraw(computerID: computerID, reference: reference)
    }

    /// Moves a tapped request to the front, or right behind a prompt that is
    /// already shown or answering, which never changes under a finger. The
    /// other requests keep their order.
    private func bringForward(_ prompt: OperatorPresencePrompt) {
        guard let index = queue.firstIndex(where: { $0 === prompt }) else { return }
        let held = current.map { $0.wasPresented || $0.stage != .choosing } ?? false
        let target = held ? 1 : 0
        guard index > target else { return }
        let previous = current
        queue.remove(at: index)
        queue.insert(prompt, at: target)
        if current !== previous {
            cancelCurrentWork()
            checkRegistration()
        }
    }

    private func removePrompts(where shouldRemove: (OperatorPresencePrompt) -> Bool) {
        guard queue.contains(where: shouldRemove) else { return }
        let previous = current
        queue.removeAll(where: shouldRemove)
        if current !== previous {
            cancelCurrentWork()
            checkRegistration()
        }
    }

    private func updateDeadlines() {
        expiryTask?.cancel()
        expiryTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        guard foreground else { return }
        let now = timing.moment
        for prompt in queue where !prompt.lifetime.deadline.isOpen(at: now) { expire(prompt) }
        // An expired review stays only while it is shown, until the person closes it.
        let visible = current
        removePrompts { $0.isReview && $0.pastDeadline && $0 !== visible }
        // Waiting for a final notice makes sense after an answer leaves.
        // A shared check still at the unlock step has sent nothing and must
        // not block the next question during those extra ten seconds.
        func expired(_ prompt: OperatorPresencePrompt) -> Bool {
            guard !prompt.isReview else { return false }
            if !prompt.lifetime.deadline.isOpen(at: now, grace: OperatorPresencePrompt.endGrace) { return true }
            guard prompt.request.isShared, prompt.pastDeadline else { return false }
            return prompt.stage == .choosing || prompt.stage == .settingUp
        }
        if queue.contains(where: expired) {
            removePrompts(where: expired)
            toast(String(localized: .Presence.verifyExpired))
        }
        // Each kind of deadline needs a sleeper on its own clock. Waking for one
        // checks every request against both.
        var dates = Array(closedRequests(at: now.wall).values)
        var countdowns: [ContinuousClock.Instant] = []
        for prompt in queue where !(prompt.isReview && prompt.pastDeadline) {
            let deadline = prompt.lifetime.deadline
            let grace = prompt.pastDeadline ? OperatorPresencePrompt.endGrace : .zero
            if let wall = deadline.wall { dates.append(wall.addingTimeInterval(grace / .seconds(1))) }
            if let countdown = deadline.countdown { countdowns.append(countdown + grace) }
        }
        let timing = self.timing
        if let next = dates.min() {
            expiryTask = Task { [weak self] in
                do { try await timing.sleepUntil(next) } catch { return }
                guard !Task.isCancelled else { return }
                self?.updateDeadlines()
            }
        }
        if let earliest = countdowns.min() {
            // The computer may name any time left. A sleep of many years can
            // overflow in the system, so look again after a day at the latest.
            let next = min(earliest, now.monotonic + .seconds(86_400))
            countdownTask = Task { [weak self] in
                do { try await timing.sleepUntilCountdown(next) } catch { return }
                guard !Task.isCancelled else { return }
                self?.updateDeadlines()
            }
        }
    }

    private func expire(_ prompt: OperatorPresencePrompt) {
        guard !prompt.pastDeadline else { return }
        prompt.pastDeadline = true
        guard current === prompt else { return }
        fence?.close()
        if prompt.stage == .authenticating {
            prompt.reviewExpiredDuringAuthentication = prompt.isReview
            cancelCurrentWork()
            prompt.stage = .choosing
        }
    }

    private func finish(_ prompt: OperatorPresencePrompt, toast message: String? = nil) {
        let wasCurrent = current === prompt
        known.end(request: prompt.request.id, computer: prompt.computer.id, at: timing.moment)
        removePrompts { $0 === prompt }
        if wasCurrent, let message { toast(message) }
        updateDeadlines()
    }

    private func cancelCurrentWork() {
        fence?.close()
        fence = nil
        answerTask?.cancel()
        answerTask = nil
        registrationTask?.cancel()
        registrationTask = nil
    }

    func updateStanding(_ standing: ApprovalStanding.Standing, on prompt: OperatorPresencePrompt,
                        words: ApprovalStanding.Words) {
        guard current === prompt else { return }
        let next = try? ApprovalStanding.verify(standing, words: words)
        guard next != prompt.keyStanding else { return }
        prompt.keyStanding = next
        if next?.maySayYes == false, prompt.stage != .awaitingEnd, answerTask != nil {
            // Invalidate the write before dismissing the check, even if the signer is about to return.
            fence?.close()
            fence = nil
            answerTask?.cancel()
            answerTask = nil
            prompt.stage = .choosing
        }
    }

    private func checkRegistration() {
        guard let prompt = current, prompt.setup == .checking, !prompt.pastDeadline, registrationTask == nil else { return }
        registrationTask = Task { [weak self, weak prompt] in
            guard let self, let prompt, !Task.isCancelled, prompt.computer.liveSession() == prompt.session else { return }
            if prompt.isReview {
                let facts = await approvals.facts(prompt.computer, prompt.session)
                guard !Task.isCancelled, prompt.computer.liveSession() == prompt.session else { return }
                prompt.reviewDeclineAvailable = facts != nil && facts == prompt.request.reviewFacts
                    && facts?.computer == prompt.computer.id
                if prompt.request.review == nil || !prompt.reviewDeclineAvailable {
                    prompt.setup = .missing
                    registrationTask = nil
                    return
                }
            }
            var registration = await approvals.current(prompt.computer)
            if registration == nil, !Task.isCancelled, prompt.computer.liveSession() == prompt.session {
                await approvals.setUp(prompt.computer)
                if !Task.isCancelled { registration = await approvals.current(prompt.computer) }
            }
            guard !Task.isCancelled, prompt.computer.liveSession() == prompt.session else { return }
            prompt.setup = registration?.session == prompt.session ? .ready : .missing
            registrationTask = nil
            startIfReady(prompt)
        }
    }

    /// The sheet of this question has come in, so the person can see what Face ID is for.
    func stands(_ prompt: OperatorPresencePrompt) {
        prompt.stands = true
        startIfReady(prompt)
    }

    /// Once at most: if the check is cancelled or fails, the sheet waits for a press like any other.
    private func startIfReady(_ prompt: OperatorPresencePrompt) {
        guard prompt.startsByItself, prompt.stands, prompt.setup == .ready, current === prompt else { return }
        prompt.startsByItself = false
        perform(.approve, on: prompt)
    }

    func perform(_ action: Action, on prompt: OperatorPresencePrompt) {
        // Closing sends nothing and must work even when the session check is
        // exactly what failed. It cannot stand in for a verified Decline.
        let owner = standingOwner(prompt.computer.id)
        if case .close = action {} else {
            guard prompt.keyStanding?.maySayYes != false, owner?.allowsPresenceAnswer() != false else { return }
        }
        switch action {
        case .close: close(prompt); return
        case .approve: guard prompt.canSign, !prompt.isReview || prompt.reviewEndSeen else { return }
        case .decline: guard !prompt.isReview || prompt.reviewDeclineAvailable else { return }
        case .setUp: guard !prompt.isReview, prompt.setup == .missing else { return }
        }
        guard foreground, current === prompt, answerTask == nil, prompt.canAnswer else { return }
        guard prompt.computer.liveSession() == prompt.session else {
            prompt.refusal = .notVerified
            return
        }
        let timing = self.timing
        let lifetime = prompt.lifetime
        let fence = DispatchFence(isOpen: { lifetime.deadline.isOpen(at: timing.moment) && owner?.allowsPresenceAnswer() != false },
                                  liveSession: prompt.computer.liveSession, session: prompt.session)
        self.fence = fence
        answerTask = Task { [weak self, weak prompt] in
            guard let self, let prompt, !Task.isCancelled else { return }
            defer {
                if self.fence === fence {
                    self.fence = nil
                    answerTask = nil
                    if prompt.stage != .awaitingEnd { prompt.stage = .choosing }
                }
            }
            switch action {
            case .close: return
            case .approve:
                if let review = prompt.request.review { await approveReview(review, prompt: prompt, fence: fence) }
                else { await approve(prompt, fence: fence) }
            case .decline:
                await decline(prompt, fence: fence)
            case .setUp:
                prompt.stage = .settingUp
                await approvals.setUp(prompt.computer)
                if !Task.isCancelled, await approvals.current(prompt.computer)?.session == prompt.session,
                   !Task.isCancelled, fence.allowsDispatch() {
                    prompt.setup = .ready
                    prompt.refusal = nil
                }
            }
        }
    }

    private func approve(_ prompt: OperatorPresencePrompt, fence: DispatchFence) async {
        guard let request = prompt.request.legacy else { return }
        guard request.summaryMatchesHash, let statement = request.statement else {
            prompt.refusal = .notVerified
            return
        }
        prompt.stage = .authenticating
        prompt.refusal = nil
        let registration = await approvals.current(prompt.computer)
        guard !Task.isCancelled, fence.allowsDispatch() else { return }
        guard let registration, registration.session == prompt.session else {
            prompt.setup = .checking
            checkRegistration()
            return
        }
        guard registration.facts == request.facts else {
            prompt.refusal = .notVerified
            return
        }
        guard let signer = approvals.signer(registration), let publicKey = try? signer.publicKeyX963() else {
            prompt.setup = .missing
            return
        }
        // Every signature asks for Face ID or the device's other owner check.
        // A cancelled or failed check never dispatches anything.
        let signature: Data
        do {
            signature = try await OperatorPresenceSigning.sign(statement, with: signer)
        } catch {
            guard !Task.isCancelled, current === prompt, fence.allowsDispatch() else { return }
            if error == .signingKeyUnavailable(.authenticationRefused) {
                if request.isShared {
                    // A failed or cancelled unlock is a local close, not a Decline.
                    prompt.stage = .choosing
                    close(prompt)
                } else {
                    prompt.refusal = .verificationIncomplete
                }
            } else {
                prompt.refusal = .notSent
            }
            return
        }
        guard !Task.isCancelled, fence.allowsDispatch(),
              SecretSignature.isValid(signature, for: statement, publicKey: publicKey),
              await approvals.current(prompt.computer) == registration,
              !Task.isCancelled, fence.allowsDispatch() else {
            if !Task.isCancelled { prompt.refusal = .notSent }
            return
        }
        prompt.stage = .approving
        await send(OperatorPresenceSigning.parameters(requestID: request.id, statement: statement, signature: signature),
                   prompt: prompt, fence: fence)
    }

    private func approveReview(_ request: OperatorPresenceReviewRequest, prompt: OperatorPresencePrompt,
                               fence: DispatchFence) async {
        prompt.stage = .authenticating
        prompt.refusal = nil
        let context = ApprovalAuthenticationContext(approvals.makeReviewContext(), reason: VerificationWords.title)
        do {
            let parameters = try await request.approve(on: prompt.computer, session: prompt.session,
                                                        approvals: approvals, context: context, isCurrent: {
                self.current === prompt && prompt.reviewEndSeen && fence.allowsDispatch()
            }, now: { timing.moment })
            guard !Task.isCancelled, fence.allowsDispatch() else { return }
            guard let parameters else { prompt.refusal = .notVerified; return }
            prompt.stage = .approving
            await send(parameters, prompt: prompt, fence: fence)
        } catch {
            guard !Task.isCancelled, current === prompt, fence.allowsDispatch() else { return }
            if (error as? SecretFault) == .signingKeyUnavailable(.authenticationRefused) {
                context.invalidate()
                prompt.stage = .choosing
                close(prompt)
            } else {
                prompt.refusal = .notSent
            }
        }
    }

    private func decline(_ prompt: OperatorPresencePrompt, fence: DispatchFence) async {
        prompt.stage = .declining
        prompt.refusal = nil
        let facts = await approvals.facts(prompt.computer, prompt.session)
        guard !Task.isCancelled, fence.allowsDispatch() else { return }
        if let review = prompt.request.review {
            guard let parameters = review.unsignedDeclineParameters(matching: facts, at: timing.moment) else {
                prompt.refusal = .notVerified
                return
            }
            await send(parameters, prompt: prompt, fence: fence)
            return
        }
        if let unavailable = prompt.request.unavailable {
            guard let facts, facts.computer == prompt.computer.id, facts == unavailable.facts else {
                prompt.reviewDeclineAvailable = false
                return
            }
        } else if facts != prompt.request.legacy?.facts {
            prompt.refusal = .notVerified
            return
        }
        await send(["request_id": prompt.request.id, "answer": "decline"], prompt: prompt, fence: fence)
    }

    private func send(_ params: [String: any Sendable], prompt: OperatorPresencePrompt, fence: DispatchFence) async {
        // The phone uses callosum.presence_answer for both kinds of answer.
        // Connected Devices sends presence.review_answer on the daemon side.
        let method = FedOperation.presenceAnswer.rawValue
        let client = prompt.computer.client
        guard !Task.isCancelled, fence.allowsDispatch() else { return }
        note(params, of: prompt)
        do {
            _ = try await client.callTracked(method: method, params: params, dispatchAllowed: fence.allowsDispatch)
            guard !Task.isCancelled else { return }
            if prompt.awaitsEnd { finish(prompt) }
            else { updateDeadlines() }
        } catch {
            guard !Task.isCancelled else { return }
            guard prompt.awaitsEnd else { updateDeadlines(); return }
            if applyRefusal(error, to: prompt) { return }
            let tracked = error as? ManagementTrackedCallError
            if (tracked?.underlying ?? error).provedNotSent { prompt.refusal = .notSent; return }
            prompt.stage = .awaitingEnd
            if let effect = tracked?.effect {
                await readBack(effect, method: method, prompt: prompt)
            }
        }
    }

    private func applyRefusal(_ error: any Error, to prompt: OperatorPresencePrompt) -> Bool {
        guard let refusal = OperatorPresenceRefusal(error: error) else { return false }
        switch refusal {
        case .unknown, .expired, .alreadyAnswered:
            finish(prompt, toast: refusal.sentence(computer: VisibleCodes.display(prompt.computerName)))
        case .badStatement, .other, .notVerified, .notSent, .verificationIncomplete:
            // A rejected signature leaves the shared request open. Decline
            // is still possible, but don't submit the same statement again.
            if refusal == .badStatement, let request = prompt.request.legacy, request.isShared {
                refusedSignatures[request.dismissalID(from: prompt.computer.id)] = prompt.lifetime.deadline
                prompt.signatureRefused = true
            } else if refusal == .badStatement, prompt.isReview {
                prompt.signatureRefused = true
            }
            prompt.refusal = refusal
            prompt.stage = .choosing
        }
        return true
    }

    private func readBack(_ effect: String, method: String, prompt: OperatorPresencePrompt) async {
        let client = prompt.computer.client
        while !Task.isCancelled, prompt.awaitsEnd {
            let outcome = await client.settledMutation(effect: effect, method: method, timeout: .seconds(3))
            guard !Task.isCancelled, prompt.awaitsEnd else { return }
            switch outcome {
            case .reply: finish(prompt); return
            case .refused(let error):
                if applyRefusal(error, to: prompt) { return }
            case .notSent: prompt.refusal = .notSent; prompt.stage = .choosing; return
            case .indeterminate, .unknown: break
            }
            // Read the same effect again, never send a second answer while the
            // original might already have reached the computer.
            do { try await timing.sleep(timing.readBackDelay) } catch { return }
        }
    }
}
