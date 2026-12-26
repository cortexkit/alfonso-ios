import CryptoKit
import Foundation
@testable import Alfonso

/// Loads the sealed-payload corpus produced by the Rust implementation.
///
/// CryptoKit chooses an ephemeral HPKE key internally, so this client cannot
/// regenerate deterministic producer bytes. Opening the producer's checked-in
/// envelopes is therefore the cross-implementation conformance boundary.
enum PushVectorCorpus {

    struct Corpus: Decodable, Equatable {
        let metadata: Metadata
        let keys: Keys
        let plaintextUTF8: String
        let cases: [VectorCase]

        private enum CodingKeys: String, CodingKey {
            case metadata = "corpus_meta"
            case keys
            case plaintextUTF8 = "plaintext_utf8"
            case cases
        }
    }

    struct Metadata: Decodable, Equatable {
        let authInfoUTF8: String
        let keyIDDerivation: String
        let keyIDLength: Int
        let producer: String
        let senderKeyProvenance: String
        let specification: String
        let suite: Suite
        let vectorSetVersion: Int
        let versions: Versions

        private enum CodingKeys: String, CodingKey {
            case authInfoUTF8 = "auth_info_utf8"
            case keyIDDerivation = "key_id_derivation"
            case keyIDLength = "key_id_len"
            case producer
            case senderKeyProvenance = "sender_key_provenance"
            case specification = "spec"
            case suite
            case vectorSetVersion = "vector_set_version"
            case versions
        }
    }

    struct Suite: Decodable, Equatable {
        let authenticatedEncryptionID: Int
        let keyDerivationID: Int
        let keyEncapsulationID: Int

        private enum CodingKeys: String, CodingKey {
            case authenticatedEncryptionID = "aead_id"
            case keyDerivationID = "kdf_id"
            case keyEncapsulationID = "kem_id"
        }
    }

    struct Versions: Decodable, Equatable {
        let authenticated: UInt8
        let base: UInt8

        private enum CodingKeys: String, CodingKey {
            case authenticated = "auth"
            case base
        }
    }

    struct Keys: Decodable, Equatable {
        let imposter: KeyPair
        let macSender: KeyPair
        let phoneRecipient: KeyPair

        private enum CodingKeys: String, CodingKey {
            case imposter
            case macSender = "mac_sender"
            case phoneRecipient = "phone_recipient"
        }
    }

    struct KeyPair: Decodable, Equatable {
        let keyIDHex: String?
        let publicKeyHex: String
        let privateKeyHex: String

        private enum CodingKeys: String, CodingKey {
            case keyIDHex = "key_id_hex"
            case publicKeyHex = "pk_hex"
            case privateKeyHex = "sk_hex"
        }
    }

    struct VectorCase: Decodable, Equatable {
        let name: String
        let envelopeHex: String
        let expectation: Expectation
        let openAs: OpenMode
        let expectedSenderPublicKeyHex: String?
        let note: String

        private enum CodingKeys: String, CodingKey {
            case name
            case envelopeHex = "envelope_hex"
            case expectation = "expect"
            case openAs = "open_as"
            case expectedSenderPublicKeyHex = "expected_sender_pubkey_hex"
            case note
        }
    }

    enum Expectation: String, Decodable, Equatable {
        case opens
        case malformed
        case keyIDMismatch = "key_id_mismatch"
        case modeMismatch = "mode_mismatch"
    }

    enum OpenMode: String, Decodable, Equatable {
        case authenticated = "auth"
        case base
    }

    /// The cases are transcribed independently of the decoded array because a set
    /// derived from the file cannot notice a dropped vector. Both missing and new
    /// names require the harness and producer to be reconciled deliberately.
    static let requiredCaseNames: Set<String> = [
        "ep-valid-auth-mode",
        "ep-reject-key-id-mismatch",
        "ep-valid-base-mode-downgrade",
        "ep-reject-mode-confusion-v1-as-auth",
        "ep-reject-cross-role-mac",
        "ep-reject-mode-confusion-auth-as-v1",
        "ep-reject-cross-role-phone-self",
        "ep-reject-tampered-ciphertext",
        "ep-reject-wrong-sender-static",
    ]

    enum Load: Equatable {
        case absent
        case valid(Corpus)
    }

    /// Reject changes to the held corpus before running conformance assertions.
    static let expectedSHA256 = "b05e1b6018ad87a9e79650ecb048b773a9405659810a3dab1a52ac2ace548f9f"

    /// A corpus file whose bytes are not the pinned ones.
    struct PinMismatch: Error, CustomStringConvertible, Equatable {
        let path: String
        let expected: String
        let found: String

        var description: String {
            "the sealed-payload corpus at \(path) has SHA-256 \(found), but the pinned digest is "
                + "\(expected). The corpus changed; re-pin it on purpose, by updating "
                + "PushVectorCorpus.expectedSHA256 after reviewing the producer's change, "
                + "rather than letting the push tests follow it silently."
        }
    }

    static var url: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push-seal-v3/push-sealed-payload.json")
    }

    /// Loads the corpus, refusing a file that isn't the pinned one
    /// (`expectedSHA256`) before decoding anything from it.
    static func load(file: URL = PushVectorCorpus.url) throws -> Load {
        guard FileManager.default.fileExists(atPath: file.path) else { return .absent }
        let data = try Data(contentsOf: file)
        let found = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard found == expectedSHA256 else {
            throw PinMismatch(path: file.path, expected: expectedSHA256, found: found)
        }
        return .valid(try JSONDecoder().decode(Corpus.self, from: data))
    }
}
