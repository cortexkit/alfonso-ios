import Foundation
import SubcChatAskSupport

/// Verifies the account-signed device record (the "A4" assertion) that
/// `GET /v1/device/record` returns.
///
/// Nothing registry-derived may be trusted before this passes: the record is
/// the server's signed statement about which X25519 identity belongs to which
/// account, so an unverified record is an unauthenticated claim.
///
/// The verification reproduces the signer's construction exactly (rdv-wire):
/// canonical JSON over the payload → SHA-256 → Ed25519 over THAT DIGEST, with
/// the signature checked against a pinned account signing key. Two details are
/// easy to get subtly wrong and are therefore explicit here: object keys sort
/// by UTF-8 byte order (not Unicode scalar or locale order), and the signed
/// message is the digest, not the canonical bytes.
enum DeviceRecordVerifier {

    /// The verified record's non-secret facts.
    struct Record: Equatable {
        let accountULID: String
        let deviceX25519Hex: String
        /// Kept as the wire's decimal string. The app does not interpret
        /// lineage; it only proves the field is well formed.
        let deviceEpoch: String
        let issuedAtMs: UInt64
        let expiresAtMs: UInt64
    }

    /// The signing key this device recorded when it enrolled.
    ///
    /// Both the key id and the public key must match what the record presents:
    /// a record signed by any other key proves only that someone holds a key,
    /// not that this account's server signed it, however valid the signature is
    /// mathematically.
    struct SigningKeyPin: Equatable {
        let keyID: String
        let ed25519PublicKey: Data
    }

    enum Failure: Error, Equatable {
        case notSignedEnvelope
        case unexpectedKeyID(expected: String, found: String)
        case unsupportedAlgorithm(String)
        case malformedPayload(field: String)
        case invalidSignature
        case accountMismatch
        case deviceMismatch
        case ttlMismatch(expectedMs: UInt64, foundMs: UInt64)
        case notYetValid
        case expired
    }

    /// The record's fixed lifetime. A record whose window is any other length
    /// was not minted by the documented signer path, so it is refused rather
    /// than accepted with a shorter or longer validity than the issuer's.
    static let recordTTLMs: UInt64 = 3_600_000

    /// Tolerated clock skew when checking the validity window. A phone's clock
    /// can legitimately sit slightly ahead of or behind the signer's.
    static let clockSkewToleranceMs: UInt64 = 120_000

    /// Verifies an envelope and returns the record it attests. Every check is
    /// fail-closed: any failure throws, and no partially-validated record is
    /// ever returned.
    static func verify(
        envelope: JSONValue,
        pin: SigningKeyPin,
        expectedAccountULID: String,
        expectedDeviceX25519Hex: String,
        nowMs: UInt64
    ) throws -> Record {
        guard case let .object(fields) = envelope,
              case .string("signed") = fields["type"] ?? .null
        else {
            throw Failure.notSignedEnvelope
        }
        guard case let .string(keyID) = fields["key_id"] ?? fields["keyId"] ?? .null else {
            throw Failure.malformedPayload(field: "key_id")
        }
        guard keyID == pin.keyID else {
            throw Failure.unexpectedKeyID(expected: pin.keyID, found: keyID)
        }
        // The contract is exact: the field is ABSENT, or it is the string
        // "EdDSA". Anything present and different is drift, including an
        // explicit null — a null is a value the signer never emits, not a
        // spelling of absence. Matching only the string case would silently
        // skip validation for null, numbers, and objects alike.
        switch fields["alg"] {
        case .none:
            break
        case .some(.string("EdDSA")):
            break
        case .some(.string(let alg)):
            throw Failure.unsupportedAlgorithm(alg)
        case .some(let other):
            throw Failure.unsupportedAlgorithm(describeKind(other))
        }
        guard case let .string(signatureHex) = fields["sig_hex"] ?? fields["sigHex"] ?? .null,
              let signature = HexEncoding.decode(signatureHex), signature.count == 64
        else {
            throw Failure.malformedPayload(field: "sig_hex")
        }
        guard case let .object(payload) = fields["payload"] ?? .null else {
            throw Failure.malformedPayload(field: "payload")
        }

        let record = try parse(payload: payload)

        // The payload's SCHEMA is parsed above so malformed input is refused
        // early, but no parsed VALUE is treated as authoritative until the
        // account's key has vouched for these exact bytes here.
        let digest = EnrollmentSignature.sha256(Data(canonicalJSON(payload).utf8))
        guard EnrollmentSignature.verifies(signature, for: digest, publicKey: pin.ed25519PublicKey) else {
            throw Failure.invalidSignature
        }

        guard record.accountULID == expectedAccountULID else { throw Failure.accountMismatch }
        guard record.deviceX25519Hex.lowercased() == expectedDeviceX25519Hex.lowercased() else {
            throw Failure.deviceMismatch
        }

        let window = record.expiresAtMs >= record.issuedAtMs
            ? record.expiresAtMs - record.issuedAtMs
            : 0
        guard window == recordTTLMs else {
            throw Failure.ttlMismatch(expectedMs: recordTTLMs, foundMs: window)
        }
        // Compare by SUBTRACTION after ordering. A signed record can legally
        // carry timestamps near UInt64.max, and adding the tolerance to either
        // side would trap — a hostile-but-validly-signed record must fail
        // closed, never crash the app.
        if record.issuedAtMs > nowMs, record.issuedAtMs - nowMs > clockSkewToleranceMs {
            throw Failure.notYetValid
        }
        if nowMs > record.expiresAtMs, nowMs - record.expiresAtMs > clockSkewToleranceMs {
            throw Failure.expired
        }

        return record
    }

    // MARK: Payload

    private static func parse(payload: [String: JSONValue]) throws -> Record {
        guard case .string("device_record") = payload["typ"] ?? .null else {
            throw Failure.malformedPayload(field: "typ")
        }
        guard case let .string(account) = payload["account_ulid"] ?? .null, !account.isEmpty else {
            throw Failure.malformedPayload(field: "account_ulid")
        }
        guard case let .string(deviceHex) = payload["device_x25519"] ?? .null,
              HexEncoding.decode(deviceHex)?.count == 32
        else {
            throw Failure.malformedPayload(field: "device_x25519")
        }
        guard case let .string(epoch) = payload["device_epoch"] ?? .null, isDecimalString(epoch) else {
            throw Failure.malformedPayload(field: "device_epoch")
        }
        guard case let .string(issuedAt) = payload["iat_ms"] ?? .null,
              isDecimalString(issuedAt), let issuedAtMs = UInt64(issuedAt)
        else {
            throw Failure.malformedPayload(field: "iat_ms")
        }
        guard case let .string(expiresAt) = payload["exp_ms"] ?? .null,
              isDecimalString(expiresAt), let expiresAtMs = UInt64(expiresAt)
        else {
            throw Failure.malformedPayload(field: "exp_ms")
        }
        return Record(
            accountULID: account,
            deviceX25519Hex: deviceHex,
            deviceEpoch: epoch,
            issuedAtMs: issuedAtMs,
            expiresAtMs: expiresAtMs)
    }

    /// Timestamps and epochs travel as decimal STRINGS (never JSON numbers), so
    /// a numeric-looking value with a sign, exponent, or padding is drift, not
    /// a number to coerce.
    /// Names a JSON value's kind for an error message, without echoing its
    /// content back into a log.
    private static func describeKind(_ value: JSONValue) -> String {
        switch value {
        case .string: return "string"
        case .number: return "number"
        case .bool: return "bool"
        case .array: return "array"
        case .object: return "object"
        case .null: return "null"
        }
    }

    private static func isDecimalString(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy(\.isASCII) && value.allSatisfy(\.isNumber)
    }

    // MARK: Canonical JSON

    /// Canonical form of the signed payload: object keys sorted by UTF-8 byte
    /// order, no whitespace, minimal string escaping. Only the value kinds the
    /// device record actually uses are representable — a payload carrying
    /// anything else is refused by `parse` before this runs, so an
    /// unrepresentable value can never be silently canonicalized to something
    /// the signer did not sign.
    static func canonicalJSON(_ object: [String: JSONValue]) -> String {
        let entries = object.keys
            .sorted { utf8Precedes($0, $1) }
            .compactMap { key -> String? in
                guard let value = object[key] else { return nil }
                return "\(canonicalString(key)):\(canonicalValue(value))"
            }
        return "{\(entries.joined(separator: ","))}"
    }

    private static func canonicalValue(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): return canonicalString(text)
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number): return canonicalNumber(number)
        case .array(let items): return "[\(items.map(canonicalValue).joined(separator: ","))]"
        case .object(let fields): return canonicalJSON(fields)
        }
    }

    /// Integral values render without a fractional part, matching the signer's
    /// JSON output. The device record carries no numbers at all, so this exists
    /// only to keep the canonicalizer total.
    private static func canonicalNumber(_ number: Double) -> String {
        if number == number.rounded(), abs(number) < 9_007_199_254_740_992 {
            return String(Int64(number))
        }
        return String(number)
    }

    /// Escapes exactly what the signer escapes: quote, backslash, and control
    /// characters as \u-four-hex. Everything else, including non-ASCII, is
    /// emitted literally.
    private static func canonicalString(_ value: String) -> String {
        var escaped = ""
        for character in value.unicodeScalars {
            switch character {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            default:
                if character.value < 0x20 {
                    escaped += String(format: "\\u%04x", character.value)
                } else {
                    escaped.unicodeScalars.append(character)
                }
            }
        }
        return "\"\(escaped)\""
    }

    /// Byte-order comparison of the keys' UTF-8 encodings. Swift's default
    /// String ordering compares Unicode scalars, which diverges from byte order
    /// for non-ASCII keys — and a divergent key order produces a different
    /// digest, i.e. a valid signature judged invalid.
    private static func utf8Precedes(_ left: String, _ right: String) -> Bool {
        let leftBytes = Array(left.utf8)
        let rightBytes = Array(right.utf8)
        for index in 0..<min(leftBytes.count, rightBytes.count) {
            if leftBytes[index] != rightBytes[index] {
                return leftBytes[index] < rightBytes[index]
            }
        }
        return leftBytes.count < rightBytes.count
    }
}
