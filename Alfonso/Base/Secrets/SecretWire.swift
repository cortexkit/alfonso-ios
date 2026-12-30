import CryptoKit
import Foundation

/// Where the computer's vault lives and what its agent-secrets phone channel
/// calls itself.
///
/// The vault registers as the subc module `claustrum`. Its own crate derives the
/// data directory, the keychain service, the single-writer lease and the admin
/// transcript from that name, so the operation names cannot be sent to the
/// executive module and expected to land: every one of the seven goes to
/// `claustrum` (`FedManagementClient.moduleOverrides`).
package enum SecretModule {
    /// The vault's module id.
    package static let moduleID = "claustrum"

    /// The seven operations of the phone channel, in the order the contract
    /// lists them. Kept as a list so a test can walk every operation without
    /// naming them one by one, and so the set can never quietly lose one.
    package static let phoneOperations: [FedOperation] = [
        .secretPhoneKeysRegister,
        .secretDepositKeys,
        .secretDeposit,
        .secretApprove,
        .secretList,
        .secretDelete,
        .secretRevokeGrant,
    ]

    /// The HPKE `info` string an agent-secrets deposit is sealed under.
    ///
    /// Not a preference: the vault fixes this literal in its own deposit code,
    /// so a phone that sealed under anything else would produce a ciphertext
    /// the vault cannot open.
    package static let depositInfo = Data("cortexkit/claustrum/secret-deposit/v1".utf8)

    /// The framing tags of the sealed deposit, each written as its own
    /// length-prefixed field at the head of the bytes it names.
    package static let depositAADTag = "ck-secret-deposit-aad/v1"
    package static let depositPlaintextTag = "ck-secret-deposit-plaintext/v1"

    /// What a vault provides that can delete a password saved on another
    /// computer (`secret.delete {name, computer, items}`).
    package static let deleteElsewhere = "secret-delete-elsewhere/v1"

    package static let editSavedKey = "secret-edit/v1"

    /// The version tag every approval envelope carries.
    package static let envelopeTag = "ck-secret-use-envelope/v1"

    /// The secret kinds the channel speaks, as the vault spells them.
    package enum Kind: String, Sendable {
        case agentAPIKey = "agent_api_key"
        case siteLogin = "site_login"
        case localProgram = "local_program"
    }

    // MARK: Limits
    //
    // Each is the vault's own number for something a request carries, so the
    // phone refuses locally what the computer would refuse anyway, with a
    // sentence that names the field instead of the computer's content-free
    // `invalid_params`.

    /// Names are 1–64 ASCII bytes of `[A-Za-z0-9][A-Za-z0-9._-]*`. Sixty-five
    /// bytes is a size refusal at the vault, not a grammar one, which is why
    /// the two are separate cases here.
    package static let maximumNameBytes = 64
    /// An API key's secret material.
    package static let maximumAPIKeyBytes = 8_192
    package static let minimumAPIKeyBytes = 16
    /// A site login's username.
    package static let maximumUsernameBytes = 256
    /// A site login's password.
    package static let maximumPasswordBytes = 1_024
    /// A host name, in bytes.
    package static let maximumHostBytes = 253
    /// An API key's path prefix, in bytes.
    package static let maximumPathPrefixBytes = 1_024
    /// A header, query or object-pointer location's value, in bytes. Each
    /// location kind has its own, but a request that overruns any of them is
    /// over the same bound.
    package static let maximumHeaderNameBytes = 64
    package static let maximumQueryNameBytes = 64
    package static let maximumJSONPointerBytes = 256
    /// The sealed ciphertext, which bounds the whole deposit.
    package static let maximumCiphertextBytes = 16_384
    /// A TOTP period the vault accepts, in seconds.
    package static let totpPeriodRange = 15...120
    /// A card reference (a flow-install approval's card), in bytes.
    package static let maximumCardRefBytes = 64
    /// Envelope items. An agent card or a delete carries exactly one; a
    /// flow-install card carries up to this many.
    package static let maximumEnvelopeItems = 16
    /// The synced versions one delete names. The vault refuses more.
    package static let maximumDeleteItems = 256

    /// Header names a location may never name, in any ASCII case. The vault
    /// refuses them because a secret must not overwrite the header that
    /// carries the request itself.
    package static let refusedHeaderNames: Set<String> = ["host", "cookie", "content-length", "authorization"]

    /// The durations an approval may grant. `none` is a delete's, and
    /// carries no grant at all.
    package enum Duration: String, Sendable, CaseIterable {
        case once
        case hour
        case session
        case permanent
        /// A delete's duration: nothing is granted.
        case none
        /// A flow install's duration: the grant lasts while that installed
        /// version of the flow does, until it is uninstalled or replaced. It
        /// has no expiry time, and is never offered to an agent.
        case version

        /// How long a grant of this duration lives from the moment the person
        /// approved it, or nil for the two that a timestamp does not bound.
        package var lifetimeMillis: Int64? {
            switch self {
            case .once: 600_000
            case .hour: 3_600_000
            case .session: 86_400_000
            case .permanent, .none, .version: nil
            }
        }

        /// The duration's place in the contract's offer order, which runs from
        /// the narrowest grant to the broadest: once, hour, session, permanent.
        /// Nil for `none` and `version`, which an agent's use statement never
        /// offers. A statement must
        /// list its durations in this order, and the card's default is the
        /// lowest rank offered, decided by this rank and never by where a
        /// duration sits in a list.
        package var safetyRank: Int? {
            switch self {
            case .once: 0
            case .hour: 1
            case .session: 2
            case .permanent: 3
            case .none, .version: nil
            }
        }

        /// The narrowest of `durations` by `safetyRank`, or nil when none of
        /// them can be offered for a use.
        package static func shortest(of durations: [Duration]) -> Duration? {
            durations
                .compactMap { duration in duration.safetyRank.map { (duration, $0) } }
                .min { $0.1 < $1.1 }?.0
        }
    }

    /// What an approval envelope decides.
    package enum Decision: String, Sendable {
        case allow
        case delete
    }
}
