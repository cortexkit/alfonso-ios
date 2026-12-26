import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Replies the agent directory (Entorhinal) gave through its real request
/// path, copied byte for byte. Session and location reads come from
/// `agent-sessions-v1.23`; identity reads come from `agent-identity-reads-v1.3`.
/// Each folder's SHA256SUMS is pinned and every listed file is checked against it.
enum EntorhinalSamples {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    static let sessions = fixtures.appendingPathComponent("agent-sessions-v1")
    static let identity = fixtures.appendingPathComponent("agent-identity-reads-v1")

    static func records(_ folder: URL, _ name: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    /// A recorded reply as the client hands it on, unwrapped from its `result`
    /// envelope and camelized by the client's own code.
    static func served(_ record: [String: Any], method: String) throws -> Data {
        let reply = try #require(record["reply"])
        let body = try JSONSerialization.data(withJSONObject: reply)
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct EntorhinalSampleTests {
    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let pinned: [(URL, String)] = [
            (EntorhinalSamples.sessions, "dace2b23d0ffdf3cddb7d3952de0d61adc03c31baabd8df578e09427c18ca891"),
            (EntorhinalSamples.identity, "d785e0ed954e64e4dc81b3be2570d9a95b5585689e35f9661628fc2c4d6b1b4d"),
        ]
        for (folder, digest) in pinned {
            let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
            #expect(EntorhinalSamples.sha256(sums) == digest, "\(folder.lastPathComponent)'s SHA256SUMS changed")
            let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
            #expect(!lines.isEmpty, "\(folder.lastPathComponent)'s SHA256SUMS lists no files")
            for line in lines {
                let parts = line.split(separator: " ")
                try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
                let file = try Data(contentsOf: folder.appendingPathComponent(String(parts[1])))
                #expect(EntorhinalSamples.sha256(file) == String(parts[0]),
                        "\(folder.lastPathComponent)/\(parts[1]) differs from its SHA256SUMS")
            }
        }
    }

    /// Both identity replies, the full read and the unchanged one, carry the
    /// directory's log position, and the full read's agents still decode.
    @Test func identityRepliesCarryTheirLogPosition() throws {
        let records = try EntorhinalSamples.records(EntorhinalSamples.identity, "fleet-identity.json")
        let answered = records.filter { ($0["reply"] as? [String: Any])?["result"] != nil }
        let replies = try answered.map { record in
            let method = try #require(record["op"] as? String)
            return try JSONDecoder().decode(
                AgentFleetIdentityReply.self, from: EntorhinalSamples.served(record, method: method))
        }
        #expect(replies.count == 2, "the samples no longer hold a full and an unchanged read")
        #expect(replies.map(\.logPosition) == [0, 0])
        #expect(replies.map(\.unchanged) == [false, true])
        #expect(replies.first?.agents?.map(\.displayName) == ["Ada", "Lin", "Sam"])
    }

    /// A directory older than Entorhinal 0.1.26 sends no position, and its
    /// reply still reads.
    @Test func anOlderDirectoryWithoutAPositionStillDecodes() throws {
        let body = Data(#"""
            {"result":{"generation":1,"incarnation":"0123456789abcdef","token":"0123456789abcdef:1","unchanged":true}}
            """#.utf8)
        let served = try FedManagementClient.decodeReply(
            body: body, method: FedOperation.agentFleetIdentity.rawValue)
        let reply = try JSONDecoder().decode(AgentFleetIdentityReply.self, from: served)
        #expect(reply.logPosition == nil)
        #expect(reply.unchanged)
    }

    /// The many-agent location read answers in request order and leaves out
    /// the agent it doesn't know. The request asks for a locally held agent,
    /// a remotely held agent, then an unknown ID.
    @Test func locationsKeepRequestOrderAndLeaveOutUnknownAgents() throws {
        let records = try EntorhinalSamples.records(EntorhinalSamples.sessions, "where-many-hub-mixed.json")
        let record = try #require(records.first)
        let request = try #require(record["request"] as? [String: Any])
        let method = try #require(record["op"] as? String)
        let asked = try #require(request["agentIds"] as? [String])
        let reply = try JSONDecoder().decode(
            AgentLocationsReply.self, from: EntorhinalSamples.served(record, method: method))

        let answered = reply.agents.map(\.agentId)
        #expect(asked.count == 3 && answered.count == 2, "the sample no longer includes an unknown ID")
        #expect(!answered.contains("agent_ffffffffffffffff"))
        #expect(answered == asked.filter(Set(answered).contains), "the answers aren't in request order")

        let elsewhere = try #require(reply.agents.last)
        #expect(elsewhere.status == AgentLocation.heldElsewhere)
        #expect(elsewhere.holderName == "Workshop machine")
        #expect(elsewhere.holder == "0123456789abcdef0123456789abcdef")
        #expect(elsewhere.holderBox == "0123456789abcdef0123456789abcdef")
        #expect(elsewhere.epoch == 1)
        #expect(elsewhere.known && !elsewhere.stale)

        let here = try #require(reply.agents.first)
        #expect(here.status == AgentLocation.heldHere)
        #expect(here.holderName == nil)
        #expect(here.readAtMs == 700)
    }

    /// The phone reads an open move only from the computer that the Fonso leaves, and calls it waiting only after 20 seconds.
    @Test func anOpenMoveSaysWhereItGoesAndWhetherItWaits() throws {
        func leaving(_ file: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> AgentComputerMove? {
            let record = try #require(try EntorhinalSamples.records(EntorhinalSamples.sessions, file).first)
            var answer = try #require(try JSONSerialization.jsonObject(
                with: EntorhinalSamples.served(record, method: "agent.where")) as? [String: Any])
            answer["agentId"] = "agent_0000000000000040"
            change(&answer)
            let data = try JSONSerialization.data(withJSONObject: ["agents": [answer]])
            let read = try #require(try JSONDecoder().decode(AgentLocationsReply.self, from: data).agents.first)
            #expect(read.epoch == 1 && read.known, "the move hid where the Fonso is")
            return read.leaving
        }
        func waiting(_ milliseconds: Any) -> (inout [String: Any]) -> Void {
            { answer in
                var moving = answer["moving"] as? [String: Any] ?? [:]
                moving["waitingMs"] = milliseconds
                answer["moving"] = moving
            }
        }
        let source = "where-moving-hub-source.json"
        #expect(try leaving(source) == AgentComputerMove(computer: "Studio", waits: false))
        #expect(try leaving(source, waiting(20_000)) == AgentComputerMove(computer: "Studio", waits: true))
        #expect(try leaving("where-moving-hold-message.json") == AgentComputerMove(computer: "Studio", waits: false))
        #expect(try leaving("where-moving-hub-receiver.json") == nil)
        #expect(try leaving(source) { $0["moving"] = NSNull() } == nil)
        // What a newer directory writes differently says nothing about a move, and the rest is still read.
        #expect(try leaving(source, waiting("a while")) == AgentComputerMove(computer: "Studio", waits: false))
        #expect(try leaving(source) { $0["moving"] = "yes" } == nil)
    }

    /// The v1.18 archive replies read through the phone's production location
    /// decoders. A directory that has archived an agent answers `archived`,
    /// a status this build doesn't know, next to the agents it still holds.
    /// The unknown status is kept as its string rather than failing the read,
    /// and the archived row doesn't drop the other agents from the reply;
    /// the merge then leaves the archived agent without a holder.
    /// `agent.session_residence` has no reader on the phone — the archived
    /// session's prior binding is the directory's read-only support while the
    /// production archive flow isn't built — so that sample only runs through
    /// the shared envelope unwrap every phone reader uses.
    @Test func archivedLocationsReadWithoutLosingTheOtherAgents() throws {
        let archivedRecord = try #require(try EntorhinalSamples.records(
            EntorhinalSamples.sessions, "where-archived.json").first)
        let archivedMethod = try #require(archivedRecord["op"] as? String)
        #expect(archivedMethod == "agent.where")
        let archived = try JSONDecoder().decode(
            AgentLocation.self, from: EntorhinalSamples.served(archivedRecord, method: archivedMethod))
        #expect(archived.agentId == "agent_0000000000000042")
        #expect(archived.status == "archived")
        #expect(archived.known && !archived.stale)
        #expect(archived.epoch == 2)
        #expect(archived.holder == nil && archived.holderName == nil)
        #expect(archived.readAtMs == 700)

        let manyRecord = try #require(try EntorhinalSamples.records(
            EntorhinalSamples.sessions, "where-many-archived.json").first)
        let manyMethod = try #require(manyRecord["op"] as? String)
        #expect(manyMethod == "agent.where_many")
        let asked = try #require((manyRecord["request"] as? [String: Any])?["agentIds"] as? [String])
        let reply = try JSONDecoder().decode(
            AgentLocationsReply.self, from: EntorhinalSamples.served(manyRecord, method: manyMethod))
        #expect(reply.agents.count == 3, "the archived row dropped another agent")
        #expect(reply.agents.map(\.agentId) == asked, "the archived reply left request order")
        #expect(reply.agents.map(\.status) == ["archived", AgentLocation.heldHere, AgentLocation.heldElsewhere])
        #expect(reply.agents[0].agentId == archived.agentId)
        let held = try #require(reply.agents.first { $0.status == AgentLocation.heldHere })
        #expect(held.known && !held.stale && held.epoch == 1)

        let identity = AgentFleetIdentityRead(
            rows: reply.agents.map {
                AgentFleetIdentityRow(agentId: $0.agentId, displayName: $0.agentId, tag: $0.agentId,
                                      labels: [], role: "head", avatar: nil, project: nil, workspace: nil)
            },
            logPosition: 0)
        let merged = AgentFleetMerge.merge([
            ComputerFleetRead(identity: identity, residence: nil, locations: reply.agents),
            ComputerFleetRead(),
        ])
        #expect(merged.holders == [held.agentId: 0])
        let archivedRow = try #require(merged.rows.first { $0.agentId == archived.agentId })
        #expect(archivedRow.state == .unknown)

        let residenceRecord = try #require(try EntorhinalSamples.records(
            EntorhinalSamples.sessions, "session-residence-archived.json").first)
        let residenceMethod = try #require(residenceRecord["op"] as? String)
        #expect(residenceMethod == "agent.session_residence")
        let served = try EntorhinalSamples.served(residenceRecord, method: residenceMethod)
        let result = try #require(try JSONSerialization.jsonObject(with: served) as? [String: Any])
        #expect(result["agentId"] as? String == archived.agentId)
        #expect((result["epoch"] as? NSNumber)?.int64Value == 2)
        #expect((result["readAtMs"] as? NSNumber)?.int64Value == 700)
        #expect(result["state"] as? String == "unknown")
    }
}
