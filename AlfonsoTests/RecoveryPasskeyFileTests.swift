import CryptoKit
import Foundation
import Testing
@testable import Alfonso

@Suite
struct RecoveryPasskeyFileTests {
    @Test func producerFileAndWrapKey() throws {
        let vectors = try RecoveryPasskeyVectors.load()
        let file = try RecoveryPasskeyFile(recoveryHex(vectors.outputs.fileHex))
        let prf = try vectors.prfOutput()
        #expect(file.credentialID == (try recoveryHex(vectors.inputs.credentialIDHex)))
        #expect(file.prfInput == (try recoveryHex(vectors.inputs.prfInputHex)))
        #expect(file.nonce == (try recoveryHex(vectors.inputs.nonceHex)))
        #expect(file.recoveryKeyID == (try recoveryHex(vectors.outputs.recoveryKeyID)))
        #expect(RecoveryPasskeyFile.wrapKey(prf) == (try SymmetricKey(data: recoveryHex(vectors.outputs.wrapKeyHex))))
        #expect(try file.open(prfOutput: prf) == recoveryHex(vectors.inputs.recoveryKeyHex))
    }

    @Test func allElevenProducerReaderCases() throws {
        let vectors = try RecoveryPasskeyVectors.load()
        try #require(vectors.readerCases.count == 11)
        let expectedKey = try recoveryHex(vectors.inputs.recoveryKeyHex)
        for (name, sample) in vectors.readerCases.sorted(by: { $0.key < $1.key }) {
            let data = try recoveryHex(sample.fileHex)
            let prf = try vectors.prfOutput(override: sample.prfOutputHex)
            do throws(RecoveryFileFailure) {
                let key = try RecoveryPasskeyFile(data).open(prfOutput: prf)
                #expect(sample.outcome == "opened", "\(name)")
                #expect(key == expectedKey, "\(name)")
            } catch let failure {
                #expect(failure.rawValue == sample.outcome, "\(name)")
            }
        }
    }

    @Test func importedCopyIsRemovedEvenWhenHuge() throws {
        let vectors = try RecoveryPasskeyVectors.load()
        let maximum = try recoveryHex(#require(vectors.readerCases["max_credential_id"]).fileHex)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try maximum.write(to: url)
        #expect(try RecoveryPasskeyFile.readImportedCopy(at: url).credentialID.count == 1023)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // A sparse file has a valid prefix, but extends far beyond the reader's limit.
        try maximum.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 1 << 30)
        try handle.close()
        #expect(throws: RecoveryFileFailure.invalidFile) { try RecoveryPasskeyFile.readImportedCopy(at: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // draft-irtf-cfrg-xchacha-03 §2.2.1
    @Test func hChaCha20BlockVector() throws {
        let key = SymmetricKey(data: Data(0..<32))
        let nonce = try recoveryHex("000000090000004a0000000031415927")
        let expected = try recoveryHex("82413b4227b27bfed30e42508a877d73a0f9e4d58a74a853c12ec41326d3ecdc")
        #expect(XChaCha20Poly1305.hChaCha20(key: key, nonce: nonce) == SymmetricKey(data: expected))
    }

    // draft-irtf-cfrg-xchacha-03 §A.3.1
    @Test func xChaCha20Poly1305Vector() throws {
        let key = SymmetricKey(data: Data(0x80...0x9f))
        let nonce = try recoveryHex("404142434445464748494a4b4c4d4e4f5051525354555657")
        let header = try recoveryHex("50515253c0c1c2c3c4c5c6c7")
        let sealed = try recoveryHex("""
            bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb
            731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452
            2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9
            21f9664c97637da9768812f615c68b13b52e
            c0875924c1c7987947deafd8780acf49
            """)
        let plain = try XChaCha20Poly1305.open(sealed, key: key, nonce: nonce, authenticating: header)
        #expect(String(decoding: plain, as: UTF8.self) == "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")
        #expect(throws: (any Error).self) {
            try XChaCha20Poly1305.open(sealed, key: key, nonce: nonce, authenticating: header + Data([0]))
        }
    }

    @Test func englishListAndRecoveryKeyVector() throws {
        let list = try Data(contentsOf: #require(RecoveryWordEncoding.wordListURL))
        #expect(Data(SHA256.hash(data: list)) == (try recoveryHex("2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda")))
        let words = String(decoding: list, as: UTF8.self).split(whereSeparator: \.isNewline)
        #expect(words.count == 2048)
        #expect(Set(words).count == 2048)

        let vector = try RecoveryKeyVectors.load()
        let key = try recoveryHex(vector.inputs.recoveryKeyHex)
        #expect(try RecoveryWordEncoding.words(for: key) == vector.outputs.words.split(separator: " ").map(String.init))
        #expect(RecoveryPasskeyFile.deriveKeyID(key) == (try recoveryHex(vector.outputs.recoveryKeyID)))
    }
}

struct RecoveryPasskeyVectors: Decodable {
    struct Inputs: Decodable {
        let credentialIDHex, nonceHex, prfInputHex, prfOutputHex, recoveryKeyHex: String
        enum CodingKeys: String, CodingKey {
            case credentialIDHex = "credential_id_hex", nonceHex = "nonce_hex", prfInputHex = "prf_input_hex"
            case prfOutputHex = "prf_output_hex", recoveryKeyHex = "recovery_key_hex"
        }
    }
    struct Outputs: Decodable {
        let fileHex, recoveryKeyID, wrapKeyHex: String
        enum CodingKeys: String, CodingKey {
            case fileHex = "file_hex", recoveryKeyID = "recovery_key_id", wrapKeyHex = "wrap_key_hex"
        }
    }
    struct ReaderCase: Decodable {
        let fileHex, outcome: String
        let prfOutputHex: String?
        enum CodingKeys: String, CodingKey {
            case fileHex = "file_hex", outcome, prfOutputHex = "prf_output_hex"
        }
    }
    let inputs: Inputs
    let outputs: Outputs
    let readerCases: [String: ReaderCase]
    enum CodingKeys: String, CodingKey { case inputs, outputs, readerCases = "reader_cases" }

    static func load() throws -> Self { try recoveryVectors("recovery-passkey-v1", as: Self.self) }

    func prfOutput(override hex: String? = nil) throws -> SymmetricKey {
        try SymmetricKey(data: recoveryHex(hex ?? inputs.prfOutputHex))
    }
}

struct RecoveryKeyVectors: Decodable {
    struct Inputs: Decodable {
        let recoveryKeyHex: String
        enum CodingKeys: String, CodingKey { case recoveryKeyHex = "recovery_key_hex" }
    }
    struct Outputs: Decodable {
        let words, recoveryKeyID: String
        enum CodingKeys: String, CodingKey { case words, recoveryKeyID = "recovery_key_id" }
    }
    let inputs: Inputs
    let outputs: Outputs
    static func load() throws -> Self { try recoveryVectors("recovery-key-v1", as: Self.self) }
}

private func recoveryVectors<T: Decodable>(_ set: String, as type: T.Type) throws -> T {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(set)/vectors.json")
    return try JSONDecoder().decode(type, from: Data(contentsOf: url))
}

func recoveryHex(_ hex: String) throws -> Data {
    let digits = Array(hex.filter { !$0.isWhitespace })
    try #require(digits.count.isMultiple(of: 2))
    return try Data(stride(from: 0, to: digits.count, by: 2).map {
        try #require(UInt8(String(digits[$0...$0 + 1]), radix: 16))
    })
}
