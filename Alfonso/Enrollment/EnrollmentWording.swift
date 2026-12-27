import Foundation

/// What a person reads when a sign-in or the adding of this phone fails. The
/// services' replies and their codes stay in the files that read them.
extension EnrollmentError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .refused, .server, .invalidServerChallenge:
            return technicalMessage
        case .approvalUnavailable:
            return String(localized: .Enrollment.accountChangingMinute)
        case let .notYet(code, until):
            return Self.notYetSentence(code, until: until)
        case .notPersonalAccount:
            return Self.notPersonalAccountSentence
        case let .loginVerificationFailed(status):
            return Self.loginVerificationSentence(status) ?? String(localized: .Enrollment.signInFailedStatus(status: status))
        case let .accountMismatch(recorded, signingIn):
            return String(localized: .Enrollment.accountMismatch(recorded: recorded, signingIn: signingIn))
        case .accountUnverifiable: return String(localized: .Enrollment.accountUnverifiable)
        case .accountSettingsUnreadable: return String(localized: .Enrollment.accountSettingsUnreadable)
        case .accountPinMalformed: return String(localized: .Enrollment.accountPinMalformed)
        case .accountChanged: return String(localized: .Enrollment.accountChanged)
        case .accountKeyUnproven: return String(localized: .Enrollment.keyUnprovenJoin)
        case .accountKeyChanged: return String(localized: .Enrollment.keyChangedJoin)
        }
    }

    static let notPersonalAccountSentence = String(localized: .Enrollment.notPersonalAccount)

    static func notYetSentence(_ code: String, until: Date?, clock: DeviceApprovalClock = .init(now: .now)) -> String {
        // The minute in which the pause ends would still be refused.
        let moment = until.map { clock.moment($0.addingTimeInterval(59)) }
        switch code {
        case "enrollment_cooldown":
            // It lasts a day after a request of this phone was withdrawn or declined.
            return String(localized: .Enrollment.requestCancelledAgain(time: moment))
        case "pending_limit":
            // Waiting doesn't help here, so the time isn't told.
            return String(localized: .Enrollment.tooManyWaiting)
        default:
            return String(localized: .Enrollment.tooManyTries(time: moment))
        }
    }

    static func loginVerificationSentence(_ status: String) -> String? {
        switch status {
        case "invalid": return String(localized: .Enrollment.codeWrong)
        case "expired": return String(localized: .Enrollment.mailCodeExpired)
        case "too_many_attempts": return String(localized: .Enrollment.codeTooMany)
        default: return nil
        }
    }
}

extension LoginMethod {
    /// How the way is named after "Sign in with".
    fileprivate var nameInSentence: String {
        switch self {
        case .apple, .google, .github: name
        case .passkey: String(localized: .Enrollment.wayPasskey)
        case .email: String(localized: .Enrollment.wayEmail)
        }
    }

    /// The person didn't get through this way. “Passkey” and “Email” are words of
    /// ours and not names, so each has a sentence of its own.
    var failed: String {
        switch self {
        case .apple, .google, .github: String(localized: .Enrollment.failedProvider(company: name))
        case .passkey: String(localized: .Enrollment.failedProviderPasskey)
        case .email: String(localized: .Enrollment.failedProviderEmail)
        }
    }

    /// The person took too long on the page of this way.
    var expired: String {
        switch self {
        case .apple, .google, .github: String(localized: .Enrollment.expiredProvider(company: name))
        case .passkey: String(localized: .Enrollment.expiredProviderPasskey)
        case .email: String(localized: .Enrollment.expiredProviderEmail)
        }
    }
}

extension PhoneLogin.AddressHasAccount {
    var sentence: String {
        let account = String(localized: .Enrollment.addressKnown)
        let names = methods.map(\.nameInSentence)
        guard let last = names.last else { return account }
        let ways = switch names.count {
        case 1: last
        case 2: String(localized: .Enrollment.flowOr(first: names[0], second: last))
        default: String(localized: .Enrollment.waysMore(list: names.dropLast().joined(separator: ", "), last: last))
        }
        return account + " " + String(localized: .Enrollment.signInAsBefore(ways: ways))
    }
}
