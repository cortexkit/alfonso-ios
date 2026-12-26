import Foundation
import SignedKit
import Testing
@testable import Alfonso

struct GrantBatchReviewTests {
    @Test func reviewsFiveSavedPermissionsInFilingOrder() throws {
        let fixtures = try BatchFixtures()
        let entries = try [
            fixtures.entry(40, using: "agent-secret", computers: [fixtures.firstComputer]),
            fixtures.entry(10, using: "flow-api-key", computers: [fixtures.secondComputer]),
            fixtures.entry(30, using: "flow-site-login"),
            fixtures.entry(20, using: "local-program", computers: [fixtures.firstComputer]),
            fixtures.entry(50, using: "flow-saved-token-key", computers: [fixtures.secondComputer]),
        ]
        let card = try fixtures.read(entries)
        #expect(card.title == "Keep these permissions?")
        #expect(card.permissions.map(\.record.grantID) == [40, 10, 30, 20, 50].map(fixtures.hexID))
        #expect(card.rows.map(\.holder.shownName) == ["agent-A", "daily-fetch", "daily-fetch", "agent-A", "daily-fetch"])
        #expect(card.rows.map(\.subject.kind) == [.secret, .secret, .secret, .secret, .credential])
        #expect(card.rows.map(\.methods) == [[], ["GET", "POST"], [], [], ["GET"]])
        #expect(card.rows.map(\.holder.automation?.version) == [nil, 7, 7, nil, 7])
        #expect(card.permissions.map(\.served) == entries.map(SignedPermission.Served.init))
        #expect(card.says.map { $0.computers.map(\.machineID) } == [
            [fixtures.firstComputer], [fixtures.secondComputer], [fixtures.firstComputer, fixtures.secondComputer],
            [fixtures.firstComputer], [fixtures.secondComputer],
        ])
    }

    @Test func aSavedLoginAloneAsksWhetherToSignIn() throws {
        let fixtures = try BatchFixtures()
        let login = try fixtures.entry(30, using: "flow-site-login"), key = try fixtures.entry(10, using: "flow-api-key")
        let row = try #require(fixtures.card(login).rows.first)
        guard case let .login(origins)? = row.subject.destination else { return #expect(Bool(false), "the sample isn't a login") }
        #expect(try fixtures.card(login).secretsHeading == SecretUseCard.signInHeading(name: row.subject.name.id, origins: origins))
        #expect(try fixtures.card(key).secretsHeading == "A Fonso wants to use a secret")
        #expect(try fixtures.read([login, key]).secretsHeading == "A Fonso wants to use 2 secrets")
        #expect(try fixtures.card(login).secretsExplanation == "The Fonso never sees the password. The computer types it into the sign-in form.")
        #expect(try fixtures.card(key).secretsExplanation == "The Fonso never sees the secret. The computer adds it to the Fonso's requests.")
        #expect(try fixtures.read([login, key]).secretsExplanation == "The Fonso never sees these secrets.")
    }

    /// One entry that can't be read takes all with it, because the yes would be for that one, too.
    @Test func oneBadEntryRefusesTheWholeCard() throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        for entry in entries { _ = try fixtures.card(entry) }
        _ = try fixtures.read(entries)

        for value in [NSNull() as Any, "not an array", [entries[0]]] {
            try fixtures.expectUnreadable(fixtures.wire(["records": value]))
        }
        try fixtures.expectUnreadable(fixtures.wire(["records": entries, "extra": NSNull()] as BatchFixtures.Object))
        let edits: [(String, Any?)] = [
            ("extra", NSNull()), ("record_b64url", nil), ("payload_b64url", nil),
            ("record_b64url", "e30"), ("payload_b64url", entries[0]["payload_b64url"]),
        ]
        for (key, value) in edits {
            var broken = entries[1]
            broken[key] = value
            try fixtures.expectUnreadable(fixtures.batch([entries[0], broken]), Comment(rawValue: key))
        }
        // The same permission twice, and two groups of computers.
        try fixtures.expectUnreadable(fixtures.batch([entries[0], entries[0]]))
        try fixtures.expectUnreadable(fixtures.batch([entries[0], fixtures.entry(2, fleetID: String(repeating: "e", count: 32))]))
    }

    /// A computer sends its own title and lines beside each permission. They aren't signed, and another version of the computer
    /// words them differently for the same bytes. The page is made from the bytes, so it neither refuses other words nor shows them.
    @Test func whatTheComputerHasDrawnIsNotCompared() throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        let card = try fixtures.read(entries)
        var drawing = try #require(entries[1]["card"] as? BatchFixtures.Object)
        drawing["title"] = "An unrelated question"
        for drawn in [nil, "not an object", drawing] as [Any?] {
            var entry = entries[1]
            entry["card"] = drawn
            let read = try fixtures.read([entries[0], entry])
            #expect(read.title == card.title && read.permissions.map(\.record.grantID) == card.permissions.map(\.record.grantID))
            #expect(read.rows.map(\.subject.kind) == card.rows.map(\.subject.kind) && read.rows.map(\.methods) == card.rows.map(\.methods))
        }
    }

    /// Service Connections files such cards, too, and with any decision. The question and the button say what a yes does.
    @Test func anyServiceAndAnyDecisionCanAskForSeveral() throws {
        let fixtures = try BatchFixtures()
        let titles = ["install": "Install this?", "use": "Allow this access?", "install_and_use": "Install and allow this access?",
                      "keep_existing": "Keep these permissions?"]
        for (decision, title) in titles {
            for issuer in ["claustrum", "plexus", "cerebellum"] {
                let entries = try [1, 2].map { try fixtures.entry($0, issuer: issuer, decision: decision) }
                let record = try ElicitationRecord(wire: fixtures.batch(entries, issuer: issuer))
                let card = try #require(record.permissionCard, "\(issuer) \(decision)")
                #expect(card.title == title && card.permissions.count == 2 && card.signsList)
                #expect(card.keepsExisting == (decision == "keep_existing"))
            }
        }
        try fixtures.expectUnreadable(fixtures.batch([fixtures.entry(1), fixtures.entry(2, decision: "use")]))
    }

    /// Who does nothing has said no, only the service that guards the thing may ask, and only with a permission's own card.
    @Test func whoAsksAndWhatSilenceMeansIsChecked() throws {
        let fixtures = try BatchFixtures()
        let entry = try fixtures.entry(1)
        _ = try fixtures.card(entry)
        let edits: [(String, Any?)] = [
            ("requesterLabel", "reserved:plexus"), ("requesterLabel", "Credential Vault"), ("requesterLabel", nil),
            ("target", ["kind": "service", "label": "Grant"]), ("target", nil), ("default", "approve"), ("default", nil),
            ("onExpiry", "allow"), ("onExpiry", nil),
        ]
        for (key, value) in edits {
            var wire = fixtures.wire(entry)
            wire[key] = value
            try fixtures.expectUnreadable(wire, Comment(rawValue: "\(key): \(String(describing: value))"))
        }
        // A service of its own making, which nothing on a computer guards.
        try fixtures.expectUnreadable(fixtures.wire(fixtures.entry(1, issuer: "example-guard"), issuer: "example-guard"))
        try fixtures.expectUnreadable(fixtures.wire(fixtures.entry(1, recordIssuer: "plexus")))
    }

    @Test func theCardAroundThePermissionsIsChecked() throws {
        let fixtures = try BatchFixtures()
        let entries = try [fixtures.entry(1), fixtures.entry(2, deliverUntilMs: fixtures.deadline)]
        let valid = fixtures.batch(entries)
        let read = try fixtures.read(entries)
        let options: [BatchFixtures.Object] = try #require(valid["options"] as? [BatchFixtures.Object])
        let wrongEffect = [options[0].merging(["effect": "allow"], uniquingKeysWith: { _, new in new }), options[1]]
        let wrongID = [options[0].merging(["id": "allow"], uniquingKeysWith: { _, new in new }), options[1]]
        let grouped = [options[0].merging(["group": "danger"], uniquingKeysWith: { _, new in new }), options[1]]
        let picks: BatchFixtures.Object = ["sections": [[
            "key": "files", "kind": "files", "label": "Files", "min": 1, "max": 1,
            "options": [["id": "a", "label": "A"]],
        ] as BatchFixtures.Object]]
        let edits: [(String, Any?)] = [
            ("target", ["kind": "service", "label": "Grant"]), ("requirePresence", true),
            ("inputs", [] as [Any]), ("input_supplied", true), ("cardPicks", picks),
            ("cardPicks", NSNull()), ("picksDigest", "unexpected"),
            ("options", [options[0]]), ("options", wrongEffect), ("options", wrongID), ("options", grouped),
            ("options", options.map { $0 as Any } + [NSNull()]), ("default", "approve"), ("onExpiry", "allow"),
            ("expiresAtMs", NSNull()), ("expiresAtMs", true), ("expiresAtMs", 1.5), ("expiresAtMs", "1800000100000"),
        ]
        for (key, value) in edits {
            var wire = valid
            wire[key] = value
            try fixtures.expectUnreadable(wire, Comment(rawValue: "\(key): \(String(describing: value))"))
        }

        var media = valid
        media["requesterLabel"] = "reserved:astrocyte"
        media["scope"] = ["spend_kind": "media"]
        #expect(try ElicitationRecord(wire: media).spendingMediaMarked)
        try fixtures.expectUnreadable(media)

        var displayOnly = valid
        displayOnly.merge([
            "title": "Other title", "prompt": "Other prompt", "facts": ["invalid"], "scope": ["invalid"],
            "lateExecution": "other", "materialDamage": true, "answeredDevice": "other",
            "answeredAtMs": 25, "answeredChoiceId": "other",
            "options": options.map { $0.merging(["label": "Other label"], uniquingKeysWith: { _, new in new }) },
        ]) { _, new in new }
        #expect(try ElicitationRecord(wire: displayOnly).permissionCard?.asksTheSame(as: read) == true)
    }

    @Test func rawMarkerVetoesWrongKindBeforeHiddenRowsAreSkipped() throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        var disguised = fixtures.batch(entries)
        disguised["grant"] = ["records": NSNull()]
        disguised["elicitationId"] = "hidden-batch"
        for kind in ["consent", "config_plan", "secret_use"] {
            disguised["kind"] = kind
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: disguised) }
        }
        disguised["kind"] = "config_plan"
        var hidden = disguised
        hidden["elicitationId"] = "hidden-unmarked"
        hidden["grant"] = nil
        var single = fixtures.outer
        single["elicitationId"] = "single"
        single["grant"] = entries[0]
        let page = try ElicitationReplyParser.page(
            from: ["records": [single, disguised, hidden, fixtures.batch(entries)]], hidingKinds: ["config_plan"])
        #expect(page.records.map(\.elicitationID) == ["single", "el_1"])
        #expect(page.records[0].permissionCard != nil)
        #expect(page.records[1].permissionCard != nil)
        #expect(page.unreadable.map(\.elicitationID) == ["hidden-batch"])
    }

    @Test func batchStatementsRequireTheSameReadableOrderedBytesAndOuterDeadline() throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        let original = try ElicitationRecord(wire: fixtures.batch(entries))
        let identical = try ElicitationRecord(wire: fixtures.batch(entries))
        #expect(original.sameGrantStatement(as: identical))
        #expect(identical.sameGrantStatement(as: original))

        // A different delivery cutoff changes only the record bytes. The payload
        // and its digest remain exactly the filed ones.
        let recordEdit = try fixtures.entry(2, using: "flow-api-key", deliverUntilMs: fixtures.deadline)
        let changedRecord = try ElicitationRecord(wire: fixtures.batch([entries[0], recordEdit]))
        let (before, after) = try (#require(original.permissionCard).permissions[1], #require(changedRecord.permissionCard).permissions[1])
        #expect(after.served.record != before.served.record && after.served.payload == before.served.payload)

        var candidates = [("record bytes", changedRecord)]
        let payloadEdit = try fixtures.entry(2, using: "flow-site-login")
        candidates.append(("payload bytes", try ElicitationRecord(wire: fixtures.batch([entries[0], payloadEdit]))))
        candidates.append(("record order", try ElicitationRecord(wire: fixtures.batch(Array(entries.reversed())))))
        var deadline = fixtures.batch(entries)
        deadline["expiresAtMs"] = fixtures.deadline - 1
        candidates.append(("outer deadline", try ElicitationRecord(wire: deadline)))
        var id = fixtures.batch(entries)
        id["elicitationId"] = "another-request"
        candidates.append(("request ID", try ElicitationRecord(wire: id)))
        var round = fixtures.batch(entries)
        round["round"] = 1
        candidates.append(("round", try ElicitationRecord(wire: round)))

        for (name, candidate) in candidates {
            let context = Comment(rawValue: name)
            #expect(candidate.permissionCard != nil, context)
            #expect(!original.sameGrantStatement(as: candidate), context)
            #expect(!candidate.sameGrantStatement(as: original), context)
        }
    }

    @Test func batchReviewRefreshKeepsOnlyTheSamePendingDecisionOpen() throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        let original = try ElicitationRecord(wire: fixtures.batch(entries))

        var waitWire = fixtures.batch(entries)
        waitWire["blockUntilMs"] = 1_800_000_010_000 as Int64
        let wait = try ElicitationRecord(wire: waitWire)
        #expect(original != wait)
        #expect(original.hasSameTerms(as: wait) && wait.hasSameTerms(as: original))
        #expect(original.keepsGrantReviewOpen(with: wait) && wait.keepsGrantReviewOpen(with: original))

        // A computer draws every permission of a card with the names that it knows then.
        let names = DrawnPermission.Names(computers: [fixtures.firstComputer: ("Studio", "paired")])
        let renameWire = try fixtures.batch([fixtures.entry(1, names: names), fixtures.entry(2, using: "flow-api-key", names: names)])
        let renamed = try ElicitationRecord(wire: renameWire)
        #expect(renamed.permissionCard?.permissions[0].says.computers[0].name == "Studio")
        #expect(original.sameGrantStatement(as: renamed) && renamed.sameGrantStatement(as: original))
        #expect(original.keepsGrantReviewOpen(with: renamed) && renamed.keepsGrantReviewOpen(with: original))
        // Resolved names remain term changes before an attempt starts, even
        // though they do not invalidate a review already in progress.
        #expect(!original.hasSameTerms(as: renamed) && !renamed.hasSameTerms(as: original))

        var broken = entries[0]
        broken["record_b64url"] = "e30"
        let unreadable = try ElicitationRecord(wire: fixtures.batch([broken, entries[1]]))
        #expect(unreadable.inputsUnreadable && unreadable.permissionCard == nil)
        #expect(!original.keepsGrantReviewOpen(with: unreadable))
        #expect(!unreadable.keepsGrantReviewOpen(with: original))

        let payloadEdit = try fixtures.entry(2, using: "flow-site-login")
        let changedBytes = try ElicitationRecord(wire: fixtures.batch([entries[0], payloadEdit]))
        #expect(changedBytes.permissionCard != nil)
        #expect(!original.hasSameTerms(as: changedBytes) && !changedBytes.hasSameTerms(as: original))
        #expect(!original.keepsGrantReviewOpen(with: changedBytes))
        #expect(!changedBytes.keepsGrantReviewOpen(with: original))

        var consoleWire = fixtures.batch(entries)
        consoleWire["atConsole"] = "console"
        let console = try ElicitationRecord(wire: consoleWire)
        #expect(console.permissionCard != nil)
        #expect(original.sameGrantStatement(as: console) && console.sameGrantStatement(as: original))
        #expect(!original.keepsGrantReviewOpen(with: console) && !console.keepsGrantReviewOpen(with: original))

        var answeredWire = fixtures.batch(entries)
        answeredWire["state"] = "answered"
        answeredWire["answeredChoiceId"] = "decline"
        let answered = try ElicitationRecord(wire: answeredWire)
        #expect(answered.permissionCard != nil)
        #expect(original.sameGrantStatement(as: answered) && answered.sameGrantStatement(as: original))
        #expect(!original.keepsGrantReviewOpen(with: answered) && !answered.keepsGrantReviewOpen(with: original))

        var anotherComputer = try ElicitationRecord(wire: fixtures.batch(entries))
        anotherComputer.computer = 1
        #expect(original.sameGrantStatement(as: anotherComputer) && anotherComputer.sameGrantStatement(as: original))
        #expect(!original.keepsGrantReviewOpen(with: anotherComputer))
        #expect(!anotherComputer.keepsGrantReviewOpen(with: original))
    }

    @Test func onlyADeclineIsAcknowledgedForACardThatCantBeRead() throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        let pending = try ElicitationRecord(wire: fixtures.batch(entries))
        var receiptWire = fixtures.batch(entries)
        receiptWire["state"] = "answered"
        receiptWire["answeredChoiceId"] = "decline"
        receiptWire["answeredAtMs"] = 1_800_000_001_000 as Int64
        let receipt = try ElicitationRecord(wire: receiptWire)
        #expect(receipt.permissionCard != nil)
        #expect(pending.sameGrantStatement(as: receipt) && receipt.sameGrantStatement(as: pending))

        // Only the offered choice is malformed here: the unreadable batch and
        // readable receipt still carry identical signed record and payload bytes.
        var unreadableWire = fixtures.batch(entries)
        var options = try #require(unreadableWire["options"] as? [BatchFixtures.Object])
        options[0]["id"] = "allow"
        unreadableWire["options"] = options
        let unreadable = try ElicitationRecord(wire: unreadableWire)
        #expect(unreadable.inputsUnreadable && unreadable.permissionCard == nil)
        #expect(unreadable.sameGrantStatement(as: receipt) && !receipt.sameGrantStatement(as: unreadable))

        var validSingleWire = fixtures.outer
        validSingleWire["grant"] = entries[0]
        let validSingle = try ElicitationRecord(wire: validSingleWire)
        #expect(validSingle.permissionCard != nil)
        #expect(!validSingle.sameGrantStatement(as: receipt) && !receipt.sameGrantStatement(as: validSingle))

        var brokenEntry = entries[0]
        brokenEntry["record_b64url"] = NSNull()
        var malformedSingleWire = fixtures.outer
        malformedSingleWire["grant"] = brokenEntry
        let malformedSingle = try ElicitationRecord(wire: malformedSingleWire)
        #expect(malformedSingle.permissionCard == nil)
        #expect(!receipt.sameGrantStatement(as: malformedSingle))

        var malformedReceiptWire = malformedSingleWire
        malformedReceiptWire["state"] = "answered"
        malformedReceiptWire["answeredChoiceId"] = "decline"
        let malformedReceipt = try ElicitationRecord(wire: malformedReceiptWire)
        // Only the pending side can acknowledge a decline.
        #expect(malformedSingle.sameGrantStatement(as: malformedReceipt))
    }
}

