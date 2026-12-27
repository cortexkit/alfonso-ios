import Foundation

/// What kind of thing a row on an agent's Artifacts tab is, which decides its
/// icon and the reader that opens it.
enum AgentArtifactKind: String, Equatable, Sendable {
    case markdown, text, image, pdf, video, codeChange, link, other

    /// The kind of a file, from its name's extension.
    static func ofFile(named name: String) -> Self {
        let ext = ComputerPath(name).fileExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdown", "mkd": return .markdown
        case "txt", "text", "log", "json", "jsonl", "yaml", "yml", "toml", "csv", "tsv", "xml": return .text
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp": return .image
        case "pdf": return .pdf
        case "mp4", "mov", "m4v", "webm": return .video
        case "diff", "patch": return .codeChange
        default: return .other
        }
    }

    /// The kind of an artifact, from what prefrontal says it is: a link, or a file
    /// of some MIME type. A file whose type says nothing useful, such as
    /// `application/octet-stream`, falls back to its title's extension.
    static func ofArtifact(kind: String?, mime: String?, title: String?) -> Self {
        if kind == "link" { return .link }
        let type = (mime ?? "").lowercased().split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        switch type {
        case "text/markdown", "text/x-markdown": return .markdown
        case "application/pdf": return .pdf
        case "text/x-diff", "text/x-patch": return .codeChange
        case "application/json", "application/x-ndjson", "application/yaml", "application/xml": return .text
        default: break
        }
        if type.hasPrefix("image/") { return .image }
        if type.hasPrefix("video/") { return .video }
        if type.hasPrefix("text/") {
            // A text file named `.md` is still Markdown, whatever type it was
            // saved with.
            let named = title.map(ofFile(named:)) ?? .other
            return named == .markdown ? .markdown : .text
        }
        return title.map(ofFile(named:)) ?? .other
    }
}

/// What opening a row needs.
enum AgentArtifactOpening: Equatable, Sendable {
    /// A file on the agent's computer, at this absolute path.
    case file(path: String)
    /// A review of a code change, by its review id.
    case diffReview(reviewID: String)
    /// An artifact by id, with the ask it came with when it came with one.
    case artifact(id: String, askID: String?)
}

/// One row on an agent's Artifacts tab: a file, code change or artifact
/// under review with the agent, or an artifact the agent made.
struct AgentArtifact: Identifiable, Equatable, Sendable {
    /// `review:<id>` or `artifact:<id>`, so a review and an artifact never
    /// share an id.
    let id: String
    let title: String
    let kind: AgentArtifactKind
    /// The line under the title: the notes for a review ("3 open notes",
    /// "Done · 2 notes"), a short type and size for an artifact
    /// ("PNG · 412 KB"), or a link's host.
    let detail: String
    /// The latest activity: a review's last change or agent reply, or when
    /// an artifact was made.
    let activity: Date
    /// The agent replied in the review since the reader last had it open
    /// here (`ReviewViewedStore`), or ever, when it never was.
    let hasNewReply: Bool
    /// The review this row is, if it is one.
    let reviewID: String?
    /// Nil when the row names nothing the phone can open, such as an
    /// artifact review that names no artifact.
    let opening: AgentArtifactOpening?
    /// A sealed HTML file the agent made, which opens as a page with its
    /// files (`page.bundle {artifact}`), with its source a switch away.
    var opensAsPage = false
}

/// The rows on an agent's Artifacts tab, from what prefrontal listed.
enum AgentArtifactMerge {
    /// Builds the rows from the reviews and artifacts held.
    ///
    /// - An artifact with a review (an artifact subject naming its id) shows
    ///   once, as its review.
    /// - A review whose `askId` is among `pendingAskIDs` is a review request
    ///   still waiting, which the page shows above its tabs with the agent's
    ///   other asks, so it isn't a row until the ask is answered. Its
    ///   artifact, if it has one, still counts as reviewed and isn't a row
    ///   of its own either.
    /// - Rows with a new reply come first, then the rest; each group newest
    ///   activity first.
    static func rows(
        reviews: [ReviewSummary], artifacts: [AgentArtifactItem], pendingAskIDs: Set<String>,
        lastOpenedAtMs: (String) -> Int64?
    ) -> [AgentArtifact] {
        let byID = Dictionary(artifacts.map { ($0.artifactId, $0) }, uniquingKeysWith: { first, _ in first })
        let reviewed = Set(reviews.compactMap { review -> String? in
            review.subject.kind == .artifact ? review.subject.artifact : nil
        })
        var rows: [AgentArtifact] = []
        for review in reviews {
            if let ask = review.askId, pendingAskIDs.contains(ask) { continue }
            let item = review.subject.artifact.flatMap { byID[$0] }
            rows.append(row(for: review, artifact: item, lastOpenedAtMs: lastOpenedAtMs(review.id)))
        }
        for item in artifacts where !reviewed.contains(item.artifactId) {
            rows.append(row(for: item))
        }
        return sorted(rows)
    }

    static func sorted(_ rows: [AgentArtifact]) -> [AgentArtifact] {
        rows.sorted { lhs, rhs in
            if lhs.hasNewReply != rhs.hasNewReply { return lhs.hasNewReply }
            if lhs.activity != rhs.activity { return lhs.activity > rhs.activity }
            return lhs.id < rhs.id
        }
    }

    /// A review's row. `artifact` is the listed artifact an artifact review
    /// names, when the artifact list holds it, for its type.
    static func row(for review: ReviewSummary, artifact: AgentArtifactItem?, lastOpenedAtMs: Int64?) -> AgentArtifact {
        let subject = review.subject
        let lastReply = review.lastAgentReplyAtMs.flatMap(milliseconds)
        let activityMs = max(milliseconds(review.updatedAtMs) ?? 0, lastReply ?? 0)
        let kind: AgentArtifactKind
        let opening: AgentArtifactOpening?
        let fallbackTitle: String
        switch subject.kind {
        case .file:
            let path = subject.path
            kind = AgentArtifactKind.ofFile(named: review.title ?? path ?? "")
            opening = path.map { .file(path: $0) }
            fallbackTitle = path.map { ComputerPath($0).name } ?? review.id
        case .diff:
            kind = .codeChange
            opening = .diffReview(reviewID: review.id)
            fallbackTitle = subject.repository.map { ComputerPath($0).name } ?? review.id
        case .artifact:
            kind = artifact.map { AgentArtifactKind.ofArtifact(kind: $0.kind, mime: $0.mime, title: $0.title) }
                ?? AgentArtifactKind.ofFile(named: review.title ?? "")
            opening = subject.artifact.map { .artifact(id: $0, askID: subject.ask) }
            fallbackTitle = artifact?.title ?? subject.artifact ?? review.id
        }
        let hasNewReply: Bool = {
            guard let lastReply else { return false }
            guard let lastOpenedAtMs else { return true }
            return lastReply > lastOpenedAtMs
        }()
        return AgentArtifact(
            id: "review:\(review.id)",
            title: review.title ?? fallbackTitle,
            kind: kind,
            detail: notesLine(notes: review.notes, open: review.openNotes),
            activity: date(activityMs),
            hasNewReply: hasNewReply,
            reviewID: review.id,
            opening: opening)
    }

    /// An artifact's row, for an artifact no review names.
    static func row(for item: AgentArtifactItem) -> AgentArtifact {
        let kind = AgentArtifactKind.ofArtifact(kind: item.kind, mime: item.mime, title: item.title)
        return AgentArtifact(
            id: "artifact:\(item.artifactId)",
            title: item.title ?? item.artifactId,
            kind: kind,
            detail: artifactLine(item, kind: kind),
            activity: date(item.createdAt ?? 0),
            hasNewReply: false,
            reviewID: nil,
            opening: .artifact(id: item.artifactId, askID: nil),
            opensAsPage: opensAsPage(item))
    }

    /// Whether a listed artifact opens as a page: a file, sealed, whose type
    /// is `text/html`. A link, a file still being written, or any other type
    /// opens as it always has.
    static func opensAsPage(_ item: AgentArtifactItem) -> Bool {
        let type = (item.mime ?? "").lowercased().split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return item.kind == "file" && item.sealed == true && type == "text/html"
    }

    /// "3 open notes" while any note is open; "Done · 2 notes" once none is.
    static func notesLine(notes: Int, open: Int) -> String {
        if open > 0 { return String(localized: .Artifacts.notesOpenCount(count: open)) }
        if notes > 0 { return String(localized: .Artifacts.artifactDone(notes: String(localized: .Artifacts.noteCount(count: notes)))) }
        return String(localized: .Artifacts.notesNone)
    }

    /// A link's host, or a file's short type and size, such as "PNG · 412 KB".
    static func artifactLine(_ item: AgentArtifactItem, kind: AgentArtifactKind) -> String {
        if kind == .link {
            return item.url.flatMap { URL(string: $0)?.host() } ?? String(localized: .Artifacts.artifactLink)
        }
        let type = shortType(mime: item.mime, title: item.title, kind: kind)
        guard let size = item.byteCount else { return type }
        return "\(type) · \(byteSize(size))"
    }

    /// A MIME type's short name: its subtype in capitals when that is a
    /// plain short word ("PNG", "PDF", "MP4"), otherwise the title's
    /// extension, otherwise the kind's name.
    static func shortType(mime: String?, title: String?, kind: AgentArtifactKind) -> String {
        let type = (mime ?? "").lowercased().split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        switch type {
        case "text/markdown", "text/x-markdown": return String(localized: .Artifacts.artifactMarkdown)
        case "text/plain": return String(localized: .Artifacts.docText)
        case "image/jpeg": return "JPEG"
        case "video/quicktime": return "MOV"
        default: break
        }
        let subtype = type.split(separator: "/").dropFirst().first.map(String.init) ?? ""
        if (1...4).contains(subtype.count), subtype.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return subtype.uppercased()
        }
        let ext = ((title ?? "") as NSString).pathExtension
        if (1...4).contains(ext.count) { return ext.uppercased() }
        switch kind {
        case .markdown: return String(localized: .Artifacts.artifactMarkdown)
        case .text: return String(localized: .Artifacts.docText)
        case .image: return String(localized: .Artifacts.artifactImage)
        case .pdf: return "PDF"
        case .video: return String(localized: .Artifacts.docVideo)
        case .codeChange: return String(localized: .Artifacts.artifactDiff)
        case .link: return String(localized: .Artifacts.artifactLink)
        case .other: return String(localized: .Artifacts.artifactFile)
        }
    }

    /// A size in decimal units, as Files shows them: "512 bytes", "412 KB",
    /// "3.4 MB". Written out rather than formatted by the locale, so the line
    /// reads the same everywhere.
    static func byteSize(_ bytes: Int) -> String {
        if bytes < 1_000 { return String(localized: .Artifacts.sizeBytes(count: bytes)) }
        let kilobytes = Int((Double(bytes) / 1_000).rounded())
        if kilobytes < 1_000 { return String(localized: .Artifacts.sizeKb(count: kilobytes)) }
        if bytes < 1_000_000_000 { return String(localized: .Artifacts.sizeMb(count: oneDecimal(Double(bytes) / 1_000_000))) }
        return String(localized: .Artifacts.sizeGb(count: oneDecimal(Double(bytes) / 1_000_000_000)))
    }

    private static func oneDecimal(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
    }

    private static func milliseconds(_ time: ReviewTime) -> Int64? {
        if case let .milliseconds(ms) = time { return ms }
        return nil
    }

    private static func date(_ ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000)
    }
}
