import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct MessageAgeTests {
    @Test func theAgeGoesOutWithTheMessage() async throws {
        let rig = SendingRig()
        let enqueue = "session.enqueue_user_message"
        rig.studio.answers(enqueue, .notRun("fed_target_unavailable"), .body(#"{"ok":true}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Hello")
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 && rig.clock.isWaitedFor(within: 5_000) })
        #expect(rig.studio.asked(enqueue).first?["ageMs"] as? Int == 0)

        rig.clock.turn(by: 5_000)
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 2 })
        #expect(rig.studio.asked(enqueue).last?["ageMs"] as? Int == 5_000)
    }
}
