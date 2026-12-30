import Foundation
import Testing
@testable import AlfonsoTestSupport

/// The app has no live dictation, so its source doesn't speak of one. The
/// words left are other parties' own: what the wire or iOS calls something,
/// or what the computer does.
struct NoDictationWordingTests {
    /// The only phrases with the word, by the file that needs each.
    private static let allowed: [String: [String]] = [
        // The key earlier builds stored under, removed at launch.
        "LegacyChatKeySweep.swift": [#""dictation.failures.v1""#],
        // iOS's own keyboard dictation, refused in fields that take a key.
        "CatalogKeyFields.swift": ["insertDictationResult(_ dictationResult: [UIDictationPhrase])"],
        // Dictation on the computer, which its spending rules cover.
        "BudgetsHelpSheet.swift": ["A call or a dictation can't wait for a card.", "Voice messages, dictation and calls don't count."],
    ]

    @Test func noAppSourceMentionsDictation() throws {
        let files = try UserFacingCopyTestsHelpers.sourceFiles(includingShareExtension: true)
        #expect(files.contains { $0.lastPathComponent == "CallSession.swift" }, "the app target is not scanned")
        var offenders: [String] = []
        for file in files {
            let path = file.path.replacingOccurrences(of: UserFacingCopyTestsHelpers.repositoryRoot.path + "/", with: "")
            if Self.mentions(path) { offenders.append(path) }
            // Sentences that stand in a catalog count for the file that uses them.
            let words = try UserFacingCopyTestsHelpers.catalogLiterals(in: file).map(\.text)
            var source = try ([String(contentsOf: file, encoding: .utf8)] + words).joined(separator: "\n")
            for phrase in Self.allowed[file.lastPathComponent] ?? [] {
                #expect(source.contains(phrase), "\(path) no longer needs \(phrase)")
                source = source.replacingOccurrences(of: phrase, with: "")
            }
            guard Self.mentions(source) else { continue }
            for (offset, line) in source.components(separatedBy: "\n").enumerated() where Self.mentions(line) {
                offenders.append("\(path):\(offset + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(offenders.isEmpty, "these mention dictation: \(offenders.joined(separator: "\n"))")
    }

    /// Any form of the word: dictation, dictate, dictating.
    private static func mentions(_ text: String) -> Bool {
        text.range(of: "dictat", options: .caseInsensitive) != nil
    }
}
