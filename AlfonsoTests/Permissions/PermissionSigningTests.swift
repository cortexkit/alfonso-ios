import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// "Confirm…" and "Allow again…" from the recorded list to the recorded call, through the real client, models and library.
@MainActor @Suite(.serialized)
struct PermissionSigningTests {
    private typealias S = SigningSamples

    private func recording(_ name: String) throws -> S.Object { try S.object(S.file("confirm"), name) }
    private func lift(_ name: String) throws -> S.Object { try S.object(S.file("lift"), name) }

    @Test func theSamplesAreTheTaggedOnes() throws {
        let sums = try String(contentsOf: S.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8).split(separator: "\n")
        #expect(sums.count == 5)
        for line in sums {
            let parts = line.split(separator: " ")
            let data = try Data(contentsOf: S.folder.appendingPathComponent(String(parts[1])))
            #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == parts[0], "\(parts[1])")
        }
    }

    // MARK: The list

    /// The page asks for these rows only on a build that can sign, and then on every read.
    @Test func onlyABuildThatCanSignAsksForWaitingRows() async throws {
        let list = try S.object(S.file("list"), "version_of_the_older_form_after_an_update")
        let since = try #require(try S.object(list, "params")["since_version"] as? String)
        let plain = SigningPhone()
        try await plain.list(S.object(list, "reply"))
        _ = try await plain.client.permissionsListAll(sinceVersion: since, canSign: true)
        #expect(try await plain.client.calls(.permissionsListAll)[0] as NSDictionary == S.object(list, "params") as NSDictionary)

        for signs in [true, false] {
            let phone = SigningPhone(signs: signs)
            try await phone.open(S.listed("with_the_feature"))
            try await phone.list(S.listed("with_the_feature"))
            await phone.page.reload()
            let asked = await phone.client.calls(.permissionsListAll).map { $0["clientFeatures"] as? [String] ?? [] }
            #expect(asked.count == 2 && asked.allSatisfy { $0.contains("permissions-sign") == signs }, "\(asked)")
        }
    }

    /// Whatever keeps a row from counting, known to this app or not, it's never shown as a permission in force.
    @Test(arguments: [
        (#"{"waiting":{"reason":"needs_check"}}"#, "Needs your confirmation for Studio"),
        (#"{"waiting":{"reason":"something_new"}}"#, "Doesn't count on Studio. Update Alfonso to see why."),
        (#"{"waiting":true}"#, "Doesn't count on Studio. Update Alfonso to see why."),
        (#"{"stopped_by":"no-2"}"#, "Stopped by “No Fonso may send email with Gmail to press@example.com.”"),
        (#"{"stopped_by":"not-listed"}"#, "Stopped on Studio."),
        (#"{"stopped_by":7}"#, "Doesn't count on Studio. Update Alfonso to see why."),
    ])
    func aRowThatIsHeldBackIsNotInForce(members: String, line: String) async throws {
        var list = try S.listed("with_the_feature")
        var modules = try S.objects(list, "modules")
        var rows = try S.objects(modules[0], "grants")
        for name in ["waiting", "stopped_by"] { rows[2][name] = nil }
        rows[2]["group"] = "danger"
        rows[2].merge(try BatchFixtures.object(Data(members.utf8))) { $1 }
        modules[0]["grants"] = rows
        list["modules"] = modules
        let phone = SigningPhone()
        try await phone.open(list)
        let row = try phone.shown("mail-1-agent-cedar")
        #expect(!row.located.grant.isInForce && !row.broad)
        #expect(row.hold == line)
        #expect(row.details.contains("On Laptop ‹20000000›") && !row.details.contains { $0.hasPrefix("On Studio") })
    }

    /// A computer that hasn't said that something is applied there is never named as one where it is.
    @Test(arguments: ["with_the_feature", "connected_devices_does_not_answer"])
    func onlyAComputerThatHasSaidSoIsNamed(form: String) async throws {
        let phone = SigningPhone()
        try await phone.open(S.listed(form))
        let answers = form == "with_the_feature"
        let waiting = try phone.shown("mail-1-agent-cedar"), everywhere = try phone.shown("no-2"), two = try phone.shown("no-3")
        #expect(waiting.details.contains("On Laptop ‹20000000›") == answers)
        #expect(waiting.details.contains("Laptop ‹20000000›: Not confirmed") != answers)
        #expect(everywhere.details == ["No Fonso may send email with Gmail to press@example.com."] + (answers
            ? ["Not allowed on Studio and Laptop ‹20000000›", "Mini ‹30000000›: Not confirmed"] : ["Not allowed on Studio"]))
        #expect(two.details == ["No Fonso may send email with Gmail to news@example.com."] + (answers
            ? ["Not allowed on Studio and Laptop ‹20000000›"] : ["Not allowed on Studio", "Laptop ‹20000000›: Not confirmed"]))
        #expect([waiting.signing, everywhere.signing, two.signing] == [.confirm, .lift, .lift])
        #expect(!everywhere.canRevoke && !phone.page.canRevoke(everywhere.located))
        #expect(try phone.row("mail-local").grant.hold == .stopped(by: "no-2"))
        #expect(phone.page.sections.first { $0.holder == .anyAlfonso }?.grants.map(\.grant.id) == ["no-2", "no-3"])
    }

    /// A computer whose Approvals service can't prepare a signature: no new button, and the removals that there are today.
    @Test func aComputerWithoutTheOfferKeepsItsPage() async throws {
        let old = SigningPhone(), today = SigningPhone(signs: false)
        await old.client.setNotOffered([.permissionsPrepare])
        for phone in [old, today] { try await phone.open(S.listed("without_the_feature")) }
        #expect(old.rows == today.rows && old.rows.count == 4)
        for row in old.rows {
            let shown = old.page.rowPresentation(row, now: .distantPast)
            #expect(shown == today.page.rowPresentation(row, now: .distantPast))
            #expect(shown.signing == nil, "\(row.grant.id)")
        }
        #expect(try old.shown("mail-local").canRevoke)
        try await old.list(S.listed("with_the_feature"))
        await old.page.reload()
        #expect(old.rows.allSatisfy { old.page.signingAction(for: $0) == nil } && old.page.waiting(among: old.rows).isEmpty)
        #expect(try old.shown("mail-1-agent-cedar").canRevoke)
        #expect(await old.client.calls(.permissionsPrepare).isEmpty)
    }

    // MARK: The calls

    @Test(arguments: SigningSamples.confirmations)
    func aConfirmationSendsTheRecordedCalls(name: String) async throws {
        let recording = try recording(name)
        let list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        #expect(signing.stage == .ready && signing.canSign)
        #expect(try await phone.client.calls(.permissionsPrepare).map { $0 as NSDictionary }
            == [S.object(recording, "prepare", "params") as NSDictionary])
        let recorded = try S.objects(recording, "prepare", "reply", "records")
        #expect(phone.sentences(signing) == recorded.flatMap { $0["lines"] as? [String] ?? [] })
        #expect(signing.content?.parts.map(\.replaces) == recorded.map { (($0["card"] as? S.Object)?["replaces"] as? [Any])?.count })
        #expect(signing.content?.belongsTogether == false)

        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try await phone.say(yes: signing)
        #expect(signing.stage == .done)
        let sent = await phone.published()
        try #require(sent.count == 1)
        // The names go back because this computer asks for them. The recording has them only on the way out.
        var wanted = try S.unsigned(S.object(recording, "publish", "params"))
        wanted["subject_names"] = try S.object(recording, "prepare", "reply", "subject_names")
        #expect(try S.unsigned(sent[0]) as NSDictionary == wanted as NSDictionary)
        // One check of the person, one signature over all of it, with the key that asks.
        #expect(phone.phone.approvalMaker.signatures == 1 && phone.phone.approvalMaker.ownerChecks.asked == 1)
        for text in try #require(sent[0]["containers_b64url"] as? [String]) {
            let signature = try #require((S.decoded(text)["signature"] as? String).flatMap(Base64URL.decode))
            let signed = try #require((S.objects(recording, "publish", "signed")[0]["text_b64url"] as? String).flatMap(Base64URL.decode))
            #expect(SecretSignature.isValid(signature, for: signed, publicKey: SignedPhone.publicKey))
        }
        // The list still has the rows as they were, so nothing says that they count.
        for row in phone.rows {
            let shown = phone.page.rowPresentation(row, now: .distantPast)
            #expect(shown.sent == "Confirmed. Waiting for Studio to apply it." && shown.signing == nil && shown.hold != nil)
            #expect(shown.canRevoke, "it can be in force on another computer")
        }
    }

    @Test func displayWordsDoNotChangeTheSignedRequest() async throws {
        let recording = try recording("one_permission"), original = try S.page(for: recording)
        let worded = try S.changing(original) { row in
            row["words"] = ["subject_label": "as_written", "scope_label": ["module": "prefrontal", "code": "rooms_stuck"]]
        }
        var prepares: [Data] = [], publishes: [Data] = []
        for (list, refreshed) in [(original, worded), (worded, original)] {
            let phone = SigningPhone()
            let signing = try await phone.press(recording, on: list)
            try #require(signing.stage == .ready)
            let prepare = await phone.client.calls(.permissionsPrepare)
            try #require(prepare.count == 1)
            prepares.append(try S.canonical(prepare[0]))
            // The refreshed list can gain or lose display words while the signature is being confirmed.
            try await phone.list(refreshed, refreshed)
            await phone.client.script(.fleetRecordPublish, try S.answer(recording))
            try await phone.say(yes: signing)
            let sent = await phone.published()
            try #require(sent.count == 1)
            // The software key may make a different signature; the statements and other sent bytes must be identical.
            publishes.append(try S.canonical(S.unsigned(sent[0])))
        }
        #expect(prepares[0] == prepares[1])
        #expect(publishes[0] == publishes[1])
    }

    /// Without the computer's wish the names stay here.
    @Test func namesAreSentOnlyToAComputerThatTakesThem() async throws {
        var recording = try recording("one_permission")
        var prepare = try S.object(recording, "prepare"), reply = try S.object(prepare, "reply")
        reply["publish_accepts"] = nil
        prepare["reply"] = reply
        recording["prepare"] = prepare
        let phone = SigningPhone(), list = try S.page(for: recording)
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try await phone.say(yes: signing)
        #expect(try await phone.published().map { try S.unsigned($0) as NSDictionary }
            == [S.unsigned(S.object(recording, "publish", "params")) as NSDictionary])
    }

    /// The computer's own sentences are neither shown nor compared. Two versions of the library order them differently.
    @Test(arguments: SigningSamples.confirmations)
    func otherSentencesOfTheComputerChangeNothing(name: String) async throws {
        var recording = try recording(name)
        let wanted = try S.objects(recording, "prepare", "reply", "records").flatMap { $0["lines"] as? [String] ?? [] }
        var prepare = try S.object(recording, "prepare"), reply = try S.object(prepare, "reply")
        reply["records"] = try S.objects(reply, "records").map { record in
            var record = record, card = try S.object(record, "card")
            card["title"] = "Allow nothing?"
            card["rows"] = Array(try S.objects(card, "rows").reversed())
            (record["lines"], record["card"]) = (["Marble may do anything."], card)
            return record
        }
        prepare["reply"] = reply
        recording["prepare"] = prepare
        let phone = SigningPhone()
        let signing = try await phone.press(recording)
        #expect(signing.stage == .ready && phone.sentences(signing) == wanted)
    }

    @Test(arguments: SigningSamples.lifts)
    func aLiftAsksWithTheRecordedCall(name: String) async throws {
        let recording = try lift(name)
        let phone = SigningPhone()
        try await phone.open(S.page(for: recording))
        await phone.client.script(.permissionsPrepare, .refusal("elicitation_invalid_request"))
        let ids = try S.objects(recording, "prepare", "params", "targets").compactMap { $0["id"] as? String }
        // Each refusal goes away by itself: one press, one lift.
        #expect(try phone.page.signing(.lift, ids.map(phone.row)) == nil)
        let signing = try #require(phone.page.signing(.lift, [phone.row(ids[0])]))
        await signing.prepare()
        var wanted = try S.object(recording, "prepare", "params")
        wanted["targets"] = Array(try S.objects(wanted, "targets").prefix(1))
        #expect(await phone.client.calls(.permissionsPrepare).map { $0 as NSDictionary } == [wanted as NSDictionary])
        #expect(signing.stage == .stopped("Studio refused it, so nothing changed.", again: nil))
    }

    /// The library's side of a lift: the recorded call apart from the signature, under a signature that is over this lift alone.
    @Test func aLiftIsSignedByItself() throws {
        let recording = try lift("two_denials_of_the_same_computers")
        let pressed = try pressed(.lift, recording)
        let reply = try JSONSerialization.data(withJSONObject: S.object(recording, "prepare", "reply"))
        let lift = try PreparedRecords(reply, action: .lift, pressed: pressed.records, place: .init(thisComputer: nil, fonsos: .known([])))
        guard case let .lifts(lines, rows, computers, refusals) = lift.contents else { return #expect(Bool(false)) }
        // Each line with whom it's about, which is everybody here.
        #expect(rows.count == 3 && rows.allSatisfy { $0.holder == nil && $0.subject.name.id == "connection:gmail-1" })
        #expect(lines.map(\.text) == ["No Fonso may send email with Gmail to press@example.com.",
            "No Fonso may send email with Gmail to news@example.com.", "No Fonso may send email with Gmail to sales@example.com."])
        #expect(computers == nil && Set(refusals) == Set(pressed.records.map(\.id)))
        let toSign = try lift.prepare(nowMs: 12_000, clock: .phone, key: SignedPhone.fingerprint)
        let says = try BatchFixtures.object(toSign.bytes)
        #expect(says["kind"] as? String == "fleet-signature/v1" && says["digests"] == nil && toSign.digests.count == 1)
        let publish = try toSign.publish(signature: SignedPhone.signatures(over: toSign.bytes).small, publicKey: SignedPhone.publicKey)
        var wanted = try S.unsigned(S.object(recording, "publish", "params"))
        wanted["subject_names"] = try S.object(recording, "prepare", "reply", "subject_names")
        #expect(try S.unsigned(BatchFixtures.object(Data(publish.params.utf8))) as NSDictionary == wanted as NSDictionary)
    }

    /// Neither two lifts at once nor a lift in place of a confirmation gets as far as a signature.
    @Test func aListNeverHasALiftInIt() throws {
        let two = try lift("denials_of_other_computers")
        let reply = try JSONSerialization.data(withJSONObject: S.object(two, "prepare", "reply"))
        for action in [PreparedRecords.Action.lift, .confirm] {
            #expect(throws: Refusal.self) {
                try PreparedRecords(reply, action: action, pressed: pressed(.lift, two).records, place: .init(thisComputer: nil, fonsos: .known([])))
            }
        }
        // A confirmation and a lift in one reply.
        let confirmation = try recording("one_permission")
        var mixed = try S.object(confirmation, "prepare", "reply")
        mixed["records"] = try S.objects(mixed, "records") + S.objects(two, "prepare", "reply", "records").prefix(1)
        let records = try pressed(.confirm, confirmation).records + pressed(.lift, two).records.prefix(1)
        let data = try JSONSerialization.data(withJSONObject: mixed)
        #expect(throws: Refusal.self) { try PreparedRecords(data, action: .confirm, pressed: records, place: .init(thisComputer: nil, fonsos: .known([]))) }
    }

    /// The whole way of a lift. The bytes are those from before the check, also when the person takes some seconds for it.
    @Test(arguments: [0, 7, 45] as [TimeInterval])
    func aLiftSendsTheRecordedCall(seconds: TimeInterval) async throws {
        let recording = try S.singleLift(), list = try S.page(for: recording)
        let phone = SigningPhone()
        phone.takes(seconds)
        let signing = try await phone.press(recording, on: list)
        #expect(signing.canSign && phone.sentences(signing) == ["No Fonso may send email with Gmail to anna@example.com."])
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try await phone.say(yes: signing)
        #expect(signing.stage == .done)
        try await expectSent(recording, from: phone)
        #expect(try phone.shown("no-3").sent == "Sent. Waiting for the computers to apply it.")
    }

    @Test func aConfirmationKeepsItsBytesWhileThePersonTakesTheirTime() async throws {
        for name in ["one_permission", "two_records"] {
            let recording = try recording(name), list = try S.page(for: recording)
            let phone = SigningPhone()
            phone.takes(23)
            let signing = try await phone.press(recording, on: list)
            try await phone.list(list, list)
            await phone.client.script(.fleetRecordPublish, try S.answer(recording))
            try await phone.say(yes: signing)
            #expect(signing.stage == .done, "\(name)")
            try await expectSent(recording, from: phone)
        }
    }

    /// The one call that went out is the recorded one, and its signature is over the recorded text.
    private func expectSent(_ recording: S.Object, from phone: SigningPhone) async throws {
        let sent = await phone.published()
        try #require(sent.count == 1)
        var wanted = try S.unsigned(S.object(recording, "publish", "params"))
        wanted["subject_names"] = try S.object(recording, "prepare", "reply", "subject_names")
        #expect(try S.unsigned(sent[0]) as NSDictionary == wanted as NSDictionary)
        #expect(phone.phone.approvalMaker.signatures == 1)
        for text in try #require(sent[0]["containers_b64url"] as? [String]) {
            let container = try S.decoded(text)
            let signature = try Self.bytes(container["signature"])
            let digest = try Hex.lowercase(Data(SHA256.hash(data: S.canonical(S.object(container, "record")))))
            let signed = try S.objects(recording, "publish", "signed").first {
                $0["record_digest"] as? String == digest || ($0["digests"] as? [String])?.contains(digest) == true
            }
            let bytes = try Self.bytes(signed?["text_b64url"])
            #expect(SecretSignature.isValid(signature, for: bytes, publicKey: SignedPhone.publicKey))
        }
    }

    private static func bytes(_ encoded: Any?) throws -> Data {
        let text = try #require(encoded as? String)
        return try #require(Base64URL.decode(text))
    }

    /// Only this phone's own names stand alone. With none known, each Fonso has its id in the sentence.
    @Test(arguments: [
        ([:], "Cedar ‹agent-cedar› may send email with Gmail to anna@example.com."),
        (["agent-other": "Cedar"], "Cedar ‹agent-cedar› may send email with Gmail to anna@example.com."),
        (["agent-cedar": "Birch"], "Birch may send email with Gmail to anna@example.com."),
    ] as [([String: String], String)])
    func aFonsoIsNamedAsThisPhoneKnowsIt(known: [String: String], line: String) async throws {
        let phone = SigningPhone(knows: known)
        let signing = try await phone.press(recording("one_permission"))
        #expect(phone.sentences(signing) == [line] && signing.canSign)
    }

    // MARK: What must never be signed or sent

    /// The record has a row that the list doesn't: nobody has pressed on that.
    @Test func aRecordWithAnotherRowIsNotShown() async throws {
        let recording = try recording("several_rows_of_one_record")
        let list = try S.page(for: recording)
        let rows = try S.objects(S.objects(list, "modules")[0], "grants")
        let phone = SigningPhone()
        try await phone.open(S.page([rows[0]]))
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(S.object(recording, "prepare", "reply")))
        let signing = try #require(phone.page.signing(.confirm, [phone.row("mail-2-agent-cedar")]))
        await signing.prepare()
        #expect(signing.stage == .stopped("This can't be read whole. Update Alfonso.", again: nil))
        #expect(signing.content == nil && !signing.canSign)
    }

    /// One row was pressed and its record has two: both stand on the sheet, and it says why.
    @Test func everyRowOfTheRecordStandsOnTheSheet() async throws {
        let recording = try recording("several_rows_of_one_record")
        let phone = SigningPhone()
        try await phone.open(S.page(for: recording))
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(S.object(recording, "prepare", "reply")))
        let signing = try #require(phone.page.signing(.confirm, [phone.row("mail-2-agent-marble")]))
        await signing.prepare()
        #expect(phone.sentences(signing) == ["Cedar may send email with Gmail to anna@example.com.",
                                             "Marble may send email with Gmail to anna@example.com."])
        #expect(signing.content?.belongsTogether == true && signing.canSign)
    }

    /// The yes is for what the button was drawn with.
    @Test func aYesToOtherSentencesSignsNothing() async throws {
        let phone = SigningPhone()
        let signing = try await phone.press(recording("one_permission"))
        let other = try #require(signing.content)
        let shorter = PermissionSigning.Content(parts: [], belongsTogether: other.belongsTogether)
        await signing.confirm(shorter, reason: "Confirm this permission?")
        #expect(phone.phone.approvalMaker.signatures == 0 && signing.stage == .ready)
        #expect(await phone.published().isEmpty)
    }

    /// The list is read again after the check. If anything about the rows is different then, nothing goes out.
    @Test(arguments: ["digest", "end", "computers", "gone", "no longer waits", "another row"])
    func rowsThatChangedAfterTheSheetAreNotSent(change: String) async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        var row = try S.objects(S.objects(list, "modules")[0], "grants")[0]
        var fleet = try S.object(row, "fleet")
        var rows: [S.Object] = []
        switch change {
        case "digest": fleet["record_digest"] = String(repeating: "a", count: 64)
        case "end": row["expires_at_ms"] = 9_000_000
        case "computers": fleet["computers"] = Array(try S.objects(fleet, "computers").prefix(1))
        case "no longer waits": row["waiting"] = nil
        case "another row":
            var second = row, its = fleet
            its["row_key"] = "agent:agent-marble|connection:connection:gmail-1|email:exact:anna@example.com"
            (second["id"], second["fleet"]) = ("another", its)
            rows.append(second)
        default: break
        }
        row["fleet"] = fleet
        if change != "gone" { rows.append(row) }
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(S.page(rows, version: "w"), S.page(rows, version: "w"))
        try await phone.say(yes: signing)
        #expect(phone.phone.approvalMaker.signatures == 1)
        #expect(await phone.published().isEmpty)
        #expect(signing.stage == .stopped("This changed in the meantime.", again: nil) && !signing.isUnsettled)
    }

    /// How far a computer is with the record isn't part of what is signed.
    @Test func aComputerThatMovedOnIsNoChange() async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        var row = try S.objects(S.objects(list, "modules")[0], "grants")[0]
        var fleet = try S.object(row, "fleet")
        fleet["computers"] = try S.objects(fleet, "computers").map { $0.merging(["state": "applied"]) { $1 } }
        row["fleet"] = fleet
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(S.page([row], version: "w"), S.page([row], version: "w"))
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try await phone.say(yes: signing)
        #expect(signing.stage == .done)
    }

    /// With both keys on the computer, the one that asks nobody still signs none of this.
    @Test func theTapKeyNeverSignsHere() async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        try await phone.phone.register()
        try await phone.phone.registerTapKey()
        let before = phone.phone.approvalMaker.signatures
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try await phone.say(yes: signing)
        #expect(phone.phone.approvalMaker.signatures == before + 1)
        let container = try S.decoded((await phone.published().first?["containers_b64url"] as? [String])?.first)
        #expect(try S.object(container, "signer") as NSDictionary == ["key": "device", "fingerprint": ChoicePhone.key] as NSDictionary)

        // The tap key alone isn't enough.
        let other = SigningPhone()
        let waiting = try await other.press(recording, on: list)
        other.phone.registry.sessionEnded(computerID: ConfigConsentClient.sampleComputer)
        #expect(waiting.blocker == .keyNotKnown && !waiting.canSign)
        try await other.say(yes: waiting)
        #expect(other.phone.approvalMaker.signatures == 0)
        #expect(await other.published().isEmpty)
    }

    @Test func aPhoneWithoutAPasscodeCantSign() async throws {
        let phone = SigningPhone(passcode: false)
        let signing = try await phone.press(recording("one_permission"))
        #expect(signing.blocker == .noPasscode && !signing.canSign)
    }

    // MARK: Lost and refused

    @Test func aLostAnswerIsReadFromTheTransport() async throws {
        let recording = try recording("two_records"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, .lost)
        // The next request but one: the list is read again before.
        let effect = await phone.client.requests.count + 1
        await phone.client.record(effect: "effect-\(effect)", try JSONSerialization.data(withJSONObject: ["result": S.object(recording, "publish", "reply")]))
        try await phone.say(yes: signing)
        #expect(signing.stage == .done)
        #expect(await phone.published().count == 1 && phone.phone.approvalMaker.signatures == 1)
    }

    /// Nobody knows what became of it: the same containers once more, and no second signature, also not after the person has
    /// closed the sheet and presses again.
    @Test func whatIsSentAgainIsTheSame() async throws {
        let recording = try recording("two_records"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list, list, list)
        for _ in 0..<2 { await phone.client.script(.fleetRecordPublish, .lost) }
        try await phone.say(yes: signing)
        #expect(signing.stage == .stopped("Couldn't confirm that Studio has it.", again: .send))
        #expect(await phone.published().count == 2)

        let again = try #require(phone.page.signing(.confirm, phone.rows))
        #expect(again === signing && again.isUnsettled)
        // It asks the computer for nothing new.
        await again.prepare()
        #expect(await phone.client.calls(.permissionsPrepare).count == 1)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        await again.sendAgain()
        #expect(again.stage == .done && phone.phone.approvalMaker.signatures == 1)
        let sent = await phone.published()
        #expect(sent.count == 3 && Set(sent.map { $0 as NSDictionary }).count == 1)
    }

    @Test func aDeclinedCheckSignsNothing() async throws {
        let phone = SigningPhone()
        let signing = try await phone.press(recording("one_permission"))
        phone.phone.approvalMaker.signingRefusal = .authenticationRefused
        try await phone.say(yes: signing)
        #expect(signing.stage == .ready && signing.canSign)
        #expect(signing.notices == ["Not confirmed. \(VerificationWords.incomplete)"])
        #expect(await phone.published().isEmpty)
    }

    /// Rows that changed are left out and said, and the others go on.
    @Test func theOthersGoOnWhenOneHasChanged() async throws {
        let both = try recording("two_records"), one = try recording("one_permission")
        let phone = SigningPhone(), list = try S.page(for: both)
        try await phone.open(list)
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(
            ["outcome": "refused", "code": "row_changed", "targets": [["module": "plexus", "id": "mail-3-agent-marble"]]]))
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(S.object(one, "prepare", "reply")))
        try await phone.list(S.page(for: one, version: "w"))
        let signing = try #require(phone.page.signing(.confirm, ["mail-1-agent-cedar", "mail-3-agent-marble"].map(phone.row)))
        await signing.prepare()
        #expect(signing.changed == 1 && signing.canSign)
        #expect(phone.sentences(signing) == ["Cedar may send email with Gmail to anna@example.com."])
        #expect(try await phone.client.calls(.permissionsPrepare).last.map { $0 as NSDictionary } == S.object(one, "prepare", "params") as NSDictionary)
        #expect(!phone.rows.contains { $0.grant.id == "mail-3-agent-marble" }, "the page is the one from after the change")
    }

    @Test(arguments: [("prepare_outdated_digest", "This changed in the meantime.", PermissionSigning.Again?.none),
                      ("module_unreachable", "Service Connections on Studio doesn't answer.", .prepare),
                      ("not_a_provider", "Service Connections on Studio no longer manages permissions.", nil)])
    func aRefusalSaysWhatItIs(name: String, line: String, again: PermissionSigning.Again?) async throws {
        let recording = try recording("one_permission"), phone = SigningPhone(), list = try S.page(for: recording)
        try await phone.open(list)
        try await phone.list(list)
        let reply = name.hasPrefix("prepare_") ? try S.object(S.file("refusals"), name, "reply")
            : ["outcome": "refused", "code": name, "targets": [["module": "plexus", "id": "mail-1-agent-cedar"]]]
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(reply))
        let signing = try #require(phone.page.signing(.confirm, phone.rows))
        await signing.prepare()
        #expect(signing.stage == .stopped(line, again: again))
    }

    /// Every recorded refusal is one that the app reads, and none is taken for something to sign.
    @Test func everyRecordedRefusalIsRead() throws {
        var read = 0
        for (name, value) in try S.file("refusals") where name.hasPrefix("prepare_") {
            guard let reply = (value as? S.Object)?["reply"] else { continue }
            let data = try JSONSerialization.data(withJSONObject: reply)
            guard case let .refused(code, rows) = try PermissionsPrepare.reply(from: data) else { return #expect(Bool(false), "\(name)") }
            #expect(!code.isEmpty && !rows.isEmpty, "\(name)")
            read += 1
        }
        #expect(read == 7)
    }

    /// Another phone was faster: the first confirmation stays, and it's the same permission.
    @Test func theSameConfirmationFromAnotherPhoneIsTaken() throws {
        let second = try S.object(recording("one_permission"), "confirmed_on_a_second_device", "publish", "reply")
        let body = try JSONSerialization.data(withJSONObject: second)
        let own = (id: "f2ee98acd57d4b162187ef7065368cbb", digest: String(repeating: "a", count: 64))
        #expect(PermissionsPrepare.taken([own], body) == [0])
        #expect(PermissionsPrepare.taken([(id: "9381118106c5b01f25e16195978b5321", digest: own.digest), own], body) == [1])
        #expect(PermissionsPrepare.taken([], body).isEmpty && PermissionsPrepare.taken([own], Data("{}".utf8)).isEmpty)
    }

    /// An answer that names the record in another way than the contract has it proves nothing.
    @Test(arguments: [#"{"state":"something_new"}"#, #"{"state":null}"#, #"{"record_digest":"00"}"#, #"{"id":"00"}"#])
    func anAnswerInAnotherFormProvesNothing(members: String) throws {
        let answer = try S.objects(recording("one_permission"), "publish", "reply", "records")[0]
        let own = (id: try #require(answer["id"] as? String), digest: try #require(answer["record_digest"] as? String))
        func taken(_ records: [S.Object]) throws -> Set<Int> {
            PermissionsPrepare.taken([own], try JSONSerialization.data(withJSONObject: ["records": records]))
        }
        #expect(try taken([answer]) == [0])
        #expect(try taken([answer.merging(BatchFixtures.object(Data(members.utf8))) { $1 }]).isEmpty)
        #expect(try taken([answer, answer]).isEmpty)
    }

    // MARK: What the person saw

    /// The row under this name isn't the one that the person pressed on any more, also after "Try again".
    @Test(arguments: ["digest", "end", "words"], [false, true])
    func aRowThatChangedAfterThePressIsNotPrepared(change: String, triesAgain: Bool) async throws {
        let recording = try recording("one_permission")
        let phone = SigningPhone(), list = try S.page(for: recording)
        try await phone.open(list)
        let signing = try #require(phone.page.signing(.confirm, phone.rows))
        if triesAgain {
            await phone.client.script(.permissionsPrepare, .lost)
            await signing.prepare()
            #expect(signing.stage == .stopped("Couldn't reach Studio.", again: .prepare))
        }
        try await phone.list(S.changing(list) { row in
            switch change {
            case "digest": row["fleet"] = try S.object(row, "fleet").merging(["record_digest": String(repeating: "a", count: 64)]) { $1 }
            case "end": row["expires_at_ms"] = 9_000_000
            default: row["scope_label"] = "Sending email to anybody"
            }
        })
        await phone.page.reload()
        let before = await phone.client.calls(.permissionsPrepare).count
        await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(S.object(recording, "prepare", "reply")))
        await signing.prepare()
        #expect(signing.stage == .stopped("This changed in the meantime.", again: nil) && signing.changed == 1)
        #expect(await phone.client.calls(.permissionsPrepare).count == before)
    }

    /// Whose refusal goes away is what the signed bytes say. The list's row calls it Cedar's.
    @Test func whoAsksAgainComesFromTheBytes() async throws {
        let recording = try S.singleLift(), phone = SigningPhone()
        let lie = try S.changing(S.page(for: recording)) { row in
            row["holder"] = ["kind": "agent", "agent_id": "agent-cedar"]
            row["agent_id"] = "agent-cedar"
        }
        let signing = try await phone.press(recording, on: lie)
        #expect(signing.content?.who == .everybody)
        #expect(signing.content?.parts[0].sentences[0].exactID == "connection:gmail-1")

        for (agents, known, who) in [
            (["agent-cedar"], ["agent-cedar": "Cedar"], PermissionSigningWords.Who.fonso("Cedar")),
            (["agent-cedar"], [:], .fonso("Juniper ‹agent-cedar›")),
            (["agent-cedar"], ["agent-other": "Juniper"], .fonso("Juniper ‹agent-cedar›")),
            (["agent-cedar", "agent-marble"], ["agent-cedar": "Cedar", "agent-marble": "Marble"], .fonsos(2)),
        ] {
            let phone = SigningPhone(knows: known)
            let signing = try await phone.press(S.lift(for: agents))
            #expect(signing.content?.who == who, "\(agents) \(known) \(signing.stage)")
        }
    }

    /// The order in which a computer names the others says nothing.
    @Test func anotherOrderOfTheComputersIsNoChange() async throws {
        let recording = try recording("several_rows_of_one_record"), list = try S.page(for: recording)
        func turned(_ page: S.Object, _ index: Int) throws -> S.Object {
            try S.changing(page, row: index) { row in
                var fleet = try S.object(row, "fleet")
                fleet["computers"] = Array(try S.objects(fleet, "computers").reversed())
                row["fleet"] = fleet
            }
        }
        let phone = SigningPhone()
        // The two rows of the record differ in it, too.
        let signing = try await phone.press(recording, on: turned(list, 1))
        #expect(signing.canSign)
        try await phone.list(turned(list, 0), list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        try await phone.say(yes: signing)
        #expect(signing.stage == .done)
        #expect(await phone.published().count == 1)
    }

    /// A record is signed as a whole. With a row in it that can't be, or with rows from before their service went off, there's no button.
    @Test func onlyAWholeRecordFromALiveReadingHasAButton() async throws {
        let list = try S.page(for: recording("several_rows_of_one_record")), rows = try S.rows(list)
        let phone = SigningPhone()
        try await phone.open(list)
        #expect(phone.rows.count == 2 && phone.rows.allSatisfy { phone.page.signingAction(for: $0) == .confirm })
        let off: S.Object = ["module": "plexus", "status": "unreachable", "last_read": ["grants": rows, "read_at_ms": 9_000]]
        for page in [
            try S.changing(list, row: 1) { ($0["waiting"], $0["stopped_by"]) = (nil, "no-1") },
            try S.changing(list, row: 1) { $0["fleet"] = try S.object($0, "fleet").merging(["computers": []]) { $1 } },
            ["version": "off", "modules": [off]],
        ] {
            try await phone.list(page)
            await phone.page.reload()
            #expect(phone.rows.count == 2 && phone.page.waiting(among: phone.rows).isEmpty)
            #expect(phone.rows.allSatisfy { phone.page.signingAction(for: $0) == nil })
            #expect(phone.page.signing(.confirm, phone.rows) == nil)
        }
    }

    /// What waits here can be in force elsewhere, so the person can always end it.
    @Test func aWaitingRowCanStillBeRevoked() async throws {
        let phone = SigningPhone()
        try await phone.open(S.listed("with_the_feature"))
        let row = try phone.shown("mail-1-agent-cedar")
        #expect(row.signing == .confirm && row.canRevoke)
        #expect(try !phone.shown("no-2").canRevoke)
    }

    /// A refusal that this app can't take back says so.
    @Test func aRefusalWithoutAReadableRecordSaysSo() async throws {
        let phone = SigningPhone()
        try await phone.open(S.changing(S.page(for: S.singleLift())) { row in
            row["fleet"] = try S.object(row, "fleet").merging(["record_digest": 7]) { $1 }
        })
        let row = try phone.shown("no-3")
        #expect(row.signing == nil && !row.canRevoke && row.hold == "This can't be read whole. Update Alfonso.")
    }

    // MARK: The press

    @Test func aPressIsTakenOnce() async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        let content = try #require(signing.content)
        #expect(signing.take(content) && signing.stage == .verifying)
        #expect(!signing.take(content), "the second tap")
        // Another press on the row meanwhile finds the same one.
        #expect(phone.page.signing(.confirm, phone.rows) === signing)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, try S.answer(recording))
        await signing.sign(reason: "Confirm this permission?")
        #expect(signing.stage == .done && phone.phone.approvalMaker.signatures == 1)
    }

    /// The person has gone back before the system could ask.
    @Test(arguments: [true, false]) func nobodyIsAskedWithoutTheSheet(cancelled: Bool) async throws {
        let phone = SigningPhone()
        let signing = try await phone.press(recording("one_permission"))
        #expect(signing.take(try #require(signing.content)))
        if !cancelled { signing.isShown = { false } }
        let work = Task { await signing.sign(reason: "Confirm this permission?") }
        if cancelled { work.cancel() }
        await work.value
        #expect(phone.phone.approvalMaker.signatures == 0 && phone.phone.approvalMaker.ownerChecks.asked == 0)
        #expect(signing.stage == .ready && !signing.isOpen)
        #expect(await phone.published().isEmpty)
    }

    // MARK: What became of it

    /// One try whose answer is lost, and then the list as `next`.
    private func lost(_ recording: S.Object, then next: S.Object?...) async throws -> (SigningPhone, PermissionSigning) {
        let phone = SigningPhone(), list = try S.page(for: recording)
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list)
        for page in next.compactMap(\.self) { try await phone.list(page) }
        await phone.client.script(.fleetRecordPublish, .lost)
        try await phone.say(yes: signing)
        return (phone, signing)
    }

    /// A row that isn't there any more, or can't be read, has many reasons. None of them says that the computer has the records.
    @Test(arguments: ["unreachable", "last read", "incomplete", "one row gone", "revoked", "stopped", "twice"])
    func whatIsMissingInTheListProvesNothing(change: String) async throws {
        let recording = try recording("two_records"), list = try S.page(for: recording), rows = try S.rows(list)
        let next: S.Object = switch change {
        case "unreachable": ["version": "w", "modules": [["module": "plexus", "status": "unreachable"]]]
        case "last read": ["version": "w", "modules": [["module": "plexus", "status": "unreachable",
                                                         "last_read": ["grants": [], "read_at_ms": 9_000]]]]
        case "incomplete": ["version": "w", "modules": [["module": "plexus", "status": "ok", "grants": [], "incomplete": true]]]
        case "one row gone": S.page([rows[0]], version: "w")
        case "revoked": try S.changing(list) { $0["revoke"] = ["scope": "this_computer"] }
        case "stopped": try S.changing(list) { ($0["waiting"], $0["stopped_by"]) = (nil, "no-1") }
        default: S.page([rows[0], rows[0], rows[1]], version: "w")
        }
        let (phone, signing) = try await lost(recording, then: next)
        #expect(signing.stage == .stopped("Couldn't confirm that Studio has it.", again: .send))
        #expect(signing.isUnsettled && phone.page.sentRecords.isEmpty)
        #expect(await phone.published().count == 1, "nothing goes out for rows that aren't the ones on the sheet")

        // The new records in the list prove it, and nothing is sent or signed again.
        try await phone.list(S.confirmed(recording), S.confirmed(recording))
        await signing.sendAgain()
        #expect(signing.stage == .done && phone.page.sentRecords.count == 2)
        #expect(await phone.published().count == 1 && phone.phone.approvalMaker.signatures == 1)
    }

    /// Of two records the computer has one: that one is said, and the other stays open.
    @Test func eachRecordIsProvenByItself() async throws {
        let recording = try recording("two_records")
        let (phone, signing) = try await lost(recording, then: S.confirmed(recording, only: [0]))
        let old = try S.objects(recording, "prepare", "params", "targets").compactMap { $0["record_digest"] as? String }
        #expect(Set(phone.page.sentRecords.keys.map(\.digest)) == [old[0]])
        #expect(phone.page.sentRecords.keys.allSatisfy { $0.computerID == ConfigConsentClient.sampleComputer })
        #expect(signing.isUnsettled && signing.stage == .stopped("Couldn't confirm that Studio has it.", again: .send))
    }

    /// A refusal that is gone from a whole list was taken back. Before anything was sent the same list means that it changed.
    @Test func aLiftIsProvenByTheRefusalThatIsGone() async throws {
        let recording = try S.singleLift(), gone = S.page([], version: "gone")
        let (phone, signing) = try await lost(recording, then: gone, gone)
        #expect(signing.stage == .done && phone.page.sentRecords.count == 1)
        let other = SigningPhone()
        let early = try await other.press(recording)
        try await other.list(gone)
        try await other.say(yes: early)
        #expect(early.stage == .stopped("This changed in the meantime.", again: nil))
        #expect(await other.published().isEmpty && other.page.sentRecords.isEmpty)
    }

    /// After a try that may have arrived, no later end of another one says that nothing was sent or changed.
    @Test(arguments: ["no list", "refused", "not reached"])
    func aTryThatMayHaveArrivedIsNeverForgotten(end: String) async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list)
        await phone.client.script(.fleetRecordPublish, .lost)
        switch end {
        case "refused":
            try await phone.list(list, list)
            await phone.client.script(.fleetRecordPublish, .refusal("elicitation_invalid_request"))
        case "not reached":
            try await phone.list(list)
            await phone.client.onNextRequest(.fleetRecordPublish) {
                phone.phone.registry.sessionEnded(computerID: ConfigConsentClient.sampleComputer)
            }
        default: break
        }
        try await phone.say(yes: signing)
        #expect(signing.stage == .stopped(end == "refused" ? "Studio refused it this time. It may already have it from an earlier try."
            : "Couldn't confirm that Studio has it.", again: .send))
        #expect(signing.isUnsettled && phone.phone.approvalMaker.signatures == 1)
    }

    @Test func aFirstRefusalChangedNothing() async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, .refusal("elicitation_invalid_request"))
        try await phone.say(yes: signing)
        #expect(signing.stage == .stopped("Studio refused it, so nothing changed.", again: nil) && !signing.isUnsettled)
        #expect(phone.page.sentRecords.isEmpty)
    }

    /// The computer has something else under this id, or the same from another phone. Only its list says which.
    @Test func aConflictIsSettledByTheList() async throws {
        let recording = try recording("two_records"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        try await phone.list(list, list)
        await phone.client.script(.fleetRecordPublish, .refusal("elicitation_request_conflict"))
        try await phone.say(yes: signing)
        #expect(signing.stage == .stopped("Couldn't confirm that Studio has it.", again: .send))
        #expect(signing.isUnsettled && phone.page.sentRecords.isEmpty)
        try await phone.list(S.confirmed(recording), S.confirmed(recording))
        await signing.sendAgain()
        #expect(signing.stage == .done && phone.page.sentRecords.count == 2)
        #expect(await phone.published().count == 1)
    }

    /// Records that the old key has signed can't go out any more. The press ends, and the next one is a new one.
    @Test(arguments: [false, true]) func aChangedKeyEndsThePress(mayBeThere: Bool) async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        if mayBeThere {
            try await phone.list(list)
            await phone.client.script(.fleetRecordPublish, .lost)
        }
        // The next reading of the list fails.
        try await phone.say(yes: signing)
        #expect(signing.stage == .stopped(mayBeThere ? "Couldn't confirm that Studio has it."
            : "Couldn't reach Studio, so nothing was sent.", again: .send))
        try await phone.phone.changeApprovalKey()
        try await phone.list(list)
        await signing.sendAgain()
        #expect(signing.stage == .stopped(mayBeThere ? "This phone's approval key has changed. Studio may already have this. "
            + "If it still waits in a moment, please confirm it again."
            : "This phone's approval key has changed, so nothing was sent. Please confirm it again.", again: nil))
        #expect(!signing.isUnsettled)
        #expect(await phone.published().count == (mayBeThere ? 1 : 0))
        let next = try #require(phone.page.signing(.confirm, phone.rows))
        #expect(next !== signing)
    }

    /// After a week the computer takes these records no more.
    @Test(arguments: [false, true]) func recordsThatAreTooLateAreLetGo(mayBeThere: Bool) async throws {
        let recording = try recording("one_permission"), list = try S.page(for: recording)
        let phone = SigningPhone()
        let signing = try await phone.press(recording, on: list)
        if mayBeThere {
            try await phone.list(list)
            await phone.client.script(.fleetRecordPublish, .lost)
        }
        try await phone.say(yes: signing)
        phone.pass(8 * 86_400)
        try await phone.list(list)
        await signing.sendAgain()
        #expect(signing.stage == .stopped(mayBeThere ? "It's too late to send this again. Studio may already have it."
            : "It's too late to send this, so nothing was sent. Please confirm it again.", again: nil))
        #expect(!signing.isUnsettled)
    }

    // MARK: Many

    @Test(arguments: ["unreadable", "too large"]) func manyThatDontGoTogetherAreConfirmedOneByOne(why: String) async throws {
        let recording = try recording("two_records"), phone = SigningPhone()
        try await phone.open(S.page(for: recording))
        if why == "too large" {
            await phone.client.script(.permissionsPrepare, .refusal("elicitation_request_too_large"))
        } else {
            var reply = try S.object(recording, "prepare", "reply")
            reply["records"] = Array(try S.objects(reply, "records").prefix(1))
            await phone.client.script(.permissionsPrepare, try ChoiceSamples.framed(reply))
        }
        let signing = try #require(phone.page.signing(.confirm, phone.rows))
        await signing.prepare()
        #expect(signing.stage == .stopped("These can't be confirmed together. Confirm them one by one.", again: nil))
    }

    @Test func onePressTakesSixtyFour() async throws {
        let row = try S.objects(S.objects(S.page(for: recording("one_permission")), "modules")[0], "grants")[0]
        let rows = try (0..<80).map { index in
            var row = row, fleet = try S.object(row, "fleet")
            row["id"] = String(format: "mail-%02d", index)
            fleet["record_digest"] = String(format: "%064x", index)
            fleet["grant_id"] = String(format: "%032x", index)
            row["fleet"] = fleet
            return row
        }
        let phone = SigningPhone()
        try await phone.open(S.page(rows))
        let waiting = try #require(phone.page.waiting(among: phone.rows).first)
        #expect(waiting.rows.count == 80 && waiting.taken.count == 64 && waiting.covered == 64)
        #expect(PermissionSigningWords.confirm(64, of: 80) == "Confirm 64 of 80" && PermissionSigningWords.confirm(4, of: 4) == "Confirm all 4")
        await phone.client.script(.permissionsPrepare, .lost)
        let signing = try #require(phone.page.signing(.confirm, waiting.taken, among: waiting.rows))
        #expect(signing.left == 16)
        await signing.prepare()
        #expect((await phone.client.calls(.permissionsPrepare)[0]["targets"] as? [Any])?.count == 64)
        #expect(signing.stage == .stopped("Couldn't reach Studio.", again: .prepare))
    }

    // MARK: Helpers

    private func pressed(_ action: PreparedRecords.Action, _ recording: S.Object) throws -> PressedRecords {
        let list = try JSONSerialization.data(withJSONObject: S.page(for: recording))
        guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: list) else { throw CocoaError(.fileReadCorruptFile) }
        let ids = try S.objects(recording, "prepare", "params", "targets").compactMap { $0["id"] as? String }
        return try #require(PressedRecords.read(action, ids.map { .init(module: "plexus", id: $0) }, in: modules))
    }
}
