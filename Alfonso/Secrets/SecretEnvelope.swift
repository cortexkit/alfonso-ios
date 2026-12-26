import Foundation

/// The canonical JSON envelope an approval or a delete is signed as.
///
/// The vault accepts an envelope only when its bytes are exactly what RFC 8785
/// (JCS) serialization produces for the fields it decodes, so this type does not
/// merely sort its keys: it writes them out. Every value is a string, an array of
/// two-string objects, or a nonnegative integer below 2^53, which is the domain
/// where JCS is plain JSON with sorted keys and no whitespace. A shape outside
/// that domain could not be kept canonical here by accident, so none is offered.
///
/// The field order below is the order the vault's vectors show, and a signature
/// is only valid for those bytes: they must never be reordered, reformatted or
/// re-serialized through a JSON encoder whose key order is not its contract.
struct SecretEnvelope: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let requestID: String
        /// 64 lowercase hex characters.
        let statementSHA256: String

        init(requestID: String, statementSHA256: String) {
            self.requestID = requestID
            self.statementSHA256 = statementSHA256
        }
    }

    let decision: SecretModule.Decision
    let duration: SecretModule.Duration
    let grantExpiresAtMillis: Int64
    let issuedAtMillis: Int64
    /// The fingerprint of the key that signs: this phone's own (the `<fp>` of
    /// its `fed-phone:<fp>` route) for a forwarded-mode vault, which compares
    /// it with the route, or the consent key's for a fleet-mode vault.
    let deviceFingerprint: String
    let items: [Item]

    /// Refuses an envelope the vault would refuse before it looked at a
    /// signature: no items, more than sixteen, an id that is not a canonical
    /// ULID, a hash that is not 64 lowercase hex, or two items naming one
    /// request. A malformed envelope must not be signed at all, so this is
    /// checked before any Face ID prompt.
    func validated() throws(SecretFault) {
        guard !items.isEmpty else { throw .envelopeNotUnderstood }
        guard items.count <= SecretModule.maximumEnvelopeItems else {
            throw .envelopeTooLarge(items.count)
        }
        for item in items {
            guard CrockfordULID.isCanonical(item.requestID) else {
                throw .envelopeNotUnderstood
            }
            guard item.statementSHA256.utf8.count == 64,
                  item.statementSHA256.utf8.allSatisfy(SecretRules.isLowercaseHex)
            else { throw .envelopeNotUnderstood }
        }
        guard Set(items.map(\.requestID)).count == items.count else { throw .envelopeNotUnderstood }
    }

    /// The envelope's canonical bytes.
    func canonicalBytes() throws(SecretFault) -> Data {
        try validated()
        var out = Data()
        func key(_ name: String) {
            out.append(0x2c)  // ,
            Self.appendString(name, to: &out)
            out.append(0x3a)  // :
        }
        out.append(0x7b)  // {
        Self.appendString("decision", to: &out)
        out.append(0x3a)
        Self.appendString(decision.rawValue, to: &out)
        key("device_fingerprint")
        Self.appendString(deviceFingerprint, to: &out)
        key("duration")
        Self.appendString(duration.rawValue, to: &out)
        key("grant_expires_at_ms")
        out.append(contentsOf: String(grantExpiresAtMillis).utf8)
        key("issued_at_ms")
        out.append(contentsOf: String(issuedAtMillis).utf8)
        key("items")
        out.append(0x5b)  // [
        for (index, item) in items.enumerated() {
            if index > 0 { out.append(0x2c) }
            out.append(0x7b)
            Self.appendString("request_id", to: &out)
            out.append(0x3a)
            Self.appendString(item.requestID, to: &out)
            out.append(0x2c)
            Self.appendString("statement_sha256", to: &out)
            out.append(0x3a)
            Self.appendString(item.statementSHA256, to: &out)
            out.append(0x7d)  // }
        }
        out.append(0x5d)  // ]
        key("v")
        Self.appendString(SecretModule.envelopeTag, to: &out)
        out.append(0x7d)  // }
        return out
    }

    /// `text` as a JSON string. JCS writes the characters these envelopes carry
    /// exactly as JSON does, and the escapes below are the complete set JSON
    /// needs, so nothing a caller put in a field can end the string early.
    private static func appendString(_ text: String, to out: inout Data) {
        out.append(0x22)  // "
        for byte in text.utf8 {
            switch byte {
            case 0x22: out.append(contentsOf: "\\\"".utf8)
            case 0x5c: out.append(contentsOf: "\\\\".utf8)
            case 0x0a: out.append(contentsOf: "\\n".utf8)
            case 0x0d: out.append(contentsOf: "\\r".utf8)
            case 0x09: out.append(contentsOf: "\\t".utf8)
            case 0x00..<0x20:
                out.append(contentsOf: String(format: "\\u%04x", byte).utf8)
            default:
                out.append(byte)
            }
        }
        out.append(0x22)
    }
}

/// When an approval's grant expires, and when the envelope itself was made.
///
/// The vault recomputes both from the duration and refuses an envelope whose
/// numbers disagree, so this is derived rather than left to the caller: a caller
/// that computed `hour` as anything but an hour would get `approval_invalid`
/// back with no hint which number was wrong.
enum SecretEnvelopeTimes {
    /// The grant's expiry for `duration`, issued at `issuedAtMillis`.
    ///
    /// `permanent` and `version` are `0` — a grant no clock ends; a flow's
    /// `version` grant ends when that flow version is uninstalled — and `none` (a delete)
    /// carries the pending request's own expiry, which the caller supplies
    /// because only the computer knows it.
    static func grantExpiry(
        for duration: SecretModule.Duration, issuedAtMillis: Int64, requestExpiresAtMillis: Int64
    ) -> Int64 {
        switch duration {
        case .once, .hour, .session:
            issuedAtMillis + (duration.lifetimeMillis ?? 0)
        case .permanent, .version:
            0
        case .none:
            requestExpiresAtMillis
        }
    }
}
