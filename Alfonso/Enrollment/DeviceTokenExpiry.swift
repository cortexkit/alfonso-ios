import Foundation

/// The expiry claim decoded from a stored device token, or a malformed-token result.
enum DeviceTokenExpiry: Equatable {
    case expiry(Date)
    case malformed

    /// Reads the token's expiry for display and scheduling only; this unverified
    /// claim must never be used to authorize a request or treat a bearer as valid.
    static func decode(_ token: String) -> DeviceTokenExpiry {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let body = decodeBase64URL(parts[0]),
              decodeBase64URL(parts[1]) != nil,
              String(data: body, encoding: .utf8) != nil,
              let object = try? JSONSerialization.jsonObject(with: body),
              let claims = object as? [String: Any],
              let millisecondsText = claims["expires_at_ms"] as? String,
              !millisecondsText.isEmpty,
              millisecondsText.utf8.allSatisfy({ (48...57).contains($0) }),
              let milliseconds = UInt64(millisecondsText)
        else {
            return .malformed
        }

        return .expiry(Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }

    private static func decodeBase64URL(_ value: Substring) -> Data? {
        let bytes = value.utf8
        guard !bytes.isEmpty,
              bytes.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 45 || $0 == 95
              })
        else {
            return nil
        }

        let remainder = bytes.count % 4
        guard remainder != 1 else { return nil }

        let standardBase64 = String(value)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let paddedBase64 = standardBase64 + String(repeating: "=", count: (4 - remainder) % 4)
        guard let data = Data(base64Encoded: paddedBase64), base64URLString(data) == value else {
            return nil
        }
        return data
    }

    private static func base64URLString(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
