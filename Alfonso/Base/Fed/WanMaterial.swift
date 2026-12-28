import Foundation

/// Material the WAN (rendezvous + relay) path needs beyond the LAN dev
/// provisioning: the device token's hello-context claims and the account
/// signing-key pin.
///
/// The token's first dot-segment is base64url JSON claims — decoded exactly
/// like the reference client (fed-module decode_device_token_claims), never
/// interpreted beyond the three hello-context fields. The token REMAINS the
/// opaque bearer credential; nothing here validates or trusts its content.
package enum WanMaterial {
    package struct DeviceTokenClaims: Decodable {
        package let accountId: String
        package let tokenId: String
        package let tokenVersion: String

        package enum CodingKeys: String, CodingKey {
            case accountId = "account_id"
            case tokenId = "token_id"
            case tokenVersion = "token_version"
        }

        package init(accountId: String, tokenId: String, tokenVersion: String) {
            self.accountId = accountId
            self.tokenId = tokenId
            self.tokenVersion = tokenVersion
        }
    }

    /// Decodes the hello-context claims from a stored device token.
    package static func claims(fromDeviceToken token: String) throws -> DeviceTokenClaims {
        guard let body = token.split(separator: ".").first,
              let data = dataFromBase64URL(String(body))
        else {
            throw WanMaterialError.malformedToken
        }
        do {
            return try JSONDecoder().decode(DeviceTokenClaims.self, from: data)
        } catch {
            throw WanMaterialError.malformedToken
        }
    }

    /// base64url (no padding) → Data; used for token claims and pipe tokens.
    package static func dataFromBase64URL(_ text: String) -> Data? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        return Data(base64Encoded: base64)
    }

    /// base64url without padding.
    package static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 16 random bytes as 32 hex chars — the relay_open nonce shape.
    package static func mintNonceHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: .min ... .max)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

package enum WanMaterialError: Error, Equatable {
    case malformedToken
}
