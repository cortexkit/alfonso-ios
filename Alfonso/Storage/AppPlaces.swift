import Foundation

/// The folders one store container keeps its files in, and where in them each
/// store's files are.
///
/// Every path below the three folders is one that installed phones already
/// have files at. Changing one would leave those files behind: messages
/// waiting to be sent, drafts, the account's pending request.
/// `AppStoresPlacesTests` compares them all with a list written by hand.
struct AppPlaces: Sendable {
    /// Application Support: what only this phone has.
    let support: URL
    /// Caches: what the computers can serve again. iOS may delete it.
    let caches: URL
    /// The folder the app shares with its extensions, or nil in a build that
    /// may not use it. Asked for on each use, as the system can start giving it.
    let group: @Sendable () -> URL?

    /// The folders iOS gives this app.
    static let installed = AppPlaces(
        support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        caches: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        group: { AppGroup.installedContainer() })

    // MARK: Application Support

    /// The folder most of the app's own files are in, and the directory every
    /// call to a computer names as its caller's.
    var own: URL { support.appendingPathComponent("Alfonso", isDirectory: true) }

    var unsentDrafts: URL { support.appending(path: "Alfonso/UnsentDrafts", directoryHint: .isDirectory) }
    var outbox: URL { support.appendingPathComponent("Alfonso/Outbox", isDirectory: true) }
    /// Keeps the name it had when a service called Thalamus took the uploads,
    /// so unfinished uploads survive app updates.
    var chatUploads: URL { support.appendingPathComponent("Alfonso/ThalamusUploads", isDirectory: true) }
    var roomPostOutbox: URL { support.appending(path: "Alfonso/RoomPostOutbox", directoryHint: .isDirectory) }
    var toolDesigns: URL { support.appendingPathComponent("Alfonso/tool-designs.json") }
    var conversations: URL { support.appendingPathComponent("Alfonso/Conversations", isDirectory: true) }
    var sentMessages: URL { support.appendingPathComponent("Alfonso/SentMessages", isDirectory: true) }
    var sentPhotos: URL { support.appendingPathComponent("Alfonso/SentPhotos", isDirectory: true) }
    var sessionRoutes: URL { support.appendingPathComponent("Alfonso/SessionRoutes/proofs.json") }
    var agentFleet: URL { support.appendingPathComponent("Alfonso/agent-fleet.json") }
    /// Where earlier builds kept the fleet. Only ever removed.
    var formerFleet: URL { support.appendingPathComponent("Alfonso/Fleet", isDirectory: true) }
    var modelPicker: URL { support.appendingPathComponent("Alfonso/ModelPicker", isDirectory: true) }
    var askDrafts: URL { support.appendingPathComponent("Alfonso/AskDrafts", isDirectory: true) }
    var chatLevelTuning: URL { support.appendingPathComponent("Alfonso/chat-levels.json") }
    var unknownRoomShares: URL { support.appendingPathComponent("Alfonso/unknown-room-shares.json") }
    var pendingEnrollment: URL {
        support.appendingPathComponent("Alfonso/Enrollment", isDirectory: true)
            .appendingPathComponent("pending-enrollment.json")
    }
    var accountDeletionNotice: URL { own.appendingPathComponent("account-deletion-notice") }
    var accountDeletionView: URL { own.appendingPathComponent("account-deletion-view") }
    var localNetworkWarmed: URL { support.appendingPathComponent("Alfonso/local-network-warmed") }
    var voiceRecordings: URL { support.appendingPathComponent("VoiceRecordings", isDirectory: true) }
    var secretApprovals: URL { support.appendingPathComponent("SecretApprovalJournal", isDirectory: true) }
    var manifestBindings: URL { support.appendingPathComponent("ManifestBindingJournal", isDirectory: true) }
    var roomActions: URL { support.appendingPathComponent("RoomActions/pending.json") }
    var reviewDrafts: URL { support.appendingPathComponent("reviews/drafts.json") }
    var reviewReads: URL { support.appendingPathComponent("reviews/reads.json") }
    /// SubcFed keeps the phone's connection state here, in a folder of its own
    /// for each identity (`FedSettings.stateStoreNamespace`).
    var connectionState: URL { support.appendingPathComponent("SubcFed", isDirectory: true) }

    // MARK: Leaving the account

    /// What belongs to the phone and not to an account: how much detail its
    /// chats show, and that iOS has asked about the local network.
    var ofThePhone: [URL] { [chatLevelTuning, localNetworkWarmed] }

    /// What goes when this phone is removed from its account. Every place is
    /// here or in `ofThePhone`, except `connectionState`, whose database the
    /// connection library replaces itself.
    var ofTheAccount: [URL] {
        [unsentDrafts, outbox, chatUploads, roomPostOutbox, toolDesigns, conversations, sentMessages, sentPhotos,
         sessionRoutes.deletingLastPathComponent(), agentFleet, formerFleet, modelPicker, askDrafts, unknownRoomShares,
         pendingEnrollment.deletingLastPathComponent(), accountDeletionNotice, accountDeletionView, voiceRecordings,
         secretApprovals, manifestBindings, roomActions.deletingLastPathComponent(),
         reviewDrafts.deletingLastPathComponent(), reviewReads,
         thumbnails, boards, rooms, transcriptVideos, formerSentPhotos, avatarGenomes, catalogLogos, catalogPluginFaces,
         siteIcons, permissions]
    }

    // MARK: Caches

    var thumbnails: URL { caches.appendingPathComponent("Alfonso/OccipitalThumbnails", isDirectory: true) }
    var boards: URL { caches.appendingPathComponent("Alfonso/Boards", isDirectory: true) }
    var rooms: URL { caches.appendingPathComponent("Alfonso/Rooms", isDirectory: true) }
    var transcriptVideos: URL { caches.appendingPathComponent("Alfonso/TranscriptVideo", isDirectory: true) }
    /// Where earlier builds kept sent photos. They are moved to `sentPhotos`.
    var formerSentPhotos: URL { caches.appendingPathComponent("Alfonso/SentPhotos", isDirectory: true) }
    var avatarGenomes: URL { caches.appendingPathComponent("AvatarGenomes", isDirectory: true) }
    var catalogLogos: URL { caches.appending(path: "CatalogLogos", directoryHint: .isDirectory) }
    var catalogPluginFaces: URL { caches.appending(path: "CatalogPluginFaces.json") }
    var siteIcons: URL { caches.appending(path: "SiteIcons", directoryHint: .isDirectory) }
    var permissions: URL { caches.appending(path: "Permissions", directoryHint: .isDirectory) }
}
