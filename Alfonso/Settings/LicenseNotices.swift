import Foundation

struct LicenseNotice: Hashable, Sendable {
    struct Link: Hashable, Sendable {
        let range: NSRange
        let url: URL
    }

    let name: String
    let version: String
    let licenses: [String]
    let sources: [URL]
    let body: String
    let links: [Link]

    var licenseLine: String { licenses.map(Self.words(for:)).joined(separator: " AND ") }
    var rowLicense: String { licenses.count > 2 ? String(localized: .Settings.severalLicenses) : licenseLine }

    /// The generator names terms that have no standard name `LicenseRef-…`, after the project they belong to.
    /// The full text is on the project's page; the short line only says what kind of terms they are.
    static func words(for license: String) -> String {
        guard license.hasPrefix("LicenseRef-") else { return license }
        return license.hasSuffix("-Public-Domain") ? String(localized: .Settings.publicDomain) : String(localized: .Settings.itsOwnLicense)
    }

    func hash(into hasher: inout Hasher) {
        // A navigation route need not hash a whole license to identify a row.
        hasher.combine(name)
        hasher.combine(version)
    }

    static func readBundled() throws -> [Self] {
        guard let url = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md") else {
            throw LicenseNoticeReader.Invalid(line: 0)
        }
        return try read(String(contentsOf: url, encoding: .utf8))
    }

    static func read(_ markdown: String) throws -> [Self] {
        var reader = LicenseNoticeReader(markdown)
        return try reader.read()
    }
}

/// Reads the sections written by the notices generator, not arbitrary Markdown.
/// Resolve text references after reading all sections: the generator can print
/// a reference in the standard library to a text defined in Other components.
private struct LicenseNoticeReader {
    struct Invalid: Error { let line: Int }

    private struct Project: Hashable {
        let name: String
        let version: String
        var label: String { version.isEmpty ? name : "\(name) \(version)" }
    }

    private struct Segment {
        let text: String
        var url: URL? = nil
    }

    private enum Text {
        case named(Substring)
        case literal(String)
    }

    private struct Block {
        var license: String? = nil
        var heading: [Segment] = []
        var notes: [[Segment]] = []
        let text: Text
    }

    private struct Entry {
        var licenses: [String] = []
        var sources: [URL] = []
        var blocks: [Block] = []

        mutating func addLicense(_ license: String) {
            if !licenses.contains(license) { licenses.append(license) }
        }

        mutating func addSource(_ source: URL) {
            if !sources.contains(source) { sources.append(source) }
        }
    }

    private static let rustHeading = "## Rust libraries"
    private static let standardHeading = "## Rust standard library (Rust "
    private static let mplHeading = "## Source code of parts under the Mozilla Public License"
    private static let componentsHeading = "## Other components"
    private static let inTree = "### In-tree files and directories"
    private static let outOfTree = "### Out-of-tree crates"
    private static let extraFiles = "Further license files in these packages"
    private static let apacheNotices = "Apache notices"
    private static let inlineEscapes = Set("\\`*_{}[]<>|")

    private let lines: [Substring]
    private var index = 0
    private var entries: [Project: Entry] = [:]
    private var standard: (Project, Entry)?
    private var standardProjects: Set<String> = []
    private var sourceLinks: [String: [URL]] = [:]
    private var texts: [Substring: String] = [:]

    init(_ markdown: String) {
        lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
    }

    private var line: Substring? { index < lines.count ? lines[index] : nil }
    private var invalid: Invalid { Invalid(line: index + 1) }
    private func isAt(_ text: String) -> Bool { line.map { $0 == text } ?? false }

    mutating func read() throws -> [LicenseNotice] {
        _ = try inline(take(prefix: "# Third-party notices for "))
        try gap()
        // This is prose, not a version marker. Its wording has changed.
        guard let line, !line.isEmpty, !line.hasPrefix("#") else { throw invalid }
        index += 1
        try gap()
        let containsRust = isAt(Self.rustHeading)
        if containsRust {
            try take(Self.rustHeading)
            try readRust()
            try readStandardLibrary()
        }
        if containsRust || isAt(Self.mplHeading) {
            try take(Self.mplHeading)
            try readMozillaSources()
        }
        try take(Self.componentsHeading)
        try readComponents()
        guard self.line == nil else { throw invalid }

        let knownNames = Set(entries.keys.map(\.label)).union(standardProjects)
        guard sourceLinks.keys.allSatisfy(knownNames.contains) else { throw invalid }
        var notices = try entries.map { project, entry in
            try notice(project, entry, extraSources: sourceLinks[project.label] ?? [])
        }
        if let (project, entry) = standard {
            let sources = standardProjects.sorted().flatMap { sourceLinks[$0] ?? [] }
            notices.append(try notice(project, entry, extraSources: sources))
        }
        return notices.sorted {
            if $0.name != $1.name {
                let order = $0.name.caseInsensitiveCompare($1.name)
                if order != .orderedSame { return order == .orderedAscending }
                return $0.name < $1.name
            }
            let order = $0.version.compare($1.version, options: .numeric)
            return order == .orderedSame ? $0.version < $1.version : order == .orderedAscending
        }
    }

    private mutating func readRust() throws {
        try gap()
        if line == "None." {
            try take("None.")
            try gap()
            return
        }
        guard line?.hasPrefix("### ") == true else { throw invalid }
        var supplemental = Set<String>()
        while line?.hasPrefix("### ") == true {
            let license = try inline(take(prefix: "### "))
            try gap()
            if license == Self.extraFiles || license == Self.apacheNotices {
                guard supplemental.insert(license).inserted else { throw invalid }
                try readSupplemental(apache: license == Self.apacheNotices)
            } else {
                guard supplemental.isEmpty else { throw invalid }
                try readRustGroup(license)
            }
        }
    }

    private mutating func readRustGroup(_ license: String) throws {
        var members: [(Project, URL, [[Segment]])] = []
        repeat {
            let (project, source, _) = try rustProject(take(prefix: "- "), filename: false)
            members.append((project, source, try readNotes(.rust)))
        } while line?.hasPrefix("- ") == true
        try gap()

        if startsText {
            let text = try readText()
            for (project, source, notes) in members {
                add(project, source, license: license, blocks: [Block(notes: notes, text: text)])
            }
        } else {
            // When the generator cannot match files to individual licenses, it prints one
            // project with its declared expression, then the original filenames and texts.
            guard members.count == 1, let (project, source, notes) = members.first, notes.isEmpty else { throw invalid }
            var blocks: [Block] = []
            while let line, !line.hasPrefix("#") {
                let filename = try inline(line)
                index += 1
                try gap()
                blocks.append(Block(heading: [Segment(text: filename)], text: try readText()))
            }
            guard !blocks.isEmpty else { throw invalid }
            add(project, source, license: license, blocks: blocks)
        }
    }

    private mutating func readSupplemental(apache: Bool) throws {
        repeat {
            let (project, source, filename) = try rustProject(take(prefix: "- "), filename: true)
            try gap()
            let text: Text = if apache { try .literal(readFence()) } else { try readText() }
            guard let filename else { throw invalid }
            // A crate's license can be covered by a separately listed component while
            // the generator still prints extra files for the crate itself.
            add(project, source, blocks: [Block(heading: [Segment(text: filename)], text: text)])
        } while line?.hasPrefix("- ") == true
    }

    private mutating func readStandardLibrary() throws {
        let versionLine = try take(prefix: Self.standardHeading)
        guard versionLine.last == ")" else { throw invalid }
        let version = try rustVersion(versionLine.dropLast())
        let project = Project(name: "Rust standard library", version: version)
        var entry = Entry(sources: [try webURL("https://github.com/rust-lang/rust/tree/\(version)/library")])
        try gap()
        for heading in [Self.inTree, Self.outOfTree] {
            try take(heading)
            try gap()
            repeat {
                let bullet = try take(prefix: "- ")
                let title: Segment
                let license: String
                if heading == Self.inTree {
                    let (name, terms) = try parts(bullet, at: " — ", fromEnd: true)
                    title = Segment(text: try inline(name))
                    license = try inline(terms)
                } else {
                    let (link, rest) = try markdownLink(bullet)
                    let (version, terms) = try parts(rest, at: " — ")
                    let project = Project(name: link.text, version: try rustVersion(version.dropFirst()))
                    guard version.first == " " else { throw invalid }
                    title = Segment(text: project.label, url: link.url)
                    license = try inline(terms)
                    standardProjects.insert(project.label)
                }
                let notes = try readNotes(.standard)
                try gap()
                let texts = try readTexts()
                entry.addLicense(license)
                for (offset, text) in texts.enumerated() {
                    entry.blocks.append(Block(heading: offset == 0 ? [title, Segment(text: " — \(license)")] : [],
                                              notes: offset == 0 ? notes : [], text: text))
                }
            } while line?.hasPrefix("- ") == true
        }
        standard = (project, entry)
    }

    private mutating func readMozillaSources() throws {
        try gap()
        if line == "None." {
            try take("None.")
        } else {
            repeat {
                let (link, rest) = try markdownLink(take(prefix: "- "))
                guard rest.isEmpty, let url = link.url else { throw invalid }
                sourceLinks[link.text, default: []].append(url)
            } while line?.hasPrefix("- ") == true
        }
        try gap()
    }

    private mutating func readComponents() throws {
        try gap()
        if line == "None." {
            try take("None.")
            skipGaps()
            return
        }
        // The components-only form can end after the heading when the list is empty.
        while line != nil {
            let (link, rest) = try markdownLink(take(prefix: "- "))
            let (version, license) = try parts(rest, at: " — ")
            guard let url = link.url, version.isEmpty || version.first == " " else { throw invalid }
            let project = Project(name: link.text, version: version.isEmpty ? "" : try inline(version.dropFirst()))
            let terms = try inline(license)
            let notes = try readNotes(.component)
            try gap()
            let text = try readText()
            add(project, url, license: terms, blocks: [Block(notes: notes, text: text)])
        }
    }

    private mutating func add(_ project: Project, _ source: URL, license: String? = nil, blocks: [Block]) {
        var entry = entries[project, default: Entry()]
        if let license { entry.addLicense(license) }
        entry.addSource(source)
        entry.blocks += blocks.map { block in
            var block = block
            block.license = license
            return block
        }
        entries[project] = entry
    }

    private func notice(_ project: Project, _ entry: Entry, extraSources: [URL]) throws -> LicenseNotice {
        guard !entry.blocks.isEmpty else { throw invalid }
        var sourceEntry = entry
        for source in extraSources { sourceEntry.addSource(source) }
        var body = ""
        var length = 0
        var links: [LicenseNotice.Link] = []
        func append(_ text: String, url: URL? = nil) {
            let count = text.utf16.count
            if let url { links.append(.init(range: NSRange(location: length, length: count), url: url)) }
            body += text
            length += count
        }
        for block in entry.blocks {
            if !body.isEmpty { append("\n\n") }
            if entry.licenses.count > 1, let license = block.license { append("\(LicenseNotice.words(for: license))\n") }
            if !block.heading.isEmpty {
                for segment in block.heading { append(segment.text, url: segment.url) }
                append("\n")
            }
            for note in block.notes {
                for segment in note { append(segment.text, url: segment.url) }
                append("\n")
            }
            if !block.notes.isEmpty || !block.heading.isEmpty { append("\n") }
            switch block.text {
            case let .literal(text): append(text)
            case let .named(id):
                guard let text = texts[id] else { throw invalid }
                append(text)
            }
        }
        return LicenseNotice(name: project.name, version: project.version, licenses: entry.licenses,
                             sources: sourceEntry.sources, body: body, links: links)
    }

    private enum NoteSection {
        case rust, standard, component

        var prefixes: [String] {
            switch self {
            case .rust:
                ["This package has no such license file. The text comes from the ",
                 "This package has no license file. The standard text is shown.", "Copyright holders: "]
            case .standard:
                ["Copyright: ", "Authors: ", "The toolchain did not supply a package license file. The standard text is shown.",
                 "Copyright holders: ", "[Source code for this version]("]
            case .component:
                ["Part of ", "The source has no license file. It declares its license [here](", "Copyright holders: ",
                 "The complete source code and build steps of this program are public at "]
            }
        }
    }

    private mutating func readNotes(_ section: NoteSection) throws -> [[Segment]] {
        var notes: [[Segment]] = []
        while let line, line.hasPrefix("  ") {
            let content = line.dropFirst(2)
            guard section.prefixes.contains(where: { content.hasPrefix($0) }) else { throw invalid }
            index += 1
            if content.hasPrefix("The complete source code and build steps of this program are public at ") {
                let (description, tail) = try parts(content, at: " are public at ")
                let (url, ending) = try parts(tail, at: ", so anyone can rebuild it with a changed version of ")
                notes.append([Segment(text: "\(description) are public at "),
                              Segment(text: try inline(url), url: try webURL(inline(url))),
                              Segment(text: ", so anyone can rebuild it with a changed version of \(try inline(ending))")])
            } else {
                notes.append(try linkedNote(content))
            }
        }
        return notes
    }

    private func linkedNote(_ line: Substring) throws -> [Segment] {
        var segments: [Segment] = []
        var start = line.startIndex
        var cursor = start
        while cursor < line.endIndex {
            let char = line[cursor]
            if char == "\\" {
                line.formIndex(after: &cursor)
                guard cursor < line.endIndex else { throw invalid }
                line.formIndex(after: &cursor)
            } else if char == "[" {
                if cursor > start { segments.append(Segment(text: try unescape(line[start..<cursor]))) }
                let (segment, rest) = try markdownLink(line[cursor...])
                segments.append(segment)
                cursor = rest.startIndex
                start = cursor
            } else {
                line.formIndex(after: &cursor)
            }
        }
        if start < cursor { segments.append(Segment(text: try unescape(line[start..<cursor]))) }
        return segments
    }

    private var startsText: Bool {
        line?.hasPrefix("<a id=") == true || line?.hasPrefix("[License text]") == true
    }

    private mutating func readTexts() throws -> [Text] {
        var texts = [try readText()]
        while startsText { texts.append(try readText()) }
        return texts
    }

    private mutating func readText() throws -> Text {
        if line?.hasPrefix("<a id=") == true {
            let id = try textID(take(prefix: "<a id=\""), suffix: "\"></a>")
            guard texts[id] == nil else { throw invalid }
            try gap()
            let text = try readFence()
            texts[id] = text
            return .named(id)
        }
        let id = try textID(take(prefix: "[License text](#"), suffix: ")")
        try gapIfNotEnd()
        return .named(id)
    }

    private func textID(_ value: Substring, suffix: String) throws -> Substring {
        let prefix = "license-text-"
        guard value.hasPrefix(prefix), value.hasSuffix(suffix) else { throw invalid }
        let id = value.dropLast(suffix.count)
        let digits = id.dropFirst(prefix.count)
        guard digits.first != "0", !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { throw invalid }
        return id
    }

    private mutating func readFence() throws -> String {
        guard let fence = line, fence.count >= 3, fence.allSatisfy({ $0 == "`" }) else { throw invalid }
        index += 1
        let start = index
        while let line, line != fence { index += 1 }
        guard line != nil else { throw invalid }
        let text = lines[start..<index].joined(separator: "\n")
        guard text.contains(where: { !$0.isWhitespace }), text.range(of: fence) == nil else { throw invalid }
        index += 1
        try gapIfNotEnd()
        return text
    }

    private func rustProject(_ bullet: Substring, filename: Bool) throws -> (Project, URL, String?) {
        let (link, rest) = try markdownLink(bullet)
        guard let url = link.url, rest.first == " " else { throw invalid }
        let tail = rest.dropFirst()
        if filename {
            let (version, file) = try parts(tail, at: ": ")
            return (Project(name: link.text, version: try rustVersion(version)), url, try inline(file))
        }
        return (Project(name: link.text, version: try rustVersion(tail)), url, nil)
    }

    private func rustVersion(_ value: Substring) throws -> String {
        let version = try inline(value)
        guard version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+[-+._A-Za-z0-9]*\z"#, options: .regularExpression) != nil else {
            throw invalid
        }
        return version
    }

    private func markdownLink(_ value: Substring) throws -> (Segment, Substring) {
        guard value.first == "[" else { throw invalid }
        let start = value.index(after: value.startIndex)
        var end = start
        while end < value.endIndex, value[end] != "]" {
            if value[end] == "\\" { value.formIndex(after: &end) }
            guard end < value.endIndex else { throw invalid }
            value.formIndex(after: &end)
        }
        guard end < value.endIndex, value[end...].hasPrefix("](") else { throw invalid }
        let address = value.index(end, offsetBy: 2)
        guard let close = value[address...].firstIndex(of: ")") else { throw invalid }
        let link = Segment(text: try inline(value[start..<end]), url: try webURL(String(value[address..<close])))
        return (link, value[value.index(after: close)...])
    }

    private func webURL(_ value: String) throws -> URL {
        guard let url = URL(string: value, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host()?.isEmpty == false, url.user() == nil else { throw invalid }
        return url
    }

    private func inline(_ value: Substring) throws -> String {
        guard let first = value.first, !first.isWhitespace, value.last?.isWhitespace == false else { throw invalid }
        return try unescape(value)
    }

    private func unescape(_ value: Substring) throws -> String {
        var result = ""
        var characters = value.makeIterator()
        while let char = characters.next() {
            if char == "\\" {
                guard let escaped = characters.next(), Self.inlineEscapes.contains(escaped) else { throw invalid }
                result.append(escaped)
            } else {
                guard !Self.inlineEscapes.contains(char) else { throw invalid }
                result.append(char)
            }
        }
        return result
    }

    private func parts(_ value: Substring, at separator: String, fromEnd: Bool = false) throws -> (Substring, Substring) {
        guard let split = value.range(of: separator, options: fromEnd ? .backwards : []) else { throw invalid }
        return (value[..<split.lowerBound], value[split.upperBound...])
    }

    private mutating func take(_ expected: String) throws {
        guard isAt(expected) else { throw invalid }
        index += 1
    }

    private mutating func take(prefix: String) throws -> Substring {
        guard let line, line.hasPrefix(prefix) else { throw invalid }
        index += 1
        return line.dropFirst(prefix.count)
    }

    private mutating func gapIfNotEnd() throws {
        if line != nil { try gap() }
    }

    private mutating func gap() throws {
        guard line == "" else { throw invalid }
        skipGaps()
    }

    private mutating func skipGaps() {
        while line == "" { index += 1 }
    }
}
