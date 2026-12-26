import Foundation

/// Prefrontal's two push sender key operations over the raw management seam.
///
/// Both are served to the phone over the paired computer's own pinned session,
/// and prefrontal identifies the phone by that session's attested route, never by a
/// field in the body. Each body therefore goes out exactly as built here
/// (`FedManagementClient.identityFreeOperations`).
///
/// Kept apart from `PushSenderKeys.swift`, which the notification extension
/// compiles too and which must not depend on the management client.
extension ManagementClient {
    /// Every key this computer's prefrontal may seal pushes with, from
    /// `push.sender_keys`. Decoded strictly: one malformed key refuses the
    /// whole reply (`PushSenderKeyWire.keys(from:)`). While the computer's
    /// vault can't be read, prefrontal refuses with `sender_keys_unavailable`
    /// rather than answering an empty list.
    func pushSenderKeys() async throws -> PushSenderKeyListing {
        let data = try await call(method: FedOperation.pushSenderKeys.rawValue, params: [:])
        return PushSenderKeyListing(
            keys: try PushSenderKeyWire.keys(from: data), ackMembers: PushSenderKeyWire.ackMembers(from: data))
    }

    /// States the whole set of key ids the phone holds for this computer with
    /// `push.sender_key_ack`, and returns the key id prefrontal will seal this
    /// phone's pushes with. The set replaces whatever the phone acknowledged
    /// before, and prefrontal commits it before replying. A key id prefrontal doesn't
    /// serve is refused with `unknown_sender_key` and nothing changes.
    ///
    /// `sealKey` is the phone's own public sealing key as 64 lowercase hex, for
    /// a computer whose listing asks for it. The computer then seals to that key
    /// and no longer to the one the account's service names.
    ///
    /// `secretIDs` names the secret the phone holds for each key that has one, by
    /// key id. The computer then seals with that secret, too.
    func acknowledgePushSenderKeys(
        _ keyIDs: [String], sealKey: String? = nil, secretIDs: [String: String] = [:]
    ) async throws -> String {
        var params: [String: any Sendable] = ["keyIds": keyIDs]
        if let sealKey { params[PushSenderKeyWire.sealKeyMember] = sealKey }
        if !secretIDs.isEmpty { params[PushSenderKeyWire.secretIDsMember] = secretIDs }
        let data = try await callRetryingStoreBusy(method: FedOperation.pushSenderKeyAck.rawValue, params: params)
        return try PushSenderKeyWire.sealWith(from: data)
    }

    /// The secrets that the computer's vault shares with this phone, by the id of
    /// the sender key each belongs to, from `push.secrets_read`. Nil if they may
    /// not be asked for or aren't served: they go only over a quantum-safe
    /// connection, because somebody who recorded another one could read them
    /// there later, and with them every alert they protect.
    func pushSecrets() async throws -> [Data: PushSecret]? {
        guard await hasQuantumSafeLink(), await isOperationAvailable(FedOperation.pushSecretsRead.rawValue) else { return nil }
        return try PushSecretWire.secrets(from: await call(method: FedOperation.pushSecretsRead.rawValue, params: [:]))
    }
}

/// Reads the vault's reply with this phone's secrets. Its errors never say what
/// stood in the reply.
enum PushSecretWire {
    /// A secret's 32 bytes in base64url without padding.
    static let textLength = 43

    /// Decodes `{secrets: [{keyId, psk}]}`. A malformed entry refuses the whole
    /// reply, as in the listing of the sender keys. A sender key that has no
    /// secret has no entry.
    static func secrets(from data: Data) throws -> [Data: PushSecret] {
        let method = FedOperation.pushSecretsRead.rawValue
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["secrets"] as? [Any]
        else { throw ManagementCallError(message: "\(method): reply has no secrets list") }
        var secrets: [Data: PushSecret] = [:]
        for entry in entries {
            guard let entry = entry as? [String: Any],
                  let keyID = (entry["keyId"] as? String)
                      .flatMap({ PushSenderKeyWire.lowercaseHex($0, length: PushSenderKeyWire.keyIDHexLength) }),
                  let secret = (entry["psk"] as? String).flatMap(secret(from:)),
                  secrets.updateValue(secret, forKey: keyID) == nil
            else { throw ManagementCallError(message: "\(method): a secret can't be read") }
        }
        return secrets
    }

    /// Only the one spelling a vault writes counts, so another text can't stand
    /// for the same bytes.
    private static func secret(from text: String) -> PushSecret? {
        guard text.utf8.count == textLength, let bytes = WanMaterial.dataFromBase64URL(text),
              WanMaterial.base64URL(bytes) == text else { return nil }
        return PushSecret(bytes: bytes)
    }
}

/// What `push.sender_keys` answers.
struct PushSenderKeyListing: Equatable, Sendable {
    let keys: [PushSenderKey]
    /// What this computer accepts in an acknowledgement beside `keyIds`. It
    /// refuses members it doesn't know, so only these may be sent.
    let ackMembers: Set<String>
}

/// Reads the replies of prefrontal's push sender key operations.
enum PushSenderKeyWire {
    /// `push.sender_keys` refuses with this while the vault holding the
    /// computer's sender keys can't be read. The phone keeps what it stored.
    static let unavailableCode = "sender_keys_unavailable"
    /// `push.sender_key_ack` refuses with this when the acknowledgement names
    /// a key id prefrontal doesn't serve now; nothing was recorded.
    static let unknownKeyCode = "unknown_sender_key"

    /// The member of an acknowledgement that names the phone's sealing key.
    static let sealKeyMember = "sealKey"
    /// The member that names the secrets the phone holds.
    static let secretIDsMember = "secretIds"

    /// Hex lengths on the wire: an 8-byte key id and a 32-byte public key.
    static let keyIDHexLength = 16
    static let publicKeyHexLength = 64

    /// Decodes `{keys: [{keyId, publicKey, state}]}`.
    ///
    /// Every key id must be exactly 16 lowercase hex characters and every
    /// public key exactly 64; anything else refuses the whole reply, so the
    /// phone never stores part of a listing it couldn't fully read. The state
    /// is kept as sent, including one this build doesn't know. Whether each
    /// key id is the digest of its public key is the store's check
    /// (`PushSenderKeyStore.replaceKeys`).
    static func keys(from data: Data) throws -> [PushSenderKey] {
        let method = FedOperation.pushSenderKeys.rawValue
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["keys"] as? [Any]
        else { throw ManagementCallError(message: "\(method): reply has no keys list") }
        return try entries.enumerated().map { index, value in
            guard let entry = value as? [String: Any],
                  let keyIDHex = entry["keyId"] as? String,
                  let publicKeyHex = entry["publicKey"] as? String,
                  let state = entry["state"] as? String
            else { throw ManagementCallError(message: "\(method): key \(index) is incomplete") }
            guard let keyID = lowercaseHex(keyIDHex, length: keyIDHexLength),
                  let publicKey = lowercaseHex(publicKeyHex, length: publicKeyHexLength)
            else { throw ManagementCallError(message: "\(method): key \(index) is not well-formed hex") }
            return PushSenderKey(keyID: keyID, publicKey: publicKey, state: PushSenderKey.State(rawValue: state))
        }
    }

    /// The listing's `ack_members`, which `FedManagementClient` hands on as
    /// `ackMembers`. An older computer has none. A malformed value counts as
    /// none too, and the keys beside it are still read.
    static func ackMembers(from data: Data) -> Set<String> {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return Set(root?["ackMembers"] as? [String] ?? [])
    }

    /// Decodes `{sealWith: keyId}`.
    static func sealWith(from data: Data) throws -> String {
        let method = FedOperation.pushSenderKeyAck.rawValue
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let keyID = root["sealWith"] as? String,
              lowercaseHex(keyID, length: keyIDHexLength) != nil
        else { throw ManagementCallError(message: "\(method): reply names no key id to seal with") }
        return keyID
    }

    /// The bytes `text` spells when it is exactly `length` lowercase hex
    /// characters, and nil otherwise. Stricter than `HexEncoding.decode`,
    /// which trims and lowercases what it is given and lets a sign through.
    static func lowercaseHex(_ text: String, length: Int) -> Data? {
        let digits = Array(text.utf8)
        guard digits.count == length,
              digits.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) })
        else { return nil }
        return HexEncoding.decode(text)
    }
}
