import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum FlowInstallGrantsSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flow-install-grants-v1")

    /// The digest of the folder's `SHA256SUMS`, as the producer published it.
    static let sumsSHA256 = "976a4a5b506d24b35d1e074775e5c1ccec69ca77cfa82769a046c9a4e19486d2"

    /// Every file the tag holds besides `SHA256SUMS`.
    static let inventory: Set<String> = [
        "README.md", "approve-refusals.json", "filing-refusals.json", "old-reader.json", "one-key.json",
        "requester-reads.json", "saved-key-and-connection.json", "two-keys.json", "vault-declared.json",
        "fleet-connect-only.json", "fleet-bound-credential.json", "fleet-mixed-flow-and-connection-batch.json",
        "fleet-refusals.json",
    ]

    static let connectOnly = "fleet-connect-only.json"
    static let boundCredential = "fleet-bound-credential.json"
    static let mixed = "fleet-mixed-flow-and-connection-batch.json"
    static let fleetFiles = [connectOnly, boundCredential, mixed]
    static let fleetMember = "fed-computer:0000000000000000000000000000000a"

    static let readableFiles = ["one-key.json", "two-keys.json", "vault-declared.json"]
    /// The card with a saved credential and a connection described as a
    /// prepared grant rather than a connection statement.
    static let unshowable = "saved-key-and-connection.json"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    /// One sample file's top-level object.
    static func file(_ name: String) throws -> [String: Any] {
        try object(try JSONSerialization.jsonObject(with: bytes(name)))
    }

    static func route(_ name: String, _ route: String) throws -> [String: Any] {
        try object(try object(try file(name)["routes"])[route])
    }

    static func phoneRoute(_ name: String) throws -> [String: Any] {
        try route(name, "paired-phone")
    }

    /// One recorded call on the paired phone's route.
    static func phoneCall(_ name: String, _ call: String) throws -> [String: Any] {
        try object(try phoneRoute(name)[call])
    }

    /// A recorded call's `reply.result`.
    static func result(_ name: String, _ call: String) throws -> [String: Any] {
        try object(try object(try phoneCall(name, call)["reply"])["result"])
    }

    /// Decode the recorded reply at the same seam as the transport.
    static func replyBody(_ call: [String: Any]) throws -> Data {
        let method = try #require(call["method"] as? String)
        let reply = try JSONSerialization.data(withJSONObject: try object(call["reply"]))
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }

    static func phoneRecord(_ name: String) throws -> ElicitationRecord {
        let card = try JSONSerialization.jsonObject(with: replyBody(phoneCall(name, "get")))
        return try ElicitationRecord(wire: card, vault: SignedSample.home(card))
    }
}

/// The set is pinned byte for byte, every file listed in `SHA256SUMS`.
struct FlowInstallGrantsSampleTests {
    private typealias S = FlowInstallGrantsSamples

    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try S.bytes("SHA256SUMS")
        #expect(S.sha256(sums) == S.sumsSHA256)
        var listed: [String: String] = [:]
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unexpected line in SHA256SUMS")
            listed[String(parts[1])] = String(parts[0])
        }
        #expect(Set(listed.keys) == S.inventory)
        let files = try FileManager.default.contentsOfDirectory(atPath: S.folder.path).filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == S.inventory, "a file is missing from the folder or an extra one is there")
        for (name, digest) in listed {
            #expect(S.sha256(try S.bytes(name)) == digest, "\(name)")
        }
    }
}

/// What the phone declares, against what the recordings declare and what
/// `old-reader.json` shows a reader without the feature gets.
struct FlowInstallGrantsFeatureTests {
    private typealias S = FlowInstallGrantsSamples

    /// A device declares `flow-install-grants` on its reads and its answers;
    /// a simulator, which can't sign, declares neither signing feature.
    @Test func devicesDeclareTheGrantsAndEntryStatementReadFeatures() throws {
        #expect(CingulateClientFeatures.device.contains("flow-install-grants"))
        #expect(CingulateClientFeatures.device.contains("flow-install-entry-statements"))
        #expect(CingulateClientFeatures.device.contains("flow-install-fleet-statements"))
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains("flow-install-grants"))
        #expect(!CingulateClientFeatures.declared.contains("flow-install-entry-statements"))
        #expect(!CingulateClientFeatures.declared.contains("flow-install-fleet-statements"))
        #else
        #expect(CingulateClientFeatures.declared.contains("flow-install-grants"))
        #expect(CingulateClientFeatures.declared.contains("flow-install-entry-statements"))
        #expect(CingulateClientFeatures.declared.contains("flow-install-fleet-statements"))
        #endif
        #expect(FlowSecretsCard.grantsFeature == "flow-install-grants")
    }

    /// A reader without the feature never sees the card, and even its
    /// decline is refused, read here by its code.
    @Test func aReaderWithoutTheFeatureIsRefusedByCode() throws {
        let oldReader = try S.file("old-reader.json")
        for call in ["get", "answer"] {
            let params = try S.object(try S.object(oldReader[call])["params"])
            let features = try #require(params[ElicitationWireKeys.paramClientFeatures] as? [String])
            #expect(!features.contains("flow-install-grants"))
        }
        let get = try S.object(try S.object(try S.object(oldReader["get"])["reply"])["error"])
        #expect(get["code"] as? String == "elicitation_not_found")
        let answer = try S.object(try S.object(try S.object(oldReader["answer"])["reply"])["error"])
        #expect(answer["code"] as? String == "elicitation_flow_install_grants_required")
    }

    @Test func fleetCardsAreHiddenFromAReaderWithoutTheFleetFeature() async throws {
        let reader = try S.object(try S.file("fleet-refusals.json")["old_reader"])
        let list = try S.object(reader["list_pending"])
        let get = try S.object(reader["get"])
        let answer = try S.object(reader["answer"])
        for call in [list, get, answer, try S.object(reader["watch_pending"]), try S.object(reader["watch_after_pruning"])] {
            let features = try #require(try S.object(call["params"])["clientFeatures"] as? [String])
            // This reader has both older features; neither it nor the simulator opts into fleet cards.
            #expect(features == ["secret-use-approval", "flow-install-grants", "flow-install-entry-statements"])
        }
        let id = try #require(try S.object(get["params"])["elicitationId"] as? String)
        #if targetEnvironment(simulator)
        let client = FleetReaderReplies(replies: ["consent.list_pending": try reply(list), "consent.get": try reply(get)])
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.records.isEmpty && page.unreadable.isEmpty)
        #expect(try await client.elicitation(id: id) == nil)
        #endif
        for (call, code) in [(get, "elicitation_not_found"), (answer, "elicitation_flow_install_fleet_statements_required")] {
            do {
                _ = try S.replyBody(call)
                Issue.record("Expected refusal \(code)")
            } catch {
                #expect(error.managementCode == code)
            }
        }
        for key in ["watch_pending", "watch_after_pruning"] {
            let items = try #require(try S.object(reader[key])["items"] as? [[String: Any]])
            let ids = try items.compactMap { item -> String? in
                let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: JSONSerialization.data(withJSONObject: item))
                #expect(ConsentWatchNotice.known.contains(notice.type))
                return (item["card"] as? [String: Any])?["elicitationId"] as? String ?? item["elicitation_id"] as? String
            }
            #expect(!ids.contains(id))
            #expect(ids == ["el_2"], "the ordinary card remains visible to the reader")
        }
    }

    private func reply(_ call: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: S.object(call["reply"]))
    }

    private struct FleetReaderReplies: ManagementClient {
        let replies: [String: Data]

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            let features = try #require(params["clientFeatures"] as? [String])
            #expect(!features.contains(FlowSecretsCard.fleetStatementsFeature))
            return try FedManagementClient.decodeReply(body: #require(replies[method]), method: method)
        }
    }
}

/// List, get, watch, and answer replies as the app reads them.
struct FlowInstallGrantsReadTests {
    private typealias S = FlowInstallGrantsSamples

    /// List and get decode the same card, and every watch item is a notice
    /// the phone knows.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles + [FlowInstallGrantsSamples.unshowable])
    func listGetAndWatchDecode(name: String) throws {
        let list = try CingulateListReply(raw: S.result(name, "list_pending"), vault: SignedSample.home(S.result(name, "get")))
        let records = try #require(list.page?.records)
        try #require(records.count == 1)
        let get = try S.phoneRecord(name)
        #expect(records[0].elicitationID == get.elicitationID)
        for record in [records[0], get] {
            #expect(record.kind == ElicitationWireKeys.kindFlowInstall)
            #expect(record.isFlowInstallSecrets)
            let entries = try #require(record.flowSecrets?.entries)
            #expect(!entries.isEmpty && entries.allSatisfy { $0.members.contains(ElicitationWireKeys.flowInstallGrant) })
        }
        #expect(records[0].flowSecrets == get.flowSecrets)
        let watch = try S.object(try S.phoneRoute(name)["watch_pending"])
        let items = try #require(watch["items"] as? [[String: Any]])
        try #require(!items.isEmpty)
        for item in items {
            let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: JSONSerialization.data(withJSONObject: item))
            #expect(ConsentWatchNotice.known.contains(notice.type))
        }
    }

    @Test(arguments: FlowInstallGrantsSamples.fleetFiles)
    func fleetRoutesDecode(name: String) throws {
        for routeName in ["paired-phone", "local-desktop", "paired-desktop"] {
            let route = try S.route(name, routeName)
            let get = try S.object(route["get"])
            let list = try S.object(route["list_pending"])
            let record = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: S.replyBody(get)), vault: S.fleetMember)
            let page = try #require(try CingulateListReply(raw: JSONSerialization.jsonObject(with: S.replyBody(list)), vault: S.fleetMember).page)
            #expect(page.records.map(\.elicitationID) == [record.elicitationID])
            #expect(page.unreadable.isEmpty)
            let listed = try #require(page.records.first)
            let entries = try #require(record.flowSecrets?.entries)
            #expect(listed.flowSecrets == record.flowSecrets)
            #expect(entries.filter { $0.members.contains(ElicitationWireKeys.flowInstallGrant) }.count == (name == S.mixed ? 1 : 0))
            let statements = entries.compactMap(\.statementB64URL)
            try #require(statements.count == 1)
            let connection = try SecretFlowStatement(bytes: #require(statements.first.flatMap(Base64URL.decode)))
            #expect(connection.isFleetEntry)
            if name == S.boundCredential {
                #expect(connection.entry == .credential(id: "apikey:openai", incarnation: "00000000000000000000000000000007", name: "openai"))
            } else {
                #expect(connection.entry == .connect(connectRef: "new-key", name: "anthropic", provider: "anthropic"))
            }
            if routeName != "paired-phone" {
                let decline = try S.object(route["decline"])
                for (choice, call) in [("approve", try S.object(route["approve"])), ("decline", try S.object(decline["answer"]))] {
                    let outcome = try ElicitationReplyParser.answerOutcome(data: S.replyBody(call), vault: S.fleetMember)
                    guard case let .settled(answered) = outcome else {
                        Issue.record("Expected a settled \(routeName) answer for \(name)")
                        continue
                    }
                    #expect(answered.elicitationID == record.elicitationID)
                    #expect(answered.answeredChoiceID == choice)
                }
            }
        }
    }
}
