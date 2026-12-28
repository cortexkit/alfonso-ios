import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ChatWordsInventoryTests {
    /// Include only the production Swift files that implement the new chat levels.
    private static let productionFiles = ["Alfonso/ChatLevels/ChatRowWords.swift"]

    @Test func productionSourcesDoNotRepeatWholePhrasesFromTheTable() throws {
        let phrases = try tablePhrases()
        for path in Self.productionFiles {
            let url = UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent(path)
            let source = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: url)
            try #require(!source.isEmpty, "\(path) did not contain Swift source")
            for duplicate in duplicates(in: source, at: path, from: phrases) {
                Issue.record("\(path):\(duplicate.line) repeats a bundled phrase: \(duplicate.text)")
            }
        }
    }

    @Test func aWholeTablePhraseOrTemplateInProductionIsRejected() throws {
        let source = ##"""
        let name = #"Conversation"#
        let sentence = """
            Messages only. While {agent} works, one line says what it is doing.
            """
        let unrelated = "Conversation started."
        // let commentedOut = "Conversation"
        """##
        let phrases = try tablePhrases()
        let path = try #require(Self.productionFiles.first)
        #expect(duplicates(in: source, at: path, from: phrases) == [
            .init(line: 1, text: "Conversation"),
            .init(line: 2, text: "Messages only. While {agent} works, one line says what it is doing."),
        ])
    }

    @Test func aPortedDesktopExpectedOutputInATestIsAllowed() throws {
        let source = #"""
        #expect(summary.phrases == ["Read 2 files", "Ran 3 commands", "Sent 2 PMs", "3 arrived"])
        let levelUnderTest = "Conversation"
        """#
        let phrases = try tablePhrases()
        #expect(duplicates(in: source, at: "AlfonsoTests/ChatB/ChatRowWordsDesktopTests.swift", from: phrases).isEmpty)
        let path = try #require(Self.productionFiles.first)
        #expect(duplicates(in: source, at: path, from: phrases) == [.init(line: 2, text: "Conversation")])
    }

    private struct Duplicate: Equatable {
        let line: Int
        let text: String
    }

    private func duplicates(in source: String, at path: String, from phrases: Set<String>) -> [Duplicate] {
        guard Self.productionFiles.contains(path) else { return [] }
        return UserFacingCopyTestsHelpers.stringLiterals(in: source).compactMap { literal in
            let text = unindentMultiline(literal.text)
            return phrases.contains(text) ? Duplicate(line: literal.line, text: text) : nil
        }
    }

    private func unindentMultiline(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3, lines.first?.isEmpty == true, let margin = lines.last,
              margin.allSatisfy({ $0 == " " || $0 == "\t" }) else { return text }
        return lines.dropFirst().dropLast().map { line in
            line.hasPrefix(margin) ? line.dropFirst(margin.count) : line
        }.joined(separator: "\n")
    }

    private func tablePhrases() throws -> Set<String> {
        let table = try ChatFoldFixtures.table()
        var phrases = Set(table.kinds.map(\.label) + table.kinds.compactMap(\.shortForm))
        for level in table.levels {
            phrases.insert(level.name)
            phrases.insert(level.sentence)
        }
        phrases.formUnion(table.stretches.map(\.label))
        phrases.formUnion(table.widths.map(\.label))
        return phrases
    }
}
