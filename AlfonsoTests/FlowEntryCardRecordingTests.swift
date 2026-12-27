import Foundation
import Testing
@testable import Alfonso

/// Replays Cingulate's recorded replies without sending a request or signing an approval.
@MainActor
struct FlowEntryCardRecordingTests {
    enum Sample: String, CaseIterable {
        case credential = "credential-phone"
        case connection = "connect-phone"
        case mixed = "mixed-paired-desktop"

        var choice: String { self == .connection ? "decline" : "install" }
        var expiry: Int64 { self == .mixed ? 1_700_000_600_000 : 1_700_086_400_000 }
    }

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flow-install-entry-statements-v1")
    private static let pairedFeatures = ["secret-use-approval", "flow-install-entry-statements"]
    private static let memberID = "fed-computer:22222222222222222222222222222222"
    private static let members = SecretVaultMembers(memberIDs: ["fed-computer:33333333333333333333333333333333", memberID])
    private static let cardComputer = 1
    private static let firstID = "01HF7YAT000000000000000001"
    private static let secondID = "01HF7YAT000000000000000002"
    private static let legacyID = "01HF7YAT000000000000000003"
    private static let entryExpiry: Int64 = 1_700_086_400_000
    private static let legacyExpiry: Int64 = 1_700_000_600_000

    @Test func recordingsMatchThePublishedChecksums() throws {
        let sums = try Self.bytes("SHA256SUMS")
        try #require(FlowSecretsSamples.sha256(sums) == "cfb7ace5dcf9460d744d416ec64181bc7f3d94e2046e8578081dc1a90e8ea307")
        let rows = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        var listed: Set<String> = ["SHA256SUMS"]
        for row in rows {
            let fields = row.split(separator: " ")
            try #require(fields.count == 2)
            let name = String(fields[1])
            let inserted = listed.insert(name).inserted
            try #require(inserted, "Duplicate checksum for \(name)")
            #expect(FlowSecretsSamples.sha256(try Self.bytes(name)) == String(fields[0]), "\(name)")
        }
        #expect(rows.count == 8)
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
        #expect(Set(files) == listed)
    }

    @Test(arguments: Sample.allCases)
    func pairedListGetWatchAndAnswerPreserveTheCard(_ sample: Sample) throws {
        let recording = try Self.file(sample.rawValue)
        let features = Self.pairedFeatures
        let list = try Self.call("list_pending", method: FedOperation.consentListPending.rawValue, in: recording, features: features)
        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: recording, features: features)
        let watch = try Self.call("watch_pending", method: FedOperation.consentWatchPending.rawValue, in: recording, features: features)
        let answer = try Self.call("answer", method: FedOperation.consentAnswer.rawValue, in: recording, features: features)

        let listing = try CingulateListReply(raw: Self.json(Self.result(list)))
        #expect(listing.revision.hasSuffix(":secret-use:flow-install-entry-statements"))
        #expect(listing.continuation == nil)
        let page = try #require(listing.page)
        #expect(page.unreadable.isEmpty)
        #expect(page.records.map(\.elicitationID) == ["el_1"])

        let opened = try ElicitationRecord(wire: Self.json(Self.result(get)))
        let events = try Self.watchItems(watch, types: ["reread", "changed"])
        // The live watch treats items as notices. Check the recorded card with the same reader as get.
        let watched = try ElicitationRecord(wire: #require(events.last?["card"]))
        let outcome = try ElicitationReplyParser.answerOutcome(data: Self.result(answer))
        guard case let .settled(settled) = outcome else {
            Issue.record("Expected the recorded \(sample.choice) answer to settle: \(outcome)")
            return
        }

        let original = try Self.originalStatements()
        #expect(settled.state == "answered")
        #expect(settled.answeredChoiceID == sample.choice)
        #expect(settled.answeredAtMs == 1_700_000_000_000)
        try Self.expectCard(settled, sample: sample, original: original)
        for record in page.records + [opened, watched] {
            #expect(record.isPending)
            #expect(record.answeredChoiceID == nil)
            try Self.expectCard(record, sample: sample, original: original)
        }
    }

    private static func expectCard(_ record: ElicitationRecord, sample: Sample, original: [String: Data]) throws {
        #expect(record.elicitationID == "el_1")
        #expect(record.isFlowInstallSecrets)
        #expect(record.title == "Install crash watcher")
        #expect(record.target?.label == "crash watcher")
        #expect(record.options.map(\.id) == ["install", "decline"])
        #expect(record.expiresAtMs == sample.expiry)

        var record = record
        record.computer = cardComputer
        let body = try #require(FlowSecretsCard.summary(record, members: members), "Unreadable \(sample.rawValue) card")
        #expect(body.flow.flowID == #"crash "watcher""#)
        #expect(body.flow.installID == #"install\A"#)
        #expect(body.flow.version == 7)
        #expect(body.flow.codeHash == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        #expect(body.expiresAtMs == sample.expiry)

        let expectedIDs: [String] = switch sample {
        case .credential: [firstID]
        case .connection: [secondID]
        case .mixed: [firstID, secondID, legacyID]
        }
        let entries = try #require(record.flowSecrets?.entries)
        #expect(entries.map(\.requestID) == expectedIDs)
        for item in entries {
            let bytes = try #require(item.statementB64URL.flatMap(Base64URL.decode))
            let statement = try SecretFlowStatement(bytes: bytes)
            #expect(statement.requestID == item.requestID)
            #expect(statement.memberID == members.memberIDs[record.computer])
            #expect(statement.askingMemberID == nil)
            switch item.requestID {
            case firstID, secondID:
                let saved = item.requestID == firstID
                #expect(bytes == original[saved ? "cred" : "connect"])
                #expect(statement.requestExpiresAtMillis == entryExpiry)
                let methods = saved ? ["GET", "POST"] : ["DELETE", "GET", "POST"]
                #expect(statement.use == .apiKey(host: "api.appstoreconnect.apple.com", pathPrefix: "/v1/apps",
                    location: "authorization_bearer", methods: methods))
                if saved {
                    #expect(statement.entry == .credential(id: "tokenkey:appstoreconnect:release",
                        incarnation: "00000000000000000000000000000149", name: "crash-key"))
                } else {
                    #expect(statement.entry == .connect(connectRef: "card:crash.1", name: "crash-key", provider: "appstoreconnect"))
                }
            case legacyID: expectLegacy(statement)
            default: Issue.record("Unexpected statement request ID: \(item.requestID)")
            }
        }

        record.computer = 0
        #expect(FlowSecretsCard.summary(record, members: members) == nil)
    }

    private static func expectLegacy(_ statement: SecretFlowStatement) {
        #expect(statement.requestID == legacyID)
        #expect(statement.requestExpiresAtMillis == legacyExpiry)
        #expect(statement.entry.name == "key")
        #expect(statement.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"]))
    }

    @Test func oldReaderSeesOnlyTheLegacyCardEvenAfterPruning() throws {
        let recording = try Self.file("old-reader")
        let features = ["secret-use-approval"]
        let list = try Self.call("list_pending", method: FedOperation.consentListPending.rawValue, in: recording, features: features)
        let listing = try CingulateListReply(raw: Self.json(Self.result(list)))
        #expect(listing.revision.hasSuffix(":secret-use"))
        let page = try #require(listing.page)
        #expect(page.unreadable.isEmpty)
        #expect(page.records.map(\.elicitationID) == ["el_2"])

        let watch = try Self.call("watch_pending", method: FedOperation.consentWatchPending.rawValue, in: recording, features: features)
        let changes = try Self.watchItems(watch, types: ["changed"])
        let changedCards = try changes.map { try ElicitationRecord(wire: #require($0["card"])) }
        #expect(changedCards.map(\.elicitationID) == ["el_2"])
        for var record in page.records + changedCards {
            record.computer = Self.cardComputer
            #expect(FlowSecretsCard.summary(record, members: Self.members) != nil)
            let entries = try #require(record.flowSecrets?.entries)
            #expect(entries.map(\.requestID) == [Self.legacyID])
            let bytes = try #require(entries.first?.statementB64URL.flatMap(Base64URL.decode))
            let statement = try SecretFlowStatement(bytes: bytes)
            #expect(statement.memberID == Self.members.memberIDs[record.computer])
            Self.expectLegacy(statement)
        }

        let pruned = try Self.call("watch_after_pruning", method: FedOperation.consentWatchPending.rawValue, in: recording, features: features)
        let removals = try Self.watchItems(pruned, types: ["removed"])
        // The notice reader does not use the removed ID, but the computer must not leak the mixed card's ID.
        #expect(removals.compactMap { $0["elicitation_id"] as? String } == ["el_2"])
        #expect(removals.allSatisfy { $0["card"] == nil })

        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: recording, features: features)
        let answer = try Self.call("answer", method: FedOperation.consentAnswer.rawValue, in: recording, features: features)
        #expect((get["params"] as? [String: Any])?["elicitationId"] as? String == "el_1")
        #expect((answer["params"] as? [String: Any])?["elicitationId"] as? String == "el_1")
        try Self.expectRefusal(get, code: "elicitation_not_found")
        try Self.expectRefusal(answer, code: "elicitation_secret_use_approval_required")
    }

    private static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func json(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data)
    }

    private static func file(_ name: String) throws -> [String: Any] {
        try #require(try json(bytes("\(name).json")) as? [String: Any])
    }

    private static func call(
        _ key: String, method: String, in recording: [String: Any], features: [String]? = nil
    ) throws -> [String: Any] {
        let call = try #require(recording[key] as? [String: Any], "Missing \(key) recording")
        try #require(call["method"] as? String == method)
        if let features {
            #expect((call["params"] as? [String: Any])?["clientFeatures"] as? [String] == features)
        }
        return call
    }

    private static func reply(_ call: [String: Any]) throws -> (body: Data, method: String) {
        let wire = try #require(call["reply"] as? [String: Any])
        let method = try #require(call["method"] as? String)
        return (try JSONSerialization.data(withJSONObject: wire), method)
    }

    private static func result(_ call: [String: Any]) throws -> Data {
        let envelope = try reply(call)
        return try FedManagementClient.decodeReply(body: envelope.body, method: envelope.method)
    }

    private static func expectRefusal(_ call: [String: Any], code: String) throws {
        let envelope = try reply(call)
        do {
            _ = try FedManagementClient.decodeReply(body: envelope.body, method: envelope.method)
            Issue.record("Expected \(envelope.method) to fail with \(code)")
        } catch {
            #expect(error.managementCode == code)
        }
    }

    private static func watchItems(_ call: [String: Any], types: [String]) throws -> [[String: Any]] {
        let items = try #require(call["items"] as? [[String: Any]])
        let notices = try items.map { item in
            try JSONDecoder().decode(ConsentWatchNotice.self, from: JSONSerialization.data(withJSONObject: item))
        }
        #expect(notices.map(\.type) == types)
        #expect(notices.allSatisfy { ConsentWatchNotice.known.contains($0.type) })
        return items
    }

    private static func originalStatements() throws -> [String: Data] {
        let source = try file("secret-flow-credential-v1")
        let vectors = try #require(source["vectors"] as? [[String: String]])
        var statements: [String: Data] = [:]
        for vector in vectors {
            let name = try #require(vector["case"])
            let hex = try #require(vector["statement_jcs_hex"])
            try #require(statements[name] == nil)
            statements[name] = try SecretVectors.bytes(hex)
        }
        #expect(Set(statements.keys) == ["cred", "connect"])
        return statements
    }
}
