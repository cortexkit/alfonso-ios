import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The two shapes an artifact block arrives in.
///
/// An artifact carries a body OR a path: a body is the deliverable inline, a
/// path points at it on disk because the file IS the deliverable. Both fields
/// are optional on the wire, and a decoder that required either one would fail
/// the block — which fails the whole board, since one element's failure fails
/// the array.
struct ArtifactPointerTests {

    /// A pointer artifact decodes: no body, path and note present.
    ///
    /// This exact shape made a live board unreadable, so the test carries a real
    /// block's fields rather than a minimal one.
    @Test func aPointerArtifactDecodes() throws {
        let json = """
        {"kind":"show","props":{
          "title":"Directory to project_id cutover design v1",
          "note":"Rulings folded. Ready for review before the gate fires.",
          "path":"docs/plans/harbor-map-v1.md"}}
        """

        let props = try decodeShowProps(json)

        #expect(props.body == nil)
        #expect(props.path == "docs/plans/harbor-map-v1.md")
        #expect(props.note == "Rulings folded. Ready for review before the gate fires.")
    }

    /// An inline artifact still decodes, so relaxing the body did not move the
    /// requirement onto the other shape.
    @Test func anInlineArtifactStillDecodes() throws {
        let props = try decodeShowProps("""
        {"kind":"show","props":{"title":"Report","body":"the whole thing"}}
        """)

        #expect(props.body == "the whole thing")
        #expect(props.path == nil)
    }

    /// A pointer artifact survives board decoding as a typed block.
    ///
    /// Counting blocks is NOT enough to prove that. A block whose props fail to
    /// decode now degrades to `.opaque` rather than throwing, so it still
    /// appears in the array — a count-only assertion would pass on a board whose
    /// artifacts had all silently lost their fields, which is the failure the
    /// degraded count exists to expose. So this asserts the typed props arrived
    /// AND that nothing degraded.
    @Test func aBoardCarryingAPointerArtifactDecodesWholly() throws {
        // Field-for-field the shape the daemon serves, including `digest`, which
        // BoardBlock requires. A fixture missing a required field would fail for
        // its own reasons and prove nothing about the pointer shape.
        let board = """
        {"roomId":"rm_board_x","sessionId":"ses_x","vocabulary":"v1","servedSeq":9,
         "lanes":["artifacts"],"blocks":[
          {"blockId":"a","lane":"artifacts","kind":"show","rev":1,
           "digest":{"badge":"show","title":"Inline"},
           "props":{"title":"Inline","body":"text"}},
          {"blockId":"b","lane":"artifacts","kind":"show","rev":1,
           "digest":{"badge":"show","title":"Pointer"},
           "props":{"title":"Pointer","note":"n","path":"docs/x.md"}}
         ]}
        """

        let state = try JSONDecoder().decode(BoardState.self, from: Data(board.utf8))

        #expect(state.blocks.count == 2,
                "a pointer artifact must not take the blocks around it with it")
        #expect(state.degradedBlockCount == 0,
                "the pointer block decoded as opaque, so its fields are gone")
        guard case let .show(pointer) = state.blocks[1].props else {
            Issue.record("the pointer block did not decode as a show artifact")
            return
        }
        #expect(pointer.path == "docs/x.md")
        #expect(pointer.note == "n")
    }

    private func decodeShowProps(_ json: String) throws -> BoardShowProps {
        struct Wrapper: Decodable { let props: BoardShowProps }
        return try JSONDecoder().decode(Wrapper.self, from: Data(json.utf8)).props
    }
}
