import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

extension SecretPushTestsHelpers.Samples.Envelope {
    func secret() throws -> PushSecret {
        let psk = try #require(pskHex)
        return try #require(PushSecret(bytes: try Data(validatingHex: psk)))
    }
}
