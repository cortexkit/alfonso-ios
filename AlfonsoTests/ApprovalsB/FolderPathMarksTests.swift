import Foundation
import Testing
@testable import Alfonso

/// A space at the start or end of a folder name is easy to miss, so every
/// shown copy of a folder path marks each such space with ␠ and VoiceOver
/// reads the mark as the word "space". The path that is matched, stored and
/// sent keeps its spaces.
@MainActor
struct FolderPathMarksTests {
    private static let mark = "\u{2420}"
    /// A space at both edges of one folder name and at the end of the last.
    private static let edge = "/fixture/ notes /drafts "
    private static let shown = "/fixture/␠notes␠/drafts␠"
    private static let spoken = "/fixture/ space notes space /drafts space"

    // MARK: The rule

    @Test func leadingTrailingAndBothEdgeSpacesShowAsMarks() {
        #expect(VisibleCodes.folderPath("/fixture/ notes") == "/fixture/␠notes")
        #expect(VisibleCodes.folderPath("/fixture/notes ") == "/fixture/notes␠")
        #expect(VisibleCodes.folderPath("/fixture/  notes  ") == "/fixture/␠␠notes␠␠")
        #expect(VisibleCodes.folderPath(" /fixture") == "␠/fixture")
        // A folder name made only of spaces marks every space.
        #expect(VisibleCodes.folderPath("/fixture/   /end") == "/fixture/␠␠␠/end")
    }

    @Test func aFolderInTheMiddleOfThePathIsMarkedToo() {
        #expect(VisibleCodes.folderPath("/fixture/ middle /end") == "/fixture/␠middle␠/end")
        #expect(VisibleCodes.folderPath(Self.edge) == Self.shown)
    }

    @Test func innerSpacesAndSeparatorsStayAsTheyAre() {
        for path in ["/fixture/field notes", "/fixture/a  b/c d", "//fixture//", #"C:\Field Notes\x"#, "/fixture/東京-é", ""] {
            #expect(VisibleCodes.folderPath(path) == path)
            #expect(VisibleCodes.spokenFolderPath(path) == path)
        }
        #expect(VisibleCodes.folderPath("/fixture/ field notes ") == "/fixture/␠field notes␠")
    }

    @Test func aMarkAlreadyInANameShowsAsACode() {
        #expect(VisibleCodes.folderPath("/fixture/a\u{2420}b") == #"/fixture/a\u{2420}b"#)
        #expect(VisibleCodes.folderPath("/fixture/\u{2420} ") == #"/fixture/\u{2420}"# + Self.mark)
        #expect(VisibleCodes.spokenFolderPath("/fixture/a\u{2420}b") == #"/fixture/a\u{2420}b"#)
        // Outside folder paths the character is ordinary text.
        #expect(VisibleCodes.display("a\u{2420}b") == "a\u{2420}b")
    }

    @Test func hiddenCharactersStillShowAsCodes() {
        #expect(VisibleCodes.folderPath("/fixture/a\u{202E}b ") == #"/fixture/a\u{202E}b"# + Self.mark)
    }

    @Test func aBackslashRunBeforeAMarkOrACodeIsDoubled() {
        #expect(VisibleCodes.folderPath("/fixture/a\\ /b") == #"/fixture/a\\"# + Self.mark + "/b")
        #expect(VisibleCodes.folderPath("/fixture/\\\\ ") == #"/fixture/\\\\"# + Self.mark)
        #expect(VisibleCodes.folderPath("/fixture/a\\\u{2420}") == #"/fixture/a\\\u{2420}"#)
        #expect(VisibleCodes.folderPath(#"/fixture/a\u{41} "#) == #"/fixture/a\\u{41}"# + Self.mark)
        // Elsewhere a backslash stays as it is: before an inner space, before
        // a separator, or at the end.
        #expect(VisibleCodes.folderPath(#"/fixture/a\ b\/c\"#) == #"/fixture/a\ b\/c\"#)
    }

    @Test func voiceOverReadsEachMarkAsTheWordSpace() {
        #expect(VisibleCodes.spokenFolderPath("/fixture/ notes") == "/fixture/ space notes")
        #expect(VisibleCodes.spokenFolderPath("/fixture/notes  ") == "/fixture/notes space space")
        #expect(VisibleCodes.spokenFolderPath("/fixture/ middle /end") == "/fixture/ space middle space /end")
        #expect(VisibleCodes.spokenFolderPath(" ") == "space")
        #expect(VisibleCodes.spokenFolderPath(Self.edge) == Self.spoken)
    }

}
