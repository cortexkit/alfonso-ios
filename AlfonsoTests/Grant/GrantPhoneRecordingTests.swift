import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

struct GrantPhoneRecordingTests {
    private typealias Object = [String: Any]

    private func fixture(_ set: String, _ file: String = "cases") throws -> Object {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Fixtures/\(set)/\(file).json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? Object)
    }

    private func object(_ root: Object, _ path: String...) throws -> Object {
        var value = root
        for key in path { value = try #require(value[key] as? Object, "Missing object: \(key)") }
        return value
    }

    private func bytes(_ object: Object, _ key: String) throws -> Data {
        let text = try #require(object[key] as? String)
        return try #require(Base64URL.decode(text))
    }

    /// The cards of the switch to bot permissions and to saved-key permissions,
    /// as Approvals serves them with the names of Fonsos, bots and keys.
    @Test func theSwitchCardsNameWhoGetsWhat() throws {
        let cases = try #require(fixture("bot-grants-served-v1", "named-cards")["cases"] as? [Object])
        func card(_ name: String) throws -> PermissionCard {
            let recorded = try #require(cases.first { $0["case"] as? String == name })
            let record = try ElicitationRecord(wire: object(recorded, "get", "reply", "result"))
            #expect(!record.inputsUnreadable, "\(name)")
            return try #require(record.permissionCard, "\(name)")
        }
        let bots = try card("migration")
        #expect(bots.title == "Keep what your bots can do today?" && bots.keepsExisting)
        #expect(bots.rows.map { "\($0.holder.shownName) · \($0.subject.shownName) · \($0.resource?.label ?? "")" } == [
            "Cedar · example-one-alfonso · example-org/demo", "Cedar · example-one-alfonso · example-org/site",
            "Birch · example-two-alfonso · example-org/tools",
            // This Fonso isn't in the directory, so its id stands for it.
            "agent_example_c · example-three-alfonso · example-org/docs",
        ])
        #expect(bots.rows.allSatisfy { $0.sets.map(\.label) == ["Change", "Read", "Send"] })

        let repository = try card("proposal")
        #expect(repository.title == "Allow this access?" && repository.decision == .use && repository.rows.count == 1)

        let keys = try card("secrets-switch")
        #expect(keys.permissions.count == 6 && keys.keepsExisting && keys.says.allSatisfy { $0.rows.count == 1 })
        #expect(keys.rows.last?.subject.shownName == "OpenAI (example-team)")
        var places: [String] = []
        if case let .key(rules, _) = keys.rows.last?.subject.destination { places = rules.map { $0.host + $0.pathPrefix } }
        #expect(places == ["api.openai.com/v1"])

        // In the bell's list: two requests with the same question differ.
        #expect(bots.attentionLine == "Keep what your bots can do today? 4 permissions.")
        #expect(keys.attentionLine.hasSuffix(" 6 permissions."))
        let row = try #require(repository.rows.first)
        #expect(repository.attentionLine
            == "Allow this access? Cedar · \(row.subject.shownName) · example-org/new-repo")
    }

    @Test func aRecordedSwitchKeepsItsStatementFromListToReceipt() throws {
        let cases = try fixture("grant-card-batch-v1")
        let approval = try object(cases, "approved")
        let page = try ElicitationReplyParser.page(from: object(approval, "list", "reply", "result"))
        try #require(page.records.count == 1 && page.unreadable.isEmpty)
        let pending = try ElicitationRecord(wire: object(approval, "get", "reply", "result"))
        let card = try #require(pending.permissionCard)
        try #require(card.permissions.count == 5)
        #expect(card.title == "Keep these permissions?")
        #expect(page.records[0].hasSameTerms(as: pending))
        let notices = try #require(object(approval, "watch")["items"] as? [Object])
        let updates = notices.compactMap { $0["card"] as? Object }
        try #require(updates.count == 1)
        #expect(try pending.hasSameTerms(as: ElicitationRecord(wire: updates[0])))

        for (scenario, operation, choice) in [("approved", "approve", "approve"), ("approved", "repeat", "approve"),
                                               ("declined", "answer", "decline")] {
            let result = try object(cases, scenario, operation, "reply", "result")
            guard case .settled(let receipt) = try ElicitationReplyParser.answerOutcome(from: result) else {
                Issue.record("Expected a settled \(operation) receipt")
                continue
            }
            #expect(pending.id == receipt.id && pending.permissionCard == receipt.permissionCard)
            #expect(receipt.answeredChoiceID == choice && !receipt.isPending)
        }
    }

    @Test func pairedSecretUseMatchesTheFleetEnvelope() throws {
        let set = "secret-use-envelope-v1"
        let filing = try object(fixture(set, "filing"), "params")
        let filed = try statement(object(filing, "secret_use"))
        let requestID = try SecretUseStatement(bytes: filed).requestID
        #expect(filing["dedup_key"] as? String == requestID)
        let params = try object(fixture(set, "accepted-answer"), "params")
        try compareEnvelope(params, statement: filed, duration: "once")
        let card = try object(fixture(set, "accepted-answer"), "reply", "result", "elicitation")
        try checkVaultFiling(card, filed: filed, file: "accepted-answer.json")
        for file in ["requester-get", "requester-await", "requester-answers"] {
            let result = try object(fixture(set, file), "reply", "result")
            let receipt: Object
            if file == "requester-answers" {
                let records = try #require(result["records"] as? [Object])
                try #require(records.count == 1, "\(file)")
                receipt = records[0]
            } else {
                receipt = result
            }
            #expect(receipt["requester_label"] as? String == "reserved:claustrum", "\(file)")
            #expect(receipt["dedup_key"] as? String == requestID, "\(file)")
            try checkRequesterAnswer(receipt, against: params, file: file)
        }
        for (version, duration) in [("v4", "session"), ("local-v2", "once"),
                                    ("v4-flat-host", "session"), ("v4-flat-prefix", "once"), ("v4-flat-login", "once")] {
            try checkPinnedFleetAnswer(version, duration: duration, expectedLabel: "Cedar")
        }
    }

    @Test
    func pairedSSHUseMatchesTheFleetEnvelope() throws {
        try checkPinnedFleetAnswer("local-v2-ssh", duration: "once", expectedLabel: "Cedar")
    }

    private func checkPinnedFleetAnswer(_ version: String, duration: String, expectedLabel: String) throws {
        let fleet = "secret-use-fleet-statements-v1"
        let filedParams = try object(fixture(fleet, version + "-filing"), "params")
        let filed = try statement(object(filedParams, "secret_use"))
        let requestID = try SecretUseStatement(bytes: filed).requestID
        #expect(filedParams["dedup_key"] as? String == requestID, "\(version)")
        let pending = try object(fixture(fleet, version + "-get"), "reply", "result")
        try checkVaultFiling(pending, filed: filed, file: version + "-get.json", expectedLabel: expectedLabel)
        let params = try object(fixture(fleet, version + "-answer"), "params")
        try compareEnvelope(params, statement: filed, duration: duration)
        let receipt = try object(fixture(fleet, version + "-requester-get"), "reply", "result")
        #expect(receipt["requester_label"] as? String == "reserved:claustrum", "\(version)")
        #expect(receipt["dedup_key"] as? String == requestID, "\(version)")
        try checkRequesterAnswer(receipt, against: params, file: version + "-requester-get")
    }

    @Test func fleetEnvelopeRefusalsAreReadByCode() throws {
        let corpus = try fixture("secret-use-envelope-v1", "fleet-answer-refusals")
        let filing = try object(corpus, "filing")
        let filed = try statement(object(filing, "secret_use"))
        #expect(filing["dedup_key"] as? String == (try SecretUseStatement(bytes: filed)).requestID)
        let cases = try #require(corpus["cases"] as? [Object])
        #expect(cases.count == 6)
        for example in cases {
            let name = try #require(example["case"] as? String)
            let reply = try JSONSerialization.data(withJSONObject: object(example, "answer", "reply"))
            let error = #expect(throws: (any Error).self, "\(name)") {
                _ = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentAnswer.rawValue)
            }
            #expect(error?.managementCode == "elicitation_invalid_answer", "\(name)")
        }
    }

    @Test(arguments: ["secret-use-fleet-statements-v1", "secret-use-envelope-v1"])
    func everySecretUseRecordingDecodesAtItsReplyBoundary(_ set: String) throws {
        let fixtures = SecretFleetStatementSamples.folder.deletingLastPathComponent()
        let dir = fixtures.appendingPathComponent(set)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        let json = files.filter { $0.hasSuffix(".json") }
        #expect(json.count == (set == "secret-use-fleet-statements-v1" ? 75 : 14))
        for file in json {
            let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(file)))
            try replaySecretUseCalls(try #require(raw as? Object), file: file)
        }
    }

    private func replaySecretUseCalls(_ sample: Object, file: String) throws {
        if let cases = sample["cases"] as? [Object] {
            try #require(!cases.isEmpty, "\(file)")
            for entry in cases { try replaySecretUseCalls(entry, file: file) }
            return
        }
        let call = sample["answer"] as? Object ?? sample["request"] as? Object ?? sample
        let method = try #require(call["method"] as? String, "\(file)")
        let reply = try object(call, "reply")
        let data = try JSONSerialization.data(withJSONObject: reply)
        if let error = reply["error"] as? Object {
            let code = try #require(error["code"] as? String, "\(file)")
            let failure = #expect(throws: (any Error).self, "\(file)") {
                _ = try FedManagementClient.decodeReply(body: data, method: method)
            }
            #expect(failure?.managementCode == code, "\(file)")
            return
        }
        let bytes = try FedManagementClient.decodeReply(body: data, method: method)
        let result = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object, "\(file)")
        switch method {
        case "consent.get" where result["secretUse"] != nil:
            let record = try ElicitationRecord(wire: result)
            #expect(record.isSecretUse, "\(file)")
        case "consent.list_pending":
            let expected = try #require(result["records"] as? [Object], "\(file)")
            let page = try ElicitationReplyParser.page(from: result)
            #expect(page.unreadable.isEmpty, "\(file)")
            #expect(page.records.map(\.elicitationID) == expected.compactMap { $0["elicitationId"] as? String }, "\(file)")
        case "consent.answer":
            guard case let .settled(record) = try ElicitationReplyParser.answerOutcome(from: result) else {
                Issue.record("\(file): the recorded answer did not settle")
                return
            }
            #expect(record.isSecretUse && !record.isPending, "\(file)")
        default:
            // Filing acknowledgments and requester receipts aren't phone cards.
            #expect(!result.isEmpty, "\(file)")
        }
    }

    private func checkVaultFiling(_ card: Object, filed: Data, file: String, expectedLabel: String = "Cedar") throws {
        let filedStatement = try SecretUseStatement(bytes: filed)
        let record = try ElicitationRecord(wire: card)
        #expect(try SecretFleetStatementSamples.servedStatement(record) == filed, "\(file)")
        #expect(card["requesterLabel"] as? String == "reserved:claustrum", "\(file)")
        #expect(card["dedupKey"] as? String == filedStatement.requestID, "\(file)")
        #expect(record.subject.agentID == filedStatement.agentID, "\(file)")
        #expect(record.subject.label == expectedLabel, "\(file)")
    }

    private func checkRequesterAnswer(_ receipt: Object, against params: Object, file: String) throws {
        for key in ["signature_b64url", "envelope_b64url"] {
            #expect(try bytes(receipt, "secret_use_" + key) == bytes(params, key), "\(file)")
        }
    }

    private func statement(_ use: Object) throws -> Data {
        let items = try #require(use["items"] as? [Object])
        try #require(items.count == 1)
        return try bytes(items[0], "statement_b64url")
    }

    // Verify the exact bytes the phone prepares. The envelope recordings do
    // not prove that the vault accepts a signature or applies a permission.
    private func compareEnvelope(_ params: Object, statement: Data, duration: String) throws {
        let request = try #require(JSONSerialization.jsonObject(with: statement) as? Object)
        let id = try #require(request["request_id"] as? String)
        let expiry = try #require(request["request_expires_at_ms"] as? Int64)
        let raw = try bytes(params, "envelope_b64url")
        let fields = try #require(JSONSerialization.jsonObject(with: raw) as? Object)
        let fingerprint = try #require(fields["device_fingerprint"] as? String)
        #expect(Hex.data(fingerprint, length: 64) != nil)
        let issued = try #require(fields["issued_at_ms"] as? Int64)
        let choice = try #require(SecretModule.Duration(rawValue: duration))
        let deadline = SecretEnvelopeTimes.grantExpiry(for: choice, issuedAtMillis: issued, requestExpiresAtMillis: expiry)
        let item = SecretEnvelope.Item(requestID: id, statementSHA256: Hex.lowercase(Data(SHA256.hash(data: statement))))
        let envelope = SecretEnvelope(decision: .allow, duration: choice, grantExpiresAtMillis: deadline,
                                      issuedAtMillis: issued, deviceFingerprint: fingerprint, items: [item])
        #expect(try envelope.canonicalBytes() == raw)
    }
}
