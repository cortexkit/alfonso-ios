import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Approvals' recordings of a phone whose second key signs after a tap, without "Verify it's you", through the app's own page
/// and store. The phone's second key here is another one than the recorded phone's.
@MainActor @Suite(.serialized)
struct ChoiceTapRecordingTests: AsyncPredicateTestWaits {
    private typealias S = ChoiceSamples
    private static let label = "Always allow emails to anna@example.com"
    private static let samples = ServedSampleFolder(name: "option-grant-v1",
                                                    manifest: "d9f99f20042f5a8a87eb09051120bac402042df5fdb1963f3955c73aa5ae155f")

    private func step(_ name: String, _ step: String) throws -> S.Object { try Self.samples.object("tap", [name, step]) }

    private func ready() async throws -> ChoicePhone {
        let phone = ChoicePhone()
        try await phone.register()
        try await phone.registerTapKey()
        return phone
    }

    /// An answer without what differs between two phones: the app's features, its key and the signature.
    private func comparable(_ params: S.Object) -> S.Object {
        var params = params
        params["clientFeatures"] = nil
        params["grantSignatures"] = (params["grantSignatures"] as? [S.Object])?.map { one in
            one.filter { !["signature_b64url", "signer"].contains($0.key) }
        }
        params["grantListSignature"] = (params["grantListSignature"] as? S.Object)?.filter { $0.key == "digests" }
        return params
    }

    private func proof(_ params: S.Object) throws -> (signature: Data, signer: String) {
        let one = try #require((params["grantSignatures"] as? [S.Object])?.first ?? params["grantListSignature"] as? S.Object)
        return (try #require((one["signature_b64url"] as? String).flatMap(Base64URL.decode)), try #require(one["signer"] as? String))
    }

    /// The answer is the recorded one and signs the recorded text, with this phone's second key or with its approval key.
    private func expect(_ sent: S.Object, is name: String, tap: Bool) throws {
        #expect(try sameJSON(comparable(sent), comparable(S.params(step(name, "answer")))), "\(name): \(sent)")
        var text = try #require((step(name, tap ? "signed_with_tap" : "signed_with_check")["text_b64url"] as? String).flatMap(Base64URL.decode))
        if tap {
            // The text names the key that signs it.
            let recorded = try #require((BatchFixtures.object(text)["signer"] as? S.Object)?["fingerprint"] as? String)
            text = Data(String(decoding: text, as: UTF8.self).replacingOccurrences(of: recorded, with: TapKeySamples.fingerprint).utf8)
        }
        let key = tap ? try #require(Base64URL.decode(TapKeySamples.publicKey)) : SignedPhone.publicKey
        let (signature, signer) = try proof(sent)
        #expect(signer == (tap ? TapKeySamples.fingerprint : SignedPhone.fingerprint), "\(name)")
        #expect(SecretSignature.isValid(signature, for: text, publicKey: key), "\(name)")
    }

    @Test func theRecordingsAreTheSharedOnes() throws { try Self.samples.checkManifest() }

    @Test func aTapIsEnoughForOneEverydayPermission() async throws {
        let phone = try await ready()
        let asked = phone.approvalMaker.ownerChecks.asked
        let card = try #require((S.result(step("option", "list"))["records"] as? [S.Object])?.first)
        let record = try await phone.show(card)
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentAnswer, try S.reply(step("option", "answer")))
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        let sent = await phone.answers()
        try #require(sent.count == 1)
        try expect(sent[0], is: "option", tap: true)
        #expect(phone.approvalMaker.ownerChecks.asked == asked)
    }

    /// The setting became stricter while the card was open. The tap is refused, nothing is signed again by itself, and the
    /// next press asks with "Verify it's you".
    @Test func afterAStricterSettingTheNextPressAsks() async throws {
        let name = "option_after_stricter_setting"
        let phone = try await ready()
        let asked = phone.approvalMaker.ownerChecks.asked
        func card(_ list: String) throws -> S.Object { try #require((S.result(step(name, list))["records"] as? [S.Object])?.first) }
        let record = try await phone.show(card("list"))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentAnswer, try S.reply(step(name, "answer_with_tap_refused")))
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.failure != nil })
        #expect(phone.store.failure?.text == ElicitationFailure.nowNeedsConfirmationLine)
        #expect(phone.approvalMaker.ownerChecks.asked == asked)
        #expect(phone.store.record(id: record.id)?.isPending == true)

        for _ in 0..<2 { await phone.client.script(.consentGet, try S.framed(card("list_again"))) }
        await phone.client.script(.consentAnswer, try S.reply(step(name, "answer")))
        #expect(await eventually { page.texts.contains(VerificationWords.title) })
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        let sent = await phone.answers()
        try #require(sent.count == 2)
        try expect(sent[1], is: name, tap: false)
        #expect(phone.approvalMaker.ownerChecks.asked == asked + 1)
    }

    /// The card itself wants the check, though the permission alone would be content with a tap.
    @Test func aCardWithACheckOfItsOwnIsNeverSignedByATap() async throws {
        let name = "option_on_card_with_check"
        let phone = try await ready()
        let asked = phone.approvalMaker.ownerChecks.asked
        let record = try await phone.show(S.result(step(name, "get")))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentAnswer, try S.reply(step(name, "answer")))
        #expect(try page.press(Self.label))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        let sent = await phone.answers()
        try #require(sent.count == 1)
        try expect(sent[0], is: name, tap: false)
        #expect(phone.approvalMaker.ownerChecks.asked == asked + 1)
    }

    /// A recorded card as `consent.get` would return it. The recording has the card only inside the reply to an answer, and that
    /// form lacks `signatureList`.
    private func sections(_ name: String) throws -> S.Object {
        let card = try #require(S.result(step(name, "answer_with_tap_refused"))["elicitation"] as? S.Object)
        return card.merging(["signatureList": true]) { $1 }
    }

    @Test func aRefusedAnswerDoesNotMakeTheComputerTooOld() async throws {
        let name = "sections_with_two_everyday"
        let phone = try await ready()
        let record = try await phone.show(sections(name))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try S.reply(step(name, "picked_grants")))
        await phone.client.script(.consentAnswer, try S.reply(step(name, "answer_with_tap_refused")))
        page.tickInEverySection("Cedar")
        #expect(await eventually { (try? page.isEnabled("Install")) == true })
        #expect(try page.press("Install"))
        #expect(await eventually { phone.store.failure != nil })
        #expect(phone.store.record(id: record.id)?.signatureList == true)
    }

    /// Two permissions behind ticks are signed as a list, and a tap never signs a list, whether a tap would be enough
    /// for one of them or for each.
    @Test(arguments: ["sections_with_one_everyday", "sections_with_two_everyday"])
    func aTapNeverSignsTwo(_ name: String) async throws {
        let phone = try await ready()
        let asked = phone.approvalMaker.ownerChecks.asked
        let record = try await phone.show(sections(name))
        let page = try ChoicePage(phone, record)
        defer { page.close() }
        await phone.client.script(.consentPickedGrants, try S.reply(step(name, "picked_grants")))
        await phone.client.script(.consentAnswer, try S.reply(step(name, "answer")))
        page.tickInEverySection("Cedar")
        #expect(await eventually { (try? page.isEnabled("Install")) == true })
        #expect(try page.press("Install"))
        #expect(await eventually { phone.store.localState(id: record.id) == .answeredHere })
        let sent = await phone.answers()
        try #require(sent.count == 1)
        try expect(sent[0], is: name, tap: false)
        #expect(phone.approvalMaker.ownerChecks.asked == asked + 1)
    }
}
