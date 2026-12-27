import CryptoKit
import Foundation
import Synchronization

/// Every store that writes to disk, to settings or to the keychain, one
/// instance of each, together with the place they all write to.
///
/// The rest of the app reaches its stores as `X.shared`, `X.standard`,
/// `X.device` or `X.live`. Those are views on `current`, so the whole app can
/// be given other stores at once, in another folder, without any store
/// learning a new place: a store keeps the place it was made with, and whoever
/// holds one keeps writing where it began.
///
/// `installed` is the container of the app itself. It is current without
/// anybody setting it, because a push can wake the app and need its stores
/// before there is any screen.
///
/// Stores that need another store get it from their own container when they
/// are made, never from `current`: what is still under way in one container
/// must not start reading another.
final class AppStores: AppGroupStores, AppearanceStores, PushKeyStores {
    /// The app's own stores, with the folders, settings and keychain items an
    /// installed phone has.
    static let installed = AppStores(
        places: .installed, settings: .standard, groupSettings: { AppGroup.installedDefaults },
        makeSharedPreferences: { .installed }, keychain: .device)

    /// The container in use.
    static var current: AppStores { StoresInUse.other as? AppStores ?? installed }

    /// Puts another container in use. Meant for the moment the app's root is
    /// exchanged: screens and models made before keep the stores they hold.
    static func use(_ stores: AppStores) {
        StoresInUse.use(stores === installed ? nil : stores)
    }

    let places: AppPlaces
    let keychain: AppKeychain
    private let ordinarySettings: SettingsHandle
    private let makeGroupSettings: @Sendable () -> UserDefaults?
    private let makeSharedPreferences: @Sendable () -> SharedPreferences
    /// Tells this container's pairings from another's.
    private let name = UUID().uuidString

    private init(places: AppPlaces, settings: UserDefaults, groupSettings: @escaping @Sendable () -> UserDefaults?,
                 makeSharedPreferences: @escaping @Sendable () -> SharedPreferences, keychain: AppKeychain) {
        self.places = places
        ordinarySettings = SettingsHandle(defaults: settings)
        makeGroupSettings = groupSettings
        self.makeSharedPreferences = makeSharedPreferences
        self.keychain = keychain
    }

    /// Stores of their own below `temporaryFolder`, with settings and a
    /// keychain that are only in memory. Nothing they are given reaches what
    /// the app itself keeps, and once the folder is deleted nothing is left.
    convenience init(temporaryFolder: URL) {
        let group = temporaryFolder.appendingPathComponent("Group", isDirectory: true)
        let places = AppPlaces(
            support: temporaryFolder.appendingPathComponent("Application Support", isDirectory: true),
            caches: temporaryFolder.appendingPathComponent("Caches", isDirectory: true), group: { group })
        // iOS makes these three for an app. Some stores write straight into them.
        for folder in [places.support, places.caches, group] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let shared = SettingsHandle(defaults: MemorySettings())
        let ordinary = MemorySettings()
        let preferences = SharedPreferences(shared: shared.defaults, legacy: ordinary)
        self.init(places: places, settings: ordinary, groupSettings: { shared.defaults },
                  makeSharedPreferences: { preferences }, keychain: .inMemory())
    }

    #if DEBUG
    /// The stores the app has after it ended and started again: nothing in
    /// memory, and the folders, settings and keychain of `ended`.
    convenience init(relaunching ended: AppStores) {
        self.init(places: ended.places, settings: ended.settings, groupSettings: { ended.groupSettings },
                  makeSharedPreferences: ended.makeSharedPreferences, keychain: ended.keychain)
    }
    #endif

    // MARK: Settings

    /// The app's ordinary settings, `UserDefaults.standard` in the app itself.
    var settings: UserDefaults { ordinarySettings.defaults }

    /// The settings the app shares with its extensions, or nil in a build that
    /// may not use the App Group.
    var groupSettings: UserDefaults? { makeGroupSettings() }

    var groupFolder: URL? { places.group() }

    /// Pairings and connection preferences: the shared settings, or the
    /// ordinary ones without the App Group.
    var sharedPreferences: SharedPreferences { SharedPreferences.injected ?? makeSharedPreferences() }

    private let accountDeletionGateSlot = StoreSlot<AccountDeletionGate>()
    var accountDeletionGate: AccountDeletionGate {
        accountDeletionGateSlot.store { AccountDeletionGate(defaults: settings) }
    }

    @MainActor private(set) lazy var appearance = self === Self.installed
        ? .installed : AppearancePreference(defaults: sharedPreferences.store(forKey: AppearancePreference.key))
    @MainActor private(set) lazy var chatLevels = ChatLevelWiring.Stores(
        table: ChatLevelsTable.load(), defaults: settings, tuningFile: places.chatLevelTuning)
    @MainActor private(set) lazy var agentHistory = AgentHistoryPreferences(defaults: settings)
    @MainActor private(set) lazy var sendEffect = SendEffectSettings(defaults: settings)
    @MainActor private(set) lazy var pageGreetings = AgentPageGreetings(defaults: settings)
    @MainActor private(set) lazy var robotSettings = AgentPageRobotSettings(defaults: settings)

    // MARK: Keychain

    // The stores of single keys (`DeviceTokenStore`,
    // `SecretPhoneKeyStore.device` and others) are plain values over
    // `keychain`, made where they are needed.

    var pushSealingKey: PushSealingKey { keychain.pushSealingKey }

    var pushTapKey: PushTapKeyStore {
        var store = PushTapKeyStore.installed
        store.calls = keychain.calls
        return store
    }

    var pushSenderKeys: PushSenderKeyStore {
        self === Self.installed ? .installed : PushSenderKeyStore.installed.using(keychain.calls, named: name)
    }

    private let tokenRenewalSlot = StoreSlot<DeviceTokenRenewal>()
    var tokenRenewal: DeviceTokenRenewal {
        tokenRenewalSlot.store {
            let tokens = DeviceTokenStore(in: self)
            return DeviceTokenRenewal(
                client: DeviceTokenRenewalClient(deletionGate: accountDeletionGate), load: { tokens.load() },
                replace: { try tokens.replace(expected: $0, with: $1) },
                sign: { [keychain] in try await DeviceKeys.ed25519PrivateKey(in: keychain).signature(for: $0) },
                stateStore: RenewalStateStore(defaults: settings),
                leaveAccount: { [accountDeletionGate] in accountDeletionGate.reportRemoved($0, generation: $1) })
        }
    }

    /// Whether this phone may keep copies of what the computers hold. After it
    /// was removed from the account the computers can go on answering until
    /// they have heard of it, and nothing of that may reach the disk again.
    private var mayKeepCopies: @Sendable () -> Bool {
        let tokens = DeviceTokenStore(in: self), renewals = RenewalStateStore(defaults: settings)
        return { [accountDeletionGate] in
            accountDeletionGate.reason?.isRemoval != true && !renewals.isRemoved { tokens.load() }
        }
    }

    /// Closes the latch for a phone that an earlier build found removed and left
    /// as it was. Which device removed it was never kept, so the page only says
    /// that it was.
    func leaveAccountIfRemovedEarlier() {
        let token = DeviceTokenStore(in: self).load()
        guard RenewalStateStore(defaults: settings).recordsRemoval(of: token) else { return }
        accountDeletionGate.reportRemoved(.removedHere)
    }

    /// Starts over on a phone that got this app's settings in another phone's
    /// backup. iOS leaves the keys on the phone that made them, so none of the
    /// computers in the list knows this one, and each would seem to be away for
    /// good. Call it before anything has made this phone a key of its own.
    func startOverOnAnotherPhone() {
        guard !accountDeletionGate.isDeleted, !PairedComputerList.load(preferences: sharedPreferences).isEmpty,
              DeviceKeys.areMissing(in: keychain.calls) else { return }
        accountDeletionGate.reportRemoved(.newPhone)
    }

    /// Stores that others own and that hold something of the account too.
    @MainActor let storesElsewhere = NSHashTable<AnyObject>.weakObjects()

    let callsUnderWay = CallsUnderWay()

    /// The account service as this container's own stores call it.
    private var accountClient: AccountClient {
        let tokens = DeviceTokenStore(in: self), preferences = sharedPreferences
        return AccountClient(
            deletionGate: accountDeletionGate, installedDeviceBearer: { tokens.load() },
            pinnedAccountID: { FedSettings.load(preferences: preferences).accountULID },
            existingDeviceKey: { [keychain] in try await keychain.phoneKeys().existingNoisePublicKey() },
            preferences: preferences, keychain: keychain)
    }

    // MARK: What was learned or done, kept in settings

    @MainActor private(set) lazy var thinkingLatency = ThinkingLatencyStore(defaults: settings)
    @MainActor private(set) lazy var pagesRunFully = PageRunFullyStore(defaults: settings)
    @MainActor private(set) lazy var spentPairingCodes = SpentPairingCodes(defaults: settings)
    @MainActor private(set) lazy var reviewsViewed = ReviewViewedStore(defaults: settings)

    // MARK: What waits to be sent

    private let outboxPersistenceSlot = StoreSlot<OutboxPersistence>()
    var outboxPersistence: OutboxPersistence {
        outboxPersistenceSlot.store { OutboxPersistence(directory: places.outbox) }
    }

    private let chatUploadsSlot = StoreSlot<ChatUploadStore>()
    var chatUploads: ChatUploadStore { chatUploadsSlot.store { ChatUploadStore(root: places.chatUploads) } }

    @MainActor private(set) lazy var unsentDrafts = UnsentDraftStore(
        directory: places.unsentDrafts, holdsBackgroundTime: true,
        pairedComputers: { [weak self] in
            // Nil says the paired computers can't be read, which removes no draft.
            guard let self else { return nil }
            // A removed phone counts its drafts before they go with everything else.
            if accountDeletionGate.reason?.isRemoval == true { return nil }
            let paired = PairedComputerList.load(preferences: sharedPreferences)
            // An empty list can also mean that its saved bytes can't be read.
            return paired.isEmpty ? nil : Set(paired.map(\.id))
        })

    @MainActor private(set) lazy var askDrafts = AskDraftStore(directory: places.askDrafts)
    @MainActor private(set) lazy var unknownRoomShares = UnknownRoomShares(file: places.unknownRoomShares)

    private let voiceRecordingsSlot = StoreSlot<VoiceRecordingStore>()
    var voiceRecordings: VoiceRecordingStore {
        voiceRecordingsSlot.store { VoiceRecordingStore(directory: places.voiceRecordings) }
    }

    // MARK: Records of what was sent, approved or refused

    private let sentMessagesSlot = StoreSlot<SentMessageStore>()
    var sentMessages: SentMessageStore { sentMessagesSlot.store { SentMessageStore(directory: places.sentMessages) } }

    /// Made on first use, never when a page is built: making it can move
    /// photos from the folder earlier builds kept them in.
    private let sentPhotosSlot = StoreSlot<SentPhotoStore>()
    var sentPhotos: SentPhotoStore {
        sentPhotosSlot.store { SentPhotoStore(directory: places.sentPhotos, legacyDirectory: places.formerSentPhotos, mayKeep: mayKeepCopies) }
    }

    private let secretApprovalsSlot = StoreSlot<SecretApprovalJournal>()
    var secretApprovals: SecretApprovalJournal {
        secretApprovalsSlot.store { SecretApprovalJournal(folder: places.secretApprovals) }
    }

    @MainActor private(set) lazy var accountDeletion = AccountDeletionCenter(
        calls: AccountDeletionCalls(transport: accountClient, bearer: { [tokens = DeviceTokenStore(in: self)] in tokens.load() }),
        marker: places.accountDeletionNotice, retained: places.accountDeletionView,
        accountID: { DeviceTokenStore(in: self).load().flatMap(AccountClient.accountULID(fromDeviceToken:)) })

    private let attachmentRefusalsSlot = StoreSlot<AttachmentRefusalLog>()
    var attachmentRefusals: AttachmentRefusalLog {
        attachmentRefusalsSlot.store { AttachmentRefusalLog(directory: places.own) }
    }

    private let pushWakesSlot = StoreSlot<PushWakeLog>()
    var pushWakes: PushWakeLog { pushWakesSlot.store { PushWakeLog(directory: places.own) } }

    private let avatarFailuresSlot = StoreSlot<AvatarRenderDiagnosticLog>()
    var avatarFailures: AvatarRenderDiagnosticLog {
        avatarFailuresSlot.store { AvatarRenderDiagnosticLog(directory: places.own) }
    }

    // MARK: Copies of what the computers hold

    private let chatCopiesSlot = StoreSlot<ChatListCopies>()
    var chatCopies: ChatListCopies { chatCopiesSlot.store { ChatListCopies(directory: places.conversations, mayKeep: mayKeepCopies) } }

    private let toolDesignsSlot = StoreSlot<ToolDesignCopies>()
    var toolDesigns: ToolDesignCopies { toolDesignsSlot.store { ToolDesignCopies(file: places.toolDesigns, mayKeep: mayKeepCopies) } }

    @MainActor private(set) lazy var sessionRoutes = SessionRouteRegistry(proofFile: places.sessionRoutes)
    @MainActor private(set) lazy var agentFleet = AgentFleetDiskCache(file: places.agentFleet)

    private let thumbnailsSlot = StoreSlot<OccipitalThumbnailStore>()
    var thumbnails: OccipitalThumbnailStore {
        thumbnailsSlot.store { OccipitalThumbnailStore(directory: places.thumbnails, mayKeep: mayKeepCopies) }
    }

    private let boardsSlot = StoreSlot<BoardSnapshotStore>()
    var boards: BoardSnapshotStore { boardsSlot.store { BoardSnapshotStore(directory: places.boards, mayKeep: mayKeepCopies) } }

    private let roomsSlot = StoreSlot<RoomCacheStore>()
    var rooms: RoomCacheStore { roomsSlot.store { RoomCacheStore(directory: places.rooms, mayKeep: mayKeepCopies) } }

    private let permissionsSlot = StoreSlot<PermissionsCache>()
    var permissions: PermissionsCache { permissionsSlot.store { PermissionsCache(directory: places.permissions) } }

    var avatarGenomes: AvatarGenomeDiskStore { AvatarGenomeDiskStore(directory: places.avatarGenomes) }

    @MainActor private(set) lazy var catalogLogos = CatalogLogoStore.makeShared(directory: places.catalogLogos)
    @MainActor private(set) lazy var catalogPluginFaces = CatalogPluginFaces.makeShared(file: places.catalogPluginFaces)
    @MainActor private(set) lazy var siteIcons = SiteIconStore.makeShared(directory: places.siteIcons)

    // MARK: Senders, and what else is kept only in memory

    @MainActor private(set) lazy var messageOutbox = MessageOutbox(
        sharePhotoRoot: ShareFolder.folder(in: groupFolder), uploadStore: chatUploads,
        holdsBackgroundTime: true, requiresDurableShareHandoff: true,
        messageStopped: { [weak self] in self?.stoppedMessageAlerts.messageStopped(in: $0) })

    @MainActor private(set) lazy var reviews = ReviewServices(
        drafts: try? ReviewDraftStore(url: places.reviewDrafts), reads: try? ReviewReadStore(url: places.reviewReads),
        viewed: reviewsViewed)

    @MainActor private(set) lazy var shareTargets = ShareTargetsPublisher(
        root: ShareFolder.folder(in: groupFolder), caller: FedManagementClient.shareCaller(of: self))

    @MainActor private(set) lazy var compositions = ChatCompositionCache(savedDrafts: unsentDrafts)

    /// Clears alerts from the lock screen only for the app's own stores. What
    /// was seen with other ones says nothing about those alerts.
    @MainActor private(set) lazy var seenInApp = self === Self.installed
        ? SeenInApp { await NotificationReconcileRunner.remove(seen: $0) } : SeenInApp { _ in }

    @MainActor private(set) lazy var stoppedMessageAlerts = {
        let name: (String) -> String? = { AgentCreatureDirectory.shared.namesByAgentID[$0] }
        return self === Self.installed ? StoppedMessageAlerts.onThisPhone(name: name)
            : StoppedMessageAlerts(name: name, post: { _ in }, remove: { _ in })
    }()

    @MainActor private(set) lazy var configConsentKeys = ConfigConsentKeyRegistry(
        keys: .using(ConfigConsentKeychain(calls: keychain.calls)), enabled: ConfigConsentBuild.canSign,
        phoneFingerprint: { [keychain] in await SecretVaultSession.thisPhoneFingerprint(in: keychain) },
        computerName: { [weak self] id in
            (self.map { PairedComputerList.load(preferences: $0.sharedPreferences) } ?? [])
                .first { $0.id == id }?.name ?? "unknown"
        }, tapKeys: TapKeyRegistry(keys: .using(ConfigConsentKeychain(calls: keychain.calls), owed: .kept(in: settings))))

    @MainActor private(set) lazy var deviceApprovals = DeviceApprovalModel()
    @MainActor func forgetDeviceApprovals() { deviceApprovals = DeviceApprovalModel() }

    private let deviceApprovalNoticesSlot = StoreSlot<DeviceApprovalNoticeInbox>()
    var deviceApprovalNotices: DeviceApprovalNoticeInbox {
        deviceApprovalNoticesSlot.store {
            DeviceApprovalNoticeInbox { [weak self] notice in self?.deviceApprovals.apply(notice) }
        }
    }

    @MainActor private(set) lazy var agentCreatures = AgentCreatureDirectory()
    @MainActor private(set) lazy var chatLinks = ChatLinks()

    private let attachmentLimitsSlot = StoreSlot<ChatAttachmentLimitsStore>()
    var attachmentLimits: ChatAttachmentLimitsStore { attachmentLimitsSlot.store { ChatAttachmentLimitsStore() } }

    private let voiceWordListsSlot = StoreSlot<VoiceWordListCache>()
    var voiceWordLists: VoiceWordListCache { voiceWordListsSlot.store { VoiceWordListCache() } }

    /// The model picker's lists and names, by the computer they came from.
    @MainActor var headModelChoices: [String: HeadModelChoicesStore] = [:]
    @MainActor var modelNames: [String: ModelNamesStore] = [:]

    /// The programs each computer has or can install (`ComputerPrograms.shared`), by the computer's key.
    @MainActor var computerPrograms: [String: ComputerPrograms] = [:]

    // MARK: The Storage page

    /// Ask for it on a counting task, not when the page is built: it makes the
    /// sent-photo store.
    private let storageSlot = StoreSlot<StorageStores>()
    var storage: StorageStores {
        storageSlot.store {
            StorageStores(
                chats: chatCopies, toolDesigns: toolDesigns, sentPhotos: sentPhotos, previews: thumbnails, rooms: rooms,
                boards: boards, creatures: avatarGenomes, logs: connectionLog,
                waitingLocations: StorageStores.waitingLocations(in: places))
        }
    }

    /// The app has one connection log, which stays in the App Group whichever
    /// stores are in use. Other stores count and clear a log of their own, so
    /// their Storage page can't clear that one.
    var connectionLog: ConnectionLog {
        self === Self.installed ? .app : ConnectionLog(process: .app, container: places.group)
    }
}

/// UserDefaults may be read and written from any thread, as its documentation
/// says, but the SDK doesn't mark it Sendable.
private struct SettingsHandle: @unchecked Sendable {
    let defaults: UserDefaults
}

/// One store of a container, made when it is first asked for. Two threads
/// asking at once get the same one.
struct StoreSlot<Store: Sendable>: ~Copyable, Sendable {
    private let made = Synchronization.Mutex<Store?>(nil)

    func store(_ make: () -> Store) -> Store {
        made.withLock { made in
            if let made { return made }
            let store = make()
            made = store
            return store
        }
    }
}
