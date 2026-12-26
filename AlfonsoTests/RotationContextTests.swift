import Foundation
import Testing

/// Re-enrollment's rotation proof covers the same context as the enrollment
/// proof, from the same builder.
///
/// The server verifies `rotation_sig_hex` as a signature over the SAME context
/// hash the enrollment proofs cover — a hash that now includes the push sealing
/// key. So a second context builder that omitted the field would produce a
/// rotation proof over different bytes, and re-enrollment would fail with a
/// rotation-proof error: a message that points at the device's key when the
/// defect is in the context.
///
/// Asserted by scanning source because the divergence this guards against is a
/// SECOND construction site, and a test that calls the one builder cannot
/// observe whether another exists.
struct RotationContextTests {
    static func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The scan reaches the real file.
    @Test func theEnrollmentSourceIsReachable() throws {
        let source = try Self.source("Alfonso/Enrollment/AccountClient.swift")
        #expect(source.contains("func enroll("))
        #expect(source.contains("rotation_sig_hex"))
    }

    /// Exactly one enrollment context is built per enrollment.
    ///
    /// One construction site means the rotation proof cannot cover different
    /// bytes than the enrollment proof — not because both were remembered, but
    /// because there is only one set of bytes to sign.
    @Test func exactlyOneEnrollmentContextIsBuilt() throws {
        let source = try Self.source("Alfonso/Enrollment/AccountClient.swift")
        let builders = source.components(separatedBy: "EnrollmentCrypto.EnrollContext(").count - 1
        #expect(builders == 1, """
            expected exactly one enrollment context construction, found \(builders) — \
            a second builder can omit a field the first carries, and the rotation \
            proof would then cover different bytes than the enrollment proof
            """)
    }

    /// The rotation proof is the enrollment signature itself.
    ///
    /// Not a separately computed signature that happens to match: the same
    /// value, so there is nothing to keep in step. If this ever becomes its own
    /// computation, it needs its own proof that it signs the same context.
    @Test func theRotationProofIsTheEnrollmentSignature() throws {
        let source = try Self.source("Alfonso/Enrollment/AccountClient.swift")
        #expect(source.contains("\"rotation_sig_hex\": proofs.ed25519SignatureHex"), """
            the rotation proof is no longer the enrollment signature value — if it \
            is now computed separately, it must be proved to sign the same context, \
            since the server verifies it against the same hash
            """)
    }
}
