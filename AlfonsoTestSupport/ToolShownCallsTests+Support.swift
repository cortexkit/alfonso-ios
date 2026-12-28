import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The recorded replies in `Fixtures/phone-reader-tool-live-v2`: one command's
/// start record and live output while it runs, then its record and detail.
@MainActor enum ToolLiveSamples {
    static let harness = "broca"
    static let session = "alfonso:head"
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-tool-live-v2")
    static func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file + ".json")) }
    static func reply(_ file: String, _ operation: FedOperation) throws -> [String: Any] {
        try ToolDisplayWire.object(FedManagementClient.decodeReply(body: data(file), method: operation.rawValue))
    }
    static func messages() throws -> [AgentTranscriptMessage] {
        AgentTranscriptDecoder.decode(try reply("01-page", .sessionTranscriptPage)).messages
    }
    static func enqueue(_ file: String, for operation: FedOperation, on client: ToolDisplayFake) async throws {
        await client.enqueueBody(String(decoding: try data(file), as: UTF8.self), for: operation)
    }
    /// The view without its `call` facts, which come from the transcript.
    static func viewFacts(_ input: ToolCallTemplateInput) throws -> String {
        var view = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
        view.removeValue(forKey: "call")
        return try #require(ToolCallJSON.encode(view))
    }
}
