import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// Cingulate's automation install cards with signed grant rows
/// (`flow-install-grants-v1`, tag `flow-install-grants-v1.6`), copied byte
/// for byte from the cingulate repository's
/// `test-vectors/flow-install-grants-v1/`.
///
/// The phone declares `flow-install-grants` on device builds, reads a card
/// and entry-statement features when it can sign. The approvals recorded for
/// several signed things are the older form, which this phone no longer sends;
/// `flow-install-grants-v2` holds the ones it does.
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
    static let fleetMachine = "0000000000000000000000000000000b"
    static let fleetMember = "fed-computer:0000000000000000000000000000000a"

    /// The files whose card holds only secrets this phone can show, each with
    /// the machine id of the computer that filed it, as the README names it.
    static let readable: [String: String] = [
        "one-key.json": "10000000000000000000000000000000",
        "two-keys.json": "10000000000000000000000000000000",
        "vault-declared.json": fleetMachine,
    ]
    static let readableFiles = ["one-key.json", "two-keys.json", "vault-declared.json"]
    /// The cards with one signed thing, whose recorded approval is still the
    /// answer this phone sends.
    static let singleKeyFiles = ["one-key.json", "vault-declared.json"]

    /// The card with a saved credential and a connection described as a
    /// prepared grant rather than a connection statement.
    static let unshowable = "saved-key-and-connection.json"

    /// The machine id of each file's computer, readable or not.
    static func machineID(_ name: String) -> String {
        readable[name] ?? (fleetFiles.contains(name) ? fleetMachine : "10000000000000000000000000000000")
    }

    /// The clock the recording handler ran with, in milliseconds.
    static let recordedNowMillis: Int64 = 1_800_000_000_000
    static var recordedNow: Date { Date(timeIntervalSince1970: Double(recordedNowMillis) / 1_000) }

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

    /// One recorded call on the paired phone's route: `get`, `approve` and
    /// so on. The decline's own call sits under `decline.answer`.
    static func phoneCall(_ name: String, _ call: String) throws -> [String: Any] {
        let phone = try phoneRoute(name)
        if call == "decline" {
            return try object(try object(phone["decline"])["answer"])
        }
        return try object(phone[call])
    }

    /// A recorded call's `reply.result`.
    static func result(_ name: String, _ call: String) throws -> [String: Any] {
        try object(try object(try phoneCall(name, call)["reply"])["result"])
    }

    /// A recorded call's `params`.
    static func params(_ name: String, _ call: String) throws -> [String: Any] {
        try object(try phoneCall(name, call)["params"])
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

    /// The served card's `flowInstall.secrets` entries, as recorded.
    static func servedEntries(_ name: String) throws -> [[String: Any]] {
        let body = try object(try result(name, "get")["flowInstall"])
        return try #require(body["secrets"] as? [[String: Any]])
    }

    /// The served card, edited, read through the production record decoder.
    static func editedRecord(_ name: String, edit: (inout [String: Any]) throws -> Void) throws -> ElicitationRecord {
        var card = try result(name, "get")
        try edit(&card)
        return try ElicitationRecord(wire: card, vault: SignedSample.home(result(name, "get")))
    }

    /// Edits the served card's `flowInstall.secrets`.
    static func editEntries(_ card: inout [String: Any], _ edit: (inout [[String: Any]]) throws -> Void) throws {
        var body = try object(card["flowInstall"])
        var entries = try #require(body["secrets"] as? [[String: Any]])
        try edit(&entries)
        body["secrets"] = entries
        card["flowInstall"] = body
    }

    /// A recorded call's `reply.result`, as the JSON text a fake computer
    /// answers with.
    static func resultText(_ name: String, _ call: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: try result(name, call)), as: UTF8.self)
    }

    /// A recorded call's `clientFeatures`.
    static func features(_ name: String, _ call: String) throws -> [String] {
        try #require(try params(name, call)[ElicitationWireKeys.paramClientFeatures] as? [String])
    }

    /// Says that the card's computer takes one signature over a list, which a
    /// card with several signed things carries and these samples predate.
    static func takingList(_ card: [String: Any]) -> [String: Any] {
        var card = card
        card["signatureList"] = true
        return card
    }

    /// The signing keys the recordings name, by the fingerprint each
    /// signature's `signer` carries: the SHA-256 of the key's SEC1 bytes.
    static func signerKeys() throws -> [String: Data] {
        var keys: [String: Data] = [:]
        for name in singleKeyFiles {
            let listed = try #require(try phoneRoute(name)["signer_public_keys_sec1_b64url"] as? [String])
            for text in listed {
                let key = try #require(Base64URL.decode(text))
                keys[sha256(key)] = key
            }
        }
        return keys
    }

    /// JSON text with sorted keys, for comparing two requests byte for byte.
    static func canonical(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    /// `params` with every grant signature's bytes blanked, and its signer
    /// replaced with `signer` when given, leaving everything else as sent.
    static func blankingSignatures(_ params: [String: Any], signer: String? = nil) throws -> [String: Any] {
        var copy = params
        let signatures = try #require(params["grantSignatures"] as? [[String: Any]])
        copy["grantSignatures"] = signatures.map { entry in
            var entry = entry
            entry["signature_b64url"] = ""
            if let signer { entry["signer"] = signer }
            return entry
        }
        return copy
    }

    /// Unpadded base64url text decoded, or a failed requirement.
    static func decoded(_ text: Any?) throws -> Data {
        let string = try #require(text as? String)
        return try #require(Base64URL.decode(string))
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
        // Every answer also carries the full read set (CingulateClientFeatures.answer);
        // this checks only the features a grants answer adds on its own.
        for features in [FlowInstallGrantsAnswer.features] {
            #expect(!features.contains("flow-install-entry-statements"))
        }
        #expect(FlowSecretsCard.grantsFeature == "flow-install-grants")
    }

    /// Every recorded call on the phone's route for a card this phone can
    /// answer declares exactly the features a grants answer sends.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles + [FlowInstallGrantsSamples.unshowable])
    func theRecordedCallsDeclareTheGrantsFeature(name: String) throws {
        for call in ["get", "list_pending", "watch_pending", "approve", "decline"] {
            #expect(try S.features(name, call) == FlowInstallGrantsAnswer.features, "\(name) \(call)")
        }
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
            #expect(features == FlowInstallGrantsAnswer.mixedFeatures)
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

/// The cards read through the production record decoder and grant reader,
/// without a store.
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
        let machine = S.machineID(name)
        for record in [records[0], get] {
            #expect(record.kind == ElicitationWireKeys.kindFlowInstall)
            #expect(record.isFlowInstallSecrets)
            #expect(record.flowSecrets?.carriesGrants == true)
        }
        let listed = FlowSecretsCard.grantsBody(records[0], filingMachineID: machine)
        #expect(listed == FlowSecretsCard.grantsBody(get, filingMachineID: machine))
        #expect((listed != nil) == (name != S.unshowable))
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
        let machine = S.machineID(name)
        for routeName in ["paired-phone", "local-desktop", "paired-desktop"] {
            let route = try S.route(name, routeName)
            let get = try S.object(route["get"])
            let list = try S.object(route["list_pending"])
            if routeName == "paired-phone" {
                let expected = name == S.mixed ? FlowInstallGrantsAnswer.fleetMixedFeatures : FlowInstallGrantsAnswer.fleetEntryFeatures
                for call in [get, list, try S.object(route["watch_pending"])] {
                    let features = try #require(try S.object(call["params"])["clientFeatures"] as? [String])
                    #expect(features == expected)
                    #expect(Set(features).isSubset(of: Set(CingulateClientFeatures.device)))
                }
            }
            let record = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: S.replyBody(get)), vault: S.fleetMember)
            let page = try #require(try CingulateListReply(raw: JSONSerialization.jsonObject(with: S.replyBody(list)), vault: S.fleetMember).page)
            #expect(page.records.map(\.elicitationID) == [record.elicitationID])
            #expect(page.unreadable.isEmpty)
            let listed = try #require(page.records.first)
            let member = S.fleetMember
            let body = try #require(FlowSecretsCard.grantsBody(record, filingMachineID: machine, filingMemberID: member))
            #expect(FlowSecretsCard.grantsBody(listed, filingMachineID: machine, filingMemberID: member) == body)
            #expect(body.items.count == (name == S.mixed ? 1 : 0))
            try #require(body.connections.count == 1)
            let connection = body.connections[0].statement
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

    /// Each grant is one item, in the card's order, with the served record and payload bytes
    /// and the secret, place and methods the served row names.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles)
    func theCardReads(name: String) throws {
        let record = try S.phoneRecord(name)
        let machine = S.machineID(name)
        #expect(FlowSecretsCard.body(record, members: SecretVaultMembers(memberIDs: [SecretFakeVault.memberID])) == nil)
        let body = try #require(FlowSecretsCard.grantsBody(record, filingMachineID: machine))
        #expect(body.flow == record.flowSecrets?.identity)
        #expect(body.machineID == machine)
        let entries = try S.servedEntries(name)
        try #require(body.items.count == entries.count)
        for (item, entry) in zip(body.items, entries) {
            let grant = try S.object(entry["grant"])
            let recordBytes = try S.decoded(grant["record_b64url"])
            let payloadBytes = try S.decoded(grant["payload_b64url"])
            #expect(item.requestID == entry["request_id"] as? String)
            #expect(item.permission.served.record == recordBytes)
            #expect(item.permission.served.payload == payloadBytes)
            #expect(item.permission.says.computers.contains { $0.machineID == machine })
            let rows = try #require(grant["rows"] as? [[String: Any]])
            try #require(rows.count == 1)
            let subject = try S.object(rows[0]["subject"])
            #expect(item.secretName == subject["id"] as? String)
            let destination = try S.object(subject["destination"])
            let use = try S.object(destination["use"])
            let line = FlowSecretsCard.secretLine(item)
            #expect(line.name == item.secretName)
            switch destination["kind"] as? String {
            case "agent_api_key":
                let methods = try #require(rows[0]["methods"] as? [String])
                let host = try #require(use["host"] as? String)
                let prefix = try #require(use["path_prefix"] as? String)
                let location = try #require(use["location"] as? String)
                #expect(item.use == .apiKey(host: host, pathPrefix: prefix, location: location, methods: methods))
                #expect(line.kind == (name == "vault-declared.json" ? "Saved key" : "API key"))
                #expect(FlowSecretsCard.useLines(item.use).last == FlowSecretsCard.methodsLine(methods))
            case "site_login":
                let origin = try #require(use["origin"] as? String)
                #expect(item.use == .siteLogin(origin: origin))
                #expect(line.kind == "Site login")
            default:
                Issue.record("\(name): a destination this test doesn't know")
            }
        }
    }

    /// The vault's own card in the approved card's words: its heading,
    /// version line, secret line, use lines and methods line.
    @Test func theVaultsCardUsesTheApprovedWords() throws {
        let record = try S.phoneRecord("vault-declared.json")
        let body = try #require(FlowSecretsCard.grantsBody(record, filingMachineID: S.machineID("vault-declared.json")))
        #expect(FlowSecretsCard.heading(body.flow) == "Install daily-fetch")
        #expect(FlowSecretsCard.versionLine(body.flow, computer: "Study computer") == "Version 7 on Study computer")
        #expect(FlowSecretsCard.keyAccessTitle == "Key access for this version")
        #expect(FlowSecretsCard.keyAccessCoverage == "Approval covers all the key uses below. This version can run only after the vault allows them all.")
        try #require(body.items.count == 1)
        let item = body.items[0]
        #expect(item.permission.says.rows.first?.subject.kind == .credential)
        let line = FlowSecretsCard.secretLine(item)
        #expect(line.name == "credential:apikey:openai")
        #expect(line.kind == "Saved key")
        let lines = FlowSecretsCard.useLines(body.items[0].use)
        #expect(lines.contains("Used on api.openai.com, under /v1"))
        #expect(lines.last == "Only GET requests")
    }

    /// Approve is offered until the first grant's delivery deadline passes,
    /// which is the card's own expiry here.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles)
    func approveIsOfferedUntilTheDeadline(name: String) throws {
        let record = try S.editedRecord(name) { if name == "two-keys.json" { $0 = S.takingList($0) } }
        let body = try #require(FlowSecretsCard.grantsBody(record, filingMachineID: S.machineID(name)))
        let deadline = try #require(FlowSecretsCard.grantsDeadline(body))
        let expiry = try #require(record.expiresAtMs)
        #expect(FlowSecretsCard.grantsAllowBlocker(record, body: body, nowMillis: S.recordedNowMillis) == nil)
        #expect(FlowSecretsCard.grantsAllowBlocker(record, body: body, nowMillis: expiry - 1) == nil)
        #expect(FlowSecretsCard.grantsAllowBlocker(record, body: body, nowMillis: min(deadline, expiry))
            == FlowSecretsCard.expiredLine)
        #expect(FlowSecretsCard.grantsAllowBlocker(record, body: nil, nowMillis: S.recordedNowMillis)
            == FlowSecretsCard.unreadableLine)
    }

    /// The card is bound to the computer it was read from: unknown, or any
    /// other machine id, leaves it unreadable.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles)
    func theCardNeedsTheFilingComputersMachineID(name: String) throws {
        let record = try S.phoneRecord(name)
        #expect(FlowSecretsCard.grantsBody(record, filingMachineID: nil) == nil)
        #expect(FlowSecretsCard.grantsBody(record, filingMachineID: "20000000000000000000000000000000") == nil)
        #expect(FlowSecretsCard.grantsBody(record, filingMachineID: "not-a-machine-id") == nil)
        #expect(FlowSecretsCard.grantsBody(record, filingMachineID: S.machineID(name)) != nil)
    }

    /// Prepared saved keys require the published `use` action, not the old
    /// `use-token` action. A connection is not a prepared-grant subject.
    @Test func aCardWithACredentialAndAConnectionIsUnreadable() throws {
        let record = try S.phoneRecord(S.unshowable)
        let machine = S.machineID(S.unshowable)
        #expect(FlowSecretsCard.grantsBody(record, filingMachineID: machine) == nil)
        // SignedKit reads both. The page has no words for either.
        let flow = try #require(record.flowSecrets?.identity)
        let permissions = try #require(record.flowSecrets?.entries).compactMap(\.permission)
        #expect(permissions.map { $0.says.rows.first?.subject.kind } == [.credential, .connection])
        #expect(permissions.first?.says.rows.first?.abilities.map(\.id) == ["use-token"])
        for permission in permissions {
            #expect(FlowSecretsCard.grantItem(permission, index: 0, requestID: "", flow: flow, machineID: machine) == nil)
        }
    }

    /// Each filing Approvals refused for its grants, read by its code, is
    /// refused on a card, too.
    @Test(arguments: ["another-computer", "duplicate-grant-ids", "holder-not-flow-identity"])
    func aGrantApprovalsRefusesIsRefusedHere(name: String) throws {
        let (code, body) = try Self.filing(name)
        #expect(code == "elicitation_invalid_request")
        let machine = S.machineID("one-key.json")
        func read(_ edit: (inout [[String: Any]]) -> Void = { _ in }) throws -> FlowGrantsCardBody? {
            try FlowSecretsCard.grantsBody(Self.card(of: body, edit: edit), filingMachineID: machine)
        }
        #expect(try read() == nil)
        // Each of the two grants alone is fine; together they name one grant twice.
        guard name == "duplicate-grant-ids" else { return }
        #expect(try read { $0 = [$0[0]] } != nil)
        #expect(try read { $0 = [$0[1]] } != nil)
    }

    /// Connected Devices unable to name the computer is refused by code
    /// with `consent_unavailable`. On the phone, a computer whose machine id
    /// it doesn't know leaves the card unreadable, while the same grant
    /// reads once the id is known.
    @Test func anUnnamedComputerLeavesTheCardUnreadable() throws {
        let (code, body) = try Self.filing("connected-devices-unavailable")
        #expect(code == "consent_unavailable")
        let machine = S.machineID("one-key.json")
        for record in try [Self.card(of: body), S.phoneRecord("one-key.json")] {
            #expect(FlowSecretsCard.grantsBody(record, filingMachineID: nil) == nil)
            #expect(FlowSecretsCard.grantsBody(record, filingMachineID: machine)?.items.count == 1)
        }
    }

    /// An entry with both a statement and a grant is refused by code, and
    /// the phone reads neither from it.
    @Test func anEntryWithAStatementAndAGrantIsUnreadable() throws {
        let filing = try S.object(try S.file("filing-refusals.json")["statement-and-grant"])
        let error = try S.object(try S.object(filing["reply"])["error"])
        #expect(error["code"] as? String == "elicitation_invalid_request")
        let filed = try #require(try S.object(try S.object(filing["params"])["flow_install"])["secrets"] as? [[String: Any]])
        let statement = try #require(filed.first?["statement_b64url"] as? String)
        let record = try S.editedRecord("one-key.json") { card in
            try S.editEntries(&card) { entries in entries[0]["statement_b64url"] = statement }
        }
        #expect(record.isFlowInstallSecrets)
        #expect(FlowSecretsCard.grantsBody(record, filingMachineID: S.machineID("one-key.json")) == nil)
        #expect(FlowSecretsCard.body(record, members: SecretVaultMembers(memberIDs: [SecretFakeVault.memberID])) == nil)
    }

    /// The recorded approvals' signatures verify, under the recorded keys,
    /// over the input the phone signs (`SignatureList.text(only:fingerprint:)`), so the
    /// phone signs what Approvals checks.
    @Test(arguments: FlowInstallGrantsSamples.singleKeyFiles)
    func theRecordedSignaturesVerifyOverThePhonesSigningInput(name: String) throws {
        let keys = try S.signerKeys()
        let body = try #require(FlowSecretsCard.grantsBody(try S.phoneRecord(name), filingMachineID: S.machineID(name)))
        let signatures = try #require(try S.params(name, "approve")["grantSignatures"] as? [[String: String]])
        try #require(signatures.count == body.items.count)
        for (item, signature) in zip(body.items, signatures) {
            #expect(signature["grant_id"] == item.permission.record.grantID)
            let signer = try #require(signature["signer"])
            let key = try #require(keys[signer])
            let input = try #require(SignatureList.text(only: item.permission.served.record, fingerprint: signer))
            let der = try S.decoded(signature["signature_b64url"])
            #expect(SecretSignature.isValid(der, for: input, publicKey: key))
        }
    }

    /// The requester's read after the approval carries one container per
    /// grant: the card's record and payload, the signer and its signature,
    /// which verifies over the phone's signing input. After a decline it
    /// carries none.
    @Test(arguments: FlowInstallGrantsSamples.singleKeyFiles)
    func theRequestersReadCarriesTheApproval(name: String) throws {
        let read = try S.result(name, "requester_get")
        let approve = try S.params(name, "approve")
        #expect(read["state"] as? String == "answered")
        #expect(read["answered_choice_id"] as? String == approve["choiceId"] as? String)
        let signatures = try #require(approve["grantSignatures"] as? [[String: String]])
        let containers = try #require(read["grant_containers"] as? [[String: Any]])
        let entries = try S.servedEntries(name)
        try #require(containers.count == entries.count)
        try #require(signatures.count == entries.count)
        let keys = try S.signerKeys()
        for (index, entry) in entries.enumerated() {
            let grant = try S.object(entry["grant"])
            let record = try #require(SignedPermission.Served(grant)).record
            #expect(containers[index]["grant_id"] as? String == signatures[index]["grant_id"])
            #expect(containers[index]["request_id"] as? String == entry["request_id"] as? String)
            try Self.expectContainer(containers[index], holds: record, payload: grant["payload_b64url"] as? String,
                                     signature: signatures[index], keys: keys)
        }

        let decline = try S.object(try S.object(try S.phoneRoute(name)["decline"])["requester_get"])
        let declined = try S.object(try S.object(decline["reply"])["result"])
        #expect(declined["answered_choice_id"] as? String == "decline")
        #expect(declined["grant_containers"] == nil)
    }

    private static func expectContainer(_ container: [String: Any], holds record: Data, payload: String?,
                                        signature: [String: String], keys: [String: Data]) throws {
        let opened = try S.object(try JSONSerialization.jsonObject(with: try S.decoded(container["container_b64url"])))
        let openedRecord = try S.object(opened["record"])
        #expect(SecretCanonicalJSON.encode(openedRecord) == record)
        #expect(opened["payload"] as? String == payload)
        let signer = try S.object(opened["signer"])
        #expect(signer["key"] as? String == "device")
        let fingerprint = try #require(signer["fingerprint"] as? String)
        #expect(fingerprint == signature["signer"])
        #expect(opened["signature"] as? String == signature["signature_b64url"])
        let input = try #require(SignatureList.text(only: record, fingerprint: fingerprint))
        let key = try #require(keys[fingerprint])
        let der = try S.decoded(opened["signature"])
        #expect(SecretSignature.isValid(der, for: input, publicKey: key))
    }

    /// One refused filing: its refusal code and what it wanted to install.
    private static func filing(_ name: String) throws -> (code: String?, body: [String: Any]) {
        let filing = try S.object(try S.file("filing-refusals.json")[name])
        let error = try S.object(try S.object(filing["reply"])["error"])
        return (error["code"] as? String, try S.object(try S.object(filing["params"])["flow_install"]))
    }

    /// The card that such a filing would have become: the recorded one with
    /// the filing's flow and grants, each drawn as its computer draws it.
    static func card(of body: [String: Any], edit: (inout [[String: Any]]) -> Void = { _ in }) throws -> ElicitationRecord {
        var entries = try #require(body["secrets"] as? [[String: Any]])
        edit(&entries)
        let drawn = try entries.map { entry in
            var entry = entry
            var grant = try S.object(entry["grant"])
            let payload = try #require(SignedPermission.Served(grant)).payload
            grant["rows"] = try DrawnPermission.card(S.object(JSONSerialization.jsonObject(with: payload)))["rows"]
            entry["grant"] = grant
            return entry
        }
        return try S.editedRecord("one-key.json") { card in
            var install = try S.object(card["flowInstall"])
            install["flow_identity"] = body["flow_identity"]
            for name in ["flow_id", "version", "code_hash"] { install[name] = nil }
            install["secrets"] = drawn
            card["flowInstall"] = install
        }
    }
}

/// A computer that serves one recorded card, answers the consent key status
/// as registered for the phone's software key, and records every card
/// answer exactly as the phone handed it to the transport.
actor FlowGrantsComputer: ManagementClient, ConfigConsentSessions, GrantBatchSessionSnapshot {
    enum Answer: Sendable {
        case body(Data)
        case refusal(String)
    }

    nonisolated let computerID: String?
    nonisolated let vaultMemberID: String?
    private let status: Data
    private var card: Data
    private var nextCard: (after: Int, card: Data)?
    private let session = Synchronization.Mutex<UInt64?>(1)
    private var answer: Answer?
    private(set) var writes: [[String: any Sendable]] = []
    private(set) var gets = 0
    private(set) var approvalMethods: [String] = []
    private(set) var connectionWrites: [[String: String]] = []
    /// Every `secret.approve` body exactly as the phone sent it.
    private(set) var vaultCalls: [[String: any Sendable]] = []
    private var lostConnections = 0
    private var settled: [String: Data] = [:]
    private(set) var settledLookups: [String] = []
    private var home: Data? = Data(#"{"home":true}"#.utf8)
    private var connectionReply: Data?
    private var refusedRequest: (id: String, code: String)?

    init(computerID: String, vaultMemberID: String, status: Data, card: Data) {
        self.computerID = computerID
        self.vaultMemberID = vaultMemberID
        self.status = status
        self.card = card
    }

    nonisolated func presenceSessionSerial() -> UInt64? { session.withLock { $0 } }
    nonisolated func publishSession(_ serial: UInt64?) { session.withLock { $0 = serial } }
    func liveSessionSerial() async -> UInt64? { presenceSessionSerial() }
    /// Serves `card` instead, from the read after the next `gets` ones on.
    func serve(_ card: [String: Any], afterGets gets: Int = 0) throws {
        nextCard = (self.gets + gets, try JSONSerialization.data(withJSONObject: card))
    }
    /// The next `count` vault approvals arrive, and their replies are lost.
    func loseConnectionReplies(_ count: Int) { lostConnections = count }
    /// What the transport recorded for a lost vault approval, by its effect id.
    func settle(_ effect: String, _ body: Data) { settled[effect] = body }
    func scriptAnswer(_ answer: Answer) { self.answer = answer }
    func scriptHome(_ body: String?) { home = body.map { Data($0.utf8) } }
    func scriptConnectionReply(_ body: Data) { connectionReply = body }
    func refuseRequest(_ id: String?, code: String = "") { refusedRequest = id.map { ($0, code) } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentKeyStatus.rawValue: return status
        case FedOperation.consentGet.rawValue:
            gets += 1
            if let nextCard, gets > nextCard.after { card = nextCard.card }
            return card
        case FedOperation.secretHome.rawValue:
            approvalMethods.append(method)
            guard let home else { throw ManagementCallError(message: "Vault unreachable") }
            return home
        case FedOperation.secretPhoneKeysRegister.rawValue:
            approvalMethods.append(method)
            return Data(#"{"status":"stored"}"#.utf8)
        default: throw ManagementCallError(message: "Unexpected test call: \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.consentAnswer.rawValue || method == FedOperation.secretApprove.rawValue else {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: nil)
        }
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        approvalMethods.append(method)
        if method == FedOperation.secretApprove.rawValue {
            let body = params.compactMapValues { $0 as? String }
            connectionWrites.append(body)
            vaultCalls.append(params)
            if lostConnections > 0 {
                lostConnections -= 1
                throw ManagementTrackedCallError(effect: "vault-\(vaultCalls.count)", underlying: URLError(.timedOut))
            }
            if let connectionReply { return ManagementTrackedReply(body: connectionReply, effect: nil) }
            return ManagementTrackedReply(body: try vaultReply(to: body), effect: nil)
        }
        writes.append(params)
        switch answer {
        case let .body(body)?: return ManagementTrackedReply(body: body, effect: nil)
        case let .refusal(code)?:
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "Refused", code: code))
        case nil:
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "Unscripted", code: "unscripted"))
        }
    }

    /// The vault's answer: one result for each request, granted unless scripted.
    func vaultReply(to body: [String: String]) throws -> Data {
        let envelope = try FlowInstallGrantsSamples.decoded(body["envelope_b64url"])
        let object = try FlowInstallGrantsSamples.object(try JSONSerialization.jsonObject(with: envelope))
        let items = try #require(object["items"] as? [[String: String]])
        let reply = items.map { item -> [String: String] in
            let id = item["request_id"] ?? ""
            if let refusedRequest, refusedRequest.id == id {
                return ["request_id": id, "outcome": "refused", "code": refusedRequest.code]
            }
            return ["request_id": id, "outcome": "granted"]
        }
        return try JSONSerialization.data(withJSONObject: ["results": reply])
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups.append(effect)
        guard let body = settled[effect] else { throw FedSettledOutcomeError.timedOut }
        return body
    }
}

/// A time a test can move while the store and the vault session run.
final class FlowGrantsClock: Sendable {
    private let value: Synchronization.Mutex<Date>
    init(_ date: Date) { value = Synchronization.Mutex(date) }
    var date: Date {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// A store over one `FlowGrantsComputer` showing one card, with this
/// phone's consent key registered on that computer. The key is the software
/// key with the recordings' first signer seed, so the phone signs as the
/// recorded `signer`.
@MainActor
struct FlowGrantsHarness {
    private typealias S = FlowInstallGrantsSamples

    let computer: FlowGrantsComputer
    let maker: SoftwareApprovalKeyMaker
    let store: ElicitationStore
    let record: ElicitationRecord
    let publicKey: Data
    let approvalMaker: SoftwareApprovalKeyMaker
    let clock: FlowGrantsClock
    let journal: SecretApprovalJournal
    private let makeStore: @MainActor () async throws -> ElicitationStore

    /// A new store over the same computer, keys and journal, as after the app
    /// was closed and opened again.
    func relaunched() async throws -> ElicitationStore { try await makeStore() }

    var fingerprint: String { ConfigConsentKeyStore.fingerprint(publicKey: publicKey) }

    /// `card` replaces the recorded card; `machineID` replaces the machine id
    /// the phone knows for the computer, and `knowsMachine` false leaves it
    /// unknown.
    static func make(_ name: String, card: [String: Any]? = nil, machineID: String? = nil,
                     knowsMachine: Bool = true, vaultMemberID: String? = nil,
                     consentSeed: Data? = nil) async throws -> FlowGrantsHarness {
        let computerID = ConfigConsentKeyTests.computer
        let maker = consentSeed.map { SoftwareApprovalKeyMaker(seed: $0) } ?? SoftwareApprovalKeyMaker()
        let publicKey = try SecretSoftwareSigner(seed: maker.seed).publicKeyX963()
        var status = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: Any])
        status["computer"] = computerID
        status["fingerprint"] = ConfigConsentKeyStore.fingerprint(publicKey: publicKey)
        // The recorded cards with several signed things predate the mark that
        // says their computer takes one signature for all of them.
        let served = try card ?? (name == S.mixed || name == "two-keys.json"
            ? S.takingList(S.result(name, "get")) : S.result(name, "get"))
        let computer = FlowGrantsComputer(
            computerID: computerID, vaultMemberID: vaultMemberID ?? (S.fleetFiles.contains(name) ? S.fleetMember : "fed-computer:\(S.machineID(name))"),
            status: try JSONSerialization.data(withJSONObject: status),
            card: try JSONSerialization.data(withJSONObject: served))
        let phone = ConfigConsentKeyTests.phone
        let consentKeys = ConfigConsentKeyTests.keyStore(maker)
        let machines = knowsMachine ? [computerID: machineID ?? S.machineID(name)] : [:]
        let clock = FlowGrantsClock(S.recordedNow)
        let journal = SecretApprovalJournal(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("flow-grants-\(UUID().uuidString)"))
        let approvalMaker = SoftwareApprovalKeyMaker(seed: Data(repeating: 0x6b, count: 32))
        let keyStore = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: approvalMaker)
        let record = try ElicitationRecord(wire: served, vault: computer.vaultMemberID)
        let makeStore: @MainActor () async throws -> ElicitationStore = {
            let registry = ConfigConsentKeyRegistry(keys: consentKeys, enabled: true, phoneFingerprint: { phone })
            let store = ElicitationStore(clients: [computer], now: { clock.date }, makeSecretSession: {
                SecretVaultSession(client: $0, keyStore: keyStore, deviceFingerprint: { phone }, journal: journal,
                                   clock: { clock.date })
            }, configConsent: registry, machineIDs: { machines })
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            await registry.sessionReady(computerID: computerID, client: computer)
            try #require(registry.registration(computerID: computerID) != nil)
            return store
        }
        return FlowGrantsHarness(computer: computer, maker: maker, store: try await makeStore(), record: record,
                                 publicKey: publicKey, approvalMaker: approvalMaker, clock: clock, journal: journal,
                                 makeStore: makeStore)
    }

    /// Tries every way this phone could approve the card: the grants path,
    /// the statement path and the generic option path.
    func tryEveryApproval() async {
        await store.approveFlowInstallGrants(record)
        await store.flowSecretsModel(for: record).allow(record, store: store, computer: "Study computer", now: S.recordedNow)
        if let approve = record.soleOrdinaryOption(effect: .grant) {
            await store.tap(approve, on: record)
            await store.tap(approve, on: record)
        }
    }
}

/// The cards replayed through the production store: Approve, Decline and
/// the refusals.
@MainActor @Suite(.serialized)
struct FlowInstallGrantsVaultReplayTests {
    private typealias S = FlowInstallGrantsSamples

    /// The phone's software key is the recordings' first signer.
    @Test func thePhonesKeyIsTheRecordedSigner() async throws {
        let h = try await FlowGrantsHarness.make("vault-declared.json")
        let signatures = try #require(try S.params("vault-declared.json", "approve")["grantSignatures"] as? [[String: String]])
        #expect(signatures.first?["signer"] == h.fingerprint)
        #expect(S.sha256(h.publicKey) == h.fingerprint)
    }

    /// The store reads the card through the machine id it knows for the
    /// card's computer.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles)
    func theStoreReadsTheCard(name: String) async throws {
        let h = try await FlowGrantsHarness.make(name)
        #expect(h.store.filingMachineID(h.record) == S.machineID(name))
        let body = try #require(h.store.flowInstallGrants(h.record))
        #expect(body == FlowSecretsCard.grantsBody(h.record, filingMachineID: S.machineID(name)))
        let decline = try #require(h.record.soleOrdinaryOption(effect: .decline))
        #expect(h.store.offersUnreadableDecline(decline, on: h.record))
    }

    /// A card's only grant is signed as a single grant card's is, behind one
    /// owner check. The phone sends the recorded request with its reader
    /// features added and its own signature, which verifies under its public
    /// key over the grant's signing input.
    @Test(arguments: FlowInstallGrantsSamples.singleKeyFiles)
    func approveSendsTheRecordedRequest(name: String) async throws {
        let h = try await FlowGrantsHarness.make(name)
        let body = try #require(h.store.flowInstallGrants(h.record))
        await h.computer.scriptAnswer(.body(Data(try S.resultText(name, "approve").utf8)))
        await h.store.approveFlowInstallGrants(h.record)

        let writes = await h.computer.writes
        try #require(writes.count == 1)
        let sent = writes[0].mapValues { $0 as Any }
        let recorded = try ConsentFixture.answerParams(S.params(name, "approve"))
        let sentText = try S.canonical(try S.blankingSignatures(sent))
        let recordedText = try S.canonical(try S.blankingSignatures(recorded, signer: h.fingerprint))
        #expect(sentText == recordedText)

        let signatures = try #require(sent["grantSignatures"] as? [[String: String]])
        try #require(signatures.count == body.items.count)
        for (item, signature) in zip(body.items, signatures) {
            #expect(signature["grant_id"] == item.permission.record.grantID)
            #expect(signature["signer"] == h.fingerprint)
            let input = try #require(SignatureList.text(only: item.permission.served.record, fingerprint: h.fingerprint))
            let der = try S.decoded(signature["signature_b64url"])
            #expect(SecretSignature.isValid(der, for: input, publicKey: h.publicKey))
        }
        #expect(h.maker.signatures == 1 && h.maker.ownerChecks.asked == 1)
        #expect(h.maker.signingReason == "Approve the automation daily-fetch? (1 key)")
        #expect(await h.computer.gets >= 2, "the card wasn't read again before signing and sending")
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
    }

    /// Decline sends the recorded choice and grants features, plus the phone's
    /// reader features. It needs no key and signs nothing.
    @Test(arguments: FlowInstallGrantsSamples.readableFiles + [FlowInstallGrantsSamples.unshowable])
    func declineSendsTheRecordedDecline(name: String) async throws {
        let h = try await FlowGrantsHarness.make(name)
        await h.computer.scriptAnswer(.body(Data(try S.resultText(name, "decline").utf8)))
        let decline = try #require(h.record.soleOrdinaryOption(effect: .decline))
        #expect(h.store.offersUnreadableDecline(decline, on: h.record))
        await h.store.tap(decline, on: h.record)

        let writes = await h.computer.writes
        try #require(writes.count == 1)
        let sent = try S.canonical(writes[0].mapValues { $0 as Any })
        let expected = try S.canonical(try ConsentFixture.answerParams(S.params(name, "decline")))
        #expect(sent == expected)
        #expect(h.maker.signatures == 0)
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
    }

    /// A card with a saved credential and a connection can't be approved
    /// from the phone by any path, with its key registered and every
    /// machine id known.
    @Test func theCredentialAndConnectionCardSignsNothing() async throws {
        let h = try await FlowGrantsHarness.make(S.unshowable)
        #expect(h.store.flowInstallGrants(h.record) == nil)
        await h.tryEveryApproval()
        #expect(h.maker.signatures == 0)
        #expect(await h.computer.writes.isEmpty)
    }
}

/// A card the phone would otherwise read, broken one way at a time: each
/// leaves it unreadable, with no Approve and nothing signed or sent, by any
/// path.
@MainActor @Suite(.serialized)
struct FlowInstallGrantsBreakTests {
    private typealias S = FlowInstallGrantsSamples
    private static let name = "vault-declared.json"

    private func expectUnreadable(_ h: FlowGrantsHarness) async {
        let body = h.store.flowInstallGrants(h.record)
        #expect(body == nil)
        #expect(FlowSecretsCard.grantsAllowBlocker(h.record, body: body, nowMillis: S.recordedNowMillis)
            == FlowSecretsCard.unreadableLine)
        await h.tryEveryApproval()
        #expect(h.maker.signatures == 0)
        #expect(await h.computer.writes.isEmpty)
    }

    /// The card installs version 8; the grant is held by version 7.
    @Test func aGrantHeldByAnotherVersionIsUnreadable() async throws {
        var card = try S.result(Self.name, "get")
        var body = try S.object(card["flowInstall"])
        var identity = try S.object(body["flow_identity"])
        identity["version"] = 8
        body["flow_identity"] = identity
        card["flowInstall"] = body
        let h = try await FlowGrantsHarness.make(Self.name, card: card)
        #expect(h.record.flowSecrets?.identity?.version == 8)
        await expectUnreadable(h)
    }

    /// The card is shown for another computer than the one every grant is
    /// held on and delivered to.
    @Test func aGrantForAnotherComputerIsUnreadable() async throws {
        let h = try await FlowGrantsHarness.make(Self.name, machineID: "20000000000000000000000000000000")
        await expectUnreadable(h)
    }

    /// The phone doesn't know the machine id of the card's computer.
    @Test func anUnknownComputerIsUnreadable() async throws {
        let h = try await FlowGrantsHarness.make(Self.name, knowsMachine: false)
        #expect(h.store.filingMachineID(h.record) == nil)
        await expectUnreadable(h)
    }

    /// One byte of the payload changed, the record left as served: the
    /// record's digest no longer names the payload.
    @Test func aChangedPayloadByteIsUnreadable() async throws {
        var card = try S.result(Self.name, "get")
        try S.editEntries(&card) { entries in
            var grant = try S.object(entries[0]["grant"])
            let original = try S.decoded(grant["payload_b64url"])
            let from = Data(#""version":7"#.utf8)
            let found = try #require(original.range(of: from))
            var changed = original
            changed.replaceSubrange(found, with: Data(#""version":8"#.utf8))
            try #require(changed.count == original.count)
            try #require(zip(original, changed).filter { $0 != $1 }.count == 1)
            grant["payload_b64url"] = Base64URL.encode(changed)
            entries[0]["grant"] = grant
        }
        let h = try await FlowGrantsHarness.make(Self.name, card: card)
        await expectUnreadable(h)
    }

    /// Two entries, under two request ids, name the same grant.
    @Test func twoEntriesNamingOneGrantAreUnreadable() async throws {
        var card = try S.result(Self.name, "get")
        try S.editEntries(&card) { entries in
            var copy = entries[0]
            copy["request_id"] = "01MCC5RM00HTRBZ5BET3Z8EXW2"
            entries.append(copy)
        }
        let h = try await FlowGrantsHarness.make(Self.name, card: card)
        #expect(h.record.flowSecrets?.entries?.count == 2)
        await expectUnreadable(h)
    }

    /// A member the phone doesn't know, on the entry or on its grant.
    @Test(arguments: [false, true])
    func anUnknownMemberIsUnreadable(onGrant: Bool) async throws {
        var card = try S.result(Self.name, "get")
        try S.editEntries(&card) { entries in
            if onGrant {
                var grant = try S.object(entries[0]["grant"])
                grant["binding"] = [String: Any]()
                entries[0]["grant"] = grant
            } else {
                entries[0]["deliver_until_ms"] = 1_800_086_400_000
            }
        }
        let h = try await FlowGrantsHarness.make(Self.name, card: card)
        await expectUnreadable(h)
    }

}

/// What a computer has drawn beside the signed bytes.
@MainActor
struct FlowInstallGrantsDrawnTests {
    private typealias S = FlowInstallGrantsSamples
    private static let name = "vault-declared.json"

    /// Another version of the computer draws the same bytes in other words. That refuses nothing, and the page shows only what is
    /// signed.
    @Test func whatTheComputerHasDrawnIsNeitherComparedNorShown() async throws {
        var card = try S.result(Self.name, "get")
        try S.editEntries(&card) { entries in
            var grant = try S.object(entries[0]["grant"])
            var rows = try #require(grant["rows"] as? [[String: Any]])
            var subject = try S.object(rows[0]["subject"])
            subject["destination_line"] = "Sent only to api.example.test/v2"
            rows[0]["subject"] = subject
            grant["rows"] = rows
            entries[0]["grant"] = grant
        }
        let drawn = try await FlowGrantsHarness.make(Self.name, card: card), h = try await FlowGrantsHarness.make(Self.name)
        let body = try #require(drawn.store.flowInstallGrants(drawn.record)), own = try #require(h.store.flowInstallGrants(h.record))
        #expect(body.items.map(\.permission.says) == own.items.map(\.permission.says) && !body.items.isEmpty)
        #expect(!String(describing: body.items.map(\.permission.says)).contains("example.test/v2"))
    }
}

/// A prepared saved-key grant is signed for Approvals, but a connection can
/// only be granted by the vault. What one signature over both looks like is in
/// `FlowGrantListTests`.
@MainActor @Suite(.serialized)
struct FlowInstallGrantsMixedCardTests {
    private typealias S = FlowInstallGrantsSamples

    @Test func theMixedCardSeparatesPreparedGrantsFromConnections() async throws {
        let h = try await FlowGrantsHarness.make(S.mixed)
        let record = h.record
        #expect(record.kind == ElicitationWireKeys.kindFlowInstall)
        #expect(record.isFlowInstallSecrets)
        #expect(record.isSecretApproval)
        #expect(record.flowSecrets?.carriesGrants == true)
        #expect(record.options.map(\.id) == ["approve", "decline"])
        let entries = try S.servedEntries(S.mixed)
        #expect(entries.filter { $0["grant"] != nil }.count == 1)
        #expect(entries.filter { $0["statement_b64url"] != nil }.count == 1)

        #expect(FlowSecretsCard.body(record, members: h.store.secretVaultMembers) == nil)
        let body = try #require(h.store.flowInstallGrants(record))
        #expect(body.items.map(\.index) == [0])
        #expect(body.connections.map(\.index) == [1])
        let model = h.store.flowSecretsModel(for: record)
        #expect(model.allowBlocker(record, members: h.store.secretVaultMembers, nowMillis: S.recordedNowMillis)
            == FlowSecretsCard.unreadableLine)
        #expect(FlowSecretsCard.grantsAllowBlocker(record, body: body, nowMillis: S.recordedNowMillis) == nil)
    }

    /// The mixed card's other entry is the vault's connect statement
    /// (`ck-secret-flow-connect-statement/v2`). The flow statement reader
    /// reads it only as a new connection, never as an agent secret or a saved
    /// key: the signed `v` decides the kind.
    @Test func theConnectStatementIsNotReadAsAFlowStatement() throws {
        let statements = try S.servedEntries(S.mixed).filter { $0["statement_b64url"] != nil }
        try #require(statements.count == 1)
        let bytes = try S.decoded(statements[0]["statement_b64url"])
        let statement = try S.object(try JSONSerialization.jsonObject(with: bytes))
        #expect(statement["v"] as? String == "ck-secret-flow-connect-statement/v2")
        let read = try SecretFlowStatement(bytes: bytes)
        #expect(read.isFleetEntry)
        guard case .connect = read.entry else {
            Issue.record("the connect statement was read as another kind: \(read.entry)")
            return
        }
    }

    /// A card with connections and no grant is approved by the vault alone;
    /// its answer carries no signature.
    @Test(arguments: [FlowInstallGrantsSamples.connectOnly, FlowInstallGrantsSamples.boundCredential])
    func theFleetAllowMatchesApprovalsRecording(name: String) async throws {
        let h = try await FlowGrantsHarness.make(name)
        let body = try #require(h.store.flowInstallGrants(h.record))
        await h.computer.scriptHome(#"{"home":true,"mode":"fleet"}"#)
        await h.computer.scriptAnswer(.body(try S.replyBody(S.phoneCall(name, "approve"))))
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.approvalMethods == ["secret.home", "secret.approve", "consent.answer"])
        #expect(h.approvalMaker.signatures == 0)
        #expect(body.items.isEmpty && h.maker.signatures == 1)
        #expect(h.maker.signingReason
            == "Approve the automation daily-fetch? (1 \(name == S.connectOnly ? "connection" : "key"))")
        #expect(h.store.localState(id: h.record.id) == .answeredHere)

        let writes = await h.computer.writes
        try #require(writes.count == 1)
        let sent = writes[0].mapValues { $0 as Any }
        let recorded = try ConsentFixture.answerParams(S.params(name, "approve"))
        #expect(sent["envelope_b64url"] == nil)
        #expect(try S.canonical(sent) == S.canonical(recorded))
        if name == S.connectOnly {
            try expectAnswerWithoutRefusedEnvelope(sent, choice: "approve")
        }
    }

    /// The card as the client reads it from the computer, on one whose vault it doesn't name.
    @Test(arguments: [FlowInstallGrantsSamples.connectOnly, FlowInstallGrantsSamples.boundCredential, FlowInstallGrantsSamples.mixed],
          [true, false])
    func onlyTheComputersOwnVaultCanBeApproved(name: String, own: Bool) async throws {
        let h = try await FlowGrantsHarness.make(name, vaultMemberID: own ? S.fleetMember : "fed-computer:" + String(repeating: "b", count: 32))
        await h.computer.scriptHome(#"{"home":true,"mode":"fleet"}"#)
        let read = try #require(await h.store.loadRecord(id: h.record.id))
        #expect((h.store.flowInstallGrants(read) != nil) == own)
        guard !own else {
            await h.computer.scriptAnswer(.body(try S.replyBody(S.phoneCall(name, "approve"))))
            await h.store.approveFlowInstallGrants(read)
            #expect(h.maker.signatures == 1)
            #expect(await h.computer.writes.map { $0["choiceId"] as? String } == [read.soleOrdinaryOption(effect: .grant)?.id])
            return
        }
        await h.tryEveryApproval()
        #expect(h.maker.signatures == 0 && h.approvalMaker.signatures == 0)
        #expect(await h.computer.writes.isEmpty)
        await h.computer.scriptAnswer(.body(try S.replyBody(S.phoneCall(name, "decline"))))
        await h.store.tap(try #require(read.soleOrdinaryOption(effect: .decline)), on: read)
        #expect(await h.computer.writes.count == 1)
    }

    @Test func aFailedHomeReadNeverSignsOrWrites() async throws {
        let h = try await FlowGrantsHarness.make(S.mixed)
        await h.computer.scriptHome(nil)
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.approvalMethods == ["secret.home"])
        #expect(h.maker.signatures == 0)
        #expect(h.approvalMaker.signatures == 0)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == FlowSecretsCard.unconfirmedAnswerLine)
    }

    /// A vault that doesn't share its permissions between computers doesn't
    /// know the key a list is signed with, so its connection can't stand
    /// beside a grant. No computer files such a card, and SignedKit refuses
    /// it: there is nothing to approve, and nothing is asked.
    @Test(arguments: [1, 2])
    func aForwardedConnectionBesideAGrantCannotBeApprovedHere(count: Int) async throws {
        let h = try await harness(fleet: false, count: count)
        #expect(h.store.flowInstallGrants(h.record) == nil)
        await h.tryEveryApproval()
        #expect(await h.computer.approvalMethods.isEmpty)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.maker.signatures == 0)
        #expect(h.approvalMaker.signatures == 0)
        #expect(h.store.flowSecretsModel(for: h.record).offersDecline)
    }

    /// The statements say fleet mode and the vault says otherwise.
    @Test func aVaultOutOfFleetModeIsNeverSentAList() async throws {
        let h = try await harness(fleet: true, count: 1)
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.approvalMethods == ["secret.home"])
        #expect(h.maker.signatures == 0 && h.approvalMaker.signatures == 0)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == FlowSecretsCard.unsupportedAnswerLine)
    }

    @Test func fleetStatementFormWithAgentSecretCannotBeAnswered() async throws {
        let h = try await harness(fleet: true, count: 2, includeGrant: false, includeAgentStatement: true)
        await h.computer.scriptHome(#"{"home":true,"mode":"fleet"}"#)
        let model = h.store.flowSecretsModel(for: h.record)
        await model.allow(h.record, store: h.store, computer: "Study computer", now: S.recordedNow)
        #expect(await h.computer.approvalMethods == ["secret.home"])
        #expect(model.notice == FlowSecretsCard.unsupportedAnswerLine)
        #expect(h.maker.signatures == 0)
        #expect(h.approvalMaker.signatures == 0)
    }

    /// Decline declares the card's features and doesn't need the vault.
    @Test(arguments: FlowInstallGrantsSamples.fleetFiles)
    func declineSendsAPlainDecline(name: String) async throws {
        let h = try await FlowGrantsHarness.make(name)
        await h.computer.scriptAnswer(.body(try S.replyBody(S.phoneCall(name, "decline"))))
        let decline = try #require(h.record.soleOrdinaryOption(effect: .decline))
        await h.store.tap(decline, on: h.record)

        let writes = await h.computer.writes
        try #require(writes.count == 1)
        let sent = writes[0].mapValues { $0 as Any }
        let expected = try ConsentFixture.answerParams(S.params(name, "decline"))
        #expect(try S.canonical(sent) == S.canonical(expected))
        #expect(sent["envelope_b64url"] == nil && sent["grantSignatures"] == nil && sent["grantListSignature"] == nil)
        #expect(h.maker.signatures == 0)
        #expect(await h.computer.approvalMethods == ["consent.answer"])
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
        if name == S.connectOnly {
            try expectAnswerWithoutRefusedEnvelope(sent, choice: "decline")
        }
    }

    private func expectAnswerWithoutRefusedEnvelope(_ sent: [String: Any], choice: String) throws {
        let envelopeCases = try S.object(try S.file("fleet-refusals.json")["envelope"])
        let call = try S.object(try S.object(envelopeCases["paired-phone"])[choice])
        var refused = try S.object(call["params"])
        let envelope = try #require(refused.removeValue(forKey: "envelope_b64url") as? String)
        #expect(!envelope.isEmpty)
        do {
            _ = try S.replyBody(call)
            Issue.record("Expected the fleet answer's envelope to be refused")
        } catch {
            #expect(error.managementCode == "invalid_params")
        }
        #expect(try S.canonical(sent) == S.canonical(ConsentFixture.answerParams(refused)))
    }

    private func harness(fleet: Bool, count: Int, includeGrant: Bool = true,
                         includeAgentStatement: Bool = false) async throws -> FlowGrantsHarness {
        var card = try S.result(S.mixed, "get")
        try S.editEntries(&card) { entries in
            var connection: [String: Any]
            if fleet {
                connection = try #require(entries.first { $0["statement_b64url"] != nil })
            } else {
                // Use the recorded home statement to exercise older vaults;
                // new filings refuse mixing one with prepared grants.
                let filing = try S.object(try S.file("fleet-refusals.json")["grant_with_home_statement"])
                let install = try S.object(try S.object(filing["params"])["flow_install"])
                let filed = try #require(install["secrets"] as? [[String: Any]])
                connection = try #require(filed.first { $0["statement_b64url"] != nil })
            }
            let bytes = try S.decoded(connection["statement_b64url"])
            var statement = try S.object(try JSONSerialization.jsonObject(with: bytes))
            var prepared: [[String: Any]] = []
            if includeGrant {
                for entry in entries where entry["statement_b64url"] == nil { prepared.append(entry) }
            }
            entries = prepared
            for index in 0..<count {
                if index > 0 {
                    let requestID = "01MCC5RM00000000000000000\(index + 1)"
                    statement["request_id"] = requestID
                    connection["request_id"] = requestID
                    if includeAgentStatement {
                        statement["v"] = "ck-secret-flow-statement/v1"
                        statement["mode"] = nil
                        statement["connect"] = nil
                        statement["secret"] = ["kind": "agent_api_key", "name": "second-key",
                            "incarnation": "00000000000000000000000000000001"]
                    } else if fleet {
                        statement["v"] = "ck-secret-flow-credential-statement/v2"
                        statement["connect"] = nil
                        statement["credential"] = ["id": "apikey:anthropic", "incarnation": "bound-test", "name": "second-key"]
                    } else {
                        statement["connect"] = ["connect_ref": "second-key", "provider": "anthropic", "name": "second-key"]
                    }
                }
                connection["statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
                entries.append(connection)
            }
        }
        return try await FlowGrantsHarness.make(S.mixed, card: S.takingList(card))
    }
}
