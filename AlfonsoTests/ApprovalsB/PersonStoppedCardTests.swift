import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What Approvals recorded for a card that was open when the person stopped its Fonso.
@MainActor @Suite(.serialized)
struct PersonStoppedCardTests {
    private static let samples = ServedSampleFolder(name: "consent-person-stopped-v1-pretag",
                                                    manifest: "dfe0557126ec5df179cfaa0cdcfc72b77074f45bd678f3052bf347ababc8f6a0")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    @Test(arguments: ["ordinary_card", "ordinary_card_after_detach", "file_question", "command_outside_the_sandbox"])
    func theCardSaysThatThePersonStoppedItAndOffersNothing(_ name: String) throws {
        let card = try ServedSampleFolder.card(get: Self.samples.object("cases", [name, "phone_get", "reply"]))
        #expect(!card.isPending)
        let phone = try ApprovalPageTestsHelpers.Phone(card, computer: "studio")
        guard case let .settled(settled)? = phone.page?.state, case .personStopped = settled.how else {
            Issue.record("\(name) didn't end as stopped by the person")
            return
        }
        let view = try #require(phone.view)
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        let texts = UIKitComparison.visibleTexts(in: view)
        #expect(texts.contains { $0.hasPrefix("You stopped this") }, "\(texts)")
        #expect(!texts.contains("Run once") && !texts.contains("Allow once"))
    }
}
