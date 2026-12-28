import Foundation

/// Presentation context supplied by the agent that owns a passage of text.
/// Rendering does not depend on how the agent list obtains this record.
package struct ProjectInformation: Codable, Hashable, Sendable {
    package struct Repository: Codable, Hashable, Sendable {
        package var host: String?
        package var owner: String?
        package var name: String?

        package init(host: String? = nil, owner: String? = nil, name: String? = nil) {
            self.host = host
            self.owner = owner
            self.name = name
        }
    }

    package var id: String
    package var name: String? = nil
    package var roots: [String]? = nil
    package var repository: Repository? = nil

    package init(id: String, name: String? = nil, roots: [String]? = nil, repository: Repository? = nil) {
        self.id = id
        self.name = name
        self.roots = roots
        self.repository = repository
    }
}

/// Adds links only to the drawn Markdown. The stored source remains untouched.
package enum TextReferenceLinks {
    package struct Reference: Decodable, Equatable {
        package let start: Int
        package let end: Int
        package let kind: String
        package let target: String

        package init(start: Int, end: Int, kind: String, target: String) {
            self.start = start
            self.end = end
            self.kind = kind
            self.target = target
        }
    }

    package struct Response: Decodable {
        package let rules: Int
        package let references: [Reference]

        package init(rules: Int, references: [Reference]) {
            self.rules = rules
            self.references = references
        }
    }

    private struct Resolution {
        let markdown: String
        let markdownWithIDs: String
        let chat: String
        let mentions: [Reference]

        func text(tableLinks: Bool, ids: Bool) -> String { ids ? markdownWithIDs : tableLinks ? markdown : chat }
    }

    /// Ask, artifact and work item ids. Only room posts link them, as on the
    /// desktop: that is where the person asked for them.
    private static let idKinds: Set<String> = ["ask", "artifact", "work_item"]

    private struct Key: Hashable {
        let text: String
        let repository: ProjectInformation.Repository?
        let names: [String]
    }

    /// What the library reads beside the text: the project's record, and the names of several words that an
    /// `@` may be meant for. A name of one word is found without being named here.
    private struct Context: Encodable {
        let project: ProjectInformation?
        let names: [String]

        private enum Keys: String, CodingKey { case names = "mention_names" }

        func encode(to encoder: any Encoder) throws {
            try project?.encode(to: encoder)
            var container = encoder.container(keyedBy: Keys.self)
            if !names.isEmpty { try container.encode(names, forKey: .names) }
        }
    }

    /// The resolver is pure and independent of UIKit. A lock lets rich-reply
    /// preparation and synchronous layout share answers without duplicate calls.
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var values: [Key: Resolution] = [:]
        var live: [(key: Key, value: Resolution)] = []
        private var insertionOrder: [Key] = []

        /// Called with the lock held. Drop the oldest half in one batch so
        /// source and injected aliases cannot accumulate across conversations.
        func retain(_ value: Resolution, for key: Key) {
            if values.updateValue(value, forKey: key) == nil {
                insertionOrder.append(key)
            }
            guard values.count > TextReferenceLinks.retainedLimit else { return }
            let removedCount = insertionOrder.count / 2
            for key in insertionOrder.prefix(removedCount) {
                values.removeValue(forKey: key)
            }
            insertionOrder.removeFirst(removedCount)
        }
    }
    private static let cache = Cache()

    /// All retained source keys and injected aliases share this budget.
    package static let retainedLimit = 1_000

    /// Counts the lookups and resolver calls made while a test binds it.
    /// Bound per task, so tests running side by side never see each
    /// other's counts.
    package final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var _lookups = 0
        private var _resolutions = 0
        package var lookups: Int { lock.withLock { _lookups } }
        package var resolutions: Int { lock.withLock { _resolutions } }
        fileprivate func noteLookup() { lock.withLock { _lookups += 1 } }
        fileprivate func noteResolution() { lock.withLock { _resolutions += 1 } }

        package init() {}
    }
    @TaskLocal package static var probe: Probe?

    /// A read-only test seam; the lock also covers background preparation.
    package static var retainedCountForTesting: Int {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return cache.values.count
    }

    /// `ids` also links ask, artifact and work item ids; room posts pass it,
    /// and they keep table links, so `tableLinks` doesn't apply with it.
    package static func markdown(_ source: String, project: ProjectInformation? = nil, transient: Bool = false,
                         tableLinks: Bool = true, ids: Bool = false) -> String {
        resolution(source, project: project, transient: transient).text(tableLinks: tableLinks, ids: ids)
    }

    /// The same cached library call supplies mention spans and issue links. `names` are the names of several
    /// words that the text may address (`MentionDisplaySnapshot.namesOfSeveralWords`).
    package static func mentions(in source: String, names: [String] = [], transient: Bool = false) -> [Reference] {
        resolution(source, project: nil, names: names, transient: transient).mentions
    }

    private static func resolution(_ source: String, project: ProjectInformation?, names: [String] = [],
                                   transient: Bool) -> Resolution {
        let probe = Self.probe
        probe?.noteLookup()
        let key = Key(text: source, repository: project?.repository, names: names)
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let cached = cache.values[key] { return cached }
        if let cached = cache.live.last(where: { $0.key == key }) {
            if !transient { cache.retain(cached.value, for: key) }
            return cached.value
        }
        probe?.noteResolution()
        let result = resolve(source, project: project, names: names)
        if transient {
            cache.live.append((key, result))
            if cache.live.count > 8 { cache.live.removeFirst(cache.live.count - 8) }
        } else {
            cache.retain(result, for: key)
        }
        return result
    }

    private static func resolve(_ source: String, project: ProjectInformation?, names: [String]) -> Resolution {
        MarkdownReadMeter.note(.references, source)
        var project = project
        if let repository = project?.repository,
           repository.host == nil || repository.owner == nil || repository.name == nil {
            project?.repository = nil
        }
        let context = project == nil && names.isEmpty ? nil : Context(project: project, names: names)
        let projectJSON = context.flatMap { try? JSONEncoder().encode($0) }
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
        guard let json = try? OccipitalReferenceResolver.references(in: source, project: projectJSON),
              let response = try? JSONDecoder().decode(Response.self, from: Data(json.utf8))
        else { return Resolution(markdown: source, markdownWithIDs: source, chat: source, mentions: []) }
        let withIDs = response.references.filter { $0.kind != "mention" }
        let links = withIDs.filter { !idKinds.contains($0.kind) }
        let linked = injecting(links, into: source)
        // UIKit table cells are labels. Keep their source unchanged so adding
        // links elsewhere cannot widen a table or suggest a tap that does nothing.
        let tables = source.contains("|") ? MarkdownBlock.parseSourced(source).compactMap { block -> Range<Int>? in
            if case .table = block.block { return block.span.byteRange }
            return nil
        } : []
        let chatReferences = links.filter { reference in
            !tables.contains { $0.overlaps(reference.start..<reference.end) }
        }
        let mentions = response.references.filter { reference in
            reference.kind == "mention" && !tables.contains { $0.overlaps(reference.start..<reference.end) }
        }
        return Resolution(markdown: linked, markdownWithIDs: injecting(withIDs, into: source),
                          chat: injecting(chatReferences, into: source), mentions: mentions)
    }

    /// Offsets belong to UTF-8, not Swift characters or TextKit's UTF-16 units.
    /// Build from the original bytes and reject a malformed span as a whole.
    package static func injecting(_ references: [Reference], into source: String) -> String {
        guard !references.isEmpty else { return source }
        let bytes = Array(source.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + references.count * 64)
        var cursor = 0
        for reference in references {
            guard reference.start >= cursor, reference.end > reference.start,
                  reference.end <= bytes.count,
                  String(bytes: bytes[reference.start..<reference.end], encoding: .utf8) != nil
            else { return source }
            let span = codeSpan(around: reference, in: bytes)
            let (start, end) = span ?? (reference.start, reference.end)
            guard start >= cursor else { return source }
            result.append(contentsOf: bytes[cursor..<start])
            result.append(91)
            result.append(contentsOf: bytes[reference.start..<reference.end])
            let target = span == nil ? reference.target : "\(codeIDScheme):\(reference.target)"
            result.append(contentsOf: "](\(target))".utf8)
            cursor = end
        }
        result.append(contentsOf: bytes[cursor...])
        return String(decoding: result, as: UTF8.self)
    }

    /// The link target that stands in for a code span holding only an id.
    /// Markdown draws a link written inside backticks as literal code, and it
    /// drops a code span's look inside a link's label, so the whole span
    /// becomes a link labelled with the bare id, and this scheme on its target
    /// tells `MarkdownAttributedText.inline` to draw it as code.
    package static let codeIDScheme = "cortexkit-code-id"

    /// The id that a code-span link (`codeIDScheme`) stands for.
    package static func codeID(_ url: URL) -> String? {
        guard url.scheme == codeIDScheme else { return nil }
        let id = String(url.absoluteString.dropFirst(codeIDScheme.count + 1))
        return id.isEmpty ? nil : id
    }

    /// The resolver also finds an id that fills a code span on its own, such
    /// as an ask id in backticks, with its range inside the backticks. This
    /// widens the range to the backticks, so the link replaces the whole span.
    private static func codeSpan(around reference: Reference, in bytes: [UInt8]) -> (Int, Int)? {
        guard idKinds.contains(reference.kind) else { return nil }
        var before = 0
        while reference.start - before > 0, bytes[reference.start - before - 1] == UInt8(ascii: "`") { before += 1 }
        var after = 0
        while reference.end + after < bytes.count, bytes[reference.end + after] == UInt8(ascii: "`") { after += 1 }
        guard before > 0, before == after else { return nil }
        return (reference.start - before, reference.end + after)
    }
}
