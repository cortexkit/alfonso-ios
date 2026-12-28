import Foundation
import Testing
@testable import AlfonsoTestSupport

/// The computer this app pairs with may run Linux or Windows as well as macOS,
/// so the app's source never calls it a Mac, not even in a comment.
///
/// `UserFacingCopyTests` already keeps the word out of string literals, which
/// is what a reader of the app sees. This covers everything else in the source:
/// comments and doc comments shape how the next person thinks about the
/// computer, and a comment that says "the Mac" invites code that assumes one.
/// Facts that really are about macOS, such as Xcode or the iOS simulator, say
/// "macOS", which this does not match.
struct NoMacWordingTests {

    /// No line of any Swift file in the app or its notification extension uses
    /// the word Mac, Macs or Mac's.
    @Test func noAppSourceLineCallsTheComputerAMac() throws {
        let files = try UserFacingCopyTestsHelpers.sourceFiles()
        var offenders: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for (offset, line) in source.components(separatedBy: "\n").enumerated()
            where Self.saysMac(line) {
                let path = file.path.replacingOccurrences(
                    of: UserFacingCopyTestsHelpers.repositoryRoot.path + "/", with: "")
                offenders.append("\(path):\(offset + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }

        #expect(offenders.isEmpty, """
            these lines call the user's computer a Mac, but it may run Linux or \
            Windows; say "the computer" (or "macOS" for a fact that is really about \
            macOS): \(offenders.joined(separator: "\n"))
            """)
    }

    /// The matcher catches the word in the forms comments use and leaves alone
    /// identifiers, product names and "macOS".
    @Test func theMatcherCatchesTheWordAndIgnoresLongerWords() {
        for line in [
            "/// Finds the Mac on the local network.",
            "// a Mac-side profile",
            "// the Mac's handshake limit",
            "// one budget for all Macs",
            "// Mac",
        ] {
            #expect(Self.saysMac(line), "missed: \(line)")
        }
        for line in [
            "/// Runs only on macOS.",
            "let macKey = MacAddress.shared",
            "// a MacBook on the desk",
            "// the machine that builds it",
            "let wire = \"fed-mac:\"",
            "// MACS are message authentication codes",
        ] {
            #expect(!Self.saysMac(line), "flagged: \(line)")
        }
    }

    /// The scan must read the app's sources: a root that resolves to nothing
    /// would let the check above pass without reading a single line.
    @Test func theScanReachesTheAppSources() throws {
        let files = try UserFacingCopyTestsHelpers.sourceFiles()
        #expect(files.count > 20, "expected the app's sources, found \(files.count) files")
        let names = Set(files.map(\.lastPathComponent))
        #expect(names.contains("FedManagementClient.swift"), "the app target is not scanned")
        #expect(names.contains("NotificationService.swift"), "the notification extension is not scanned")
    }

    /// Case-sensitive and whole-word, so `macOS`, `MacAddress`-style names and
    /// `machine` do not match.
    static func saysMac(_ line: String) -> Bool {
        line.range(of: #"\bMac(s|'s)?\b"#, options: .regularExpression) != nil
    }
}
