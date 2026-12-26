import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Both sides of the vault's published examples use invented keys. These
/// checks use only the phone's local codecs, not the Keychain or a live vault.
struct CatalogKeyDepositVectorTests {
    private struct Sample: Decodable {
        struct Bytes: Decodable {
            let utf8: String
            let hex: String

            func checked() throws -> Data {
                let bytes = Data(utf8.utf8)
                try #require(Hex.lowercase(bytes) == hex)
                return bytes
            }
        }

        struct Pair: Decodable {
            let sk_hex, pk_hex: String

            func key() throws -> Curve25519.KeyAgreement.PrivateKey {
                let bytes = try #require(Hex.data(sk_hex, length: 64))
                let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes)
                try #require(Hex.lowercase(key.publicKey.rawRepresentation) == pk_hex)
                return key
            }
        }

        struct Suite: Decodable {
            let phone, vault: Pair
            let info: Bytes
        }

        struct Request: Decodable {
            let method: String
            let params: [String: String]
        }

        let hpke: Suite
        let aad, plaintext: Bytes
        let request: Request
    }

    @Test(arguments: ["openai", "appstoreconnect"])
    func catalogSealsTheExactRecordedPlaintextAndBindsTheReviewReference(provider: String) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/key-deposit-v1/\(provider).json")
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file))
        let recordedParams = sample.request.params
        let plaintext = try sample.plaintext.checked()
        let input = try JSONDecoder().decode([String: String].self, from: plaintext)
        let material: CatalogKeyDeposit.Material
        if provider == "openai" {
            material = .apiKey(try #require(input["key"]))
        } else {
            material = .appStoreConnect(issuerID: try #require(input["issuer_id"]),
                                        keyID: try #require(input["key_id"]),
                                        privateKey: try #require(input["private_key"]))
        }
        let vault = try sample.hpke.vault.key()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: sample.hpke.phone.key().rawRepresentation)
        let memberID = try #require(recordedParams["member_id"])
        let target = try SecretDepositTarget(.init(memberID: memberID,
            keys: [.init(state: "current", keyID: "fixture", publicKey: vault.publicKey.rawRepresentation)]))
        let reference = try #require(provider == "openai" ? recordedParams["connect_ref"] : "install-card:02")
        let label = recordedParams["label"] ?? ""
        let prepared = try CatalogKeyDeposit.prepare(target: target, provider: provider, label: label,
            connectRef: reference, material: material, sender: sender)

        var metadata = recordedParams.filter { $0.key != "enc_b64url" && $0.key != "ciphertext_b64url" }
        let recordedID = try #require(recordedParams["deposit_id"])
        metadata["deposit_id"] = prepared.depositID
        metadata["connect_ref"] = reference
        #expect(CrockfordULID.isCanonical(prepared.depositID))
        #expect(prepared.request.filter { $0.key != "enc_b64url" && $0.key != "ciphertext_b64url" } == metadata)
        let recordedAAD = String(decoding: try sample.aad.checked(), as: UTF8.self)
        var expectedAAD = recordedAAD.replacingOccurrences(of: recordedID, with: prepared.depositID)
        if provider == "appstoreconnect" {
            // Only the low-level vector omits a reference; the Catalog seal must bind it first.
            expectedAAD = "{\"connect_ref\":\"install-card:02\"," + expectedAAD.dropFirst()
        }
        let aad = Data(expectedAAD.utf8)
        #expect(prepared.aad == aad)
        let encText = try #require(prepared.request["enc_b64url"])
        let ciphertextText = try #require(prepared.request["ciphertext_b64url"])
        let enc = try #require(Base64URL.decode(encText))
        let ciphertext = try #require(Base64URL.decode(ciphertextText))
        let opened = try SecretSealedBox.open(ciphertext, aad: aad, encapsulatedKey: enc, recipient: vault,
            sender: sender.publicKeyRawRepresentation, info: Data("ck-key-deposit/v1".utf8))
        #expect(opened == plaintext)
    }

    @Test func catalogTokensKeepTheirExactBoundaries() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/key-deposit-v1/openai.json")
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file))
        let vault = try sample.hpke.vault.key()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: sample.hpke.phone.key().rawRepresentation)
        let memberID = try #require(sample.request.params["member_id"])
        let target = try SecretDepositTarget(.init(memberID: memberID,
            keys: [.init(state: "current", keyID: "fixture", publicKey: vault.publicKey.rawRepresentation)]))
        func prepare(label: String?, connectRef: String = "catalog:fixture") throws {
            _ = try CatalogKeyDeposit.prepare(target: target, provider: "openai", label: label, connectRef: connectRef,
                                              material: .apiKey("invented"), sender: sender)
        }
        let longestLabel = String(String(repeating: "Az9.-_", count: 11).prefix(64))
        for label in [nil, "", "a", longestLabel] {
            #expect(throws: Never.self, "\(String(describing: label))") { try prepare(label: label) }
        }
        for label in [" ", "\t", " Work", "Work label", "Work:1", "Work/1", "Wörk", longestLabel + "a"] {
            #expect(throws: CatalogKeyDeposit.Fault.invalidLabel, "\(label.debugDescription)") { try prepare(label: label) }
        }
        let longestReference = String(repeating: "catalog:", count: 16)
        for reference in ["a", "catalog:Az9.-_", longestReference] {
            #expect(throws: Never.self, "\(reference.utf8.count) bytes") { try prepare(label: nil, connectRef: reference) }
        }
        for reference in ["", " ", "catalog key", "catalog/key", "catalogé", longestReference + "a"] {
            #expect(throws: CatalogKeyDeposit.Fault.invalidConnectRef, "\(reference.debugDescription)") {
                try prepare(label: nil, connectRef: reference)
            }
        }
    }

    @Test(arguments: ["openai", "appstoreconnect"])
    func thePhoneAndVaultAgreeOnBothDepositFormats(provider: String) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/key-deposit-v1/\(provider).json")
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file))
        let info = Data("ck-key-deposit/v1".utf8)
        try #require(try sample.hpke.info.checked() == info)
        let params = sample.request.params
        try #require(sample.request.method == "key.deposit" && params["provider"] == provider)
        let encText = try #require(params["enc_b64url"])
        let ciphertextText = try #require(params["ciphertext_b64url"])
        let enc = try #require(Base64URL.decode(encText))
        let ciphertext = try #require(Base64URL.decode(ciphertextText))
        let metadata = params.filter { $0.key != "enc_b64url" && $0.key != "ciphertext_b64url" }
        let required = ["deposit_id", "member_id", "provider"]
        let optional = provider == "openai" ? ["label", "connect_ref"] : []
        try #require(Set(metadata.keys) == Set(required + optional))
        let aad = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .withoutEscapingSlashes])
        try #require(try sample.aad.checked() == aad)
        let plaintext = try sample.plaintext.checked()
        let phone = try sample.hpke.phone.key()
        let vault = try sample.hpke.vault.key()
        func opened(_ body: Data, enc: Data, using info: Data) throws -> Data {
            try SecretSealedBox.open(body, aad: aad, encapsulatedKey: enc, recipient: vault,
                                     sender: phone.publicKey.rawRepresentation, info: info)
        }
        #expect(try opened(ciphertext, enc: enc, using: info) == plaintext)
        #expect(throws: SecretSealedBox.Fault.openFailed) {
            try opened(ciphertext, enc: enc, using: SecretModule.depositInfo)
        }
        // CryptoKit generates a new ephemeral key. Compare the opened bytes,
        // including whitespace and file line endings, not the two ciphertexts.
        let fresh = try SecretSealedBox.seal(plaintext, aad: aad, recipient: vault.publicKey.rawRepresentation,
                                             sender: phone, info: info)
        #expect(try opened(fresh.ciphertext, enc: fresh.enc, using: info) == plaintext)
    }
}
