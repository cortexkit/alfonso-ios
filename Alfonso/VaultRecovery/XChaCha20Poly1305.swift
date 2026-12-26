import CryptoKit
import Foundation

enum XChaCha20Poly1305 {
    static func seal(_ plaintext: Data, key: SymmetricKey, nonce: Data, authenticating header: Data) throws -> Data {
        guard nonce.count == 24, key.bitCount == 256 else { throw CryptoKitError.incorrectParameterSize }
        let subkey = hChaCha20(key: key, nonce: nonce.prefix(16))
        let shortNonce = try ChaChaPoly.Nonce(data: Data(repeating: 0, count: 4) + nonce.suffix(8))
        let box = try ChaChaPoly.seal(plaintext, using: subkey, nonce: shortNonce, authenticating: header)
        return box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: SymmetricKey, nonce: Data, authenticating header: Data) throws -> Data {
        guard nonce.count == 24, key.bitCount == 256, sealed.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        let subkey = hChaCha20(key: key, nonce: nonce.prefix(16))
        let shortNonce = try ChaChaPoly.Nonce(data: Data(repeating: 0, count: 4) + nonce.suffix(8))
        let box = try ChaChaPoly.SealedBox(nonce: shortNonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try ChaChaPoly.open(box, using: subkey, authenticating: header)
    }

    static func hChaCha20(key: SymmetricKey, nonce: Data) -> SymmetricKey {
        precondition(key.bitCount == 256 && nonce.count == 16)
        var state: [UInt32] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]
        state.reserveCapacity(16)
        key.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                state.append(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
        }
        nonce.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                state.append(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
        }
        for _ in 0..<10 {
            quarterRound(&state, 0, 4, 8, 12)
            quarterRound(&state, 1, 5, 9, 13)
            quarterRound(&state, 2, 6, 10, 14)
            quarterRound(&state, 3, 7, 11, 15)
            quarterRound(&state, 0, 5, 10, 15)
            quarterRound(&state, 1, 6, 11, 12)
            quarterRound(&state, 2, 7, 8, 13)
            quarterRound(&state, 3, 4, 9, 14)
        }
        // HChaCha takes the first and last rows without adding the starting state.
        var words: [UInt32] = []
        words.reserveCapacity(8)
        for index in [0, 1, 2, 3, 12, 13, 14, 15] { words.append(state[index].littleEndian) }
        defer {
            state.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
            words.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
        }
        return words.withUnsafeBytes { SymmetricKey(data: $0) }
    }

    private static func quarterRound(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        func rotate(_ word: UInt32, _ count: Int) -> UInt32 { word << count | word >> (32 - count) }
        x[a] = x[a] &+ x[b]; x[d] = rotate(x[d] ^ x[a], 16)
        x[c] = x[c] &+ x[d]; x[b] = rotate(x[b] ^ x[c], 12)
        x[a] = x[a] &+ x[b]; x[d] = rotate(x[d] ^ x[a], 8)
        x[c] = x[c] &+ x[d]; x[b] = rotate(x[b] ^ x[c], 7)
    }
}
