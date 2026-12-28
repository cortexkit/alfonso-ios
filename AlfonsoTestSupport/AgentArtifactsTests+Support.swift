import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Fixtures for the Artifacts tab's rules, in the shapes prefrontal serves.
enum ArtifactRows {
    static let computer = "computer-a"

    static func review(
        _ id: String, kind: ReviewSubject.Kind = .file, path: String? = "/work/plan.md", artifact: String? = nil,
        subjectAsk: String? = nil, askId: String? = nil, title: String? = nil, notes: Int = 1, open: Int = 1,
        updated: Int64 = 1_000, lastReply: Int64? = nil
    ) -> ReviewSummary {
        var subject = ReviewSubject(kind: kind)
        switch kind {
        case .file: subject.path = path
        case .diff: subject.repository = "/work/repo"; subject.base = "a"; subject.head = "b"
        case .artifact: subject.artifact = artifact; subject.ask = subjectAsk
        }
        return ReviewSummary(
            id: id, agentId: "agent-a", askId: askId, subject: subject, createdAtMs: .milliseconds(updated),
            updatedAtMs: .milliseconds(updated), rounds: 1, notes: notes, openNotes: open, title: title,
            agentReplies: lastReply == nil ? 0 : 1, lastAgentReplyAtMs: lastReply.map { .milliseconds($0) })
    }

    static func item(
        _ id: String, kind: String = "file", mime: String = "image/png", title: String = "shot.png",
        bytes: Int? = 412_000, created: Int64 = 1_000, url: String? = nil
    ) -> AgentArtifactItem {
        AgentArtifactItem(artifactId: id, title: title, kind: kind, mime: mime, byteCount: bytes,
                          createdAt: created, url: url)
    }

    /// A `review.list` reply body.
    static func reviewPage(_ reviews: [ReviewSummary], next: String? = nil) throws -> Data {
        struct Page: Encodable {
            let reviews: [ReviewSummary]
            let nextCursor: String?
        }
        return try JSONEncoder().encode(Page(reviews: reviews, nextCursor: next))
    }

    /// An `artifact.list_for_user` reply body, with its keys camelized as the live
    /// client hands it over.
    static func artifactPage(_ items: [AgentArtifactItem], next: String? = nil) throws -> Data {
        var object: [String: Any] = ["items": items.map { item -> [String: Any] in
            var row: [String: Any] = ["artifactId": item.artifactId, "sealed": true]
            row["title"] = item.title
            row["kind"] = item.kind
            row["mime"] = item.mime
            row["byteCount"] = item.byteCount
            row["createdAt"] = item.createdAt
            row["url"] = item.url
            return row
        }]
        object["nextCursor"] = next
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func defaults() -> UserDefaults {
        let suite = "artifact-rows-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
