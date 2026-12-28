import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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
            // This reader has both older features and doesn't opt into fleet cards.
            #expect(features == ["secret-use-approval", "flow-install-grants", "flow-install-entry-statements"])
        }
        let id = try #require(try S.object(get["params"])["elicitationId"] as? String)
        let client = FleetReaderReplies(replies: ["consent.list_pending": try reply(list), "consent.get": try reply(get)])
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.records.isEmpty && page.unreadable.isEmpty)
        #expect(try await client.elicitation(id: id) == nil)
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
            try FedManagementClient.decodeReply(body: #require(replies[method]), method: method)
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
            #expect(!entries.contains { $0.members.contains(ElicitationWireKeys.flowInstallGrant) })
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
