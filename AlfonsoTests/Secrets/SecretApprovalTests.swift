import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The envelope of a delete as a security boundary: what may be signed, when it
/// is signed, and what the caller gets back.
struct SecretApprovalTests {
    private static let fingerprint = "11111111111111111111111111111111"

    private static func request(
        _ id: String = "01HF7YAT000000000000000001", expiresAtMillis: Int64 = 1_700_000_600_000
    ) -> SecretUseRequest {
        SecretUseRequest(
            requestID: id,
            statement: Data(#"{"request_id":"#.utf8) + Data(id.utf8) + Data("}".utf8),
            expiresAtMillis: expiresAtMillis)
    }

    private func approval(
        seed: Data = Data(repeating: 0x07, count: 32), clock: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_700_000_000) }
    ) throws -> SecretApproval {
        SecretApproval(
            signer: try SecretSoftwareSigner(seed: seed),
            deviceFingerprint: Self.fingerprint,
            clock: clock)
    }

    /// The envelope comes back signed, and the signature verifies over exactly
    /// the envelope bytes with the signer's own key.
    @Test func aDeleteIsSignedOverItsOwnBytes() async throws {
        let approval = try approval()
        let signed = try await approval.delete([Self.request()], reason: "Delete the key")
        let publicKey = try await approval.signer.publicKeyX963()
        #expect(SecretSignature.isValid(signed.signature, for: signed.envelope, publicKey: publicKey))
        // One flipped bit in the envelope and the same signature is refused.
        var tampered = signed.envelope
        tampered[tampered.count - 2] ^= 0x20
        #expect(!SecretSignature.isValid(signed.signature, for: tampered, publicKey: publicKey))
    }

    /// The envelope's numbers are the ones the vault recomputes. A delete names no grant: its duration is `none` and its expiry is the
    /// earliest of the requests', which is the only pair the vault accepts. Every item carries the statement's own sha256.
    @Test func theEnvelopeCarriesTheDerivedNumbers() async throws {
        let approval = try approval()
        let requests = [Self.request(), Self.request("01HF7YAT000000000000000002", expiresAtMillis: 1_700_000_500_000)]
        let signed = try await approval.delete(requests, reason: "Delete both")
        let object = try #require(
            try JSONSerialization.jsonObject(with: signed.envelope) as? [String: Any])
        #expect(object["v"] as? String == "ck-secret-use-envelope/v1")
        #expect(object["decision"] as? String == "delete")
        #expect(object["duration"] as? String == "none")
        #expect((object["issued_at_ms"] as? NSNumber)?.int64Value == 1_700_000_000_000)
        #expect((object["grant_expires_at_ms"] as? NSNumber)?.int64Value == 1_700_000_500_000)
        #expect(object["device_fingerprint"] as? String == Self.fingerprint)
        let items = try #require(object["items"] as? [[String: Any]])
        #expect(items.map { $0["request_id"] as? String } == requests.map(\.requestID))
        #expect(items.map { $0["statement_sha256"] as? String } == requests.map(\.statementSHA256))
    }

    /// One Face ID gives one signature: each call signs once, also with the same clock.
    @Test func eachDeleteSignsExactlyOnce() async throws {
        let signer = SecretCountingSigner()
        let approval = SecretApproval(
            signer: signer, deviceFingerprint: Self.fingerprint,
            clock: { Date(timeIntervalSince1970: 1_700_000_000) })
        _ = try await approval.delete([Self.request()], reason: "a")
        #expect(await signer.signatures == 1)
        _ = try await approval.delete([Self.request()], reason: "b")
        #expect(await signer.signatures == 2)
        #expect(await signer.reasons == ["a", "b"], "the caller's reason reaches the signer")
    }

    /// An empty list is refused before any signing happens.
    @Test func anEmptyDeleteIsRefusedWithoutSigning() async throws {
        let signer = SecretCountingSigner()
        let approval = SecretApproval(
            signer: signer, deviceFingerprint: Self.fingerprint, clock: { Date() })
        await #expect(throws: SecretFault.envelopeNotUnderstood) {
            try await approval.delete([], reason: "x")
        }
        #expect(await signer.signatures == 0)
    }

    /// A signer that cannot prompt (the enclave on a simulator, a declined
    /// prompt) reports its state and nothing is sent.
    @Test func aSignerRefusalSurfacesAsItsState() async throws {
        let signer = SecretRefusingSigner(state: .unavailableOnSimulator)
        let approval = SecretApproval(
            signer: signer, deviceFingerprint: Self.fingerprint, clock: { Date() })
        await #expect(throws: SecretFault.signingKeyUnavailable(.unavailableOnSimulator)) {
            try await approval.delete([Self.request()], reason: "x")
        }
    }
}

/// Counts the signatures asked of it and by what reason.
private actor SecretCountingSigner: SecretApprovalSigner {
    private(set) var signatures = 0
    private(set) var reasons: [String] = []
    private let key = P256.Signing.PrivateKey()

    nonisolated func publicKeyX963() throws(SecretFault) -> Data {
        key.publicKey.x963Representation
    }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        signatures += 1
        reasons.append(reason)
        do {
            return try key.signature(for: bytes).derRepresentation
        } catch {
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
    }
}

/// Refuses every signature with a typed state.
private struct SecretRefusingSigner: SecretApprovalSigner {
    let state: SecretSigningKeyState

    func publicKeyX963() throws(SecretFault) -> Data {
        Data(repeating: 0x04, count: 65)
    }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        throw .signingKeyUnavailable(state)
    }
}
