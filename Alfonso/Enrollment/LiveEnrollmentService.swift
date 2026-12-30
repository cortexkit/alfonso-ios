import Foundation
import os
import SubcFed
import UIKit

/// Serializes enrollment's push sealing key changes with push route publication.
@MainActor
final class PushRoutePublicationExclusion {
    static let shared = PushRoutePublicationExclusion()

    private var holder: UUID?
    private var waiters: [(UUID, CheckedContinuation<UUID?, Never>)] = []

    func acquire() async -> UUID? {
        guard !Task.isCancelled else { return nil }
        let lease = UUID()
        if holder == nil {
            holder = lease
            return lease
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append((lease, $0)) }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(lease) }
        }
    }

    func release(_ lease: UUID) {
        guard holder == lease else { return }
        guard !waiters.isEmpty else { holder = nil; return }
        // Reserve the lease before resuming the waiter so new work cannot
        // overtake it while its task is waiting for the main actor.
        let (next, continuation) = waiters.removeFirst()
        holder = next
        continuation.resume(returning: next)
    }

    private func cancelWaiter(_ lease: UUID) {
        guard let index = waiters.firstIndex(where: { $0.0 == lease }) else { return }
        waiters.remove(at: index).1.resume(returning: nil)
    }

    #if DEBUG
    var waitingCount: Int { waiters.count }
    #endif
}

/// Runs notification-key rotation in the only order that keeps delivery
/// recoverable across suspension: retain both keys, publish the candidate,
/// prove its route, then move the committed key to the earlier ones.
///
/// Enrollment is the point of no return. Before it, a failure means nothing
/// changed on the account and the whole ceremony failed. After it, the account
/// holds the new key and a new device credential, so the ceremony has SUCCEEDED
/// as an enrollment even if the route step then fails: that failure is returned
/// as a warning rather than thrown, because a caller treating it as a failed
/// enrollment would undo nothing on the account and would strand the device
/// behind state that only a completed enrollment clears.
///
/// Each operation is injected so tests can fail immediately after any confirmed
/// step and inspect the surviving keychain state without contacting an account
/// service.
@MainActor
struct PushSealingKeyRotationCeremony<Enrollment> {
    let generate: () throws -> PushSealingKey.Rotation
    let enroll: (String) async throws -> Enrollment
    /// Records that the account now holds the candidate, so launches publish it.
    let recordEnrolled: (PushSealingKey.Rotation) throws -> Void
    /// Runs once the account has accepted the enrollment, before the route step.
    let enrollmentAccepted: () async -> Void
    let registerPushRoute: (String) async throws -> Void
    /// Empties the old key's slot. The key itself stays as an earlier key.
    let deleteOldKey: (PushSealingKey.Rotation) throws -> Void

    struct Outcome {
        let enrollment: Enrollment
        /// Why the rotation could not be finished after enrollment succeeded, or
        /// nil when it finished. Both keys are kept in that case, and the next
        /// successful route registration finishes it.
        let unfinishedRotation: (any Error)?
    }

    func run() async throws -> Outcome {
        let rotation = try generate()
        let completion = try await enroll(rotation.newPublicKeyHex)
        let warning = await Self.finish(rotation, recordEnrolled: recordEnrolled, enrollmentAccepted: enrollmentAccepted,
                                        registerPushRoute: registerPushRoute, deleteOldKey: deleteOldKey)
        return Outcome(enrollment: completion, unfinishedRotation: warning)
    }

    static func finish(
        _ rotation: PushSealingKey.Rotation,
        recordEnrolled: (PushSealingKey.Rotation) throws -> Void,
        enrollmentAccepted: () async -> Void,
        registerPushRoute: (String) async throws -> Void,
        deleteOldKey: (PushSealingKey.Rotation) throws -> Void,
        mayContinue: () -> Bool = { true }
    ) async -> (any Error)? {
        // Reported, not thrown: the enrollment stands either way. Without the
        // record, launches publish the older key until a route registration
        // proves which key the account holds, so the reader is told and offered
        // the retry that does exactly that.
        guard mayContinue() else { return nil }
        var recordFailure: (any Error)?
        do { try recordEnrolled(rotation) } catch { recordFailure = error }
        guard mayContinue() else { return nil }
        await enrollmentAccepted()
        guard mayContinue() else { return nil }
        do {
            try await registerPushRoute(rotation.newPublicKeyHex)
            if mayContinue(), recordFailure == nil { try deleteOldKey(rotation) }
        } catch {
            return recordFailure ?? error
        }
        return recordFailure
    }
}

/// Ends an enrollment attempt that the account answered with a request
/// waiting for approval, carrying the saved request (nil if the reply had
/// none, which can't happen for a pending reply).
private struct ApprovalWaitStarted: Error {
    let record: PendingEnrollment?
}

private struct SavedApprovalWaitFound: Error {
    let record: PendingEnrollment
    let token: String
}

@MainActor
private final class PendingSave {
    var token: String?
}

private extension AccountClient.EnrollResult {
    var pendingRecord: PendingEnrollment? {
        if case let .pending(record) = self { return record }
        return nil
    }
}

/// Failures local to the route-registration leg of notification-key rotation.
enum PushSealingKeyRotationFailure: LocalizedError {
    case missingAPNsToken
    case missingDeviceCredential

    var errorDescription: String? {
        switch self {
        case .missingAPNsToken:
            return String(localized: .Enrollment.rotationNoToken)
        case .missingDeviceCredential:
            return String(localized: .Enrollment.rotationNoCredential)
        }
    }
}

/// Visible wording comes from the kind of failure or the step that failed.
struct EnrollmentFailureNotice: Equatable {
    enum Step {
        case sendCode, verifyCode, preflight, enroll, setUpNotifications
        case provider(LoginMethod)

        var fallback: String {
            switch self {
            case .sendCode: String(localized: .Enrollment.failedSendCode)
            case .verifyCode: String(localized: .Enrollment.failedVerifyCode)
            case .preflight: String(localized: .Enrollment.failedPreflight)
            case .enroll: String(localized: .Enrollment.failedEnroll)
            case .setUpNotifications: String(localized: .Enrollment.failedNotifications)
            case let .provider(method): method.failed
            }
        }
    }

    enum AccountRecovery {
        case gear, reopenDiagnostics

        var guidance: String {
            switch self {
            case .gear: String(localized: .Enrollment.switchAccountGear)
            case .reopenDiagnostics: String(localized: .Enrollment.switchAccountRepair)
            }
        }
    }

    private enum Copy: Equatable {
        case sentence(String)
        case accountMismatch
        case accountUnverifiable
        case accountKeyChanged
    }

    private let copy: Copy

    /// `offersOtherWays` is false on a phone that offers only the code by email.
    init(_ error: any Error, while step: Step, offersOtherWays: Bool = true) {
        if (error as? FedPushServiceRefusal) == .accountDeletionPending {
            copy = .sentence(AccountDeletionPresentation.joinRefused)
            return
        }
        if error is AppTooOldError {
            copy = .sentence(AppTooOld.sentence)
            return
        }
        switch error as? EnrollmentError {
        case let refusal? where refusal.isUndeliverableEmail:
            copy = .sentence(offersOtherWays ? String(localized: .Enrollment.emailUndeliverableOtherWay)
                : String(localized: .Enrollment.emailUndeliverable))
        case .notPersonalAccount:
            if case .provider = step { copy = .sentence(step.fallback) }
            else { copy = .sentence(EnrollmentError.notPersonalAccountSentence) }
        case let .loginVerificationFailed(status):
            copy = .sentence(EnrollmentError.loginVerificationSentence(status) ?? step.fallback)
        case .accountMismatch:
            copy = .accountMismatch
        case .accountUnverifiable:
            copy = .accountUnverifiable
        case .accountKeyUnproven:
            copy = .sentence(String(localized: .Enrollment.keyUnprovenJoin))
        case .accountKeyChanged:
            copy = .accountKeyChanged
        case .refused(code: "enrolled_elsewhere", _, _):
            // The phone's key can be in one account at a time, so signing in
            // again doesn't help.
            copy = .sentence(String(localized: .Enrollment.refusalOtherAccount))
        case .refused(code: "enroll_limit", _, _):
            copy = .sentence(String(localized: .Enrollment.accountFull))
        case let .notYet(code, until):
            copy = .sentence(EnrollmentError.notYetSentence(code, until: until))
        case nil where (error as? PhoneLogin.Failure) == .expired:
            if case let .provider(method) = step {
                copy = .sentence(method.expired)
            } else {
                copy = .sentence(step.fallback)
            }
        default:
            copy = .sentence(step.fallback)
        }
    }

    func sentence(accountRecovery: AccountRecovery) -> String {
        switch copy {
        case let .sentence(text): text
        case .accountMismatch: String(localized: .Enrollment.linkedElsewhere) + " " + accountRecovery.guidance
        case .accountUnverifiable: String(localized: .Enrollment.notConfirmedAccount)
        case .accountKeyChanged: String(localized: .Enrollment.keyChangedJoin)
        }
    }

    var firstUseSentence: String {
        if copy == .accountMismatch {
            return String(localized: .Enrollment.differentAccountFirst)
        }
        return sentence(accountRecovery: .gear).replacingOccurrences(of: "'", with: "’")
    }
}

/// Owns one sign-in and its enrollment. Login credentials stay in memory;
/// only the enrollment result or request for approval is durable.
@MainActor
@Observable
final class LoginModel {
    enum Message {
        case status(String)
        case failure(EnrollmentFailureNotice)
    }

    enum Step: Equatable {
        case methods
        case email
        case code(email: String)
        case provider(LoginMethod)
        /// The account service opened no account, because the address already
        /// has one that another way opens. That sign-in is over.
        case addressHasAccount(RefusedSignIn)
        case enrolling
        /// The account answered that it is changing how it approves new
        /// devices. Enrollment is tried again at `preparingRetryAt` while the
        /// waiting screen shows.
        case accountPreparing
        /// The account holds this phone's request until another of its
        /// devices approves it. `joining` runs the wait.
        case waitingForApproval
        case done
    }

    struct RefusedSignIn: Equatable {
        /// The way the person tried, which a second account starts again.
        let method: LoginMethod
        let refusal: PhoneLogin.AddressHasAccount
        /// False while this phone is linked to an account. It would refuse a
        /// second one, and the new account would stay behind empty.
        let offersSecondAccount: Bool
    }

    private(set) var step: Step = .email
    let availability: LoginAvailability

    private var usesFirstUseMethodChooser = false
    private var entryStep: Step {
        if returningSignInPresentation != nil { return .methods }
        if usesFirstUseMethodChooser && reEnrollmentOwner == nil { return .methods }
        return availability == .emailOnly ? .email : .methods
    }

    func useMethodChooserForFirstUse() {
        guard !usesFirstUseMethodChooser else { return }
        usesFirstUseMethodChooser = true
        // A saved wait keeps its page. Only the unused email entry becomes
        // the method chooser immediately; a retry keeps the entered address.
        if step == .email, attempt == nil, email.isEmpty, message == nil { step = entryStep }
    }

    /// Whether this attempt began with "Open a second account anyway". It ends
    /// at the list of ways and never at the email page, where the next code
    /// would no longer carry the wish.
    var opensSecondAccount: Bool { attempt?.opensSecondAccount == true }
    var enrollmentIsFromEmail: Bool { attempt?.method == .email && !opensSecondAccount }
    var canPopEnrollmentProgress: Bool { step == .enrolling && attempt != nil && committedEnrollment == nil }

    enum NavigationEvent {
        case popped(Step)
        case pushed
        case sceneInactive
    }

    #if DEBUG
    func setFixtureStep(_ step: Step, message: Message? = nil, warning: EnrollmentFailureNotice? = nil) {
        self.step = step
        self.message = message
        pushRouteWarning = warning
    }
    #endif

    /// Whether the waiting screen stands in for the sign-in steps.
    var showsApprovalWait: Bool { step == .accountPreparing || step == .waitingForApproval }

    /// The wait for another device's approval, while there is one. Created
    /// from a pending enrollment reply, or at launch from the saved request.
    private(set) var joining: JoiningApprovalModel?
    private var launchWaitIsGated = false
    private var keptPairNeedsArbitration = false
    var approvalWaitIsGated: Bool { launchWaitIsGated || joining?.storageBlocked == true }
    var approvalWaitIsLocked: Bool { !protectedDataAvailable() }
    /// When an enrollment refused while the account changes its approval
    /// settings is tried again.
    private(set) var preparingRetryAt: Date?

    /// Called after a successful enrollment, before the flow reports done.
    ///
    /// Enrollment replaces this device's credential, and the live transport holds a
    /// session built from the previous one. Whoever owns that transport has to drop
    /// it; this model cannot reach it and should not know how.
    var onCredentialChanged: (() async -> Void)?

    /// Fires once the account has accepted the enrollment.
    ///
    /// Separate from `onCredentialChanged`, which drops the live session. This
    /// one observes a COMPLETED enrollment, and it fires before the push route
    /// is re-registered during a key rotation: the account has already accepted
    /// the enrollment by then, so a later route failure must not keep back what
    /// only a completed enrollment unlocks.
    var onEnrollmentComplete: ((String) async -> Void)?

    /// Called once this phone's notification key has been replaced, so that every
    /// paired computer is told the new one. Not awaited: it calls the computers,
    /// and signing in doesn't depend on their answers.
    var onSealingKeyReplaced: (() -> Void)?

    /// Set when enrollment succeeded but the notification-key rotation could not
    /// be finished, with what went wrong. Shown on the finished step beside a
    /// retry; the device IS enrolled, so this is not a reason to sign in again.
    private(set) var pushRouteWarning: EnrollmentFailureNotice?
    var email = ""
    var code = ""
    private(set) var message: Message?
    private(set) var isBusy = false

    private let client: AccountClient
    private let pendingStorage: PendingEnrollmentStorage
    private let protectedDataAvailable: () -> Bool
    private let approvalTrust: () -> AccountKeyTrust
    private let approvalCompletion: ((Data) async throws -> Void)?
    private let readAPNsToken: () -> String?
    private let readDeviceToken: () -> String?
    private let publicationExclusion: PushRoutePublicationExclusion
    private var directEnrollmentLease: UUID?
    private var isRetryingPushRoute = false
    @ObservationIgnored var reEnrollmentOwner: (() -> Bool)? {
        didSet {
            if reEnrollmentOwner == nil { returningSignInPresentation = nil }
            guard oldValue != nil || reEnrollmentOwner != nil else { return }
            presentation = UUID()
            joining?.invalidatePresentation()
            guard committedEnrollment == nil, !client.deletionGate.isDeleted else { return }
            let reopeningSignIn = reEnrollmentOwner != nil && ((step == .done && pushRouteWarning == nil) ||
                (oldValue != nil && step != .waitingForApproval && step != .done))
            if attempt != nil || (reopeningSignIn && (returningSignInPresentation == nil || !isRetryingPushRoute)) {
                joining = nil
                resetSignIn()
            }
            guard reEnrollmentOwner != nil else { return }
            retryCompletedClear()
            resumeUnadoptedWait()
        }
    }
    private var returningSignInPresentation: UUID?

    func openReturningSignIn(presentation id: UUID, deviceName: String, isOwner: @escaping () -> Bool) {
        returningSignInPresentation = id
        reEnrollmentOwner = isOwner
        guard !client.deletionGate.isDeleted else { return }
        self.deviceName = deviceName
        rotatesPushSealingKeyOnEnrollment = true
        // A saved request takes precedence over choices. A completed repair
        // leaves its notification warning available without reopening its result.
        guard !showsApprovalWait, committedEnrollment == nil, attempt == nil else { return }
        message = nil
        step = .methods
    }

    func closeReturningSignIn(presentation id: UUID) -> Bool {
        // A previous scene must not cancel the attempt in a newer presentation.
        guard id == returningSignInPresentation else { return false }
        rotatesPushSealingKeyOnEnrollment = false
        if isRetryingPushRoute {
            reEnrollmentOwner = nil
            return false
        }
        return cancelSignIn()
    }

    private var presentation = UUID()
    private(set) var signInGeneration = 0
    private var committedEnrollment: UUID?
    private var outstandingClear: String?
    private(set) var codeFieldVersion = 0
    private struct VerifiedAccount {
        let jwt: String
        let signinContext: String?
        let email: String?
    }

    private struct Attempt {
        enum Phase {
            case starting
            case emailCode(handle: String, address: String)
            case verified(VerifiedAccount)
        }

        let generation: Int
        let method: LoginMethod
        let presentation: UUID
        let isPresenting: @MainActor () -> Bool
        let baseline: AccountClient.EnrollmentIdentityBaseline
        let rotatesPushSealingKey: Bool
        let opensSecondAccount: Bool
        var startingPage: Step
        var phase: Phase = .starting
    }

    private var attempt: Attempt?
    @ObservationIgnored private var providerTask: Task<Void, Never>?

    private struct SavedHandover {
        let enrollmentID: String
        let rotation: PushSealingKey.Rotation?
        let baseline: AccountClient.EnrollmentIdentityBaseline
        let verifiedEmail: String?
    }

    /// Keep the pending key rotation, account baseline and verified email
    /// when the sign-in screen closes. A new process restores only the saved request and token.
    private var savedHandover: SavedHandover?

    /// Where an enrolled phone's device token is stored. Tests capture it.
    /// Bound when the service is made: a sign-in still under way when the app
    /// is given other stores must not leave its token there.
    var persistDeviceToken: @Sendable (String) throws -> Void = DeviceTokenStore().store
    /// Tests supply a public key without using the notification key store.
    @ObservationIgnored var enrollmentPushSealPublicKey: (() throws -> String)?

    struct EnrollmentRequest {
        let accountJWT: String
        let signinContext: String?
        let deviceName: String
        let pushSealPublicKeyHex: String
        let persistToken: @Sendable (String) throws -> Void
        let persistPending: @Sendable (PendingEnrollment, String) throws -> Void
        let now: @Sendable () -> Date
        let checkAttempt: @MainActor () throws -> Void
    }

    /// Tests script the reply while using the same two persistence callbacks as the client.
    @ObservationIgnored var enrollForRequest: (@MainActor (EnrollmentRequest) async throws -> AccountClient.EnrollResult)?
    /// The time, for the waits. Tests set the samples' clock.
    var now: () -> Date = { Date() }
    /// Waits out a delay; throws when the wait is cancelled.
    var sleep: (TimeInterval) async throws -> Void = { seconds in
        let maxDelay = TimeInterval(EnrollmentRetryDelay.maximum)
        let wait = (0...maxDelay).contains(seconds) ? seconds : TimeInterval(EnrollmentRetryDelay.fallback)
        try await Task.sleep(for: .seconds(wait))
    }

    /// Whether an enrollment is running. Enrollment is one at a time.
    ///
    /// Two overlapping runs (a double tap, or the preflight button while a
    /// verify is still enrolling) could interleave an ordinary enrollment with a
    /// key rotation: the rotation's route is accepted for the new key, the
    /// ordinary run then moves the account back to the old key, and the
    /// rotation's delayed cleanup takes that old key out of its slot — the one
    /// the account holds, leaving the phone publishing a key it doesn't.
    private(set) var isEnrolling = false

    /// Resumes a request saved by an earlier launch, so the wait for approval
    /// survives a relaunch.
    init(client: AccountClient = AccountClient(), pendingStorage: PendingEnrollmentStorage = .live,
         pushSealingKey: PushSealingKey = .shared,
         publicationExclusion: PushRoutePublicationExclusion = .shared,
         protectedDataAvailable: @escaping () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
         approvalTrust: (() -> AccountKeyTrust)? = nil,
         approvalCompletion: ((Data) async throws -> Void)? = nil,
         readAPNsToken: @escaping () -> String? = { PushRegistrationReport.shared.deviceTokenHex },
         readDeviceToken: @escaping () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() },
         availability: LoginAvailability = .emailOnly) {
        self.client = client
        self.pendingStorage = pendingStorage
        self.pushSealingKey = pushSealingKey
        self.publicationExclusion = publicationExclusion
        self.protectedDataAvailable = protectedDataAvailable
        self.approvalTrust = approvalTrust ?? { client.collectTrust() }
        self.approvalCompletion = approvalCompletion
        self.readAPNsToken = readAPNsToken
        self.readDeviceToken = readDeviceToken
        self.availability = availability
        step = entryStep
        guard !client.deletionGate.isDeleted else { return }
        switch pendingStorage.restore() {
        case let .resumable(record, token):
            _ = adoptApprovalWait(record, token: token)
        case .gated:
            launchWaitIsGated = true
            step = .waitingForApproval
        case .noRequest, .notResumable:
            break
        }
    }

    /// The device name enrollment registers; the pairing flow collects it.
    var deviceName: String = ""

    /// Set for paired-device repair. A replacement account has no sealing key to rotate.
    var rotatesPushSealingKeyOnEnrollment = false
    private let pushSealingKey: PushSealingKey

    /// Where the email this phone signed in with is kept once enrollment
    /// completes, for the menu to show. Tests replace it with their own
    /// preferences.
    var accountEmails = AccountEmailStore()

    var canEditEmail: Bool { step == .email && !isBusy }

    var canChooseMethod: Bool {
        let isChoosing = if case .addressHasAccount = step { true } else { step == .methods }
        return isChoosing && attempt == nil && !isBusy && committedEnrollment == nil &&
            !client.deletionGate.isDeleted && reEnrollmentOwner?() != false
    }

    private func canOpenSecondAccount(_ method: LoginMethod) -> Bool {
        guard canChooseMethod, case let .addressHasAccount(refused) = step else { return false }
        return refused.offersSecondAccount && refused.method == method
    }

    func chooseEmail() {
        guard canChooseMethod, availability.methods.contains(.email) else { return }
        step = .email
        message = nil
    }

    /// An enrolled phone can close before its first pairing. A local account
    /// pin selects the sign-in page, but only a fresh check can unlock its
    /// Continue button. This isn't another enrollment or a repair.
    func resumeBeforeFirstPairing() async {
        guard !Task.isCancelled else { return }
        // The app owns the login, not the scene. The previous window's
        // successful check must not unlock a new window after a disconnect.
        if step == .done {
            joining = nil
            email = ""
            resetSignIn()
        }
        let generationAtStart = signInGeneration
        func canResume() -> Bool {
            guard !Task.isCancelled, step == entryStep, signInGeneration == generationAtStart, attempt == nil,
                  email.isEmpty, !isBusy, !isEnrolling, committedEnrollment == nil,
                  joining == nil, reEnrollmentOwner == nil, !rotatesPushSealingKeyOnEnrollment,
                  case .noRequest = pendingStorage.observe().state else { return false }
            return true
        }
        guard canResume(), let generation = try? client.deletionGate.activeGeneration(),
              let bearer = client.installedDeviceBearer() else { return }
        let account = client.pinnedAccountID()
        guard await client.checkDeviceMembership() == .confirmed, canResume(),
              (try? client.deletionGate.check(generation)) != nil,
              client.pinnedAccountID().utf8.elementsEqual(account.utf8), client.installedDeviceBearer() == bearer
        else { return }
        step = .done
    }

    /// Enrollment saves the device token before the account pin. Losing
    /// either half still means sign-in, never a successful membership check.
    var hasPreviousEnrollment: Bool {
        step == .done || !client.pinnedAccountID().isEmpty || client.installedDeviceBearer() != nil
    }

    func editEmail(_ address: String) {
        guard canEditEmail, address != email else { return }
        // Even editing back to an empty field supersedes a membership check
        // started before editing. Stay on email, not the method chooser.
        resetSignIn(to: .email)
        email = address
    }

    private func clearCode() {
        code = ""
        codeFieldVersion += 1
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == signInGeneration && !Task.isCancelled && reEnrollmentOwner?() != false &&
            !client.deletionGate.isDeleted
    }

    private func ownsAttempt(_ generation: Int) -> Bool {
        guard isCurrent(generation), let attempt, attempt.generation == generation else { return false }
        return attempt.presentation == presentation && attempt.isPresenting()
    }

    private func beginAttempt(_ method: LoginMethod, secondAccount: Bool = false,
                              presenting: @escaping @MainActor () -> Bool = { true }) throws -> Int {
        let baseline = try client.enrollmentIdentityBaseline(protectedDataAvailable: protectedDataAvailable())
        _ = try baseline.requirement(expectedAccount: nil)
        signInGeneration += 1
        attempt = Attempt(generation: signInGeneration, method: method, presentation: presentation,
                          isPresenting: presenting, baseline: baseline, rotatesPushSealingKey: rotatesPushSealingKeyOnEnrollment,
                          opensSecondAccount: secondAccount, startingPage: step)
        message = nil
        return signInGeneration
    }

    private func checkAttempt(_ generation: Int) throws {
        guard ownsAttempt(generation), let baseline = attempt?.baseline else { throw CancellationError() }
        try client.checkEnrollmentIdentity(baseline, protectedDataAvailable: protectedDataAvailable())
    }

    /// Only a pop past the initiating page ends its work. A forward push or
    /// a system prompt taking the scene inactive leaves the attempt alone.
    @discardableResult
    func handleNavigation(_ event: NavigationEvent) -> Bool {
        guard case let .popped(page) = event, committedEnrollment == nil,
              step != .waitingForApproval, step != .done else { return false }
        if let attempt {
            guard page == attempt.startingPage || page == step else { return false }
        } else {
            guard page == step else { return false }
            switch page {
            case .email, .code, .addressHasAccount: break
            default: return false
            }
        }
        let landing: Step
        if opensSecondAccount { landing = .methods }
        else if case .code = page { landing = .email }
        else if attempt?.method == .email, page != .email { landing = .email }
        else { landing = .methods }
        resetSignIn(to: landing)
        resumeUnadoptedWait()
        return true
    }

    /// Once the credential is stored, the transport must switch to it. An
    /// approval request that was already saved must also remain resumable.
    func cancelSignIn() -> Bool {
        defer { reEnrollmentOwner = nil }
        guard committedEnrollment == nil, step != .waitingForApproval, step != .done else { return false }
        resetSignIn()
        return true
    }

    func restartAfterAccountDeletion() throws {
        joining?.invalidatePresentation()
        joining = nil
        launchWaitIsGated = false
        keptPairNeedsArbitration = false
        reEnrollmentOwner = nil
        savedHandover = nil
        outstandingClear = nil
        committedEnrollment = nil
        email = ""
        pushRouteWarning = nil
        resetSignIn()
        rotatesPushSealingKeyOnEnrollment = false
        try pendingStorage.clear()
    }

    private func resetSignIn(to landing: Step? = nil) {
        if let directEnrollmentLease { releaseDirectEnrollment(directEnrollmentLease) }
        signInGeneration += 1
        providerTask?.cancel()
        providerTask = nil
        attempt = nil
        clearCode()
        preparingRetryAt = nil
        preflightPackage = nil
        message = nil
        isBusy = false
        isEnrolling = false
        isRetryingPushRoute = false
        step = landing ?? entryStep
    }

    private func finishAttemptWork(_ generation: Int) {
        guard generation == signInGeneration, !client.deletionGate.isDeleted else { return }
        if attempt != nil, committedEnrollment == nil, !ownsAttempt(generation) {
            resetSignIn()
        } else {
            isBusy = false
        }
    }

    /// `secondAccount` sends another code to the address that was refused.
    func sendCode(secondAccount: Bool = false) async {
        guard secondAccount ? canOpenSecondAccount(.email) : canEditEmail,
              attempt == nil, committedEnrollment == nil, isCurrent(signInGeneration) else { return }
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@") else {
            message = .status(String(localized: .Enrollment.emailMissing))
            return
        }
        let generation: Int
        do {
            generation = try beginAttempt(.email, secondAccount: secondAccount)
        } catch {
            failSignIn(error, while: .sendCode)
            return
        }
        isBusy = true
        defer { finishAttemptWork(generation) }
        do {
            try checkAttempt(generation)
            let result = try await client.startOrdinaryEmailLogin(email: address)
            try checkAttempt(generation)
            switch result {
            case .sent(let start):
                clearCode()
                attempt?.phase = .emailCode(handle: start.loginHandle, address: address)
                step = .code(email: address)
                message = .status(String(localized: .Enrollment.codeSent))
            case .rateLimited:
                failSignIn(EnrollmentError.refused(code: "rate_limited", message: "rate_limited"), while: .sendCode)
            }
        } catch {
            failCurrentAttempt(generation, error, while: .sendCode)
        }
    }

    /// When set, verification stops short of enrolling and emits the proof
    /// values it would have sent, so the account service's operators can
    /// recompute them independently before a device is registered for real.
    /// Only the public values are emitted, never the device's private key.
    /// Off in normal operation.
    var preflightBeforeEnroll = false
    private(set) var preflightPackage: String?

    func verifyCode() async {
        guard case .code = step, !isBusy, isCurrent(signInGeneration) else { return }
        guard let attempt, attempt.method == .email,
              case let .emailCode(handle, address) = attempt.phase else {
            message = .status(String(localized: .Enrollment.codeNotRequested))
            return
        }
        let digits = code.trimmingCharacters(in: .whitespaces)
        guard digits.count == 8, digits.allSatisfy(\.isNumber) else {
            message = .status(String(localized: .Enrollment.codeLength))
            return
        }
        let generation = attempt.generation
        self.attempt?.startingPage = step
        isBusy = true
        message = nil
        defer { finishAttemptWork(generation) }
        do {
            try checkAttempt(generation)
            let result = try await client.verifyOrdinaryEmailLogin(
                loginHandle: handle, code: digits, secondAccount: attempt.opensSecondAccount)
            try checkAttempt(generation)
            switch result {
            case .complete(let login):
                try await finishSignIn(login, email: address, generation: generation)
            case .invalid:
                failSignIn(EnrollmentError.loginVerificationFailed(status: "invalid"), while: .verifyCode)
            case .tooManyAttempts:
                resetSignIn(to: newCodePage)
                failSignIn(EnrollmentError.loginVerificationFailed(status: "too_many_attempts"), while: .verifyCode)
            case .expired:
                resetSignIn(to: newCodePage)
                failSignIn(EnrollmentError.loginVerificationFailed(status: "expired"), while: .verifyCode)
            }
        } catch {
            failCurrentAttempt(generation, error, while: .verifyCode)
        }
    }

    /// Called by the method button in the presenting scene, never on appear.
    func signIn(with prompt: LoginProviderPrompt, secondAccount: Bool = false,
                presenting: @escaping @MainActor () -> Bool) async {
        let method = prompt.method
        guard canChooseMethod, !secondAccount || canOpenSecondAccount(method),
              availability.methods.contains(method), presenting(), !Task.isCancelled else { return }
        let generation: Int
        do {
            generation = try beginAttempt(method, secondAccount: secondAccount, presenting: presenting)
        } catch {
            failSignIn(error, while: .provider(method))
            return
        }
        step = .provider(method)
        isBusy = true
        let task = Task { await runProvider(prompt, generation: generation) }
        providerTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runProvider(_ prompt: LoginProviderPrompt, generation: Int) async {
        defer {
            if generation == signInGeneration { providerTask = nil }
            finishAttemptWork(generation)
        }
        do {
            let login = try await client.signIn(with: prompt, secondAccount: opensSecondAccount, now: now,
                                                checkAttempt: { try checkAttempt(generation) })
            try checkAttempt(generation)
            try await finishSignIn(login, email: nil, generation: generation)
        } catch {
            failCurrentAttempt(generation, error, while: .provider(prompt.method))
        }
    }

    private func finishSignIn(_ login: AccountClient.VerifiedLogin, email address: String?, generation: Int) async throws {
        try checkAttempt(generation)
        guard let attempt else { throw CancellationError() }
        _ = try attempt.baseline.requirement(expectedAccount: login.ordinaryAccountID())
        clearCode()
        self.attempt?.phase = .verified(VerifiedAccount(jwt: login.accountJWT, signinContext: login.signinContext, email: address))
        if preflightBeforeEnroll {
            await runPreflight(generation: generation)
        } else {
            await enroll(generation: generation)
        }
    }

    /// Burns one challenge to produce proofs for external verification; the
    /// JWT is retained so enrollNow() can complete after the compare.
    private func runPreflight(generation: Int) async {
        guard case let .verified(account) = attempt?.phase else { return }
        do {
            try checkAttempt(generation)
            try checkBeforeKeyGeneration()
            try checkAttempt(generation)
            let package = try await client.enrollPreflight(
                accountJWT: account.jwt, signinContext: account.signinContext, deviceName: deviceName,
                protectedDataAvailable: protectedDataAvailable,
                checkAttempt: { try self.checkAttempt(generation) })
            try checkAttempt(generation)
            preflightPackage = package.clipboardText
            message = .status(String(localized: .Enrollment.proofsReady))
        } catch let saved as SavedApprovalWaitFound {
            guard ownsAttempt(generation) else { return }
            resumeKeptWait(saved)
        } catch PendingEnrollmentStorage.SaveRefusal.temporarilyUnreadable {
            failCurrentAttempt(generation, PendingEnrollmentStorage.SaveRefusal.temporarilyUnreadable, while: .enroll)
        } catch {
            failCurrentAttempt(generation, error, while: .preflight)
        }
    }

    /// Completes enrollment after an externally verified preflight.
    func enrollNow() async {
        guard step != .waitingForApproval, !isBusy, !isEnrolling, committedEnrollment == nil, isCurrent(signInGeneration) else { return }
        guard let attempt, case .verified = attempt.phase else {
            resetSignIn()
            message = .status(String(localized: .Enrollment.sessionExpired))
            return
        }
        isBusy = true
        defer { finishAttemptWork(attempt.generation) }
        await enroll(generation: attempt.generation)
    }

    /// Runs an enrollment with an account token already in hand, for tests that
    /// cannot complete the email-code exchange.
    func enrollForTesting(accountJWT: String, signinContext: String? = nil) async {
        guard step != .waitingForApproval, attempt == nil, !isBusy, !isEnrolling, committedEnrollment == nil,
              isCurrent(signInGeneration) else { return }
        let generation: Int
        do {
            generation = try beginAttempt(.email)
        } catch {
            failBeforeEnrollment(error)
            return
        }
        attempt?.phase = .verified(VerifiedAccount(jwt: accountJWT, signinContext: signinContext, email: nil))
        defer { finishAttemptWork(generation) }
        await enroll(generation: generation)
    }

    private func enroll(generation: Int) async {
        guard step != .waitingForApproval, !isEnrolling, !isRetryingPushRoute, ownsAttempt(generation),
              let attempt, case let .verified(account) = attempt.phase else { return }
        isEnrolling = true
        defer {
            if generation == signInGeneration, !client.deletionGate.isDeleted {
                isEnrolling = false
            }
        }
        // A retry while the account changes its settings keeps showing the
        // waiting screen rather than flicking back to the sign-in steps.
        if step != .accountPreparing { step = .enrolling }
        let checkEnrollmentAttempt: @MainActor () throws -> Void = { try self.checkAttempt(generation) }
        let pendingSave = PendingSave()
        let commit = UUID()
        do {
            try checkEnrollmentAttempt()
            guard let lease = await publicationExclusion.acquire() else { return }
            directEnrollmentLease = lease
            defer { releaseDirectEnrollment(lease) }
            try checkEnrollmentAttempt()
            let baseline = attempt.baseline
            _ = try baseline.requirement(expectedAccount: AccountClient.canonicalAccountID(fromJWT: account.jwt))
            try checkBeforeKeyGeneration()
            try checkEnrollmentAttempt()
            let rotation = try attempt.rotatesPushSealingKey ? pushSealingKey.beginRotation() : nil
            let sealKeyHex = try rotation?.newPublicKeyHex ?? enrollmentPushSealPublicKey?() ?? pushSealingKey.publicKeyHex()
            let address = account.email
            // AccountClient invokes both storage callbacks synchronously on the
            // main actor. Closing the presenter can no longer undo either write.
            let request = EnrollmentRequest(
                accountJWT: account.jwt, signinContext: account.signinContext, deviceName: deviceName,
                pushSealPublicKeyHex: sealKeyHex,
                persistToken: { token in
                    try MainActor.assumeIsolated {
                        try checkEnrollmentAttempt()
                        let saved = try self.observeBeforeEnrollmentWrite()
                        if let completed = self.outstandingClear, saved.isCompletedPredecessor(completed) {
                            try self.pendingStorage.clearCompleted(completed, observed: saved)
                        } else {
                            try self.pendingStorage.clearUnusable(saved)
                        }
                        try self.persistDeviceToken(token)
                        self.committedEnrollment = commit
                        self.outstandingClear = nil
                    }
                }, persistPending: { record, token in
                    try MainActor.assumeIsolated {
                        try checkEnrollmentAttempt()
                        let saved = try self.observeBeforeEnrollmentWrite()
                        try self.pendingStorage.save(record, token: token, replacing: saved,
                                                     completedEnrollmentID: self.outstandingClear)
                        self.outstandingClear = nil
                        self.savedHandover = SavedHandover(enrollmentID: record.enrollmentID, rotation: rotation,
                                                           baseline: baseline, verifiedEmail: address)
                        pendingSave.token = token
                        self.releaseDirectEnrollment(lease)
                    }
                }, now: { MainActor.assumeIsolated { self.now() } }, checkAttempt: checkEnrollmentAttempt)
            let result = try await withTaskCancellationHandler {
                try await sendEnrollment(request)
            } onCancel: {
                Task { @MainActor in
                    // Closing a committed attempt cannot release its lease
                    // before the route and key handover have finished.
                    if self.committedEnrollment == nil { self.releaseDirectEnrollment(lease) }
                }
            }
            switch result {
            case .completed(let completion):
                guard committedEnrollment == commit else { return }
                await handOver(commit, completion: completion, sealKeyHex: sealKeyHex, rotation: rotation, address: address)
            case .pending:
                // The pair is already saved. Its baseline now belongs to the
                // wait, which checks identity again before using that request.
                guard ownsAttempt(generation) else { return }
                throw ApprovalWaitStarted(record: result.pendingRecord)
            }
        } catch let started as ApprovalWaitStarted {
            guard ownsAttempt(generation) else { return }
            // The request and its enrollment token are saved; the sign-in
            // credentials are no longer needed.
            preparingRetryAt = nil
            if let record = started.record, let token = pendingSave.token,
               adoptApprovalWait(record, token: token), let joining,
               joining.ownsSavedRequest() || joining.storageBlocked {
                keptPairNeedsArbitration = false
            } else {
                joining = nil
                savedHandover = nil
                resetAfterEnrollmentFailure()
                message = .status(String(localized: .Enrollment.requestUnreadable))
            }
        } catch let saved as SavedApprovalWaitFound {
            guard ownsAttempt(generation) else { return }
            resumeKeptWait(saved)
        } catch EnrollmentError.approvalUnavailable(let retryAfterSeconds) {
            guard ownsAttempt(generation) else { return }
            do { try checkAttempt(generation) } catch { failBeforeEnrollment(error); return }
            // Kept in memory, with the account token, only while the waiting
            // screen retries; a relaunch starts the sign-in again.
            preparingRetryAt = now().addingTimeInterval(TimeInterval(EnrollmentRetryDelay.bounded(retryAfterSeconds)))
            step = .accountPreparing
            return
        } catch {
            guard committedEnrollment == nil else { return }
            failCurrentAttempt(generation, error, while: .enroll)
        }
        guard generation == signInGeneration else { return }
        self.attempt = nil
    }

    private func releaseDirectEnrollment(_ lease: UUID) {
        guard directEnrollmentLease == lease else { return }
        directEnrollmentLease = nil
        publicationExclusion.release(lease)
    }

    private func sendEnrollment(_ request: EnrollmentRequest) async throws -> AccountClient.EnrollResult {
        try request.checkAttempt()
        if let enrollForRequest { return try await enrollForRequest(request) }
        return try await client.enroll(
            accountJWT: request.accountJWT, signinContext: request.signinContext, deviceName: request.deviceName,
            pushSealPublicKeyHex: request.pushSealPublicKeyHex, persistToken: request.persistToken,
            persistPending: request.persistPending, now: request.now,
            protectedDataAvailable: protectedDataAvailable, checkAttempt: { try request.checkAttempt() })
    }

    private func failBeforeEnrollment(_ error: any Error) {
        failSignIn(error, while: .enroll)
    }

    private func failSignIn(_ error: any Error, while stage: EnrollmentFailureNotice.Step) {
        if let refusal = error as? PhoneLogin.AddressHasAccount, let attempt {
            // The email page shows the address that was proved when the person
            // opens it again.
            if case let .emailCode(_, address) = attempt.phase { email = address }
            resetSignIn(to: .addressHasAccount(RefusedSignIn(method: attempt.method, refusal: refusal,
                                                             offersSecondAccount: attempt.baseline.rawPin.isEmpty)))
            return
        }
        let provider = attempt.map { $0.method != .email } ?? false
        switch error as? EnrollmentError {
        case .accountMismatch, .accountUnverifiable, .accountSettingsUnreadable, .accountPinMalformed, .accountChanged,
             .accountKeyUnproven, .accountKeyChanged:
            resetSignIn(to: .methods)
        default:
            switch stage {
            case .provider:
                resetSignIn(to: .methods)
                if error is CancellationError { return }
            case .sendCode:
                resetSignIn(to: newCodePage)
            case .preflight where provider:
                resetSignIn(to: .methods)
            case .enroll:
                resetAfterEnrollmentFailure()
            default:
                break
            }
        }
        message = .failure(EnrollmentFailureNotice(error, while: stage,
                                                   offersOtherWays: availability.methods.contains { $0 != .email }))
    }

    /// Where a person who needs another code goes on.
    private var newCodePage: Step {
        if case .addressHasAccount = step { return .methods }
        return opensSecondAccount ? .methods : .email
    }

    private func resetAfterEnrollmentFailure() {
        if let attempt, attempt.method != .email || attempt.opensSecondAccount {
            resetSignIn(to: .methods)
        } else if case let .verified(account) = attempt?.phase, let address = account.email {
            email = address
            resetSignIn(to: .email)
        } else {
            resetSignIn(to: .code(email: email))
        }
    }

    private func failCurrentAttempt(_ generation: Int, _ error: any Error, while stage: EnrollmentFailureNotice.Step) {
        guard ownsAttempt(generation) else { return }
        do {
            try checkAttempt(generation)
            failSignIn(error, while: stage)
        } catch {
            failSignIn(error, while: stage)
        }
    }

    private func observeBeforeEnrollmentWrite() throws -> PendingEnrollmentStorage.Observation {
        let saved = pendingStorage.observe()
        guard !saved.hasTemporaryHalf else { throw PendingEnrollmentStorage.SaveRefusal.temporarilyUnreadable }
        if case let .resumable(record, token) = saved.state, !saved.isCompletedPredecessor(outstandingClear) {
            throw SavedApprovalWaitFound(record: record, token: token)
        }
        return saved
    }

    private func checkBeforeKeyGeneration() throws {
        let saved = try observeBeforeEnrollmentWrite()
        if keptPairNeedsArbitration, !saved.isCompletedPredecessor(outstandingClear) {
            try pendingStorage.clearUnusable(saved)
            keptPairNeedsArbitration = false
        }
    }

    private func resumeKeptWait(_ saved: SavedApprovalWaitFound) {
        // This wait did not come from the new sign-in. Retire that attempt and
        // its verified address before handing the saved request back to polling.
        resetSignIn()
        keptPairNeedsArbitration = false
        _ = adoptApprovalWait(saved.record, token: saved.token)
    }

    private func recordEnrolledPushKey(_ publicKeyHex: String) throws {
        try pushSealingKey.recordEnrolled(publicKeyHex: publicKeyHex)
    }

    // MARK: Waiting for approval

    private func retryCompletedClear() {
        guard let outstandingClear else { return }
        do {
            try pendingStorage.clearCompleted(outstandingClear, observed: pendingStorage.observe())
            self.outstandingClear = nil
        } catch {
            PendingEnrollmentStorage.log.error("could not remove the finished enrollment request")
        }
    }

    /// The screen can close after saving the request and token but before
    /// showing the wait. Reopen that request instead of enrolling again.
    private func resumeUnadoptedWait() {
        guard step == .email || step == .methods, joining == nil, savedHandover != nil else { return }
        switch pendingStorage.observe().state {
        case let .resumable(record, token):
            _ = adoptApprovalWait(record, token: token)
        case .gated:
            launchWaitIsGated = true
            step = .waitingForApproval
        case .noRequest, .notResumable:
            break
        }
    }

    /// Only protected-data availability and scene activation retry a blocked read.
    func approvalStorageDidBecomeAvailable() {
        guard !client.deletionGate.isDeleted else { return }
        retryCompletedClear()
        guard step == .waitingForApproval, committedEnrollment == nil else { return }
        joining?.observeIdentity()
        guard approvalWaitIsGated else { return }
        let saved = pendingStorage.observe()
        switch saved.state {
        case let .resumable(record, token):
            if let joining {
                guard joining.resumeStorage(record: record, token: token) else {
                    leaveStorageGate()
                    return
                }
            } else if !adoptApprovalWait(record, token: token) {
                leaveStorageGate()
            }
        case .noRequest, .notResumable:
            if let record = saved.file.value, joining?.matchesSavedRequest(record) == false {
                leaveStorageGate()
                return
            }
            do {
                try pendingStorage.clearUnusable(saved)
            } catch {
                PendingEnrollmentStorage.log.error("could not remove the unusable enrollment request")
            }
            leaveStorageGate()
        case .gated:
            guard protectedDataAvailable() else { return }
            leaveStorageGate()
            keptPairNeedsArbitration = true
            message = .failure(EnrollmentFailureNotice(PendingEnrollmentStorage.SaveRefusal.temporarilyUnreadable,
                                                        while: .enroll))
        }
    }

    private func leaveStorageGate() {
        joining = nil
        launchWaitIsGated = false
        resetSignIn()
    }

    /// Builds the wait for a verified saved request.
    private func adoptApprovalWait(_ record: PendingEnrollment, token: String) -> Bool {
        guard !client.deletionGate.isDeleted, record.enrollmentID != outstandingClear else { return false }
        let generation = signInGeneration
        var pollingClient = client
        pollingClient.enrollmentStatusAccount = record.expectedAccountID
        let calls = JoiningEnrollmentCalls(
            transport: pollingClient, keyStore: client.deviceKeyStore ?? client.keychain.phoneKeys())
        // The baseline belongs to this saved wait, not to an individual poll
        // or to the Diagnostics screen that happens to be displaying it.
        let handover = savedHandover?.enrollmentID == record.enrollmentID ? savedHandover : nil
        var waitBaseline = handover?.baseline
        let identityRequirement: () throws -> AccountClient.IdentityRequirement = { [weak self] in
            guard let self else { throw CancellationError() }
            let observed = try self.client.enrollmentIdentityBaseline(protectedDataAvailable: self.protectedDataAvailable())
            if let waitBaseline {
                guard observed == waitBaseline else { throw EnrollmentError.accountChanged }
            } else {
                waitBaseline = observed
            }
            return try observed.requirement(expectedAccount: record.expectedAccountID)
        }
        do {
            joining = try JoiningApprovalModel(
                record: record, storage: pendingStorage, calls: calls,
                now: { [weak self] in self?.now() ?? Date() },
                enrollmentToken: token,
                isOwner: { [weak self] in self?.isCurrent(generation) == true },
                preferences: client.preferences,
                checkIdentity: { _ = try identityRequirement() },
                trust: approvalTrust,
                complete: approvalCompletion ?? { [weak self] body in
                    guard let self else { throw CancellationError() }
                    try await self.finishApprovedEnrollment(body, record: record, handover: handover,
                                                            generation: generation, identity: identityRequirement)
                })
            joining?.observeIdentity()
            launchWaitIsGated = false
            step = .waitingForApproval
            return true
        } catch {
            PendingEnrollmentStorage.log.error("could not build the enrollment approval wait")
            return false
        }
    }

    /// Finishes an enrollment another device approved, with the device token
    /// from the collect reply, the same way an ordinary enrollment finishes:
    /// the token is stored first (`AccountClient.completeCollected`), then the
    /// live session is dropped, the notification key recorded and the
    /// transport told.
    private func finishApprovedEnrollment(_ body: Data, record: PendingEnrollment, handover: SavedHandover?, generation: Int,
                                          identity: () throws -> AccountClient.IdentityRequirement) async throws {
        let owner = presentation
        guard let wait = joining, let lease = await publicationExclusion.acquire() else { throw CancellationError() }
        defer { publicationExclusion.release(lease) }
        guard isCurrent(generation), owner == presentation, joining === wait, wait.ownsSavedRequest() else {
            throw CancellationError()
        }
        let hasNamedKey = try record.pushSealPublicKeyHex.map { key in
            try pushSealingKey.storedPublicKeyHexes().contains(key)
        } ?? true
        let requirement = try identity()
        guard hasNamedKey else {
            throw JoiningApprovalModel.CompletionRefusal.missingPushKey
        }
        let completion = try AccountClient.completeCollected(
            body, identity: requirement, preferences: client.preferences,
            protectedDataAvailable: protectedDataAvailable(), persistToken: persistDeviceToken)
        let commit = UUID()
        committedEnrollment = commit
        wait.markCommitted()
        savedHandover = nil
        do {
            try pendingStorage.clear()
        } catch {
            outstandingClear = record.enrollmentID
            PendingEnrollmentStorage.log.error("could not remove the finished enrollment request")
        }
        await handOver(commit, completion: completion, sealKeyHex: record.pushSealPublicKeyHex,
                       rotation: handover?.rotation, address: handover?.verifiedEmail)
    }

    /// A committed credential belongs to the account, not to the task that
    /// showed the sign-in screen. Use an independent task so cancellation does
    /// not cancel the callbacks or the route request after the write.
    private func handOver(_ commit: UUID, completion: AccountClient.EnrollmentCompletion, sealKeyHex: String?,
                          rotation: PushSealingKey.Rotation?, address: String?) async {
        await Task { @MainActor in
            defer { if committedEnrollment == commit { committedEnrollment = nil } }
            await finishHandover(commit, completion: completion, sealKeyHex: sealKeyHex, rotation: rotation, address: address)
        }.value
    }

    private func finishHandover(_ commit: UUID, completion: AccountClient.EnrollmentCompletion, sealKeyHex: String?,
                                rotation: PushSealingKey.Rotation?, address: String?) async {
        func mayContinue() -> Bool { committedEnrollment == commit && !client.deletionGate.isDeleted }
        guard mayContinue() else { return }
        await onCredentialChanged?()
        guard mayContinue() else { return }

        let warning: (any Error)?
        if let rotation, rotation.newPublicKeyHex == sealKeyHex {
            warning = await PushSealingKeyRotationCeremony<AccountClient.EnrollmentCompletion>.finish(
                rotation, recordEnrolled: { try recordEnrolledPushKey($0.newPublicKeyHex) },
                enrollmentAccepted: { await enrollmentAccepted() }, registerPushRoute: registerRotationRoute,
                deleteOldKey: { try pushSealingKey.completeRotation($0) }, mayContinue: mayContinue)
            if warning == nil, mayContinue() { onSealingKeyReplaced?() }
        } else {
            do {
                if let sealKeyHex { try recordEnrolledPushKey(sealKeyHex) }
                warning = nil
            } catch {
                warning = error
            }
            guard mayContinue() else { return }
            await enrollmentAccepted()
        }

        guard mayContinue() else { return }
        if let address { accountEmails.save(address) }
        pushRouteWarning = warning.map { EnrollmentFailureNotice($0, while: .setUpNotifications) }
        switch completion {
        case .enrolled:
            step = .done
        case .enrolledNeedsSnapshotSync:
            message = .status(String(localized: .Enrollment.enrolledSyncPending))
            step = .done
        }
    }

    private func rotationRouteCredentials() throws -> (deviceTokenHex: String, bearer: String) {
        guard let deviceTokenHex = readAPNsToken() else { throw PushSealingKeyRotationFailure.missingAPNsToken }
        guard let bearer = readDeviceToken() else { throw PushSealingKeyRotationFailure.missingDeviceCredential }
        return (deviceTokenHex, bearer)
    }

    private func registerRotationRoute(_ sealKeyHex: String) async throws {
        let (deviceTokenHex, bearer) = try rotationRouteCredentials()
        try await client.registerPushRoute(deviceTokenHex: deviceTokenHex, sealPublicKeyHex: sealKeyHex, bearer: bearer)
    }

    /// Waits and polls while the waiting screen shows and the app is active:
    /// for the request's next poll, or for the next enrollment attempt while
    /// the account changes its settings. Returns when the wait is over or
    /// stopped, or when the calling task is cancelled.
    func runApprovalWait() async {
        let generation = signInGeneration
        let owner = presentation
        while isCurrent(generation), owner == presentation {
            let due: Date
            let request = joining
            switch step {
            case .accountPreparing:
                guard !isRetryingPushRoute else { return }
                guard let at = preparingRetryAt else { return }
                due = at
            case .waitingForApproval:
                guard let joining, joining.polls else { return }
                due = joining.nextPollAt
            default:
                return
            }
            let wait = due.timeIntervalSince(now())
            if wait > 0 {
                do { try await sleep(wait) } catch { return }
            }
            guard isCurrent(generation), owner == presentation, joining === request else { return }
            switch step {
            case .accountPreparing:
                await retryPreparedEnrollment()
            case .waitingForApproval:
                guard let request, request.polls else { return }
                guard now() >= request.nextPollAt else { continue }
                await request.poll()
                // A poll that lost its saved request cannot update the deadline.
                // Don't keep waking up for a request this task no longer owns.
                if request.nextPollAt == due { return }
            default: return
            }
        }
    }

    /// Tries the enrollment again once the account's delay has passed.
    func retryPreparedEnrollment() async {
        guard step == .accountPreparing, let at = preparingRetryAt, now() >= at else { return }
        let generation = signInGeneration
        await enroll(generation: generation)
        // A scene pause cancels polling, not the verified account preparing to retry.
        if !Task.isCancelled { finishAttemptWork(generation) }
    }

    /// Leaves the waiting screen for the sign-in steps: after the request
    /// ended, or to stop retrying while the account changes its settings.
    func leaveApprovalWait() {
        guard committedEnrollment == nil, !approvalWaitIsGated else { return }
        if let joining, joining.canWithdraw { return }
        joining = nil
        resetSignIn()
    }

    /// The transport's store-loss fence clears on a completed enrollment, and
    /// this is the only place that knows one finished. The id is minted here
    /// because the ceremony has none of its own; it is kept for audit and never
    /// compared against anything, so uniqueness is all it owes.
    private func enrollmentAccepted() async {
        await onEnrollmentComplete?(UUID().uuidString)
    }

    /// Retries the push-route step a key rotation could not finish.
    ///
    /// Registers the key the account last accepted — after a rotation stopped
    /// at the route step, that is the new one — and a successful registration
    /// then moves the superseded key to the earlier ones.
    func retryPushRoute() async {
        guard !isBusy, !isEnrolling, committedEnrollment == nil, !approvalWaitIsGated,
              let accountGeneration = try? client.deletionGate.activeGeneration() else { return }
        let generation = signInGeneration
        func isCurrentRetry() -> Bool {
            generation == signInGeneration && (try? client.deletionGate.check(accountGeneration)) != nil
        }
        func checkCurrentRetry() throws {
            guard isCurrentRetry() else { throw CancellationError() }
            try Task.checkCancellation()
        }
        isRetryingPushRoute = true
        isBusy = true
        defer {
            if isCurrentRetry() {
                isBusy = false
                isRetryingPushRoute = false
            }
        }
        guard let lease = await publicationExclusion.acquire() else { return }
        defer { publicationExclusion.release(lease) }
        do {
            try checkCurrentRetry()
            let (deviceTokenHex, bearer) = try rotationRouteCredentials()
            let replaced = try await PushRoutePublisher.publish(
                deviceTokenHex: deviceTokenHex, bearer: bearer, keys: pushSealingKey, client: client,
                checkCurrent: checkCurrentRetry)
            try checkCurrentRetry()
            pushRouteWarning = nil
            if replaced { onSealingKeyReplaced?() }
        } catch {
            guard isCurrentRetry(), !Task.isCancelled else { return }
            pushRouteWarning = EnrollmentFailureNotice(error, while: .setUpNotifications)
        }
    }
}

/// Registers this device's push route for the key the account last accepted.
///
/// Shared by every launch's registration and by the retry after an unfinished
/// rotation, so both publish the same key and both finish a rotation that
/// stopped after enrollment.
///
/// Both return whether they finished one, so that the caller can have the
/// paired computers told the new key.
@MainActor
enum PushRoutePublisher {
    @discardableResult
    static func publish(
        deviceTokenHex: String,
        bearer: String,
        keys: PushSealingKey = .shared,
        client: AccountClient = AccountClient(),
        checkCurrent: () throws -> Void = {}
    ) async throws -> Bool {
        try await publish(keys: keys, checkCurrent: checkCurrent) { sealKeyHex in
            try await client.registerPushRoute(
                deviceTokenHex: deviceTokenHex, sealPublicKeyHex: sealKeyHex, bearer: bearer)
        }
    }

    /// Registers the published key, recovering once when the account holds the
    /// other stored key.
    ///
    /// Which key the account holds is normally known from the enrolled-key
    /// record. That record can be missing: its write can fail, or the app can
    /// stop between the enrollment reply and the write. Then the older key is
    /// published and refused as a key mismatch on every launch, and only a new
    /// enrollment would get out. So a key-mismatch refusal with two keys stored
    /// is answered by registering the other one, once. The account accepting
    /// it proves it holds that key, which is recorded, and a superseded older
    /// key is then retired as after any accepted registration.
    ///
    /// Keyed on the refusal's code, never its wording. One retry and no more:
    /// with a single stored key, or if the other key is refused too, the
    /// original refusal is reported and both slots stay as they are.
    @discardableResult
    static func publish(
        keys: PushSealingKey,
        checkCurrent: () throws -> Void = {},
        register: @Sendable (String) async throws -> Void
    ) async throws -> Bool {
        try checkCurrent()
        let published = try keys.publicKeyHex()
        do {
            try await register(published)
            try checkCurrent()
            // The account accepted a route for this key, so a superseded key
            // left by an unfinished rotation can leave its slot. If that fails,
            // both keys go on opening alerts and the next registration tries again.
            return (try? keys.routeRegistered(publicKeyHex: published)) ?? false
        } catch let refusal as EnrollmentError where refusal.refusalCode == "key_mismatch" {
            try checkCurrent()
            guard let other = try keys.storedPublicKeyHexes().first(where: { $0 != published })
            else { throw refusal }
            do {
                try await register(other)
            } catch {
                throw refusal
            }
            try checkCurrent()
            // Not fatal if it fails: the route IS registered, and the next
            // publish recovers the same way.
            try? keys.recordEnrolled(publicKeyHex: other)
            try checkCurrent()
            return (try? keys.routeRegistered(publicKeyHex: other)) ?? false
        }
    }
}

/// Live EnrollmentService for the pairing flow: bridges the fixture-shaped
/// seam to the real login+enroll model. The pairing flow treats enrollment as
/// one async step; this conformer requires the login to have completed first
/// (the sign-in screen drives LoginModel to .done before continuing).
struct LiveEnrollmentService: EnrollmentService {
    let isLoginComplete: @MainActor @Sendable () -> Bool

    func enroll(deviceName: String) async throws -> EnrollmentResult {
        // Enrollment happens inside the login flow (verify → enroll with the
        // fresh JWT), so by the time the pairing flow asks, the outcome is
        // already known: enrolled if login+enroll completed, failed otherwise.
        if await isLoginComplete() {
            return .enrolled
        }
        return .failed(rawCode: "ENROLL_LOGIN_INCOMPLETE")
    }
}
