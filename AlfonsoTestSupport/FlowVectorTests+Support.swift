import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// basal's flow samples, as its real handlers serve them, recorded in its
/// repository at the annotated tag `flows-phone-v1.11` and copied here byte for
/// byte. The reply files are `result` values; the refusal files are the
/// `{error: {code, message}}` bodies a refusal arrives in.
enum FlowSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("flows-phone-v1")
    /// The next version's samples, with `allowed_actions`, pausing and resuming.
    static let next = folder.deletingLastPathComponent().appendingPathComponent("flows-phone-v1.13")
    /// The watch that sends only what changed.
    static let watch = folder.deletingLastPathComponent().appendingPathComponent("flows-overview-watch-v2")

    static func data(_ name: String, in folder: URL = folder) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A reply sample as the phone's client hands it to the decoders: wrapped
    /// in the transport's `result` envelope and passed through the client's
    /// own reply handling for `method`.
    static func served(_ name: String, method: FedOperation, in folder: URL = folder) throws -> Data {
        let result = try JSONSerialization.jsonObject(with: data(name, in: folder))
        let body = try JSONSerialization.data(withJSONObject: ["result": result])
        return try FedManagementClient.decodeReply(body: body, method: method.rawValue)
    }

    /// The error the phone's client raises for a refusal sample.
    static func refusal(_ name: String, method: FedOperation, in folder: URL = folder) throws -> any Error {
        do {
            _ = try FedManagementClient.decodeReply(body: data(name, in: folder), method: method.rawValue)
        } catch {
            return error
        }
        throw ManagementCallError(message: "\(name) decoded as a reply")
    }
}
