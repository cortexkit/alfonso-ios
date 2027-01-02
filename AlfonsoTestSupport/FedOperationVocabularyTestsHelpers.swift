import Foundation
import Testing
@testable import Alfonso

enum FedOperationVocabularyTestsHelpers {
    /// How often the files write `FedOperation.<case>.rawValue`, by case, or
    /// hand the case itself to a function `ask`. Mail and Bot Links use lists
    /// of operations for calls chosen through their rules, so those lists count. One pass over
    /// the sources: a search of all of them for each of the operations took half
    /// a minute.
    static func references(in files: [URL]) throws -> [String: Int] {
        let pattern = try NSRegularExpression(pattern: #"(?:FedOperation\.(?=\w+\.rawValue)|\bask\(\.)(\w+)"#)
        let list = try NSRegularExpression(pattern: #": \[FedOperation\] = \[([^\]]*)\]"#)
        let listsByFile = ["MailWire.swift", "BotLinksWire.swift"]
        var found: [String: Int] = [:]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let hasLists = listsByFile.contains(file.lastPathComponent)
            guard source.contains("FedOperation.") || source.contains("ask(.") || hasLists else { continue }
            let text = source as NSString
            for match in pattern.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                found[text.substring(with: match.range(at: 1)), default: 0] += 1
            }
            guard hasLists else { continue }
            for match in list.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                for name in text.substring(with: match.range(at: 1)).split(separator: ",") {
                    found[name.trimmingCharacters(in: CharacterSet(charactersIn: ". \n")), default: 0] += 1
                }
            }
        }
        return found
    }
}
