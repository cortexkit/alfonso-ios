import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ReplyStreamingTestsHelpers {
    static func recordedMessage() throws -> AgentTranscriptMessage {
            let url = TestFolders.fixtures.appendingPathComponent("phone-reader-head-rich-v1/64-exact-read.json")
            let digest = try #require(PushAppDelegate.richUIVersion?.catalog.digest)
            // Catalog 1.0's old digest is retired in this library. These tests
            // are about words that grow under the current catalog, not about a
            // retired stamp. Keep the pinned recording's bytes unchanged on disk.
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self).replacingOccurrences(
                of: "beb0904e8b402916d84d7609a8b06db30ac308f692dcc048db2dc1138cd0c986", with: digest)
            let object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            return try #require(AgentTranscriptDecoder.decode(result).messages.first)
        }

    static func message() throws -> AgentTranscriptMessage {
            var message = try recordedMessage()
            // Keep a block after the callout, so that the tests see one whole
            // component come behind another in the current catalog.
            let table = try #require(message.text.range(of: "<Table"))
            message.text.replaceSubrange(table.lowerBound..<message.text.endIndex,
                with: #"<LinkCard href="https://example.com/checks" title="Probe results" />"#)
            return message
        }

    static func display(_ message: AgentTranscriptMessage, text: String? = nil) -> TranscriptInFlightDisplay {
            TranscriptInFlightDisplay(
                text: text ?? message.text, messageID: message.messageID ?? "recorded", richUi: message.richUi)
        }
}
