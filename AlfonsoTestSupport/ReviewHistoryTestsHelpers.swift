import Foundation
import Testing
@testable import Alfonso

@MainActor
enum ReviewHistoryTestsHelpers {
    static func round(_ number: Int, _ version: String, _ snapshot: ReviewSnapshot? = nil) -> ReviewRound {
        ReviewRound(number: number, version: version, sender: ReviewAuthor(kind: "user", id: nil),
                    createdAtMs: .milliseconds(Int64(number) * 1_000), sendId: "send-\(number)",
                    hasSnapshot: snapshot?.state == "stored", delivery: nil, snapshot: snapshot)
    }

    static func note(_ id: String, round: Int, anchor: MarkdownAnchor? = nil) throws -> ReviewNote {
        ReviewNote(id: id, clientNoteId: nil, round: round, author: ReviewAuthor(kind: "user", id: nil), kind: .comment,
                   anchor: try anchor.map { try ReviewAnchor(file: $0) }, text: "Note \(id).", replacement: nil,
                   severity: nil, attachments: [], state: .open, reason: nil, stateBy: nil, stateAtMs: nil,
                   createdAtMs: .milliseconds(0), replies: [])
    }

    static func stored(_ artifact: String, _ sha: String) -> ReviewSnapshot {
        ReviewSnapshot(state: "stored", artifactId: artifact, sha256: sha, sizeBytes: 10)
    }
}
