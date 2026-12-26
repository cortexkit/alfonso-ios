import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum VaultAccessSamples {
    static let vaultFolder = "vault-access-approval-vectors-v1"
    static let cingulateFolder = "vault-access-cards-served-v1"
    static let now = Date(timeIntervalSince1970: 4_000_000_000)
    static let member = "fed-computer:5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"
    static let fingerprint = "11111111111111111111111111111111"
    static let reason = "Test vault approval signature"

    static func sample(_ file: String, folder: String = cingulateFolder) throws -> [String: Any] {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent(folder).appendingPathComponent(file + ".json"))
        return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    static func cases() throws -> [[String: Any]] {
        try #require(sample("cases", folder: vaultFolder)["cases"] as? [[String: Any]])
    }

    static func recordedCase(_ name: String) throws -> [String: Any] {
        try #require(cases().first { $0["name"] as? String == name })
    }

    static func statementForGrantCreatedBeforeApproval() throws -> VaultAccessStatement {
        let body = try #require(recordedCase("request_grant_created_before_approval")["body"] as? [String: Any])
        let result = try #require(body["result"] as? [String: Any])
        let request = try #require(result["approval_required"] as? [String: Any])
        let encoded = try #require(request["statement_b64url"] as? String)
        return try VaultAccessStatement(bytes: #require(Base64URL.decode(encoded)))
    }

    static func record(_ file: String = "grant-with-computer-get-reply", computer: Int = 0) throws -> ElicitationRecord {
        var record = try ElicitationRecord(wire: rawCard(file))
        record.computer = computer
        return record
    }

    static func rawCard(_ file: String = "grant-with-computer-get-reply") throws -> [String: Any] {
        try #require(sample(file)["result"] as? [String: Any])
    }

    static func statementObject(_ file: String) throws -> [String: Any] {
        let statement = try #require(record(file).vaultAccess)
        return try #require(JSONSerialization.jsonObject(with: statement.bytes) as? [String: Any])
    }

    static func body(_ outer: Any, method: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: outer), method: method.rawValue)
    }

    static func bodyText(_ file: String, method: FedOperation = .consentAnswer) throws -> String {
        String(decoding: try body(sample(file), method: method), as: UTF8.self)
    }

    static func approvalText(_ name: String = "approve_phone_allow") throws -> String {
        let entry = try recordedCase(name)
        return String(decoding: try body(#require(entry["body"]), method: .accessApprove), as: UTF8.self)
    }

    static func client(member: String? = VaultAccessSamples.member, key: String = "vault-test-computer") -> ManifestCardTestClient {
        let fixtures = ["grant-with-computer", "grant-without-computer", "grant-unusual-strings", "enroll-zero-grants", "enroll-four-grants"]
        var records: [String: String] = [:]
        for fixture in fixtures {
            let file = fixture + "-get-reply"
            if let raw = try? rawCard(file), let id = raw["elicitationId"] as? String,
               let body = try? bodyText(file, method: .consentGet) { records[id] = body }
        }
        let home = member == Self.member ? #"{"home":true,"home_member_id":null}"#
            : #"{"home":false,"home_member_id":"\#(Self.member)"}"#
        return ManifestCardTestClient(SecretFakeVault(computerID: key, memberID: member,
            standingReplies: [FedOperation.secretHome.rawValue: .body(home)], consentCards: records))
    }

    @MainActor static func store(_ clients: [ManifestCardTestClient], maker: SoftwareApprovalKeyMaker = .init(),
                                clock: @escaping @Sendable () -> Date = { now }) -> ElicitationStore {
        let keyStore = SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker)
        let journal = ManifestBindingJournal(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return ElicitationStore(clients: clients, now: clock, makeSecretSession: { client in
            SecretVaultSession(client: client, keyStore: keyStore, deviceFingerprint: { fingerprint }, clock: clock)
        }, manifestBindingJournal: journal)
    }
}

@MainActor @Suite struct VaultAccessApprovalTests {
    private typealias F = VaultAccessSamples

    @Test func recordedEnvelopeBytesMatchAndBothProducersServeTheSameStatements() throws {
        let rows = try #require(F.sample("cases", folder: F.vaultFolder)["statements"] as? [[String: Any]])
        let list = try ElicitationReplyParser.page(from: #require(F.sample("phone-list-reply")["result"]))
        #expect(rows.count == 5)
        #expect(list.records.count == 5)
        #expect(list.unreadable.isEmpty)
        for row in rows {
            let envelope = Data(try #require(row["envelope_utf8"] as? String).utf8)
            let envelopeFields = try #require(JSONSerialization.jsonObject(with: envelope) as? [String: Any])
            let encodedStatement = try #require(row["statement_b64url"] as? String)
            let statementBytes = try #require(Base64URL.decode(encodedStatement))
            let name = try #require(row["name"] as? String).replacingOccurrences(of: "_", with: "-")
            let record = try F.record(name + "-get-reply")
            let statement = try #require(record.vaultAccess)
            #expect(record.isVaultAccess)
            #expect(list.records.contains(record))
            #expect(statement.bytes == statementBytes)
            #expect(statement.bytes == Data(try #require(row["statement_utf8"] as? String).utf8))
            #expect(statement.statementSHA256 == row["statement_sha256"] as? String)
            #expect(try VaultAccessApproval.envelope(for: statement,
                fingerprint: #require(envelopeFields["device_fingerprint"] as? String),
                issuedAtMillis: #require(envelopeFields["issued_at_ms"] as? Int64)) == envelope)
        }
        let unusual = try #require(F.record("grant-unusual-strings-get-reply").vaultAccess)
        #expect(unusual.principal == "reserved:módulo.ñ/β:1 (test)")
        #expect(unusual.grants.first?.selector == "apikey:café-☕/über.prod")
        #expect(try F.record("enroll-zero-grants-get-reply").vaultAccess?.grants == [])
        #expect(try F.record("enroll-four-grants-get-reply").vaultAccess?.grants.count == 4)
        #expect(try F.record("grant-without-computer-get-reply").vaultAccess?.computer == nil)
    }

    @Test func decoderOnlyStaysUnreadableAndCanOnlyBeDeclined() async throws {
        let encoded = try #require(F.sample("decoder-only", folder: F.vaultFolder)["statement_b64url"] as? String)
        var raw = try F.rawCard("enroll-four-grants-get-reply")
        raw["vaultAccess"] = ["statement_b64url": encoded]
        let record = try ElicitationRecord(wire: raw)
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        var declined = raw
        declined["state"] = "answered"
        declined["answeredChoiceId"] = "decline"
        let reply = try JSONSerialization.data(withJSONObject: ["ok": true, "elicitation": declined])
        await client.vault.script(.consentAnswer, .body(String(decoding: reply, as: UTF8.self)))
        #expect(record.isVaultAccess && record.vaultAccess == nil)
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .notAnswerable)
        await store.declineVaultAccess(record)
        let answer = try #require(await client.bodies(.consentAnswer).first)
        #expect(try JSONSerialization.jsonObject(with: answer) as? NSDictionary == [
            "choiceId": "decline", "clientFeatures": ConsentFixture.answerFeatures(["vault-access-approval"]),
            "elicitationId": record.elicitationID,
        ] as NSDictionary)
        #expect(await client.vault.calls.map(\.method) == [FedOperation.consentAnswer.rawValue])
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(maker.signatures == 0)
    }

    @Test func malformedStatementsCannotBeRepairedIntoAReadableCard() throws {
        let original = try F.statementObject("enroll-four-grants-get-reply")
        let edits: [(String, Any)] = [
            ("v", "ck-manifest-binding-statement/v1"), ("extra", true), ("computer", NSNull()),
            ("computer", "fed-computer:ABC"), ("principal", "reserved:sample-four-grants"),
            ("proposed_name", "a"), ("final_name", String(repeating: "a", count: 33)), ("final_name", "other-valid"),
            ("op_sha256", String(repeating: "X", count: 64)), ("request_id", String(repeating: "A", count: 64)),
            ("issued_at_ms", true), ("expires_at_ms", 9_007_199_254_740_992 as Int64), ("expires_at_ms", 4_000_003_600_001 as Int64),
            ("display_name", NSNull()), ("display_name", ""), ("display_name", " leading"), ("display_name", "two\u{0085}lines"),
            ("display_name", "two\u{2028}lines"), ("display_name", "bidi\u{2067}text"), ("display_name", "zero\u{200D}width"),
            ("display_name", String(repeating: "e\u{0301}", count: 21)),
        ]
        for (key, value) in edits {
            var edited = original
            edited[key] = value
            let bytes = try #require(SecretCanonicalJSON.encode(edited))
            #expect(throws: VaultAccessStatement.Invalid.self, "Invalid field: \(key)") { try VaultAccessStatement(bytes: bytes) }
        }
        var edited = original
        edited["display_name"] = String(repeating: "e\u{0301}", count: 20)
        #expect(try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(edited))).displayName?.unicodeScalars.count == 40)

        let canonical = try #require(SecretCanonicalJSON.encode(original))
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: Data([0x20]) + canonical) }
        let duplicate = Data(#"{"v":"ck-vault-access-statement/v1","#.utf8) + canonical.dropFirst()
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: duplicate) }
        var raw = try F.rawCard()
        raw["expiresAtMs"] = 4_000_003_600_001 as Int64
        #expect(try ElicitationRecord(wire: raw).vaultAccess == nil)
    }

    @Test func grantCountSelectorsOperationsAndReservedNamespacesAreChecked() throws {
        var grant = try F.statementObject("grant-with-computer-get-reply")
        func exact(_ selector: String, operation: String = "read") -> [String: String] {
            ["operation": operation, "selector": selector, "selector_kind": "exact"]
        }
        let rejected: [[[String: String]]] = [
            [], [exact("x"), exact("y")], [exact("")], [exact("secret", operation: "sign")],
            [["operation": "read", "selector": "A-long-name", "selector_kind": "category"]],
            [exact("signing:bus-leaf:\u{0301}x")], [exact("kem:secret-deposit:x")], [exact("opaque:github-app-webhook:id")],
        ]
        for grants in rejected {
            grant["grants"] = grants
            let bytes = try #require(SecretCanonicalJSON.encode(grant))
            #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: bytes) }
        }
        var enroll = try F.statementObject("enroll-four-grants-get-reply")
        enroll["grants"] = Array(repeating: exact("credential"), count: 5)
        let five = try #require(SecretCanonicalJSON.encode(enroll))
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: five) }

        grant["principal"] = "reserved:callosum"
        grant["grants"] = [exact("kem:vault-transfer:arbitrary suffix")]
        #expect(try VaultAccessStatement(bytes: #require(SecretCanonicalJSON.encode(grant))).grants.count == 1)
        grant["principal"] = "reserved:callosum|other"
        let invalidPrincipal = try #require(SecretCanonicalJSON.encode(grant))
        #expect(throws: VaultAccessStatement.Invalid.self) { try VaultAccessStatement(bytes: invalidPrincipal) }
    }
}

extension VaultAccessApprovalTests {
    @Test func recordedApprovalRepliesAndRefusalsFollowTheirCodes() throws {
        var records = try ["grant-with-computer", "grant-without-computer", "grant-unusual-strings", "enroll-zero-grants", "enroll-four-grants"]
            .map { try #require(F.record($0 + "-get-reply").vaultAccess) }
        records.append(try F.statementForGrantCreatedBeforeApproval())
        let refusalCodes: [String: VaultAccessRefusal] = [
            "expired": .expired, "already_decided": .alreadyDecided, "statement_changed": .statementChanged,
            "principal_not_enrolled": .principalNotEnrolled, "not_found": .notFound,
            "enrollment_name_in_use": .enrollmentNameInUse, "enrollment_name_has_grants": .enrollmentNameHasGrants,
            "phone_not_attested": .phoneNotAttested, "phone_not_registered": .phoneNotRegistered,
            "pairing_unavailable": .pairingUnavailable, "secret_home_elsewhere": .secretHomeElsewhere,
            "remote_setup_incomplete": .remoteSetupIncomplete, "approval_invalid": .approvalInvalid,
            "store_error": .storeError, "invalid_params": .invalidParams,
        ]
        for (code, refusal) in refusalCodes { #expect(VaultAccessRefusal(code: code) == refusal) }
        var approvals = 0
        var refusals = Set<String>()
        for row in try F.cases() where row["method"] as? String == FedOperation.accessApprove.rawValue {
            let outer = try #require(row["body"] as? [String: Any])
            if row["frame"] as? String == "error" {
                #expect(throws: ManagementCallError.self) { try F.body(outer, method: .accessApprove) }
                #expect(outer["code"] as? String == "invalid_params")
                continue
            }
            let body = try F.body(outer, method: .accessApprove)
            let result = try #require(outer["result"] as? [String: Any])
            if let error = result["error"] as? [String: Any] {
                let code = try #require(error["code"] as? String)
                refusals.insert(code)
                #expect(VaultAccessVaultReply(body: body, statement: records[0]) == .refused(try #require(refusalCodes[code])))
            } else {
                let statement = try #require(records.first { $0.requestID == result["request_id"] as? String })
                #expect(VaultAccessVaultReply(body: body, statement: statement) == .approved)
                approvals += 1
            }
        }
        #expect(approvals == 9)
        #expect(refusals == Set(refusalCodes.keys).subtracting(["store_error", "invalid_params"]))
        #expect(VaultAccessVaultReply(body: Data(#"{"error":{"code":"new_code","class":"transient","message":"expired"}}"#.utf8),
                                     statement: records[0]) == .refused(.unknown("new_code")))
    }

    @Test func recordedGrantAlreadyPresentIsStillAnApprovedDecision() throws {
        let statement = try F.statementForGrantCreatedBeforeApproval()
        let approval = try F.recordedCase("approve_grant_already_granted_at_apply")
        let body = try #require(approval["body"] as? [String: Any])
        let decision = try #require(body["result"] as? [String: Any])
        #expect(decision["result"] as? [String: Bool] == ["grant_created": false, "already_granted": true])
        func reply(replacing changes: [String: Any] = [:]) throws -> VaultAccessVaultReply {
            let body = try F.body(["result": decision.merging(changes) { _, changed in changed }], method: .accessApprove)
            return VaultAccessVaultReply(body: body, statement: statement)
        }
        #expect(try reply() == .approved)
        #expect(try reply(replacing: ["state": "expired"]) == .unknown)
        #expect(try reply(replacing: ["request_id": String(repeating: "0", count: 64)]) == .unknown)
        #expect(try reply(replacing: ["result": ["grant_created": 1]]) == .unknown)
    }

    @Test(arguments: [false, true])
    func servingComputerReceivesTwoFieldSignedRequestBeforePhoneAllow(otherDeclinesLookup: Bool) async throws {
        let record = try F.record(computer: 1)
        let other = F.client(member: SecretFakeVault.memberID, key: "other-computer")
        if otherDeclinesLookup { await other.vault.always(.secretHome, .refusal("not_found", "permanent")) }
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([other, client], maker: maker)
        await client.vault.script(.accessApprove, .body(try F.approvalText()))
        await client.vault.script(.consentAnswer, .body(try F.bodyText("answer-phone-allow-reply")))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .approved)
        #expect(await other.vault.calls.map(\.method) == [FedOperation.secretHome.rawValue])
        #expect(await client.vault.calls.map(\.method).suffix(2) == [FedOperation.accessApprove.rawValue, FedOperation.consentAnswer.rawValue])
        #expect(maker.signatures == 1)
        let sent = try #require(await client.vault.calls(.accessApprove).first?.params)
        let envelope = try #require(sent["envelope_b64url"])
        let signature = try #require(sent["signature_b64url"])
        let wire = try FedManagementClient.wireParams(sent, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient",
                                                      method: FedOperation.accessApprove.rawValue)
        #expect(try wire == FedJSONObject.snapshot(["envelope_b64url": envelope, "signature_b64url": signature]))
        #expect(FedManagementClient.moduleSource(for: FedOperation.accessApprove.rawValue).moduleID == "claustrum")
        let vector = try #require(F.cases().first { $0["name"] as? String == "approve_phone_allow" })
        let vectorParams = try #require(vector["params"] as? [String: String])
        #expect(envelope == vectorParams["envelope_b64url"])
        #expect(try SecretSignature.isValid(#require(Base64URL.decode(signature)), for: #require(Base64URL.decode(envelope)),
                                           publicKey: SecretSoftwareSigner(seed: maker.seed).publicKeyX963()))
        let answer = try #require(await client.bodies(.consentAnswer).first)
        let expected = try #require(F.sample("answer-phone-allow-request")["params"] as? [String: Any])
        #expect(try JSONSerialization.jsonObject(with: answer) as? NSDictionary == ConsentFixture.answerParams(expected) as NSDictionary)
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    @Test func mismatchNeverSignsAndDeclineOnlySendsTheRecordedConsentFields() async throws {
        let record = try F.record("enroll-zero-grants-get-reply")
        let wrong = F.client(member: SecretFakeVault.memberID)
        let correct = F.client(key: "other-computer")
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([wrong, correct], maker: maker)
        await wrong.vault.script(.consentAnswer, .body(try F.bodyText("answer-desktop-decline-reply")))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .unprovenHome)
        await store.declineVaultAccess(record)
        #expect(maker.signatures == 0)
        #expect(await correct.vault.calls.isEmpty)
        #expect(await wrong.vault.calls.map(\.method) == [FedOperation.consentAnswer.rawValue])
        let sent = try #require(await wrong.bodies(.consentAnswer).first)
        let expected = try #require(F.sample("answer-desktop-decline-request")["params"] as? [String: Any])
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == ConsentFixture.answerParams(expected) as NSDictionary)
    }

    @Test func vaultRefusalAndTransportInvalidParamsNeverAnswerTheCard() async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        await client.vault.script(.accessApprove, .refusal("statement_changed", "permanent"), .errorFrame("invalid_params"))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .refused(.statementChanged))
        #expect(await F.store([client]).approveVaultAccess(record, reason: F.reason) == .refused(.invalidParams))
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test func checkAgainResendsOnlyTheOriginalPairAndAPairingFailureDoesNotSettle() async throws {
        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        await client.vault.script(.accessApprove, .lost, .refusal("pairing_unavailable", "transient"), .body(try F.approvalText()))
        await client.vault.script(.consentAnswer, .body(try F.bodyText("answer-phone-allow-reply")))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        #expect(await client.bodies(.accessApprove).count == 1)
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .notAnswerable)
        #expect(await store.checkVaultAccess(record) == .couldNotConfirm(.pairingUnavailable))
        #expect(await client.bodies(.consentAnswer).isEmpty)
        #expect(await store.checkVaultAccess(record) == .approved)
        let bodies = await client.bodies(.accessApprove)
        #expect(bodies.count == 3 && Set(bodies).count == 1)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.consentAnswer).count == 1)
    }

    @Test(arguments: [false, true]) func checkAgainCanConfirmAfterWithdrawalOrExpiry(withdrawn: Bool) async throws {
        let record = try F.record()
        let client = F.client()
        let clock = ReadTestClock()
        clock.advance(F.now.timeIntervalSince1970 - clock.now().timeIntervalSince1970)
        let store = F.store([client], clock: clock.now)
        await client.vault.script(.accessApprove, .lost, .body(try F.approvalText()))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        if withdrawn { store.apply(page: ElicitationListPage(records: [], unreadable: [])) }
        else { clock.advance(3_601) }
        #expect(await store.checkVaultAccess(record) == .approved)
        let bodies = await client.bodies(.accessApprove)
        #expect(bodies.count == 2 && bodies.first == bodies.last)
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test func checkAgainAfterTheSigningWindowAcceptsTheRecordedPhoneReplay() async throws {
        let name = "approve_phone_identical_resend_after_window"
        let replay = try F.recordedCase(name)
        let replayedAt = try #require(replay["at_ms"] as? Int64)
        let params = try #require(replay["params"] as? [String: String])
        let envelope = try #require(params["envelope_b64url"])
        let envelopeBytes = try #require(Base64URL.decode(envelope))
        let fields = try #require(JSONSerialization.jsonObject(with: envelopeBytes) as? [String: Any])
        let issuedAt = try #require(fields["issued_at_ms"] as? Int64)
        #expect(replayedAt - issuedAt == 600_000)

        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let clock = ReadTestClock()
        clock.advance(Double(issuedAt) / 1_000 - clock.now().timeIntervalSince1970)
        let store = F.store([client], maker: maker, clock: clock.now)
        await client.vault.script(.accessApprove, .lost, .body(try F.approvalText(name)))
        await client.vault.script(.consentAnswer, .body(try F.bodyText("answer-phone-allow-reply")))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        #expect(await client.bodies(.accessApprove).count == 1)
        #expect(await client.bodies(.consentAnswer).isEmpty)

        clock.advance(Double(replayedAt - issuedAt) / 1_000)
        #expect(await store.checkVaultAccess(record) == .approved)
        let calls = await client.vault.calls(.accessApprove)
        #expect(calls.count == 2 && calls.first?.params == calls.last?.params)
        #expect(calls.last?.params["envelope_b64url"] == envelope)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.consentAnswer).count == 1)
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    @Test func onlyDeviceListsExposeVaultAccessAndGenericTapsCannotAnswerIt() async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        await client.vault.script(.consentListPending, .body(try F.bodyText("phone-list-reply", method: .consentListPending)))
        await client.vault.script(.consentGet, .body(try F.bodyText("grant-with-computer-get-reply", method: .consentGet)))
        let page = try #require(try await client.pendingConsents().page)
        #if targetEnvironment(simulator)
        #expect(page.records.isEmpty)
        #else
        #expect(page.records.count == 5 && page.records.allSatisfy(\.isVaultAccess))
        #endif
        #expect(try await client.elicitation(id: record.elicitationID) == record)
        let malformed = try CingulateListReply(raw: ["revision": "fake", "records": [["kind": "vault_access"]]])
        #if targetEnvironment(simulator)
        #expect(malformed.page?.unreadable.isEmpty == true)
        #else
        #expect(malformed.page?.unreadable.count == 1)
        #endif
        let choice = try #require(record.option(id: "allow"))
        await store.tap(choice, on: record)
        await store.tap(choice, on: record)
        let lists = await client.bodies(.consentListPending)
        let gets = await client.bodies(.consentGet)
        for body in lists + gets {
            let sent = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(sent["clientFeatures"] as? [String] == CingulateClientFeatures.declared)
        }
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test func aSimulatorDoesNotAdvertiseOrListVaultApprovals() async throws {
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains(VaultAccessCard.feature))
        let client = F.client()
        await client.vault.script(.consentListPending, .body(try F.bodyText("phone-list-reply", method: .consentListPending)))
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.records.isEmpty && page.unreadable.isEmpty)
        #else
        #expect(CingulateClientFeatures.declared.contains(VaultAccessCard.feature))
        #endif
    }

    @Test func enrollmentSuccessDoesNotDependOnTheOpaqueEnrollmentID() throws {
        let statement = try #require(F.record("enroll-four-grants-get-reply").vaultAccess)
        let approved: [String: Any] = ["state": "approved", "request_id": statement.requestID,
            "result": ["enrollment_id": "opaque-enrollment-id", "name": "sample-four-grants", "display_name": "Four Grants Plugin"]]
        #expect(VaultAccessVaultReply(body: try JSONSerialization.data(withJSONObject: approved), statement: statement) == .approved)
    }

    @Test func checkAgainReadsANonSendWithoutReplayingThePair() async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        await client.vault.setTracksEffects(true)
        await client.vault.script(.accessApprove, .lost)
        await client.vault.settle("fedeffect1:1:test", .notSent)
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        #expect(await store.checkVaultAccess(record) == .notSent)
        #expect(await client.vault.settledLookups == ["fedeffect1:1:test"])
        #expect(await client.bodies(.accessApprove).count == 1)
    }

    @Test(arguments: ["approval_invalid", "invalid_principal"])
    func anIdenticalReplayCanSettleAnUnknownApproval(code: String) async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        await client.vault.script(.accessApprove, .lost, .refusal(code, "permanent"))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        let expected: VaultAccessOutcome = code == "approval_invalid" ? .notSent : .refused(.invalidPrincipal)
        #expect(await store.checkVaultAccess(record) == expected)
        let bodies = await client.bodies(.accessApprove)
        #expect(bodies.count == 2 && bodies.first == bodies.last)
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test func checkingAnUnregisteredReplayRegistersAgainAndKeepsTheSameSignature() async throws {
        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        await client.vault.script(.accessApprove, .lost, .refusal("phone_not_registered", "permanent"), .body(try F.approvalText()))
        await client.vault.script(.consentAnswer, .body(try F.bodyText("answer-phone-allow-reply")))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        #expect(await store.checkVaultAccess(record) == .approved)
        #expect(await client.bodies(.secretPhoneKeysRegister).count == 2)
        let bodies = await client.bodies(.accessApprove)
        #expect(bodies.count == 3 && Set(bodies).count == 1 && maker.signatures == 1)
    }

    @Test func aFinalVaultRefusalPreventsAnotherApprovalAfterReopen() async throws {
        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        await client.vault.script(.accessApprove, .refusal("statement_changed", "permanent"), .body(try F.approvalText()))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .refused(.statementChanged))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .notAnswerable)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test func aNewRoundStaysBlockedUntilTheOlderEffectIsResolved() async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        await client.vault.setTracksEffects(true)
        await client.vault.script(.accessApprove, .lost)
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .couldNotConfirm())
        var fields = try F.statementObject("grant-with-computer-get-reply")
        fields["request_id"] = String(repeating: "3", count: 64)
        var raw = try F.rawCard()
        raw["round"] = record.round + 1
        raw["vaultAccess"] = ["statement_b64url": Base64URL.encode(try #require(SecretCanonicalJSON.encode(fields)))]
        let next = try ElicitationRecord(wire: raw)
        store.apply(page: ElicitationListPage(records: [next], unreadable: []))
        guard case .blocked? = store.vaultAccessAttemptPhase(for: next) else { Issue.record("The older effect did not block the new round"); return }
        await store.declineVaultAccess(next)
        #expect(await client.bodies(.consentAnswer).isEmpty)
        await client.vault.settle("fedeffect1:1:test", .notSent)
        await store.resolveVaultAccess(next)
        guard case nil = store.vaultAccessAttemptPhase(for: next) else { Issue.record("A proved non-send should unblock the new round"); return }
        #expect(await client.bodies(.accessApprove).count == 1)
    }

    @Test func aRenewedWaitDoesNotRollBackOrInvalidateAVaultReview() async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        var wire = try F.rawCard()
        wire["blockUntilMs"] = Int64(F.now.timeIntervalSince1970 * 1_000) + 60_000
        let latest = try ElicitationRecord(wire: wire)
        store.apply(page: .init(records: [latest], unreadable: []))
        let gate = SecretTestGate()
        await client.vault.hold(.consentGet, on: gate)
        await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: wire), as: UTF8.self)))
        await client.vault.script(.accessApprove, .body(try F.approvalText()))
        await client.vault.script(.consentAnswer, .body(try F.bodyText("answer-phone-allow-reply")))
        let result = Task { await store.approveVaultAccess(record, reason: F.reason) }
        #expect(await WatchTestSupport.eventually { await client.vault.calls(.consentGet).count == 1 })
        #expect(store.records[record.id] == latest && store.pending == [latest])
        await gate.release()
        #expect(await result.value == .approved)
        #expect(await client.bodies(.accessApprove).count == 1)
        #expect(await client.bodies(.consentAnswer).count == 1)
    }

    @Test func afterSigningTheServingComputerMustStillShowTheReviewedCard() async throws {
        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        var closed = try F.rawCard()
        closed["state"] = "withdrawn"
        await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: closed), as: UTF8.self)))
        await client.vault.script(.accessApprove, .body(try F.approvalText()))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .notAnswerable)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.consentGet).count == 1)
        #expect(await client.bodies(.accessApprove).isEmpty)
    }

    @Test func anOldNewSignatureIsNotSent() async throws {
        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let clock = ReadTestClock()
        clock.advance(F.now.timeIntervalSince1970 - clock.now().timeIntervalSince1970)
        maker.onSignature = { clock.advance(111) }
        let store = F.store([client], maker: maker, clock: clock.now)
        await client.vault.script(.accessApprove, .body(try F.approvalText()))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .notSent)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.accessApprove).isEmpty)
    }

    @Test func aStatementWithoutAMemberStillNeedsAProvenVaultHome() async throws {
        let record = try F.record("grant-without-computer-get-reply")
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        await client.vault.script(.secretHome, .lost)
        await client.vault.script(.accessApprove, .body("{}"))
        _ = await store.approveVaultAccess(record, reason: F.reason)
        #expect(maker.signatures == 0)
        #expect(await client.bodies(.secretHome).count == 1)
        #expect(await client.bodies(.accessApprove).isEmpty)
    }

    @Test func aLostDeclineDoesNotSettleAReplacementStatementWithTheSameChoice() async throws {
        let record = try F.record()
        let client = F.client()
        let store = F.store([client])
        var fields = try F.statementObject("grant-with-computer-get-reply")
        fields["grants"] = [["selector_kind": "exact", "operation": "read", "selector": "apikey:another"]]
        var replaced = try F.rawCard()
        replaced["state"] = "answered"
        replaced["answeredChoiceId"] = "decline"
        replaced["vaultAccess"] = ["statement_b64url": Base64URL.encode(try #require(SecretCanonicalJSON.encode(fields)))]
        await client.vault.setTracksEffects(true)
        await client.vault.script(.consentAnswer, .lost)
        await client.vault.settle("fedeffect1:1:test", .indeterminate)
        await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: replaced), as: UTF8.self)))
        await store.declineVaultAccess(record)
        #expect(store.localState(id: record.id) == .settling)
        #expect(store.failure?.cardKey == record.id)
    }
}

extension VaultAccessApprovalTests {
    /// After signing, the card is read again before the approval is sent.
    /// Changed terms replace the reviewed copy, so its choices can't be sent;
    /// a card the computer no longer has is closed; a read that gets no
    /// answer sends nothing but leaves the card open as it was reviewed.
    @Test(arguments: ["changed", "notFound", "noAnswer"])
    func theReadAfterSigningAppliesWhatTheComputerServes(_ read: String) async throws {
        let record = try F.record()
        let client = F.client()
        let maker = SoftwareApprovalKeyMaker()
        let store = F.store([client], maker: maker)
        var fields = try F.statementObject("grant-with-computer-get-reply")
        fields["grants"] = [["selector_kind": "exact", "operation": "read", "selector": "apikey:another"]]
        var changed = try F.rawCard()
        changed["vaultAccess"] = ["statement_b64url": Base64URL.encode(try #require(SecretCanonicalJSON.encode(fields)))]
        switch read {
        case "changed":
            await client.vault.script(.consentGet, .body(String(decoding: try JSONSerialization.data(withJSONObject: changed), as: UTF8.self)))
        case "notFound":
            await client.vault.script(.consentGet, .errorFrame("elicitation_not_found"))
        default:
            await client.vault.script(.consentGet, .lost)
        }
        await client.vault.script(.accessApprove, .body(try F.approvalText()))
        #expect(await store.approveVaultAccess(record, reason: F.reason) == .notAnswerable)
        #expect(maker.signatures == 1)
        #expect(await client.bodies(.consentGet).count == 1)
        #expect(await client.bodies(.accessApprove).isEmpty)
        #expect(await client.bodies(.consentAnswer).isEmpty)
        switch read {
        case "changed":
            let current = try #require(store.records[record.id])
            #expect(current.isPending)
            #expect(current != record)
            #expect(!store.canAnswer(record))
        case "notFound":
            #expect(store.localState(id: record.id) == .gone)
            #expect(!store.pending.contains { $0.id == record.id })
            #expect(!store.canAnswer(record))
        default:
            #expect(store.localState(id: record.id) == .none)
            #expect(store.records[record.id] == record)
            #expect(store.canAnswer(record))
        }
    }
}
