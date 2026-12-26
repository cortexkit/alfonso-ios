import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Every case that Approvals has recorded of ordinary cards with permissions to sign, through the app's own page and store.
@MainActor @Suite(.serialized)
struct ChoicePermissionRecordingTests: AsyncPredicateTestWaits {
    private typealias S = ChoiceSamples
    private static let label = "Always allow emails to anna@example.com"

    /// An answer without what can't be equal: the features, the signature's own numbers, and the order of ticks.
    private func comparable(_ params: S.Object) -> S.Object {
        var params = params
        params["clientFeatures"] = nil
        if var list = params["grantSignatures"] as? [S.Object] {
            for index in list.indices { list[index]["signature_b64url"] = nil }
            params["grantSignatures"] = list
        }
        if var list = params["grantListSignature"] as? S.Object {
            list["signature_b64url"] = nil
            params["grantListSignature"] = list
        }
        if let ticks = params["selections"] as? [String: [String]] { params["selections"] = ticks.mapValues { $0.sorted() } }
        return params
    }

    private func signature(_ params: S.Object) throws -> Data {
        let one = (params["grantSignatures"] as? [S.Object])?.first ?? params["grantListSignature"] as? S.Object
        let text = try #require(one?["signature_b64url"] as? String)
        return try #require(Base64URL.decode(text))
    }

    /// The recorded reply with the ticks in the order in which this phone sends them, as the computer gives them back.
    private func reply(_ step: S.Object, like record: ElicitationRecord) throws -> ConfigConsentClient.Reply {
        var result = try S.result(step)
        guard var card = result["elicitation"] as? S.Object, let ticks = card["selections"] as? [String: [String]] else { return try S.reply(step) }
        card["selections"] = Dictionary(uniqueKeysWithValues: ticks.map { key, ids in
            (key, record.cardPicks?.sections.first { $0.key == key }?.options.map(\.id).filter(ids.contains) ?? ids)
        })
        result["elicitation"] = card
        return try S.framed(result)
    }

    @Test(arguments: ["option", "option_that_replaces", "option_with_check", "option_with_two_rows", "filed_again", "section", "nine_sections"])
    func aSignedYesIsTheRecordedOne(_ name: String) async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let answer = try S.step(name, "answer")
        let recorded = try S.params(answer)
        let record = try await phone.show(S.card(name))
        #expect(record.hasSignedChoices && record.isPending)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentAnswer, try reply(answer, like: record))

        let selections = recorded["selections"] as? [String: [String]]
        let choice = try #require(record.options.first { $0.id == recorded["choiceId"] as? String })
        if let selections {
            await phone.client.script(.consentPickedGrants, try S.reply(S.step(name, "picked_grants")))
            for id in Set(selections.values.joined()) { page.tick(id.capitalized) }
            #expect(try !page.isEnabled(choice.label), "the rows aren't there yet")
            #expect(await eventually { page.texts.contains("On Studio and Laptop") })
            let asked = try #require(await phone.client.calls(.consentPickedGrants).first)
            #expect(sameJSON(comparable(asked), try comparable(S.params(S.step(name, "picked_grants")))), "\(name)")
            #expect((asked["clientFeatures"] as? [String])?.contains("option-grant") == true)
        }
        if name == "nine_sections" {
            #expect(page.sentences.count == 6)
            #expect(try !page.isEnabled(choice.label))
            try page.press("Show all 9")
            #expect(page.sentences.count == 9)
        }
        #expect(try page.press(choice.label), "\(name)")
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })

        let sent = await phone.answers()
        try #require(sent.count == 1)
        #expect(sameJSON(comparable(sent[0]), comparable(recorded)), "\(name): \(sent[0])")
        #expect((sent[0]["clientFeatures"] as? [String])?.contains("option-grant") == true)
        // The same text as the recorded device has signed, with the same key.
        let signed = try S.step(name, "signed")
        let text = try #require((signed["text_b64url"] as? String).flatMap(Base64URL.decode))
        #expect(signed["public_key_b64url"] as? String == Base64URL.encode(SignedPhone.publicKey))
        #expect(try SecretSignature.isValid(signature(sent[0]), for: text, publicKey: SignedPhone.publicKey), "\(name)")
        // Asked once, with the words of the button, also where the card itself wants a check.
        #expect(phone.approvalMaker.ownerChecks.asked == 1 && phone.approvalMaker.signingReason == choice.label)
        #expect(await phone.owner.attempts == 0)
        if choice.label.hasPrefix("Always allow ") {
            let outcome = "Always allowed: " + choice.label.dropFirst("Always allow ".count)
            #expect(await eventually { page.texts.contains(outcome) }, "\(page.texts)")
        }
    }

    @Test func theWordsAreThoseOfWhatIsSigned() async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let page = try await ChoicePage(phone, phone.show(S.card("option_with_two_rows")))
        defer { page.close() }
        #expect(page.sentences == ["Cedar may send an email with example.com.", "Cedar may send an email with example.org."])
        #expect(page.texts.contains("On Studio and Laptop"))
        let spoken = try #require(page.button("Always allow on example.com and example.org").accessibilityLabel)
        #expect(spoken.contains("Cedar may send an email with example.org.") && spoken.contains("On Studio and Laptop"))
    }

    /// An app that can't sign gets the choice for that computer alone, and answers it as it always has.
    @Test func withoutTheFeatureItIsALocalChoice() async throws {
        for (name, step) in [("option", "old_reader_get"), ("section", "old_reader_get"), ("nine_sections", "old_reader_get")] {
            #expect(try !ElicitationRecord(wire: S.result(S.step(name, step))).hasSignedChoices, "\(name)")
        }
        let phone = ChoicePhone()
        let answer = try S.step("option_as_local_choice", "answer")
        let record = try await phone.show(S.card("option_as_local_choice"))
        #expect(record.options[1].label == "\(Self.label) on this computer" && !record.hasSignedChoices)
        await phone.client.script(.consentAnswer, try S.reply(answer))
        for _ in 0..<2 { await phone.store.tap(record.options[1], on: record) }
        let sent = await phone.answers()
        try #require(sent.count == 1)
        #expect(try sameJSON(comparable(sent[0]), comparable(S.params(answer))))
        #expect(ElicitationCardPresentation.outcomeLine(try #require(phone.store.record(id: record.id)), local: .answeredHere)
            == "You chose: \(Self.label) on this computer")
    }

    @Test func aNoNeedsNoKey() async throws {
        let phone = ChoicePhone()
        let answer = try S.step("option_declined", "answer")
        let record = try await phone.show(S.card("option_declined"))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentAnswer, try S.reply(answer))
        #expect(try page.press("Don't send"))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        #expect(try await sameJSON(comparable(#require(phone.answers().first)), comparable(S.params(answer))))
        #expect(phone.approvalMaker.signatures == 0)
    }

    @Test func nobodyTickedIsThePlainYes() async throws {
        let phone = ChoicePhone()
        let answer = try S.step("section_nobody", "answer")
        let record = try await phone.show(S.card("section_nobody"))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        #expect(!page.texts.contains("WHAT YOU ALLOW"))
        await phone.client.script(.consentAnswer, try S.reply(answer))
        #expect(try page.press("Install"))
        #expect(await eventually { page.isArmed("Install") })
        #expect(try page.press("Install"))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        let sent = await phone.answers()
        #expect(try sent.count == 1 && sameJSON(comparable(sent[0]), comparable(S.params(answer))))
        #expect(await phone.client.calls(.consentPickedGrants).isEmpty)
        #expect(phone.approvalMaker.signatures == 0)
    }

    /// The computer that asks can say that nothing stands behind a tick. Then the yes is the plain one, too.
    @Test func ticksWithoutAPermissionAreThePlainYes() async throws {
        let phone = ChoicePhone()
        let card = try S.card("section")
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try S.reply(S.step("section_nobody", "picked_grants")))
        page.tick("Birch")
        #expect(await eventually { (try? page.isEnabled("Install")) == true })
        await phone.client.script(.consentAnswer, try S.framed(S.receipt(card, choice: "install", selections: ["gmail": ["birch"]])))
        try page.press("Install")
        #expect(await eventually { page.isArmed("Install") })
        try page.press("Install")
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        let sent = try #require(await phone.answers().first)
        #expect(sent["grantSignatures"] == nil && sent["grantListSignature"] == nil)
    }

    // MARK: Answers that the computer doesn't take, or takes twice

    private func approve(_ phone: ChoicePhone, _ record: ElicitationRecord) async throws {
        guard case let .signs(choice) = ChoiceToSign.read(record.options[1], on: record, picks: nil, picked: nil) else {
            Issue.record("nothing to sign")
            return
        }
        await phone.store.approveChoice(ChoicePress(choice) { true }, on: record)
    }

    /// While the computer can't check the signature, the same one goes out again with the next press, and nobody is asked twice.
    /// The computer then says `alreadyAnswered`, which means that this very answer counts.
    @Test func theSameAnswerGoesOutAgainWithoutAnotherCheck() async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let record = try await phone.show(S.card("option_with_check"), reads: 4)
        await phone.client.script(.consentAnswer, try S.reply(S.step("option_with_check", "answer_without_key_book")))
        try await approve(phone, record)
        #expect(phone.store.failure?.cardKey == record.id && phone.store.canAnswer(record))
        await phone.client.script(.consentAnswer, try S.reply(S.step("option", "same_answer_again")))
        try await approve(phone, record)
        #expect(phone.store.localState(id: record.id) == .answeredHere)
        let sent = await phone.answers()
        try #require(sent.count == 2)
        #expect(sameJSON(sent[0], sent[1]))
        #expect(phone.approvalMaker.signatures == 1 && phone.approvalMaker.ownerChecks.asked == 1)
    }

    /// The connection was lost after the answer had left. The card still waits, so the next press sends the same bytes.
    @Test func aLostAnswerIsSettledByTheSameOne() async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let record = try await phone.show(S.card("option"), reads: 8)
        await phone.client.script(.consentAnswer, .lost)
        try await approve(phone, record)
        try #require(phone.store.canAnswer(record))
        await phone.client.script(.consentAnswer, try S.reply(S.step("option", "same_answer_again")))
        try await approve(phone, record)
        #expect(phone.store.localState(id: record.id) == .answeredHere)
        let sent = await phone.answers()
        #expect(sent.count == 2 && sameJSON(sent[0], sent[1]))
        #expect(phone.approvalMaker.ownerChecks.asked == 1)
    }

    @Test func aSignatureThatTheComputerRefusesIsNotUsedAgain() async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let record = try await phone.show(S.card("option_with_check"), reads: 6)
        await phone.client.script(.consentAnswer, try S.reply(S.step("option_with_check", "answer_with_wrong_signature")))
        try await approve(phone, record)
        #expect(phone.store.failure?.text == ElicitationFailure.presenceRequiredLine)
        await phone.client.script(.consentAnswer, try S.reply(S.step("option_with_check", "answer")))
        try await approve(phone, record)
        #expect(phone.store.localState(id: record.id) == .answeredHere)
        #expect(phone.approvalMaker.ownerChecks.asked == 2)
    }

    @Test func anotherDevicesSignatureStands() async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let record = try await phone.show(S.card("option"))
        await phone.client.script(.consentAnswer, try S.reply(S.step("option", "other_signature_conflict")))
        try await approve(phone, record)
        #expect(phone.store.localState(id: record.id) == .alreadySettled)
    }

    @Test(arguments: ["answer_without_signature_refused", "old_reader_signature_refused", "signature_for_another_choice_refused"])
    func aRefusedAnswerLeavesTheCardOpen(_ step: String) async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let record = try await phone.show(S.card("option"), reads: 6)
        await phone.client.script(.consentAnswer, try S.reply(S.step("option", step)))
        try await approve(phone, record)
        #expect(phone.store.canAnswer(record) && phone.store.localState(id: record.id) == .none)
        #expect(phone.store.failure != nil)
    }

    @Test(arguments: ["picked_grants_with_old_digest", "picked_grants_with_unknown_option", "picked_grants_without_feature",
                      "changed_tick_with_old_signature"])
    func aRefusedQuestionAllowsNothing(_ step: String) async throws {
        let phone = ChoicePhone()
        try await phone.register()
        let record = try await phone.show(S.card("section"))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try S.reply(S.step("section_refusals", step)))
        page.tick("Cedar")
        // The recorded refusals bring another card back in its place, which starts over.
        #expect(await eventually {
            page.texts.contains(ChoiceBlocker.ticksFailedLine) || phone.store.record(id: record.id)?.hasSameTerms(as: record) == false
        })
        #expect((try? page.isEnabled("Install")) != true)
        #expect(await phone.answers().isEmpty)
    }

    @Test func theFeatureIsDeclaredOnlyWhereThePhoneCanSign() {
        #expect(CingulateClientFeatures.device.contains("option-grant"))
        #expect(CingulateClientFeatures.declared.contains("option-grant") == ConfigConsentBuild.canSign)
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains("option-grant"))
        #endif
    }
}
