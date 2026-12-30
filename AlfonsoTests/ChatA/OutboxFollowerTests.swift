import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct OutboxFollowerTests {
    private let enqueue = "session.enqueue_user_message"

    @Test func onlyARefusalThatStopsSendingAlertsThePerson() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .refused("invalid_request"), .lost)
        rig.studio.comes()
        var alerts: [StoppedMessageAlerts.Chat] = []
        let follower = OutboxFollower(outbox: rig.driver, store: .scratch()) { alerts.append($0) }
        defer { withExtendedLifetime(follower) {} }
        let stopped = SendingRig.letter("Invalid")
        #expect(await rig.driver.send(stopped, from: .init()) == .done(id: stopped.id))
        try #require(await rig.eventually { rig.driver.message(stopped.id)?.hasStopped == true })
        #expect(alerts.map(\.agentID) == ["mila"])

        let unanswered = SendingRig.letter("Unanswered")
        #expect(await rig.driver.send(unanswered, from: .init()) == .done(id: unanswered.id))
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 2 && rig.clock.isWaitedFor })
        #expect(rig.driver.message(unanswered.id)?.hasStopped == false)
        #expect(alerts.count == 1)
    }

    @Test func anotherDefiniteStopAfterSendAgainAlertsAgain() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .body(#"{"ok":false,"code":"not_delivered","reason":"handover_failed","terminal":true}"#))
        rig.studio.comes()
        var alerts: [StoppedMessageAlerts.Chat] = []
        let follower = OutboxFollower(outbox: rig.driver, store: .scratch()) { alerts.append($0) }
        defer { withExtendedLifetime(follower) {} }
        let letter = SendingRig.letter("Try once more")
        #expect(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { alerts.count == 1 })
        let page = rig.chatOffersAgain(letter.id)
        defer { page.close() }
        try #require(await rig.eventually { page.buttons(of: letter.id).contains { $0.command == .sendAgain } })
        rig.studio.answers("session.retry_unsent", .accepted)
        guard case let .done(newID) = await rig.driver.sendAgain(letter.id) else { Issue.record("the stopped message could not go again"); return }
        #expect(newID != letter.id && alerts.count == 1)
        page.list(SendingRig.refuses([newID]))
        #expect(await rig.eventually { alerts.count == 2 })
        #expect(rig.studio.asked(enqueue).count == 1)
    }
}
