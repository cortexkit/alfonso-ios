import CryptoKit
import Foundation

enum RecoveryFileFailure: String, Error {
    case invalidFile = "recovery_file_invalid"
    case invalidInput = "recovery_input_invalid"
}

struct RecoveryPasskeyFile {
    private static let tag = Data("ck-recovery-passkey/v1\n".utf8)
    private static let maxCredentialLength = 1023
    private static let prfLength = 32
    private static let idLength = 16
    private static let nonceLength = 24
    private static let sealedKeyLength = 48
    private static let fixedLength = tag.count + 2 + prfLength + idLength + nonceLength + sealedKeyLength
    static let maxFileLength = fixedLength + maxCredentialLength

    let credentialID: Data
    let prfInput: Data
    let recoveryKeyID: Data
    let nonce: Data
    let sealedKey: Data
    let associatedData: Data

    init(_ data: Data) throws(RecoveryFileFailure) {
        guard data.count > Self.fixedLength, data.count <= Self.maxFileLength, data.starts(with: Self.tag) else {
            throw .invalidFile
        }
        var index = data.startIndex + Self.tag.count
        let length = Int(data[index]) << 8 | Int(data[index + 1])
        guard (1...Self.maxCredentialLength).contains(length), data.count == Self.fixedLength + length else {
            throw .invalidFile
        }
        index += 2
        func take(_ count: Int) -> Data {
            let end = index + count
            defer { index = end }
            return Data(data[index..<end])
        }
        credentialID = take(length)
        prfInput = take(Self.prfLength)
        recoveryKeyID = take(Self.idLength)
        associatedData = Data(data[..<index])
        nonce = take(Self.nonceLength)
        sealedKey = take(Self.sealedKeyLength)
    }

    static func readImportedCopy(at url: URL) throws(RecoveryFileFailure) -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            // The picker imported a copy; the original stays where the person kept it.
            try? FileManager.default.removeItem(at: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw RecoveryFileFailure.invalidFile
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // Read one extra byte so a valid file followed by more data is refused too.
            let data = try handle.read(upToCount: maxFileLength + 1) ?? Data()
            return try Self(data)
        } catch {
            throw .invalidFile
        }
    }

    func open(prfOutput: SymmetricKey) throws(RecoveryFileFailure) -> Data {
        guard prfOutput.bitCount == Self.prfLength * 8 else { throw .invalidInput }
        var key: Data
        do {
            key = try XChaCha20Poly1305.open(sealedKey, key: Self.wrapKey(prfOutput), nonce: nonce,
                                             authenticating: associatedData)
        } catch {
            throw .invalidInput
        }
        let derivedID = Self.deriveKeyID(key)
        // Both ids have a fixed length. Compare every byte, including after a mismatch.
        guard zip(derivedID, recoveryKeyID).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else {
            key.resetBytes(in: key.startIndex..<key.endIndex)
            throw .invalidInput
        }
        return key
    }

    static func wrapKey(_ prfOutput: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: prfOutput, info: Data("claustrum/passkey-recovery/v1".utf8),
                               outputByteCount: 32)
    }

    static func deriveKeyID(_ key: Data) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key),
                               info: Data("claustrum/recovery-key-id/v1".utf8),
                               outputByteCount: idLength).withUnsafeBytes { Data($0) }
    }
}
