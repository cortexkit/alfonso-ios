import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Board V3 thread lanes, decoded through the phone's own board read from the
/// producer's pinned fixture.
///
/// The fixture is vendored, never fetched: the digest pins the exact bytes the
/// producer published at v3.0, so a byte edited in this checkout and a newer
/// producer revision read as different failures with opposite remedies.
///
/// The fixture carries `laneBlocks` alone; the phone's read decodes a whole
/// `board.state` reply, so the entries are wrapped in the minimal envelope the
/// daemon sends around them. Decoding runs through the same key normalization
/// the transport applies to every reply, which is the point: the wire spells
/// these entries in snake_case while the rest of board.state is camelCase, and
/// a decoder proven only against the raw file has not been proven on the phone.
@MainActor
struct BoardLaneVectorTests {
    static let sourceTag = "board-wire-v3.0"
    static let expectedSHA256 = "d991bf85014564931820b000f107c229647bd77d6656a95badc172c89fd9628f"

    private static var heldURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("board-wire-v3.json")
    }

    private static func heldBytes() throws -> Data {
        try Data(contentsOf: heldURL)
    }

    /// A board.state reply carrying the fixture's lane entries verbatim, after
    /// the transport's key normalization.
    private static func envelope() throws -> Data {
        let root = try #require(
            try JSONSerialization.jsonObject(with: heldBytes()) as? [String: Any])
        let reply: [String: Any] = [
            "roomId": "rm_fixture", "sessionId": "ses_fixture", "vocabulary": "board.v1",
            "servedSeq": 1, "lanes": ["status"], "blocks": [],
            "laneBlocks": try #require(root["laneBlocks"]),
        ]
        return try JSONSerialization.data(withJSONObject: JSONKeyNormalizer.camelize(reply))
    }

    @Test func theHeldFixtureIsTheProducersPublishedBytes() throws {
        let sha256 = SHA256.hash(data: try Self.heldBytes())
            .map { String(format: "%02x", $0) }.joined()
        #expect(sha256 == Self.expectedSHA256, """
            the vendored fixture does not match the bytes published at \
            \(Self.sourceTag): a local edit is corruption to restore, a producer \
            re-mint is a revision to adopt deliberately and re-pin
            """)
        let root = try #require(try JSONSerialization.jsonObject(with: try Self.heldBytes()) as? [String: Any])
        let version: String? = root["version"] as? String
        #expect(version == "3.0")
    }

    /// Every well-formed lane decodes typed; the one malformed lane is opaque and
    /// counted, and it costs its siblings nothing.
    ///
    /// The lane entries are spelled snake_case on the wire (`updated_at_ms`,
    /// `ref_state`, `since_ms`) while the transport camelizes every reply key
    /// before decoding, so this decode is only proven by running that transform
    /// first — a decoder that read the raw file correctly once turned every lane
    /// opaque on the phone.
    @Test func theFixtureLanesDecodeTypedThroughThePhoneRead() async throws {
        let state = try await FixtureReplyClient(reply: try Self.envelope())
            .boardState(agentID: "agent_fixture")

        let entries = state.laneBlocks
        #expect(entries.count == 4, "four entries are published; none may be dropped")

        let lanes = entries.compactMap { entry -> BoardLaneBlock? in
            if case let .lane(lane) = entry { return lane }
            return nil
        }
        // Exactly one entry is malformed by construction.
        #expect(BoardLanePresentation.unreadableLine(entries) == "1 thread could not be read by this build.")
        #expect(lanes.map { $0.id } == ["ln_11111111", "ln_22222222", "ln_33333333"])

        let release = try #require(lanes.first)
        #expect(release.title == "release")
        #expect(release.updatedAtMs == 1_700_000_400_000)
        #expect(release.items.map { $0.state } == ["pending", "active", "done", "blocked", "blocked"])
        let rotten = try #require(release.items.first { $0.text == "read operator answer" }?.wait)
        #expect(rotten.on == "user")
        #expect(rotten.ref == "ask:ask_0123abcd")
        #expect(rotten.refState == "terminal")
        #expect(rotten.rotten == true)
        #expect(rotten.sinceMs == 1_700_000_000_000)
        let attached = try #require(release.attached?.first)
        #expect(attached.kind == "work" && attached.terminal == true)

        let delegations = lanes[1]
        let peer = try #require(delegations.items.first { $0.text == "receive peer delta" }?.wait)
        #expect(peer.agentId == "agent_fusi" && peer.displayName == "FUSI")

        let edges = lanes[2]
        let message = try #require(edges.items.first { $0.text == "read peer message" }?.wait)
        #expect(message.sender == "FUSI" && message.excerpt?.isEmpty == false)
        let absent = try #require(edges.items.first { $0.text == "resolve absent target" }?.wait)
        #expect(absent.refState == "unknown", "an unresolvable target must arrive as unknown, never pending")
    }

    /// The golden pins reword-is-new: an item's id is a hash of its text.
    @Test func theGoldenPinsThatRewordingMakesANewItem() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: try Self.heldBytes()) as? [String: Any])
        let golden = try #require(root["golden"] as? [String: Any])
        #expect(golden["rule"] as? String == "reword-is-new")
        let before = try #require(golden["before"] as? [String: Any])
        let after = try #require(golden["after"] as? [String: Any])
        #expect(before["text"] as? String != after["text"] as? String)
        #expect(before["id"] as? String != after["id"] as? String,
            "a reworded item must carry a new id, so clients can animate a replace without agent bookkeeping")
    }

    @Test func theHeldBoardFollowThroughFixtureMatchesItsDigest() throws {
        let digest = SHA256.hash(data: try Self.followThroughBytes())
            .map { String(format: "%02x", $0) }.joined()

        #expect(digest == Self.followThroughSHA256)
    }

    @Test func boardFollowThroughFieldsDecodeThroughThePhoneBoardStateRead() async throws {
        let state = try await FixtureReplyClient(reply: Self.followThroughReply())
            .boardState(agentID: "agent_fixture")
        let lane = try #require(state.laneBlocks.compactMap { entry -> BoardLaneBlock? in
            if case let .lane(lane) = entry { return lane }
            return nil
        }.first)
        let done = try #require(lane.items.first { $0.id == "d8143fa6" })
        let active = try #require(lane.items.first { $0.id == "21af4108" })
        let itemWait = try #require(lane.items.first { $0.id == "31b89dfd" })
        let peerWait = try #require(lane.items.first { $0.id == "5481488b" })

        #expect(done.state == "done")
        #expect(done.changedAtMs == 1_791_908_489_137)
        #expect(done.etaMs == nil)
        #expect(active.state == "active")
        #expect(active.changedAtMs == 1_791_932_929_208)
        #expect(active.etaMs == 1_791_940_129_206)
        #expect(active.followUp == "Check the phone renders due in and updated ago.")
        #expect(itemWait.state == "blocked")
        #expect(itemWait.etaMs == 1_791_940_129_206)
        #expect(itemWait.noteRef == "note:4615")
        #expect(itemWait.wait?.agentId == "agent_00000000000000b2")
        #expect(itemWait.wait?.ref == "item:agent_00000000000000b2/21af4108")
        #expect(itemWait.wait?.refState == "pending")
        #expect(itemWait.wait?.sinceMs == 1_791_932_929_219)
        #expect(peerWait.state == "blocked")
        #expect(peerWait.etaMs == 1_791_954_529_219)
        #expect(peerWait.wait?.agentId == "agent_00000000000000a1")
        #expect(peerWait.wait?.displayName == "CKIOS")
        #expect(peerWait.wait?.ref == "peer:agent_00000000000000a1")
        #expect(peerWait.wait?.refState == "pending")
        #expect(peerWait.wait?.sinceMs == 1_791_932_929_219)
    }

    private static let followThroughSHA256 = "5f4a0bf1f3cf63071d0177c847fff7dac30bc482f6eb54dd8a4dde9660256716"

    private static var followThroughURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("board-follow-through-v1", isDirectory: true)
            .appendingPathComponent("board-state.json")
    }

    private static func followThroughBytes() throws -> Data {
        try Data(contentsOf: followThroughURL)
    }

    /// The served slice omits the block and lane arrays that BoardState requires.
    /// Supply empty arrays, then mirror transport's recursive key normalization so
    /// snake_case item fields use the same decode path as a live reply.
    private static func followThroughReply() throws -> Data {
        var raw = try #require(
            JSONSerialization.jsonObject(with: followThroughBytes()) as? [String: Any])
        raw["lanes"] = []
        raw["blocks"] = []
        let camelized = JSONKeyNormalizer.camelize(raw)
        return try JSONSerialization.data(withJSONObject: camelized)
    }
}

/// Serves one canned reply to any call, so the test pins exactly what bytes
/// reach the decoder.
private struct FixtureReplyClient: ManagementClient {
    let reply: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reply
    }
}
