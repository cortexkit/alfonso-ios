import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a file descriptor reads as when its name came from another machine.
///
/// A photo attached on a desktop is named by its absolute path there, and the
/// row is narrow enough that the path truncates before reaching the part that
/// says which file it is — so the reader gets somebody's home directory and an
/// ellipsis. These pin the leaf, and pin that ordinary names are untouched.
@Suite("file display name")
struct FileDisplayNameTests {
    private func file(_ name: String?, mime: String? = "image/png") -> AgentMessageFile {
        AgentMessageFile(mime: mime, filename: name, byteCount: nil)
    }

    /// The reported case, verbatim from the screenshot.
    @Test func aDesktopPathReadsAsItsLeaf() {
        let named = file("/Users/example/Downloads/Screenshot 2026-08-22 at 18.04.11.png")
        #expect(named.displayName == "Screenshot 2026-08-22 at 18.04.11.png", """
            a desktop path is still showing its directories: \(named.displayName)
            """)
    }

    /// An ordinary name has no separator and must survive untouched, which is
    /// what stops the fix from being a rule that only happens to look right.
    @Test func aPlainNameIsUnchanged() {
        #expect(file("shot.png").displayName == "shot.png")
        #expect(file("report final v2.pdf", mime: "application/pdf").displayName
            == "report final v2.pdf")
    }

    /// A name that is only separators has no leaf to show, so the original is
    /// kept rather than resolving to an empty label — an empty row would read as
    /// a file with no name at all, which is a different and false claim.
    @Test func aNameOfSeparatorsKeepsTheOriginal() {
        #expect(file("/").displayName == "/")
        #expect(file("///").displayName == "///")
    }

    /// A trailing separator must not produce a blank, for the same reason.
    @Test func aTrailingSeparatorFallsBackRatherThanBlanking() {
        let trailing = file("/Users/someone/Downloads/")
        #expect(trailing.displayName.isEmpty == false, "the label went blank")
        #expect(trailing.displayName == "Downloads", """
            expected the last real component, got \(trailing.displayName)
            """)
    }

    /// With no name at all the kind still shows, which is the behaviour this
    /// change must not disturb.
    @Test func anUnnamedFileStillNamesItsKind() {
        #expect(file(nil).displayName == "Image")
        #expect(file("", mime: "application/pdf").displayName == "Application")
        #expect(file(nil, mime: nil).displayName == "File")
    }
}
