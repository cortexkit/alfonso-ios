import Foundation

/// The one parser that turns a page's file path into the exact string the
/// page's manifest is keyed by. It is used both for the manifest's own keys and
/// for every URL the web view asks for, so the two can never disagree about
/// what a path means.
///
/// It fails closed: anything it is unsure of is refused. A refused request
/// path gets the same empty 404 as a missing one, and a manifest key it
/// refuses fails the whole manifest. It never decodes twice, never
/// expands `~`, never folds case and never applies Unicode normalization, so a
/// path that reaches a file is spelled byte for byte as the manifest spells it.
///
/// Deliberately not Equatable: Swift's `==` on strings would treat a composed
/// and a decomposed spelling as the same path. Compare `key`'s UTF-8 bytes.
struct PagePath: Sendable {
    /// The path's components, each decoded exactly once.
    let components: [String]

    /// The manifest key this path names: the components joined with `/`.
    var key: String { components.joined(separator: "/") }

    /// The path a request URL names, or nil when it is refused.
    ///
    /// Only the URL's percent-encoded path is read. The query and fragment
    /// play no part in choosing a file and are never sent to the computer.
    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        self.init(percentEncodedPath: components.percentEncodedPath)
    }

    /// Parses a URL's percent-encoded path: exactly one leading `/` is removed,
    /// the rest is split on `/`, and each component is percent-decoded once.
    init?(percentEncodedPath path: String) {
        guard path.hasPrefix("/") else { return nil }
        let rest = path.dropFirst()
        var decoded: [String] = []
        for raw in rest.split(separator: "/", omittingEmptySubsequences: false) {
            guard let component = Self.percentDecodeOnce(raw),
                  Self.isAllowedComponent(component)
            else { return nil }
            decoded.append(component)
        }
        guard !decoded.isEmpty else { return nil }
        components = decoded
    }

    /// Checks a manifest key, which is a plain path rather than a URL: it is
    /// split on `/` and each component must pass the same rules as a decoded
    /// URL component. A key that starts with `/` is absolute and refused.
    init?(manifestKey key: String) {
        guard !key.hasPrefix("/") else { return nil }
        var parts: [String] = []
        for part in key.split(separator: "/", omittingEmptySubsequences: false) {
            let component = String(part)
            guard Self.isAllowedComponent(component) else { return nil }
            parts.append(component)
        }
        guard !parts.isEmpty else { return nil }
        components = parts
    }

    /// This path as a URL's percent-encoded path: each component's bytes
    /// outside the unreserved set are escaped, and `/` separates components.
    /// Parsing the result gives back this path.
    var percentEncodedPath: String {
        "/" + components.map(Self.percentEncode).joined(separator: "/")
    }

    // MARK: Rules

    /// Whether one already-decoded component may name a file in a page.
    static func isAllowedComponent(_ component: String) -> Bool {
        // Empty components come from `//` or a trailing `/`; `.` and `..`
        // walk the tree; any dot-leading name is hidden or a walk in disguise.
        // Checked on bytes: `hasPrefix` compares characters, and a dot followed
        // by a combining mark is one character that isn't ".".
        guard let first = component.utf8.first, first != UInt8(ascii: ".") else { return false }
        for scalar in component.unicodeScalars {
            // A decoded separator would let one component stand for two, and a
            // backslash is a separator on Windows, where `\\server\share`
            // also names a file on another computer.
            if scalar == "/" || scalar == "\\" { return false }
            // NUL and every other control character, C0 and C1 alike.
            if scalar.properties.generalCategory == .control { return false }
        }
        // A drive letter (`C:`) anywhere would let a Windows reader treat the
        // path as absolute.
        let ascii = Array(component.utf8.prefix(2))
        if ascii.count == 2, ascii[1] == UInt8(ascii: ":"),
           (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(ascii[0])
            || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(ascii[0]) {
            return false
        }
        return true
    }

    /// Decodes `%XX` escapes once. A `%` not followed by two hex digits, or
    /// bytes that aren't valid UTF-8 once decoded, refuse the component.
    static func percentDecodeOnce(_ encoded: Substring) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(encoded.utf8.count)
        var iterator = encoded.utf8.makeIterator()
        while let byte = iterator.next() {
            guard byte == UInt8(ascii: "%") else {
                bytes.append(byte)
                continue
            }
            guard let high = iterator.next().flatMap(hexValue),
                  let low = iterator.next().flatMap(hexValue)
            else { return nil }
            bytes.append(high << 4 | low)
        }
        return String(validating: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    private static func percentEncode(_ component: String) -> String {
        var out = ""
        for byte in component.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."),
                 UInt8(ascii: "_"), UInt8(ascii: "~"):
                out.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}
