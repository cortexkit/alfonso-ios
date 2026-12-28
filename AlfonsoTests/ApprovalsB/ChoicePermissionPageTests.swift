import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// UIKit's presentation of the permission that the shared rules read from a card.
@MainActor @Suite(.serialized)
struct ChoicePermissionPageTests {
    private typealias S = ChoiceSamples

    private func phone(_ card: S.Object, known: [String: String] = ["agent-cedar": "Cedar"]) throws -> ApprovalPageTestsHelpers.Phone {
        let phone = try ApprovalPageTestsHelpers.Phone(ConsentFixture.data(card), at: 10_000, fonsos: known,
                                               directory: ChoicePhone.directory(known))
        let about = try #require(phone.signsFor)
        phone.tell(.signing(.init(about: about, here: .ready(signer: .init(key: SignedPhone.publicKey, pairing: nil, session: nil)),
                                 clock: 10_000, second: .not)))
        return phone
    }

    @Test func aPermissionWithAnEndSaysSo() throws {
        let phone = try phone(S.option(endsAtMs: 86_400_000))
        #expect(labels(in: phone.view).contains { $0.text?.hasPrefix("Permission expires ") == true })
    }

    @Test func aPermissionWithoutAnEndSaysSo() throws {
        let phone = try phone(S.changing(S.card("option"), option: "always_exact") { $0["label"] = "Allow for one hour" })
        #expect(labels(in: phone.view).contains { $0.text == "Until you revoke it" })
        let choices = views(AskPageButton.self, in: phone.view)
        // The words on a button come from what is signed, so the computer's own label can't say an end that isn't there.
        #expect(choices.contains { $0.accessibilityLabel?.contains("Until you revoke it") == true })
        #expect(!choices.contains { $0.accessibilityLabel?.contains("Allow for one hour") == true })
    }

    @Test func earlierPermissionsThatEndAreNamed() throws {
        let replacement = try phone(S.card("option_that_replaces"))
        #expect(labels(in: replacement.view).contains { $0.text == "Replaces an earlier permission" })
        let independent = try phone(S.card("option"))
        #expect(!labels(in: independent.view).contains { $0.text?.hasPrefix("Replaces ") == true })
    }

    @Test(arguments: [
        (["agent-cedar": "Cedar", "agent-marble": "Marble"], "Cedar"),
        (["agent-marble": "Marble"], "Cedar ‹agent-cedar›"),
        (["agent-marble": "Cedar"], "Cedar ‹agent-cedar›"),
        (["agent-cedar": "Maple", "agent-marble": "Cedar"], "Maple"),
        (["agent-cedar": "Cedar", "agent-marble": "Cedar"], "Cedar ‹agent-cedar›"),
    ] as [([String: String], String)])
    func aFonsoIsNamedAsThisPhoneKnowsIt(_ known: [String: String], _ name: String) throws {
        let phone = try phone(S.card("option"), known: known)
        let words = labels(in: phone.view).compactMap { $0.accessibilityLabel ?? $0.text }
        // The id stands in the sentence itself wherever the name alone could mean another one.
        #expect(words.filter { $0.contains(" may send an email with Gmail.") } == ["\(name) may send an email with Gmail."])
        #expect(words.filter { $0.contains("‹agent-") }.count == (name.contains("‹") ? 1 : 0))
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aFolderHasItsWholePath(size: UIContentSizeCategory) async throws {
        let phone = try phone(S.folder(S.longFolder))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.traitOverrides.preferredContentSizeCategory = size
        defer { window.isHidden = true; prior?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        window.layoutIfNeeded()
        let sentence = "Everybody in My notes ‹\(S.longFolder)› may send an email with Gmail."
        let withPath = labels(in: phone.view).filter { $0.accessibilityLabel?.contains(S.longFolder) == true }
        #expect(withPath.map(\.accessibilityLabel) == [sentence])
        let label = try #require(withPath.first)
        #expect(label.text?.contains("‹" + VisibleCodes.breakingAtSlashes(S.longFolder) + "›") == true)
        let fits = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        #expect(label.numberOfLines == 0 && label.bounds.height >= fits.height - 1)
    }

    @Test func absurdTimesAreHarmless() throws {
        for time in [Int64.min, -1, .max] {
            var card = try S.card("option")
            card["inputs"] = [try SealedTextSamples.input()]
            for name in ["expiresAtMs", "createdAtMs", "blockUntilMs"] { card[name] = time }
            let record = try ElicitationRecord(wire: card)
            #expect(record.expiresAtMs == (time < 0 ? 0 : 253_402_300_799_999))
            let phone = try ApprovalPageTestsHelpers.Phone(record, at: 10_000)
            #expect(!labels(in: phone.view).isEmpty)
        }
    }

    @Test func canonicallyEquivalentIDsCannotSendAnUnsignedYes() throws {
        var card = try S.changing(S.card("option"), option: "always_exact") { $0["id"] = "e\u{301}" }
        var options = try #require(card["options"] as? [S.Object])
        let decline = try #require(options.firstIndex { $0["effect"] as? String == "decline" })
        options[decline]["id"] = "\u{e9}"
        options.insert(options.remove(at: decline), at: 0)
        card["options"] = options
        let phone = try phone(card)
        phone.advance(1_000)
        try phone.tap("e\u{301}")
        #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
    }

    @Test func aSealedFieldBesideALastingPermissionOffersNoYes() throws {
        var card = try S.card("option")
        card["inputs"] = [try SealedTextSamples.input()]
        let phone = try ApprovalPageTestsHelpers.Phone(ConsentFixture.data(card), at: 10_000)
        let page = try #require(phone.page)
        #expect(page.what?.field == nil)
        #expect(!page.options.contains { $0.allows })
        phone.tell(.send(.init(version: page.version, choices: page.choices, option: "always_exact")))
        #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
    }

    private func labels(in root: UIView) -> [UILabel] { views(UILabel.self, in: root) }

    private func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        guard !root.isHidden else { return [] }
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }
}
