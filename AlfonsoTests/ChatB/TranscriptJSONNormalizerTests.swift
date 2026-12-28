import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct TranscriptJSONNormalizerTests {
    /// A Foundation string stored as UTF-16, as Foundation stores any string with
    /// a non-ASCII character. Swift reads such a string through `characterAtIndex:`
    /// and normalizes every character it compares or hashes.
    private static func foundationString(_ text: String) -> String {
        let units = Array(text.utf16)
        return NSString(characters: units, length: units.count) as String
    }

    /// On the phone, comparing transcript call keys took this slow path and
    /// stalled the main thread, so the normalizer hands back native copies.
    @Test func stringValuesComeBackAsNativeStrings() throws {
        let messageID = Self.foundationString("msg_é0123456789abcdefghij")
        let callKey = Self.foundationString("call_é0123456789abcdefghij")
        let name = Self.foundationString("a value with a non-ASCII é character")
        let providerValue = Self.foundationString("left exactly as the provider wrote it — é")
        // The premise: these strings are not native Swift storage.
        #expect(!messageID.isContiguousUTF8 && !callKey.isContiguousUTF8 && !providerValue.isContiguousUTF8)
        let raw: [String: Any] = ["messages": [[
            "message_id": messageID,
            "parts": [["type": "tool", "call_key": callKey, "names": [name],
                       "input": ["provider_owned_key": providerValue]]],
        ]]]

        let object = try #require(TranscriptJSONNormalizer.camelize(raw) as? [String: Any])
        let message = try #require((object["messages"] as? [[String: Any]])?.first)
        let normalizedID = try #require(message["messageId"] as? String)
        #expect(normalizedID == "msg_é0123456789abcdefghij")
        #expect(normalizedID.isContiguousUTF8)
        let part = try #require((message["parts"] as? [[String: Any]])?.first)
        #expect((part["callKey"] as? String)?.isContiguousUTF8 == true)
        #expect((part["names"] as? [String])?.allSatisfy(\.isContiguousUTF8) == true)
        // A tool part's input stays the provider's JSON, keys and all.
        let input = try #require(part["input"] as? [String: Any])
        #expect(input["provider_owned_key"] as? String == "left exactly as the provider wrote it — é")
    }
}
