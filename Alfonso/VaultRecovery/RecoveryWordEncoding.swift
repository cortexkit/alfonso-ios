import CryptoKit
import Foundation

enum RecoveryWordEncoding {
    static let wordListURL = Bundle.main.url(forResource: "bip39-english", withExtension: "txt")
    private static let english: [String]? = {
        guard let wordListURL, let text = try? String(contentsOf: wordListURL, encoding: .utf8) else { return nil }
        let words = text.split(whereSeparator: \.isNewline).map(String.init)
        return words.count == 2048 ? words : nil
    }()

    static func words(for key: Data) throws(RecoveryFileFailure) -> [String] {
        guard key.count == 32, let english else { throw .invalidInput }
        let checksum = SHA256.hash(data: key).withUnsafeBytes { $0[0] }
        // Each 11-bit group indexes one word. The last eight bits come from the checksum.
        return (0..<24).map { word in
            var index = 0
            for position in (word * 11)..<((word + 1) * 11) {
                let byte = position < 256 ? key[key.startIndex + position / 8] : checksum
                index = index << 1 | Int((byte >> (7 - position % 8)) & 1)
            }
            return english[index]
        }
    }
}
