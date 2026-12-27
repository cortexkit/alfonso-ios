import CoreFoundation
import Foundation

enum StatementReadingFault: Error, Equatable {
    case invalid(String)
}

/// Strict field readers for signed statements. Integers reject booleans and
/// floating-point numbers, and texts must match their whole pattern, before
/// the statement's canonical bytes are checked.
enum StatementReading {
    static func integer(_ root: [String: Any], _ key: String, positive: Bool = false) throws(StatementReadingFault) -> Int64 {
        guard let n = root[key] as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(n), n.int64Value >= (positive ? 1 : 0),
              n.int64Value <= 9_007_199_254_740_991
        else { throw .invalid(key) }
        return n.int64Value
    }

    static func text(_ root: [String: Any], _ key: String, pattern: String) throws(StatementReadingFault) -> String {
        guard let text = root[key] as? String,
              text.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
        else { throw .invalid(key) }
        return text
    }

    static func hash(_ root: [String: Any], _ key: String) throws(StatementReadingFault) -> String {
        try text(root, key, pattern: "[0-9a-f]{64}")
    }
}
