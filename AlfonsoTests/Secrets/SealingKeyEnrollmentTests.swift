import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The sealing key's binding into the enrollment proofs.
///
/// A notification is sealed to this key, so whether it genuinely belongs to this
/// device is the property everything else in the push design rests on. Carrying
/// it alongside the proofs rather than inside them would let it be substituted
/// in flight, and every other check would still pass while notifications sealed
/// to somebody else.
struct SealingKeyEnrollmentTests {

    private func context(sealingKey: String?) -> EnrollmentCrypto.EnrollContext {
        EnrollmentCrypto.EnrollContext(
            accountID: "acct",
            challengeID: "chal",
            deviceName: "phone",
            ed25519PublicKeyHex: "aa",
            nonceHex: "bb",
            platform: "ios",
            pushSealPublicKeyHex: sealingKey,
            // A real 32-byte key: the proof construction validates its length
            // before canonicalizing, so a short placeholder fails for its own
            // reasons and proves nothing about field ordering.
            serverEphemeralX25519PublicKeyHex: String(repeating: "33", count: 32),
            x25519PublicKeyHex: "dd")
    }

    private func canonical(_ context: EnrollmentCrypto.EnrollContext) throws -> String {
        let proofs = try EnrollmentCrypto.proofs(
            context: context,
            x25519PrivateKey: Curve25519.KeyAgreement.PrivateKey(),
            ed25519PrivateKey: Curve25519.Signing.PrivateKey())
        return String(data: proofs.canonicalContext, encoding: .utf8) ?? ""
    }

    /// The sealing key reaches the signed bytes at all.
    ///
    /// The weaker assertion — that the field exists on the struct — would pass
    /// against a context that accepts it and drops it before canonicalizing,
    /// which is exactly the substitution-permitting shape this exists to
    /// prevent.
    @Test func theSealingKeyIsInTheCanonicalBytes() throws {
        let bytes = try canonical(context(sealingKey: "9f3a"))

        #expect(bytes.contains("\"push_seal_pubkey_hex\":\"9f3a\""),
                "the sealing key must be inside the signed context, not merely alongside it")
    }

    /// Its position is the one the server's key ordering produces.
    ///
    /// The canonical bytes are defined by UTF-8 byte order of the key names, so
    /// a field in the wrong position yields different bytes, a different hash,
    /// and a proof the server refuses. `push_seal_pubkey_hex` sorts after
    /// `platform` and before `server_eph_x25519_pubkey`; appending it instead
    /// would place it after `x25519_pubkey_hex` and fail every enrollment.
    @Test func theSealingKeySortsIntoItsSpecifiedPosition() throws {
        let bytes = try canonical(context(sealingKey: "9f3a"))

        let platform = try #require(bytes.range(of: "\"platform\""))
        let sealing = try #require(bytes.range(of: "\"push_seal_pubkey_hex\""))
        let serverEph = try #require(bytes.range(of: "\"server_eph_x25519_pubkey\""))

        #expect(platform.lowerBound < sealing.lowerBound)
        #expect(sealing.lowerBound < serverEph.lowerBound)
    }

    /// Absent means absent from the bytes, not present-and-empty.
    ///
    /// The vendored cross-language vector was minted before sealing keys
    /// existed, so a context without one has to reproduce the original bytes
    /// exactly. An empty string would be a value the server must also agree to
    /// hash, which is a second contract nobody wrote down.
    @Test func anAbsentSealingKeyLeavesNoTraceInTheBytes() throws {
        let bytes = try canonical(context(sealingKey: nil))

        #expect(!bytes.contains("push_seal_pubkey_hex"),
                "an absent sealing key must not appear as an empty value")
    }

    /// A different sealing key produces a different signed context.
    ///
    /// This is the property that makes substitution detectable: if the bytes
    /// were identical regardless of the key, the proofs would cover everything
    /// except the thing they exist to bind.
    @Test func adifferentSealingKeyChangesTheSignedBytes() throws {
        let first = try canonical(context(sealingKey: "1111"))
        let second = try canonical(context(sealingKey: "2222"))

        #expect(first != second, "the proofs must cover the sealing key's value")
    }
}
