import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's `phone-synced-change-v1.1` samples, copied byte for byte from
/// Claustrum's tag of that name into `Fixtures/phone-synced-change-v1`.
///
/// Each case runs on one vault, the desk, which has switched to fleet
/// permissions and syncs `team-key` with the laptop and the studio. A case is
/// a list of phone-route steps in the order they ran: `secret.list` first,
/// then the two `secret.delete` calls (the statement request and the signed
/// answer), and whatever came after. Every reply is the route's `result`
/// body.
enum SyncedChangeSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-synced-change-v1")
    /// The SHA-256 of `SHA256SUMS` itself, which lists `cases.json`.
    static let sumsSHA256 = "eb2ebada9ff53ff2d27ada2ff5fd1f069ddd849a63247fece1b02ca203feae2b"

    static let caseNames = [
        "delete_granted", "delete_granted_identical_copies", "delete_refused_stale_set",
        "delete_refused_statement_outdated", "delete_refused_two_versions",
    ]

    /// The desk's member id, which every statement names.
    static let desk = "fed-computer:de5c0000000000000000000000000001"
    /// The phone's fingerprint as the rig registered it, which every envelope
    /// names.
    static let phoneFingerprint = "9407e000000000000000000000000004"
    /// The sync items the laptop and the studio publish `team-key` under.
    static let laptopItem = "1a970000000000000000000000000011"
    static let studioItem = "57d10000000000000000000000000011"
    /// The moment every recorded envelope was issued (`issued_at_ms`).
    static let issuedAt = Date(timeIntervalSince1970: 1_766_000_000)
    /// The rig's test-only phone key: P-256 with every private key byte 0x1f.
    static let phoneSeed = Data(repeating: 0x1f, count: 32)

    /// One recorded phone-route step.
    struct Step {
        let method: String
        let params: [String: Any]
        let result: [String: Any]

        /// The `result` body, as the transport hands it to the phone.
        func text() throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
        }

        /// The params as the fake vault records them: every value a string.
        func stringParams() throws -> [String: String] {
            var out: [String: String] = [:]
            for (key, value) in params {
                out[key] = try #require(value as? String, "\(method): param \(key) isn't a string")
            }
            return out
        }
    }

    static func steps(_ name: String) throws -> [Step] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try #require(root["cases"] as? [String: Any])
        let named = try #require(cases[name] as? [String: Any], "\(name): no such case")
        let rows = try #require(named["steps"] as? [[String: Any]], "\(name): no steps")
        return try rows.map { row in
            #expect(row["vault"] as? String == "desk", "\(name)")
            #expect(row["route"] as? String == "phone", "\(name)")
            let request = try #require(row["request"] as? [String: Any])
            let reply = try #require(row["reply"] as? [String: Any])
            return Step(method: try #require(request["method"] as? String),
                        params: try #require(request["params"] as? [String: Any]),
                        result: try #require(reply["result"] as? [String: Any]))
        }
    }

    /// The statement bytes a statement step's reply carries.
    static func statement(_ step: Step) throws -> Data {
        let text = try #require(step.result["statement_b64url"] as? String, "\(step.method): no statement")
        return try #require(Base64URL.decode(text))
    }

    /// What one recorded statement says.
    struct Statement: Equatable {
        let requestID: String
        let incarnation: String
        /// Nil for a `v1` statement.
        let items: [SecretDeleteStatement.Item]?
    }

    static func item(_ id: String, _ version: Int64) -> SecretDeleteStatement.Item {
        SecretDeleteStatement.Item(itemID: id, version: version)
    }

    /// The statement each case's first `secret.delete` issued, and the one a
    /// later request issued when the case recorded one. Nil when the request
    /// was refused.
    static func statements(_ name: String) -> (first: Statement?, followUp: Statement?) {
        switch name {
        case "delete_granted":
            (Statement(requestID: "01KCPWTZ000000000000000002", incarnation: "00000000000000000000000000000001",
                       items: [item(laptopItem, 1)]), nil)
        case "delete_granted_identical_copies":
            (Statement(requestID: "01KCPWTZ000000000000000004", incarnation: "00000000000000000000000000000003",
                       items: [item(laptopItem, 1), item(studioItem, 1)]), nil)
        case "delete_refused_stale_set":
            (Statement(requestID: "01KCPWTZ000000000000000006", incarnation: "00000000000000000000000000000005",
                       items: [item(laptopItem, 1)]),
             Statement(requestID: "01KCPWTZ000000000000000007", incarnation: "00000000000000000000000000000008",
                       items: [item(laptopItem, 2)]))
        case "delete_refused_statement_outdated":
            (Statement(requestID: "01KCPWTZ000000000000000010", incarnation: "00000000000000000000000000000009",
                       items: nil),
             Statement(requestID: "01KCPWTZ000000000000000011", incarnation: "00000000000000000000000000000009",
                       items: [item("0000000000000000000000000000000c", 1)]))
        default:
            (nil, nil)
        }
    }

    /// The deposit keys the desk names itself with, so the session checks
    /// each statement against the desk.
    static let depositKeys =
        #"{"member_id":"fed-computer:de5c0000000000000000000000000001","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"}]}"#

    static func operation(_ method: String) throws -> FedOperation {
        try #require(FedOperation(rawValue: method), "\(method): not a phone operation")
    }
}

/// Delete statement replies built for tests whose fake vault holds a secret
/// the samples don't record.
enum SecretDeleteStatementReplies {
    /// A `ck-secret-delete-statement/v1` reply naming `name` on
    /// `SecretFakeVault.memberID`, canonical as the vault writes it.
    static func v1(
        name: String, kind: String = "agent_api_key", incarnation: String,
        requestID: String = "01HF7YAT000000000000000009", expiresAtMillis: Int64 = 1_700_000_600_000
    ) throws -> String {
        let statement: [String: Any] = [
            "v": SecretDeleteStatement.tag, "request_id": requestID, "member_id": SecretFakeVault.memberID,
            "secret": ["name": name, "kind": kind, "incarnation": incarnation],
            "request_expires_at_ms": NSNumber(value: expiresAtMillis),
        ]
        let bytes = try #require(SecretCanonicalJSON.encode(statement))
        return #"{"status":"approval_required","request_id":"\#(requestID)","statement_b64url":"\#(Base64URL.encode(bytes))","expires_at_ms":\#(expiresAtMillis)}"#
    }
}

/// Reading the synced delete statement (`ck-secret-delete-statement/v2`) as
/// strictly as `v1`.
struct SecretSyncedDeleteStatementTests {
    private typealias Samples = SyncedChangeSamples

    @Test func theSamplesAreTheRecordedOnes() throws {
        let sums = try Data(contentsOf: Samples.folder.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: sums))) == Samples.sumsSHA256)
        var listed: [String] = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2, "an unreadable line in SHA256SUMS: \(line)")
            let file = String(fields[1])
            listed.append(file)
            let data = try Data(contentsOf: Samples.folder.appendingPathComponent(file))
            #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == String(fields[0]), "\(file)")
        }
        #expect(listed == ["cases.json"])
    }

    /// Each case records the steps these tests replay, in this order, so a
    /// step added to the samples can't go unread.
    @Test(arguments: SyncedChangeSamples.caseNames) func everyCaseRecordsTheStepsTheseTestsReplay(_ name: String) throws {
        let methods = try Samples.steps(name).map(\.method)
        switch name {
        case "delete_granted", "delete_granted_identical_copies":
            #expect(methods == ["secret.list", "secret.delete", "secret.delete", "secret.list"])
        case "delete_refused_two_versions":
            #expect(methods == ["secret.list", "secret.delete"])
        default:
            #expect(methods == ["secret.list", "secret.delete", "secret.delete", "secret.delete"])
        }
    }

    /// A synced statement is read, not refused. Today's reader knew only
    /// `v1`, so it refused every statement the vault issues for a synced
    /// name, and nothing synced could be deleted.
    @Test func aSyncedDeleteStatementIsRead() throws {
        let step = try #require(try Samples.steps("delete_granted").first { $0.result["statement_b64url"] != nil })
        let statement = try SecretDeleteStatement(bytes: try Samples.statement(step))
        #expect(statement.requestID == "01KCPWTZ000000000000000002")
        #expect(statement.memberID == Samples.desk)
        #expect(statement.secret == SecretStatementSecret(
            name: "team-key", kind: "agent_api_key", incarnation: "00000000000000000000000000000001"))
        #expect(statement.requestExpiresAtMillis == 1_766_000_600_000)
    }

    /// Every statement the samples record reads to exactly what it says, the
    /// set-less `v1` included.
    @Test(arguments: SyncedChangeSamples.caseNames) func everyRecordedStatementReads(_ name: String) throws {
        let issued = try Samples.steps(name).filter { $0.result["statement_b64url"] != nil }
        let expected = Samples.statements(name)
        #expect(issued.count == [expected.first, expected.followUp].compactMap { $0 }.count, "\(name)")
        for (step, facts) in zip(issued, [expected.first, expected.followUp].compactMap { $0 }) {
            let reply = try SecretReply.deleteRequest(from: Data(try step.text().utf8))
            let statement = try SecretDeleteStatement(bytes: reply.statement)
            #expect(statement.requestID == facts.requestID, "\(name)")
            #expect(reply.requestID == facts.requestID, "\(name)")
            #expect(statement.memberID == Samples.desk, "\(name)")
            #expect(statement.secret.name == "team-key", "\(name)")
            #expect(statement.secret.kind == "agent_api_key", "\(name)")
            #expect(statement.secret.incarnation == facts.incarnation, "\(name)")
            #expect(statement.requestExpiresAtMillis == 1_766_000_600_000, "\(name)")
            #expect(reply.expiresAtMillis == 1_766_000_600_000, "\(name)")
            #expect(statement.syncedItems == facts.items, "\(name)")
        }
    }

    /// The recorded statement as a JSON object, to edit one member at a time.
    private static func object(_ name: String = "delete_granted_identical_copies") throws -> [String: Any] {
        let step = try #require(try Samples.steps(name).first { $0.result["statement_b64url"] != nil })
        return try #require(try JSONSerialization.jsonObject(with: try Samples.statement(step)) as? [String: Any])
    }

    private static func read(_ object: [String: Any]) throws -> SecretDeleteStatement {
        try SecretDeleteStatement(bytes: try #require(SecretCanonicalJSON.encode(object)))
    }

    /// Every member of a synced statement is checked, and the key set is
    /// closed. Each edit is written back canonically, so the member is what
    /// is refused, not the encoding.
    @Test func aSyncedStatementOutsideTheContractIsRefused() throws {
        let original = try Self.object()
        _ = try Self.read(original)
        func refused(_ why: String, _ fault: SecretReplyFault? = nil, _ edit: (inout [String: Any]) -> Void) {
            var object = original
            edit(&object)
            if let fault {
                #expect(throws: fault, "\(why)") { try Self.read(object) }
            } else {
                #expect(throws: SecretReplyFault.self, "\(why)") { try Self.read(object) }
            }
        }
        let items = try #require(original["items"] as? [[String: Any]])
        refused("all_computers false", .malformed("all_computers")) { $0["all_computers"] = false }
        refused("all_computers as a number", .malformed("all_computers")) { $0["all_computers"] = NSNumber(value: 1) }
        refused("all_computers missing", .missing("all_computers")) { $0["all_computers"] = nil }
        refused("items missing", .missing("items")) { $0["items"] = nil }
        refused("no items", .malformed("items")) { $0["items"] = [[String: Any]]() }
        refused("items not a list", .malformed("items")) { $0["items"] = "1a97" }
        refused("an item with another key") { object in
            var first = items[0]
            first["computer"] = "laptop"
            object["items"] = [first, items[1]]
        }
        refused("an item without a version", .missing("version")) { object in
            var first = items[0]
            first["version"] = nil
            object["items"] = [first, items[1]]
        }
        refused("version 0", .malformed("items")) { object in
            var first = items[0]
            first["version"] = NSNumber(value: 0)
            object["items"] = [first, items[1]]
        }
        refused("an uppercase item id", .malformed("items")) { object in
            var first = items[0]
            first["item_id"] = "1A970000000000000000000000000011"
            object["items"] = [first, items[1]]
        }
        refused("an item named twice", .malformed("items")) { $0["items"] = [items[0], items[0]] }
        refused("another key", .malformed("statement")) { $0["mode"] = "fleet" }
        refused("an unknown version", .malformed("v")) { $0["v"] = "ck-secret-delete-statement/v3" }
        // A v1 statement never carries the synced members.
        refused("a v1 with items", .malformed("statement")) { $0["v"] = SecretDeleteStatement.tag }
    }

    /// A v1 statement with nothing edited still reads, and never carries a
    /// reviewed set.
    @Test func aV1StatementHasNoSyncedItems() throws {
        let statement = try Self.read(try Self.object("delete_refused_statement_outdated"))
        #expect(statement.syncedItems == nil)
    }

    /// Non-canonical bytes are refused for a synced statement as for a v1:
    /// a space or a repeated key.
    @Test func aSyncedStatementMustBeCanonical() throws {
        let step = try #require(try Samples.steps("delete_granted").first { $0.result["statement_b64url"] != nil })
        let text = String(decoding: try Samples.statement(step), as: UTF8.self)
        let all = #""all_computers":true"#
        try #require(text.contains(all))
        for variant in [text.replacingOccurrences(of: "{", with: "{ "),
                        text.replacingOccurrences(of: all, with: all + "," + all),
                        text.replacingOccurrences(of: all, with: #""all_computers":false,"# + all)] {
            #expect(throws: (any Error).self, "\(variant)") { try SecretDeleteStatement(bytes: Data(variant.utf8)) }
        }
    }
}

/// Deleting a synced secret from the Secrets page, replayed through the
/// production session and view model against the recorded vault: the phone
/// asks for the statement first, the sheet's words follow the statement, and
/// nothing is sent again by itself after a refusal or a Cancel.
@MainActor
struct SecretSyncedDeleteTests {
    private typealias Samples = SyncedChangeSamples

    private struct Rig {
        let vault: SecretFakeVault
        let maker: SoftwareApprovalKeyMaker
        let page: SecretsViewModel
    }

    /// The calls a page sends before the delete itself: registering the
    /// phone's keys and reading the list, then the deposit keys that name the
    /// vault a statement must come from.
    private static let setUp = ["secret.phone_keys_register", "secret.list", "secret.deposit_keys"]

    /// A page over the desk, whose vault answers each operation with `steps`'
    /// replies in order and, once those run out, reads the list as
    /// `laterList`. The phone's key and fingerprint are the rig's, and the
    /// clock stands at the recorded `issued_at_ms`, so a signed envelope
    /// comes out as the vault recorded it.
    private static func rig(_ steps: [Samples.Step], laterList: String? = nil) async throws -> Rig {
        let vault = SecretFakeVault(memberID: Samples.desk, standingReplies: ["secret.deposit_keys": .body(Samples.depositKeys)])
        for step in steps {
            let operation = try Samples.operation(step.method)
            let body = try step.text()
            await vault.script(operation, .body(body))
        }
        if let laterList { await vault.always(.secretList, .body(laterList)) }
        let maker = SoftwareApprovalKeyMaker(seed: Samples.phoneSeed)
        let session = SecretVaultSession(
            client: vault, keyStore: SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker),
            deviceFingerprint: { Samples.phoneFingerprint }, clock: { Samples.issuedAt }, pairedComputers: { [] })
        let page = SecretsViewModel(
            home: .fixed(session: session, memberID: Samples.desk, computerName: "Desk"), ownerCheck: .faceID)
        await page.reload()
        return Rig(vault: vault, maker: maker, page: page)
    }

    /// The list the page reads again after a refused answer. The samples
    /// record no list there, so it is the case's first list, naming the
    /// incarnation the next recorded statement names: the stale set's new
    /// version came with a new incarnation.
    private static func laterList(_ name: String, steps: [Samples.Step]) throws -> String? {
        let statements = Samples.statements(name)
        guard let first = statements.first, let followUp = statements.followUp else { return nil }
        return try steps[0].text().replacingOccurrences(of: first.incarnation, with: followUp.incarnation)
    }

    /// The phone's `secret.list` and `secret.delete` calls match the recorded
    /// requests, in order. A signed answer matches by its envelope, byte for
    /// byte, and by its key set; its signature is checked separately, since
    /// a P-256 signature differs each time it is made.
    private static func expectSent(_ rig: Rig, _ recorded: [Samples.Step], _ name: String) async throws {
        let sent = await rig.vault.calls.filter { $0.method == "secret.list" || $0.method == "secret.delete" }
        try #require(sent.count == recorded.count, "\(name): \(sent.map(\.method)) against \(recorded.map(\.method))")
        for (call, step) in zip(sent, recorded) {
            let params = try step.stringParams()
            #expect(call.method == step.method, "\(name)")
            #expect(call.keys == Set(params.keys), "\(name): \(call.method)")
            if params["signature_b64url"] != nil {
                #expect(call.params["envelope_b64url"] == params["envelope_b64url"], "\(name): the envelope isn't the recorded one")
            } else {
                #expect(call.params == params, "\(name): \(call.method)")
            }
        }
    }

    private static func expectStatement(
        _ review: SecretsViewModel.DeleteReview, _ facts: Samples.Statement, recorded: Samples.Step, _ name: String
    ) throws {
        let statement = try #require(review.proposal.ownStatement)
        #expect(try review.proposal.request.statement == Samples.statement(recorded), "\(name)")
        #expect(review.proposal.request.requestID == facts.requestID, "\(name)")
        #expect(statement.requestID == facts.requestID, "\(name)")
        #expect(statement.memberID == Samples.desk, "\(name)")
        #expect(statement.secret.incarnation == facts.incarnation, "\(name)")
        #expect(statement.syncedItems == facts.items, "\(name)")
    }

    /// The sheet's title and message for a statement, as the approved words
    /// put them.
    private static func expectSheet(_ review: SecretsViewModel.DeleteReview, page: SecretsViewModel, _ name: String) {
        let title = SecretsScreen.deleteTitle(review.proposal, place: { page.oneComputer.programPlace($0) })
        let message = SecretsScreen.deleteMessage(review.proposal, computer: page.computerLabel, place: { page.oneComputer.programPlace($0) })
        switch review.proposal.ownStatement?.syncedItems?.count {
        case nil:
            #expect(title == "Delete team-key?", "\(name)")
            #expect(message == "Desk removes it for good, with every grant on it. This phone asks you to verify it’s you.", "\(name)")
        case 1:
            #expect(title == "Delete team-key on all your computers?", "\(name)")
            #expect(message == "Every computer removes it for good, with every grant on it. This phone asks you to verify it’s you.", "\(name)")
        default:
            #expect(title == "Delete team-key on all your computers?", "\(name)")
            #expect(message == "It's saved with the same value on 2 computers. "
                + "Every computer removes it for good, with every grant on it. This phone asks you to verify it’s you.", "\(name)")
        }
    }

    @Test(arguments: SyncedChangeSamples.caseNames) func eachRecordedDeleteRunsThroughThePage(_ name: String) async throws {
        let steps = try Samples.steps(name)
        let facts = Samples.statements(name)
        let laterList = try Self.laterList(name, steps: steps)
        let rig = try await Self.rig(steps, laterList: laterList)
        let page = rig.page
        let entry = try #require(page.entries.first)
        #expect(page.entries.count == 1)
        #expect(entry.name == "team-key")

        // Delete asks for the statement before any sheet.
        let review = await page.reviewDelete(entry, on: page.session)
        #expect(page.checkingDelete == nil)
        #expect(rig.maker.signatures == 0, "\(name): signed before the sheet")
        #expect(await rig.vault.calls.map(\.method) == Self.setUp + ["secret.delete"], "\(name)")

        guard let first = facts.first else {
            // Two versions and none chosen: no statement, no sheet, and
            // nothing more is sent.
            #expect(review == nil)
            #expect(page.notice?.text == "Your computers hold different versions of team-key, so nothing was deleted. "
                + "Choose the one to keep on a computer first.")
            try await Self.expectSent(rig, steps, name)
            return
        }
        let reviewed = try #require(review, "\(name): no sheet")
        #expect(page.notice == nil)
        try Self.expectStatement(reviewed, first, recorded: steps[1], name)
        Self.expectSheet(reviewed, page: page, name)

        // Confirm: one owner check, the recorded envelope, once.
        await page.confirmDelete(reviewed)
        #expect(rig.maker.signatures == 1)
        #expect(rig.maker.signingReason == SecretVaultSession.deleteReason)
        let signed = try #require(await rig.vault.calls(.secretDelete).last)
        let recorded = try steps[2].stringParams()
        let publicKey = try SecretSoftwareSigner(seed: Samples.phoneSeed).publicKeyX963()
        let envelopeText = try #require(signed.params["envelope_b64url"])
        let signatureText = try #require(signed.params["signature_b64url"])
        let envelope = try #require(Base64URL.decode(envelopeText))
        let signature = try #require(Base64URL.decode(signatureText))
        #expect(SecretSignature.isValid(signature, for: envelope, publicKey: publicKey), "\(name)")
        // The recorded signature verifies under the same key, so the rig's
        // phone is this one.
        let recordedEnvelopeText = try #require(recorded["envelope_b64url"])
        let recordedSignatureText = try #require(recorded["signature_b64url"])
        let recordedEnvelope = try #require(Base64URL.decode(recordedEnvelopeText))
        let recordedSignature = try #require(Base64URL.decode(recordedSignatureText))
        #expect(envelope == recordedEnvelope, "\(name): the envelope isn't the recorded one")
        #expect(SecretSignature.isValid(recordedSignature, for: recordedEnvelope, publicKey: publicKey), "\(name)")

        // Whatever the answer, the list is read once more and nothing is
        // signed or sent again by itself.
        #expect(await rig.vault.calls.map(\.method) == Self.setUp + ["secret.delete", "secret.delete", "secret.list"], "\(name)")
        switch name {
        case "delete_refused_stale_set", "delete_refused_statement_outdated":
            // An outdated statement means the same to the person as a stale
            // set: review it again. The code itself is never shown.
            #expect(page.notice?.text == "team-key changed on another computer, so nothing was deleted. Review it again.")
        default:
            #expect(page.notice?.text == "Deleted team-key.")
            #expect(page.entries.isEmpty)
            try await Self.expectSent(rig, steps, name)
        }
        guard let followUp = facts.followUp else { return }

        // The person reviews it again: a new statement, read as the vault
        // issued it.
        let again = try #require(page.entries.first)
        #expect(again.incarnation == followUp.incarnation)
        let second = try #require(await page.reviewDelete(again, on: page.session), "\(name): no sheet the second time")
        try Self.expectStatement(second, followUp, recorded: steps[3], name)
        Self.expectSheet(second, page: page, name)
        #expect(rig.maker.signatures == 1)
        // The recorded steps, with the list read again before the second
        // request.
        let readAgain = Samples.Step(method: "secret.list", params: [:], result: [:])
        try await Self.expectSent(rig, Array(steps[...2]) + [readAgain, steps[3]], name)
    }

    /// Cancel on the sheet sends nothing more: the issued statement waits
    /// at the vault until it expires, as a cancelled delete always has.
    @Test func cancellingTheSheetSendsNothingMore() async throws {
        let steps = try Samples.steps("delete_granted")
        let rig = try await Self.rig(steps)
        let entry = try #require(rig.page.entries.first)
        let review = try #require(await rig.page.reviewDelete(entry, on: rig.page.session))
        Self.expectSheet(review, page: rig.page, "delete_granted")
        // The sheet is dismissed and the review dropped; nothing confirms it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.maker.signatures == 0)
        #expect(await rig.vault.calls.map(\.method) == Self.setUp + ["secret.delete"])
        #expect(rig.page.notice == nil)
        #expect(rig.page.deleting == nil)
        #expect(rig.page.checkingDelete == nil)
    }

    /// The card's button reads "Checking…" while the statement is asked for,
    /// and "Deleting…" while the signed delete is on its way.
    @Test func theDeleteButtonSaysWhatTheDeleteIsWaitingOn() async throws {
        let steps = try Samples.steps("delete_granted")
        let rig = try await Self.rig(steps)
        let page = rig.page
        let entry = try #require(page.entries.first)
        func title() -> String {
            SecretListCards.deleteTitle(.own("team-key"), checking: page.checkingDelete, deleting: page.deleting)
        }
        #expect(title() == "Delete team-key")

        let asking = SecretTestGate()
        await rig.vault.hold(.secretDelete, on: asking)
        let request = Task { await page.reviewDelete(entry, on: page.session) }
        await asking.waitUntilEntered()
        #expect(page.checkingDelete == .own("team-key"))
        #expect(page.deleting == nil)
        #expect(title() == "Checking…")
        #expect(SecretListCards.deleteTitle(.own("other-key"), checking: page.checkingDelete, deleting: page.deleting) == "Delete other-key")
        await asking.release()
        let review = try #require(await request.value)
        #expect(page.checkingDelete == nil)
        #expect(title() == "Delete team-key")

        let sending = SecretTestGate()
        await rig.vault.hold(.secretDelete, on: sending)
        let confirm = Task { await page.confirmDelete(review) }
        await sending.waitUntilEntered()
        #expect(page.deleting == .own("team-key"))
        #expect(title() == "Deleting…")
        await sending.release()
        await confirm.value
        #expect(page.deleting == nil)
        #expect(page.notice?.text == "Deleted team-key.")
    }

    /// A synced statement that doesn't delete on every computer isn't one the
    /// sheet can describe: it is unreadable, so the page shows the line it
    /// shows for any unreadable statement and signs nothing.
    @Test func aSyncedStatementNotForEveryComputerIsUnreadable() async throws {
        var steps = try Samples.steps("delete_granted")
        var statement = try #require(
            try JSONSerialization.jsonObject(with: try Samples.statement(steps[1])) as? [String: Any])
        statement["all_computers"] = false
        var result = steps[1].result
        let edits = try #require(SecretCanonicalJSON.encode(statement))
        result["statement_b64url"] = Base64URL.encode(edits)
        steps[1] = Samples.Step(method: steps[1].method, params: steps[1].params, result: result)
        let edited = Array(steps[...1])
        let rig = try await Self.rig(edited)
        let entry = try #require(rig.page.entries.first)
        #expect(await rig.page.reviewDelete(entry, on: rig.page.session) == nil)
        #expect(rig.page.notice?.text == "Couldn't reach Desk, so nothing was sent. Try again.")
        #expect(rig.maker.signatures == 0)
        #expect(await rig.vault.calls.map(\.method) == Self.setUp + ["secret.delete"])
    }

    /// `not_found` on a signed `v1` delete keeps today's line: only a synced
    /// delete's `not_found` means the reviewed versions went stale.
    @Test func notFoundOnAnUnsyncedDeleteKeepsItsLine() {
        let refusal = SecretDeleteOutcome.refused(SecretRefusal(code: "not_found", sentClass: "permanent"))
        #expect(SecretsViewModel.deleteLine(refusal, name: "key", computer: "Studio")
            == "Studio didn't delete key. The computer has no such secret, or doesn't let this phone use secrets.")
        #expect(SecretsViewModel.deleteLine(refusal, name: "key", computer: "Studio", synced: true)
            == "key changed on another computer, so nothing was deleted. Review it again.")
    }
}
