# Security

## Reporting a vulnerability

Report it privately through GitHub: open the repository's **Security** tab and choose **Report a vulnerability** (<https://github.com/cortexkit/alfonso-ios/security/advisories/new>). Do not open a public issue, pull request or discussion for a suspected vulnerability.

Include the app build (version and build number) or commit, the iOS version and device, reproduction steps and the expected impact. Remove device tokens, keys, push payloads and private conversation content from logs and screenshots. Please do not test against someone else's computer, devices or account.

## Threat model

Fonsos run on paired computers, not on the phone. The app holds credentials that let the phone act for its owner. It also caches conversations and questions from the owner's Fonsos.

### What crosses the network

Every management call travels inside a Noise IK session to one paired computer, authenticated against that computer's pinned static public key. The CortexKit rendezvous and relay services carry ciphertext only. They can see which devices talk, when, and how much; they cannot read or alter a call, and a relay that misbehaves can only make the handshake fail. Calls to the account and rendezvous HTTP APIs (enrollment, token renewal, push route registration) use TLS. Enrollment proves possession of the device's keys, and the app trusts the account's signed device record only after verifying it against a pinned account signing key. See [Transport](docs/transport.md) and [Enrollment, pairing and push](docs/push-and-enrollment.md).

The paired computer's static key is the trust root for every call. The phone learns it when a computer is added: from a QR code that the computer shows, which the phone reads inside the app and checks against the account's signed device list, or by comparing codes on the phone and on a computer that confirms the pairing. Both sides confirm before either trusts the other. There is no field for typing in a key. See [Pairing](docs/push-and-enrollment.md#pairing).

### Approvals

Some requests let a Fonso use a secret, change a setting or run a command outside its sandbox. The phone shows what the request allows and signs a yes with a key in the Secure Enclave whose use asks for Face ID or the passcode; the computer checks that signature. A person can let a tap be enough for everyday permissions. A second Secure Enclave key signs those, and the computer refuses that key for everything else. A request that the app can't read completely can only be declined on the phone.

### Push notifications

A push payload is sealed with HPKE to this device's push key, so APNs and the relay see only its size and timing. No record id travels in the clear. The phone opens only payloads that prove which of the paired computers sealed them (versions 2 and 3; version 1, which proved no sender, is refused). Version 3 also needs a secret that only the phone and the computer's vault hold, so a payload recorded today stays closed to somebody who breaks the key exchange later. The visible text that arrives outside the seal is a placeholder; the notification extension replaces it with text from inside. Nothing is answered from a payload alone: a tap loads the real record from the paired computer. See the [push payload contract](docs/push-payload-contract.md).

### What is stored on the device

- **Keys and tokens.** All are Keychain items that never sync to another device, in one of three access groups:
  - *The app's default group*, which the share extension also holds: the device's X25519 static key, which the share extension needs to prove the phone's identity in its share sessions, and its Ed25519 companion. Both are stored through the SDK's Keychain store with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
  - *A group shared with the notification extension*, which needs the push sealing keys and the paired computers' push sender keys to open payloads.
  - *An app-only group* that neither extension holds (`AppPrivateKeychain`): the keys that sign settings-change, device and vault approvals (Secure Enclave key references whose use asks for Face ID or the passcode), the vault deposit key (the phone's HPKE Auth sender key for deposits sealed to a computer's vault: it opens nothing, but anyone holding it could send deposits as this phone), the device token and a pending enrollment token, and the App Attest key references. The device token is a bearer credential for the account and rendezvous APIs until it expires or is revoked. The tokens and App Attest references use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so a background wake can use them; the keys use `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Earlier versions kept these items in the default group. At launch, once the phone is unlocked, the app moves each one after checking it (a Secure Enclave reference must open to its stored public key) and reading the moved copy back, then records that the move is done and never reads the default group for them again. A copy that fails its check is set aside in the app-only group and never used. A copy the share extension read before the move can't be withdrawn by it.
- **Settings.** The paired computers' keys and the account signing-key pin are public material kept in `UserDefaults`. Their integrity matters: changing them changes which computer and account the phone trusts.
- **Copies and drafts.** Conversations, boards, unsent messages and drafts, the connection's durable state and diagnostic logs are files in the app's container and in the container it shares with its extensions. They have iOS's data protection until the first unlock after a restart; the app adds no encryption of its own. Copies of conversations are left out of device backups and are deleted with the computer they came from. A phone that was removed from its account deletes everything that belongs to the account and returns to the sign-in page.

### Out of scope

The boundaries above assume the phone's operating system is intact. A jailbroken device, malware with access to the app's container or Keychain, or someone holding the unlocked phone can read the caches, use the device token and act as the owner. A compromised paired computer or daemon is trusted by design: the phone shows what that computer serves and sends the owner's answers to it. Removing a lost phone from the account, from another device, is the remedy for a lost phone. Enforcing that removal is the server's and the computers' job; the phone then deletes its copies when it next learns of it.
