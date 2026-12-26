import Foundation
import Intents
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

/// An agent's creature on its notifications: the picture the app leaves for
/// the notification extension, and the message the extension turns a
/// notification into.
@MainActor
struct NotificationPictureTests {
    @Test func anUnchangedPictureDoesNotTouchTheFileSystem() {
        var calls = 0
        var fs = NotificationPictureWriter.FileSystem()
        fs.fileURL = { calls += 1; return $0.appendingPathComponent($1, isDirectory: false) }
        fs.read = { _ in calls += 1; throw CocoaError(.fileReadNoSuchFile) }
        fs.exists = { _ in calls += 1; return false }
        fs.createDirectory = { _ in calls += 1 }
        fs.write = { _, _ in calls += 1 }
        let writer = NotificationPictureWriter(folder: Self.folder(), fileSystem: fs)
        let agents = [Self.agent("agt_a", fingerprint: "f1")]
        writer.update(agents) { _ in Self.creature() }
        calls = 0
        writer.update(agents) { _ in Issue.record("unchanged picture requested pixels"); return nil }
        #expect(calls == 0)
        writer.update([Self.agent("agt_a", fingerprint: "f2")]) { _ in Self.creature() }
        #expect(calls > 0)
    }

    // MARK: The message

    @Test func outgoingMessageDonationUsesTheSameAgentAndIncludesNoMessageContents() throws {
        let picture = try #require(NotificationPictureWriter.picture(creature: Self.creature()))
        var lookupIDs: [String] = []
        var interactions: [INInteraction] = []
        let donor = AgentInteractions(picture: { id in lookupIDs.append(id); return picture },
                                      donate: { interactions.append($0) })
        donor.messageSent(toAgent: "agt_alf", name: "Renamed Alfonso")

        #expect(lookupIDs == ["agt_alf"])
        let interaction = try #require(interactions.first)
        #expect(interactions.count == 1)
        #expect(interaction.direction == .outgoing)
        let intent = try #require(interaction.intent as? INSendMessageIntent)
        let recipient = try #require(intent.recipients?.first)
        #expect(intent.recipients?.count == 1)
        #expect(recipient.personHandle?.value == "agt_alf")
        #expect(recipient.personHandle?.type == .unknown)
        #expect(recipient.customIdentifier == "agt_alf")
        #expect(recipient.displayName == "Renamed Alfonso")
        #expect(recipient.image != nil)
        #expect(intent.image(forParameterNamed: \.recipients) != nil)
        #expect(intent.conversationIdentifier == "agt_alf")
        #expect(intent.content == nil)
        #expect(intent.attachments == nil)
    }

    @Test func aCallDonationNamesOneAudioContactWithTheSameCreature() throws {
        let picture = try #require(NotificationPictureWriter.picture(creature: Self.creature()))
        var interactions: [INInteraction] = []
        let donor = AgentInteractions(picture: { _ in picture }, donate: { interactions.append($0) })
        donor.callStarted(toAgent: "agt_alf", name: "ALF")

        #expect(interactions.count == 1)
        let interaction = try #require(interactions.first)
        #expect(interaction.direction == .outgoing)
        let intent = try #require(interaction.intent as? INStartCallIntent)
        #expect(intent.callCapability == .audioCall)
        #expect(intent.contacts?.count == 1)
        let contact = try #require(intent.contacts?.first)
        #expect(contact.personHandle?.type == .unknown)
        #expect(contact.personHandle?.value == "agt_alf")
        #expect(contact.customIdentifier == "agt_alf")
        #expect(contact.displayName == "ALF")
        #expect(contact.image != nil)
    }

    /// The notification becomes a message from the agent, with the agent's
    /// picture as the sender's. What the app needs from the notification
    /// survives the change: the id a tap opens, and the time-sensitive mark
    /// that lets a waiting ask through Focus.
    @Test func aNotificationBecomesAMessageFromItsAgent() throws {
        let picture = try #require(NotificationPictureWriter.picture(creature: Self.creature()))
        let intent = NotificationPicture.messageIntent(
            agentID: "agt_alf", agentName: "ALF", body: "A decision needs you", picture: picture)

        #expect(intent.sender?.displayName == "ALF")
        #expect(intent.sender?.personHandle?.value == "agt_alf")
        #expect(intent.sender?.image != nil)
        #expect(intent.image(forParameterNamed: \.sender) != nil)
        #expect(intent.conversationIdentifier == "agt_alf", "each agent is its own conversation")
        #expect(intent.content == "A decision needs you")

        let content = UNMutableNotificationContent()
        content.title = "ALF"
        content.body = "A decision needs you"
        content.userInfo = [PushPayloadKeys.askID: "ask_1"]
        content.threadIdentifier = "agt_alf"
        content.interruptionLevel = .timeSensitive
        let updated = try content.updating(from: intent)
        #expect(updated.body == "A decision needs you")
        #expect(updated.userInfo[PushPayloadKeys.askID] as? String == "ask_1", "a tap must still open the ask")
        #expect(updated.interruptionLevel == .timeSensitive)
    }

    /// Any agent id gives a safe file name of fixed length, and two agents
    /// never share one.
    @Test func eachAgentHasItsOwnFileName() {
        let name = NotificationPicture.fileName(agentID: "agt/../odd id")
        #expect(name.count == 64 + ".png".count)
        #expect(name.allSatisfy { $0.isHexDigit || ".png".contains($0) })
        #expect(name != NotificationPicture.fileName(agentID: "agt_other"))
        #expect(name == NotificationPicture.fileName(agentID: "agt/../odd id"))
    }

    // MARK: The picture

    /// A picture is 180 pixels square: 60 points at three pixels a point.
    @Test func aPictureIsSixtyPointsAtThreePixelsAPoint() throws {
        let data = try #require(NotificationPictureWriter.picture(creature: Self.creature()))
        let image = try #require(UIImage(data: data)?.cgImage)
        #expect(image.width == 180)
        #expect(image.height == 180)
    }

    /// A creature is drawn into a picture once, and again only when it
    /// changes: the writer keeps an index of the drawing each file was made
    /// from, which survives a relaunch.
    @Test func aCreatureIsDrawnOnceUntilItChanges() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var drawn: [String] = []
        let creature: (String) -> UIImage? = { drawn.append($0); return Self.creature() }

        let writer = NotificationPictureWriter(folder: folder)
        writer.update([Self.agent("agt_a", fingerprint: "f1")], creature: creature)
        #expect(drawn == ["agt_a"])
        #expect(FileManager.default.fileExists(atPath: Self.file(folder, "agt_a").path))

        writer.update([Self.agent("agt_a", fingerprint: "f1")], creature: creature)
        NotificationPictureWriter(folder: folder)
            .update([Self.agent("agt_a", fingerprint: "f1")], creature: creature)
        #expect(drawn == ["agt_a"], "an unchanged creature was drawn again")

        writer.update([Self.agent("agt_a", fingerprint: "f2")], creature: creature)
        #expect(drawn == ["agt_a", "agt_a"], "a changed creature kept its old picture")
    }

    /// A fresh writer verifies the saved index, recovering a missing picture
    /// without checking known files on every poll while the app runs.
    @Test func aMissingPictureIsDrawnAgain() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var drawn = 0
        let writer = NotificationPictureWriter(folder: folder)
        writer.update([Self.agent("agt_a", fingerprint: "f1")]) { _ in drawn += 1; return Self.creature() }
        try FileManager.default.removeItem(at: Self.file(folder, "agt_a"))
        NotificationPictureWriter(folder: folder).update([Self.agent("agt_a", fingerprint: "f1")]) { _ in drawn += 1; return Self.creature() }
        #expect(drawn == 2)
    }

    /// A call draws at most `perPoll` pictures, so a first launch spreads them
    /// over several polls. A creature not drawn yet is tried again later.
    @Test func aPollWritesAFewPicturesAndRetriesTheRestLater() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let agents = ["agt_1", "agt_2", "agt_3", "agt_4"].map { Self.agent($0, fingerprint: "f") }
        var ready: Set<String> = ["agt_1", "agt_3", "agt_4"]
        let writer = NotificationPictureWriter(folder: folder)
        let creature: (String) -> UIImage? = { ready.contains($0) ? Self.creature() : nil }

        writer.update(agents, creature: creature)
        #expect(Self.written(folder, agents) == ["agt_1", "agt_3"])
        writer.update(agents, creature: creature)
        #expect(Self.written(folder, agents) == ["agt_1", "agt_3", "agt_4"])
        ready.insert("agt_2")
        writer.update(agents, creature: creature)
        #expect(Self.written(folder, agents) == ["agt_1", "agt_2", "agt_3", "agt_4"])
        #expect(NotificationPictureWriter.perPoll == 2)
    }

    /// Without the shared folder, as in a build signed without the App Group,
    /// nothing is drawn.
    @Test func withoutTheSharedFolderNothingIsDrawn() {
        var drawn = 0
        NotificationPictureWriter(folder: nil)
            .update([Self.agent("agt_a", fingerprint: "f1")]) { _ in drawn += 1; return Self.creature() }
        #expect(drawn == 0)
    }

    // MARK: Wiring

    /// The app and its notification extension both name the message kind in
    /// their shipped Info.plists; without it iOS refuses the extension's
    /// update. Read from the built bundles, so they prove what was built.
    @Test func bothBundlesNameTheMessageKind() throws {
        let activityTypes = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String]
        #expect(activityTypes?.contains("INSendMessageIntent") == true)

        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        // The share sheet is a second extension; the notification extension
        // is the one that shows the sender's picture.
        let appex = try #require(try FileManager.default.contentsOfDirectory(
            at: plugIns, includingPropertiesForKeys: nil).first { $0.lastPathComponent == "AlfonsoNotificationService.appex" })
        let info = try #require(NSDictionary(contentsOf: appex.appendingPathComponent("Info.plist")))
        let attributes = (info["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        #expect((attributes?["IntentsSupported"] as? [String])?.contains("INSendMessageIntent") == true)
    }

    /// Checks, by reading the source files, wiring a unit test can't run:
    /// both targets in `project.yml` claim the communication entitlement and
    /// the App Group named by `AppGroup.identifier` (the app writes
    /// the pictures to that group's folder and the extension reads them; the
    /// share extension claims the group too, for its own files);
    /// each of `NotificationService`'s six agent delivery paths, asks, approval
    /// cards, review replies, room mentions, notices and say messages, passes
    /// its content through `withSenderPicture`; and the home
    /// screen's poll in `HomeShellLiveHost` calls the writer. Before reading
    /// the real files, the check runs on in-line copies of those lines with
    /// one piece removed at a time, to show it fails when any one is missing.
    @Test func thePictureIsWiredThroughAppAndExtension() throws {
        func wired(project: String, service: String, host: String) -> Bool {
            project.ranges(of: "com.apple.developer.usernotifications.communication: true").count == 2
                && project.ranges(of: "- \(AppGroup.identifier)").count == 3
                && project.contains("- path: Alfonso/Push/NotificationPicture.swift")
                && service.ranges(of: "contentHandler(withSenderPicture(mutable, attribution: attribution))")
                    .count == 6
                && host.contains("notificationPictures.update(")
        }
        let goodProject = """
            com.apple.developer.usernotifications.communication: true
              - group.io.cortexkit.alfonso
            - path: Alfonso/Push/NotificationPicture.swift
            com.apple.developer.usernotifications.communication: true
              - group.io.cortexkit.alfonso
              - group.io.cortexkit.alfonso
            """
        let goodService = """
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            """
        let goodHost = "notificationPictures.update("
        #expect(wired(project: goodProject, service: goodService, host: goodHost))
        #expect(!wired(project: goodProject.replacingOccurrences(of: "  - group.io.cortexkit.alfonso\n- path", with: "- path"),
                       service: goodService, host: goodHost), "the check passes a target without the App Group")
        #expect(!wired(project: goodProject,
                       service: """
                           contentHandler(withSenderPicture(mutable, attribution: attribution))
                           contentHandler(withSenderPicture(mutable, attribution: attribution))
                           contentHandler(withSenderPicture(mutable, attribution: attribution))
                           contentHandler(withSenderPicture(mutable, attribution: attribution))
                           contentHandler(mutable)
                           """,
                       host: goodHost), "the check passes a path that skips the picture")
        #expect(!wired(project: goodProject, service: goodService, host: ""),
                "the check passes a home screen that never writes the pictures")

        #expect(wired(project: try Self.source("project.yml"),
                      service: try Self.source("AlfonsoNotificationService/NotificationService.swift"),
                      host: try Self.source("Alfonso/Home/HomeShellLiveHost.swift")))
    }

    // MARK: Helpers

    /// A stand-in creature: a coloured shape on a clear ground, like the
    /// drawings the home screen makes.
    private static func creature() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48), format: format).image { _ in
            UIColor(red: 0.45, green: 0.62, blue: 0.85, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 8, y: 6, width: 32, height: 36)).fill()
        }
    }

    private static func agent(_ agentID: String, fingerprint: String) -> NotificationPictureWriter.Agent {
        NotificationPictureWriter.Agent(agentID: agentID, avatar: ResolvedAgentAvatar(
            agentId: agentID, fingerprint: fingerprint, genome: "00", type: "creature.wild", version: 1))
    }

    private static func folder() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notification-pictures-\(UUID().uuidString)", isDirectory: true)
    }

    private static func file(_ folder: URL, _ agentID: String) -> URL {
        folder.appendingPathComponent(NotificationPicture.fileName(agentID: agentID))
    }

    private static func written(_ folder: URL, _ agents: [NotificationPictureWriter.Agent]) -> [String] {
        agents.map(\.agentID).filter { FileManager.default.fileExists(atPath: file(folder, $0).path) }
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path), encoding: .utf8)
    }
}
