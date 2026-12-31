import Foundation
import Intents

@MainActor
package struct AgentInteractions {
    package var picture: (String) -> Data? = { agentID in
        guard let url = NotificationPicture.folder()?.appendingPathComponent(
            NotificationPicture.fileName(agentID: agentID)) else { return nil }
        return try? Data(contentsOf: url)
    }
    package var donate: (INInteraction) -> Void = { $0.donate(completion: nil) }
    package var deleteAll: () -> Void = { INInteraction.deleteAll(completion: nil) }

    /// The first picture that a process makes for iOS connects it to one of iOS's services, and the thread that makes it waits: 170 ms on a
    /// simulator. In the middle of a send, the sent bubble stood still for that time and then jumped to its place. So a chat that comes on
    /// screen makes one empty picture on another thread, once per process.
    package static func connectAhead() { _ = connection }
    private static let connection: Void = {
        Task.detached(priority: .utility) { _ = INImage(imageData: Data()) }
    }()

    package func messageSent(toAgent agentID: String, name: String) {
        let recipient = person(agentID: agentID, name: name)
        let intent = INSendMessageIntent(
            recipients: [recipient], outgoingMessageType: .outgoingMessageText, content: nil,
            speakableGroupName: nil, conversationIdentifier: agentID, serviceName: nil,
            sender: nil, attachments: nil)
        intent.setImage(recipient.image, forParameterNamed: \.recipients)
        donateOutgoing(intent)
    }

    package func callStarted(toAgent agentID: String, name: String) {
        let contact = person(agentID: agentID, name: name)
        let intent = INStartCallIntent(
            callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown,
            destinationType: .normal, contacts: [contact], callCapability: .audioCall)
        donateOutgoing(intent)
    }

    private func person(agentID: String, name: String) -> INPerson {
        NotificationPicture.person(agentID: agentID, agentName: name, picture: picture(agentID))
    }

    private func donateOutgoing(_ intent: INIntent) {
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .outgoing
        donate(interaction)
    }

    package init(picture: @escaping (String) -> Data? = { agentID in
        guard let url = NotificationPicture.folder()?.appendingPathComponent(
            NotificationPicture.fileName(agentID: agentID)) else { return nil }
        return try? Data(contentsOf: url)
    }, donate: @escaping (INInteraction) -> Void = { $0.donate(completion: nil) }, deleteAll: @escaping () -> Void = { INInteraction.deleteAll(completion: nil) }) {
        self.picture = picture
        self.donate = donate
        self.deleteAll = deleteAll
    }
}
