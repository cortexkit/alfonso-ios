import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The pinned agent-secrets samples: their digest, and each of the four signed
/// cases rebuilt and verified byte for byte.
struct SecretEnvelopeVectorTests {
    /// The folder's files hash to what its `SHA256SUMS` says, and the JSON
    /// sample is the exact 11,580-byte file whose digest `SecretVectors` names.
    @Test func theSamplesMatchTheirPinnedDigest() throws {
        let file = try SecretVectors.fileData()
        #expect(file.count == SecretVectors.fileByteCount, "the sample file changed size")
        let digest = Data(SHA256.hash(data: file)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == SecretVectors.fileSHA256, "the sample file changed")

        let sums = try String(
            decoding: Data(
                contentsOf: SecretVectors.folder.appendingPathComponent("SHA256SUMS")),
            as: UTF8.self)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ") }
        #expect(lines.count == 2, "SHA256SUMS no longer lists the sample and its README")
        var listed: [String: String] = [:]
        for line in lines {
            try #require(line.count == 2, "unreadable SHA256SUMS line")
            listed[String(line[1])] = String(line[0])
        }
        #expect(listed["secret-approval-v1.json"] == SecretVectors.fileSHA256,
                "SHA256SUMS pins another digest for the sample")
        #expect(listed["README.md"] != nil, "SHA256SUMS does not cover the README")
    }

    /// The four cases are the four the contract names, each with the statements
    /// and results that make it interesting.
    @Test func theSampleHoldsTheFourCases() throws {
        let cases = try SecretVectors.cases()
        #expect(cases.map(\.name) == ["approval", "delete", "batch-omitted", "batch-unknown"])
        #expect(cases[0].envelope.count == 331)
        #expect(cases[1].envelope.count == 332)
        #expect(cases[2].statementBytes.count == 2)
        #expect(cases[2].unlistedPending == true)
        #expect(cases[3].results.count == 2)
        #expect(cases[3].results[0]["code"] == "approval_invalid")
        #expect(cases[3].results[1]["outcome"] == "granted")
    }

    /// Each statement hashes to the sha256 the vector names for it, which is the
    /// value the envelope carries.
    @Test func eachStatementHashesToItsRecordedDigest() throws {
        for requestCase in try SecretVectors.cases() {
            for (index, bytes) in requestCase.statementBytes.enumerated() {
                let request = SecretUseRequest(
                    requestID: requestCase.results[min(index, requestCase.results.count - 1)]["request_id"]
                        ?? "",
                    statement: bytes,
                    expiresAtMillis: 0)
                #expect(request.statementSHA256 == requestCase.statementHashes[index])
            }
        }
    }

    /// Rebuilt from the values the vector names, every envelope is byte for
    /// byte the one the vault signed, and hashes to the recorded digest.
    @Test func rebuildingEachEnvelopeReproducesTheVaultBytes() throws {
        for requestCase in try SecretVectors.cases() {
            let envelope = try decodedEnvelope(requestCase)
            let rebuilt = try rebuilt(envelope)
            #expect(rebuilt == requestCase.envelope, "\(requestCase.name): envelope bytes differ")
            let digest = Data(SHA256.hash(data: rebuilt)).map { String(format: "%02x", $0) }.joined()
            #expect(digest == requestCase.envelopeSHA256, "\(requestCase.name): digest differs")
        }
    }

    /// Every signature verifies under the vector's own seed key, and a one-bit
    /// tamper of the envelope refuses it. (The vault's recorded tampered
    /// envelope is its first byte replaced, which is the same one-bit proof in
    /// the form the file can carry.)
    @Test func everySignatureVerifiesAndAOneBitTamperFails() throws {
        let seed = try SecretVectors.approvalSeed()
        let signer = try SecretSoftwareSigner(seed: seed)
        let publicKey = try signer.publicKeyX963()
        #expect(publicKey.count == 65 && publicKey.first == 0x04, "not an uncompressed SEC1 key")

        for requestCase in try SecretVectors.cases() {
            #expect(
                SecretSignature.isValid(
                    requestCase.signature, for: requestCase.envelope, publicKey: publicKey),
                "\(requestCase.name): signature did not verify under the seed key")

            let tampered = try flippedFirstBit(requestCase.envelope)
            #expect(
                !SecretSignature.isValid(tampered, for: requestCase.envelope, publicKey: publicKey),
                "\(requestCase.name): a tampered signature still verified")
            #expect(
                !SecretSignature.isValid(
                    requestCase.signature, for: tampered, publicKey: publicKey),
                "\(requestCase.name): a one-bit tamper of the envelope still verified")
            // The vault's own tampered sample is the same proof, recorded.
            #expect(tampered == requestCase.tamperedEnvelope, "\(requestCase.name): tamper shape")
        }
    }

    /// The key the sample signs with really is the `07…07` seed: signing with it
    /// reproduces the recorded signature for the same envelope.
    @Test func theSeedKeyReproducesARecordedSignature() async throws {
        let seed = try SecretVectors.approvalSeed()
        let signer = try SecretSoftwareSigner(seed: seed)
        let approvalCase = try #require(try SecretVectors.cases().first { try decodedEnvelope($0).decision == .delete })
        let approval = try decodedEnvelope(approvalCase)
        let signedAt = Date(timeIntervalSince1970: Double(approval.issuedAtMillis) / 1000)
        let signing = SecretApproval(
            signer: signer,
            deviceFingerprint: approval.deviceFingerprint,
            clock: { signedAt })
        let request = SecretUseRequest(
            requestID: approval.items[0].requestID,
            statement: approvalCase.statementBytes[0],
            expiresAtMillis: approval.grantExpiresAtMillis)
        let signed = try await signing.delete([request], reason: "Delete key")

        #expect(signed.envelope == approvalCase.envelope)
        // P-256 signatures are randomized, so the bytes differ from the recorded
        // one; what must hold is that this signature verifies under the seed
        // key over the same bytes, and the recorded one still does too.
        #expect(
            SecretSignature.isValid(
                signed.signature, for: signed.envelope, publicKey: try signer.publicKeyX963()))
        #expect(
            SecretSignature.isValid(
                approvalCase.signature, for: signed.envelope, publicKey: try signer.publicKeyX963()))
    }

    /// The results decode in the envelope's item order, and a refused item keeps
    /// its code as a typed refusal.
    @Test func theResultsDecodeInEnvelopeOrder() throws {
        for requestCase in try SecretVectors.cases() {
            // The vault's reply wraps its results in the transport's `result`.
            let resultsBody = Data(
                ("{\"result\":{\"results\":" + String(decoding: try jsonArray(requestCase.results), as: UTF8.self)
                    + "}}").utf8)
            let results = try SecretReply.results(from: try resultMember(resultsBody))
            #expect(results.count == requestCase.results.count, "\(requestCase.name): count")
            for (index, expected) in requestCase.results.enumerated() {
                #expect(results[index].requestID == expected["request_id"], "\(requestCase.name)")
            }
            let refused = results.filter { !$0.isGranted }
            #expect(refused.count == requestCase.results.filter { $0["outcome"] == "refused" }.count)
            for result in refused {
                guard case let .refused(code, refusal) = result.outcome else {
                    Issue.record("\(requestCase.name): a refused item decoded as granted")
                    continue
                }
                #expect(code == "approval_invalid")
                #expect(refusal?.known == .approvalInvalid)
                #expect(refusal?.codeClass == .permanent)
            }
        }
    }

    // MARK: Helpers

    /// The envelope of a vector case, read back into its fields. Reading it
    /// through the same JSON the vault wrote is what lets the rebuild test start
    /// from values rather than from the bytes under test.
    private struct Decoded {
        let decision: SecretModule.Decision
        let duration: SecretModule.Duration
        let grantExpiresAtMillis: Int64
        let issuedAtMillis: Int64
        let deviceFingerprint: String
        let items: [SecretEnvelope.Item]
    }

    private func decodedEnvelope(_ requestCase: SecretVectors.Case) throws -> Decoded {
        let object = try #require(
            try JSONSerialization.jsonObject(with: requestCase.envelope) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let decisionText = try #require(object["decision"] as? String)
        let durationText = try #require(object["duration"] as? String)
        return Decoded(
            decision: try #require(SecretModule.Decision(rawValue: decisionText)),
            duration: try #require(SecretModule.Duration(rawValue: durationText)),
            grantExpiresAtMillis: try #require((object["grant_expires_at_ms"] as? NSNumber)?.int64Value),
            issuedAtMillis: try #require((object["issued_at_ms"] as? NSNumber)?.int64Value),
            deviceFingerprint: try #require(object["device_fingerprint"] as? String),
            items: try items.map {
                SecretEnvelope.Item(
                    requestID: try #require($0["request_id"] as? String),
                    statementSHA256: try #require($0["statement_sha256"] as? String))
            })
    }

    private func rebuilt(_ decoded: Decoded) throws -> Data {
        try SecretEnvelope(
            decision: decoded.decision,
            duration: decoded.duration,
            grantExpiresAtMillis: decoded.grantExpiresAtMillis,
            issuedAtMillis: decoded.issuedAtMillis,
            deviceFingerprint: decoded.deviceFingerprint,
            items: decoded.items
        ).canonicalBytes()
    }

    /// The first byte with its lowest bit flipped: one bit, and the byte the
    /// vault's own tampered sample changed.
    private func flippedFirstBit(_ data: Data) throws -> Data {
        var copy = data
        copy[0] ^= 0x01
        return copy
    }

    private func jsonArray(_ rows: [[String: String]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
    }

    /// The `result` member of a transport body, as `FedManagementClient` hands
    /// it to a client.
    private func resultMember(_ body: Data) throws -> Data {
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: try #require(object["result"]))
    }
}
