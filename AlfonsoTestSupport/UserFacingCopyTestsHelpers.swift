import Foundation
import Testing

enum UserFacingCopyTestsHelpers {
    // MARK: - Scanner

    struct Literal: Equatable {
        /// The line the literal opens on, counting from 1.
        let line: Int
        /// The literal's contents between its delimiters. Escapes are kept as
        /// written; an interpolation is replaced by `\(…)` and its own literals
        /// are reported separately.
        let text: String
    }

    /// Every string literal in `source`, skipping comments.
    static func stringLiterals(in source: String) -> [Literal] {
        var scanner = LiteralScanner(source)
        scanner.scanCode(insideInterpolation: false)
        return scanner.literals
    }

    /// Only what the file takes from the catalogs.
    static func catalogLiterals(in file: URL) throws -> [Literal] {
        let source = try String(contentsOf: file, encoding: .utf8)
        return try catalogCopy(for: file).flatMap { entry -> [Literal] in
            let references = entry.references.map { "\(NSRegularExpression.escapedPattern(for: $0))\\b" }
            guard let use = source.range(of: references.joined(separator: "|"), options: .regularExpression) else { return [] }
            let line = source[..<use.lowerBound].reduce(1) { $1.isNewline ? $0 + 1 : $0 }
            return entry.values.map { Literal(line: line, text: $0) }
        }
    }

    /// A test that checks a specific call site sometimes needs the literal there.
    /// Resolve plain catalog properties there without changing the Swift around them.
    static func sourceWithCatalogCopy(at file: URL) throws -> String {
        var source = try String(contentsOf: file, encoding: .utf8)
        for entry in try catalogCopy(for: file) where entry.values.count == 1 {
            let text = entry.values[0]
            let literal = try JSONEncoder().encode(text)
            source = source.replacingOccurrences(of: "String(localized: \(entry.symbol))",
                with: String(decoding: literal, as: UTF8.self))
        }
        return source
    }

    struct CatalogCopy: Decodable {
        struct Unit: Decodable { let value: String }
        struct Form: Decodable { let stringUnit: Unit }
        struct Variations: Decodable { let plural: [String: Form] }
        struct Substitution: Decodable { let variations: Variations }
        struct Language: Decodable {
            let stringUnit: Unit?
            let variations: Variations?
            let substitutions: [String: Substitution]?

            var texts: [String] {
                if let stringUnit, let substitutions {
                    return substitutions.flatMap { name, substitution in
                        substitution.variations.plural.values.map {
                            stringUnit.value.replacingOccurrences(of: "%#@\(name)@", with: $0.stringUnit.value)
                        }
                    }
                }
                if let stringUnit { return [stringUnit.value] }
                return variations?.plural.values.map(\.stringUnit.value) ?? []
            }
        }
        struct Entry: Decodable { let localizations: [String: Language] }
        let strings: [String: Entry]
    }

    /// The catalogs that the file names, as in `.Shared.cancel`. Most files name only the one of their area.
    static func catalogCopy(for file: URL) throws -> [(symbol: String, references: [String], values: [String])] {
        let source = try String(contentsOf: file, encoding: .utf8)
        let names = try NSRegularExpression(pattern: #"\.\s*([A-Z]\w*)\s*\.\s*[a-z]"#)
        let tables = Set(names.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        })
        return try tables.sorted().flatMap { table -> [(symbol: String, references: [String], values: [String])] in
            // Two parts of the app can each have a catalog of one name.
            try ["Alfonso/\(table)", "Alfonso/Base/\(table)", table].map { repositoryRoot.appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("\(table).xcstrings").path) }
                .flatMap { try catalogCopy(in: $0) }
        }
    }

    static func catalogCopy(in directory: URL) throws -> [(symbol: String, references: [String], values: [String])] {
        let table = directory.lastPathComponent
        let catalog = directory.appendingPathComponent("\(table).xcstrings")
        let decoded = try JSONDecoder().decode(CatalogCopy.self, from: Data(contentsOf: catalog))
        let sistersURL = directory.appendingPathComponent("\(table)+Sisters.swift")
        let sisters = FileManager.default.fileExists(atPath: sistersURL.path) ? try String(contentsOf: sistersURL, encoding: .utf8) : ""
        func swiftName(_ key: String) -> String {
            let pieces = key.split(separator: "_")
            return pieces.prefix(1).joined() + pieces.dropFirst().map { $0.prefix(1).uppercased() + String($0.dropFirst()) }.joined()
        }
        return decoded.strings.compactMap { key, entry in
            guard let values = entry.localizations["en"]?.texts else { return nil }
            let name = swiftName(key)
            let symbol = ".\(table).\(name)"
            var references = [symbol]
            if let suffix = key.range(of: "__"), sisters.contains("return \(name)") {
                references.append(".\(table).\(swiftName(String(key[..<suffix.lowerBound])))")
            }
            return (symbol, references, values)
        }
    }

    /// Swift sources under the app and notification extension, plus the share
    /// extension when requested, located relative to this test file so the scan
    /// does not depend on a working directory or a bundled resource.
    static func sourceFiles(includingShareExtension: Bool = false) throws -> [URL] {
        var directories = ["Alfonso", "AlfonsoNotificationService"]
        if includingShareExtension { directories.append("AlfonsoShare") }
        return directories.flatMap { directory -> [URL] in
            guard let walker = FileManager.default.enumerator(
                at: repositoryRoot.appendingPathComponent(directory),
                includingPropertiesForKeys: nil) else { return [] }
            return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        }
    }

    static var repositoryRoot: URL {
        TestFolders.tests   // AlfonsoTests
            .deletingLastPathComponent()   // repository root
    }
}
