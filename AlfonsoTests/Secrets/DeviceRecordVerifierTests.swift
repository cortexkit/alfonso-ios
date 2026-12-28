import Foundation
import CryptoKit
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Verification tests for the account-signed device record (A4).
///
/// The fixtures below are a GOLDEN VECTOR minted by the rendezvous worker's own
/// protocol implementation (canonicalize + signDeviceRecord) — not by this
/// verifier. That is the point: a test that computes its expectation the same
/// way the implementation does passes for any encoding, including a wrong one,
/// and reads as coverage while proving nothing. Every assertion here is against
/// bytes in the form the SERVER produced. The device's key in them is invented;
/// the record was signed again with the vector's own seed after the exchange.
struct DeviceRecordVerifierTests {

    // MARK: Golden vector (minted by workers/rendezvous protocol.ts)

    private static let signingPublicKeyHex =
        "ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c"
    private static let keyID = "fed-cloud-v1-test"
    private static let accountULID = "01JQZK8ACCOUNT0000000000AB"
    private static let deviceHex =
        "89cf8a1598f22747d7749d71b074ce36d1b894936a1f0d0ceb2094d0fb6553a6"
    private static let issuedAtMs: UInt64 = 1_769_000_000_000
    private static let expiresAtMs: UInt64 = 1_769_003_600_000
    private static let signatureHex =
        "8ca7f57f0e76e19b63c1dc449397c63d6745c13e8f1b26d55e3bdd73ff2e3c94"
        + "6aae812699ff073e7a6d21aefa0a176f3ab82704c53a50932fd7a53aad90890e"

    /// The server's canonical form of that payload, byte for byte.
    private static let canonicalPayload =
        #"{"account_ulid":"01JQZK8ACCOUNT0000000000AB","device_epoch":"1","device_x25519":"89cf8a1598f22747d7749d71b074ce36d1b894936a1f0d0ceb2094d0fb6553a6","exp_ms":"1769003600000","iat_ms":"1769000000000","typ":"device_record"}"#

    private var pin: DeviceRecordVerifier.SigningKeyPin {
        DeviceRecordVerifier.SigningKeyPin(
            keyID: Self.keyID,
            ed25519PublicKey: HexEncoding.decode(Self.signingPublicKeyHex)!)
    }

    /// Payload fields deliberately in a DIFFERENT order from the canonical
    /// form, so a verifier that trusted incoming key order would fail.
    private func payload(
        typ: String = "device_record",
        account: String = accountULID,
        device: String = deviceHex,
        epoch: String = "1",
        iat: String = String(issuedAtMs),
        exp: String = String(expiresAtMs)
    ) -> [String: JSONValue] {
        [
            "exp_ms": .string(exp),
            "typ": .string(typ),
            "device_x25519": .string(device),
            "iat_ms": .string(iat),
            "account_ulid": .string(account),
            "device_epoch": .string(epoch),
        ]
    }

    private func envelopeFields(
        payload: [String: JSONValue]? = nil,
        keyID: String = keyID,
        signatureHex: String = signatureHex
    ) -> [String: JSONValue] {
        [
            "type": .string("signed"),
            "key_id": .string(keyID),
            "payload": .object(payload ?? self.payload()),
            "sig_hex": .string(signatureHex),
        ]
    }

    private func envelope(
        payload: [String: JSONValue]? = nil,
        keyID: String = keyID,
        signatureHex: String = signatureHex,
        alg: String? = nil
    ) -> JSONValue {
        var fields = envelopeFields(payload: payload, keyID: keyID, signatureHex: signatureHex)
        if let alg { fields["alg"] = .string(alg) }
        return .object(fields)
    }

    /// The vector's signing seed, so a test can mint a VALID signature over a
    /// payload the server never signed. Required to reach rules that sit behind
    /// the signature check — asserting them with a mismatched signature would
    /// pass even if the rule were deleted.
    private static let signingSeed = Data(repeating: 7, count: 32)

    private func signed(payload: [String: JSONValue]) throws -> JSONValue {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Self.signingSeed)
        // Guard the premise: this seed must be the one the golden vector was
        // minted with, or every re-signed assertion below is meaningless.
        #expect(HexEncoding.encode(key.publicKey.rawRepresentation) == Self.signingPublicKeyHex)
        let digest = Data(SHA256.hash(data: Data(DeviceRecordVerifier.canonicalJSON(payload).utf8)))
        let signature = try key.signature(for: digest)
        return .object(envelopeFields(
            payload: payload, signatureHex: HexEncoding.encode(signature)))
    }

    private var nowInsideWindow: UInt64 { Self.issuedAtMs + 60_000 }

    // MARK: Canonicalization pinned to the server

    @Test func canonicalFormMatchesTheServerByteForByte() {
        #expect(DeviceRecordVerifier.canonicalJSON(payload()) == Self.canonicalPayload)
    }

    /// Byte-order key sorting and escape rules, pinned against the server's
    /// output for keys that distinguish UTF-8 byte order from Swift's default
    /// String ordering, plus keys needing escapes.
    @Test func orderingAndEscapingMatchTheServer() {
        let probe: [String: JSONValue] = [
            "z": .string("last"),
            "é": .string("non-ascii key"),
            "a\"quote": .string("value with \" and \\"),
            "A": .string("uppercase sorts before lowercase in byte order"),
            "\u{0001}control": .string("control char in key"),
        ]
        let expected =
            #"{"\u0001control":"control char in key","A":"uppercase sorts before lowercase in byte order","a\"quote":"value with \" and \\","z":"last","é":"non-ascii key"}"#
        #expect(DeviceRecordVerifier.canonicalJSON(probe) == expected)
    }

    // MARK: Accepting the server's own signature

    @Test func acceptsTheServerSignedRecord() throws {
        let record = try DeviceRecordVerifier.verify(
            envelope: envelope(),
            pin: pin,
            expectedAccountULID: Self.accountULID,
            expectedDeviceX25519Hex: Self.deviceHex,
            nowMs: nowInsideWindow)
        #expect(record.accountULID == Self.accountULID)
        #expect(record.deviceX25519Hex == Self.deviceHex)
        #expect(record.deviceEpoch == "1")
        #expect(record.issuedAtMs == Self.issuedAtMs)
        #expect(record.expiresAtMs == Self.expiresAtMs)
    }

    @Test func acceptsAnExplicitEdDSAAlgorithmLabel() throws {
        _ = try DeviceRecordVerifier.verify(
            envelope: envelope(alg: "EdDSA"),
            pin: pin,
            expectedAccountULID: Self.accountULID,
            expectedDeviceX25519Hex: Self.deviceHex,
            nowMs: nowInsideWindow)
    }

    // MARK: Negative vectors
    //
    // Each asserts that one specific tampering is REFUSED. A verifier that
    // accepts a record is only useful if every way of forging one is covered,
    // so these matter more than the positive case above.

    private func expectFailure(
        _ expected: DeviceRecordVerifier.Failure,
        envelope: JSONValue,
        pin: DeviceRecordVerifier.SigningKeyPin? = nil,
        account: String? = nil,
        device: String? = nil,
        nowMs: UInt64? = nil
    ) {
        #expect(throws: expected) {
            _ = try DeviceRecordVerifier.verify(
                envelope: envelope,
                pin: pin ?? self.pin,
                expectedAccountULID: account ?? Self.accountULID,
                expectedDeviceX25519Hex: device ?? Self.deviceHex,
                nowMs: nowMs ?? self.nowInsideWindow)
        }
    }

    @Test func rejectsAWrongKeyID() {
        expectFailure(
            .unexpectedKeyID(expected: Self.keyID, found: "fed-cloud-v2"),
            envelope: envelope(keyID: "fed-cloud-v2"))
    }

    @Test func rejectsAWrongSigningKey() {
        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        expectFailure(
            .invalidSignature,
            envelope: envelope(),
            pin: DeviceRecordVerifier.SigningKeyPin(keyID: Self.keyID, ed25519PublicKey: otherKey))
    }

    @Test func rejectsATamperedSignature() {
        // Flip the first byte: still 64 bytes of valid hex, still the pinned
        // key id — only the mathematics fails.
        let tampered = "13" + Self.signatureHex.dropFirst(2)
        expectFailure(.invalidSignature, envelope: envelope(signatureHex: tampered))
    }

    /// A payload edit must invalidate the signature even though every field is
    /// individually well formed — this is the assertion that would fail if the
    /// verifier canonicalized something other than what the signer signed.
    @Test func rejectsATamperedPayload() {
        expectFailure(
            .invalidSignature,
            envelope: envelope(payload: payload(epoch: "2")))
    }

    @Test func rejectsAnAccountMismatch() {
        expectFailure(
            .accountMismatch,
            envelope: envelope(),
            account: "01JQZK8OTHERACCOUNT000000B")
    }

    @Test func rejectsADeviceMismatch() {
        expectFailure(
            .deviceMismatch,
            envelope: envelope(),
            device: String(repeating: "ab", count: 32))
    }

    @Test func rejectsAMalformedEpochShape() {
        // Decimal STRINGS only: a JSON number, a signed value, or a
        // float-looking value is drift, not a number to coerce.
        for bad: JSONValue in [.number(1), .string("-1"), .string("1.0"), .string("")] {
            var fields = payload()
            fields["device_epoch"] = bad
            expectFailure(
                .malformedPayload(field: "device_epoch"),
                envelope: envelope(payload: fields))
        }
    }

    @Test func rejectsAWrongTypeField() {
        expectFailure(
            .malformedPayload(field: "typ"),
            envelope: envelope(payload: payload(typ: "registry_snapshot")))
    }

    @Test func rejectsANonSignedEnvelope() {
        expectFailure(.notSignedEnvelope, envelope: .object(["payload": .object(payload())]))
    }

    @Test func rejectsAnUnsupportedAlgorithm() {
        expectFailure(.unsupportedAlgorithm("ES256"), envelope: envelope(alg: "ES256"))
    }

    /// The contract is exact: ABSENT, or the string "EdDSA". Every other
    /// present value is refused — including an explicit null, which is a value
    /// the signer never emits rather than a spelling of absence.
    @Test func rejectsAPresentNonStringAlgorithm() {
        let kinds: [(JSONValue, String)] = [
            (.null, "null"),
            (.number(1), "number"),
            (.bool(true), "bool"),
            (.array([.string("EdDSA")]), "array"),
            (.object(["name": .string("EdDSA")]), "object"),
        ]
        for (value, kind) in kinds {
            var fields = envelopeFields()
            fields["alg"] = value
            expectFailure(.unsupportedAlgorithm(kind), envelope: .object(fields))
        }
    }

    /// The absent case, which IS the live envelope's shape.
    @Test func acceptsAnAbsentAlgorithmLabel() throws {
        let fields = envelopeFields()
        #expect(fields["alg"] == nil)
        _ = try DeviceRecordVerifier.verify(
            envelope: .object(fields),
            pin: pin,
            expectedAccountULID: Self.accountULID,
            expectedDeviceX25519Hex: Self.deviceHex,
            nowMs: nowInsideWindow)
    }

    // MARK: Validity window

    /// The TTL rule must be reached, not shadowed by the signature check: this
    /// re-signs a wrong-window payload with the vector's own private key, so
    /// the signature VERIFIES and only the TTL rule can reject it. Asserting
    /// against a re-windowed payload that kept the original signature would
    /// fail at the signature and stay green even if the TTL check were deleted.
    @Test func rejectsAWindowThatIsNotTheDocumentedTTL() throws {
        let wrongWindow = payload(exp: String(Self.issuedAtMs + 60_000))
        let resigned = try signed(payload: wrongWindow)

        // Prove the premise first: this envelope's signature is genuinely valid,
        // so the failure below can only come from the TTL rule.
        #expect(throws: DeviceRecordVerifier.Failure.ttlMismatch(
            expectedMs: DeviceRecordVerifier.recordTTLMs, foundMs: 60_000)) {
            _ = try DeviceRecordVerifier.verify(
                envelope: resigned,
                pin: pin,
                expectedAccountULID: Self.accountULID,
                expectedDeviceX25519Hex: Self.deviceHex,
                nowMs: nowInsideWindow)
        }
    }

    /// A longer-than-documented window is equally refused — the rule is
    /// equality with the issuer's TTL, not an upper bound.
    @Test func rejectsAWindowLongerThanTheDocumentedTTL() throws {
        let longWindow = payload(exp: String(Self.issuedAtMs + DeviceRecordVerifier.recordTTLMs * 2))
        let resigned = try signed(payload: longWindow)
        expectFailure(
            .ttlMismatch(
                expectedMs: DeviceRecordVerifier.recordTTLMs,
                foundMs: DeviceRecordVerifier.recordTTLMs * 2),
            envelope: resigned)
    }

    // MARK: Extreme timestamps (must fail closed, never trap)

    /// A validly signed record may carry timestamps near UInt64.max. Adding the
    /// skew tolerance to either side would overflow and trap; these vectors
    /// prove the comparisons are overflow-safe AND still classify correctly.
    @Test func classifiesExtremeTimestampsWithoutTrapping() throws {
        // Far-future issuance: not yet valid, no trap.
        let farFuture = payload(
            iat: String(UInt64.max - DeviceRecordVerifier.recordTTLMs),
            exp: String(UInt64.max))
        expectFailure(.notYetValid, envelope: try signed(payload: farFuture))

        // now == UInt64.max against an ordinary record: expired, no trap.
        expectFailure(.expired, envelope: envelope(), nowMs: UInt64.max)

        // now == UInt64.max against a record whose window ends at UInt64.max:
        // inside the window, so it must VERIFY rather than trap either bound.
        let record = try DeviceRecordVerifier.verify(
            envelope: try signed(payload: farFuture),
            pin: pin,
            expectedAccountULID: Self.accountULID,
            expectedDeviceX25519Hex: Self.deviceHex,
            nowMs: UInt64.max)
        #expect(record.expiresAtMs == UInt64.max)
    }

    @Test func rejectsAnExpiredRecordBeyondSkewTolerance() {
        expectFailure(
            .expired,
            envelope: envelope(),
            nowMs: Self.expiresAtMs + DeviceRecordVerifier.clockSkewToleranceMs + 1)
    }

    @Test func rejectsARecordFromTheFutureBeyondSkewTolerance() {
        expectFailure(
            .notYetValid,
            envelope: envelope(),
            nowMs: Self.issuedAtMs - DeviceRecordVerifier.clockSkewToleranceMs - 1)
    }

    @Test func acceptsARecordWithinSkewTolerance() throws {
        // A phone whose clock sits slightly behind the signer's must still
        // verify, or a correct record fails for a reason the user cannot fix.
        _ = try DeviceRecordVerifier.verify(
            envelope: envelope(),
            pin: pin,
            expectedAccountULID: Self.accountULID,
            expectedDeviceX25519Hex: Self.deviceHex,
            nowMs: Self.issuedAtMs - 60_000)
    }
}
