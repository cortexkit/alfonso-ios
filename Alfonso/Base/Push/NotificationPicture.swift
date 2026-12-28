import CryptoKit
import Foundation
import Intents

/// An agent's creature on its notifications.
///
/// iOS draws a communication notification with the sender's picture where
/// the app icon would be, and the app icon small in its corner. The
/// notification extension can't draw a creature itself: it can't reach the
/// computer for the agent's avatar, and it has a few seconds and little memory
/// to work in. So the app leaves each agent's picture, already drawn, in the
/// folder it shares with the extension (`NotificationPictureWriter`), and the
/// extension only reads it. An agent the app hasn't drawn yet keeps the app
/// icon.
///
/// Nothing about the picture travels with the push: it is drawn and kept on
/// the phone. Compiled into both the app and the extension, so the folder and
/// the file names can't drift apart.
package enum NotificationPicture {
    /// The folder the pictures are kept in, or nil when the App Group isn't
    /// available, as in a build signed without it.
    package static func folder(fileManager: FileManager = .default) -> URL? {
        AppGroup.container(fileManager: fileManager)?
            .appendingPathComponent("NotificationPictures", isDirectory: true)
    }

    /// The file one agent's picture is kept in, named by a digest of the
    /// agent's id, so that any id gives a safe file name of fixed length.
    package static func fileName(agentID: String) -> String {
        SHA256.hash(data: Data(agentID.utf8)).map { String(format: "%02x", $0) }.joined() + ".png"
    }

    package static func person(agentID: String, agentName: String, picture: Data?) -> INPerson {
        INPerson(
            personHandle: INPersonHandle(value: agentID, type: .unknown),
            nameComponents: nil, displayName: agentName, image: picture.map { INImage(imageData: $0) },
            contactIdentifier: nil, customIdentifier: agentID)
    }

    /// The message that makes iOS show a notification as sent by the agent,
    /// with `picture` (PNG data) as its picture and `agentName` as its title.
    /// Each agent is its own conversation, so its notifications group
    /// together.
    package static func messageIntent(
        agentID: String, agentName: String, body: String, picture: Data
    ) -> INSendMessageIntent {
        let sender = person(agentID: agentID, agentName: agentName, picture: picture)
        let intent = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: body,
            speakableGroupName: nil, conversationIdentifier: agentID, serviceName: nil,
            sender: sender, attachments: nil)
        intent.setImage(sender.image, forParameterNamed: \.sender)
        return intent
    }
}
