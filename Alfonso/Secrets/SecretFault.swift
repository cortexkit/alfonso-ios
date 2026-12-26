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
enum SecretFault: Error, Equatable, Sendable {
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
    enum IDField: String, Equatable, Sendable {
        case depositID = "deposit_id"
        case grantID = "grant_id"
    }
}

/// One sentence a screen can show for a local refusal. None of them quotes the
/// refused value, because the value is a secret or names one.
extension SecretFault {
    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        switch self {
        case .approvalExpired:
            "This request has expired. The Fonso has to ask again."
        case .nameNotUnderstood:
            "A secret's name must start with a letter or digit and use only letters, digits, dots, underscores and hyphens."
        case .nameTooLong:
            "A secret's name can be at most 64 characters long."
        case .memberIDNotCanonical:
            "\(computer ?? HiringWords.unnamedComputer)'s vault sent a member id this app doesn't recognise."
        case let .depositIDNotCanonicalULID(field):
            "The \(field.rawValue) isn't a valid id."
        case .grantIDNotCanonicalULID:
            "That grant id isn't valid."
        case .hostNotUnderstood:
            "The host must be a plain lowercase host name, such as api.example.com."
        case .hostAddressUnclear:
            "Write an IP address in full and without leading zeros, such as 192.0.2.10."
        case .hostAddressRefused:
            "A key can't be sent to this IP address. Use another address or a host name."
        case .portNotUnderstood:
            "A port is a number from 1 to 65535."
        case .hostEntriesInvalid:
            "Up to 8 different hosts. A wildcard is *. followed by a domain, such as *.example.com."
        case .siteEntriesInvalid:
            "Up to 4 different sites. Wildcards aren't allowed."
        case .hostTooLong:
            "The host is too long."
        case .originNotUnderstood:
            "A site's origin must be https:// followed by its host name, such as https://example.com."
        case .pathPrefixNotUnderstood:
            "A path prefix must start with /, must not end with /, and can't contain . or .. segments."
        case .pathPrefixTooLong:
            "The path prefix is too long."
        case .locationNotUnderstood, .locationMalformed:
            "Choose where the computer should put the key: the Authorization header, a named header, a query parameter, or a place in a JSON body."
        case .headerNameNotAToken:
            "A header name can use only letters, digits and the punctuation HTTP allows in a name."
        case .basicUserEmpty:
            "Enter the sign-in user."
        case .basicUserMalformed:
            "Use only letters, numbers and . _ @ + - in the user."
        case .basicUserTooLong:
            "The user can be at most 128 characters."
        case .headerNameRefused:
            "The key can't go in the Host, Cookie, Content-Length or Authorization header. The vault refuses those names."
        case .headerNameTooLong:
            "A header name can be at most 64 characters long."
        case .queryNameMalformed:
            "A query parameter name can use only letters, digits, dots, underscores and hyphens."
        case .queryNameTooLong:
            "A query parameter name can be at most 64 characters long."
        case .jsonPointerMalformed:
            "A JSON pointer must start with /, use printable characters, and write ~ as ~0 and / as ~1."
        case .jsonPointerTooLong:
            "A JSON pointer can be at most 256 characters long."
        case .apiKeyEmpty:
            "The key is empty."
        case .apiKeyTooLong:
            "A key can be at most 8,192 bytes long."
        case .usernameTooLong:
            "A username can be at most 256 bytes long."
        case .passwordTooLong:
            "A password can be at most 1,024 bytes long."
        case .sudoPasswordEmpty:
            "Enter the sudo password."
        case .sudoPasswordInvalid:
            "This password has characters sudo can't use."
        case .otpauthNotUnderstood:
            "The one-time password link couldn't be read as a URL."
        case .otpauthNotTOTP:
            "Only TOTP one-time password links are supported, not counter-based (HOTP) ones."
        case .otpauthParameterRepeated:
            "The one-time password link names the same setting twice."
        case .otpauthParameterUnknown:
            "The one-time password link has a setting this app doesn't know."
        case .otpauthSecretMalformed:
            "The one-time password link's seed isn't valid base32."
        case .otpauthAlgorithmUnsupported:
            "Only SHA1, SHA256 and SHA512 one-time passwords are supported."
        case .otpauthDigitsUnsupported:
            "A one-time password can have 6 or 8 digits."
        case .otpauthPeriodOutOfRange:
            "A one-time password's period must be between 15 and 120 seconds."
        case .ciphertextTooLong:
            "This secret is too large to deposit (16 KB at most)."
        case .noRecipientKey:
            "\(computer ?? HiringWords.unnamedComputer)'s vault published no deposit key to seal to."
        case .noDepositKey:
            "This device has no deposit key yet, so nothing can be sealed."
        case .envelopeTooLarge:
            "An approval covers at most 16 requests."
        case .envelopeNotUnderstood:
            "This approval can't be signed, because its request ids or statement hashes are malformed."
        case .cardRefNotUnderstood, .cardRefTooLong:
            "This card can't be named to the computer."
        case let .signingKeyUnavailable(state):
            state.sentence
        case .deleteStatementMismatch:
            "The computer's delete request doesn't match this secret, so nothing was deleted."
        }
    }
}

/// Why a signature could not be produced. Separate from the fault vocabulary so
/// a caller can offer the right repair: a simulator needs a device, a locked key
/// needs an unlock, and a cancelled prompt needs nothing but consent.
enum SecretSigningKeyState: Equatable, Sendable {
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

    var sentence: String {
        switch self {
        case .unavailableOnSimulator:
            "Secrets need this phone's secure key storage. The simulator doesn't have it."
        case .sealedStorageUnavailable:
            "This phone can't keep a key in its secure key storage, so it can't store or approve secrets."
        case .notCreatedYet:
            "This phone has no approval key yet. Open Secrets again to make one."
        case .corruptStoredKey:
            "This phone's secret keys can't be read. It can't store or approve secrets until it's paired again."
        case .keychain:
            "This phone's secret keys couldn't be read. Unlock the phone and try again."
        case .authenticationRefused:
            "Nothing changed. \(VerificationWords.incomplete)"
        case .fingerprintUnavailable:
            "This phone couldn't read its own pairing key, so nothing was signed. Try again."
        }
    }
}
