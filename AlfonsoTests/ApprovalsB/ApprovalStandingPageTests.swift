import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ApprovalStandingPageTests {
    @Test func settingsWaitingKeepsBothButtonsAndNotListedKeepsOnlyCloseAndTheLink() async throws {
        let phone = try SignedApprovalTestPage.phone(ConfigConsentSamples.typedCard { $0["expiresAtMs"] = nil })
        phone.advance(1_000)
        let reading = try ApprovalStanding()
        let session = try ApprovalStandingSamples.session()
        #expect(phone.needsStanding == "studio")
        #expect(phone.page?.signed?.yes != nil)
        try await SignedApprovalTestPage.host(phone, size: .init(width: 402, height: 1700)) { window in
            let before = SignedApprovalTestPage.buttons(in: phone.view).filter(\.isEnabled).compactMap(\.accessibilityLabel)
            let waiting = try standing("waits", through: reading, session: session)
            #expect(waiting == .waits)
            phone.tell(.standing(computer: "studio", standing: waiting))
            window.layoutIfNeeded()
            let waitingNote = try #require(phone.words?.keyNote?.note.title)
            #expect(UIKitComparison.visibleTexts(in: phone.view).contains(phone.view.plain(waitingNote)))
            #expect(phone.page?.signed?.yes != nil)
            #expect(SignedApprovalTestPage.buttons(in: phone.view).filter(\.isEnabled).compactMap(\.accessibilityLabel) == before)

            phone.tell(.standing(computer: "studio", standing: try standing("not_listed", through: reading, session: session)))
            window.layoutIfNeeded()
            guard case .open(without: .keyNotListed)? = phone.page?.state else {
                Issue.record("The settings card still offered an answer")
                return
            }
            let blocked = try #require(phone.words?.keyNote)
            let link = try #require(blocked.openComputer)
            let buttons = SignedApprovalTestPage.buttons(in: phone.view).filter(\.isEnabled).compactMap(\.accessibilityLabel)
            #expect(buttons.contains("Close"))
            #expect(buttons.contains(phone.view.plain(link)))
            #expect(!buttons.contains { before.contains($0) && ($0.contains("Approve") || $0 == "Don’t use the new settings") })
            #expect(phone.page?.options.isEmpty == true)
            #expect(phone.page?.signed?.yes == nil)
        }
    }

    @Test func anOlderComputerKeepsTheSettingsPageAsItWas() throws {
        let phone = try SignedApprovalTestPage.phone(ConfigConsentSamples.typedCard { $0["expiresAtMs"] = nil })
        let reading = try ApprovalStanding()
        let options = phone.page?.options.map(\.id)
        #expect(try reading.handle(.session(session: ApprovalStandingSamples.session(offersStanding: false))).isEmpty)
        #expect(try reading.handle(.front(front: .settings(card: phone.id))).isEmpty)
        phone.tell(.standing(computer: "studio", standing: reading.view.standing))
        #expect(phone.words?.keyNote == nil)
        #expect(phone.page?.options.map(\.id) == options)
        #expect(phone.page?.signed?.yes != nil)
    }

    @Test func aVaultCardAndAPluginsPermissionDoNotNeedStandingOrShowIt() throws {
        let plugin = try #require(try RecordedApprovalCards.cards(in: "grant-card-batch-v2/plugins.json", isSigned: true).first)
        let vault = ConsentFixture.data(try SecretUseSamples.singleObject())
        for data in [vault, plugin.data] {
            let phone = try ApprovalSignedPageTestsHelpers.open(data)
            #expect(phone.page?.signed != nil)
            #expect(phone.needsStanding == nil)
            phone.tell(.standing(computer: "studio", standing: .notListed))
            #expect(phone.needsStanding == nil)
            #expect(phone.page?.keyNote == nil)
            #expect(phone.words?.keyNote == nil)
        }
    }

    @Test func theTurkishSettingsNoteFitsAtTheLargestTextSize() async throws {
        let wire = try ConfigConsentSamples.typedCard { $0["expiresAtMs"] = nil }
        let phone = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire), languages: ["tr"])
        let reading = try ApprovalStanding()
        phone.tell(.standing(computer: "studio", standing: try standing("not_listed", through: reading, session: ApprovalStandingSamples.session())))
        let note = try #require(phone.words?.keyNote)
        #expect(note.note.title.language == "tr")
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        let height = phone.view.sizeThatFitsWidth(402, category: category) + 60
        try await SignedApprovalTestPage.host(phone, size: .init(width: 402, height: height), category: category) { window in
            let view = try #require(descendant(phone.view, id: "approval.key-standing"))
            #expect(UIKitComparison.visibleTexts(in: view).contains(phone.view.plain(note.note.title)))
            let words = [note.note.title, note.note.line, note.openComputer].compactMap { $0 }.map(phone.view.plain)
            #expect(!UIKitComparison.truncations(in: window).contains { words.contains($0.text) })
        }
    }

    private func standing(_ name: String, through rules: ApprovalStanding, session: ApprovalStanding.Session) throws -> ApprovalStanding.Standing {
        _ = try rules.handle(.front(front: nil))
        _ = try rules.handle(.session(session: session))
        let action = try #require(rules.handle(.front(front: .settings(card: "settings"))).first)
        guard case let .read(number, _) = action else { throw CocoaError(.coderInvalidValue) }
        _ = try rules.handle(.answered(number: number, reply: ApprovalStandingSamples.reply(name)))
        return rules.view.standing
    }

    private func descendant(_ view: UIView, id: String) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        return view.subviews.lazy.compactMap { descendant($0, id: id) }.first
    }
}
