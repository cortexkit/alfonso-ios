import CryptoKit
import Foundation
import Testing
@testable import Alfonso

private enum HexDecodingError: Error {
    case oddLength
    case invalidByte
}

extension Data {
    /// Decodes producer fields without converting malformed hex to empty data. An
    /// empty fallback could make a negative pass through truncation rather than
    /// the cryptographic condition its case claims to exercise.
    init(validatingHex hex: String) throws {
        guard hex.count.isMultiple(of: 2) else { throw HexDecodingError.oddLength }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw HexDecodingError.invalidByte
            }
            bytes.append(byte)
            index = next
        }
        self = Data(bytes)
    }
}
