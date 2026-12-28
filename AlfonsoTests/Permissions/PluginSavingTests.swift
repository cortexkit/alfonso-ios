import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What happens to a signed permission between the sheet and the computer: when it goes out, what stops it, and what the page says. The page
/// and the model are the real ones, and the computer notes every request.
@MainActor @Suite(.serialized)
struct PluginSavingTests {
    private typealias P = PluginSamples
    private typealias Row = PluginComputer.Row
    private static let press = "Allow with Face ID"
    private static let onlyToSend = "You've already allowed this. It only has to be sent."
    private static let notes = Row(package: P.notes, title: "Notes")
    private static let mail = Row(package: P.mail, title: "Mail")

    /// Ada's page with a change of a tool and these plugins ticked, and permissions prepared for them.
    private func ticked(_ rows: Row...) async throws -> PluginPhone {
        let person = try await PluginPhone(rows)
        for (index, row) in rows.enumerated() {
            await person.computer.prepare(row.package, try P.framed(P.prepared(row.package, name: row.title, id: index + 1)))
            try person.tick(row.title)
        }
        person.changeATool()
        return person
    }

    private func allow(_ person: PluginPhone) async throws {
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        await save.value
    }

    /// The packages of the containers that went to Approvals, call by call.
    private func published(_ person: PluginPhone) async throws -> [[String?]] {
        try await person.calls(.fleetRecordPublish).map { params in
            try (try #require(params["containers_b64url"] as? [String])).map { try P.subject(of: $0).package }
        }
    }

    // MARK: Nothing signed goes out before the configuration is saved

    @Test func aRefusedConfigurationHoldsTheSignedPermissionBack() async throws {
        let person = try await ticked(Self.notes)
        defer { person.close() }
        await person.computer.script(.agentConfigure, .refusal("item_locked"))
        try await allow(person)
        #expect(await person.computer.writes == [.agentConfigure])
        #expect(person.model.status == "One of the items you changed can’t be changed. Nothing was saved.")
        #expect(person.shown.visibleLabels.contains(Self.onlyToSend) && person.button("Try again")?.isEnabled == true)
        #expect(!person.shown.visibleLabels.contains { $0.hasPrefix("Verify it’s you before") })

        // The next Save sends what was signed. Nobody is asked again.
        await person.save().value
        #expect(await person.computer.writes == [.agentConfigure, .agentConfigure, .fleetRecordPublish, .pluginAccessGrant])
        #expect(person.approvals.signatures == 1 && person.model.status == "Saved")
    }

    @Test func discardingTheRestTakesTheSignatureAway() async throws {
        let person = try await ticked(Self.notes)
        defer { person.close() }
        await person.computer.script(.agentConfigure, .refusal("item_locked"))
        try await allow(person)
        try person.tap("Cancel")
        try await person.answer("Discard")
        #expect(person.model.draft.count == 0 && !person.shown.visibleLabels.contains(Self.onlyToSend))
        #expect(await person.computer.writes == [.agentConfigure])

        // What was signed is gone, too, so the same plugin needs a new check.
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        #expect(await person.computer.writes == [.agentConfigure])
        try person.press("Cancel")
        await save.value
        #expect(person.approvals.signatures == 1)
    }

    /// The page is left while nobody knows whether the configuration is saved.
    @Test func leavingTakesTheSignatureAway() async throws {
        let person = try await ticked(Self.notes)
        defer { person.close() }
        try await lose(.agentConfigure, person)
        try await allow(person)
        #expect(await person.computer.writes == [.agentConfigure])
        person.shown.navigation.viewControllers.insert(UIViewController(), at: 0)
        try person.tap("Back")
        try await person.answer("Leave")
        try #require(await person.eventually { person.shown.navigation.topViewController !== person.page && person.model.signedPlugins.isEmpty })
        await person.model.refresh()
        #expect(await person.computer.writes == [.agentConfigure])
    }

    /// Two plugins under one signature. The one that is switched off again stays off everywhere, and the other one still goes.
    @Test func switchingOffAgainTakesOnlyThatPluginBack() async throws {
        let person = try await ticked(Self.notes, Self.mail)
        defer { person.close() }
        await person.computer.script(.agentConfigure, .refusal("item_locked"))
        try await allow(person)
        try person.tick("Notes")
        #expect(person.model.draft.plugins == [P.mail: true])
        await person.save().value
        #expect(try await published(person) == [[P.mail]])
        #expect(sameJSON(try #require(await person.calls(.fleetRecordPublish).first?["subject_names"]), [P.mail: "Mail"]))
        #expect(await person.calls(.pluginAccessGrant).map { $0["package"] as? String } == [P.mail])
        #expect(person.approvals.signatures == 1 && person.model.status == "Saved")
    }

    /// The sheet is only there for reading and signing.
    @Test func theSheetIsGoneBeforeAnythingGoesOut() async throws {
        let person = try await ticked(Self.notes)
        defer { person.close() }
        let seen = Seen()
        for operation in [FedOperation.agentConfigure, .fleetRecordPublish] {
            await person.computer.beforeNext(operation) { await seen.note(person.sheetTexts.isEmpty) }
        }
        try await allow(person)
        #expect(seen.all == [true, true] && person.model.status == "Saved")
    }

    /// The row of one plugin changes while the configuration is on its way. The other one of the same signature still goes.
    @Test func aPluginThatChangesBeforeItsSentStaysOff() async throws {
        let person = try await ticked(Self.notes, Self.mail)
        defer { person.close() }
        await person.computer.beforeNext(.agentConfigure) { [computer = person.computer] in
            await computer.show([.init(package: P.notes, title: "Notes 2"), Self.mail])
        }
        try await allow(person)
        #expect(try await published(person) == [[P.mail]])
        #expect(await person.calls(.pluginAccessGrant).map { $0["package"] as? String } == [P.mail])
        #expect(person.shown.visibleLabels.contains("This changed in the meantime.") && person.model.status != "Saved")
    }

    // MARK: Never for one computer alone without a word

    @Test(arguments: [true, false])
    func aSharedPluginIsNeverTurnedOnForOneComputerInstead(_ hasTheOperation: Bool) async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), hasTheOperation ? try P.reply("switch-prepare-only-this-computer")
            : .refusal("unknown_method"))
        await person.computer.script(.pluginAccessGrant, try P.reply("switch-grant-changed"))
        try person.tick("Notes")
        try await allow(person)
        #expect(await person.computer.writes == [.fleetRecordPublish, .pluginAccessGrant])
        #expect(person.shown.visibleLabels.contains("Notes would only count on Studio now, so it stays off. Save again if you want that."))
        #expect(person.model.draft.plugins == [P.notes: true] && person.model.status != "Saved")

        // The person has read it, and saves once more.
        await person.save().value
        let grants = await person.calls(.pluginAccessGrant)
        #expect(grants.count == 2 && grants.last?["container_b64url"] == nil && person.model.status == "Saved")
    }

    /// The time is over after the check, and one of two plugins has nothing to sign any more.
    @Test func onePluginThatDropsOutOnTheSheetIsNamedThere() async throws {
        let person = try await PluginPhone(Self.notes, Self.mail)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 3, day: 8)))
        await person.computer.prepare(P.mail, try P.framed(P.prepared(P.mail, name: "Mail", id: 2)), try P.reply("switch-prepare-only-this-computer"))
        person.approvals.onSignature = { [clock = person.clock] in clock.advance(days: 8) }
        try person.tick("Notes", "Mail")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        let line = "Mail would only count on Studio now, so it stays off. Save again if you want that."
        try await person.untilTheSheet(says: "Mail isn't part of this and stays off. \(line)")
        person.approvals.onSignature = nil
        try person.press(Self.press)
        await save.value
        #expect(await person.calls(.pluginAccessGrant).map { $0["package"] as? String } == [P.notes])
        #expect(person.shown.visibleLabels.contains(line) && person.model.draft.plugins == [P.mail: true])
    }

    /// The computer has turned it on, and its list says that it doesn't count on the others.
    @Test(arguments: [false, true])
    func aPermissionThatCountsHereAloneIsNoSuccess(_ isLost: Bool) async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.pluginAccessGrant, isLost ? .lost : try P.reply("switch-grant"))
        await person.computer.onNext(.pluginAccessGrant) { $0.show([.init(package: P.notes, title: "Notes", isOn: true)]) }
        try person.tick("Notes")
        try await allow(person)
        #expect(person.shown.visibleLabels.contains("Notes is on, but only on Studio so far."))
        #expect(person.model.status == nil && person.model.draft.count == 0)
        #expect(await person.calls(.pluginAccessGrant).count == 1)
    }

    // MARK: The last moment

    /// The request waits in the transport until the time is over. It's never written, and the person can sign once more.
    @Test func aPermissionThatIsTooLateNeverGoesOut() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 2, day: 8)))
        await person.computer.beforeNext(.pluginAccessGrant) { [clock = person.clock] in clock.advance(days: 8) }
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        try await person.untilTheSheet(says: "It's too late to send this again. Studio may already have it.")
        #expect(await person.calls(.pluginAccessGrant).isEmpty && person.approvals.signatures == 1)
        try person.press(Self.press)
        await save.value
        let grants = await person.calls(.pluginAccessGrant)
        try #require(grants.count == 1)
        #expect(try P.S.object(P.S.decoded(grants[0]["container_b64url"]), "record")["id"] as? String == P.id(2))
        #expect(person.model.status == "Saved")
    }

    @Test func aPermissionUnderAnEarlierKeyNeverGoesOut() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 2)))
        await person.computer.beforeNext(.pluginAccessGrant) { try? await person.changeKey() }
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        try person.press(Self.press)
        try await person.untilTheSheet(says: "This phone's approval key has changed. Studio may already have this. "
            + "If it still waits in a moment, please allow it again.")
        #expect(await person.calls(.pluginAccessGrant).isEmpty && person.approvals.signatures == 1)
        try person.press("Cancel")
        await save.value
        #expect(await person.calls(.pluginAccessGrant).isEmpty)
    }

    /// The page goes away while the request waits in the transport.
    @Test func aPermissionDoesntGoOutWithoutItsPage() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.beforeNext(.pluginAccessGrant) { await person.model.stop() }
        try person.tick("Notes")
        try await allow(person)
        #expect(await person.computer.writes == [.fleetRecordPublish])
    }

    @Test func tryAgainAlsoAsksForTheTime() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()), try P.framed(P.prepared(id: 2, day: 8)))
        await person.computer.script(.pluginAccessGrant, try P.reply("switch-grant-signer-unknown"))
        try person.tick("Notes")
        try await allow(person)
        person.clock.advance(days: 8)
        try person.tap("Try again")
        try await person.untilTheSheet(says: "It's too late to send this again. Studio may already have it.")
        #expect(await person.calls(.pluginAccessGrant).count == 1)
        try person.press("Cancel")
        try #require(await person.eventually { !person.model.saving })
        #expect(person.shown.visibleLabels.contains("Notes stays off, because this wasn't allowed."))
    }

    // MARK: Leaving while nobody knows

    /// What the transport would know about a change that was sent isn't there yet, and the list can't say it either.
    private func lose(_ operation: FedOperation, _ person: PluginPhone) async throws {
        await person.computer.script(operation, .lost)
        await person.computer.setUndecided(true)
    }

    @Test(arguments: [true, false])
    func aPageWithAnUnknownChangeCanBeLeft(_ hasMore: Bool) async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        try await lose(.agentConfigure, person)
        person.changeATool()
        if hasMore {
            await person.computer.prepare(P.notes, try P.framed(P.prepared()))
            try person.tick("Notes")
            try await allow(person)
        } else {
            await person.save().value
        }
        try #require(person.model.awaitingReadBack && !person.model.canSave)
        #expect(person.shown.check("Notes")?.isEnabled == false)
        person.shown.navigation.viewControllers.insert(UIViewController(), at: 0)

        let line = "Studio hasn't confirmed the last change, so it may still arrive." + (hasMore ? " Changes that weren't sent are dropped." : "")
        try person.tap("Back")
        try #require(await person.eventually { person.questionTexts.contains("Leave this page?") })
        #expect(person.questionTexts.contains(line), "\(person.questionTexts)")
        try await person.answer("Stay")
        #expect(person.shown.navigation.topViewController === person.page && person.model.draft.count > 0)

        // The swipe down asks the same, and so does Cancel. Cancel leaves the page here, because it can't go on.
        person.page.attemptedGuardedDismissal()
        try #require(await person.eventually { person.questionTexts.contains(line) })
        try await person.answer("Stay")
        try person.tap("Cancel")
        try #require(await person.eventually { person.questionTexts.contains(line) })
        try await person.answer("Leave")
        #expect(await person.eventually { person.shown.navigation.topViewController !== person.page })
        #expect(await person.computer.writes == [.agentConfigure])
    }

    @Test func aRunningSaveStillKeepsThePage() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        let seen = Seen()
        await person.computer.beforeNext(.agentConfigure) { @MainActor in
            seen.note(person.page.isModalInPresentation)
            seen.note(!person.model.canLeave)
            person.page.back()
            seen.note(person.page.presentedViewController == nil)
        }
        person.changeATool()
        await person.save().value
        #expect(seen.all == [true, true, true])
        #expect(person.model.status == "Saved" && !person.page.isModalInPresentation)
    }

    /// The page checks by itself, and on "Check again". Both only read, and both end with the page.
    @Test func thePageChecksByItselfUntilItKnows() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        try await lose(.agentConfigure, person)
        person.changeATool()
        await person.save().value
        var reads = await person.calls(.agentConfiguration).count
        func readsOnce(_ start: () throws -> Void) async throws {
            try start()
            let before = reads
            try #require(await WatchTestSupport.eventually { await person.calls(.agentConfiguration).count > before && !person.model.checking })
            reads = await person.calls(.agentConfiguration).count
        }
        try await readsOnce { person.checks.pass() }
        try await readsOnce { person.checks.pass() }
        #expect(person.model.awaitingReadBack && person.shown.visibleLabels.contains("Checking whether it saved…"))
        try await readsOnce { try person.tap("Check again") }
        #expect(await person.computer.writes == [.agentConfigure])

        await person.computer.configure()
        person.checks.pass()
        try #require(await person.eventually { person.model.status == "Saved" && !person.model.awaitingReadBack })
        #expect(person.button("Check again") == nil && person.model.takesEdits)
        #expect(await person.computer.writes == [.agentConfigure])
    }

    @Test func theChecksEndWithThePage() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        try await lose(.agentConfigure, person)
        person.changeATool()
        await person.save().value
        try #require(await person.eventually { person.checks.waiting == 1 })
        let reads = await person.calls(.agentConfiguration).count
        person.model.stop()
        person.checks.pass()
        #expect(await person.eventually { person.checks.waiting == 0 })
        #expect(await person.calls(.agentConfiguration).count == reads)
    }

    /// A sheet's own delegate still hears everything while the page asks.
    @Test func aSwipeIsAskedAboutAndTheSheetsOwnerStillHears() async throws {
        let host = try PermissionSigningPageTestsHelpers.Host(UIViewController())
        defer { host.close() }
        let page = UIViewController(), sheet = UINavigationController(rootViewController: page), owner = Owner()
        sheet.presentationController?.delegate = owner
        host.window.rootViewController?.present(sheet, animated: false)
        try #require(await WatchTestSupport.eventually { page.viewIfLoaded?.window != nil })
        var asked = 0
        let swipes = SheetSwipeGuard { asked += 1 }
        swipes.watch(page)
        swipes.holds(true)
        #expect(sheet.isModalInPresentation)
        let presentation = try #require(sheet.presentationController)
        presentation.delegate?.presentationControllerDidAttemptToDismiss?(presentation)
        presentation.delegate?.presentationControllerDidDismiss?(presentation)
        #expect(asked == 1 && owner.heard == 1)
        swipes.end()
        #expect(!sheet.isModalInPresentation && presentation.delegate === owner)
    }

    // MARK: Honest words

    /// "Try again" whose answer is lost, and the list says that the plugin is on here alone. The draft is empty, and still nothing is "Saved".
    @Test func tryAgainSaysSavedOnlyIfItIs() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        await person.computer.script(.pluginAccessGrant, try P.reply("switch-grant-signer-unknown"))
        await person.computer.script(.pluginAccessGrant, .lost)
        try person.tick("Notes")
        try await allow(person)
        await person.computer.onNext(.pluginAccessGrant) { $0.show([.init(package: P.notes, title: "Notes", isOn: true)]) }
        try person.tap("Try again")
        try #require(await person.eventually { !person.model.saving && person.shown.visibleLabels.contains("Notes is on, but only on Studio so far.") })
        #expect(person.model.draft.count == 0 && person.model.status == nil)
        #expect(!person.shown.visibleLabels.contains("Saved"))
    }

    /// The key changes while the configuration is on its way. The new sheet says why, and that the rest is saved.
    @Test func aFollowUpSheetSaysWhatIsSavedAlready() async throws {
        let person = try await ticked(Self.notes)
        defer { person.close() }
        await person.computer.beforeNext(.agentConfigure) { try? await person.changeKey() }
        let save = try await person.saveUntilTheSheet()
        #expect(!person.sheetTexts.contains("Everything else is saved."))
        try person.press(Self.press)
        try await person.untilTheSheet(says: "This phone's approval key has changed, so nothing was sent. Please allow it again.")
        #expect(person.sheetTexts.contains("Everything else is saved."))
        #expect(await person.computer.writes == [.agentConfigure])
        try person.press("Cancel")
        await save.value
        #expect(await person.computer.writes == [.agentConfigure])
        let labels = person.shown.visibleLabels
        #expect(labels.contains("Notes stays off, because this wasn't allowed."))
        #expect(!labels.contains("Saved") && !labels.contains("Not saved. Your changes are still here."))
        #expect(person.model.draft.plugins == [P.notes: true] && person.model.draft.items.isEmpty)
    }

    // MARK: The sheet and time

    /// Nobody touches the sheet while its time runs out.
    @Test func theSheetSaysByItselfThatItsTooLate() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        person.clock.advance(7 * 86_400 - 0.3)
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        person.clock.advance(1)
        #expect(await person.eventually { person.sheetTexts.contains("The delivery deadline has passed.") })
        try person.press("Cancel")
        await save.value
    }

    @Test func aPressThatIsntTakenSaysWhy() async throws {
        let person = try await PluginPhone(Self.notes)
        defer { person.close() }
        await person.computer.prepare(P.notes, try P.framed(P.prepared()))
        try person.tick("Notes")
        let save = try await person.saveUntilTheSheet()
        person.clock.advance(days: 8)
        try person.press(Self.press)
        #expect(await person.eventually { person.sheetTexts.contains("The delivery deadline has passed.") })
        #expect(person.approvals.signatures == 0)
        try person.press("Cancel")
        await save.value
    }

    @Test func recordsWhoseTimeCantBeReadCantBeSigned() async throws {
        final class Unclear: RecordSigning {
            override func timeState(of prepared: PreparedRecords) -> SignedCard.TimeState? { nil }
        }
        let phone = ChoicePhone()
        try await phone.register()
        var keys = PermissionSigningKeys(registry: phone.registry)
        keys.hasPasscode = { true }
        let reply = try JSONSerialization.data(withJSONObject: P.prepared())
        let access = try PluginAccess([.init(package: P.notes, reply: reply)], for: P.ada,
                                      place: .init(thisComputer: P.studio, fonsos: .known([.init(agentID: P.ada, name: "Ada")])))
        let signing = Unclear(.confirm, on: .init(id: ConfigConsentClient.sampleComputer, name: "Studio", client: phone.client), keys: keys)
        let content = RecordSigning.Content(parts: access.all.compactMap(\.grant).compactMap(RecordSigning.Content.Part.init), belongsTogether: false)
        signing.show(content, from: try #require(access.records))
        #expect(signing.blocker == .unreadable && !signing.canSign)
        await signing.confirm(content, reason: "?")
        #expect(phone.approvalMaker.signatures == 0)
    }

    // MARK: A sheet that doesn't come

    private final class Deaf: UIViewController {
        override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {}
    }

    /// UIKit shows nothing and says nothing. The Save ends and can be pressed again.
    @Test func aSheetThatIsntShownEndsTheSave() async throws {
        let person = try await ticked(Self.notes)
        defer { person.close() }
        person.shown.navigation.pushViewController(Deaf(), animated: false)
        let front = try #require(person.shown.navigation.topViewController)
        try #require(await person.eventually { front.viewIfLoaded?.window != nil })
        _ = person.save()
        try #require(await WatchTestSupport.eventually { await !person.calls(.pluginAccessPrepare).isEmpty })
        #expect(await person.eventually { !person.model.saving && person.model.status == "Not saved. Your changes are still here." })
        #expect(person.model.canSave)
        #expect(await person.computer.writes.isEmpty)
    }

    /// What was true at moments in the middle of a Save.
    @MainActor private final class Seen {
        private(set) var all: [Bool] = []
        func note(_ value: Bool) { all.append(value) }
    }

    private final class Owner: NSObject, UIAdaptivePresentationControllerDelegate {
        private(set) var heard = 0
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { heard += 1 }
    }
}
