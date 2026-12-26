import Foundation

/// The vault's answer to `secret.phone_keys_register`.
///
/// Registration is create-only per pairing: the vault stores the two public keys
/// the first time and answers `already_stored` to every identical repeat, so
/// both answers mean the vault holds this phone's keys. Different keys for the
/// same pairing are the `phone_key_conflict` refusal, not an answer here.
///
/// The phone keeps no record of which pairings it registered with: it can't
/// read the computer's pairing id, and a new pairing is visible only as the
/// vault answering `phone_not_registered`. So `SecretVaultSession` registers
/// once per session and again whenever the vault says it must, and the
/// repeat costs one `already_stored`.
enum SecretRegistrationAnswer: String, Sendable {
    case stored
    case alreadyStored = "already_stored"
}
