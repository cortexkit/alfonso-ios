import Foundation
import Intents

@MainActor
struct AgentInteractions {
    var picture: (String) -> Data? = { agentID in
        guard let url = NotificationPicture.folder()?.appendingPathComponent(
            NotificationPicture.fileName(agentID: agentID)) else { return nil }
        return try? Data(contentsOf: url)
    }
    var donate: (INInteraction) -> Void = { $0.donate(completion: nil) }
    var deleteAll: () -> Void = { INInteraction.deleteAll(completion: nil) }

    func messageSent(toAgent agentID: String, name: String) {
        let recipient = person(agentID: agentID, name: name)
        let intent = INSendMessageIntent(
            recipients: [recipient], outgoingMessageType: .outgoingMessageText, content: nil,
            speakableGroupName: nil, conversationIdentifier: agentID, serviceName: nil,
            sender: nil, attachments: nil)
        intent.setImage(recipient.image, forParameterNamed: \.recipients)
        donateOutgoing(intent)
    }

    func callStarted(toAgent agentID: String, name: String) {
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
}
