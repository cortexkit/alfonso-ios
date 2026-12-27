import Foundation

/// One sentence a screen can show for a local refusal. None of them quotes the
/// refused value, because the value is a secret or names one.
extension SecretFault {
    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        switch self {
        case .approvalExpired:
            String(localized: .Secrets.codeExpired)
        case .nameNotUnderstood:
            String(localized: .Secrets.secretTroubleName)
        case .nameTooLong:
            String(localized: .Secrets.secretNameTooLong)
        case .memberIDNotCanonical:
            String(localized: .Secrets.secretMemberIdUnknown(computer: computer ?? HiringWords.unnamedComputer))
        case let .depositIDNotCanonicalULID(field):
            String(localized: .Secrets.secretIdInvalid(field: field.rawValue))
        case .grantIDNotCanonicalULID:
            String(localized: .Secrets.secretGrantIdInvalid)
        case .hostNotUnderstood:
            String(localized: .Secrets.secretTroubleHost(example: "api.example.com"))
        case .hostAddressUnclear:
            String(localized: .Secrets.secretAddressUnclear)
        case .hostAddressRefused:
            String(localized: .Secrets.secretAddressNotAllowed)
        case .portNotUnderstood:
            String(localized: .Secrets.secretPortRange)
        case .hostEntriesInvalid:
            String(localized: .Secrets.secretHostsLimit)
        case .siteEntriesInvalid:
            String(localized: .Secrets.secretTroubleStarLogin)
        case .hostTooLong:
            String(localized: .Secrets.secretTroubleHostLong)
        case .originNotUnderstood:
            String(localized: .Secrets.secretOriginForm)
        case .pathPrefixNotUnderstood:
            String(localized: .Secrets.secretTroublePath)
        case .pathPrefixTooLong:
            String(localized: .Secrets.secretTroublePathLong)
        case .locationNotUnderstood, .locationMalformed:
            String(localized: .Secrets.secretPlaceMissing)
        case .headerNameNotAToken:
            String(localized: .Secrets.secretTroubleHeader)
        case .basicUserEmpty:
            String(localized: .Secrets.secretUserEmpty)
        case .basicUserMalformed:
            String(localized: .Secrets.secretTroubleUserForm)
        case .basicUserTooLong:
            String(localized: .Secrets.secretUserTooLong)
        case .headerNameRefused:
            String(localized: .Secrets.secretTroubleHeaderForbidden)
        case .headerNameTooLong:
            String(localized: .Secrets.secretHeaderTooLong)
        case .queryNameMalformed:
            String(localized: .Secrets.secretTroubleQuery)
        case .queryNameTooLong:
            String(localized: .Secrets.secretQueryTooLong)
        case .jsonPointerMalformed:
            String(localized: .Secrets.secretTroubleJson)
        case .jsonPointerTooLong:
            String(localized: .Secrets.secretJsonTooLong)
        case .apiKeyEmpty:
            String(localized: .Secrets.secretKeyEmpty)
        case .apiKeyTooLong:
            String(localized: .Secrets.secretKeyTooLong)
        case .usernameTooLong:
            String(localized: .Secrets.secretUsernameTooLong)
        case .passwordTooLong:
            String(localized: .Secrets.secretPasswordTooLong)
        case .sudoPasswordEmpty:
            String(localized: .Secrets.secretSudoEmpty)
        case .sudoPasswordInvalid:
            String(localized: .Secrets.secretSudoUnusable)
        case .otpauthNotUnderstood:
            String(localized: .Secrets.secretLinkNotALink)
        case .otpauthNotTOTP:
            String(localized: .Secrets.secretLinkNotByTime)
        case .otpauthParameterRepeated:
            String(localized: .Secrets.secretLinkTwice)
        case .otpauthParameterUnknown:
            String(localized: .Secrets.secretLinkUnknown)
        case .otpauthSecretMalformed:
            String(localized: .Secrets.secretLinkSeed)
        case .otpauthAlgorithmUnsupported:
            String(localized: .Secrets.secretLinkAlgorithm)
        case .otpauthDigitsUnsupported:
            String(localized: .Secrets.secretLinkDigits)
        case .otpauthPeriodOutOfRange:
            String(localized: .Secrets.secretLinkPeriod)
        case .ciphertextTooLong:
            String(localized: .Secrets.secretTooLarge)
        case .noRecipientKey:
            String(localized: .Secrets.secretNoVaultKey(computer: computer ?? HiringWords.unnamedComputer))
        case .noDepositKey:
            String(localized: .Secrets.secretNoPhoneKey)
        case .envelopeTooLarge:
            String(localized: .Secrets.secretTooManyRequests)
        case .envelopeNotUnderstood:
            String(localized: .Secrets.secretApprovalMalformed)
        case .cardRefNotUnderstood, .cardRefTooLong:
            String(localized: .Secrets.secretCardUnnamed)
        case let .signingKeyUnavailable(state):
            state.sentence
        case .deleteStatementMismatch:
            String(localized: .Secrets.secretDeleteMismatch)
        }
    }
}

extension SecretSigningKeyState {
    var sentence: String {
        switch self {
        case .unavailableOnSimulator:
            String(localized: .Secrets.secretSimulator)
        case .sealedStorageUnavailable:
            String(localized: .Secrets.secretPhoneCantKeep)
        case .notCreatedYet:
            String(localized: .Secrets.secretNoApprovalKey)
        case .corruptStoredKey:
            String(localized: .Secrets.secretKeysCorrupt)
        case .keychain:
            String(localized: .Secrets.secretKeysLocked)
        case .authenticationRefused:
            String(localized: .Secrets.secretNothingChanged) + " " + VerificationWords.incomplete
        case .fingerprintUnavailable:
            String(localized: .Secrets.secretFingerprintUnread)
        }
    }
}
