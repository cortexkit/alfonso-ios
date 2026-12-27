import Foundation

/// The request bodies of the seven phone operations, each keyed exactly.
///
/// Claustrum matches a request's keys as a set: a missing key and an extra one
/// are the same content-free `invalid_params`, and this app's usual identity
/// fields would be extras. So each body is built here, once, from the values it
/// needs, and a test compares the key set of every one against the contract.
///
/// Binary fields travel as strict unpadded base64url, and keys as lowercase hex.
enum SecretRequest {
    /// `secret.phone_keys_register {deposit_pub, approval_pub}`: 64 lowercase
    /// hex characters for the X25519 deposit key, 130 for the uncompressed
    /// SEC1 P-256 approval key. Registration is create-only per pairing, so this
    /// is sent once per pairing and a repeat answers `already_stored`.
    static func phoneKeysRegister(depositPublicKey: Data, approvalPublicKey: Data) -> [String: String] {
        [
            "deposit_pub": Hex.lowercase(depositPublicKey),
            "approval_pub": Hex.lowercase(approvalPublicKey),
        ]
    }

    /// `secret.deposit_keys {}`. The only phone operation that needs no pairing
    /// lookup, and the body is empty rather than absent.
    static var depositKeys: [String: String] { [:] }

    /// `secret.list {}`.
    static var list: [String: String] { [:] }

    /// `secret.home {}`. Empty like the other reads: the vault works out which
    /// computer it is from its own settings.
    static var home: [String: String] { [:] }

    /// An API key's `secret.deposit`. `path_prefix` is present only when there
    /// is a prefix: the vault distinguishes an absent key from an empty one, and
    /// an empty prefix is not the same request as no prefix.
    static func depositAPIKey(
        depositID: String, memberID: String, name: String, scope: SecretScope, sealed: SealedDeposit
    ) throws(SecretFault) -> [String: String] {
        // An extended scope (several host rules, or a wildcard) goes through
        // SecretExtendedDepositRequest: this builder sends only the legacy
        // host, prefix and location keys, so it would drop the rules.
        guard !scope.isExtended else { throw .hostEntriesInvalid }
        var body = [
            "deposit_id": depositID,
            "member_id": memberID,
            "name": name,
            "kind": SecretModule.Kind.agentAPIKey.rawValue,
            "enc_b64url": Base64URL.encode(sealed.enc),
            "ciphertext_b64url": Base64URL.encode(sealed.ciphertext),
        ]
        // `requestKeys` carries exactly host, location and, when set, path_prefix.
        body.merge(scope.requestKeys) { _, new in new }
        return body
    }

    /// A site login's `secret.deposit`: no host, path prefix or location key at
    /// all, because the vault refuses an extra key as readily as it refuses a
    /// missing one.
    static func depositSiteLogin(
        depositID: String, memberID: String, name: String, origin: String, sealed: SealedDeposit
    ) -> [String: String] {
        [
            "deposit_id": depositID,
            "member_id": memberID,
            "name": name,
            "kind": SecretModule.Kind.siteLogin.rawValue,
            "origin": origin,
            "enc_b64url": Base64URL.encode(sealed.enc),
            "ciphertext_b64url": Base64URL.encode(sealed.ciphertext),
        ]
    }

    /// `secret.approve {envelope_b64url, signature_b64url, card_ref?}`.
    static func approve(envelope: Data, signature: Data, cardRef: String?) -> [String: String] {
        var body = [
            "envelope_b64url": Base64URL.encode(envelope),
            "signature_b64url": Base64URL.encode(signature),
        ]
        if let cardRef { body["card_ref"] = cardRef }
        return body
    }

    /// `secret.approve {envelope_b64url, signature_b64url, digests}`: an
    /// envelope approved together with a card's records. The signature is over
    /// the list these digests make, and the envelope's own digest is one of them.
    static func approve(envelope: Data, signature: Data, list: SignatureList) -> [String: any Sendable] {
        [
            "envelope_b64url": Base64URL.encode(envelope),
            "signature_b64url": Base64URL.encode(signature),
            "digests": list.digests,
        ]
    }

    /// The signed delete, `secret.delete {envelope_b64url, signature_b64url}`.
    static func deleteCommit(envelope: Data, signature: Data) -> [String: String] {
        [
            "envelope_b64url": Base64URL.encode(envelope),
            "signature_b64url": Base64URL.encode(signature),
        ]
    }

    /// The name-only delete, `secret.delete {name}`, which asks the computer to
    /// draw up a delete statement for the person to approve.
    ///
    /// The contract names this shape (`Preflight for later mutations`), and the
    /// vault accepts either shape for `secret.delete`: a body with `name` is a
    /// request, a body with the envelope and signature is the commit.
    static func deleteRequest(name: String) -> [String: String] {
        ["name": name]
    }

    /// `secret.delete {name, computer, items}`, which asks for the statement
    /// that deletes a password saved on another computer. It goes to the vault
    /// that listed the password. Without `computer` and `items` the same vault
    /// would delete its own secret of that name.
    static func deleteRequest(_ password: SecretPasswordElsewhere) -> [String: any Sendable] {
        let items: [[String: any Sendable]] = password.items.map { ["item_id": $0.itemID, "version": Int($0.version)] }
        return ["name": password.name, "computer": password.memberID, "items": items]
    }

    /// `secret.revoke_grant {grant_id}`. Unsigned — the phone's attested route
    /// is the authorisation — but the grant id is still a canonical ULID.
    static func revokeGrant(grantID: String) -> [String: String] {
        ["grant_id": grantID]
    }
}

/// Lowercase hex, the only spelling the register body accepts.
enum Hex {
    static func lowercase(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// The bytes `text` spells, or nil unless it is exactly `length` lowercase
    /// hex characters. Stricter than the app's `HexEncoding.decode`, which trims
    /// and lowercases and lets a sign through.
    static func data(_ text: String, length: Int) -> Data? {
        let digits = Array(text.utf8)
        guard digits.count == length,
              digits.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) })
        else { return nil }
        var data = Data(capacity: length / 2)
        var index = 0
        while index < digits.count {
            guard let high = nibble(digits[index]), let low = nibble(digits[index + 1]) else {
                return nil
            }
            data.append(high << 4 | low)
            index += 2
        }
        return data
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}

/// Strict unpadded base64url, which is what every binary field on this channel
/// is: a padded or standard-alphabet value is refused by the vault, so encoding
/// here can never produce one.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The bytes `text` spells, or nil when it is not strict unpadded base64url
    /// whose trailing bits are zero. A value with nonzero trailing bits has more
    /// than one spelling, which is why the vault refuses it too.
    static func decode(_ text: String) -> Data? {
        guard !text.contains("="), !text.contains("+"), !text.contains("/") else { return nil }
        let digits = Array(text.utf8)
        var values = [UInt8]()
        values.reserveCapacity(digits.count)
        for digit in digits {
            switch digit {
            case 0x41...0x5a: values.append(digit - 0x41)
            case 0x61...0x7a: values.append(digit - 0x61 + 26)
            case 0x30...0x39: values.append(digit - 0x30 + 52)
            case UInt8(ascii: "-"): values.append(62)
            case UInt8(ascii: "_"): values.append(63)
            default: return nil
            }
        }
        guard values.count % 4 != 1 else { return nil }
        var out = Data(capacity: values.count * 3 / 4)
        var acc: UInt32 = 0
        var bits = 0
        for value in values {
            acc = (acc << 6) | UInt32(value)
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((acc >> UInt32(bits)) & 0xff))
                acc &= UInt32((1 << bits) - 1)
            }
        }
        // Trailing bits that are not zero would let one byte string be spelled
        // two ways, so a value carrying them is not accepted.
        guard acc == 0 else { return nil }
        return out
    }
}
