import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The agent directory's (Entorhinal's) two watches as its real handler served
/// them, recorded in its repository at the annotated tag `fleet-watch-v1.3` and
/// copied here byte for byte. Each record is `{op, request, frames}`: the
/// params the module received and the frames it sent back.
private enum FleetWatchSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/fleet-watch-v1")

    static func records(_ name: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    /// A record's notice bodies, as the phone's watch hands them on.
    static func notices(_ record: [String: Any]) throws -> [Data] {
        let frames = try #require(record["frames"] as? [[String: Any]])
        return try frames.filter { $0["type"] as? String == "StreamData" }.map { frame in
            let body = try JSONSerialization.data(withJSONObject: try #require(frame["body"]))
            return FedManagementWatch.normalised(body, verbatim: false)
        }
    }

    /// JSON with its keys sorted, so two encodings of one value compare equal.
    static func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct FleetWatchVectorTests {
    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try Data(contentsOf: FleetWatchSamples.folder.appendingPathComponent("SHA256SUMS"))
        #expect(FleetWatchSamples.sha256(sums) == "8ba1ce328d6b28df7e44e333460a1b7b65674e6314147b5b40b00085e8bb1bfa",
                "fleet-watch-v1.3's SHA256SUMS changed")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 7, "SHA256SUMS no longer lists the seven samples")
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            let file = try Data(contentsOf: FleetWatchSamples.folder.appendingPathComponent(String(parts[1])))
            #expect(FleetWatchSamples.sha256(file) == String(parts[0]), "\(parts[1]) differs from SHA256SUMS")
        }
    }

    @Test func identityNoticesDecode() throws {
        let resync = try JSONDecoder().decode(AgentFleetIdentityNotice.self, from: #require(
            try FleetWatchSamples.notices(FleetWatchSamples.records("identity-resync.json")[0]).first))
        #expect(resync.kind == AgentFleetIdentityNotice.resync)
        #expect(resync.token == "0123456789abcdef:4")

        let changes = try JSONDecoder().decode(AgentFleetIdentityNotice.self, from: #require(
            try FleetWatchSamples.notices(FleetWatchSamples.records("identity-changes.json")[0]).first))
        #expect(changes.kind == AgentFleetIdentityNotice.changes)
        #expect(changes.token == "0123456789abcdef:6")
        #expect(changes.generation == 6)
        #expect(changes.logPosition == 0)
        #expect(changes.agents?.map(\.row.agentId) == ["agent_0000000000000001"])
        #expect(changes.agents?.map(\.row.displayName) == ["Ada Lovelace"])
        #expect(changes.agents?.map(\.version) == [5])
        #expect(changes.agents?.first?.row.avatar?.fingerprint == "b4c04a5d931e65a48e022b8943678d55")
        #expect(changes.removed == [AgentFleetWatchRemoval(agentId: "agent_0000000000000002", version: 6)])

        // Two observations of one watch: nothing at first, then one change.
        let resumed = try FleetWatchSamples.records("identity-resumed.json")
        #expect(try FleetWatchSamples.notices(resumed[0]).isEmpty)
        let later = try JSONDecoder().decode(AgentFleetIdentityNotice.self, from: #require(
            try FleetWatchSamples.notices(resumed[1]).first))
        #expect(later.token == "0123456789abcdef:7")
        #expect(later.agents?.map(\.row.tag) == ["updated"])
        #expect(later.agents?.map(\.version) == [7])
    }

    @Test func locationNoticesDecode() throws {
        let resync = try JSONDecoder().decode(AgentWhereNotice.self, from: #require(
            try FleetWatchSamples.notices(FleetWatchSamples.records("where-resync.json")[0]).first))
        #expect(resync.kind == AgentWhereNotice.resync)
        #expect(resync.cursor == AgentWhereCursor(incarnation: "0123456789abcdef", seq: 0))

        // The hub asks for a fresh read both when the watch opens and when a
        // location changes, without carrying any location entries itself.
        let record = try #require(FleetWatchSamples.records("where-watch-hub.json").first)
        let notices = try FleetWatchSamples.notices(record).map {
            try JSONDecoder().decode(AgentWhereNotice.self, from: $0)
        }
        #expect(notices.map(\.kind) == [AgentWhereNotice.resync, AgentWhereNotice.resync])
        #expect(notices.map(\.cursor) == [
            AgentWhereCursor(incarnation: "fedcba9876543210fedcba9876543210", seq: 2),
            AgentWhereCursor(incarnation: "fedcba9876543210fedcba9876543210", seq: 3),
        ])
        let frames = try #require(record["frames"] as? [[String: Any]])
        #expect(frames.allSatisfy { ($0["body"] as? [String: Any])?["where"] == nil })
    }

    /// An archive record replaces a held residence: the watch advances its
    /// cursor and sends a second `resync`, carrying no location rows itself.
    /// The reader follows the invalidation with a fresh `agent.where_many`
    /// read, whose archived entry also names the computer that wrote the
    /// archive (`archived_on`, `archived_on_name`), fields the phone doesn't
    /// read (see the archived `where_many` sample and its production-decoder
    /// test).
    @Test func archivedWatchNoticesDecode() throws {
        let record = try #require(FleetWatchSamples.records("where-watch-archived.json").first)
        let notices = try FleetWatchSamples.notices(record).map {
            try JSONDecoder().decode(AgentWhereNotice.self, from: $0)
        }
        #expect(notices.map(\.kind) == [AgentWhereNotice.resync, AgentWhereNotice.resync])
        #expect(notices.map(\.cursor) == [
            AgentWhereCursor(incarnation: "fedcba9876543210fedcba9876543210", seq: 2),
            AgentWhereCursor(incarnation: "fedcba9876543210fedcba9876543210", seq: 3),
        ])
        let frames = try #require(record["frames"] as? [[String: Any]])
        #expect(frames.allSatisfy { ($0["body"] as? [String: Any])?["where"] == nil })
    }

    /// The request bodies the phone builds match the params the directory
    /// (Entorhinal) received in the samples, and carry none of the identity
    /// fields (`harness`, `session`, `sessionId`, `callerDirectory`) the phone
    /// adds to most calls, which the directory rejects. Both watches are routed
    /// to the directory: sent to the executive module instead, they would be
    /// refused as not a watch, and the phone would keep polling forever.
    @Test func thePhonesRequestsMatchTheServedOnes() throws {
        for operation in [FedOperation.agentFleetIdentityWatch, .agentWhereWatch] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "entorhinal")
        }
        func phoneBody(_ method: FedOperation, _ params: [String: any Sendable]) throws -> Data {
            let body = try FedManagementClient.wireParams(
                params, harness: "ck-app", sessionID: "ckios-test", callerDirectory: "/tmp",
                method: method.rawValue).jsonData()
            return try FleetWatchSamples.canonical(JSONSerialization.jsonObject(with: body))
        }
        let identity = try #require(try FleetWatchSamples.records("identity-changes.json")[0]["request"])
        #expect(try phoneBody(.agentFleetIdentityWatch, ["token": "0123456789abcdef:4"])
                == FleetWatchSamples.canonical(identity))
        #expect(try phoneBody(.agentFleetIdentityWatch, [:]) == FleetWatchSamples.canonical(
            try #require(try FleetWatchSamples.records("identity-resync.json")[0]["request"])))

        // The phone opens the whereabouts watch for every agent, without resuming a cursor.
        let record = try #require(FleetWatchSamples.records("where-watch-hub.json").first)
        let location = try #require(record["request"])
        #expect(try phoneBody(.agentWhereWatch, [:]) == FleetWatchSamples.canonical(location))
    }

    /// The directory refuses a watch past its limit before the watch starts.
    /// The computer accepts the watch before the directory sees it, so the
    /// refusal reaches the phone as an end with reason `module_error` and code
    /// `watch_capacity`, before any notice. That sends the reader back to
    /// polling until a retry.
    @Test func aWatchPastTheLimitSendsTheReaderBackToPolling() throws {
        let record = try FleetWatchSamples.records("watch-capacity.json")[0]
        let frame = try #require((record["frames"] as? [[String: Any]])?.first)
        #expect(frame["type"] as? String == "Error")
        let code = try #require((frame["body"] as? [String: Any])?["code"] as? String)
        #expect(code == "watch_capacity")
        #expect(WatchLoop.next(
            after: ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: code),
            noticed: false, healthy: false, quickEnds: 1) == .waitForRetry)
    }
}
