import Foundation

/// The grammar and size rules the vault applies to a deposit, spelled once so
/// the phone refuses locally what the computer would refuse anyway.
///
/// Each function mirrors the vault's own validator field by field, so a value
/// that passes here is one the vault's validator accepts. That matters beyond
/// politeness: the deposit's AAD is built from these same fields, and a scope
/// the two sides disagree about is a ciphertext the vault cannot open.
enum SecretRules {
    /// A secret's name: ASCII letters, digits, `.`, `_` and `-`, starting with a
    /// letter or digit, at most 64 bytes.
    static func validateName(_ name: String) throws(SecretFault) {
        let bytes = Array(name.utf8)
        guard let first = bytes.first,
              isASCIIAlphanumeric(first),
              bytes.allSatisfy({ isASCIIAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") })
        else { throw .nameNotUnderstood }
        guard bytes.count <= SecretModule.maximumNameBytes else { throw .nameTooLong }
    }

    /// A computer's member id, `fed-computer:` followed by 32 lowercase hex
    /// characters.
    static func validateMemberID(_ memberID: String) throws(SecretFault) {
        let prefix = "fed-computer:"
        guard memberID.hasPrefix(prefix) else { throw .memberIDNotCanonical }
        let rest = memberID.dropFirst(prefix.count)
        guard rest.count == 32, rest.utf8.allSatisfy({ isLowercaseHex($0) }) else {
            throw .memberIDNotCanonical
        }
    }

    /// Whether `memberID` is shaped like a computer's member id, without a
    /// sentence for the case where it isn't: a field a reply carries is
    /// dropped when it fails this, never shown.
    static func isMemberID(_ memberID: String) -> Bool {
        let prefix = "fed-computer:"
        let rest = memberID.dropFirst(prefix.count)
        return memberID.hasPrefix(prefix) && rest.count == 32 && rest.utf8.allSatisfy(isLowercaseHex)
    }

    /// Whether `grantID` names a grant `secret.revoke_grant` accepts: a
    /// canonical ULID for a grant the vault keeps itself, or exactly 32
    /// lowercase hex characters for a grant a fleet vault keeps.
    static func isRevocableGrantID(_ grantID: String) -> Bool {
        CrockfordULID.isCanonical(grantID)
            || (grantID.utf8.count == 32 && grantID.utf8.allSatisfy(isLowercaseHex))
    }

    /// The host of an API key's rule to save: a host name, or an IP address in
    /// the vault's one spelling and outside the ranges it refuses.
    static func validateHost(_ host: String) throws(SecretFault) {
        if let address = SecretAddress(host) {
            guard address.text == host else { throw .hostAddressUnclear }
            guard address.canBeSaved else { throw .hostAddressRefused }
            return
        }
        guard !SecretAddress.isOnlyNumbers(host) else { throw .hostAddressUnclear }
        try validateHostName(host)
    }

    /// `*.` before a host name. An address has no names under it.
    static func validateWildcardHost(_ host: String) throws(SecretFault) {
        guard SecretHostGrammar.isWildcardHost(host), !SecretAddress.isOnlyNumbers(String(host.dropFirst(2)))
        else { throw .hostEntriesInvalid }
    }

    /// Checks `host` only when it's an address or is written like one. Several
    /// hosts are otherwise left to the vault, but an address refused there would
    /// have cost the person the key they typed.
    static func validateAddress(in host: String) throws(SecretFault) {
        let name = host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
        guard name.utf8.contains(UInt8(ascii: ":")) || SecretAddress.isOnlyNumbers(name) else { return }
        guard name == host else { throw .hostEntriesInvalid }
        try validateHost(host)
    }

    /// A host name: lowercase letters, digits and hyphens, dot-separated, no
    /// empty label, no leading or trailing hyphen, no trailing dot, and not an
    /// IP address, which only an API key's rule may name.
    static func validateHostName(_ host: String) throws(SecretFault) {
        guard !host.isEmpty, !host.hasSuffix("."), !isIPv4Literal(host) else { throw .hostNotUnderstood }
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            guard !label.isEmpty,
                  !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.utf8.allSatisfy({
                      ($0 >= 0x61 && $0 <= 0x7a) || ($0 >= 0x30 && $0 <= 0x39)
                          || $0 == UInt8(ascii: "-")
                  })
            else { throw .hostNotUnderstood }
        }
        guard host.utf8.count <= SecretModule.maximumHostBytes else { throw .hostTooLong }
    }

    /// A site's origin: `https://`, then a host name, with the default port
    /// `:443` tolerated and dropped. No path, no user information.
    ///
    /// Neither another port nor an IP address: a login belongs to a website.
    ///
    /// The vault stores what this returns, so the phone sends the same text the
    /// vault will have in its AAD: `https://` plus the host.
    static func canonicalOrigin(_ origin: String) throws(SecretFault) -> String {
        guard origin.hasPrefix("https://") else { throw .originNotUnderstood }
        var host = String(origin.dropFirst("https://".count))
        if host.hasSuffix(":443") { host = String(host.dropLast(4)) }
        // The host is checked first, as the vault does, so a malformed origin
        // reports the host's own rule rather than a general one. Only a host
        // that passes can have the characters a URL path or user info adds.
        try validateHostName(host)
        guard !SecretAddress.isOnlyNumbers(host), !host.contains("/"), !host.contains("?"), !host.contains("#"),
              !host.contains("@"), !host.contains(":")
        else { throw .originNotUnderstood }
        return "https://\(host)"
    }

    static func validateOrigin(_ origin: String) throws(SecretFault) {
        _ = try canonicalOrigin(origin)
    }

    /// A path prefix: starts with `/`, no `//`, no trailing `/`, only the
    /// characters URL paths use, percent escapes that decode to a visible
    /// character that is neither `/`, `.`, `%`, `\` nor `;`, and no `.` or `..`
    /// segment.
    static func validatePathPrefix(_ prefix: String) throws(SecretFault) {
        try validatePathPrefix(prefix, omittingEmptyParameterSubsequences: true)
    }

    fileprivate static func validatePathPrefix(
        _ prefix: String, omittingEmptyParameterSubsequences: Bool
    ) throws(SecretFault) {
        guard prefix.hasPrefix("/"), !prefix.contains("//") else { throw .pathPrefixNotUnderstood }
        // A trailing slash is refused before the per-byte scan, as the vault
        // does it, so the fault a caller sees is the one the path actually broke.
        guard !prefix.hasSuffix("/") else { throw .pathPrefixNotUnderstood }
        let bytes = Array(prefix.utf8)
        var decoded: [UInt8] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "%") {
                // A percent escape is three bytes: `%` and two hex digits.
                guard index + 2 < bytes.count,
                      let value = hexByte(bytes[index + 1], bytes[index + 2])
                else { throw .pathPrefixNotUnderstood }
                guard !"/%\\;.".utf8.contains(value), (0x21...0x7e).contains(value) else {
                    throw .pathPrefixNotUnderstood
                }
                decoded.append(value)
                index += 3
            } else {
                guard isPathByte(byte) else { throw .pathPrefixNotUnderstood }
                decoded.append(byte)
                index += 1
            }
        }
        for segment in decoded.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false) {
            let beforeParameters = segment.split(
                separator: UInt8(ascii: ";"), omittingEmptySubsequences: omittingEmptyParameterSubsequences
            ).first ?? []
            if beforeParameters == [UInt8(ascii: ".")] || beforeParameters == [UInt8(ascii: "."), UInt8(ascii: ".")] {
                throw .pathPrefixNotUnderstood
            }
        }
        guard prefix.utf8.count <= SecretModule.maximumPathPrefixBytes else {
            throw .pathPrefixTooLong
        }
    }

    /// A `otpauth://totp/...` URI: TOTP only (HOTP is refused), a base32 seed,
    /// SHA1/SHA256/SHA512, six or eight digits, and a period of 15–120 seconds.
    /// Each parameter may appear once, and nothing unknown may appear at all.
    static func validateOTPAuth(_ uri: String) throws(SecretFault) {
        // A URL parser is lenient about schemes it doesn't know: `not a url`
        // parses as a relative path with no scheme at all, so the scheme test is
        // what refuses it, not the parser.
        guard let components = URLComponents(string: uri) else { throw .otpauthNotUnderstood }
        guard let scheme = components.scheme, scheme.lowercased() == "otpauth" else {
            throw .otpauthNotUnderstood
        }
        guard components.host?.lowercased() == "totp" else { throw .otpauthNotTOTP }
        // The label before the `?` must be present (`otpauth://totp/acme:me`).
        guard components.path.count > 1 else { throw .otpauthNotUnderstood }
        guard components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil
        else { throw .otpauthNotUnderstood }

        var seen = Set<String>()
        var hasSecret = false
        for item in components.queryItems ?? [] {
            guard seen.insert(item.name).inserted else { throw .otpauthParameterRepeated }
            let value = item.value ?? ""
            switch item.name {
            case "secret":
                // Base32 without padding: A–Z and 2–7, with a length that can
                // spell whole bytes (padded lengths 0, 2, 4, 5 or 7 mod 8).
                var unpadded = value
                while unpadded.hasSuffix("=") { unpadded.removeLast() }
                guard !unpadded.isEmpty,
                      unpadded.utf8.allSatisfy({
                          ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x32 && $0 <= 0x37)
                      }),
                      [0, 2, 4, 5, 7].contains(unpadded.count % 8)
                else { throw .otpauthSecretMalformed }
                hasSecret = true
            case "algorithm":
                guard ["SHA1", "SHA256", "SHA512"].contains(value) else {
                    throw .otpauthAlgorithmUnsupported
                }
            case "digits":
                guard value == "6" || value == "8" else { throw .otpauthDigitsUnsupported }
            case "period":
                // Compared as UInt64: a huge period must be refused as out of
                // range, not converted to Int, which traps above Int.max.
                guard let period = UInt64(value),
                      period >= UInt64(SecretModule.totpPeriodRange.lowerBound),
                      period <= UInt64(SecretModule.totpPeriodRange.upperBound)
                else { throw .otpauthPeriodOutOfRange }
            case "issuer":
                break
            default:
                throw .otpauthParameterUnknown
            }
        }
        guard hasSecret else { throw .otpauthSecretMalformed }
    }

    /// A card reference, such as a flow-install card's id: 1–64 printable ASCII
    /// bytes.
    static func validateCardRef(_ cardRef: String) throws(SecretFault) {
        let bytes = Array(cardRef.utf8)
        guard !bytes.isEmpty else { throw .cardRefNotUnderstood }
        guard bytes.count <= SecretModule.maximumCardRefBytes else { throw .cardRefTooLong }
        guard bytes.allSatisfy({ (0x21...0x7e).contains($0) }) else {
            throw .cardRefNotUnderstood
        }
    }

    // MARK: Character classes

    static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5a) || (byte >= 0x61 && byte <= 0x7a)
    }

    static func isLowercaseHex(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
    }

    private static func isPathByte(_ byte: UInt8) -> Bool {
        isASCIIAlphanumeric(byte) || "-._~!$&'()*+,;=:@/%".utf8.contains(byte)
    }

    private static func hexByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: byte - 0x30
            case 0x41...0x46: byte - 0x41 + 10
            case 0x61...0x66: byte - 0x61 + 10
            default: nil
            }
        }
        guard let high = nibble(high), let low = nibble(low) else { return nil }
        return high << 4 | low
    }

    /// Whether `host` is four dot-separated decimal numbers, such as
    /// `192.0.2.1`.
    private static func isIPv4Literal(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4 else { return false }
        return labels.allSatisfy { label in
            // Leading zeros would let one address be written two ways.
            guard (1...3).contains(label.count),
                  label.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  label.count == 1 || label.first != "0",
                  let value = Int(label)
            else { return false }
            return value <= 255
        }
    }
}

/// The vault's stored-decode rules (`docs/wire-contract-v1.md`, “Extended
/// scopes” → “Input, emitted and stored shapes” and “Grammar, matching, limits
/// and refusal order”). Reading checks grammar and limits, not public suffixes
/// or whether a rule matches a destination.
enum SecretHostGrammar {
    /// A host name. One made only of numbers is read too: the vault keeps listing
    /// a key saved for `127.1` before it refused such names.
    static func isExactHost(_ host: String) -> Bool {
        (try? SecretRules.validateHostName(host)) != nil
    }

    /// An IP address in the vault's spelling, whatever its range: only the vault
    /// says which saved address it no longer uses (`address_refused`).
    static func isAddress(_ host: String) -> Bool { SecretAddress(host)?.text == host }

    static func isWildcardHost(_ host: String) -> Bool {
        let bytes = host.utf8
        guard bytes.starts(with: "*.".utf8), bytes.count <= SecretModule.maximumHostBytes else { return false }
        return isExactHost(String(decoding: bytes.dropFirst(2), as: UTF8.self))
    }

    static func isPathPrefix(_ prefix: String) -> Bool {
        // Empty means absent on the wire. A segment starting with `;` has
        // an empty part before its first parameter; keep it for the dot check.
        prefix.isEmpty || (try? SecretRules.validatePathPrefix(prefix, omittingEmptyParameterSubsequences: false)) != nil
    }

    /// The same rule the deposit form applies to an origin: `https://`, an
    /// exact host, and optionally `:443`. The stored spelling is kept as sent.
    static func isLoginOrigin(_ origin: String) -> Bool {
        (try? SecretRules.validateOrigin(origin)) != nil
    }
}
