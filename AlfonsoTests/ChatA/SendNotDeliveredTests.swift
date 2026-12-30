import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum NotDeliveredSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-send-not-delivered-v2")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        return envelope["result"] as? [String: Any] ?? envelope
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct SendNotDeliveredTests: AsyncPredicateTestWaits {
    @Test func producerFilesMatchPinnedManifest() throws {
        let manifest = try NotDeliveredSamples.data("SHA256SUMS")
        #expect(NotDeliveredSamples.digest(manifest) == "58ee727524a05bf7575a2050fa79b2c3ad5df105a2bd708c2ccd763a3b289a7c")
        #expect(NotDeliveredSamples.digest(try NotDeliveredSamples.data("README.md")) == "e115d3085893e66526b4c3f6d362f715729f02678f308d3e63591906c55f4760")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(NotDeliveredSamples.digest(try NotDeliveredSamples.data(String(fields[1]))) == String(fields[0]))
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: NotDeliveredSamples.folder.path))
            == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @MainActor
    @Test func aRecordedNonDeliveryOffersItsCardActionsInBothAppearances() async throws {
        let rig = SendingRig(), enqueue = "session.enqueue_user_message"
        let result = try NotDeliveredSamples.object("01-send-refused.json")
        let reply = try JSONSerialization.data(withJSONObject: result)
        rig.studio.answers(enqueue, .body(String(decoding: reply, as: UTF8.self)))
        rig.studio.chat = ChatListComputer([.chat(isWorking: false)])
        rig.studio.comes()
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        defer { screen.window.isHidden = true; screen.window.rootViewController = nil }
        let chat = screen.controller
        let letter = SendingRig.letter("Are the tests finished?")
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { chat.sentMessages.first?.standing?.trouble?.isStopped == true })
        let row = try #require(chat.sentMessages.first)
        let trouble = try #require(chat.trouble(of: row))
        #expect(!trouble.mayHaveArrived)
        // Until the chat's list shows that the message never arrived, it may still have it.
        #expect(!trouble.offers(.sendAgain) && trouble.offers(.edit) && trouble.offers(.delete))
        #expect(!trouble.offers(.tryNow))
        let actions = chat.cardActions(for: row, trouble)
        #expect(Set(actions.map(\.id)) == ["edit", "delete"])
        for appearance in [UIUserInterfaceStyle.light, .dark] {
            let card = SendProblemCard(trouble: trouble, actions: actions)
            card.overrideUserInterfaceStyle = appearance
            card.frame.size = card.sizeThatFits(CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude))
            card.layoutIfNeeded()
            #expect(card.bounds.width > 0 && card.bounds.width <= 350 && card.bounds.height > 0)
        }
    }

}
