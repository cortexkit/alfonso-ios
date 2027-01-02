import Foundation

/// The folders one store container keeps its files in, and where in them each
/// store's files are.
///
/// Every path below the three folders is one that installed phones already
/// have files at. Changing one would leave those files behind: messages
/// waiting to be sent, drafts, the account's pending request.
/// `AppStoresPlacesTests` compares them all with a list written by hand.
package struct AppPlaces: Sendable {
    /// Application Support: what only this phone has.
    package let support: URL
    /// Caches: what the computers can serve again. iOS may delete it.
    package let caches: URL
    /// The folder the app shares with its extensions, or nil in a build that
    /// may not use it. Asked for on each use, as the system can start giving it.
    package let group: @Sendable () -> URL?

    /// The folders iOS gives this app.
    package static let installed = AppPlaces(
        support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        caches: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        group: { AppGroup.installedContainer() })

    // MARK: Application Support

    /// The folder most of the app's own files are in, and the directory every
    /// call to a computer names as its caller's.
    package var own: URL { support.appendingPathComponent("Alfonso", isDirectory: true) }

    package var unsentDrafts: URL { support.appending(path: "Alfonso/UnsentDrafts", directoryHint: .isDirectory) }
    package var written: URL { support.appending(path: "Alfonso/Written", directoryHint: .isDirectory) }
    package var outbox: URL { support.appendingPathComponent("Alfonso/Outbox", isDirectory: true) }
    /// Keeps the name it had when a service called Thalamus took the uploads,
    /// so unfinished uploads survive app updates.
    package var chatUploads: URL { support.appendingPathComponent("Alfonso/ThalamusUploads", isDirectory: true) }
    package var roomPostOutbox: URL { support.appending(path: "Alfonso/RoomPostOutbox", directoryHint: .isDirectory) }
    package var toolDesigns: URL { support.appendingPathComponent("Alfonso/tool-designs.json") }
    package var conversations: URL { support.appendingPathComponent("Alfonso/Conversations", isDirectory: true) }
    package var sentMessages: URL { support.appendingPathComponent("Alfonso/SentMessages", isDirectory: true) }
    package var sentPhotos: URL { support.appendingPathComponent("Alfonso/SentPhotos", isDirectory: true) }
    package var sessionRoutes: URL { support.appendingPathComponent("Alfonso/SessionRoutes/proofs.json") }
    package var agentFleet: URL { support.appendingPathComponent("Alfonso/agent-fleet.json") }
    package var joinedLists: URL { support.appendingPathComponent("Alfonso/joined-lists.json") }
    /// Where earlier builds kept the fleet. Only ever removed.
    package var formerFleet: URL { support.appendingPathComponent("Alfonso/Fleet", isDirectory: true) }
    package var modelPicker: URL { support.appendingPathComponent("Alfonso/ModelPicker", isDirectory: true) }
    package var askDrafts: URL { support.appendingPathComponent("Alfonso/AskDrafts", isDirectory: true) }
    package var chatLevelTuning: URL { support.appendingPathComponent("Alfonso/chat-levels.json") }
    package var unknownRoomShares: URL { support.appendingPathComponent("Alfonso/unknown-room-shares.json") }
    package var pendingEnrollment: URL {
        support.appendingPathComponent("Alfonso/Enrollment", isDirectory: true)
            .appendingPathComponent("pending-enrollment.json")
    }
    package var accountDeletionNotice: URL { own.appendingPathComponent("account-deletion-notice") }
    package var accountDeletionView: URL { own.appendingPathComponent("account-deletion-view") }
    package var addedComputers: URL { own.appendingPathComponent("added-computers.json") }
    /// One file for each new computer that this phone is adding.
    package var addingComputers: URL { own.appendingPathComponent("adding-computers", isDirectory: true) }
    /// What the phone remembers while it updates several computers.
    package var updateRounds: URL { own.appendingPathComponent("update-rounds", isDirectory: true) }
    package var localNetworkWarmed: URL { support.appendingPathComponent("Alfonso/local-network-warmed") }
    package var voiceRecordings: URL { support.appendingPathComponent("VoiceRecordings", isDirectory: true) }
    package var vaultAnswers: URL { support.appendingPathComponent("Alfonso/VaultAnswers", isDirectory: true) }
    package var catalogRequests: URL { support.appendingPathComponent("Alfonso/CatalogRequests", isDirectory: true) }
    package var removedComputerKeyLists: URL { own.appendingPathComponent("removed-computer-key-lists.json") }
    package var recoveryKeys: URL { support.appendingPathComponent("Alfonso/RecoveryKeys", isDirectory: true) }
    package var roomActions: URL { support.appendingPathComponent("RoomActions/pending.json") }
    package var reviewDrafts: URL { support.appendingPathComponent("reviews/drafts.json") }
    package var reviewReads: URL { support.appendingPathComponent("reviews/reads.json") }
    /// SubcFed keeps the phone's connection state here, in a folder of its own
    /// for each identity (`FedSettings.stateStoreNamespace`).
    package var connectionState: URL { support.appendingPathComponent("SubcFed", isDirectory: true) }

    // MARK: Leaving the account

    /// What belongs to the phone and not to an account: how much detail its
    /// chats show, and that iOS has asked about the local network.
    package var ofThePhone: [URL] { [chatLevelTuning, localNetworkWarmed] }

    /// What goes when this phone is removed from its account. Every place is
    /// here or in `ofThePhone`, except `connectionState`, whose database the
    /// connection library replaces itself.
    package var ofTheAccount: [URL] {
        [unsentDrafts, written, outbox, chatUploads, roomPostOutbox, toolDesigns, conversations, sentMessages, sentPhotos,
         sessionRoutes.deletingLastPathComponent(), agentFleet, joinedLists, formerFleet, modelPicker, askDrafts, unknownRoomShares,
         pendingEnrollment.deletingLastPathComponent(), accountDeletionNotice, accountDeletionView, addedComputers, addingComputers, updateRounds, voiceRecordings,
         vaultAnswers, catalogRequests, removedComputerKeyLists, recoveryKeys, roomActions.deletingLastPathComponent(),
         reviewDrafts.deletingLastPathComponent(), reviewReads,
         thumbnails, boards, rooms, transcriptVideos, formerSentPhotos, avatarGenomes, catalogLogos, catalogPluginFaces,
         siteIcons, permissions, catalogLists, computerReadings]
    }

    // MARK: Caches

    package var thumbnails: URL { caches.appendingPathComponent("Alfonso/OccipitalThumbnails", isDirectory: true) }
    package var boards: URL { caches.appendingPathComponent("Alfonso/Boards", isDirectory: true) }
    package var rooms: URL { caches.appendingPathComponent("Alfonso/Rooms", isDirectory: true) }
    package var transcriptVideos: URL { caches.appendingPathComponent("Alfonso/TranscriptVideo", isDirectory: true) }
    /// Where earlier builds kept sent photos. They are moved to `sentPhotos`.
    package var formerSentPhotos: URL { caches.appendingPathComponent("Alfonso/SentPhotos", isDirectory: true) }
    package var avatarGenomes: URL { caches.appendingPathComponent("AvatarGenomes", isDirectory: true) }
    package var catalogLogos: URL { caches.appending(path: "CatalogLogos", directoryHint: .isDirectory) }
    package var catalogLists: URL { caches.appending(path: "Catalog", directoryHint: .isDirectory) }
    package var mailLists: URL { caches.appending(path: "Alfonso/Mail", directoryHint: .isDirectory) }
    package var computerReadings: URL { caches.appending(path: "Alfonso/ComputerReadings", directoryHint: .isDirectory) }
    package var catalogPluginFaces: URL { caches.appending(path: "CatalogPluginFaces.json") }
    package var siteIcons: URL { caches.appending(path: "SiteIcons", directoryHint: .isDirectory) }
    package var permissions: URL { caches.appending(path: "Permissions", directoryHint: .isDirectory) }

    package init(support: URL, caches: URL, group: @escaping @Sendable () -> URL?) {
        self.support = support
        self.caches = caches
        self.group = group
    }
}
