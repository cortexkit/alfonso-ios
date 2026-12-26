import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's `work.graph` samples, captured through prefrontal's real request path
/// and published as the prefrontal repository's `work-graph-vectors-v1.9` tag, copied here
/// byte for byte. Each file holds the `request`, the `route` it arrived on
/// and the `reply`: a `result` graph, or a top-level `{code, message}`
/// refusal.
enum WorkGraphSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/work-graph-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
    }

    /// The sample's reply exactly as the live client hands it to callers:
    /// wrapped in the transport's envelope and passed through
    /// `FedManagementClient.decodeReply`, which converts keys for this
    /// operation like any other reply.
    static func replyData(_ name: String) throws -> Data {
        let reply = try #require(try sample(name)["reply"] as? [String: Any])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: reply), method: FedOperation.workGraph.rawValue)
    }

    static func graph(_ name: String) throws -> WorkGraph {
        try JSONDecoder().decode(WorkGraph.self, from: replyData(name))
    }

    static let graphSamples = [
        "live-consult", "partitioned-consult", "campaign-slices-masons",
        "multi-round-consult", "multi-round-campaign", "retried-gather-consult", "capped-campaign",
        "delivered-revived-slice",
        "replaced-steps-campaign",
        "grouped-rounds-and-retries", "truncated-round-group",
        "paused-campaign",
    ]
}

struct WorkGraphVectorTests {
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try WorkGraphSamples.data("SHA256SUMS")
        #expect(Self.sha256(sums) == "48b4e5b3d3910f62a149c6fe996bf6db1a160273767f14067864b6ebb80558f2",
                "work-graph-v1's SHA256SUMS changed")
        #expect(Self.sha256(try WorkGraphSamples.data("README.md"))
                == "11614d47315352279586279ab2a154607eb26f23cfa77258ba5e197f695853c8")
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            listed.insert(String(parts[1]))
            #expect(Self.sha256(try WorkGraphSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
        #expect(listed.count == 19, "SHA256SUMS no longer lists the nineteen samples")
        let held = Set(try FileManager.default.contentsOfDirectory(atPath: WorkGraphSamples.folder.path))
        #expect(held == listed.union(["SHA256SUMS", "README.md"]), "the folder holds a file the tag doesn't")
    }

    /// A slice whose latest run delivered and waits for its owner reads as
    /// waiting for review, never as done or unknown. Its clock covers only
    /// its latest run, from that run's first start to its last delivery,
    /// including the time after it was sent back; the earlier failed run
    /// isn't counted.
    @Test func aDeliveredSliceWaitsForReview() throws {
        let graph = try WorkGraphSamples.graph("delivered-revived-slice")
        let slice = try #require(graph.nodes.first { $0.kind == "slice" })
        #expect(slice.state == .delivered)
        #expect(slice.state.isLive, "a delivered slice still changes when it's settled")
        let step = WorkGraphPresentation.step(slice, now: Date(timeIntervalSince1970: 1_800_100_000))
        #expect(step.state == .delivered)
        #expect(step.stateWord == "Waiting for review")
        #expect(step.duration == AgentHistoryPresentation.duration(milliseconds: 1_800_065_940_000 - 1_800_000_060_000))
        #expect(!WorkGraphPresentation.summary(graph, now: Date(timeIntervalSince1970: 1_800_100_000))
            .hasPrefix("\(graph.nodes.count) of"), "a delivered slice counted as done")
    }

    /// The live client sends exactly `{id}`: prefrontal refuses any other field,
    /// so none of this device's identity fields may ride along.
    @Test func theRequestCarriesExactlyTheId() throws {
        for name in WorkGraphSamples.graphSamples + ["refused-unknown-id", "refused-non-operator"] {
            let request = try #require(try WorkGraphSamples.sample(name)["request"] as? [String: Any])
            #expect(request["method"] as? String == FedOperation.workGraph.rawValue)
            let recorded = try #require(request["params"] as? [String: Any])
            let id = try #require(recorded["id"] as? String)
            let sent = try FedManagementClient.wireParams(
                ["id": id], harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient",
                method: FedOperation.workGraph.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == recorded as NSDictionary,
                    "\(name): the sent body differs from the recorded one")
        }
    }

    /// The typed call sends the operation and `{id}` and nothing else.
    @Test func theTypedCallAsksForTheId() async throws {
        let client = RecordingWorkGraphClient(reply: try WorkGraphSamples.replyData("live-consult"))
        let graph = try await client.workGraph(id: "ct_wg_live")
        #expect(graph.id == "ct_wg_live")
        let calls = client.calls
        #expect(calls.count == 1)
        #expect(calls.first?.method == "work.graph")
        #expect(calls.first?.params == ["id": "ct_wg_live"])
    }

    @Test func theLiveConsultDecodes() throws {
        let graph = try WorkGraphSamples.graph("live-consult")
        #expect(graph.id == "ct_wg_live")
        #expect(graph.kind == "consult")
        #expect(graph.title == "Is the new cache invalidation safe under concurrent writers?")
        #expect(graph.state == .running)
        #expect(graph.version == "fa1db6fe06572ee2a74cef8e")
        #expect(graph.truncated == false)
        #expect(graph.total == nil)
        #expect(graph.nodes.map(\.label) == [
            "Classify", "Gather", "Seat 1", "Seat 2", "Seat 3", "Seat 3 · attempt 2",
        ])
        #expect(graph.nodes.map(\.state) == [.done, .done, .done, .running, .failed, .pending])
        #expect(graph.nodes.map(\.kind) == ["classify", "gather", "seat", "seat", "seat", "seat"])

        let classify = graph.nodes[0]
        #expect(classify.parents == [])
        #expect(classify.session == nil)
        #expect(classify.startedAtMs == 1_800_000_000_015)
        #expect(classify.endedAtMs == 1_800_000_000_100)
        #expect(classify.model == "openai/gpt-6-luna")
        #expect(classify.variant == nil)

        let seat2 = graph.nodes[3]
        #expect(seat2.session == WorkGraphSessionRef(
            runner: "broca", session: "alfonso:consult-ct_wg_live-fanout-0-slot1-openai-gpt-6-astra-1-0", harness: "broca"))
        #expect(seat2.endedAtMs == nil)
        #expect(seat2.variant == "high")
        #expect(seat2.parents == ["attempt:ct_wg_live:gather:-1::1:0"])

        let seat3 = graph.nodes[4]
        #expect(seat3.detail == "failed: provider refused")
        #expect(graph.nodes[5].startedAtMs == nil)
        #expect(graph.nodes.map { $0.session != nil } == [false, true, true, true, false, false])
    }

    @Test func thePartitionedConsultDecodes() throws {
        let graph = try WorkGraphSamples.graph("partitioned-consult")
        #expect(graph.state == .done)
        #expect(graph.nodes.count == 12)
        #expect(graph.nodes.filter { $0.kind == "partition" }.map(\.label) == ["Part 1", "Part 2"])
        #expect(graph.nodes.last?.parents == ["partition:ct_wg_split:1:0", "partition:ct_wg_split:2:0"])
        #expect(graph.nodes.allSatisfy { $0.state == .done })
    }

    @Test func theCampaignDecodes() throws {
        let graph = try WorkGraphSamples.graph("campaign-slices-masons")
        #expect(graph.kind == "campaign")
        #expect(graph.state == .running)
        #expect(graph.nodes.count == 15)
        #expect(Set(graph.nodes.map(\.kind)) == [
            "gather", "clarify", "seat", "round", "aggregate", "decision", "mint", "verify",
            "execution", "slice",
        ])
        let round = try #require(graph.nodes.first { $0.kind == "round" })
        #expect(round.detail == "2 of 2 seats")
        let relaunch = try #require(graph.nodes.first { $0.id == "execution:x_wg_s2b" })
        #expect(relaunch.label == "Mason · attempt 2")
        #expect(relaunch.session?.session == "alfonso:session-bg_wg_s2b")
    }

    @Test func pausedNodesAndExecutionsDecodeThroughTheProductionClient() async throws {
        let client = RecordingWorkGraphClient(reply: try WorkGraphSamples.replyData("paused-campaign"))
        let graph = try await client.workGraph(id: "ct_wg_campaign")
        #expect(graph.state == .running)
        let paused = graph.nodes.filter { $0.state == .paused }
        #expect(paused.map(\.kind) == ["execution", "slice"])
        let execution = try #require(paused.first)
        #expect(execution.pausedAtMs == 1_800_000_025_000)
        #expect(execution.pausedReason == "Review the routing switch before continuing")
        #expect(execution.session?.session == "alfonso:session-bg_wg_s2b")
        #expect(paused.last?.pausedAtMs == nil)
        #expect(WorkGraphState(raw: "paused").isLive)
        #expect(!WorkGraphState(raw: "paused").isExecuting)
    }

    @Test func aFinishedStepWithNoEndTimeKeepsTheEndUnknown() throws {
        var result = try #require(JSONSerialization.jsonObject(with: WorkGraphSamples.replyData("live-consult")) as? [String: Any])
        var nodes = try #require(result["nodes"] as? [[String: Any]])
        nodes[0].removeValue(forKey: "endedAtMs")
        result["nodes"] = nodes
        let graph = try JSONDecoder().decode(WorkGraph.self, from: JSONSerialization.data(withJSONObject: result))
        #expect(graph.nodes[0].state == .done)
        #expect(graph.nodes[0].startedAtMs != nil)
        #expect(graph.nodes[0].endedAtMs == nil)
    }

    /// Each refusal comes back as a coded error whose code reads as a plain
    /// sentence that names no code and no kind of computer.
    @Test func theRefusalsDecodeToTheirSentences() throws {
        for (name, refusal) in [("refused-unknown-id", WorkGraphRefusal.workNotFound),
                                ("refused-non-operator", .operatorCarrierRequired)] {
            let error = #expect(throws: (any Error).self) {
                _ = try WorkGraphSamples.replyData(name)
            }
            #expect(WorkGraphRefusal(code: error?.managementCode) == refusal)
        }
        for refusal in [WorkGraphRefusal.operatorCarrierRequired, .workNotFound, .invalidRequest] {
            #expect(WorkGraphRefusal(code: refusal.rawValue) == refusal)
            let sentence = refusal.sentence
            #expect(!sentence.contains("_"), "\(refusal) names a code: \(sentence)")
            #expect(!sentence.contains(refusal.rawValue))
            #expect(!sentence.localizedCaseInsensitiveContains("mac"), "\(refusal) says Mac: \(sentence)")
            #expect(sentence.hasSuffix("."))
        }
        #expect(WorkGraphRefusal(code: "something_new") == nil)
        #expect(WorkGraphRefusal(code: nil) == nil)
    }

    /// Kinds, states and fields this build doesn't know are kept or ignored.
    @Test func unknownKindsStatesAndFieldsAreTolerated() throws {
        let json = """
        {"id":"ct_x","kind":"inquiry","title":"T","state":"future_state","version":"v1","future":{"a":1},
         "nodes":[{"id":"n1","kind":"oracle","label":"Oracle","state":"thinking","parents":[],
                   "session":null,"colour":"blue","weights":[1,2]}],
         "truncated":true,"total":1500}
        """
        let graph = try JSONDecoder().decode(WorkGraph.self, from: Data(json.utf8))
        #expect(graph.kind == "inquiry")
        #expect(graph.state == .unknown("future_state"))
        #expect(graph.state.isLive == false)
        #expect(graph.nodes.first?.kind == "oracle")
        #expect(graph.nodes.first?.state == .unknown("thinking"))
        #expect(graph.truncated)
        #expect(graph.total == 1500)
    }

    /// Required fields are required, and a field of the wrong type fails the
    /// read rather than being guessed at.
    @Test func aMalformedGraphIsRefused() {
        let missingParents = """
        {"id":"ct_x","kind":"consult","title":"T","state":"running","version":"v1",
         "nodes":[{"id":"n1","kind":"seat","label":"Seat","state":"done","session":null}]}
        """
        let wrongTime = """
        {"id":"ct_x","kind":"consult","title":"T","state":"running","version":"v1",
         "nodes":[{"id":"n1","kind":"seat","label":"Seat","state":"done","session":null,
                   "parents":[],"startedAtMs":"soon"}]}
        """
        let noVersion = """
        {"id":"ct_x","kind":"consult","title":"T","state":"running","nodes":[]}
        """
        for json in [missingParents, wrongTime, noVersion] {
            #expect(throws: DecodingError.self) {
                _ = try JSONDecoder().decode(WorkGraph.self, from: Data(json.utf8))
            }
        }
    }

    @Test func aRepeatedIdKeepsTheLaterStep() {
        let graph = WorkGraph(
            id: "g", kind: "consult", title: "T", state: .running, version: "v",
            nodes: [
                WorkGraphNode(id: "a", kind: "seat", label: "First", state: .running),
                WorkGraphNode(id: "b", kind: "seat", label: "B", state: .done),
                WorkGraphNode(id: "a", kind: "seat", label: "Second", state: .done),
            ])
        #expect(graph.nodes.map(\.id) == ["b", "a"])
        #expect(graph.nodes.last?.label == "Second")
    }
}

/// Records each call and answers with one fixed reply.
final class RecordingWorkGraphClient: ManagementClient, @unchecked Sendable {
    struct Call: Equatable {
        let method: String
        let params: [String: String]
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let reply: Data

    init(reply: Data) { self.reply = reply }

    var calls: [Call] { lock.withLock { recorded } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let strings = params.mapValues { String(describing: $0) }
        lock.withLock { recorded.append(Call(method: method, params: strings)) }
        return reply
    }
}
