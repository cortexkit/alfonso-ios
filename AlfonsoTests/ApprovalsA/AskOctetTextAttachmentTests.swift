import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An attachment typed as generic binary (`application/octet-stream`) is
/// shown as text when its bytes are plainly text, and stays "can't be shown"
/// when they aren't.
@MainActor
struct AskOctetTextAttachmentTests {
    private static let octet = "application/octet-stream"

    /// A unified diff typed as generic binary, with a title that has no file
    /// extension, so only its contents show that it is a diff.
    @Test func aDiffTypedAsBinaryReadsAsColumnarText() {
        let diff = """
            --- a/routing.jsonc
            +++ b/routing.jsonc
            @@ -3,4 +3,2 @@
            -  "old-model": 1210,
            +  "elo": { "new-model": 1210 }
            """
        #expect(DocumentReading.of(mime: Self.octet, title: "Proposed routing settings diff",
                                   data: Data(diff.utf8), digest: "") == .columnar(diff))
    }

    @Test func plainTextTypedAsBinaryReadsAsPlainText() {
        let note = "Restart the module after the edit.\n"
        #expect(DocumentReading.of(mime: Self.octet, title: "Notes", data: Data(note.utf8), digest: "")
            == .plain(note))
    }

    @Test func aLogNamedByExtensionKeepsItsColumns() {
        let log = "12:00:01 INFO started\n12:00:02 WARN slow\n"
        #expect(DocumentReading.of(mime: Self.octet, title: "build.log", data: Data(log.utf8), digest: "")
            == .columnar(log))
    }

    @Test func bytesWithANulStayBinary() {
        let data = Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x41])
        #expect(DocumentReading.of(mime: Self.octet, title: "archive", data: data, digest: "zip")
            == .unknown(digest: "zip"))
    }

    @Test func invalidUTF8StaysBinary() {
        let data = Data([0xFF, 0xFE, 0x41, 0x42])
        #expect(DocumentReading.of(mime: Self.octet, title: "blob", data: data, digest: "blob")
            == .unknown(digest: "blob"))
    }

    /// Text that looks like markdown or HTML is still shown as its characters:
    /// a file of unknown type is displayed, never interpreted.
    @Test func markupTypedAsBinaryIsShownLiterally() {
        let html = "<script>alert(1)</script>\n# Heading\n"
        #expect(DocumentReading.of(mime: Self.octet, title: "page", data: Data(html.utf8), digest: "")
            == .plain(html))
    }

    @Test func otherUnknownTypesAreUnchanged() {
        #expect(DocumentReading.of(mime: "application/zip", title: "notes", data: Data("hello".utf8), digest: "z")
            == .unknown(digest: "z"))
    }
}
