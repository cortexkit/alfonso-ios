import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

@Suite struct FleetKeyListTests {
    private struct Samples: Decodable {
        struct Root: Decodable {
            let key_id: String
            let public_key: String

            func trust() throws -> FleetKeyList.Trust {
                try .init(keyID: key_id, publicKey: #require(HexEncoding.decode(public_key)))
            }
        }

        struct Check: Decodable {
            let name: String
            let expected: String
            let sha256: String?
        }

        struct Transition: Decodable {
            let previous: String
            let candidate: String
            let reader: String
            let issuer: String
        }

        struct Lookup: Decodable {
            let list: String
            let purpose: String
            let key_id: String
            let result: String
        }

        struct Use: Decodable {
            let list: String
            let use: String
            let purpose: String
            let key_id: String
            let evidence: Evidence?
            let expected: String
        }

        struct Evidence: Decodable {
            let seq: UInt64?
            let kind: String?
            let sha256: String?
            let release: UInt64?
            let state_hash: String?
            let snapshot_sha256: String?
            let history_sha256: String?

            func history() throws -> FleetKeyList.HistoryEvidence {
                if let seq, let sha256 {
                    return try .sequence(.init(sequence: seq, sha256: #require(HexEncoding.decode(sha256))))
                }
                if let kind, let sha256 {
                    return try .catalog(.init(kind: #require(FleetKeyList.CatalogProof.Kind(rawValue: kind)),
                                              sha256: #require(HexEncoding.decode(sha256))))
                }
                let state = try #require(state_hash)
                let snapshot = try #require(snapshot_sha256)
                let history = try #require(history_sha256)
                return try .models(.init(release: #require(release), stateHash: #require(HexEncoding.decode(state)),
                                         snapshotSHA256: #require(HexEncoding.decode(snapshot)),
                                         historySHA256: #require(HexEncoding.decode(history))))
            }
        }

        struct Storage: Decodable {
            let bundle: String
            let stored: String?
            let known: Bool
            let expected: String
        }

        struct RootCheck: Decodable {
            let list: String
            let trust: Root
            let expected: String
        }

        struct BundleCertificate: Decodable {
            let list: String
            let issuer: String
            let statement: [String: JSONValue]
            let signature: String
            let evidence: Evidence
        }

        let trust: Root
        let envelopes: [String: String]
        let checks: [Check]
        let transitions: [Transition]
        let lookups: [Lookup]
        let uses: [Use]
        let storage: [Storage]
        let roots: [RootCheck]
        let bundle: BundleCertificate

        static func load() throws -> Self {
            let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/fleet-keys-v1/vectors.json")
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
        }

        func bytes(_ name: String) throws -> Data {
            try Data(#require(envelopes[name]).utf8)
        }

        func list(_ name: String) throws -> FleetKeyList {
            try FleetKeyList.verify(bytes(name), trust: trust.trust())
        }
    }

    private struct ReferenceEnvelope: Decodable { let document: String }

    private struct ReferenceList: Decodable {
        struct Entry: Decodable {
            let purpose: String
            let key_id: String
            let public_key: String
            let state: String
            let cutoff: JSONValue?
        }

        let seq: UInt64
        let issued_at: String
        let keys: [Entry]
    }

    @Test func envelopes() throws {
        let samples = try Samples.load()
        let trust = try samples.trust.trust()
        #expect(Set(samples.checks.map(\.name)) == Set(samples.envelopes.keys))
        #expect(samples.checks.count == samples.envelopes.count)
        for check in samples.checks {
            let name = check.name
            let bytes = try samples.bytes(name)
            switch check.expected {
            case "valid":
                let verified = try FleetKeyList.verify(bytes, trust: trust)
                #expect(HexEncoding.encode(verified.documentSHA256) == check.sha256, "\(name)")
                #expect(verified.envelope == bytes, "\(name)")
                let reference = try JSONDecoder().decode(ReferenceEnvelope.self, from: bytes)
                let document = Data(reference.document.utf8)
                #expect(verified.document == document, "\(name)")
                let decoded = try JSONDecoder().decode(ReferenceList.self, from: document)
                #expect(verified.sequence == decoded.seq, "\(name)")
                #expect(verified.issuedAt == decoded.issued_at, "\(name)")
                #expect(verified.entries.count == decoded.keys.count, "\(name)")
                for (entry, expected) in zip(verified.entries, decoded.keys) {
                    #expect(entry.identity.purpose == expected.purpose && entry.identity.keyID == expected.key_id, "\(name)")
                    #expect(HexEncoding.encode(entry.publicKey) == expected.public_key, "\(name)")
                    #expect(entry.state.rawValue == expected.state, "\(name)")
                    try expectCutoff(entry.cutoff, matches: expected.cutoff, in: name)
                }
            case "reject":
                let refusal = try #require(Self.envelopeRefusals[name])
                #expect(throws: refusal, "\(name)") { try FleetKeyList.verify(bytes, trust: trust) }
            default: Issue.record("Unknown expected verdict for \(name): \(check.expected)")
            }
        }
    }

    private static let envelopeRefusals: [String: FleetKeyList.Refusal] = [
        "bad-format": .unsupportedFormat,
        "bad-day": .issuedAt, "not-utc": .issuedAt,
        "zero-seq": .documentJSON(.invalidInteger), "unsafe-seq": .documentJSON(.invalidInteger),
        "string-seq": .sequence, "exponent": .documentJSON(.invalidInteger),
        "opaque-fraction": .documentJSON(.invalidInteger), "opaque-zero": .documentJSON(.invalidInteger),
        "opaque-negative": .documentJSON(.invalidInteger), "duplicate-member": .documentJSON(.duplicateMember),
        "extra-field": .documentShape, "empty": .emptyKeys, "duplicate-id": .duplicateIdentity,
        "shared-key": .reusedPublicKey, "root-as-signer": .rootUsedAsSigner, "uppercase-key": .publicKey,
        "unknown-state": .state, "active-cutoff": .cutoff, "null-cutoff": .cutoff, "incomplete-cutoff": .cutoff,
        "device-cutoff": .cutoff, "peer-cutoff": .cutoff, "index-cutoff": .cutoff, "wrong-kind": .cutoff,
        "two-issuers": .multipleActivePublisherIssuers, "unsorted": .cutoff, "repeat-hash": .cutoff,
        "incomplete-history": .cutoff, "wrong-root": .wrongRoot, "unsigned-newline": .invalidSignature,
        "wrong-signature": .invalidSignature, "duplicate-envelope-member": .envelopeJSON(.duplicateMember),
        "invalid-point-small-order": .publicKey, "invalid-point-noncanonical": .publicKey,
        "invalid-point-off-curve": .publicKey, "invalid-point-retired": .publicKey,
        "invalid-point-unknown-purpose": .publicKey,
    ]

    private func expectCutoff(_ cutoff: FleetKeyList.Cutoff?, matches expected: JSONValue?, in name: String) throws {
        switch cutoff {
        case nil: #expect(expected == nil, "\(name)")
        case .sequence(let proof):
            #expect(expected == .object(["seq": .number(Double(proof.sequence)),
                                        "sha256": .string(HexEncoding.encode(proof.sha256))]), "\(name)")
        case .catalog(let proofs):
            let values: [JSONValue] = proofs.map {
                .object(["kind": .string($0.kind.rawValue), "sha256": .string(HexEncoding.encode($0.sha256))])
            }
            #expect(expected == .array(values), "\(name)")
        case .models(let checkpoint):
            #expect(expected == .object([
                "release": .number(Double(checkpoint.release)), "state_hash": .string(HexEncoding.encode(checkpoint.stateHash)),
                "snapshot_sha256": .string(HexEncoding.encode(checkpoint.snapshotSHA256)),
                "history_sha256": .string(HexEncoding.encode(checkpoint.historySHA256)),
            ]), "\(name)")
        case .opaque(let value):
            let bytes = try JSONEncoder().encode(#require(expected))
            #expect(try FleetKeyListJSON.parse(bytes) == value, "\(name)")
        }
    }

    @Test func transitions() throws {
        let samples = try Samples.load()
        for sample in samples.transitions {
            let label = "\(sample.previous) -> \(sample.candidate)"
            let old = try samples.list(sample.previous)
            let next = try samples.list(sample.candidate)
            if sample.reader == "reject" {
                let refusal = try #require(Self.transitionRefusals[label])
                #expect(throws: refusal, "\(label)") { try next.transition(from: old) }
                #expect(sample.issuer == "reject", "\(label)")
            } else {
                let transition = try next.transition(from: old)
                #expect(transition.rawValue == sample.reader, "\(label)")
                // The phone doesn't issue lists. The issuer vector differs only
                // when a reader advances across a gap in list sequence numbers.
                let issuer = transition == .advance && next.sequence - old.sequence != 1 ? "reject" : transition.rawValue
                #expect(issuer == sample.issuer, "\(label)")
            }
        }
    }

    private static let transitionRefusals: [String: FleetKeyList.TransitionRefusal] = [
        "one -> signed-whitespace": .sequenceConflict,
        "compromised -> retired": .lowerSequence,
        "one -> clock-back": .earlierIssueTime,
        "one -> rebound": .reboundIdentity,
        "closed -> omitted": .missingIdentity,
        "closed -> revived": .stateRegression,
        "closed -> different-cutoff": .cutoffWidened,
        "compromised -> different-cutoff": .cutoffWidened,
        "shrink -> widen": .cutoffWidened,
        "opaque-one -> opaque-different": .cutoffWidened,
        "opaque-one -> opaque-reorder": .cutoffWidened,
        "unknown-cutoff -> unknown-change": .cutoffWidened,
        "compromised -> skip-retired": .stateRegression,
        "no-history -> compromised": .cutoffWidened,
    ]

    @Test func lookups() throws {
        let samples = try Samples.load()
        for sample in samples.lookups {
            let list = try samples.list(sample.list)
            let result = list.strongestUse(purpose: sample.purpose, keyID: sample.key_id)
            #expect(result.rawValue == sample.result, "\(sample.list): \(sample.purpose)/\(sample.key_id)")
        }
    }

    @Test func signerUses() throws {
        let samples = try Samples.load()
        for (index, sample) in samples.uses.enumerated() {
            let list = try samples.list(sample.list)
            let purpose = try #require(FleetKeyList.Purpose(rawValue: sample.purpose))
            let use: FleetKeyList.SignerUse
            switch sample.use {
            case "new": use = .new
            case "installed-peer": use = .installedPeer
            case "history": use = try .history(#require(sample.evidence).history())
            default: Issue.record("Unknown use in vector \(index + 1): \(sample.use)"); continue
            }
            let label = "Use \(index + 1): \(sample.list) \(sample.use) \(sample.purpose)/\(sample.key_id)"
            if sample.expected == "allow" {
                let key = try list.eligibleKey(purpose: purpose, keyID: sample.key_id, for: use)
                let document = try JSONDecoder().decode(ReferenceList.self, from: list.document)
                let expected = try #require(document.keys.first { $0.purpose == sample.purpose && $0.key_id == sample.key_id })
                #expect(HexEncoding.encode(key) == expected.public_key, "\(label)")
            } else {
                let refusal = try #require(FleetKeyList.SignerRefusal(rawValue: sample.expected))
                #expect(throws: refusal, "\(label)") { try list.eligibleKey(purpose: purpose, keyID: sample.key_id, for: use) }
            }
        }
    }

    @Test func startupStorage() throws {
        let samples = try Samples.load()
        let trust = try samples.trust.trust()
        for (index, sample) in samples.storage.enumerated() {
            let bundle = try samples.bytes(sample.bundle)
            let stored: FleetKeyList.StoredCopy = sample.known ? try .known(sample.stored.map(samples.bytes)) : .neverStored
            if sample.expected == "local_state_damaged" {
                #expect(throws: FleetKeyList.StartupRefusal.localStateDamaged, "Storage \(index + 1)") {
                    try FleetKeyList.selectOffline(bundle: bundle, stored: stored, trust: trust)
                }
            } else {
                let selected = try FleetKeyList.selectOffline(bundle: bundle, stored: stored, trust: trust)
                #expect(try selected.envelope == samples.bytes(sample.expected), "Storage \(index + 1)")
            }
        }
    }

    @Test func rootBinding() throws {
        let samples = try Samples.load()
        for sample in samples.roots {
            let bytes = try samples.bytes(sample.list)
            let trust = try sample.trust.trust()
            let refusal: FleetKeyList.Refusal
            switch sample.expected {
            case "wrong_root": refusal = .wrongRoot
            case "reject": refusal = .invalidSignature
            default: Issue.record("Unknown root verdict: \(sample.expected)"); continue
            }
            #expect(throws: refusal, "\(sample.list): \(sample.trust.key_id)") {
                try FleetKeyList.verify(bytes, trust: trust)
            }
        }
    }

    @Test func starterBundleCertificate() throws {
        let samples = try Samples.load()
        let bundle = samples.bundle
        let list = try samples.list(bundle.list)
        let statement = bundle.statement
        #expect(statement["schema"] == .string("ck-key-cert/v1"))
        var signingInput = Data("ck-key-cert/v1".utf8)
        signingInput.append(0)
        signingInput.append(contentsOf: DeviceRecordVerifier.canonicalJSON(statement).utf8)
        let signature = try #require(HexEncoding.decode(bundle.signature))
        let proof = FleetKeyList.CatalogProof(kind: .publisherCert,
                                              sha256: EnrollmentSignature.sha256(signingInput + signature))
        #expect(try bundle.evidence.history() == .catalog(proof))
        let key = try list.eligibleKey(purpose: .publisherCert, keyID: bundle.issuer, for: .history(.catalog(proof)))
        let issuer = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        #expect(issuer.isValidSignature(signature, for: signingInput))
        #expect(throws: FleetKeyList.SignerRefusal.notActive) {
            try list.eligibleKey(purpose: .publisherCert, keyID: bundle.issuer, for: .new)
        }
    }

    @Test func jsonBoundaryRules() throws {
        typealias JSON = FleetKeyListJSON
        #expect(throws: JSON.Failure.invalidUTF8) { try JSON.parse(Data([0x22, 0xff, 0x22])) }
        #expect(throws: JSON.Failure.byteOrderMark) { try JSON.parse(Data([0xef, 0xbb, 0xbf, 0x7b, 0x7d])) }
        for text in [#""\ud800""#, #""\udfff""#, #""\ud800\u0000""#, "{} []", "[1,]", "[01]"] {
            #expect(throws: JSON.Failure.self, "\(text)") { try JSON.parse(Data(text.utf8)) }
        }
        let scalars = "\u{00e9}e\u{0301}😃"
        #expect(try JSON.parse(Data(#""\u00e9e\u0301\ud83d\ude03""#.utf8)) == .string(Data(scalars.utf8)))
        #expect(try JSON.parse(Data(#"{"\u00e9":1,"e\u0301":2}"#.utf8)) != JSON.parse(Data(#"{"\u00e9":1}"#.utf8)))
        #expect(throws: JSON.Failure.duplicateMember) {
            try JSON.parse(Data(#"{"😃":1,"\ud83d\ude03":2}"#.utf8))
        }
        let depth16 = String(repeating: "[", count: 16) + "1" + String(repeating: "]", count: 16)
        _ = try JSON.parse(Data(depth16.utf8))
        #expect(throws: JSON.Failure.depthLimit) { try JSON.parse(Data(("[" + depth16 + "]").utf8)) }
    }

    @Test func verifiesBeforeReadingDocumentAndEnforcesByteLimits() throws {
        let samples = try Samples.load()
        let trust = try samples.trust.trust()
        #expect(throws: FleetKeyList.Refusal.envelopeTooLarge) {
            try FleetKeyList.verify(Data(repeating: 0x20, count: 1_048_577), trust: trust)
        }
        let encoder = JSONEncoder()
        let envelope = try JSONDecoder().decode([String: String].self, from: samples.bytes("one"))
        var changed = envelope
        changed["document"] = String(repeating: " ", count: 262_145)
        let tooLong = try encoder.encode(changed)
        #expect(throws: FleetKeyList.Refusal.documentTooLarge) { try FleetKeyList.verify(tooLong, trust: trust) }
        changed["document"] = "not JSON"
        let unsignedInvalidDocument = try encoder.encode(changed)
        #expect(throws: FleetKeyList.Refusal.invalidSignature) {
            try FleetKeyList.verify(unsignedInvalidDocument, trust: trust)
        }
    }

    @Test func invalidTrustedRootIsRefusedAsAKeyError() throws {
        let samples = try Samples.load()
        let bytes = try samples.bytes("one")
        let invalid = try JSONDecoder().decode(ReferenceEnvelope.self, from: samples.bytes("invalid-point-small-order"))
        let document = try JSONDecoder().decode(ReferenceList.self, from: Data(invalid.document.utf8))
        let point = try #require(document.keys.first?.public_key)
        let root = try FleetKeyList.Trust(keyID: samples.trust.key_id, publicKey: #require(HexEncoding.decode(point)))
        #expect(throws: FleetKeyList.Refusal.invalidRootKey) { try FleetKeyList.verify(bytes, trust: root) }
    }
}
