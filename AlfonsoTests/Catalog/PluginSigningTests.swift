import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Turning a plugin on for a Fonso counts on all of the person's computers: the real page and model, from the check box and Save to every
/// request that goes out.
@MainActor @Suite(.serialized)
struct PluginSigningTests {
    private typealias P = PluginSamples
    private typealias Row = PluginComputer.Row
    private static let press = "Allow, then verify it’s you"
    private static let notes = Row(package: P.notes, title: "Notes")
    private static let mail = Row(package: P.mail, title: "Mail")

    // MARK: The recordings

    @Test func theRecordedCallsGoThroughClientModelAndPage() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.reply("switch-prepare"))
        await person.computer.script(.pluginAccessGrant, try P.reply("switch-grant"))
        guard case let .body(list) = try P.reply("access-list") else { Issue.record("no list"); return }
        await person.computer.onNext(.pluginAccessGrant) { $0.setList(list) }

        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        let texts = person.sheetTexts
        #expect(texts.contains("Turn this on for Ada?"))
        #expect(texts.contains("Ada may read, and change things after asking you, with Notes (@example)."))
        #expect(texts.contains(P.notes) && texts.contains("On Studio and Laptop"))
        #expect(!texts.contains("Until you revoke it"))
        try person.press(Self.press)
        await save.value

        #expect(person.approvals.signingReason == "Turn this on for Ada?")
        #expect(sameJSON(try #require(await person.calls(.pluginAccessList).first), try P.params("access-list")))
        let prepared = await person.calls(.pluginAccessPrepare)
        try #require(prepared.count == 1)
        #expect(sameJSON(prepared[0], try P.params("switch-prepare")))
        let grants = await person.calls(.pluginAccessGrant), published = await person.calls(.fleetRecordPublish)
        try #require(grants.count == 1 && published.count == 1)
        #expect(sameJSON(try P.unsigned(grants[0]), try P.unsigned(P.params("switch-grant"))))
        let container = try #require(grants[0]["container_b64url"] as? String)
        #expect(published[0]["containers_b64url"] as? [String] == [container])
        #expect(sameJSON(try #require(published[0]["subject_names"]), try #require(try P.result("switch-prepare")["subject_names"])))
        #expect(Set(published[0].keys) == ["containers_b64url", "subject_names"])
        #expect(person.model.status == "Saved" && person.model.draft.count == 0)
        #expect(person.shown.visibleLabels.contains("On all your computers"))
    }

    // MARK: What must never happen

    /// Neither before the sheet nor after Cancel or a swipe has the computer heard of any change, and the page is as it was.
    @Test func nothingOfTheDraftGoesOutBeforeTheSheetIsAnswered() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.reply("switch-prepare"))
        person.changeATool()
        try person.tick("Notes")
        try await turnOnCalendar(person.model)
        let before = person.shown.visibleLabels, draft = person.model.draft
        #expect(draft.count == 3)

        for swipes in [false, true] {
            let save = try await person.saveUntilTheSheet()
            #expect(await person.computer.writes.isEmpty)
            if swipes { person.sheet?.dismiss(animated: true) } else { try person.press("Cancel") }
            await save.value
            #expect(await person.computer.writes.isEmpty)
            #expect(person.approvals.signatures == 0)
            #expect(person.shown.visibleLabels == before)
            #expect(person.model.draft.items == draft.items && person.model.draft.plugins == draft.plugins
                && person.model.draft.abilities == draft.abilities)
        }

        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(await person.computer.writes == [.agentConfigure, .fleetRecordPublish, .pluginAccessGrant, .abilityAccessGrant])
        #expect(person.model.status == "Saved" && person.approvals.signatures == 1)
    }

    enum Failure: CaseIterable { case lost, silence, refused, unreadable, forAnotherPlugin, forAnotherFonso }

    /// Whatever goes wrong with `prepare`, the plugin stays off, its row says why, and the other changes are saved.
    @Test(arguments: Failure.allCases)
    func aFailedPrepareNeverTurnsThePluginOnForThisComputerAlone(_ failure: Failure) async throws {
        let person = try await PluginPhone(Self.notes, limit: .milliseconds(300))
        defer { person.close() }
        let (reply, line): (PluginComputer.Reply, String) = switch failure {
        case .lost: (.lost, "Couldn't reach Studio.")
        case .silence: (.silence, "Couldn't reach Studio.")
        case .refused: (.refusal("fleet_unavailable"),
                        "Service Connections couldn’t read your Fonsos just now, so Notes stays off. Save again to try once more.")
        case .unreadable: (try P.framed(["records": "?"]), "This can't be read whole. Update Alfonso.")
        case .forAnotherPlugin: (try P.framed(P.prepared(P.mail, name: "Mail")), "This can't be read whole. Update Alfonso.")
        case .forAnotherFonso: (try P.framed(P.prepared(for: "agent_0000000000000002")), "This can't be read whole. Update Alfonso.")
        }
        await person.computer.prepare(P.notes, reply)
        person.changeATool()
        try person.tick("Notes")
        await person.save().value

        #expect(await person.computer.writes == [.agentConfigure])
        #expect(person.sheet == nil && person.approvals.signatures == 0)
        #expect(person.shown.visibleLabels.contains(line), "\(person.shown.visibleLabels)")
        #expect(person.model.draft.items.isEmpty && person.model.draft.plugins == [P.notes: true])
        #expect(person.model.status != "Saved")
    }

    /// One plugin that can't be prepared doesn't keep the other one from the sheet. The sheet says before the check that it isn't part of it.
    @Test func onlyWhatWasPreparedIsSigned() async throws {
        let person = try await PluginPhone(Self.notes, Self.mail)
        defer { person.close() }
        await person.computer.prepare(P.notes, .refusal("store_failure"))
        await person.computer.prepare(P.mail, try P.framed(P.prepared(P.mail, name: "Mail")))
        try person.tick("Notes", "Mail")
        let save = try await person.saveUntilTheSheet()
        #expect(person.sheetTexts.contains("Turn this on for Ada?") && !person.sheetTexts.contains(P.notes))
        #expect(person.sheetTexts.contains(
            "Notes isn't part of this and stays off. Service Connections couldn’t save the change, so Notes stays off."))
        try person.press(Self.press)
        await save.value
        #expect(await person.calls(.pluginAccessGrant).map { $0["package"] as? String } == [P.mail])
        #expect(person.model.pluginErrors == [P.notes: "Service Connections couldn’t save the change, so Notes stays off."])
    }

    /// After a lost answer the list says what has become of it. Nothing is sent a second time, not even with the next Save.
    @Test func aLostAnswerIsNeverFollowedByTheSameGrant() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 2)))
        await person.computer.script(.pluginAccessGrant, .lost)
        try person.tick("Notes")
        var save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(await person.computer.writes == [.fleetRecordPublish, .pluginAccessGrant])
        #expect(person.model.status == ConfigurationWords.notSaved && person.model.draft.plugins == [P.notes: true])
        #expect(!person.model.canSendPluginAgain(P.notes))

        // The next Save is a new question and a new signature, never the same permission once more.
        save = try await person.saveUntilTheSheet()
        #expect(await person.calls(.pluginAccessGrant).count == 1)
        try person.press(Self.press)
        await save.value
        let containers = await person.calls(.pluginAccessGrant).compactMap { $0["container_b64url"] as? String }
        #expect(containers.count == 2 && Set(containers).count == 2)
        #expect(person.approvals.signatures == 2 && person.model.status == "Saved")
    }

    /// The grant has arrived although its answer hasn't.
    @Test func aLostAnswerIsSettledByTheList() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.pluginAccessGrant, .lost)
        await person.computer.onNext(.pluginAccessGrant) { $0.show([.init(package: P.notes, title: "Notes", isOn: true, shared: true)]) }
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(await person.calls(.pluginAccessGrant).count == 1)
        #expect(person.model.status == "Saved" && person.model.draft.count == 0)
        #expect(person.shown.visibleLabels.contains("On all your computers"))
    }

    /// As long as nobody knows what became of it the page only reads.
    @Test func anAnswerThatMayStillComeIsWaitedFor() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.pluginAccessGrant, .lost)
        await person.computer.setUndecided(true)
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(person.model.awaitingReadBack && !person.model.canSave)
        await person.model.refresh()
        #expect(await person.calls(.pluginAccessGrant).count == 1)
        await person.computer.show([.init(package: P.notes, title: "Notes", isOn: true, shared: true)])
        await person.model.refresh()
        #expect(!person.model.awaitingReadBack && person.model.status == "Saved")
        #expect(await person.calls(.pluginAccessGrant).count == 1)
    }

    /// Two plugins, one signature, and each row's request has the permission for exactly this plugin and this Fonso. For one of them
    /// Approvals has kept what somebody else had signed before.
    @Test func eachPluginGoesWithItsOwnContainer() async throws {
        let person = try await PluginPhone(Self.notes, Self.mail)
        defer { person.close() }
        let mail = try P.prepared(P.mail, name: "Mail", id: 2), before = try P.signedBefore(mail)
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.prepare(P.mail, try P.framed(mail))
        await person.computer.setStays([P.id(2): before])
        try person.tick("Notes", "Mail")
        let save = try await person.saveUntilTheSheet()
        #expect(person.sheetTexts.contains("Turn these on for Ada?"))
        try person.press(Self.press)
        await save.value

        let grants = await person.calls(.pluginAccessGrant)
        #expect(Set(grants.compactMap { $0["package"] as? String }) == [P.notes, P.mail] && grants.count == 2)
        for grant in grants {
            let subject = try P.subject(of: grant["container_b64url"])
            #expect(subject.package == grant["package"] as? String)
            #expect(subject.fonso == P.ada && grant["agent_id"] as? String == P.ada)
        }
        let sent = try #require(await person.calls(.fleetRecordPublish).first?["containers_b64url"] as? [String])
        #expect(sent.count == 2 && person.approvals.signatures == 1)
        let byPackage = Dictionary(uniqueKeysWithValues: grants.map { ($0["package"] as? String ?? "", $0["container_b64url"] as? String ?? "") })
        #expect(byPackage[P.mail] == before && sent.contains(byPackage[P.notes] ?? "") && !sent.contains(before))
    }

    /// A container that Approvals names for the wrong plugin goes nowhere.
    @Test func aContainerForAnotherPluginIsNeverSent() async throws {
        let person = try await PluginPhone(Self.notes, Self.mail)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.prepare(P.mail, try P.framed(P.prepared(P.mail, name: "Mail", id: 2)))
        await person.computer.setStays([P.id(2): try P.signedBefore(P.prepared())])
        try person.tick("Notes", "Mail")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(await person.calls(.pluginAccessGrant).map { $0["package"] as? String } == [P.notes])
        #expect(person.model.pluginErrors == [P.mail: "Couldn't confirm that Studio has it."])
        #expect(person.model.draft.plugins == [P.mail: true])
    }

    // MARK: Nothing to sign

    /// The plugin goes as before, without a sheet.
    @Test(arguments: ["no group", "an older computer", "an unknown operation"])
    func aPluginWithNothingToSignGoesAsBefore(_ reason: String) async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        switch reason {
        case "no group": await person.computer.prepare(P.notes, try P.reply("switch-prepare-only-this-computer"))
        case "an older computer": await person.computer.setNotOffered(.pluginAccessPrepare)
        default: await person.computer.prepare(P.notes, .refusal("unknown_method"))
        }
        try person.tick("Notes")
        await person.save().value
        #expect(await person.computer.writes == [.pluginAccessGrant])
        #expect(sameJSON(try #require(await person.calls(.pluginAccessGrant).first), ["agent_id": P.ada, "package": P.notes]))
        #expect(person.approvals.signatures == 0 && person.model.status == "Saved")
        #expect(!person.shown.visibleLabels.contains("On all your computers"))
    }

    // MARK: The check

    @Test func aCancelledCheckLeavesTheSheetAndSendsNothing() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        person.changeATool()
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        person.approvals.signingRefusal = .authenticationRefused
        try person.press(Self.press)
        try await person.untilTheSheet(says: "Not saved. Your changes are still here. Verifying it’s you didn’t complete.")
        #expect(await person.computer.writes.isEmpty)
        try person.press("Cancel")
        await save.value
        #expect(await person.computer.writes.isEmpty && person.model.draft.count == 2)
    }

    /// The person takes so long that the time is over. The new lines need a new press.
    @Test func aCheckThatEndsTooLateNeedsANewPress() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 2, day: 8)))
        person.approvals.onSignature = { [clock = person.clock] in clock.advance(days: 8) }
        person.changeATool()
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        try await person.untilTheSheet(says: "It's too late to send this, so nothing was sent. Please allow it again.")
        #expect(await person.computer.writes.isEmpty)
        #expect(person.approvals.signatures == 1 && person.sheetTexts.contains("Turn this on for Ada?"))

        person.approvals.onSignature = nil
        try person.press(Self.press)
        await save.value
        #expect(await person.computer.writes == [.agentConfigure, .fleetRecordPublish, .pluginAccessGrant])
        let grant = try #require(await person.calls(.pluginAccessGrant).first)
        let record = try P.S.object(P.S.decoded(grant["container_b64url"]), "record")
        #expect(record["id"] as? String == P.id(2) && person.approvals.signatures == 2)
    }

    /// While the person verifies it's them, somebody turns the plugin on with another device.
    @Test func aPluginThatChangesDuringTheCheckIsntSigned() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        person.changeATool()
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        await person.computer.show([.init(package: P.notes, title: "Notes", isOn: true)])
        try person.press(Self.press)
        try #require(await person.eventually { person.sheetTexts.contains("This changed in the meantime.") })
        #expect(await person.computer.writes.isEmpty)
        try person.press("Close")
        await save.value
        #expect(await person.computer.writes.isEmpty)
        #expect(person.model.draft.plugins.isEmpty && person.model.draft.items.count == 1)
    }

    @Test func tooManyAreSaidBeforeAnythingIsSigned() async throws {
        let rows = (0...ChoiceGrants.mostPicked).map { Row(package: "@example/plugin-\($0)", title: "Plugin \($0)") }
        let person = try await PluginPhone(rows)
        defer { person.close() }
        for (index, row) in rows.enumerated() {
            await person.computer.prepare(row.package, try P.framed(P.prepared(row.package, name: row.title, id: index + 1)))
            person.model.switchPlugin(try #require(person.model.plugins?[index]))
        }
        await person.save().value
        #expect(person.sheet == nil && person.approvals.signatures == 0)
        #expect(await person.computer.writes.isEmpty)
        #expect(person.shown.visibleLabels.contains("Too many at once. Untick some, save, then turn on the rest."))
        #expect(person.model.draft.count == rows.count)
    }

    // MARK: Refusals

    /// Approvals hasn't taken it: none of these plugins goes on, and the rest of the draft does.
    @Test(arguments: [true, false])
    func recordsThatDontArriveTurnNothingOn(_ isLost: Bool) async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.fleetRecordPublish, isLost ? .lost : .refusal("elicitation_invalid_request"))
        person.changeATool()
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(await person.computer.writes == [.agentConfigure, .fleetRecordPublish])
        #expect(person.shown.visibleLabels.contains(isLost ? "Couldn't confirm that Studio has it." : "Studio refused it, so nothing changed."))
        #expect(person.model.draft.plugins == [P.notes: true] && person.model.draft.items.isEmpty)
        #expect(person.approvals.signatures == 1)
    }

    /// Only the answer was lost, and the list shows that the permission counts. Then there's nothing left to send.
    @Test func recordsWhoseAnswerIsLostCanBeProvenByTheList() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.fleetRecordPublish, .lost)
        await person.computer.onNext(.fleetRecordPublish) { $0.show([.init(package: P.notes, title: "Notes", isOn: true, shared: true)]) }
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(await person.computer.writes == [.fleetRecordPublish])
        #expect(person.model.status == "Saved" && person.model.draft.count == 0)
    }

    /// What was signed doesn't count there any more: the sheet comes again, and nobody signs without a new press.
    @Test func aChangedPluginIsPreparedAndSignedAgain() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 2)))
        await person.computer.script(.pluginAccessGrant, try P.reply("switch-grant-changed"))
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        try await person.untilTheSheet(says: "This has changed in the meantime.")
        #expect(person.approvals.signatures == 1)
        #expect(await person.computer.writes == [.fleetRecordPublish, .pluginAccessGrant])
        try person.press(Self.press)
        await save.value
        let ids = try await person.calls(.pluginAccessGrant).map { try P.S.object(P.S.decoded($0["container_b64url"]), "record")["id"] as? String }
        #expect(ids == [P.id(1), P.id(2)] && person.approvals.signatures == 2)
        #expect(person.model.status == "Saved" && person.model.pluginErrors.isEmpty)
    }

    /// The computer doesn't know the key yet. "Try again" sends the very same permission, and nobody signs anything.
    @Test(arguments: ["signer_unknown", "resync_pending"])
    func tryAgainSendsTheSameContainer(_ code: String) async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.pluginAccessGrant, code == "signer_unknown" ? try P.reply("switch-grant-signer-unknown") : .refusal(code))
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        #expect(person.shown.visibleLabels.contains("Studio doesn't know this phone's key yet."))
        #expect(person.shown.visibleLabels.contains("You've already allowed this. It only has to be sent."))
        #expect(!person.shown.visibleLabels.contains { $0.hasPrefix("Verify it’s you before") })
        try person.tap("Try again")
        try #require(await person.eventually { person.model.status == "Saved" && !person.model.saving })
        let containers = await person.calls(.pluginAccessGrant).compactMap { $0["container_b64url"] as? String }
        #expect(containers.count == 2 && Set(containers).count == 1)
        #expect(await person.computer.writes == [.fleetRecordPublish, .pluginAccessGrant, .pluginAccessGrant])
        #expect(person.approvals.signatures == 1)
        #expect(await person.calls(.pluginAccessPrepare).count == 1)
    }

    /// A Save that stops after the signature doesn't ask for a second one.
    @Test func aSignatureIsKeptForTheNextSave() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.agentConfigure, .lost)
        await person.computer.onNext(.agentConfigure) { $0.configure() }
        await person.computer.setUndecided(true)
        person.changeATool()
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        // The read that would settle the lost answer doesn't get through either.
        await person.computer.script(.agentConfiguration, .lost)
        try person.press(Self.press)
        await save.value
        #expect(await person.computer.writes == [.agentConfigure])
        #expect(person.model.awaitingReadBack)
        await person.model.refresh()
        try #require(person.model.canSave && person.model.draft.plugins == [P.notes: true])
        await person.save().value
        #expect(await person.computer.writes == [.agentConfigure, .fleetRecordPublish, .pluginAccessGrant])
        #expect(person.approvals.signatures == 1 && person.model.status == "Saved")
        let sent = try #require(await person.calls(.fleetRecordPublish).first?["containers_b64url"] as? [String])
        #expect(await person.calls(.pluginAccessGrant).first?["container_b64url"] as? String == sent.first)
    }

    // MARK: The page

    @Test func theRowSaysWhereAPermissionCountsAndWhereItEnds() async throws {
        let person = try await PluginPhone(.init(package: P.notes, title: "Notes", isOn: true, shared: true),
                                           .init(package: P.mail, title: "Mail", isOn: true))
        defer { person.close() }
        let counts = "On all your computers", ends = "Turns off on all your computers"
        func said(_ line: String) -> Int { person.shown.visibleLabels.filter { $0 == line }.count }
        #expect(said(counts) == 1 && said(ends) == 0)
        try person.tick("Mail")
        #expect(said(counts) == 1 && said(ends) == 0)
        try person.tick("Notes")
        #expect(person.model.draft.plugins == [P.notes: false, P.mail: false])
        #expect(said(counts) == 0 && said(ends) == 1)
        // Above Save, on every tab, and only for the plugin that ends elsewhere, too.
        let elsewhere = "This also turns off a plugin on your other computers."
        #expect(said(elsewhere) == 1)
        try person.tick("Notes")
        #expect(said(counts) == 1 && said(ends) == 0 && said(elsewhere) == 0)
    }

    /// The names are the computer's. Nobody that this phone doesn't know is shown without the id.
    @Test func aFonsoThatThisPhoneDoesntKnowHasItsID() async throws {
        let person = try await PluginPhone(Self.notes, knows: [:])
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.reply("switch-prepare"))
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        #expect(person.sheetTexts.contains("Turn this on for Ada ‹\(P.ada)›?"))
        #expect(person.sheetTexts.contains { $0.contains(" may read, and change things after asking you, with Notes (@example).") && $0.contains(P.ada) })
        try person.press("Cancel")
        await save.value
    }

    @Test(arguments: [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                      ("largest", .light, .accessibilityExtraExtraExtraLarge)])
    func drawings(_ name: String, _ style: UIUserInterfaceStyle, _ category: UIContentSizeCategory) async throws {
        let person = try await PluginPhone(Self.notes, .init(package: "@example/plugin-calendar", title: "Calendar", isOn: true, shared: true),
                                           .init(package: "@example/plugin-tasks", title: "Tasks", isOn: true, shared: true), Self.mail,
                                           category: category, style: style)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.prepare(P.mail, try P.framed(P.prepared(P.mail, name: "Mail", id: 2)))
        try person.tick("Notes")
        let one = try await person.saveUntilTheSheet()
        try await person.draw("sheet-one-\(name)")
        try person.press("Cancel")
        await one.value

        try person.tick("Mail", "Tasks")
        let save = try await person.saveUntilTheSheet()
        try await person.draw("sheet-two-\(name)")
        try person.press("Cancel")
        await save.value
        try await person.draw("page-draft-\(name)")
    }

    /// The page after a refusal that goes away by itself.
    @Test(arguments: [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                      ("largest", .light, .accessibilityExtraExtraExtraLarge)])
    func drawingsOfTheRefusal(_ name: String, _ style: UIUserInterfaceStyle, _ category: UIContentSizeCategory) async throws {
        let person = try await PluginPhone(Self.notes, .init(package: P.mail, title: "Mail", isOn: true, shared: true), category: category, style: style)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.pluginAccessGrant, try P.reply("switch-grant-signer-unknown"))
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
        try await person.draw("page-try-again-\(name)")
    }

    private func turnOnCalendar(_ model: ConfigurationModel) async throws {
        let ability = try #require(model.abilities?.first { $0.title == "Calendar" })
        model.switchAbility(ability)
        try #require(await WatchTestSupport.eventually { model.choicesLoading == nil && model.abilityEdits[ability.ability] != nil })
        let section = try #require(model.abilityEdits[ability.ability]?.choices.sections.first)
        model.togglePick(try #require(section.options.first?.id), section: section, ability: ability.ability)
    }
}
