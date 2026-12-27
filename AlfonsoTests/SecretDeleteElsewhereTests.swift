import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The vault's recorded deletions of a password saved on another computer, copied byte for byte. The recording is a preview
/// (`-pretag`) that the vault may still change, so it is read from the source folder. One vault, Cedar, lists a `sudo` of its own
/// and one of another computer, which has two synced versions.
enum DeleteElsewhereSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-delete-elsewhere-v1")
    /// The SHA-256 of `SHA256SUMS` itself, which lists the other files.
    static let sumsSHA256 = "6220d2e37b817b31052958af207a78ec4805cf193e14b7de29e88ad3bc4909bf"

    static let cedar = "fed-computer:00000000000000000000000000000011"
    static let issuedAt = Date(timeIntervalSince1970: 1_700_000_000)

    /// The recorded deletions that went through, each with the device that signed it.
    static let granted = [
        ("forwarded_android", "00000000000000000000000000000031"), ("fleet_android", "00000000000000000000000000000031"),
        ("forwarded_paired_desktop", "00000000000000000000000000000044"), ("fleet_paired_desktop", "00000000000000000000000000000044"),
        ("unreachable_named_target", "00000000000000000000000000000011"), ("unpaired_unnamed_target", "00000000000000000000000000000011"),
    ]

    typealias Object = [String: Any]

    static func object(_ group: String, _ name: String) throws -> Object {
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("samples.json"))) as? Object)
        return try #require((root[group] as? Object)?[name] as? Object, "\(name): no such case")
    }

    /// One recorded request with the vault's reply.
    struct Exchange {
        let params: Object
        var result: Object

        init(_ sample: Object, _ name: String) throws {
            let exchange = try #require(sample[name] as? Object, "no \(name)")
            params = try #require((exchange["request"] as? Object)?["params"] as? Object)
            result = try #require((exchange["body"] as? Object)?["result"] as? Object)
        }

        /// The reply as the transport hands it to the phone.
        func text() throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self) }

        /// The request in the phone's bytes. The recorder named the items in the other order, which the vault takes, too.
        func request() throws -> Data {
            var sorted = params
            sorted["items"] = try #require(params["items"] as? [Object])
                .sorted { ($0["item_id"] as? String ?? "") < ($1["item_id"] as? String ?? "") }
            return try #require(SecretCanonicalJSON.encode(sorted))
        }

        /// The reply with other statement bytes.
        func carrying(_ statement: Data) -> Exchange {
            var copy = self
            copy.result["statement_b64url"] = Base64URL.encode(statement)
            return copy
        }

        /// A list with the second version of the other computer's password at `version`.
        func list(secondVersion version: Int) throws -> Exchange {
            var copy = self
            var computers = try #require(result["programs_elsewhere"] as? [Object])
            var secrets = try #require(computers[0]["secrets"] as? [Object])
            var items = try #require((secrets[0]["sync"] as? Object)?["items"] as? [Object])
            items[1]["version"] = version
            secrets[0]["sync"] = ["items": items]
            computers[0]["secrets"] = secrets
            copy.result["programs_elsewhere"] = computers
            return copy
        }
    }

    static func item(_ last: String, _ version: Int64) -> SecretDeleteStatement.Item {
        .init(itemID: String(repeating: "0", count: 30) + last, version: version)
    }

    /// The reply of a vault that has drawn up the statement for `password`.
    static func reply(for password: SecretPasswordElsewhere, from vault: String) throws -> Data {
        let statement: Object = [
            "v": "ck-secret-delete-statement/v3", "request_id": "01HF7YAT000000000000000001", "member_id": vault,
            "secret": ["kind": "local_program", "name": password.name, "computer": password.memberID],
            "items": password.items.map { ["item_id": $0.itemID, "version": $0.version] as Object }, "all_computers": true,
            "request_expires_at_ms": 1_700_000_600_000,
        ]
        let bytes = try #require(SecretCanonicalJSON.encode(statement))
        return try JSONSerialization.data(withJSONObject: [
            "status": "approval_required", "request_id": "01HF7YAT000000000000000001", "statement_b64url": Base64URL.encode(bytes),
            "expires_at_ms": 1_700_000_600_000,
        ] as Object)
    }
}

/// Deleting a password of another computer from the Secrets page.
@MainActor
struct SecretDeleteElsewhereTests {
    private typealias Samples = DeleteElsewhereSamples

    /// The page over Cedar, which is the only paired computer.
    @MainActor private struct Rig {
        let vault: SecretFakeVault
        let client: VaultAccessTestClient
        let maker = SoftwareApprovalKeyMaker()
        let page: SecretsViewModel

        init(device: String = Samples.granted[0].1, provides: Set<String> = ["secret-delete-elsewhere/v1"]) async {
            let vault = SecretFakeVault(computerID: String(repeating: "a", count: 64), memberID: Samples.cedar, standingReplies: [
                "secret.deposit_keys": .body(#"{"member_id":"\#(Samples.cedar)","keys":[]}"#),
                "secret.home": .body(#"{"home":true,"home_member_id":"\#(Samples.cedar)"}"#),
            ])
            await vault.provide(provides)
            let client = VaultAccessTestClient(vault)
            let session = SecretVaultSession(
                client: client, keyStore: SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker),
                deviceFingerprint: { device }, clock: { Samples.issuedAt }, pairedComputers: { [] })
            self.vault = vault
            self.client = client
            page = SecretsViewModel(home: SecretsHomeModel(
                computers: [SecretHomeComputer(key: vault.computerID ?? "", name: "Cedar", client: client)],
                deadline: { _ in try await Task.sleep(for: .seconds(60)) }, makeSession: { _ in session }), ownerCheck: .faceID)
        }

        /// Opens the page on `list`.
        func open(_ list: Samples.Exchange) async throws {
            try await vault.always(.secretList, .body(list.text()))
            await page.reload()
        }

        func password() throws -> SecretPasswordElsewhere {
            try #require(page.programsElsewhere.first.flatMap { page.deletable($0) }, "the password can't be deleted")
        }

        func review() async throws -> SecretsViewModel.DeleteReview? {
            await page.reviewDelete(.elsewhere(try password()), on: page.session)
        }

        var deletes: [Data] { get async { await client.bodies(.secretDelete) } }

        /// The envelope of the signed delete that was sent last.
        func envelope() async throws -> Data {
            let body = try #require(await deletes.last)
            let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
            #expect(Set(fields.keys) == ["envelope_b64url", "signature_b64url"])
            return try #require(Base64URL.decode(fields["envelope_b64url"] ?? ""))
        }

        func screen() -> SecretsScreen { SecretsScreen(model: page, sceneState: .foregroundInactive, observesScene: false) }
    }

    @Test func theSamplesAreTheRecordedOnes() throws {
        let sums = try Data(contentsOf: Samples.folder.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: sums))) == Samples.sumsSHA256)
        var files: [String] = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ")
            try #require(fields.count == 2)
            files.append(String(fields[1]))
            let data = try Data(contentsOf: Samples.folder.appendingPathComponent(String(fields[1])))
            #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == String(fields[0]), "\(fields[1])")
        }
        #expect(files == ["inputs.json", "samples.json"])
    }

    // MARK: The recorded cases

    @Test(arguments: DeleteElsewhereSamples.granted)
    func aRecordedDeletionRunsThroughThePage(_ name: String, _ device: String) async throws {
        let sample = try Samples.object("recorded", name)
        let prepare = try Samples.Exchange(sample, "prepare")
        let rig = await Rig(device: device)
        try await rig.open(.init(sample, "list"))
        let password = try rig.password()
        #expect(password.name == "sudo" && password.memberID == prepare.params["computer"] as? String)
        #expect(password.items == [Samples.item("01", 1), Samples.item("02", 2)])

        try await rig.vault.script(.secretDelete, .body(prepare.text()), .body(Samples.Exchange(sample, "commit").text()))
        let review = try #require(try await rig.review(), "\(name): nothing to confirm")
        #expect(try await rig.deletes == [prepare.request()])
        #expect(review.proposal.subject == .elsewhere(password))
        let statement = try #require(sample["statement_utf8"] as? String)
        #expect(review.proposal.request.statement == Data(statement.utf8))
        #expect(rig.maker.signatures == 0, "signed before the sheet")

        try await rig.vault.always(.secretList, .body(Samples.Exchange(sample, "list_after").text()))
        await rig.page.confirmDelete(review)
        #expect(rig.maker.signatures == 1)
        #expect(await rig.deletes.count == 2)
        let envelope = try #require(sample["envelope_utf8"] as? String)
        #expect(try await rig.envelope() == Data(envelope.utf8))
        #expect(rig.page.notice?.text == "Deleted sudo.")
        #expect(rig.page.programsElsewhere.isEmpty)
        #expect(rig.page.entries.map(\.name) == ["sudo"], "Cedar's own password stays")
    }

    /// The vault has other versions than the list on the phone, before the statement is drawn up.
    @Test(arguments: ["stale_prepare", "stale_version"]) func anOldListIsReadAgain(_ name: String) async throws {
        let sample = try Samples.object("recorded", name)
        let prepare = try Samples.Exchange(sample, "prepare")
        let recorded = try Samples.Exchange(sample, "list")
        let isVersion = name == "stale_version"
        // That case records a request with version 1, which only an older list than the recorded one can lead to.
        let rig = await Rig()
        try await rig.open(isVersion ? recorded.list(secondVersion: 1) : recorded)
        let current = try isVersion ? recorded : Samples.Exchange(sample, "current_list")
        let password = try rig.password()
        try await rig.vault.always(.secretList, .body(current.text()))
        try await rig.vault.script(.secretDelete, .body(prepare.text()))
        #expect(await rig.page.reviewDelete(.elsewhere(password), on: rig.page.session) == nil)
        #expect(try await rig.deletes == [prepare.request()])
        #expect(rig.maker.signatures == 0)
        #expect(rig.page.notice?.text == "This changed in the meantime, so nothing was deleted.")
        #expect(try rig.password().items == [Samples.item("01", 1), Samples.item("02", isVersion ? 2 : 3)])
    }

    @Test func aChangeAfterTheStatementDeletesNothing() async throws {
        let sample = try Samples.object("recorded", "change_between_prepare_and_commit")
        let rig = await Rig()
        try await rig.open(.init(sample, "list"))
        try await rig.vault.script(.secretDelete, .body(Samples.Exchange(sample, "prepare").text()),
                                   .body(Samples.Exchange(sample, "commit").text()))
        let review = try #require(try await rig.review())
        try await rig.vault.always(.secretList, .body(Samples.Exchange(sample, "list_before_commit").text()))
        await rig.page.confirmDelete(review)
        let envelope = try #require(sample["envelope_utf8"] as? String)
        #expect(try await rig.envelope() == Data(envelope.utf8))
        #expect(await rig.deletes.count == 2)
        #expect(rig.page.notice?.text == "This changed in the meantime, so nothing was deleted.")
        #expect(try rig.password().items.last == Samples.item("02", 3))
    }

    @Test func aVersionThatTheVaultCannotReadKeepsTodaysRefusal() async throws {
        let sample = try Samples.object("recorded", "update_needed")
        let prepare = try Samples.Exchange(sample, "prepare")
        let rig = await Rig()
        try await rig.open(.init(sample, "list"))
        try await rig.vault.script(.secretDelete, .body(prepare.text()))
        #expect(try await rig.review() == nil)
        #expect(try await rig.deletes == [prepare.request()])
        #expect(rig.maker.signatures == 0)
        #expect(rig.page.notice?.text == "The computer refused the request (sync_update_needed).")
        #expect(rig.page.programsElsewhere.count == 1)
    }

    /// A vault that doesn't say it can do it gets no request, and its card has no button. The same holds for a vault that doesn't
    /// offer the operation to this phone.
    @Test(arguments: [false, true]) func withoutTheCapabilityThereIsNoButton(_ withholdsTheOperation: Bool) async throws {
        let sample = try Samples.object("derived", "listing_vault_without_capability")
        let entry = try #require(sample["catalog_entry"] as? Samples.Object)
        let provides = try #require((entry["capabilities"] as? Samples.Object)?["provides"] as? [String])
        let rig = await Rig(provides: withholdsTheOperation ? ["secret-delete-elsewhere/v1"] : Set(provides))
        if withholdsTheOperation { await rig.vault.withhold(.secretDelete) }
        try await rig.open(.init(sample, "list"))
        let program = try #require(rig.page.programsElsewhere.first)
        #expect(program.items?.count == 2 && rig.page.deletable(program) == nil)
        let screen = rig.screen()
        #expect(DrawnPage.titles(screen).filter { $0 == "Delete sudo" }.count == 1, "only Cedar's own password can be deleted")
        #expect(DrawnPage.texts(screen).contains("Only on a computer that isn't paired here"))
        let password = try #require(SecretPasswordElsewhere(program))
        #expect(await rig.page.reviewDelete(.elsewhere(password), on: rig.page.session) == nil)
        #expect(await rig.deletes.isEmpty)
    }

    // MARK: Before Face ID

    /// Every statement here is written canonically, so what it says is what is refused.
    @Test func aStatementForSomethingElseNeverReachesTheSigner() async throws {
        let sample = try Samples.object("recorded", "forwarded_android")
        let prepare = try Samples.Exchange(sample, "prepare")
        let text = try #require(sample["statement_utf8"] as? String)
        let original = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Samples.Object)
        let items = try #require(original["items"] as? [Samples.Object])
        let secret = try #require(original["secret"] as? Samples.Object)
        let incarnation = String(repeating: "0", count: 30) + "71"
        func changed(_ edit: (inout Samples.Object) -> Void) throws -> Data {
            var statement = original
            edit(&statement)
            return try #require(SecretCanonicalJSON.encode(statement))
        }
        let invisible = try #require(Samples.object("derived", "invisible_character_in_password_name")["statement_utf8"] as? String)
        var other = items
        other[1]["version"] = 3
        let own: Samples.Object = ["name": "sudo", "kind": "local_program", "incarnation": incarnation]
        let statements: [(String, Data)] = [
            ("another computer", try changed { $0["secret"] = secret.merging(["computer": SecretHomesMember.id("9")]) { $1 } }),
            ("another name", try changed { $0["secret"] = secret.merging(["name": "doas"]) { $1 } }),
            ("a character that can't be seen", Data(invisible.utf8)),
            ("another kind", try changed { $0["secret"] = secret.merging(["kind": "agent_api_key"]) { $1 } }),
            ("an incarnation", try changed { $0["secret"] = secret.merging(["incarnation": incarnation]) { $1 } }),
            ("another version", try changed { $0["items"] = other }),
            ("one item more", try changed {
                $0["items"] = items + [["item_id": String(repeating: "0", count: 30) + "03", "version": 1] as Samples.Object]
            }),
            ("one item less", try changed { $0["items"] = [items[0]] }),
            ("another order", try changed { $0["items"] = Array(items.reversed()) }),
            ("not everywhere", try changed { $0["all_computers"] = false }),
            ("another vault", try changed { $0["member_id"] = SecretHomesMember.id("9") }),
            ("another request", try changed { $0["request_id"] = "01HF7YAT000000000000000009" }),
            ("another deadline", try changed { $0["request_expires_at_ms"] = 1_700_000_600_001 }),
            ("another member", try changed { $0["mode"] = "fleet" }),
            ("an extra space", Data(text.replacingOccurrences(of: "{\"all", with: "{ \"all").utf8)),
            ("the vault's own password, synced", try changed { $0["v"] = SecretDeleteStatement.syncedTag; $0["secret"] = own }),
            ("the vault's own password", try changed {
                $0["v"] = SecretDeleteStatement.tag
                $0["secret"] = own
                $0["items"] = nil
                $0["all_computers"] = nil
            }),
        ]
        for (why, statement) in statements {
            let rig = await Rig()
            try await rig.open(.init(sample, "list"))
            try await rig.vault.script(.secretDelete, .body(prepare.carrying(statement).text()))
            #expect(try await rig.review() == nil, "\(why)")
            #expect(rig.page.notice != nil, "\(why)")
            #expect(rig.maker.signatures == 0, "\(why)")
            #expect(await rig.deletes.count == 1, "\(why)")
        }
    }

    /// The statement for another computer's password in answer to the deletion of the vault's own.
    @Test func theOtherStatementIsRefusedForTheVaultsOwnPassword() async throws {
        let sample = try Samples.object("recorded", "forwarded_android")
        let rig = await Rig()
        try await rig.open(.init(sample, "list"))
        try await rig.vault.script(.secretDelete, .body(Samples.Exchange(sample, "prepare").text()))
        let own = try #require(rig.page.entries.first)
        #expect(await rig.page.reviewDelete(.own(own), on: rig.page.session) == nil)
        #expect(await rig.deletes == [Data(#"{"name":"sudo"}"#.utf8)])
        #expect(rig.maker.signatures == 0)
    }

    @Test func aListWithVersionsThatCannotBeReadOffersNoDeletion() {
        let id = String(repeating: "0", count: 31)
        func items(_ sync: Any?) -> [SecretDeleteStatement.Item]? {
            var secret: Samples.Object = ["name": "sudo", "kind": "local_program"]
            secret["sync"] = sync
            return SecretProgramElsewhere.list([["computer": Samples.cedar, "secrets": [secret]] as Samples.Object]).first?.items
        }
        func many(_ count: Int) -> Samples.Object {
            ["items": (0..<count).map { ["item_id": String(format: "%032x", $0), "version": 1] as Samples.Object }]
        }
        let good: Samples.Object = ["item_id": id + "2", "version": 1, "in_use": true]
        #expect(items(["items": [good, ["item_id": id + "1", "version": 4] as Samples.Object]]) == [Samples.item("01", 4), Samples.item("02", 1)])
        #expect(items(many(256))?.count == 256)
        let unreadable: [(String, Any?)] = [
            ("no sync", nil), ("no items", ["items": [Any]()]), ("too many", many(257)), ("named twice", ["items": [good, good]]),
            ("not an object", ["items": [good, "x"] as [Any]]),
            ("a short id", ["items": [["item_id": id, "version": 1] as Samples.Object]]),
            ("an uppercase id", ["items": [["item_id": id + "A", "version": 1] as Samples.Object]]),
            ("version 0", ["items": [["item_id": id + "1", "version": 0] as Samples.Object]]),
            ("no version", ["items": [["item_id": id + "1"] as Samples.Object]]),
        ]
        for (why, sync) in unreadable { #expect(items(sync) == nil, "\(why)") }
    }

    // MARK: A lost answer

    /// The signed delete is sent once. When its answer is lost, the list tells by the ids of the items.
    @Test func aLostAnswerIsSettledFromTheList() async throws {
        let sample = try Samples.object("recorded", "forwarded_android")
        let list = try Samples.Exchange(sample, "list")
        let ended = ("Deleted sudo.", try Samples.Exchange(sample, "list_after"))
        let newer = ("Cedar didn't confirm the delete, and sudo is still there.", try list.list(secondVersion: 3))
        var another = list
        another.result["programs_elsewhere"] = [["computer": "fed-computer:00000000000000000000000000000042", "secrets": [[
            "name": "sudo", "kind": "local_program",
            "sync": ["items": [["item_id": String(repeating: "0", count: 30) + "03", "version": 1] as Samples.Object]],
        ] as Samples.Object]] as Samples.Object]
        var unreadable = list
        unreadable.result["programs_elsewhere"] = [["computer": "fed-computer:00000000000000000000000000000042",
                                                    "secrets": [["name": "sudo", "kind": "local_program"]]] as Samples.Object]
        for (notice, later) in [ended, newer, ("Deleted sudo.", another),
                                ("Couldn't tell whether sudo was deleted. Pull down to check.", unreadable)] {
            let rig = await Rig()
            try await rig.open(list)
            try await rig.vault.script(.secretDelete, .body(Samples.Exchange(sample, "prepare").text()), .lost)
            let review = try #require(try await rig.review())
            try await rig.vault.always(.secretList, .body(later.text()))
            await rig.page.confirmDelete(review)
            #expect(rig.page.notice?.text == notice)
            #expect(await rig.deletes.count == 2, "sent again")
            #expect(rig.maker.signatures == 1)
        }
    }

    // MARK: The page

    /// A password for `sudo` of each of these computers.
    nonisolated private static func programs(_ memberIDs: [String]) -> [[String: Any]] {
        memberIDs.map { memberID in
            let secret: [String: Any] = [
                "name": "sudo", "kind": "local_program", "program": "sudo", "use": "sudo_password", "targets": [["user": "root"]],
                "sync": OneComputerRows.sync([(String(repeating: "a", count: 32), 1)]),
            ]
            return ["computer": memberID, "secrets": [secret]]
        }
    }

    /// Studio's vault lists passwords of Birch, which is paired and doesn't answer, and of three computers that aren't paired. Two of
    /// those have ids that begin alike.
    @Test func theCardHasTheButtonAndTheSheetNamesTheComputer() async throws {
        let rig = OneComputerRig(names: ["Studio", "Birch", "Workshop"])
        let birch = SecretHomesMember.id("2")
        let first = "fed-computer:12345678aaaa" + String(repeating: "0", count: 20)
        let second = "fed-computer:12345678bbbb" + String(repeating: "0", count: 20)
        let third = SecretHomesMember.id("9")
        try await rig.studio.setPrograms(Self.programs([birch, first, second, third]))
        await rig.studio.provide(["secret-delete-elsewhere/v1"])
        await rig.laptop.setSilent(true)
        await rig.open()
        let screen = rig.screen()
        #expect(DrawnPage.titles(screen).filter { $0 == "Delete sudo" }.count == 4)
        let texts = DrawnPage.texts(screen)
        for place in ["Only on Birch", "Only on a computer that isn't paired here (12345678aaaa)",
                      "Only on a computer that isn't paired here (12345678bbbb)", "Only on a computer that isn't paired here (99999999)"] {
            #expect(texts.contains(place), "\(place)")
        }

        let kept = "it removes this version but keeps any newer one. This doesn't change the computer's login password. "
            + "This phone asks you to verify it’s you."
        for (memberID, title, start) in [
            (birch, "Delete the saved password “sudo” for Birch?", "When Birch syncs again, "),
            (first, "Delete the saved password “sudo” for an unpaired computer (12345678aaaa)?", "If that computer ever syncs again, "),
            (third, "Delete the saved password “sudo” for an unpaired computer (99999999)?", "If that computer ever syncs again, "),
        ] {
            let password = try #require(rig.model.programCards.first { $0.program.memberID == memberID }?.deletable)
            try await rig.studio.answer(Samples.reply(for: password, from: SecretHomesMember.id("1")))
            let review = try #require(await rig.page.reviewDelete(.elsewhere(password), on: rig.page.session), "\(title)")
            let shownTitle = SecretsScreen.deleteTitle(review.proposal, place: { rig.model.programPlace($0) })
            let shownText = SecretsScreen.deleteMessage(review.proposal, computer: "Studio", place: { rig.model.programPlace($0) })
            #expect(shownTitle == title)
            #expect(shownText == start + kept)
        }

        // The page over one vault alone can't say which computers are paired, so it offers nothing.
        let session = try #require(rig.page.session)
        let alone = SecretsViewModel(home: .fixed(session: session, memberID: SecretHomesMember.id("1"), computerName: "Studio"))
        await alone.reload()
        #expect(alone.oneComputer.programCards.count == 4 && alone.oneComputer.programCards.allSatisfy { $0.deletable == nil })
    }

    /// The button asks the vault that listed the password, and never the password's own computer.
    @Test func theButtonAsksTheVaultThatListedThePassword() async throws {
        let rig = OneComputerRig(names: ["Studio", "Birch", "Workshop"])
        try await rig.studio.setPrograms(Self.programs([SecretHomesMember.id("2")]))
        await rig.studio.provide(["secret-delete-elsewhere/v1"])
        await rig.studio.answer(try OneComputerRows.refusal("sync_update_needed"))
        await rig.laptop.setSilent(true)
        await rig.open()
        let screen = rig.screen()
        try DrawnPage.press("Delete sudo", on: screen)
        try await readTestProgress { await rig.studio.changes.count == 1 && rig.page.checkingDelete == nil }
        #expect(await rig.studio.calls(.secretDelete) == [OneComputerRequest([
            "name": "sudo", "computer": SecretHomesMember.id("2"),
            "items": [["item_id": String(repeating: "a", count: 32), "version": 1] as [String: Any]],
        ] as [String: Any])])
        #expect(await rig.laptop.changes.isEmpty)
        #expect(rig.page.notice?.text == "The computer refused the request (sync_update_needed).")
    }

    /// The vault's own `sudo` and another computer's are told apart while one of them is being deleted.
    @Test func onlyTheCardThatWasPressedSaysWhatItWaitsFor() {
        let own = SecretDeleteTarget.ID.own("sudo")
        let elsewhere = SecretDeleteTarget.ID.elsewhere(memberID: SecretHomesMember.id("2"), name: "sudo")
        #expect(SecretListCards.deleteTitle(elsewhere, checking: elsewhere, deleting: nil) == "Checking…")
        #expect(SecretListCards.deleteTitle(elsewhere, checking: nil, deleting: elsewhere) == "Deleting…")
        #expect(SecretListCards.deleteTitle(own, checking: elsewhere, deleting: nil) == "Delete sudo")
        #expect(SecretListCards.deleteTitle(elsewhere, checking: own, deleting: nil) == "Delete sudo")
    }
}
