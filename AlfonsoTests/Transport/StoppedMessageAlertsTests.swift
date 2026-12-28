import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The silent alert for a message that stopped for good.
@MainActor
struct StoppedMessageAlertsTests {
    private final class Centre {
        var posted: [UNNotificationRequest] = []
        var removed: [[String]] = []
    }

    private let key = SymmetricKey(data: Data(repeating: 7, count: 32))
    private let mila = StoppedMessageAlerts.Chat(agentID: "agent_mila", session: "ses_1", computer: "studio-key")

    private func alerts(_ centre: Centre) -> StoppedMessageAlerts {
        StoppedMessageAlerts(name: { $0 == "agent_mila" ? "Mila" : nil }, post: { centre.posted.append($0) },
                             remove: { centre.removed.append($0) }, tapKey: { key })
    }

    @Test func theAlertIsSilentAndSaysNothingOfTheWords() throws {
        let centre = Centre()
        alerts(centre).messageStopped(in: mila)
        let content = try #require(centre.posted.first).content
        #expect(content.body == "Your message to Mila couldn't be sent")
        #expect(content.title.isEmpty && content.sound == nil && content.badge == nil)
        #expect(content.interruptionLevel == .passive)
        #expect(content.threadIdentifier == "agent_mila")
        #expect(centre.posted.first?.trigger == nil)
        #expect(StoppedMessageAlerts.sentence(name: nil) == "Your message couldn't be sent")
    }

    @Test func aChatHasOneAlertHoweverManyMessagesStop() {
        let centre = Centre(), alerts = alerts(centre)
        alerts.messageStopped(in: mila)
        alerts.messageStopped(in: .init(agentID: "agent_mila", session: "ses_after_a_move", computer: "home-key"))
        alerts.messageStopped(in: .init(agentID: "agent_juniper", session: "ses_2"))
        #expect(centre.posted.map(\.identifier)
            == ["message-stopped.agent_mila", "message-stopped.agent_mila", "message-stopped.agent_juniper"])
    }

    /// The tap opens the Fonso's chat, on the computer the message was for.
    @Test func aTapOpensTheChatAtItsEnd() throws {
        let centre = Centre()
        alerts(centre).messageStopped(in: mila)
        let request = try #require(centre.posted.first)
        func routing(_ info: [AnyHashable: Any], paired: [String] = ["studio-key"]) -> NotificationTapRouting {
            NotificationTapRouting(identifier: request.identifier, userInfo: info, pairedComputerIDs: paired, tapKey: { key })
        }
        #expect(routing(request.content.userInfo).agentMessageRoute
            == AgentMessageRoute(agentID: "agent_mila", callKey: nil, sessionID: "ses_1", verifiedComputerID: "studio-key"))
        #expect(routing(request.content.userInfo, paired: ["other-key"]).claim == .nothing, "that computer isn't paired any more")
        var changed = request.content.userInfo
        changed[PushPayloadKeys.verifiedComputer] = "other-key"
        #expect(routing(changed, paired: ["other-key"]).verifiedComputerID == nil, "a changed alert names no computer")
    }

    @Test func aChatInFrontNeedsNoAlertAndSeeingItTakesOneAway() {
        let centre = Centre(), alerts = alerts(centre)
        let screen = NSObject(), other = NSObject()
        alerts.messageStopped(in: mila)
        alerts.show(mila, on: screen)
        #expect(centre.removed.map(Set.init) == [["message-stopped.agent_mila", "message-stopped.ses_1"]])
        alerts.show(mila, on: screen)
        #expect(centre.removed.count == 1, "the notification centre isn't asked again for the same chat")
        alerts.messageStopped(in: .init(agentID: "agent_mila", session: "ses_after_a_move"))
        #expect(centre.posted.count == 1)

        alerts.show(.init(agentID: "agent_juniper", session: "ses_2"), on: other)
        alerts.show(nil, on: screen)
        alerts.messageStopped(in: mila)
        #expect(centre.posted.count == 2, "another chat in front says nothing about this one")
    }

    @Test func aScreenThatIsGoneShowsNothing() {
        let centre = Centre(), alerts = alerts(centre)
        var screen: NSObject? = NSObject()
        alerts.show(mila, on: screen!)
        screen = nil
        alerts.messageStopped(in: mila)
        #expect(centre.posted.count == 1)
    }
}
