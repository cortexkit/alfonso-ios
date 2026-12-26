import CryptoKit
import UIKit

/// Only one page at a time may approve a request. Keep the signed ciphertext
/// so another attempt can retrieve the same file without making a new signature.
@MainActor
final class RecoveryPasskeyPhoneAttempts {
    private struct Key: Hashable { let computer: String; let requestID: String }

    @MainActor final class Attempt {
        let statement: RecoveryPasskeyPhoneStatement
        let record: ElicitationRecord
        var request: RecoveryPasskeyPhoneSeal.Request?
        var claimSeen = false
        var canRetry = false
        var unverifiedFile: RecoveryPasskeyExport?
        fileprivate var busy = true

        fileprivate init(statement: RecoveryPasskeyPhoneStatement, record: ElicitationRecord) {
            self.statement = statement
            self.record = record
        }
        var keepUntil: Int64 { statement.expiresAtMillis + 600_000 }
    }

    private var attempts: [Key: Attempt] = [:]

    func available(_ statement: RecoveryPasskeyPhoneStatement, now: Int64) -> Bool {
        prune(now: now)
        return statement.expiresAtMillis > now && attempts[key(statement)] == nil
    }

    func begin(_ statement: RecoveryPasskeyPhoneStatement, record: ElicitationRecord, now: Int64) -> Attempt? {
        guard available(statement, now: now) else { return nil }
        let attempt = Attempt(statement: statement, record: record)
        let id = key(statement)
        attempts[id] = attempt
        let lifetime = attempt.keepUntil - now
        Task { [weak self, weak attempt] in
            try? await Task.sleep(for: .milliseconds(lifetime))
            guard let self, let attempt, self.attempts[id] === attempt else { return }
            attempt.request = nil
            attempt.unverifiedFile = nil
            attempt.canRetry = false
            self.attempts[id] = nil
        }
        return attempt
    }

    func retryAvailable(_ statement: RecoveryPasskeyPhoneStatement, now: Int64) -> Bool {
        prune(now: now)
        guard let attempt = attempts[key(statement)], attempt.statement.bytes == statement.bytes else { return false }
        return !attempt.busy && attempt.canRetry && now < attempt.keepUntil
    }

    func beginRetry(_ statement: RecoveryPasskeyPhoneStatement, now: Int64) -> Attempt? {
        guard retryAvailable(statement, now: now), let attempt = attempts[key(statement)] else { return nil }
        attempt.busy = true
        return attempt
    }

    func finish(_ attempt: Attempt, release: Bool = false) {
        attempt.busy = false
        let id = key(attempt.statement)
        if release || attempt.request == nil {
            attempt.request = nil
            attempts[id] = nil
        }
    }

    func abandonRetry(_ statement: RecoveryPasskeyPhoneStatement) {
        guard let attempt = attempts[key(statement)], !attempt.busy, attempt.canRetry else { return }
        // Drop the bytes, but don't let reopening the stale card sign it again.
        attempt.request = nil
        attempt.unverifiedFile = nil
        attempt.canRetry = false
    }

    private func key(_ statement: RecoveryPasskeyPhoneStatement) -> Key {
        Key(computer: statement.computer, requestID: statement.requestID)
    }

    private func prune(now: Int64) { attempts = attempts.filter { $0.value.busy || $0.value.keepUntil > now } }
}

@MainActor
struct RecoveryPasskeyPhoneFlow {
    enum Step { case passkey, approval, sealing }
    enum Outcome {
        case ready, expired, again, notSent, refusedBeforeClaim(RecoveryPasskeySealRefusal)
        case cannotMakeFile, noPRF, refused(RecoveryPasskeySealRefusal), file(RecoveryPasskeyExport)
        /// The person stopped at the approval, after the passkey was made, so
        /// the passkey may be left with no file. A new approval makes another.
        case passkeyLeft
    }

    let passkey: any RecoveryPasskeyPhoneAuthorizing
    var prepare: () async throws -> Void = {}
    let sign: (RecoveryPasskeyPhoneStatement, RecoveryPasskeyPhoneSeal.Payload, Int64) async throws -> RecoveryPasskeyPhoneSeal.Request
    let seal: (RecoveryPasskeyPhoneSeal.Request, RecoveryPasskeyPhoneAttempts.Attempt, Bool) async throws -> RecoveryPasskeySealReply
    var verified: () -> Void = {}
    let decline: () async -> RecoveryPasskeyPhoneCard.Answer

    func run(_ attempt: RecoveryPasskeyPhoneAttempts.Attempt, anchor: UIWindow, now: () -> Int64,
             canContinue: () -> Bool, progress: (Step) -> Void) async -> Outcome {
        let statement = attempt.statement
        var passkeyMade = false
        do {
            func check() throws {
                try Task.checkCancellation()
                guard now() < statement.expiresAtMillis else { throw Stop.expired }
                guard canContinue() else { throw Stop.changed }
            }
            try check()
            try await prepare()
            try check()
            progress(.passkey)
            let credential = try await passkey.authorize(statement, anchor: anchor, beforeRegistration: check)
            passkeyMade = true
            try check()
            guard let output = credential.output else {
                try check()
                if case .expired = await decline() { return .expired }
                return .noPRF
            }
            let payload = try RecoveryPasskeyPhoneSeal.payload(statement: statement, credentialID: credential.id, prfOutput: output)
            progress(.approval)
            let request = try await sign(statement, payload, now())
            try check()
            attempt.request = request
            progress(.sealing)
            switch try await seal(request, attempt, false) {
            case .file(let file): return accept(file, output: output)
            case .refused(let code) where code.known?.beforeClaim == true: return .refusedBeforeClaim(code)
            case .refused(let code): return .refused(code)
            case .notSent: return .notSent
            case .ambiguous: return .again
            case .malformedReply: return .cannotMakeFile
            }
        } catch Stop.expired {
            return .expired
        } catch is CancellationError {
            if attempt.request != nil { return .again }
            return passkeyMade ? .passkeyLeft : .ready
        } catch SecretFault.signingKeyUnavailable(.authenticationRefused) {
            return passkeyMade ? .passkeyLeft : .ready
        } catch {
            return .cannotMakeFile
        }
    }

    func replay(_ attempt: RecoveryPasskeyPhoneAttempts.Attempt, anchor: UIWindow, now: () -> Int64,
                progress: (Step) -> Void) async -> Outcome {
        guard let request = attempt.request else { return .cannotMakeFile }
        progress(.sealing)
        do {
            let file: RecoveryPasskeyExport
            if let received = attempt.unverifiedFile {
                file = received
            } else {
                switch try await seal(request, attempt, true) {
                case .file(let received): file = received
                case .ambiguous, .notSent: return .again
                case .refused(let code) where code.known == .requestUnknown && now() >= attempt.statement.expiresAtMillis:
                    return .cannotMakeFile
                case .refused(let code): return .refused(code)
                case .malformedReply: return .cannotMakeFile
                }
            }
            attempt.unverifiedFile = file
            try Task.checkCancellation()
            let credential = try await passkey.assert(attempt.statement, credentialID: request.payload.credentialID, anchor: anchor)
            attempt.unverifiedFile = nil
            guard credential.id == request.payload.credentialID, let output = credential.output else { return .cannotMakeFile }
            return accept(file, output: output)
        } catch is CancellationError {
            return .again
        } catch {
            attempt.unverifiedFile = nil
            return .cannotMakeFile
        }
    }

    private func accept(_ file: RecoveryPasskeyExport, output: SymmetricKey) -> Outcome {
        do { try file.verify(prfOutput: output) } catch { return .cannotMakeFile }
        verified()
        return .file(file)
    }

    private enum Stop: Error { case expired, changed }
}
