import Foundation
import Observation
import os
import SubcFed

/// A phone waiting for another of the account's devices to approve it.
///
/// Each poll reads the request; when it shows active, the phone asks for a
/// collect challenge, signs it and collects its device token, which then goes
/// through the same completion as an ordinary enrollment. Polls are never
/// closer together than the account's `retry_after_s`, and the caller polls
/// only while the waiting screen shows and the app is active.
///
/// Refusals are read by status and code. One that refuses or fails a step
/// ends that poll: nothing else is sent until the next one, except that an
/// `auth_failed` read is answered at once by refreshing the enrollment token.
/// A refusal this build doesn't know waits for the next poll like a network
/// failure.
@MainActor
@Observable
final class JoiningApprovalModel {
    enum Phase: Equatable {
        /// The request is pending.
        case waiting
        /// The account shows the request active; the phone is collecting.
        case approved
        /// The collect reply was signed by an account key other than the one
        /// this phone recorded. Polling stops until the person decides.
        case keyMismatch
        /// The request named a push sealing key that this phone no longer stores.
        case missingPushKey
        /// The request is over without this phone joining.
        case ended(Ending)
        /// The phone joined.
        case completed
    }

    enum CompletionRefusal: Error {
        case missingPushKey
    }

    enum Ending: Equatable {
        /// This phone withdrew it.
        case withdrawn
        /// Someone cancelled it, from another device or the account.
        case cancelled
        /// The account no longer has it, or this phone lost its token.
        case unavailable
    }

    /// A line under the request about the last thing that went wrong.
    enum Notice: Equatable {
        /// A poll got no usable answer.
        case checkFailed
        /// Nothing shows that the account's signing key comes from CortexKit.
        case accountKeyUnproven
        /// The account service no longer understands this version of the app.
        case appTooOld
        /// The account answered that it's changing its approval settings.
        case accountChanging
        case withdrawFailed
        case missingPushKey
        /// The device token arrived but couldn't be stored or was refused.
        case couldNotFinish(EnrollmentFailureNotice)
    }

    private(set) var record: PendingEnrollment
    private(set) var view: DeviceApprovalEnrollmentView
    /// The code the approving device shows, from this phone's own keys.
    let comparisonCode: String
    private(set) var phase: Phase
    private(set) var notice: Notice?
    private(set) var isWithdrawing = false
    private(set) var storageBlocked = false

    private let storage: PendingEnrollmentStorage
    private let calls: JoiningEnrollmentCalls
    private let now: () -> Date
    private let trust: () -> AccountKeyTrust
    private let complete: (Data) async throws -> Void
    private let isOwner: () -> Bool
    private let preferences: SharedPreferences
    private let checkIdentity: () throws -> Void
    private var enrollmentToken: String?
    private var storageBlockVersion = 0
    /// A signed collect proof kept for the next poll after `activation_pending`
    /// or an unanswered collect, so the same proof is sent again until its
    /// challenge expires.
    private var heldCollect: JoiningEnrollmentCalls.SignedProof?
    /// Set when the token was refused; the next poll refreshes it first.
    private var needsRefresh = false
    /// The poll or withdrawal in progress. They run one at a time.
    private var running: Task<Void, Never>?
    private var presentation = UUID()

    /// The token is refreshed once it has less than this left.
    static let refreshMargin: TimeInterval = 24 * 3_600

    init(
        record: PendingEnrollment,
        storage: PendingEnrollmentStorage,
        calls: JoiningEnrollmentCalls,
        now: @escaping () -> Date = { Date() },
        enrollmentToken: String? = nil,
        isOwner: @escaping () -> Bool = { true },
        preferences: SharedPreferences = .current,
        checkIdentity: @escaping () throws -> Void = {},
        trust: (() -> AccountKeyTrust)? = nil,
        complete: @escaping (Data) async throws -> Void
    ) throws {
        self.record = record
        let view = try record.view()
        self.view = view
        comparisonCode = try record.comparisonCode()
        self.storage = storage
        self.calls = calls
        self.now = now
        self.enrollmentToken = enrollmentToken
        self.isOwner = isOwner
        self.preferences = preferences
        self.checkIdentity = checkIdentity
        self.trust = trust ?? { AccountClient(preferences: preferences).collectTrust() }
        self.complete = complete
        switch view.state {
        case "active": phase = .approved
        case "cancelled": phase = .ended(.cancelled)
        default: phase = .waiting
        }
    }

    /// Whether polls continue.
    var polls: Bool { !storageBlocked && (phase == .waiting || phase == .approved) }
    var nextPollAt: Date { record.nextPollAt }

    func matchesSavedRequest(_ saved: PendingEnrollment) -> Bool {
        record.isSameRequest(as: saved, account: view.account.rawValue)
    }

    func resumeStorage(record: PendingEnrollment, token: String) -> Bool {
        guard matchesSavedRequest(record), enrollmentToken == nil || enrollmentToken == token else { return false }
        enrollmentToken = token
        storageBlocked = false
        return true
    }

    /// Rechecks both halves after suspension, not just the bearer slot. A late reply
    /// must never update or remove a pair installed by another owner.
    func ownsSavedRequest() -> Bool { currentToken() != nil }

    /// A new presentation may poll immediately, even if a network reply to
    /// the dismissed presentation is still outstanding.
    func invalidatePresentation() {
        presentation = UUID()
        running?.cancel()
        running = nil
        isWithdrawing = false
    }

    /// The live flow now owns retirement and handover; neither needs the wait.
    func markCommitted() {
        phase = .completed
        enrollmentToken = nil
    }

    /// Captures a restored wait's baseline as soon as its settings can be read.
    func observeIdentity() {
        guard isOwner(), phase != .missingPushKey else { return }
        do { try checkIdentity() } catch {
            notice = .couldNotFinish(EnrollmentFailureNotice(error, while: .enroll))
        }
    }

    private func identityAllowsPolling(at start: Date) -> Bool {
        do {
            try checkIdentity()
            return true
        } catch {
            notice = .couldNotFinish(EnrollmentFailureNotice(error, while: .enroll))
            schedule(at: max(start, now()))
            return false
        }
    }

    private func currentToken(withdrawing: Bool = false) -> String? {
        guard !Task.isCancelled, isOwner(), !storageBlocked, phase != .completed else { return nil }
        let saved = storage.observe()
        if let file = saved.file.value, !matchesSavedRequest(file) { return nil }
        if let token = saved.token.value, let enrollmentToken, token != enrollmentToken { return nil }
        if saved.hasTemporaryHalf {
            if withdrawing { notice = .withdrawFailed }
            storageBlocked = true
            storageBlockVersion += 1
            return nil
        }
        guard case let .resumable(_, token) = saved.state else { return nil }
        enrollmentToken = token
        return token
    }

    // MARK: Polling

    /// One poll. Does nothing once the request is over or stopped.
    func poll() async {
        await exclusively { await self.pollNow() }
    }

    private func pollNow() async {
        guard polls else { return }
        guard var token = currentToken() else { return }
        let start = now()
        guard identityAllowsPolling(at: start) else { return }
        if needsRefresh || refreshDue(at: start) {
            guard let fresh = await refreshToken(token, at: start), ownsSavedRequest() else { return }
            token = fresh
        }
        let status: JoiningEnrollmentCalls.Status
        do {
            status = try await calls.status(enrollmentID: record.enrollmentID, token: token)
        } catch {
            guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
            let failure = Self.failure(error)
            if case .refused(401, "auth_failed", _) = failure {
                // Past its seven days the token is refused for reads but still
                // accepted for a refresh. The next poll reads with the new one.
                if await refreshToken(token, at: start) != nil, ownsSavedRequest() { schedule(at: start) }
                return
            }
            return handle(failure, at: start)
        }
        guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
        guard record.matchesRequest(status.view), status.view.account == view.account else {
            notice = .checkFailed
            schedule(at: start)
            return
        }
        adopt(status, at: start)
        notice = nil
        switch status.view.state {
        case "pending":
            phase = .waiting
            heldCollect = nil
        case "cancelled":
            end(.cancelled)
        case "active":
            await collect(token: token, at: start)
        default:
            notice = .checkFailed
        }
    }

    private func collect(token: String, at start: Date) async {
        guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
        phase = .approved
        if let held = heldCollect,
           held.expiresAt <= now() || held.challenge.enrollmentVersion != view.stateVersion {
            heldCollect = nil
        }
        let proof: JoiningEnrollmentCalls.SignedProof
        if let held = heldCollect {
            proof = held
        } else {
            do {
                proof = try await calls.signedProof(for: view, purpose: .collect, token: token)
            } catch {
                guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
                return handle(Self.failure(error), at: start)
            }
            guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
            heldCollect = proof
        }
        let body: Data
        do {
            body = try await calls.collect(proof, token: token, account: view.account.rawValue, trust: trust())
        } catch {
            guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
            return handle(Self.failure(error), at: start)
        }
        guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return }
        heldCollect = nil
        do {
            try await complete(body)
        } catch CompletionRefusal.missingPushKey {
            guard ownsSavedRequest() else { return }
            phase = .missingPushKey
            notice = .missingPushKey
            return
        } catch {
            guard ownsSavedRequest() else { return }
            // The account hands the same token to every collect. Wait out the
            // delay again if publication already kept this collect waiting.
            notice = .couldNotFinish(EnrollmentFailureNotice(error, while: .enroll))
            schedule(at: max(start, now()))
            return
        }
        // Standalone waits clear here. The live flow marks its commit and
        // clears the pair before handing the credential to the transport.
        guard ownsSavedRequest() else { return }
        do {
            try storage.clear()
        } catch {
            PendingEnrollmentStorage.log.error("could not remove the finished enrollment request")
        }
        phase = .completed
    }

    /// Refreshes the enrollment token. Returns the new one, or nil after
    /// handling the failure.
    private func refreshToken(_ token: String, at start: Date) async -> String? {
        let refreshed: DeviceApprovalRefresh
        do {
            let proof = try await calls.signedProof(for: view, purpose: .refresh, token: token)
            guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return nil }
            refreshed = try await calls.refresh(proof, token: token)
        } catch {
            guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return nil }
            let failure = Self.failure(error)
            if case .refused(401, "auth_failed", _) = failure {
                // Refresh accepts an expired token, so this one no longer
                // belongs to the request at all.
                end(.unavailable)
            } else {
                handle(failure, at: start)
            }
            return nil
        }
        guard ownsSavedRequest(), identityAllowsPolling(at: start) else { return nil }
        do {
            try storage.tokens.store(refreshed.enrollmentToken)
        } catch {
            notice = .checkFailed
            schedule(at: start)
            return nil
        }
        enrollmentToken = refreshed.enrollmentToken
        needsRefresh = false
        record.tokenExpiresAtMS = refreshed.expiresAtMS.rawValue
        save()
        return refreshed.enrollmentToken
    }

    private func refreshDue(at date: Date) -> Bool {
        guard let text = record.tokenExpiresAtMS, let expiry = UInt64(text) else { return false }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(expiry) / 1_000)
        return expiresAt.timeIntervalSince(date) < Self.refreshMargin
    }

    /// What a refused or failed step means. Each ends the poll.
    private func handle(_ failure: JoiningEnrollmentCalls.Failure, at start: Date) {
        switch failure {
        case .refused(401, "auth_failed", _):
            needsRefresh = true
            schedule(at: start)
        case .refused(404, "enrollment_not_found", _), .refused(403, "account_not_active", _):
            end(.unavailable)
        case .refused(409, "enrollment_cancelled", _):
            end(.cancelled)
        case let .refused(503, "activation_pending", retry):
            // Approved, but not yet usable everywhere. The held proof is sent
            // again at the next poll.
            schedule(after: retry, at: start)
        case let .refused(503, "approval_unavailable", retry):
            notice = .accountChanging
            schedule(after: retry, at: start)
        case let .refused(429, _, retry):
            notice = .checkFailed
            schedule(after: retry, at: start)
        case .refused(403, "device_pending", _):
            phase = .waiting
            heldCollect = nil
            schedule(at: start)
        case .refused(409, "challenge_expired", _), .refused(409, "challenge_spent", _),
             .refused(409, "enrollment_conflict", _), .refused(401, "signature_invalid", _):
            heldCollect = nil
            notice = .checkFailed
            schedule(at: start)
        case .accountKeyMismatch:
            // Logged without key material: which key is which is for the
            // person to settle, and the bytes add nothing a log reader needs.
            PendingEnrollmentStorage.log.error(
                "collect refused: the account signing key differs from the key this phone recorded")
            heldCollect = nil
            phase = .keyMismatch
            save()
        case .accountKeyUnproven:
            // Nothing of the reply was kept. A newer version of the app or a
            // later reply can bring the proof, so the request stays open.
            heldCollect = nil
            notice = .accountKeyUnproven
            schedule(at: start)
        case .appTooOld:
            // The request stays saved for the updated app. No next poll is
            // scheduled, which ends this presentation's polling: asking
            // again can't be answered otherwise.
            notice = .appTooOld
        case .unreachable, .malformed, .signing, .refused:
            notice = .checkFailed
            schedule(at: start)
        }
    }

    private func adopt(_ status: JoiningEnrollmentCalls.Status, at start: Date) {
        view = status.view
        record.viewJSON = String(decoding: status.viewJSON, as: UTF8.self)
        record.retryAfterSeconds = status.retryAfterSeconds
        schedule(at: start)
    }

    /// The next poll is due `retry_after_s` after this one began, or later
    /// when a refusal asked for longer.
    private func schedule(after seconds: UInt64? = nil, at start: Date) {
        let wait = max(seconds.map { EnrollmentRetryDelay.bounded($0) } ?? 0,
                       EnrollmentRetryDelay.bounded(record.retryAfterSeconds))
        record.nextPollAtMS = EnrollmentRetryDelay.deadlineMS(
            after: wait == 0 ? EnrollmentRetryDelay.fallback : wait, from: start)
        save()
    }

    private func save() {
        do {
            try storage.update(record)
        } catch {
            PendingEnrollmentStorage.log.error("could not save the enrollment request's next poll")
        }
    }

    private func end(_ ending: Ending) {
        heldCollect = nil
        do {
            try storage.clear()
        } catch {
            PendingEnrollmentStorage.log.error("could not remove the ended enrollment request")
        }
        phase = .ended(ending)
    }

    // MARK: The person's actions

    /// Withdraws the request: a withdraw challenge, signed, posted to
    /// `/cancel`. The request and its token are removed once the account
    /// confirms.
    func withdraw() async {
        guard !isWithdrawing, canWithdraw, currentToken(withdrawing: true) != nil else { return }
        let version = storageBlockVersion
        await exclusively {
            guard version == self.storageBlockVersion else { return }
            await self.withdrawNow()
        }
    }

    var canWithdraw: Bool { phase == .waiting || phase == .approved || phase == .keyMismatch || phase == .missingPushKey }

    private func withdrawNow() async {
        guard canWithdraw else { return }
        let owner = presentation
        isWithdrawing = true
        defer { if owner == presentation { isWithdrawing = false } }
        guard let token = currentToken(withdrawing: true) else { return }
        do {
            let proof = try await calls.signedProof(for: view, purpose: .withdraw, token: token)
            guard currentToken(withdrawing: true) != nil else { return }
            let cancelled = try await calls.withdraw(proof, token: token)
            guard currentToken(withdrawing: true) != nil else { return }
            guard record.matchesRequest(cancelled), cancelled.account == view.account else {
                notice = .withdrawFailed
                return
            }
            notice = nil
            end(.withdrawn)
        } catch {
            guard currentToken(withdrawing: true) != nil else { return }
            switch Self.failure(error) {
            case .refused(409, "enrollment_cancelled", _):
                end(.cancelled)
            case .refused(404, "enrollment_not_found", _):
                end(.unavailable)
            case .refused(401, "auth_failed", _):
                needsRefresh = true
                notice = .withdrawFailed
            case .appTooOld:
                notice = .appTooOld
            default:
                notice = .withdrawFailed
            }
        }
    }

    /// Forgets the account signing key this phone recorded, so the next
    /// collect takes the key that CortexKit certifies, and resumes polling.
    func forgetRecordedAccountKey() {
        guard phase == .keyMismatch, ownsSavedRequest() else { return }
        AccountClient.forgetSigningKeyPin(preferences: preferences)
        notice = nil
        phase = .approved
    }

    // MARK: Helpers

    /// Runs the collect step against the saved view as it stands, without
    /// reading the request first. Tests use it to replay the account's
    /// recorded refusal of a collect made before approval.
    func collectForTesting() async {
        await exclusively {
            guard let token = self.currentToken() else { return }
            await self.collect(token: token, at: self.now())
        }
    }

    private static func failure(_ error: any Error) -> JoiningEnrollmentCalls.Failure {
        error as? JoiningEnrollmentCalls.Failure ?? .unreachable
    }

    /// Runs `body` after any poll or withdrawal already running.
    private func exclusively(_ body: @escaping @MainActor () async -> Void) async {
        let owner = presentation
        while let running, owner == presentation, !Task.isCancelled { await running.value }
        guard owner == presentation, !Task.isCancelled, isOwner() else { return }
        let task = Task { @MainActor [weak self] in
            defer { if self?.presentation == owner { self?.running = nil } }
            guard !Task.isCancelled else { return }
            await body()
        }
        running = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}
