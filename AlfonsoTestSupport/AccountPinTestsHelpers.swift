import Foundation
import Testing
@testable import Alfonso

enum AccountPinTestsHelpers {
    static func token(account: String) -> String {
            let claims = #"{"account_id":"\#(account)","token_id":"t","token_version":"1"}"#
            let encoded = Data(claims.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return "\(encoded).signature"
        }
}
