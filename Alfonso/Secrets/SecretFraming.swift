import CryptoKit
import Foundation
import Security

/// The deposit's field framing.
///
/// Every field the vault frames (the AAD, the plaintext, and the deposit digest)
/// is written as its own u64 little-endian length followed by its bytes, with no
/// separators. The length is what makes an empty optional field
/// distinguishable from a missing one, and what stops a field's content from
/// running into its neighbour's. The framing is also what the vault checks: it
/// rebuilds the AAD from the request's fields and refuses the deposit when the
/// AAD derived this way does not open the ciphertext.
///
/// Kept apart from the sealing code so a test can build the vector sample's
/// bytes without a key.
enum SecretFraming {
    /// The bytes `field` contributes: its length, then itself.
    static func field(_ field: Data) -> Data {
        var out = Data(capacity: 8 + field.count)
        withUnsafeBytes(of: UInt64(field.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(field)
        return out
    }

    static func field(_ text: String) -> Data {
        field(Data(text.utf8))
    }

    /// The bytes of every field, in order.
    static func fields(_ fields: [Data]) -> Data {
        var out = Data()
        for item in fields { out.append(field(item)) }
        return out
    }

    /// The bytes of every text field, in order.
    static func fields(_ texts: [String]) -> Data {
        fields(texts.map { Data($0.utf8) })
    }

    /// A deposit's associated data, which binds the ciphertext to who sent it,
    /// who it is for and what it is: tag, deposit id, member id, name, kind,
    /// then the scope's own fields (host, path prefix or empty, location for an
    /// API key; origin for a site login).
    static func depositAAD(
        depositID: String, memberID: String, name: String, scope: SecretScope
    ) -> Data {
        fields(
            [Data((scope.isExtended ? "ck-secret-deposit-aad/v2" : SecretModule.depositAADTag).utf8),
             Data(depositID.utf8), Data(memberID.utf8),
             Data(name.utf8), Data(scope.kind.rawValue.utf8)]
                + scope.aadFields)
    }

    /// A deposit's plaintext: the tag, then the material and nothing else.
    ///
    /// The material's framed copies are zeroed once they are written, and the
    /// result is written into a buffer sized for it in advance, so growing it
    /// never leaves an earlier copy of the secret in freed memory. The
    /// returned bytes are the caller's to zero once sealed.
    static func depositPlaintext(_ material: SecretMaterial) -> Data {
        let tag = Data(SecretModule.depositPlaintextTag.utf8)
        var parts = material.framedFields
        defer {
            for index in parts.indices { parts[index].resetBytes(in: 0..<parts[index].count) }
        }
        var out = Data(capacity: parts.reduce(8 + tag.count) { $0 + 8 + $1.count })
        append(field: tag, to: &out)
        for part in parts { append(field: part, to: &out) }
        return out
    }

    /// Writes field bytes into the buffer that will be sealed and cleared, without first copying them into separate values.
    static func depositPlaintext(fields: [UnsafeRawBufferPointer]) -> Data {
        let tag = Data(SecretModule.depositPlaintextTag.utf8)
        var out = Data(capacity: fields.reduce(8 + tag.count) { $0 + 8 + $1.count })
        append(field: tag, to: &out)
        for field in fields {
            withUnsafeBytes(of: UInt64(field.count).littleEndian) { out.append(contentsOf: $0) }
            out.append(contentsOf: field)
        }
        return out
    }

    /// Writes `field`'s length, then `field`, onto the end of `out`.
    private static func append(field: Data, to out: inout Data) {
        withUnsafeBytes(of: UInt64(field.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(field)
    }

    /// Reads back the plaintext `depositPlaintext` wrote: the tag, then the
    /// material for `kind`, with nothing left over.
    ///
    /// The phone only ever writes this framing, so the decoder exists for tests
    /// and for a future "show what was deposited" screen; it refuses anything the
    /// writer could not have produced rather than reading a partial value.
    static func decodeDepositPlaintext(kind: String, bytes: Data) -> SecretMaterial? {
        var rest = bytes
        func next() -> Data? {
            guard rest.count >= 8 else { return nil }
            let length = Int(rest.prefix(8).reversed().reduce(0) { $0 << 8 | Int($1) })
            rest = rest.dropFirst(8)
            guard rest.count >= length else { return nil }
            let field = Data(rest.prefix(length))
            rest = rest.dropFirst(length)
            return field
        }
        guard let tag = next(), String(decoding: tag, as: UTF8.self) == SecretModule.depositPlaintextTag else {
            return nil
        }
        let material: SecretMaterial?
        switch kind {
        case SecretModule.Kind.localProgram.rawValue:
            guard let value = next(), let text = String(data: value, encoding: .utf8) else { return nil }
            material = .sudoPassword(text)
        case SecretModule.Kind.agentAPIKey.rawValue:
            guard let key = next(), let text = String(data: key, encoding: .utf8) else { return nil }
            material = .apiKey(text)
        case SecretModule.Kind.siteLogin.rawValue:
            guard let username = next(), let password = next(), let uri = next(),
                  let usernameText = String(data: username, encoding: .utf8),
                  let passwordText = String(data: password, encoding: .utf8),
                  let uriText = String(data: uri, encoding: .utf8)
            else { return nil }
            material = .siteLogin(
                username: usernameText, password: passwordText,
                otpauth: uriText.isEmpty ? nil : uriText)
        default:
            return nil
        }
        return rest.isEmpty ? material : nil
    }

    /// The deposit digest the vault records with its tombstone: SHA-256 over the
    /// deposit id, `enc`, the ciphertext and the AAD, each framed, with no tag.
    static func depositDigest(depositID: String, enc: Data, ciphertext: Data, aad: Data) -> Data {
        Data(SHA256.hash(data: fields([Data(depositID.utf8), enc, ciphertext, aad])))
    }
}

/// A canonical 26-character Crockford base32 ULID: the text the vault accepts
/// for deposit ids, request ids and grant ids.
///
/// The first character is at most `7` because the 128-bit value's top three
/// bits are unused; the remaining 25 characters carry the rest, five bits each.
/// A value outside that range would spell a string the vault's own grammar check
/// refuses, so minting one here only ever produces a usable id.
enum CrockfordULID {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// Characters of the Crockford alphabet by code point, so membership is a
    /// lookup rather than a scan. Lowercase letters and the letters Crockford
    /// excludes (`I`, `L`, `O`, `U`) are absent, which is what makes this the
    /// canonical spelling and not merely a readable one.
    private static let codePoints: [Character?] = (0..<128).map { code in
        guard let scalar = Unicode.Scalar(UInt32(code)) else { return nil }
        return alphabet.first(where: { $0 == Character(scalar) })
    }

    /// Whether `text` is a canonical ULID by the vault's grammar: 26 characters
    /// of the Crockford alphabet, the first at most `7`.
    static func isCanonical(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard scalars.count == 26,
              let first = scalars.first, first.value <= UInt32(UInt8(ascii: "7"))
        else { return false }
        return scalars.allSatisfy { scalar in
            scalar.value < 0x80 && codePoints[Int(scalar.value)] != nil
        }
    }

    /// The characters of a 16-byte value, most significant bit first, one
    /// character per (3 then 5)-bit group.
    static func text(_ bytes: [UInt8]) -> String {
        var characters = String()
        characters.reserveCapacity(26)
        var acc: UInt32 = 0
        var bits = 0
        var width = 3
        for byte in bytes {
            acc = (acc << 8) | UInt32(byte)
            bits += 8
            // Never take the whole accumulator forward: drop the bits already
            // spent, so 32 bits cannot overflow the next shift.
            while bits >= width {
                bits -= width
                characters.append(alphabet[Int((acc >> UInt32(bits)) & UInt32((1 << width) - 1))])
                acc &= UInt32((1 << bits) - 1)
                width = 5
            }
        }
        // 128 bits leave two bits over after the first group and the twenty-five
        // five-bit ones; they are the low bits of the last character.
        if bits > 0 {
            characters.append(alphabet[Int((acc << UInt32(5 - bits)) & 0x1f)])
        }
        return characters
    }

    /// A new ULID for `date`: the 48-bit millisecond timestamp, then `entropy`.
    ///
    /// `entropy` is the 80 low bits and must be at least 10 bytes. Production
    /// draws it from the system CSPRNG; a test passes fixed bytes to compare
    /// against a vector.
    static func make(date: Date, entropy: some DataProtocol) -> String {
        let millis = UInt64((date.timeIntervalSince1970 * 1000).rounded(.down)) & 0xffff_ffff_ffff
        var bytes = (0..<6).map { UInt8((millis >> UInt64(8 * (5 - $0))) & 0xff) }
        bytes.append(contentsOf: Array(entropy).prefix(10))
        return text(bytes)
    }

    /// A new ULID with entropy drawn from the system CSPRNG.
    static func makeNow(date: Date = Date()) -> String {
        make(date: date, entropy: SystemRandomBytes.bytes(10))
    }
}

/// Bytes from the system's cryptographic random source.
///
/// Deliberately not `Int.random`: that is a general-purpose generator whose
/// output is not promised to be unpredictable. A deposit id must not be
/// guessable, because the vault's tombstone uses it to make a repeated deposit
/// idempotent.
enum SystemRandomBytes {
    /// `count` bytes, or a crash-free empty result when the system refuses,
    /// which it does not in practice. Callers that need failure to be visible
    /// check the length.
    static func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        return status == errSecSuccess ? data : Data()
    }
}
