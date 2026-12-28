import Foundation
import Testing
@testable import Alfonso

enum FedOperationVocabularyTestsHelpers {
    /// How often the files write `FedOperation.<case>.rawValue`, by case. One
    /// pass over the sources: a search of all of them for each of the
    /// operations took half a minute.
    static func references(in files: [URL]) throws -> [String: Int] {
        let pattern = try NSRegularExpression(pattern: #"FedOperation\.(\w+)\.rawValue"#)
        var found: [String: Int] = [:]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("FedOperation.") else { continue }
            let text = source as NSString
            for match in pattern.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                found[text.substring(with: match.range(at: 1)), default: 0] += 1
            }
        }
        return found
    }
}
