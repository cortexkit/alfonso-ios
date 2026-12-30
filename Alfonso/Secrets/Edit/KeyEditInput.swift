import Foundation
import SignedKit

/// Keeps one overwriteable copy of the input outside UIKit. Nothing from this buffer is encoded for the rules.
final class KeyEditInput {
    private var bytes: [UInt8] = []

    var isEmpty: Bool { bytes.isEmpty }

    func replace(with input: String, kind: KeyEditRules.Kind) -> KeyEditRules.Looked {
        clear()
        bytes = Array(input.utf8)
        return bytes.withUnsafeBytes { KeyEditRules.look($0, kind: kind) }
    }

    func clear() {
        _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
        bytes.removeAll(keepingCapacity: false)
    }

    deinit { clear() }

    func seal(
        _ material: KeyEditRules.Material, aad: Data, with seal: SecretVaultSession.KeyEditSeal
    ) throws -> SealedDeposit {
        var plain = bytes.withUnsafeBytes { field in
            switch material {
            case .apiKeyTrimAscii:
                let start = field.firstIndex { !Self.asciiWhitespace($0) } ?? field.endIndex
                let end = field.lastIndex { !Self.asciiWhitespace($0) }.map { $0 + 1 } ?? start
                return SecretFraming.depositPlaintext(fields: [UnsafeRawBufferPointer(rebasing: field[start..<end])])
            case let .login(username, codesAddress):
                return Data(username.utf8).withUnsafeBytes { user in
                    Data(codesAddress.utf8).withUnsafeBytes { codes in
                        SecretFraming.depositPlaintext(fields: [user, field, codes])
                    }
                }
            }
        }
        defer { plain.resetBytes(in: 0..<plain.count) }
        return try seal.sender.seal(plaintext: plain, aad: aad, recipientPublicKey: seal.target.publicKey)
    }

    private static func asciiWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (0x09...0x0A).contains(byte) || (0x0C...0x0D).contains(byte)
    }
}
