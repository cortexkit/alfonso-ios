import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// What must never happen with a permission behind an ordinary card's choice.
@MainActor @Suite(.serialized)
struct ChoicePermissionTests: AsyncPredicateTestWaits {
    private typealias S = ChoiceSamples
    private static let label = "Always allow emails to anna@example.com"

    private func ready(tap: Bool = false) async throws -> ChoicePhone {
        let phone = ChoicePhone()
        try await phone.register()
        if tap { try await phone.registerTapKey() }
        return phone
    }

    private static let pluginID = "@example/plugin-gmail"

    private func toSign(_ record: ElicitationRecord, picks: ElicitationPicksAnswer? = nil, picked: PickedGrants? = nil,
                        option: Int = 1) throws -> ChoiceToSign {
        guard case let .signs(choice) = ChoiceToSign.read(record.options[option], on: record, picks: picks, picked: picked) else {
            throw CocoaError(.featureUnsupported)
        }
        return choice
    }

    private func signer(_ answer: [String: any Sendable]?) -> String? {
        let answer = answer.map { $0 as S.Object }
        return (answer?["grantSignatures"] as? [S.Object])?.first?["signer"] as? String
            ?? (answer?["grantListSignature"] as? S.Object)?["signer"] as? String
    }

    // MARK: A signature for rows that weren't on the screen, or for other ticks

    @Test func theButtonWaitsUntilAllRowsWereOpen() async throws {
        let phone = try await ready(tap: true)
        let card = try S.option(rows: 9, signing: "tap")
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        #expect(page.sentences.count == 3)
        #expect(try !page.press(Self.label))
        #expect(try page.press("Show all 9"))
        #expect(page.sentences.count == 9)
        #expect(!page.buttons.contains { $0.accessibilityLabel == "Show all 9" })
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "always_exact")))
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
    }

    /// Three rows stand there at once. A fourth takes the list.
    @Test(arguments: [(3, true), (4, false)])
    func threeRowsNeedNoList(_ rows: Int, _ works: Bool) async throws {
        let phone = try await ready()
        let page = try await ChoicePage(phone, phone.show(S.option(rows: rows)))
        defer { page.close() }
        #expect(page.sentences.count == 3)
        #expect(try page.isEnabled(Self.label) == works)
    }

    @Test func theYesBelongsToTheTicksWhoseRowsAreShown() async throws {
        let phone = try await ready()
        let record = try await phone.show(S.card("section"))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try S.reply(S.step("section", "picked_grants")))
        page.tick("Cedar")
        page.tick("Marble")
        #expect(await eventually { (try? page.isEnabled("Install")) == true })
        #expect(page.sentences == ["Cedar may read with Gmail.", "Marble may read with Gmail."])
        // Anybody can name a plugin "Gmail". Its exact id stands once below both.
        let below = page.texts.drop { $0 != "Marble may read with Gmail." }.dropFirst().first
        #expect(below == Self.pluginID && page.texts.filter { $0 == Self.pluginID }.count == 1, "\(page.texts)")

        // The button that was on the page before the next tick, pressed after it.
        let stale = try page.button("Install")
        page.tick("Birch")
        #expect(page.sentences.isEmpty)
        #expect(try !page.isEnabled("Install"))
        _ = stale.accessibilityActivate()
        stale.sendActions(for: .touchUpInside)
        // The computer's answer for the first two says nothing about three.
        await phone.client.script(.consentPickedGrants, try S.reply(S.step("section", "picked_grants")))
        page.tick("Birch")
        page.tick("Marble")
        #expect(await eventually { page.texts.contains(ChoiceBlocker.unreadableLine) })
        #expect(try !page.isEnabled("Install"))
        #expect(await phone.answers().isEmpty)
        #expect(phone.approvalMaker.signatures == 0)
    }

    /// The computer is asked once, 300 ms after the last tick.
    @Test func onlyTheLastTickIsAskedFor() async throws {
        let phone = try await ready()
        let pauses = Pauses()
        let page = try await ChoicePage(phone, phone.show(S.card("section")), ticksPause: { try await pauses.wait($0) })
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try S.reply(S.step("section", "picked_grants")))
        page.tick("Cedar")
        page.tick("Marble")
        #expect(await eventually { await pauses.asked == [.milliseconds(300), .milliseconds(300)] })
        #expect(await phone.client.calls(.consentPickedGrants).isEmpty)
        await pauses.end()
        #expect(await eventually { page.sentences.count == 2 })
        #expect(await phone.client.calls(.consentPickedGrants).count == 1)
    }

    @Test func withoutAnAnswerForTheTicksThereIsAnotherTry() async throws {
        let phone = try await ready()
        let page = try await ChoicePage(phone, phone.show(S.card("section")))
        defer { page.close() }
        page.tick("Cedar")
        page.tick("Marble")
        #expect(await eventually { page.texts.contains("Couldn't read what this allows.") })
        #expect(try !page.isEnabled("Install"))
        await phone.client.script(.consentPickedGrants, try S.reply(S.step("section", "picked_grants")))
        #expect(try page.press("Try again"))
        #expect(await eventually { (try? page.isEnabled("Install")) == true })
    }

    // MARK: An answer without a signature

    @Test func aChoiceWithAPermissionIsNeverAnsweredWithoutASignature() async throws {
        let phone = try await ready()
        let record = try await phone.show(S.card("option"))
        for _ in 0..<3 { await phone.store.tap(record.options[1], on: record) }
        // An option without a permission that has the id of the one with it.
        let twin = try await phone.show(S.changing(S.card("option"), option: "send") { $0["id"] = "always_exact" })
        for _ in 0..<3 { await phone.store.tap(twin.options[0], on: twin) }
        let ticked = try await phone.show(S.card("section"))
        let picks = ElicitationPicksAnswer(selections: ["gmail": ["cedar"]], digest: "picks-1")
        for _ in 0..<3 { await phone.store.tap(ticked.options[0], on: ticked, picks: picks) }
        #expect(phone.store.armed == nil)
        #expect(await phone.answers().isEmpty)
        #expect(await phone.owner.attempts == 0)
    }

    enum Obstacle: String, CaseIterable, Sendable { case noKeyYet, noPasscode, otherIssuer, noGrant, wrongKind, tooManySigners }

    @Test(arguments: Obstacle.allCases)
    func theButtonIsPaleAndSaysWhy(_ obstacle: Obstacle) async throws {
        let phone = ChoicePhone()
        if obstacle != .noKeyYet { try await phone.register() }
        if obstacle == .noPasscode { phone.store.hasPasscode = { false } }
        var card = try S.card("option")
        let line: String
        switch obstacle {
        case .noKeyYet: line = "Studio doesn't know this phone's key yet."
        case .noPasscode: line = "This phone has no passcode."
        case .otherIssuer, .noGrant, .wrongKind:
            line = "This card can't be read whole. Update Alfonso."
            if obstacle == .otherIssuer { card["requesterLabel"] = "reserved:cerebellum" }
            card = try S.changing(card, option: "always_exact") { option in
                var grant = try #require(option["grant"] as? S.Object)
                switch obstacle {
                case .otherIssuer: break
                case .noGrant: option["grant"] = NSNull()
                default: grant["later"] = true; option["grant"] = grant
                }
            }
        case .tooManySigners:
            // The recorded card of nine permissions, from a computer that takes no list.
            line = "Update CortexKit on Studio to approve this here."
            card = try S.card("nine_sections")
            card["signatureList"] = nil
        }
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        let label = obstacle == .tooManySigners ? "Install" : Self.label
        if obstacle == .tooManySigners {
            await phone.client.script(.consentPickedGrants, try S.reply(S.step("nine_sections", "picked_grants")))
            page.tick("Cedar")
        }
        #expect(await eventually { page.texts.contains(line) }, "\(page.texts)")
        #expect(try !page.isEnabled(label))
        #expect(page.buttons.contains { $0.accessibilityLabel == "Try again" } == (obstacle == .noKeyYet))
        // The choices without a permission still work.
        if obstacle != .tooManySigners { #expect(try page.isEnabled("Send")) }
        #expect(await phone.answers().isEmpty)
        guard obstacle == .noKeyYet else { return }
        await phone.client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(
            try TapKeySamples.object("registered", fingerprint: ChoicePhone.key))))
        try page.press("Try again")
        #expect(await eventually { (try? page.isEnabled(label)) == true })
    }

    // MARK: The key that asks nobody

    @Test func oneTapSignsAnEverydayPermission() async throws {
        let phone = try await ready(tap: true)
        let asked = phone.approvalMaker.ownerChecks.asked
        let card = try S.option(signing: "tap")
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "always_exact")))
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        #expect(await signer(phone.answers().first) == TapKeySamples.fingerprint)
        #expect(phone.approvalMaker.ownerChecks.asked == asked)
    }

    enum Stricter: String, CaseIterable, Sendable {
        case check, unknownWord, requirePresence, cardRequiresPresence, twoRecords
        /// The computer says that a tap is enough to send email. This phone reads in the permission itself that it isn't.
        case emailAddress
    }

    @Test(arguments: Stricter.allCases)
    func theTapKeySignsNothingElse(_ stricter: Stricter) async throws {
        let phone = try await ready(tap: true)
        let asked = phone.approvalMaker.ownerChecks.asked
        var card = try S.option(signing: stricter == .check ? "check" : stricter == .unknownWord ? "press" : "tap")
        if stricter == .emailAddress { card = try S.option(signing: "tap", address: "anna@example.com") }
        if stricter == .cardRequiresPresence { card["requirePresence"] = true }
        if stricter == .requirePresence {
            card = try S.changing(card, option: "always_exact") { $0["require_presence"] = true }
        }
        var picks: ElicitationPicksAnswer?
        var picked: PickedGrants?
        var option = 1
        if stricter == .twoRecords {
            card = try S.card("nine_sections")
            option = 0
        }
        let record = try await phone.show(card)
        if stricter == .twoRecords {
            var reply = try S.result(S.step("nine_sections", "picked_grants"))
            reply["grants"] = try #require(reply["grants"] as? [S.Object]).map { $0.merging(["signing": "tap"]) { $1 } }
            await phone.client.script(.consentPickedGrants, try S.framed(reply))
            let asked = try S.params(S.step("nine_sections", "picked_grants"))
            let ticks = ElicitationPicksAnswer(selections: try #require(asked["selections"] as? [String: [String]]), digest: "picks-1")
            guard case let .read(read) = await phone.store.readPickedGrants(record, picks: ticks) else {
                Issue.record("not read")
                return
            }
            #expect(read.tapIsEnough)
            (picks, picked) = (ticks, read)
        }
        let choice = try toSign(record, picks: picks, picked: picked, option: option)
        #expect(phone.store.choiceKey(choice, on: record) == .check(makesTapKey: false))
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: choice.option.id, selections: picks?.selections)))
        await phone.store.approveChoice(ChoicePress(choice) { true }, on: record)
        #expect(await signer(phone.answers().first) == ChoicePhone.key)
        #expect(phone.approvalMaker.ownerChecks.asked == asked + 1)
    }

    /// The person switches to being asked always while a card is open. For permissions behind ticks, only the answer about the
    /// ticks says so: before the tap, or by refusing it. Either way the next press asks.
    @Test(arguments: [true, false])
    func ticksOnACardFollowTheSetting(asksBefore: Bool) async throws {
        func behindTicks(_ signing: String) throws -> ConfigConsentClient.Reply {
            var reply = try S.result(S.step("section", "picked_grants"))
            reply["grants"] = try #require(reply["grants"] as? [S.Object]).map { $0.merging(["signing": signing]) { $1 } }
            return try S.framed(reply)
        }
        let phone = try await ready(tap: true)
        let asked = phone.approvalMaker.ownerChecks.asked
        let card = try S.card("section")
        let record = try await phone.show(card, reads: 4)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try behindTicks("tap"))
        page.tick("Cedar")
        page.tick("Marble")
        #expect(await eventually { (try? page.isEnabled("Install")) == true })

        await phone.client.script(.consentPickedGrants, try behindTicks(asksBefore ? "check" : "tap"))
        if !asksBefore {
            await phone.client.script(.consentAnswer, try S.framed([
                "ok": false, "code": "elicitation_presence_required", "elicitation": card,
            ]))
        }
        #expect(try page.press("Install"))
        #expect(await eventually { phone.store.failure != nil })
        #expect(phone.store.failure?.text == ElicitationFailure.nowNeedsConfirmationLine)
        #expect(await phone.answers().count == (asksBefore ? 0 : 1))
        #expect(phone.approvalMaker.ownerChecks.asked == asked)

        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "install", selections: ["gmail": ["cedar", "marble"]])))
        #expect(await eventually { page.texts.contains(VerificationWords.title) }, "the button doesn't say that it asks")
        #expect(try page.press("Install"))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        #expect(await signer(phone.answers().last) == ChoicePhone.key)
        #expect(phone.approvalMaker.ownerChecks.asked == asked + 1)
    }

    enum Away: String, CaseIterable, Sendable { case notInFront, leftBeforeSigning, appInactive, pageGone, pressedTwice }

    @Test(arguments: Away.allCases)
    func theTapKeySignsOnlyForAPressOnTheButtonInFront(_ away: Away) async throws {
        let phone = try await ready(tap: true)
        let record = try await phone.show(S.option(signing: "tap"), reads: 4)
        switch away {
        case .notInFront:
            await phone.store.approveChoice(ChoicePress(try toSign(record)) { false }, on: record)
        case .leftBeforeSigning:
            // The press counts, but while the card is read again the person has left.
            let front = Front()
            await phone.client.onNextRequest(.consentGet) { front.isIn = false }
            await phone.store.approveChoice(ChoicePress(try toSign(record)) { front.isIn }, on: record)
            #expect(await phone.client.calls(.consentGet).count == 1)
        case .appInactive, .pageGone:
            let page = try ChoicePage(phone, record)
            let button = try page.button(Self.label)
            #expect(button.isEnabled)
            if away == .appInactive { page.page.setPreviewSceneState(.foregroundInactive) } else { page.close() }
            _ = button.accessibilityActivate()
            button.sendActions(for: .touchUpInside)
            try await Task.sleep(for: .milliseconds(100))
            page.close()
        case .pressedTwice:
            let press = ChoicePress(try toSign(record)) { true }
            #expect(press.spend() && !press.counts && !press.spend())
            await phone.store.approveChoice(press, on: record)
        }
        #expect(await phone.answers().isEmpty)
        #expect(phone.store.localState(id: record.id) == .none && phone.store.signingGrantID == nil)
    }

    /// The first everyday permission is signed with a check, which also vouches for the new key. Nobody is asked for that alone.
    @Test func theFirstCheckAlsoMakesTheTapKey() async throws {
        let phone = try await ready()
        let card = try S.option(signing: "tap")
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        #expect(await eventually { page.texts.contains(ChoiceKey.tapFromThenOn) })
        #expect(!phone.tapKeys.hasKey)
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "always_exact")))
        await phone.client.script(.tapKeyStatus, .body(ConfigConsentSamples.bare(try TapKeySamples.object("none"))))
        await phone.client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        #expect(await signer(phone.answers().first) == ChoicePhone.key)
        #expect(phone.approvalMaker.ownerChecks.asked == 1 && phone.approvalMaker.signatures == 2)
        #expect(phone.approvalMaker.ownerChecks.allEnded)
        #expect(await eventually { phone.tapKeys.registration(computerID: ConfigConsentClient.sampleComputer) != nil })
        #expect(await phone.client.calls(.tapKeyRegister).count == 1)
    }

    @Test func aComputerWithoutTapKeysIsPromisedNothing() async throws {
        let phone = try await ready()
        await phone.client.setNotOffered([.tapKeyRegister])
        let record = try await phone.show(S.option(signing: "tap"))
        await phone.store.readTapKeyOffer(record)
        #expect(try phone.store.choiceKey(toSign(record), on: record) == .check(makesTapKey: false))
    }

    // MARK: Around the check

    enum Meanwhile: String, CaseIterable, Sendable { case beforeTheCheck, duringTheCheck, cancelled, sessionEnded }

    @Test(arguments: Meanwhile.allCases)
    func whatChangedMeanwhileSendsNothing(_ meanwhile: Meanwhile) async throws {
        let phone = try await ready()
        let card = try S.card("option")
        let changed = try S.changing(card, option: "always_exact") { $0["grant"] = try S.grant(rows: 2) }
        let record = try await phone.show(card, reads: meanwhile == .beforeTheCheck ? 0 : 1)
        await phone.client.script(.consentGet, try S.framed(changed))
        switch meanwhile {
        case .beforeTheCheck, .duringTheCheck: break
        case .cancelled: phone.approvalMaker.signingRefusal = .authenticationRefused
        case .sessionEnded: phone.approvalMaker.onSignature = { [client = phone.client] in client.publishSession(nil) }
        }
        await phone.store.approveChoice(ChoicePress(try toSign(record)) { true }, on: record)
        #expect(await phone.answers().isEmpty)
        #expect(phone.approvalMaker.signatures == (meanwhile == .beforeTheCheck || meanwhile == .cancelled ? 0 : 1))
        let line = switch meanwhile {
        case .beforeTheCheck, .duringTheCheck: ConfigPlanCard.changed
        case .cancelled: ConfigPlanCard.cancelled
        case .sessionEnded: "Couldn't confirm this request. Nothing was sent."
        }
        #expect(phone.store.failure?.text == line)
    }

    /// "Verify it's you" takes some seconds, and after it the card is compared with what was signed. A yes that comes
    /// after the card's end isn't sent.
    @Test(arguments: [(7.031, true), (601, false)])
    func theCheckMayTakeAWhile(_ seconds: TimeInterval, _ inTime: Bool) async throws {
        let phone = try await ready()
        let card = try S.card("option")
        let record = try await phone.show(card)
        phone.approvalMaker.onSignature = { [clock = phone.clock] in clock.advance(seconds) }
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "always_exact")))
        await phone.store.approveChoice(ChoicePress(try toSign(record)) { true }, on: record)
        #expect((phone.store.failure == nil) == inTime)
        #expect(await phone.answers().map { $0["choiceId"] as? String } == (inTime ? ["always_exact"] : []))
    }

    /// "Always allowed" repeats the choice. It names no computer, and nothing says it before this phone's answer has arrived.
    @Test func thePageNeverSaysAllowedForAComputer() async throws {
        let phone = try await ready()
        let card = try S.card("option")
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        var before: [String] = []
        await phone.client.script(.consentAnswer, try S.reply(S.step("option", "answer")))
        await phone.client.onNextRequest(.consentAnswer) { before = page.texts }
        try page.press(Self.label)
        #expect(await eventually { page.texts.contains("Always allowed: emails to anna@example.com") })
        #expect(!before.isEmpty && !before.contains { $0.localizedCaseInsensitiveContains("allowed") })
        #expect(!page.texts.contains { $0.localizedCaseInsensitiveContains("allowed") && ($0.contains("Studio") || $0.contains("Laptop")) })
    }

    @Test func aPermissionWithAnEndSaysSo() async throws {
        let phone = try await ready()
        let page = try await ChoicePage(phone, phone.show(S.option(endsAtMs: 86_400_000)))
        defer { page.close() }
        #expect(page.texts.contains { $0.hasPrefix("Permission expires ") })
    }

    // MARK: What the signature covers, and the button doesn't say

    /// The label comes from whoever filed the card. "Allow for one hour" could stand on a permission without an end.
    @Test func aPermissionWithoutAnEndSaysSo() async throws {
        let phone = try await ready()
        let card = try S.changing(S.card("option"), option: "always_exact") { $0["label"] = "Allow for one hour" }
        let page = try await ChoicePage(phone, phone.show(card))
        defer { page.close() }
        #expect(page.texts.contains("Until you revoke it"))
        #expect(try page.button("Allow for one hour").accessibilityLabel?.contains("Until you revoke it") == true)
    }

    @Test func earlierPermissionsThatEndAreNamed() async throws {
        let phone = try await ready()
        let page = try await ChoicePage(phone, phone.show(S.card("option_that_replaces")))
        defer { page.close() }
        #expect(page.texts.contains("Replaces an earlier permission"))
        let plain = try await ChoicePage(phone, phone.show(S.card("option")))
        defer { plain.close() }
        #expect(!plain.texts.contains { $0.hasPrefix("Replaces ") })
    }

    /// Only the id is signed. The computer could call another Fonso "Cedar".
    @Test(arguments: [
        (["agent-cedar": "Cedar", "agent-marble": "Marble"], nil),
        (["agent-marble": "Marble"], "Cedar ‹agent-cedar›"),
        // Somebody else's Fonso under the name of one that this phone knows.
        (["agent-marble": "Cedar"], "Cedar ‹agent-cedar›"),
        (["agent-cedar": "Maple", "agent-marble": "Cedar"], "Cedar ‹agent-cedar› is Maple on this phone"),
        (["agent-cedar": "Cedar", "agent-marble": "Cedar"], "Cedar ‹agent-cedar›"),
    ] as [([String: String], String?)])
    func aFonsoIsNamedAsThisPhoneKnowsIt(_ known: [String: String], _ line: String?) async throws {
        let phone = try await ready()
        let page = try await ChoicePage(phone, phone.show(S.card("option")), directory: ChoicePhone.directory(known))
        defer { page.close() }
        // Once, and beside the sentence. That one has the card's name alone, as the app judges by itself who is known.
        #expect(page.texts.filter { $0.contains("‹agent-") } == [line].compactMap(\.self))
        #expect(page.sentences == ["Cedar may send an email with Gmail."])
    }

    /// What the computer has drawn beside a signed record is never compared with it and never shown. Another version of it draws the same
    /// record in other words.
    @Test func anotherDrawingOfTheSameRecordChangesNothing() async throws {
        let served = try S.card("option")
        let other = try S.changing(served, option: "always_exact") { option in
            var grant = try #require(option["grant"] as? S.Object), drawn = try #require(grant["card"] as? S.Object)
            var rows = try #require(drawn["rows"] as? [S.Object])
            drawn["title"] = "Allow nothing?"
            drawn["decision"] = "install"
            rows[0]["sends"] = ["Read the weather"]
            drawn["rows"] = rows
            grant["card"] = drawn
            grant["lines"] = nil
            option["grant"] = grant
        }
        var seen: [[String]] = [], signed: [Data] = []
        for card in [served, other] {
            let phone = try await ready()
            let page = try await ChoicePage(phone, phone.show(card))
            defer { page.close() }
            #expect(try page.isEnabled(Self.label))
            seen.append(page.texts)
            let grants = try ChoiceGrants(optionsOf: JSONSerialization.data(withJSONObject: card),
                                          place: .init(thisComputer: nil, fonsos: .judgedByApp))
            let grant = try #require(grants.all.first?.grant)
            #expect(grant.lines.map(\.text) == ["Cedar may send an email with Gmail."])
            signed.append(try S.signedText(of: grants))
        }
        #expect(seen[0] == seen[1] && signed[0] == signed[1])
        #expect(!seen[1].contains { $0.contains("weather") || $0.contains("nothing") })
    }

    /// A folder's name comes from the computer, which could call any folder so. Its whole path stands in the sentence, once, and breaks
    /// after a slash.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aFolderHasItsWholePath(size: UIContentSizeCategory) async throws {
        let phone = try await ready()
        let page = try await ChoicePage(phone, phone.show(S.folder(S.longFolder)), height: 3_200, size: size)
        defer { page.close() }
        let sentence = "Everybody in My notes ‹\(S.longFolder)› may send an email with Gmail."
        #expect(page.texts.filter { $0.contains(S.longFolder) } == [sentence])
        let label = try #require(page.label(sentence))
        let drawn = try #require(label.text)
        #expect(drawn.contains("‹" + VisibleCodes.breakingAtSlashes(S.longFolder) + "›"))
        let fits = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        #expect(label.numberOfLines == 0 && label.bounds.height >= fits.height - 1, "nothing is cut off")
    }

    /// A switch for a plugin has its own way in Service Connections, and this app doesn't have it. If a card of that kind comes all the
    /// same, there's only a no.
    @Test func aCardForAPluginsAccessIsOnlyDeclined() async throws {
        let phone = try await ready()
        var card = try S.card("option")
        card["kind"] = "plugin_access"
        let record = try await phone.show(card)
        #expect(record.inputsUnreadable && record.permissionCard == nil && record.choices == nil)
        for option in record.options where option.effect.isGrant {
            for _ in 0..<3 { await phone.store.tap(option, on: record) }
        }
        await phone.store.approveGrant(record)
        #expect(await phone.answers().isEmpty)
        #expect(phone.approvalMaker.signatures == 0)
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "decline")))
        await phone.store.tap(try #require(record.soleOrdinaryOption(effect: .decline)), on: record)
        #expect(await phone.answers().count == 1)
        #expect(phone.approvalMaker.signatures == 0)
    }

    /// The computer that sent the card names the others. Its word for one that isn't paired with this phone could be the
    /// name of one that is.
    @Test func aComputerThatIsntPairedHasItsIDBesideItsName() async throws {
        let phone = try await ready()
        phone.name(["Workshop"])
        let page = try await ChoicePage(phone, phone.show(S.card("option")))
        defer { page.close() }
        #expect(page.texts.contains { $0.hasPrefix("On Workshop and Laptop ‹2") }, "\(page.texts)")
    }

    // MARK: Cards that say two things

    /// Two spellings of one letter are one id for Swift and two for the computer. The first is a no here, so a yes to the
    /// second would have gone out without its signature.
    @Test func idsAreComparedByteByByte() async throws {
        let phone = try await ready()
        var card = try S.changing(S.card("option"), option: "always_exact") { $0["id"] = "e\u{301}" }
        var options = try #require(card["options"] as? [S.Object])
        let no = try #require(options.firstIndex { $0["effect"] as? String == "decline" })
        options[no]["id"] = "\u{e9}"
        options.insert(options.remove(at: no), at: 0)
        card["options"] = options
        let record = try await phone.show(card)
        #expect(record.option(id: "e\u{301}")?.carriesPermission == true && record.option(id: "\u{e9}")?.effect.isDecline == true)
        let carrying = try #require(record.options.firstIndex { $0.carriesPermission })
        let choice = try toSign(record, option: carrying)
        await phone.store.approveChoice(ChoicePress(choice) { true }, on: record)
        #expect(await phone.answers().isEmpty)
    }

    /// A no with a permission behind it isn't a no.
    @Test func aDeclineCarriesNoPermission() async throws {
        let phone = try await ready()
        let record = try await phone.show(S.changing(S.card("option"), option: "always_exact") { $0["effect"] = "decline" })
        #expect(ChoiceToSign.read(record.options[1], on: record, picks: nil, picked: nil) == .unreadable)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        #expect(try !page.isEnabled(Self.label))
        for _ in 0..<2 { await phone.store.tap(record.options[1], on: record) }
        #expect(await phone.answers().isEmpty)
    }

    /// The other kinds have ways of their own to say yes, which look for no permission behind an option.
    @Test(arguments: ["recovery_passkey_phone", "manifest_binding", "flow_install", "plugin_access", "something_new"])
    func onlyAnOrdinaryCardHasPermissionsBehindItsChoices(_ kind: String) throws {
        var card = try S.card("option")
        #expect(try !ElicitationRecord(wire: card).inputsUnreadable)
        card["kind"] = kind
        #expect(try ElicitationRecord(wire: card).inputsUnreadable)
    }

    /// What the computer says and this phone can't show, nobody can say yes to.
    @Test func aCardWithABrokenPartCanOnlyBeDeclined() async throws {
        let broken: [(String, Any)] = [
            ("facts", [["label": "Amount", "value": 100]]), ("facts", ["Amount"]), ("facts", "Amount"),
            ("preview", ["label": "Mail"]), ("dryRunText", ["would": ["Send"]]), ("explanation", "Because"), ("changes", ["text": 1]),
        ]
        for (part, value) in broken {
            var card = try S.card("option")
            card[part] = value
            #expect(try ElicitationRecord(wire: card).inputsUnreadable, "\(part) \(value)")
        }
        for (part, value) in [("facts", [["label": "Amount", "value": ""]]), ("facts", NSNull()), ("facts", []), ("preview", NSNull()),
                              ("something_new", ["value": 1])] as [(String, Any)] {
            var card = try S.card("option")
            card[part] = value
            #expect(try !ElicitationRecord(wire: card).inputsUnreadable, "\(part) \(value)")
        }
        let phone = try await ready()
        var card = try S.card("option")
        card["facts"] = [["label": "Amount", "value": 100]]
        let page = try await ChoicePage(phone, phone.show(card))
        defer { page.close() }
        #expect(!page.buttons.contains { $0.accessibilityLabel?.hasPrefix(Self.label) == true && $0.isEnabled })
    }

    // MARK: Typed text

    /// Face ID covers the app, and iOS then empties the field. What was typed at the press is sealed before that.
    @Test func typedTextIsTheOneOfThePress() async throws {
        let phone = try await ready()
        var card = try S.card("option")
        card["inputs"] = [try SealedTextSamples.input()]
        let record = try await phone.show(card, reads: 4)
        var sealed: [String] = []
        let text = SealedTextEntry(seal: { _, text, _, _ in
            sealed.append(text)
            return SealedTextAnswer(id: "field", enc: "enc", ciphertext: "text \(sealed.count)")
        })
        text.text = "first"
        phone.approvalMaker.onSignature = { Task { @MainActor in text.text = "typed later" } }
        await phone.client.script(.consentAnswer, .refusal("something_went_wrong"))
        await phone.store.approveChoice(ChoicePress(try toSign(record)) { true }, on: record, sealedText: text)
        #expect(sealed == ["first"])
        #expect(phone.approvalMaker.signatures == 1)

        // Another text is another yes, and asks the person again.
        phone.approvalMaker.onSignature = nil
        text.text = "second"
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "always_exact")))
        await phone.store.approveChoice(ChoicePress(try toSign(record)) { true }, on: record, sealedText: text)
        #expect(sealed == ["first", "second"])
        #expect(phone.approvalMaker.signatures == 2)
    }

    /// The computer names the deadlines, and an absurd one ends nothing but the card.
    @Test func absurdTimesAreHarmless() async throws {
        let phone = try await ready()
        for time in [Int64.min, -1, .max] {
            var card = try S.card("option")
            card["inputs"] = [try SealedTextSamples.input()]
            for name in ["expiresAtMs", "createdAtMs", "blockUntilMs"] { card[name] = time }
            let record = try await phone.show(card, reads: 0)
            #expect(record.expiresAtMs == (time < 0 ? 0 : 253_402_300_799_999))
            let page = try ChoicePage(phone, record)
            #expect(!page.texts.isEmpty)
            page.close()
        }
    }

    /// The pictures for the review. They're written only with `TEST_RUNNER_MOCK_RENDER_DIR`.
    @Test(arguments: ["tap", "first-tap", "check", "nine-closed", "nine-open", "ticks", "ticks-nine", "ticks-failed", "no-key", "folder"])
    func pictures(_ state: String) async throws {
        for (look, style, size) in [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                                    ("largest", .light, .accessibilityExtraExtraExtraLarge)] {
            let phone = ChoicePhone()
            if state != "no-key" { try await phone.register() }
            if state == "tap" { try await phone.registerTapKey() }
            let card = switch state {
            case "tap", "first-tap": try S.option(signing: "tap")
            case "nine-closed", "nine-open": try S.option(rows: 9)
            case "ticks", "ticks-failed": try S.card("section")
            case "ticks-nine": try S.card("nine_sections")
            case "folder": try S.folder(S.longFolder)
            default: try S.card("option")
            }
            let record = try await phone.show(card)
            // Over 8,192 pixels, 2,730 points, a picture comes out black.
            let page = try ChoicePage(phone, record, height: look == "largest" ? 2_700 : state == "ticks-nine" ? 2_000 : 1_000, style: style, size: size)
            defer { page.close() }
            if state == "nine-open" { try page.press("Show all 9") }
            if state.hasPrefix("ticks") {
                if state != "ticks-failed" {
                    await phone.client.script(.consentPickedGrants, try S.reply(S.step(state == "ticks" ? "section" : "nine_sections", "picked_grants")))
                }
                page.tick("Cedar")
                if state != "ticks-nine" { page.tick("Marble") }
                #expect(await eventually { !page.sentences.isEmpty || page.texts.contains(ChoiceBlocker.ticksFailedLine) })
            }
            if state == "first-tap" { #expect(await eventually { page.texts.contains(ChoiceKey.tapFromThenOn) }) }
            try await page.draw("choice-\(state)-\(look)")
        }
    }
}

@MainActor private final class Front {
    var isIn = true
}

/// Pauses that end when the test says so, or when their task is cancelled.
private actor Pauses {
    private(set) var asked: [Duration] = []
    private var isOver = false

    func wait(_ pause: Duration) async throws {
        asked.append(pause)
        while !isOver { try await Task.sleep(for: .milliseconds(2)) }
    }

    func end() { isOver = true }
}
