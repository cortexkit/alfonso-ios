import Foundation
import SubcChatAskSupport

/// Transcript metadata uses the app's usual key normalization. A tool part's
/// projected input is provider-owned JSON: renaming its keys would also break
/// the JSON Pointers in inputTruncatedFields.
///
/// It also copies every key and string value into native Swift storage.
/// JSONSerialization hands back Foundation strings, which Swift compares and
/// hashes through a slow path that normalizes each character. A long chat
/// compares and hashes its ids and call keys thousands of times per update,
/// so those strings stalled the main thread on the phone.
enum TranscriptJSONNormalizer {
    static func camelize(_ object: Any) -> Any {
        var normalizedKeys: [String: String] = [:]
        func key(_ raw: String) -> String {
            if let cached = normalizedKeys[raw] { return cached }
            let one = JSONKeyNormalizer.camelize([raw: NSNull()]) as? [String: Any]
            let normalized = native(one?.keys.first ?? raw)
            normalizedKeys[raw] = normalized
            return normalized
        }
        func value(_ raw: Any) -> Any {
            if let string = raw as? String { return native(string) }
            if let array = raw as? [Any] { return array.map(value) }
            guard let fields = raw as? [String: Any] else { return JSONKeyNormalizer.camelize(raw) }
            let isTool = fields["type"] as? String == "tool"
            var normalized: [String: Any] = [:]
            for (name, member) in fields {
                // Keys in the turn map are message IDs, not field names.
                if (isTool && name == "input" || name == "turnSaid"), member is [String: Any] {
                    normalized[key(name)] = member
                } else {
                    normalized[key(name)] = value(member)
                }
            }
            return normalized
        }
        return value(object)
    }

    static func native(_ string: String) -> String {
        var copy = string
        copy.makeContiguousUTF8()
        return copy
    }
}
