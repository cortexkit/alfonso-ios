import CryptoKit
import Foundation
import Security
import Testing
@testable import Alfonso

/// Where each of the app's stores lives on an installed phone, written out by
/// hand. An update that changed one of these would leave behind what a person
/// has there: messages waiting to be sent, drafts, the account, pairings. So
/// a line here changes only together with code that moves the old data.
enum InstalledPlaces {
    /// Below Application Support.
    static let support: [String: String] = [
        "unsent drafts": "Alfonso/UnsentDrafts",
        "written": "Alfonso/Written",
        "outbox": "Alfonso/Outbox",
        "chat uploads": "Alfonso/ThalamusUploads",
        "room post outbox": "Alfonso/RoomPostOutbox",
        "conversations": "Alfonso/Conversations",
        "tool designs": "Alfonso/tool-designs.json",
        "sent messages": "Alfonso/SentMessages",
        "sent photos": "Alfonso/SentPhotos",
        "session routes": "Alfonso/SessionRoutes/proofs.json",
        "agent fleet": "Alfonso/agent-fleet.json",
        "joined lists": "Alfonso/joined-lists.json",
        "model picker": "Alfonso/ModelPicker",
        "ask drafts": "Alfonso/AskDrafts",
        "chat level tuning": "Alfonso/chat-levels.json",
        "unknown room shares": "Alfonso/unknown-room-shares.json",
        "pending enrollment": "Alfonso/Enrollment/pending-enrollment.json",
        "account deletion notice": "Alfonso/account-deletion-notice",
        "account deletion view": "Alfonso/account-deletion-view",
        "added computers": "Alfonso/added-computers.json",
        "update rounds": "Alfonso/update-rounds",
        "local network warmed": "Alfonso/local-network-warmed",
        "attachment refusals": "Alfonso/attachment-refusals.json",
        "push wakes": "Alfonso/push-wakes.json",
        "avatar failures": "Alfonso/avatar-render-failures.json",
        "voice recordings": "VoiceRecordings",
        "vault answers": "Alfonso/VaultAnswers",
        "removed computer key lists": "Alfonso/removed-computer-key-lists.json",
        "room actions": "RoomActions/pending.json",
        "review drafts": "reviews/drafts.json",
        "review reads": "reviews/reads.json",
        "connection state": "",
        "caller directory": "Alfonso",
    ]

    /// Below Caches.
    static let caches: [String: String] = [
        "thumbnails": "Alfonso/OccipitalThumbnails",
        "boards": "Alfonso/Boards",
        "rooms": "Alfonso/Rooms",
        "transcript videos": "Alfonso/TranscriptVideo",
        "former sent photos": "Alfonso/SentPhotos",
        "avatar genomes": "AvatarGenomes",
        "catalog logos": "CatalogLogos",
        "catalog plugin faces": "CatalogPluginFaces.json",
        "site icons": "SiteIcons",
        "permissions": "Permissions",
        "computer readings": "Alfonso/ComputerReadings",
    ]

    /// Below the App Group's folder.
    static let group: [String: String] = [
        "share": "Share",
        "notification pictures": "NotificationPictures",
        "push replay marks": "push-replay-marks.json",
        "push failures": "push-failures.json",
    ]
}

/// A folder or file a store keeps to itself.
func hiddenURL(_ name: String, of store: Any) throws -> URL {
    let value = try #require(Mirror(reflecting: store).children.first { $0.label == name }?.value)
    return try #require(value as? URL)
}
