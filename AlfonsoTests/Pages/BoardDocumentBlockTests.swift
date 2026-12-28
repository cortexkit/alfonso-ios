import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Board documents: the four producer kinds that share one shape.
///
/// These fixtures are the real shapes measured on the live fleet rather than
/// invented ones, because the subsets differ by kind and a renderer written for
/// an imagined canonical arrangement would be correct for none of them: of 49
/// live artifact blocks 49 carry a title, 36 a summary, 30 a path and only 10 a
/// body, while report blocks carry a summary over a path with no body at all.
struct BoardDocumentBlockTests {

    private func block(kind: String, props: [String: Any], digestTitle: String) throws -> BoardBlock {
        let payload: [String: Any] = [
            "blockId": "b1",
            "lane": kind == "status" || kind == "health" ? "status" : "artifacts",
            "kind": kind,
            "rev": 1,
            "digest": ["title": digestTitle],
            "props": props,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(BoardBlock.self, from: data)
    }

    /// The kind that was invisible: 49 live blocks, the most written kind on the
    /// fleet, previously decoding to `.opaque` and rendering as nothing.
    @Test func anArtifactDecodesAsADocument() throws {
        let decoded = try block(
            kind: "artifact",
            props: [
                "title": "Capability grammar spec + all-module cuts draft",
                "path": "docs/specs/capability-grammar.md",
                "note": "requires/provides/must-never-reach + 18 module umbrella cuts.",
            ],
            digestTitle: "Capability grammar spec + all-module cuts draft")

        guard case let .document(props) = decoded.props else {
            Issue.record("expected a document arm, got \(decoded.props)")
            return
        }
        #expect(props.path == "docs/specs/capability-grammar.md")
        #expect(props.note?.hasPrefix("requires/provides") == true)
        // The renderer labels the row from the block's own kind, so it must
        // survive the shared arm rather than being flattened into "document".
        #expect(decoded.kind == "artifact")
    }

    /// The note kind carries its content under `text` while the others use
    /// `body`. A renderer that read only `body` would draw an empty note.
    @Test func aNoteResolvesItsContentFromTheTextKey() throws {
        let decoded = try block(
            kind: "note",
            props: ["title": "The protection ladder", "text": "Three rungs, ordered by what survives."],
            digestTitle: "The protection ladder")

        guard case let .document(props) = decoded.props else {
            Issue.record("expected a document arm, got \(decoded.props)")
            return
        }
        #expect(props.body == nil)
        #expect(props.content == "Three rungs, ordered by what survives.")
    }

    /// A report is a summary over a path with no body — the subset that proves
    /// the renderer cannot require content to draw something useful.
    @Test func aReportCarriesASummaryWithoutABody() throws {
        let decoded = try block(
            kind: "report",
            props: [
                "title": "PLEXUS explainer",
                "path": "docs/explainer/index.html",
                "summary": "Nine sections: what it is, the authority chain, all 18 vendors.",
            ],
            digestTitle: "PLEXUS explainer — the full picture")

        guard case let .document(props) = decoded.props else {
            Issue.record("expected a document arm, got \(decoded.props)")
            return
        }
        #expect(props.content == nil)
        #expect(props.summary?.hasPrefix("Nine sections") == true)
    }

    /// Health is deliberately NOT modelled: nested counter objects, pure
    /// bookkeeping, and 38 of them live. Pinning this keeps a future widening of
    /// the document arm from silently pulling bookkeeping onto a reader's board.
    @Test func healthStaysUnmodelled() throws {
        let decoded = try block(
            kind: "health",
            props: ["cleanup": ["lastBoardsExamined": 42], "rung2Counters": ["proseQuestionsAtTurnEnd": 36]],
            digestTitle: "Board update")

        guard case .opaque = decoded.props else {
            Issue.record("health must stay opaque, got \(decoded.props)")
            return
        }
    }

    /// The header cannot be empty: a document with no title of its own falls back
    /// to the digest title, which the producer guarantees on every non-health
    /// block (157 of 157 measured live).
    @Test func aTitlelessDocumentStillHasAHeader() throws {
        let decoded = try block(
            kind: "markdown",
            props: ["body": "Their bet: in-process plugin tree."],
            digestTitle: "DeepSeek Harness survey")

        guard case let .document(props) = decoded.props else {
            Issue.record("expected a document arm, got \(decoded.props)")
            return
        }
        #expect(props.title == nil)
        #expect(decoded.digest.title == "DeepSeek Harness survey")
    }
}
