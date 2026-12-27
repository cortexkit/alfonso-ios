import Foundation
import Observation
import SubcFed

/// A separate sign-in from device enrollment: the account token and attestation
/// stay in memory and never replace the phone's installed credential.
@MainActor @Observable
final class AccountDeletionRequestFlow {
    enum Step: Equatable {
        case overview, code, hold, onlyAdmin, finished
        /// The code proved an address whose account other ways open, so it
        /// can't prove that account. The person can prove it with one of them.
        case addressHasAccount(PhoneLogin.AddressHasAccount)
        /// The account has no address to send a code to, as after a sign-in
        /// with Apple that shared none. The person proves it with the way
        /// they sign in.
        case chooseWay
    }

    /// Settings offers the request only in Debug builds until the account
    /// service accepts deletion requests from every account. Until then it
    /// accepts them only from a list of throwaway test accounts, which run in
    /// the simulator on a Debug build; every other account gets a 404.
    static var offeredInThisBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Empty for an account without an address.
    let email: String
    private let accountID: String
    private let client: AccountClient
    /// Reads the state of the deletion again. True when one is waiting.
    private let readAgain: () async -> Bool
    private let rememberPending: (Data) -> Void
    private let toasts: ToastCenter
    private var loginHandle: String?
    private var authorization: AccountClient.VerifiedLogin?
    /// Set once a code by email was refused and no later code gave the proof.
    private var knownWays: PhoneLogin.AddressHasAccount?
    private(set) var step: Step = .overview
    private(set) var code = ""
    private(set) var isWorking = false
    /// Set once the answer to a request was lost. Whatever fails after that no
    /// longer proves that nothing was deleted.
    private var mayHaveBeenAccepted = false
    /// What went wrong, in words for the person. The service's code never gets here.
    private(set) var failureSentence: String?
    /// The way whose window is open or whose reply is awaited.
    private(set) var provider: LoginMethod?

    init(email: String, accountID: String, client: AccountClient, toasts: ToastCenter,
         rememberPending: @escaping (Data) -> Void = { _ in }, readAgain: @escaping () async -> Bool) {
        self.email = email
        self.accountID = accountID
        self.client = client
        self.toasts = toasts
        self.readAgain = readAgain
        self.rememberPending = rememberPending
    }

    private var canBegin: Bool {
        if case .addressHasAccount = step { return !isWorking }
        return step == .overview && !isWorking
    }

    func begin() async {
        guard canBegin else { return }
        guard !email.isEmpty else {
            failureSentence = nil
            step = .chooseWay
            return
        }
        isWorking = true
        defer { isWorking = false }
        failureSentence = nil
        do {
            let handle = try await requestCode()
            guard !Task.isCancelled else { return }
            loginHandle = handle
            step = .code
        } catch { setFailure(error, while: .sendCode) }
    }

    func editCode(_ value: String) async {
        guard step == .code, !isWorking, let loginHandle else { return }
        code = value
        guard value.utf8.count == 8, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        isWorking = true
        defer { isWorking = false }
        failureSentence = nil
        do {
            let login = try await client.verifyEmailLogin(loginHandle: loginHandle, code: value)
            guard !Task.isCancelled else { return }
            try accept(login)
            knownWays = nil
        } catch let refusal as PhoneLogin.AddressHasAccount {
            showKnownWays(refusal)
        } catch {
            if case EnrollmentError.loginVerificationFailed(let status) = error, ["expired", "too_many_attempts"].contains(status) {
                // The sentence asks for a new code, which the page before sends.
                self.loginHandle = nil
                code = ""
                step = knownWays.map(Step.addressHasAccount) ?? .overview
            }
            setFailure(error, while: .verifyCode)
        }
    }

    private var takesAnotherWay: Bool {
        if case .addressHasAccount = step { true } else { step == .chooseWay }
    }

    /// Gives the proof with one of the ways the page shows.
    func prove(with prompt: LoginProviderPrompt) async {
        guard takesAnotherWay, !isWorking, !Task.isCancelled else { return }
        isWorking = true
        provider = prompt.method
        defer {
            isWorking = false
            provider = nil
        }
        failureSentence = nil
        do {
            let login = try await client.signIn(with: prompt, intent: .accountDelete,
                                                checkAttempt: { try Task.checkCancellation() })
            try Task.checkCancellation()
            try accept(login)
        } catch let refusal as PhoneLogin.AddressHasAccount {
            showKnownWays(refusal)
        } catch { setFailure(error, while: .provider(prompt.method)) }
    }

    /// Takes a proof only for the account this phone is signed in to, whichever
    /// way it was given.
    private func accept(_ login: AccountClient.VerifiedLogin) throws {
        let account = try AccountClient.accountID(fromJWT: login.accountJWT)
        guard account == accountID else { throw EnrollmentError.accountMismatch(recorded: accountID, signingIn: account) }
        guard login.attestation?.isEmpty == false else { throw PhoneLogin.Failure.malformedReply }
        authorization = login
        code = ""
        step = .hold
    }

    private func showKnownWays(_ refusal: PhoneLogin.AddressHasAccount) {
        loginHandle = nil
        code = ""
        knownWays = refusal
        step = .addressHasAccount(refusal)
    }

    func confirmHold() async {
        guard step == .hold, !isWorking, let authorization else { return }
        isWorking = true
        defer { isWorking = false }
        failureSentence = nil
        do {
            let reply = try await client.requestAccountDeletion(authorization: authorization)
            self.authorization = nil
            switch reply.status {
            case .erasing: step = .finished
            case .pending:
                rememberPending(reply.raw)
                if reply.appleRevocation == .offered {
                    // Apple puts a code on the browser page. Until the phone has a way
                    // for the user to enter it, continue without revoking the Apple link.
                    await finishWaiting()
                    return
                }
                await finishWaiting()
            }
        } catch let refusal as AccountDeletionRequestReply.Refusal where refusal.status != 200 {
            switch (refusal.status, refusal.code) {
            case (404, "not_found"):
                self.authorization = nil
                toasts.show("Deleting an account isn't available right now.")
                step = .finished
            case (409, "org_admin_required"):
                self.authorization = nil
                step = .onlyAdmin
            case (403, "step_up_required"):
                self.authorization = nil
                loginHandle = nil
                code = ""
                // Another code would only be refused again.
                if let knownWays {
                    step = .addressHasAccount(knownWays)
                    return
                }
                guard !email.isEmpty else {
                    step = .chooseWay
                    return
                }
                do {
                    let handle = try await requestCode()
                    guard !Task.isCancelled else { return }
                    loginHandle = handle
                    step = .code
                } catch {
                    step = .overview
                    setFailure(error, while: .sendCode)
                }
            case (_, "account_deletion_pending"): failureSentence = AccountDeletionPresentation.joinRefused
            default: failureSentence = unlessAccepted(AccountDeletionPresentation.refused)
            }
        } catch { await settleRequest(after: error) }
    }

    /// "Nothing was deleted" is said only when the request can't have been
    /// accepted: it never left the phone, or the service said no.
    private func settleRequest(after error: any Error) async {
        guard !AccountDeletionGate.isAccountDeleted(error) else { return }
        switch error {
        case is AppTooOldError: failureSentence = AppTooOld.sentence
        case EnrollmentError.approvalUnavailable, EnrollmentError.notPersonalAccount:
            failureSentence = error.localizedDescription
        case FedPushServiceRefusal.accountDeletionPending: failureSentence = AccountDeletionPresentation.joinRefused
        case _ where AccountClient.deviceApprovalTransportError(error) == .notSent:
            failureSentence = unlessAccepted(AccountDeletionPresentation.unreachable)
        default:
            let isWaiting = await readAgain()
            // The read also learns when the deletion has begun already.
            if isWaiting || client.deletionGate.isDeleted {
                authorization = nil
                step = .finished
            } else {
                // The proof is kept: asking again with it finds the same deletion.
                mayHaveBeenAccepted = true
                failureSentence = AccountDeletionPresentation.unanswered
            }
        }
    }

    func acknowledgeOnlyAdmin() {
        guard step == .onlyAdmin else { return }
        step = .finished
    }

    private func finishWaiting() async {
        _ = await readAgain()
        step = .finished
    }

    /// Asks for a code by email. The service sends none to an address that got
    /// too many, and says so in an ordinary reply.
    private func requestCode() async throws -> String {
        let reply = try await client.startEmailLogin(email: email, intent: .accountDelete)
        guard reply.status != "rate_limited" else { throw PhoneLogin.Failure.refused }
        return reply.loginHandle
    }

    /// `sentence` says that nothing was deleted.
    private func unlessAccepted(_ sentence: String) -> String {
        mayHaveBeenAccepted ? AccountDeletionPresentation.unanswered : sentence
    }

    /// For the steps that give the proof, before the request that deletes.
    private func setFailure(_ error: any Error, while step: EnrollmentFailureNotice.Step) {
        // Leaving the page or closing the sign-in window needs no message.
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled,
              !AccountDeletionGate.isAccountDeleted(error) else { return }
        failureSentence = switch error {
        case is AppTooOldError: AppTooOld.sentence
        case is URLError: unlessAccepted(AccountDeletionPresentation.unreachable)
        case let refusal as EnrollmentError where refusal.isUndeliverableEmail: AccountDeletionPresentation.undeliverableEmail
        case EnrollmentError.refused, EnrollmentError.server(_, httpStatus: .some):
            unlessAccepted(AccountDeletionPresentation.refused)
        default: EnrollmentFailureNotice(error, while: step).firstUseSentence
        }
    }
}
