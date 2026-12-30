import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct StuckLocalRecordTests {
    @Test func aReceiptUpdatesTheExistingLocalRow() async throws {
        let rig = SendingRig(), enqueue = "session.enqueue_user_message"
        rig.studio.chat = ChatListComputer([.chat(isWorking: false)])
        rig.studio.answers(enqueue, .held(then: #"{"ok":true}"#))
        rig.studio.comes()
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        defer { screen.window.isHidden = true; screen.window.rootViewController = nil }
        let letter = SendingRig.letter("On its way")
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually {
            rig.studio.asked(enqueue).count == 1 && screen.controller.drawnRows.filter { $0.sentRecord?.id == letter.id }.count == 1
        })
        let local = try #require(screen.controller.drawnRows.first { $0.sentRecord?.id == letter.id })
        rig.studio.letGo()
        try #require(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } })
        #expect(screen.controller.drawnRows.filter { $0.sentRecord?.id == letter.id }.map(\.id) == [local.id])
    }
}
