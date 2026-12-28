import Foundation
import SubcFed
import Testing
@testable import Alfonso

extension SecretFlowIdentity {
    /// The identity every sample names.
    static var sample: SecretFlowIdentity {
        get throws {
            try SecretFlowIdentity(object: [
                "flow_id": "daily-fetch", "version": 7, "install_id": "install-A",
                "code_hash": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            ] as [String: Any])
        }
    }
}
