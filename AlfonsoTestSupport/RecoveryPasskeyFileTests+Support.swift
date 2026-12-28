import CryptoKit
import Foundation
import Testing
@testable import Alfonso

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
    let url = TestFolders.fixtures.appendingPathComponent("\(set)/vectors.json")
    return try JSONDecoder().decode(type, from: Data(contentsOf: url))
}

func recoveryHex(_ hex: String) throws -> Data {
    let digits = Array(hex.filter { !$0.isWhitespace })
    try #require(digits.count.isMultiple(of: 2))
    return try Data(stride(from: 0, to: digits.count, by: 2).map {
        try #require(UInt8(String(digits[$0...$0 + 1]), radix: 16))
    })
}
