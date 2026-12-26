import Foundation
import Testing

struct PasteboardSafetyTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let generalAccess = #"\bUIPasteboard\s*\.\s*general\b"#

    /// Reads are confined too: copy assertions must observe an injected board,
    /// not silently rely on an app action writing to the system pasteboard.
    private static func generalAccessLines(in source: String) throws -> [Int] {
        let expression = try NSRegularExpression(pattern: generalAccess)
        let text = source as NSString
        return expression.matches(in: source, range: NSRange(location: 0, length: text.length))
            .compactMap { match in
                let prefix = text.substring(to: match.range.location)
                let linePrefix = prefix.components(separatedBy: "\n").last ?? ""
                guard !linePrefix.trimmingCharacters(in: .whitespaces).hasPrefix("//") else {
                    return nil
                }
                return prefix.filter { $0 == "\n" }.count + 1
            }
    }

    @Test func testsNeverAccessTheGeneralPasteboard() throws {
        let files = try #require(FileManager.default.enumerator(
            at: Self.directory, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            let lines = try Self.generalAccessLines(in: source)
            for line in lines {
                Issue.record("\(file.lastPathComponent):\(line): tests must use a private pasteboard, never the general pasteboard")
            }
        }
    }

    @Test(arguments: ["string = value", "items = []", "setItems([])", "image = image", "url = url"])
    func theScanRejectsEverySystemWrite(operation: String) throws {
        let source = "UIPasteboard" + ".general." + operation
        #expect(try Self.generalAccessLines(in: source) == [1])
    }

    @Test func theScanRejectsSystemCopyAssertionsAndSplitAccess() throws {
        let assertion = "#expect(" + "UIPasteboard" + ".general.string == \"Take these words.\")"
        #expect(try Self.generalAccessLines(in: assertion) == [1])
        #expect(try Self.generalAccessLines(in: "UIPasteboard\n . general.items = []") == [1])
        #expect(try Self.generalAccessLines(in: "privateBoard.string = value").isEmpty)
    }

    @Test func theScanRejectsSystemItemReads() throws {
        let source = "let savedItems = " + "UIPasteboard" + ".general.items"
        #expect(try Self.generalAccessLines(in: source) == [1])
    }
}
