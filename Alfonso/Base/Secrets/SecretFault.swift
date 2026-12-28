import Foundation

/// Why the phone refused to build a request, before anything was sent.
///
/// The vault would refuse the same things, but its grammar refusals are
/// deliberately content-free (`invalid_params`) so nothing about a secret leaks
/// into a log. Locally the reason is known, so each case names the rule that
/// failed and never the value: a fault can be logged or shown without a name,
/// host or key travelling with it.
///
/// The vocabulary is separate from `SecretCode` (the vault's own codes) because
/// these are decided here, not by the computer, and a caller must be able to
/// tell a request it never sent from one that was refused.
package enum SecretFault: Error, Equatable, Sendable {
    // Names and ids
    case nameNotUnderstood
    case nameTooLong
    case memberIDNotCanonical
    case depositIDNotCanonicalULID(SecretFault.IDField)
    case grantIDNotCanonicalULID

    // Scope
    case hostNotUnderstood
    /// Written like an IP address, but not in a way that can only mean one.
    case hostAddressUnclear
    /// An IP address in a range the vault never sends a key to.
    case hostAddressRefused
    case portNotUnderstood
    case hostEntriesInvalid
    case siteEntriesInvalid
    case hostTooLong
    case originNotUnderstood
    case pathPrefixNotUnderstood
    case pathPrefixTooLong
    case locationNotUnderstood
    case locationMalformed
    case basicUserEmpty
    case basicUserMalformed
    case basicUserTooLong
    case headerNameNotAToken
    case headerNameRefused
    case headerNameTooLong
    case queryNameMalformed
    case queryNameTooLong
    case jsonPointerMalformed
    case jsonPointerTooLong

    // Material
    case apiKeyEmpty
    case apiKeyTooLong
    case usernameTooLong
    case passwordTooLong
    case sudoPasswordEmpty
    case sudoPasswordInvalid

    // A one-time password URI
    case otpauthNotUnderstood
    case otpauthNotTOTP
    case otpauthParameterRepeated
    case otpauthParameterUnknown
    case otpauthSecretMalformed
    case otpauthAlgorithmUnsupported
    case otpauthDigitsUnsupported
    case otpauthPeriodOutOfRange

    // Sealing and envelopes
    case ciphertextTooLong
    case noRecipientKey
    case noDepositKey
    case envelopeTooLarge(Int)
    case envelopeNotUnderstood
    case approvalExpired
    case cardRefNotUnderstood
    case cardRefTooLong
    case signingKeyUnavailable(SecretSigningKeyState)
    /// The delete statement the computer drew up doesn't name the secret the
    /// person chose, so it is not signed.
    case deleteStatementMismatch
    /// Which id was not a ULID. Only an id the phone minted can be a local
    /// fault; a request id from a reply is hashed, never sent back as an id.
    package enum IDField: String, Equatable, Sendable {
        case depositID = "deposit_id"
        case grantID = "grant_id"
    }
}

/// Why a signature could not be produced. Separate from the fault vocabulary so
/// a caller can offer the right repair: a simulator needs a device, a locked key
/// needs an unlock, and a cancelled prompt needs nothing but consent.
package enum SecretSigningKeyState: Equatable, Sendable {
    case unavailableOnSimulator
    /// The device has no usable Secure Enclave, such as one whose biometric
    /// hardware is broken.
    case sealedStorageUnavailable
    case notCreatedYet
    case corruptStoredKey
    case keychain(OSStatus)
    /// The person declined or the system refused the Face ID prompt.
    case authenticationRefused
    /// This phone's own fingerprint, which a signed approval names, couldn't
    /// be read from its transport key.
    case fingerprintUnavailable
}
