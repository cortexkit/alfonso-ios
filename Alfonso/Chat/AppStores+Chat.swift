import Foundation
import UIKit

extension AppStores {
    @MainActor var sendEffect: SendEffectSettings { mainStore { SendEffectSettings(defaults: settings) } }
    @MainActor var thinkingLatency: ThinkingLatencyStore { mainStore { ThinkingLatencyStore(defaults: settings) } }

    // MARK: What waits to be sent

    @MainActor var written: WrittenStore {
        mainStore {
            WrittenStore(directory: places.written, legacy: places.unsentDrafts,
                         protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
        }
    }

    @MainActor var unsentDrafts: UnsentDraftStore {
        mainStore {
            UnsentDraftStore(
                storage: written, holdsBackgroundTime: reachesOutside,
                pairedComputers: { [weak self] in
                    // Nil says the paired computers can't be read, which removes no draft.
                    guard let self else { return nil }
                    // A removed phone counts its drafts before they go with everything else.
                    if accountDeletionGate.reason?.isRemoval == true { return nil }
                    let paired = PairedComputerList.load(preferences: sharedPreferences)
                    // An empty list can also mean that its saved bytes can't be read.
                    return paired.isEmpty ? nil : Set(paired.map(\.id))
                })
        }
    }

    @MainActor var sendingComputers: SendingComputers {
        mainStore { SendingComputers(hasEnded: { [weak self] id in
            self.map { EndedPairings.computers($0.settings).contains(id) } ?? true
        }) }
    }

    /// Everything that the person has sent from this phone and that hasn't arrived for sure: messages to Fonsos and posts in rooms.
    @MainActor var outbox: OutboxDriver {
        mainStore { OutboxDriver(store: written, drafts: unsentDrafts, computers: sendingComputers) }
    }

    @MainActor var outboxFollower: OutboxFollower {
        mainStore {
            OutboxFollower(outbox: outbox, store: sentMessages) { [weak self] in self?.stoppedMessageAlerts.messageStopped(in: $0) }
        }
    }

    @MainActor var compositions: ChatCompositionCache { mainStore { ChatCompositionCache(savedDrafts: unsentDrafts) } }

    // MARK: Records of what was sent or refused

    var sentMessages: SentMessageStore { store { SentMessageStore(directory: places.sentMessages) } }

    /// Made on first use, never when a page is built: making it can move
    /// photos from the folder earlier builds kept them in.
    var sentPhotos: SentPhotoStore {
        store { SentPhotoStore(directory: places.sentPhotos, legacyDirectory: places.formerSentPhotos, mayKeep: mayKeepCopies) }
    }

    var attachmentRefusals: AttachmentRefusalLog { store { AttachmentRefusalLog(directory: places.own) } }

    // MARK: Copies of what the computers hold

    var chatCopies: ChatListCopies { store { ChatListCopies(directory: places.conversations, mayKeep: mayKeepCopies) } }
    var toolDesigns: ToolDesignCopies { store { ToolDesignCopies(file: places.toolDesigns, mayKeep: mayKeepCopies) } }
    var thumbnails: OccipitalThumbnailStore {
        store { OccipitalThumbnailStore(directory: places.thumbnails, mayKeep: mayKeepCopies) }
    }

    @MainActor var sessionRoutes: SessionRouteRegistry { mainStore { SessionRouteRegistry(proofFile: places.sessionRoutes) } }

    // MARK: Kept only in memory

    @MainActor var chatLinks: ChatLinks { mainStore { ChatLinks(canOpenWeb: reachesOutside) } }
}
