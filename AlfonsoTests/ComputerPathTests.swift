import Foundation
import Testing
@testable import Alfonso

/// How the app reads a path of the computer. A backslash separates names in a
/// Windows path only, and macOS and Linux paths give what Foundation's own
/// path functions give.
struct ComputerPathTests {
    private struct Reading {
        let path: String
        let root: String
        let parts: [String]
        let name: String
        let folder: String
    }

    @Test func bothWindowsFormsAreAbsoluteAndSplitAtBothSlashes() {
        let readings = [
            Reading(path: #"C:\Users\zoe\report.txt"#, root: #"C:\"#, parts: ["Users", "zoe", "report.txt"],
                    name: "report.txt", folder: #"C:\Users\zoe"#),
            Reading(path: "d:/Work/My App/a.rs", root: "d:/", parts: ["Work", "My App", "a.rs"], name: "a.rs", folder: "d:/Work/My App"),
            Reading(path: #"C:\Work/app\a.rs"#, root: #"C:\"#, parts: ["Work", "app", "a.rs"], name: "a.rs", folder: #"C:\Work/app"#),
            Reading(path: #"C:\a.txt"#, root: #"C:\"#, parts: ["a.txt"], name: "a.txt", folder: #"C:\"#),
            Reading(path: #"C:\Work\app\"#, root: #"C:\"#, parts: ["Work", "app"], name: "app", folder: #"C:\Work"#),
            Reading(path: #"C:\"#, root: #"C:\"#, parts: [], name: #"C:\"#, folder: #"C:\"#),
            Reading(path: #"\\server\share\folder\a.txt"#, root: #"\\server\share"#, parts: ["folder", "a.txt"],
                    name: "a.txt", folder: #"\\server\share\folder"#),
            Reading(path: #"\\server\share\a.txt"#, root: #"\\server\share"#, parts: ["a.txt"], name: "a.txt", folder: #"\\server\share"#),
            Reading(path: #"\\server\share"#, root: #"\\server\share"#, parts: [], name: #"\\server\share"#, folder: #"\\server\share"#),
        ]
        for reading in readings {
            let path = ComputerPath(reading.path)
            #expect(path.isWindows && path.isAbsolute, "\(reading.path)")
            #expect(path.root == reading.root, "\(reading.path)")
            #expect(path.parts.map(String.init) == reading.parts, "\(reading.path)")
            #expect(path.name == reading.name, "\(reading.path)")
            #expect(path.folder == reading.folder, "\(reading.path)")
        }
    }

    @Test(arguments: [#"/work/a\b/c\d.txt"#, "/work/My App/a.txt", "/work/app/", "/work//a", "/", "work/a.txt", "a.txt", "~/a.txt", ""])
    func aMacOSOrLinuxPathKeepsItsBackslashesAndReadsAsBefore(_ text: String) {
        let path = ComputerPath(text)
        #expect(!path.isWindows)
        #expect(path.isAbsolute == text.hasPrefix("/"))
        #expect(path.root == (text.hasPrefix("/") ? "/" : ""))
        #expect(path.parts == text.split(separator: "/"))
        #expect(path.name == (text as NSString).lastPathComponent)
        #expect(path.folder == (text as NSString).deletingLastPathComponent)
        #expect(path.fileExtension == (text as NSString).pathExtension)
    }

    @Test(arguments: ["C:", "C:report.txt", "CD:\\a", "1:\\a", "é:\\a", "\\a", "a\\b", "~\\a", "\\\\", "\\\\server", "\\\\server\\",
                      "\\\\?\\C:\\a", "\\\\.\\pipe\\a", "\\\\..\\share", "\\\\server\\..\\a", "\\\\server\\\\share", " C:\\a"])
    func nothingElseIsAnAbsolutePath(_ text: String) {
        #expect(!ComputerPath(text).isAbsolute)
    }

    @Test func aRelativePathIsSplitAtABackslashOnlyBesideAnAbsoluteWindowsPath() {
        #expect(ComputerPath(#"src\a.rs"#).name == #"src\a.rs"#)
        #expect(ComputerPath(#"src\a.rs"#, beside: ["/work", #"\b"#]).name == #"src\a.rs"#)
        let path = ComputerPath(#"src\a.rs"#, beside: [#"C:\work"#])
        #expect(path.name == "a.rs" && path.folder == "src" && path.root.isEmpty && !path.isAbsolute)
        #expect(ComputerPath(#"/src\a.rs"#, beside: [#"C:\work"#]).name == #"src\a.rs"#)
    }

    @Test func aLineMayBreakAfterEachSeparatorButNotInsideAServersTwoBackslashes() {
        #expect(ComputerPath(#"C:\Users\zoe"#).linePieces == [#"C:\"#, #"Users\"#, "zoe"])
        #expect(ComputerPath(#"\\server\share\a"#).linePieces == [#"\\server\"#, #"share\"#, "a"])
        #expect(ComputerPath(#"/work/a\b"#).linePieces == ["/", "work/", #"a\b"#])
        #expect(ComputerPath("").linePieces.isEmpty)
    }

    @Test func theExtensionComesFromTheNameAlone() {
        #expect(ComputerPath(#"C:\v1.md\README"#).fileExtension.isEmpty)
        #expect(ComputerPath(#"C:\v1\README.md"#).fileExtension == "md")
    }

    /// Opening a server's path makes Windows sign in there as the person, so
    /// the phone asks only about paths that stay on the computer.
    @Test func onlyPathsThatStayOnTheComputerMayBeRead() {
        for path in [#"C:\Users\zoe\report.txt"#, "C:/a", "/work/a", "/", #"/work/a\b"#, "a/b", #"\\wsl$\Ubuntu\home\zoe\a"#,
                     #"\\WSL.LOCALHOST\Ubuntu\a"#] {
            #expect(ComputerPath(path).mayBeRead, "\(path)")
        }
        for path in Self.serverPaths { #expect(!ComputerPath(path).mayBeRead, "\(path)") }
    }

    static let serverPaths = [
        #"\\server\share\a.txt"#, #"\\server\share"#, "//server/share/a.txt", #"/\server\share\a.txt"#, #"\/server\share\a.txt"#,
        #"\\server/share/a.txt"#, #"\\?\UNC\server\share\a"#, #"\\.\UNC\server\share\a"#, #"\??\UNC\server\share\a"#,
        #"\\?\C:\a"#, #"\\wsl$@server\share\a"#, #"\\wsl.localhost.example\share\a"#, #"\\wsl$\..\a"#, "//wsl$/Ubuntu/a",
    ]
}
