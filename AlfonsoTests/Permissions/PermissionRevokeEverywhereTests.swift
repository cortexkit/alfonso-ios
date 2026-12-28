import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// "Revoke this permission?" for one that counts on several computers, through the recorded `permissions-fleet-v1.6` calls and the
/// app's own page and client.
@MainActor @Suite(.serialized)
struct PermissionRevokeEverywhereTests {
    private typealias Object = [String: Any]
    private static let studioID = String(repeating: "0", count: 31) + "a", homeID = String(repeating: "0", count: 31) + "b"
    private static let folder = SignedSample.fixtures.appendingPathComponent("permissions-fleet-v1")

    private static func frame(_ name: String) throws -> Object {
        try BatchFixtures.object(Data(contentsOf: folder.appendingPathComponent("served-\(name).json")))
    }

    private static func object(_ value: Any?) throws -> Object { try #require(value as? Object) }

    /// Two paired computers, "Studio" and "Home". The recording's list is Studio's, and Home has the same row as its own.
    @MainActor private final class Phone {
        let studio = ConfigConsentClient(computerID: "studio"), home = ConfigConsentClient(computerID: "home")
        let page: PermissionsFleetViewModel

        init(paired: Int = 2) {
            let computers = [PermissionsComputer(id: "studio", name: "Studio", client: studio),
                             PermissionsComputer(id: "home", name: "Home", client: home)]
            page = PermissionsFleetViewModel(computers: Array(computers.prefix(paired)), resolveAgentNames: { _ in ["agent-alf": "Cedar"] },
                                             machineIDs: { ["studio": studioID, "home": homeID] })
        }

        func list(_ reply: Any?, on client: ConfigConsentClient) async throws {
            await client.script(.permissionsListAll, .body(ConfigConsentSamples.envelope(try object(reply))))
        }

        /// `change` works on the row of both lists.
        func open(_ change: (inout Object) throws -> Void = { _ in }) async throws {
            try await list(PermissionRevokeEverywhereTests.list(change), on: studio)
            try await list(PermissionRevokeEverywhereTests.list(of: homeID, change), on: home)
            await page.reload()
        }

        func row(on computer: String = "studio") throws -> LocatedPermissionGrant {
            try #require(page.sections.flatMap(\.grants).first { $0.computerID == computer })
        }

        func revokes(_ client: ConfigConsentClient) async -> [[String: any Sendable]] { await client.calls(.permissionsRevoke) }
    }

    /// The recorded list of a computer that has the permission, read by the computer with this machine id.
    private static func list(of machineID: String = studioID, _ change: (inout Object) throws -> Void = { _ in }) throws -> Object {
        var reply = try object(frame("list-applied")["reply"])
        var modules = try #require(reply["modules"] as? [Object]), rows = try #require(modules[0]["grants"] as? [Object])
        var fleet = try object(rows[0]["fleet"])
        fleet["computers"] = try #require(fleet["computers"] as? [Object]).map { entry in
            var entry = entry
            entry["this_computer"] = entry["machine_id"] as? String == machineID ? true : nil
            return entry
        }
        rows[0]["fleet"] = fleet
        try change(&rows[0])
        modules[0]["grants"] = rows
        reply["modules"] = modules
        reply["version"] = "list-of-\(machineID)"
        return reply
    }

    @Test func theQuestionHasOneChoiceForAllAndOneForEach() async throws {
        let phone = Phone()
        try await phone.open()
        let row = try phone.row(), question = try #require(phone.page.revokeQuestion(for: row))
        #expect(question.sentence == "Cedar: Hire helpers" && question.details == ["hire helpers without asking again"])
        #expect(question.choices.map(\.title) == ["On all computers", "Only on Studio", "Only on Home"])
        #expect(question.choices.map(\.detail) == ["Studio and Home.", "Home keeps this permission.", "Studio keeps this permission."])
        #expect(question.choices.map(\.button) == ["Revoke on all computers", "Revoke on Studio", "Revoke on Home"])
        #expect(question.choices.map(\.row.computerID) == ["studio", "studio", "home"])
        #expect(PermissionRevokeWords.keeps(["Home", "Mini"]) == "Home and Mini keep this permission.")
        #expect(PermissionRevokeWords.keeps(["Home", "Mini", "Attic", "Office"]) == "Home and 3 others keep this permission.")
        #expect(PermissionRevokeWords.unconfirmed(["Home", "Mini", "Attic", "Office"])
            == "Home and 3 others haven’t confirmed this yet. They may still have access.")
    }

    /// Both recorded requests go to Studio, with what stood on the screen. What became of it elsewhere only the next list says.
    @Test(arguments: [("revoke-all-computers", 0, "list-kept-awaiting-removal-record"), ("revoke-this-computer", 1, "list-kept-local-removal")])
    func theRecordedRequestIsSent(name: String, choice: Int, after: String) async throws {
        let recorded = try Self.frame(name), phone = Phone()
        try await phone.open()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        await phone.studio.script(.permissionsRevoke, .body(ConfigConsentSamples.envelope(try Self.object(recorded["reply"]))))
        try await phone.list(Self.frame(after)["reply"], on: phone.studio)
        await phone.page.revoke(question.choices[choice])
        let sent = await phone.revokes(phone.studio)
        try #require(sent.count == 1)
        #expect(try sameJSON(sent[0], Self.object(recorded["request"])))
        #expect(await phone.revokes(phone.home).isEmpty)
        let row = try phone.page.rowPresentation(phone.row(), now: Date())
        #expect(row.details.last == (choice == 0 ? "Revoked on Studio" : "Revoked on Studio."))
        #expect(row.warnings == (choice == 0 ? ["Home hasn’t confirmed this yet. It may still have access."] : []))
        #expect(!row.canRevoke && phone.page.revokeNotices.isEmpty)
        // Home hasn't said anything, so its own row stands as it was.
        #expect(try phone.page.canRevoke(phone.row(on: "home")))
    }

    @Test func displayWordsDoNotChangeTheRevocationRequest() async throws {
        let recorded = try Self.frame("revoke-all-computers")
        var requests: [Data] = []
        for worded in [false, true] {
            let phone = Phone()
            try await phone.open { row in
                if worded {
                    row["words"] = ["subject_label": "as_written", "scope_label": ["module": "prefrontal", "code": "rooms_stuck"]]
                }
            }
            let row = try phone.row()
            let display = phone.page.rowPresentation(row, now: .distantPast, languages: ["tr"])
            #expect(display.details.contains { $0.contains("mesaj") } == worded)
            if worded { #expect(display.details.contains("Ortak odalardaki mesajlar bir bilgisayarınızdan çıkamıyor")) }
            let question = try #require(phone.page.revokeQuestion(for: row))
            await phone.studio.script(.permissionsRevoke, .body(ConfigConsentSamples.envelope(try Self.object(recorded["reply"]))))
            try await phone.list(Self.frame("list-kept-awaiting-removal-record")["reply"], on: phone.studio)
            await phone.page.revoke(question.choices[0])
            let sent = await phone.revokes(phone.studio)
            try #require(sent.count == 1)
            requests.append(try JSONSerialization.data(withJSONObject: sent[0], options: .sortedKeys))
        }
        #expect(requests[0] == requests[1])
        #expect(requests[0] == (try JSONSerialization.data(withJSONObject: Self.object(recorded["request"]), options: .sortedKeys)))
    }

    /// "Only on Home" asks Home, for its own row.
    @Test func onlyOnTheOtherComputerAsksThatOne() async throws {
        let recorded = try Self.frame("revoke-this-computer"), phone = Phone()
        try await phone.open { row in if ((row["fleet"] as? Object)?["computers"] as? [Object])?[1]["this_computer"] != nil { row["id"] = "home-row" } }
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        var reply = try Self.object(recorded["reply"]), request = try Self.object(recorded["request"])
        reply["results"] = try #require(reply["results"] as? [Object]).map { $0.merging(["id": "home-row"]) { $1 } }
        request["targets"] = try #require(request["targets"] as? [Object]).map { $0.merging(["id": "home-row"]) { $1 } }
        await phone.home.script(.permissionsRevoke, .body(ConfigConsentSamples.envelope(reply)))
        await phone.page.revoke(question.choices[2])
        #expect(await phone.revokes(phone.studio).isEmpty)
        let sent = await phone.revokes(phone.home)
        try #require(sent.count == 1)
        #expect(sameJSON(sent[0], request))
    }

    /// The row isn't the one of the question any more: nothing goes out, whichever computer was chosen.
    @Test(arguments: [0, 1]) func aRowThatChangedIsNotRevoked(choice: Int) async throws {
        let phone = Phone()
        try await phone.open()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        try await phone.open { row in
            row["fleet"] = try Self.object(row["fleet"]).merging(["grant_id": String(repeating: "0", count: 31) + "3"]) { $1 }
        }
        await phone.page.revoke(question.choices[choice])
        #expect(await phone.revokes(phone.studio).isEmpty)
        #expect(phone.page.revokeNotices == ["This changed in the meantime, so nothing was revoked."])
    }

    /// Each recorded refusal has its sentence, the page is read anew, and nothing is sent again.
    @Test(arguments: [("revoke-row-changed", 1, "This changed in the meantime, so nothing was revoked."),
                      ("revoke-grant-id-required", 1, "Studio couldn't tell which permission was meant, so nothing was revoked."),
                      ("revoke-scope-unsupported", 0, "Studio can't revoke this on all computers. Revoke it on each computer instead.")])
    func aRefusalSaysWhatItIs(name: String, choice: Int, line: String) async throws {
        let phone = Phone()
        try await phone.open()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        var reply = try Self.object(Self.frame(name)["reply"])
        // The app always asks for one row.
        reply["results"] = Array(try #require(reply["results"] as? [Object]).prefix(1))
        await phone.studio.script(.permissionsRevoke, .body(ConfigConsentSamples.envelope(reply)))
        try await phone.list(Self.list(), on: phone.studio)
        await phone.page.revoke(question.choices[choice])
        #expect(phone.page.revokeNotices == [TroubleNote(line)])
        #expect(await phone.revokes(phone.studio).count == 1)
        #expect(await phone.studio.calls(.permissionsListAll).count == 2)
        #expect(try phone.page.canRevoke(phone.row()))
    }

    /// An answer about another row, or about two, says nothing about this one.
    @Test func anAnswerAboutAnotherRowIsNone() throws {
        let entry: Object = ["module": "plexus", "id": "provider-row", "outcome": "revoked"]
        func read(_ results: [Object]) throws -> PermissionRevokeOutcome {
            try PermissionsReplyParser.revokeOutcome(from: JSONSerialization.data(withJSONObject: ["results": results]),
                                                     of: .init(module: "plexus", id: "provider-row"))
        }
        #expect(try read([entry]) == .revoked)
        for results in [[], [entry, entry], [entry.merging(["id": "another"]) { $1 }]] {
            #expect(throws: (any Error).self) { try read(results) }
        }
    }

    /// Without the offer, or on one computer alone, everything is as before.
    @Test(arguments: ["no offer", "one computer"]) func anOlderComputerKeepsTheQuestion(why: String) async throws {
        let phone = Phone()
        try await phone.open { row in
            var fleet = try Self.object(row["fleet"])
            if why == "no offer" { fleet["revoke_all"] = nil } else {
                fleet["computers"] = try #require(fleet["computers"] as? [Object]).map { entry in
                    entry["this_computer"] == nil ? entry.merging(["state": "removed"]) { $1 } : entry
                }
            }
            row["fleet"] = fleet
        }
        let row = try phone.row()
        #expect(phone.page.canRevoke(row) && phone.page.revokeQuestion(for: row) == nil)
        await phone.studio.script(.permissionsRevoke, .body(ConfigConsentSamples.envelope(["outcome": "revoked"])))
        await phone.page.revoke(row)
        let sent = await phone.revokes(phone.studio)
        try #require(sent.count == 1)
        #expect(try sameJSON(sent[0], Self.object(Self.frame("revoke-legacy-single-target")["request"])))
    }

    /// With only Studio paired, Home can still be reached through "all", and is called by its own name with its id.
    @Test func aComputerThatIsntPairedHasNoChoiceOfItsOwn() async throws {
        let phone = Phone(paired: 1)
        try await phone.open()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        #expect(question.choices.map(\.title) == ["On all computers", "Only on Studio"])
        #expect(question.choices.map(\.detail) == ["Studio and Juniper ‹00000000›.", "Juniper ‹00000000› keeps this permission."])
    }

    /// Home is paired, but this phone hasn't read its row.
    @Test func aRowThatWasntReadHasNoChoice() async throws {
        let phone = Phone()
        try await phone.list(Self.list(), on: phone.studio)
        await phone.page.reload()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        #expect(question.choices.map(\.title) == ["On all computers", "Only on Studio"])
        #expect(question.choices.map(\.detail) == ["Studio and Home.", "Home keeps this permission."])
    }

    // MARK: The sheet

    @Test func theSheetNamesTheChoiceOnItsButton() async throws {
        let phone = Phone()
        try await phone.open()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        var chosen: [PermissionRevokeQuestion.Choice] = []
        let host = try PermissionSigningPageTestsHelpers.Host(PermissionRevokeSheet(question) { chosen.append($0) })
        defer { host.close() }
        let offline = "An offline computer may still have access until it reconnects. It’s revoked there then, however long that takes."
        #expect(host.texts.contains("Revoke this permission?") && host.texts.contains(offline))
        #expect(host.control("On all computers")?.accessibilityTraits.contains(.selected) == true)
        #expect(host.control("Revoke on all computers") != nil)
        try host.tap("Only on Home")
        #expect(host.control("Only on Home")?.accessibilityTraits.contains(.selected) == true)
        #expect(host.control("On all computers")?.accessibilityTraits.contains(.selected) == false)
        #expect(!host.texts.contains(offline) && host.control("Revoke on all computers") == nil)
        try host.tap("Revoke on Home")
        #expect(chosen == [question.choices[2]])
    }

    @Test(.enabled(if: TestRenders.isEnabled)) func pictures() async throws {
        let phone = Phone()
        try await phone.open()
        let question = try #require(phone.page.revokeQuestion(for: phone.row()))
        for (look, style, size) in [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                                    ("largest", .light, .accessibilityExtraExtraExtraLarge)] {
            let folder = try #require(try TestRenders.folder(look))
            for only in [nil, "Only on Studio"] {
                let host = try PermissionSigningPageTestsHelpers.Host(PermissionRevokeSheet(question) { _ in }, style: style, size: size,
                                                               height: look == "largest" ? 2_400 : 874)
                defer { host.close() }
                if let only { try host.tap(only) }
                try await Task.sleep(for: .milliseconds(300))
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(host.window).png,
                                                                                     named: only == nil ? "sheet-revoke-all" : "sheet-revoke-one")
            }
        }
    }
}
