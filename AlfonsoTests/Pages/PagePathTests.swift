import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The page path rule: one fail-closed parser for manifest keys and request
/// URLs alike.
struct PagePathTests {
    /// The UTF-8 bytes of the key a percent-encoded path parses to, or nil
    /// when it is refused. Bytes, because Swift's `==` on strings treats
    /// composed and decomposed spellings as equal and would hide a
    /// normalization.
    private func keyBytes(_ path: String) -> [UInt8]? {
        PagePath(percentEncodedPath: path).map { Array($0.key.utf8) }
    }

    @Test func plainPathsParseToTheirComponents() {
        #expect(PagePath(percentEncodedPath: "/index.html")?.components == ["index.html"])
        #expect(PagePath(percentEncodedPath: "/css/site/style.css")?.key == "css/site/style.css")
        #expect(PagePath(percentEncodedPath: "/a%20b.html")?.key == "a b.html")
        #expect(PagePath(percentEncodedPath: "/caf%C3%A9.html")?.key == "café.html")
    }

    @Test(arguments: [
        // Double encoding decodes once, to a literal percent sign.
        ("/%252e%252e/secret", "%2e%2e/secret"),
        ("/%2561.html", "%61.html"),
        ("/a%252Fb", "a%2Fb"),
        // A tilde is a name, never a home directory.
        ("/~/notes.html", "~/notes.html"),
        ("/%7Euser/x", "~user/x"),
    ])
    func percentDecodingHappensExactlyOnce(path: String, key: String) {
        #expect(keyBytes(path) == Array(key.utf8))
    }

    @Test(arguments: [
        "/a%2fb", "/a%2Fb",             // encoded slash
        "/a%5cb", "/a%5Cb", "/a\\b",    // backslash, encoded or not
        "/%5c%5cserver/share",          // UNC
    ])
    func decodedSeparatorsAreRefused(path: String) {
        #expect(keyBytes(path) == nil)
    }

    @Test(arguments: [
        "/a%00b", "/%00", "/a%0Ab", "/a%0d", "/a%09b", "/a%7F", "/a%1Bb",
        "/a%C2%85b",  // NEL, a C1 control character
    ])
    func nulAndControlCharactersAreRefused(path: String) {
        #expect(keyBytes(path) == nil)
    }

    @Test(arguments: [
        "/..", "/a/../b", "/.", "/a/./b",
        "/%2e%2e", "/%2E%2E/x", "/a/%2e%2e/b", "/%2e", "/.%2e", "/%2e.",
    ])
    func dotSegmentsAreRefusedEncodedOrNot(path: String) {
        #expect(keyBytes(path) == nil)
    }

    @Test(arguments: ["/.git/config", "/a/.env", "/%2egit/HEAD", "/.hidden.html", "/.%CC%81x"])
    func dotLeadingSegmentsAreRefused(path: String) {
        #expect(keyBytes(path) == nil)
    }

    @Test(arguments: [
        "", "/", "index.html",          // no path, or no leading slash
        "//a", "//server/share",        // a second leading slash is an empty component
        "/a//b", "/a/",                 // empty components
        "/C:/x", "/c:", "/c%3A/x", "/a/C:x",  // drive letters
    ])
    func emptyAbsoluteAndDrivePathsAreRefused(path: String) {
        #expect(keyBytes(path) == nil)
    }

    @Test(arguments: ["/%zz", "/%2", "/a%", "/%g0", "/%%41"])
    func malformedEscapesAreRefused(path: String) {
        #expect(keyBytes(path) == nil)
    }

    @Test(arguments: ["/%FF", "/%C3", "/%C3%28", "/%ED%A0%80", "/%F8%88%80%80%80"])
    func invalidUTF8IsRefused(path: String) {
        #expect(keyBytes(path) == nil)
    }

    /// NFC and NFD spellings of the same name stay distinct: nothing is
    /// normalized, so each matches only the key spelled the same way.
    @Test func composedAndDecomposedSpellingsStayDistinct() {
        let composed = keyBytes("/%C3%A9.html")
        let decomposed = keyBytes("/e%CC%81.html")
        #expect(composed == [0xC3, 0xA9] + Array(".html".utf8))
        #expect(decomposed == [0x65, 0xCC, 0x81] + Array(".html".utf8))
        #expect(composed != decomposed)
    }

    @Test func caseIsKeptAsWritten() {
        #expect(keyBytes("/Index.HTML") == Array("Index.HTML".utf8))
        #expect(keyBytes("/index.html") != keyBytes("/Index.html"))
        // Escapes decode the same in either case, but the decoded text keeps
        // its own case.
        #expect(keyBytes("/%41") == Array("A".utf8))
        #expect(keyBytes("/%61") == Array("a".utf8))
    }

    @Test func queryAndFragmentAreIgnored() throws {
        let url = try #require(URL(string: "alfonso-page://h/app.js?v=../../x#/../y"))
        #expect(PagePath(url: url)?.key == "app.js")
    }

    @Test func manifestKeysFollowTheSameRule() {
        #expect(PagePath(manifestKey: "css/style.css")?.key == "css/style.css")
        // A key is a plain path: a percent sign in it is a literal character.
        #expect(PagePath(manifestKey: "100%.html")?.key == "100%.html")
        for refused in [
            "", "/abs.html", "../x", "a/../b", "./a", ".env", "a/.git", "a//b", "a/",
            "a\\b", "C:/x", "c:", "a\u{0}b", "a\nb", "a\u{85}b",
        ] {
            #expect(PagePath(manifestKey: refused) == nil, "\(refused.debugDescription) was accepted")
        }
    }

    /// A key encoded for a URL parses back to the same bytes, for every kind
    /// of character a name may hold.
    @Test(arguments: ["index.html", "a b/c d.html", "café/e\u{301}.js", "100%.html", "~x/日本.css", "a+b=c&d;e.html"])
    func encodedKeysRoundTrip(key: String) throws {
        let path = try #require(PagePath(manifestKey: key))
        #expect(keyBytes(path.percentEncodedPath) == Array(key.utf8))
    }
}
