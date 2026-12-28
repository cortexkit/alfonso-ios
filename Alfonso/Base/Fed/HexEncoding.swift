import Foundation

/// Hex helpers for key material display/entry (device pubkey, peer pubkey).
/// Keys travel as 32-byte values; hex is the human-visible interchange form
/// used by the dev-provisioning path and the pairing docs.
package enum HexEncoding {
    package static func encode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    package static func decode(_ string: String) -> Data? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count % 2 == 0 else { return nil }
        var data = Data(capacity: trimmed.count / 2)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}
