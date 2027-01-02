import CryptoKit
import Foundation
import Observation
import SignedKit
import SubcFed
import UIKit

/// App-wide dependencies. Holds the seams the surfaces call through; everything
/// downstream (view models, views) depends only on the protocols so transport
/// can switch between fixtures and the live fed path without touching UI code.
@MainActor
@Observable
final class AppEnvironment {
    private(set) var managementClient: any ManagementClient
    /// Human-readable transport state for the debug connection screen.
    private(set) var transportDescription: String

    /// A paired computer and the client that reaches it.
    struct ComputerClient {
        let computer: PairedComputer
        let client: any PairedComputerClient
    }

    /// Every complete paired computer's live client, in the saved order, all
    /// sharing one `PhoneLink`. Empty on fixtures. The screens read only the
    /// first (`managementClient`) until they can merge what several computers
    /// serve; the others connect only when something asks them.
    private(set) var computerClients: [ComputerClient] {
        willSet {
            // A reconnect can replace the client without changing a single key.
            revokeObsoleteLeases(accountID: pairingAccount(), computers: newValue)
        }
        didSet {
            followSendingComputers()
            addComputersInstance?.computersChanged()
            for (id, visit) in computerDeviceVisits {
                visit.use(computerClients.first { $0.computer.id == id }?.client as? any ComputerDevicesConnection)
            }
        }
    }

    @ObservationIgnored private var computerDeviceVisits: [String: ComputerDevicesVisit] = [:]

    func devicesVisit(for id: String, name: String) -> ComputerDevicesVisit? {
        guard let source = computerClients.first(where: { $0.computer.id == id }),
              let client = source.client as? any ComputerDevicesConnection,
              let key = HexEncoding.decode(id), key.count == 32 else { return nil }
        if let visit = computerDeviceVisits[id] { return visit }
        let names = Dictionary(computerClients.compactMap { entry -> (String, String)? in
            guard let key = HexEncoding.decode(entry.computer.id), key.count == 32 else { return nil }
            return (ComputerFingerprint.of(key), entry.computer.name)
        }, uniquingKeysWith: { first, _ in first })
        let visit = ComputerDevicesVisit(computerID: id, fingerprint: ComputerFingerprint.of(key), name: name, names: names,
            client: client, phone: { [stores] in await SecretVaultSession.thisPhoneFingerprint(in: stores.keychain) },
            registry: stores.configConsentKeys)
        computerDeviceVisits[id] = visit
        return visit
    }

    var computerDisplayNames: ComputerDisplayNames {
        .init(names: Dictionary(computerClients.map { ($0.computer.id, $0.computer.name) },
                                uniquingKeysWith: { first, _ in first }))
    }

    func permissionNames(_ computers: [PermissionsComputer], fleet: PermissionsFleetContext)
        -> (computers: [PermissionDriver.Computer], fonsos: [PermissionRules.Fonso]) {
        let shown = computerDisplayNames, machines = ComputerMachineIDs.load()
        var names = AgentCreatureDirectory.shared.namesByAgentID
        for (id, agent) in fleet.agents { names[id] = agent.name }
        return (computers.map { .init(id: $0.id, name: shown.label(for: $0.id) ?? $0.name, machine: machines[$0.id]) },
                names.sorted { $0.key < $1.key }.map { .init(id: $0.key, name: $0.value, on: fleet.agents[$0.key]?.computerID) })
    }

    func makeHistoryDriver(computers: [PermissionsComputer], fleet: PermissionsFleetContext) -> HistoryDriver {
        let clients = Dictionary(computers.map { ($0.id, $0.client) }, uniquingKeysWith: { first, _ in first })
        let hands = AppHistoryHands(client: { clients[$0] }, canCheckOwner: canUsePhoneKeys)
        let driver = HistoryDriver(computers: permissionNames(computers, fleet: fleet).computers, hands: hands)
        driver.follow { [weak self] in self?.permissionNames(computers, fleet: fleet) ?? ([], []) }
        driver.follow(computers, fingerprint: { [stores] in
            guard stores.canUsePhoneKeys else { return nil }
            return await SecretVaultSession.thisPhoneFingerprint(in: stores.keychain)
        })
        return driver
    }
    /// Whether something may still be changed on a paired computer. Made on
    /// first use, then kept bound to the signed-in account and the computers
    /// Connections accepts (`syncPairingLeases()`).
    @ObservationIgnored private var pairingLeasesInstance: PairingLeases?
    @ObservationIgnored private var leasedAccountObservation: UUID?
    var pairingLeases: PairingLeases {
        if let pairingLeasesInstance { return pairingLeasesInstance }
        let made = PairingLeases(deletionGate: deletionGate)
        pairingLeasesInstance = made
        syncPairingLeases()
        return made
    }

    /// Sign-in writes need the same account and transport retirement fence as
    /// Catalog writes, but do not use Catalog's review or approval state.
    func signInDispatchCheck(on client: FedManagementClient, accountID: String) -> (@Sendable () -> Bool)? {
        guard accountID == pairingAccount(), let key = client.computerID,
              let peer = pairingLeases.lease(accountID: accountID, computerKey: key), peer.client === client else { return nil }
        return { peer.isLive && client.pairingLifetime.isCurrent }
    }
    @ObservationIgnored private var folderApprovalsInstance: FolderDriver?
    @ObservationIgnored private var folderApprovalsAccount: RevocableLease?
    var folderApprovals: FolderDriver {
        if let folderApprovalsInstance { return folderApprovalsInstance }
        let leases = pairingLeases
        let made = FolderDriver()
        folderApprovalsInstance = made
        syncFolderComputers(leases)
        return made
    }

    @ObservationIgnored private var catalogInstance: CatalogDriver?
    @ObservationIgnored private var catalogAccount: RevocableLease?
    /// The Catalog of this account. It's kept when its pages close, because an
    /// installation goes on without them. Another account gets its own.
    var catalog: CatalogDriver {
        let leases = pairingLeases
        if let catalogInstance, catalogAccount === leases.account { return catalogInstance }
        catalogInstance?.stop()
        let made = CatalogDriver(computers: catalogComputers(leases), hands: catalogHands,
                                 lists: stores.catalogLists, requests: stores.catalogRequests.of(account: pairingAccount()), clockAhead: { [weak self] computer in
            self?.projects.elicitations.clock(of: computer)?.nowMillis().map { $0 - Int64(Date().timeIntervalSince1970 * 1_000) }
        })
        (catalogInstance, catalogAccount) = (made, leases.account)
        return made
    }

    private var catalogHands: AppCatalogHands {
        let keys = ApprovalKeys(registry: stores.configConsentKeys, client: { [weak self] id in self?.computerClients.first { $0.computer.id == id }?.client },
                                clock: { [weak self] in self?.projects.elicitations.clock(of: $0) }, now: { AppApprovalHands.moment() })
        return AppCatalogHands(registry: stores.reachesOutside ? CatalogPublicClient() : nil, keys: keys)
    }

    @ObservationIgnored private var mailsInstance: Mails?
    @ObservationIgnored private var mailsAccount: RevocableLease?
    @ObservationIgnored private var mailMachineObservation = UUID()
    @ObservationIgnored private var botLinksInstance: BotLinkVisits?
    @ObservationIgnored private var botLinksAccount: RevocableLease?

    @ObservationIgnored private var computerVersionsInstance: ComputerVersions?
    @ObservationIgnored private var computerVersionsAccount: RevocableLease?

    func computerVersions(for model: ComputersModel) -> ComputerVersions? {
        guard !deletionGate.isDeleted, !computerClients.isEmpty else { return nil }
        let leases = pairingLeases
        guard let id = leases.accountID, leases.account.isLive else { return nil }
        if let one = computerVersionsInstance, computerVersionsAccount === leases.account { return one }
        stopComputerVersions()
        guard let one = try? ComputerVersions(accountID: id, account: leases.account, disk: stores.computerReadings, rounds: stores.updateRounds,
                                              hands: .live(self, stores: stores, standings: stores.configConsentKeys.approvalStandings)) else { return nil }
        (computerVersionsInstance, computerVersionsAccount) = (one, leases.account)
        stores.storesElsewhere.add(one)
        one.followStatus(model)
        syncComputerVersions(leases)
        return one
    }

    var mails: Mails? {
        guard !deletionGate.isDeleted else { return nil }
        let leases = pairingLeases
        let account = leases.account
        if let mailsInstance, mailsAccount === account { return mailsInstance }
        mailsInstance?.stop()
        let made = Mails(hands: AppMailHands(standings: stores.configConsentKeys.approvalStandings, lists: stores.mailLists))
        (mailsInstance, mailsAccount) = (made, account)
        syncMailComputers(leases)
        return made
    }

    var botLinks: BotLinkVisits? {
        guard !deletionGate.isDeleted else { return nil }
        let leases = pairingLeases
        guard leases.accountID != nil, leases.account.isLive else { return nil }
        if let one = botLinksInstance, botLinksAccount === leases.account { return one }
        stopBotLinks()
        let made = BotLinkVisits(hands: AppBotLinksHands(), account: leases.account)
        (botLinksInstance, botLinksAccount) = (made, leases.account)
        syncBotLinks(leases)
        return made
    }

    /// An installation whose end nobody knew when the app ended is asked about
    /// now, before anybody opens the Catalog.
    func followInstallations() {
        if catalogInstance == nil, stores.catalogRequests.of(account: pairingAccount()).holdsAny { _ = catalog }
    }
    #if DEBUG
    func useFolderDriverForTesting(_ driver: FolderDriver) { folderApprovalsInstance = driver }
    #endif
    let connections = ConnectionsModel()
    @ObservationIgnored private var connectionsAccountID: String?
    @ObservationIgnored var avatarStageAgentIDs: @MainActor () -> [String] = { [] }
    @ObservationIgnored lazy var presence = PhonePresenceReporter(computers: { [weak self] in
        self?.computerClients.map { PresenceDelivery.Computer(id: $0.computer.id, client: $0.client) } ?? []
    })
    /// What every computer's client shares; nil on fixtures until pairing a
    /// first computer asks for one (`linkForPairing()`).
    private var link: PhoneLink? {
        didSet { followPairingProofs() }
    }
    @ObservationIgnored private var remotePairingOwners: [RemotePairingScope: RemotePairingOwner] = [:]
    private let pairingAccount: @MainActor () -> String
    @ObservationIgnored lazy var pairingBatches = PairingBatchCoordinator(
        save: { [weak self] computer, accountID in
            self?.savePairingGrant(computer, accountID: accountID) ?? false
        }, background: .live,
        receipts: .local(),
        status: { [weak self] receipt, accountID in
            guard let self else { throw CancellationError() }
            return try await self.checkPairingBatchReceipt(receipt, accountID: accountID)
        }, account: { [weak self] in self?.pairingAccount() ?? "" },
        pins: { [weak self] in self?.link?.pairingPins.current ?? [] })
    #if DEBUG
    @ObservationIgnored var beforeReadingPairedListForTesting: (@MainActor () async -> Void)?
    /// Runs after obsolete Catalog bindings are revoked and before the new
    /// paired list and its pins are saved.
    @ObservationIgnored var beforeSavingPairedListForTesting: (@MainActor () -> Void)?
    #endif
    /// Deletes this phone's copies of chats, boards, rooms and pictures.
    @ObservationIgnored var clearCopies: @Sendable () async -> Void = { await StorageUsage.live.clear(StorageRow.copies) }

    let enrollmentService: any EnrollmentService
    let localNetworkWarmer: any LocalNetworkPermissionWarmer
    let pairingStateStore: any PairingStateStore
    /// Only fixtures can skip sign-in and device enrollment. On a normal
    /// launch the sign-in screen and the pairing gate share this model.
    let loginModel: LoginModel?

    /// The one place live-update toasts are shown from. Owned here rather than
    /// by any screen because the event pipeline reaches it from all of them.
    let toasts: ToastCenter

    /// Refreshes the linked account's email using this phone's device token.
    /// The account can supply an address even when the phone signed in without email.
    let accountEmails: AccountEmailRefresher?
    let accountDeletion: AccountDeletionCenter?
    let deletionGate: AccountDeletionGate
    let diagnosticsVisibility: DiagnosticsVisibility
    let pages: AppPages
    var canUsePhoneKeys: Bool { stores.canUsePhoneKeys }
    private let pushBridge: LiveUpdateBridge
    private let stores: AppStores
    @ObservationIgnored private var quiescingDeletedAccount: Task<Void, Never>?
    @ObservationIgnored private var leavingAccount: Task<Void, any Error>?
    #if DEBUG
    /// Runs at the last moment before a removed phone may sign in again.
    @ObservationIgnored var beforeOpeningLatchForTesting: (@MainActor () async throws -> Void)?
    @ObservationIgnored var deletionSignOutForTesting: AccountDeletionSignOut?
    #endif

    struct AccountDeletionSignOut {
        let pairs: @MainActor () -> [PairedComputer]
        let forgetPeerName: @MainActor (Data) async throws -> Void
        let unpair: @MainActor (String) async -> [PairedComputer]
        let forgetPins: @MainActor () -> Void
        var forgetKeys: @MainActor () throws -> Void = {}
        var resetIdentity: @MainActor (FedSQLiteStateStore) async throws -> Void = { _ in }
    }

    /// Reads, stores and acknowledges each paired computer's push sender keys
    /// on every new session to it. One for the app's life; the listeners that
    /// feed it follow the transport (`followSenderKeys(of:)`).
    private let senderKeySync = PushSenderKeySync()
    /// One listener per live computer client of the current transport. Ended
    /// when the transport is replaced, so a discarded client is never synced.
    private var senderKeyListeners: [Task<Void, Never>] = []

    private var liveHubInstance: LiveUpdateHub?

    /// Sends the shares the share sheet left for the app. Held for the app's
    /// life: it listens for the share sheet's signal.
    private var shareInbox: ShareInboxImporter?
    @ObservationIgnored private var startAccountQueues: Task<Void, Never>?

    /// Keeps the share sheet's directory of computers current. Set by the
    /// live app's bootstrap only, so other environments (tests, previews)
    /// never write the App Group's snapshot.
    private var shareDirectory: ShareDirectoryPublisher?
    #if DEBUG
    var didStartShareServicesForTesting: Bool { shareDirectory != nil && shareInbox != nil }
    func useShareDirectoryForTesting(_ publisher: ShareDirectoryPublisher) { shareDirectory = publisher }
    #endif
    /// One listener per live computer client, feeding `shareDirectory`.
    /// Ended when the transport is replaced.
    private var shareFactListeners: [Task<Void, Never>] = []

    /// The single event pipeline. It holds no client of its own: it reads asks
    /// through the ask engine attached to it, which is rebuilt with the fleet
    /// model whenever the computers change.
    var liveHub: LiveUpdateHub {
        if let liveHubInstance { return liveHubInstance }
        let hub = LiveUpdateHub(toasts: toasts)
        // The push delegate has no path to this environment, so the hand-off
        // is a shared bridge. Set here, at the only place a hub is minted.
        pushBridge.hub = hub
        liveHubInstance = hub
        return hub
    }

    private var fleetInstance: AgentFleetStore?

    /// The agents of all paired computers. What waits for the person and the rooms are joined in the same list (`JoinedLists`), because
    /// where an agent is decides which computer's questions count.
    var fleet: AgentFleetStore {
        if let fleetInstance { return fleetInstance }
        let clients = computerClients.isEmpty ? [managementClient] : computerClients.map(\.client)
        let made = AgentFleetStore(clients: clients, disk: stores.agentFleet, joined: JoinedLists(clients: clients, disk: stores.joinedLists))
        fleetInstance = made
        return made
    }

    private var projectsInstance: ProjectsViewModel?
    let askDrafts: AskDraftStore

    /// The fleet model, owned here so exactly one exists.
    ///
    /// It was built inline in the tab's view builder, which SwiftUI re-runs
    /// whenever the surrounding view is re-evaluated. Each construction made a
    /// new ask engine and registered it with the pipeline, which keeps the most
    /// recent — so the pipeline held one engine while the screen on display held
    /// another. A settle for the ask being read was then applied to an object
    /// nobody was watching: the toast appeared and the dead screen stayed open,
    /// options still tappable, measured as two distinct objects at 0x107221900
    /// and 0x10ae07ac0.
    ///
    /// @State cannot fix it: assigning during a body evaluation is not a write
    /// that reliably sticks, so the model has to be owned by something that
    /// outlives view evaluation entirely. That is this container.
    var projects: ProjectsViewModel {
        if let projectsInstance { return projectsInstance }
        let made = ProjectsViewModel(
            client: managementClient, computerClients: computerClients.map(\.client), fleet: fleet, liveHub: liveHub, askDrafts: askDrafts)
        made.elicitations.pairedDisplayNames = { [weak self] in self?.computerDisplayNames }
        projectsInstance = made
        return made
    }

    private var roomsInstance: RoomsViewModel?
    private var noticesInstance: NoticeStore?
    var notices: NoticeStore {
        if let noticesInstance { return noticesInstance }
        let computers = computerClients.isEmpty
            ? [NoticeStore.Computer(id: "fixture", client: managementClient)]
            : computerClients.map { NoticeStore.Computer(id: $0.computer.id, name: $0.computer.name, client: $0.client) }
        let made = NoticeStore(computers: computers)
        noticesInstance = made
        return made
    }

    /// The rooms model, owned here so exactly one exists. The Rooms page is
    /// rebuilt each time the menu shows it, and the page and each room screen
    /// it opens must share this one model; one built by the page would be
    /// lost with it. It reads every paired computer's rooms; on fixtures,
    /// which have no paired computers, it reads `managementClient`.
    var rooms: RoomsViewModel {
        if let roomsInstance { return roomsInstance }
        let made = RoomsViewModel(
            clients: computerClients.isEmpty ? [managementClient] : computerClients.map(\.client),
            joined: fleet.joined,
            computerNames: computerClients.map(\.computer.name),
            computerKeys: computerClients.map(\.computer.peerPublicKeyHex),
            cache: .shared,
            shareTargets: pages.account && !computerClients.isEmpty ? .shared : nil,
            savedDrafts: computerClients.isEmpty ? nil : .shared,
            seenInApp: computerClients.isEmpty ? nil : .shared)
        roomsInstance = made
        return made
    }

    func heldRoomTitle(_ id: String) -> String? {
        if let room = roomsInstance?.snapshot?.room, room.roomId == id, let title = room.title { return title }
        return roomsInstance?.rooms.first { $0.id == id }?.room.title
    }

    private var quotasInstance: QuotasModel?

    /// The quotas model, owned here so the Quotas page opens on what it last
    /// read each time the menu shows it. It reads every paired computer; on
    /// fixtures, which have no paired computers, it reads `managementClient`.
    var quotas: QuotasModel {
        if let quotasInstance { return quotasInstance }
        let computers = computerClients.isEmpty
            ? [QuotasModel.Computer(id: "fixture", name: HiringWords.unnamedComputer, client: managementClient)]
            : computerClients.map {
                QuotasModel.Computer(id: $0.computer.id, name: $0.computer.name, client: $0.client)
            }
        let made = QuotasModel(computers: computers)
        quotasInstance = made
        return made
    }

    private var deviceApprovalsInstance: DeviceApprovalCenter?

    /// The device approvals: pending enrollments, removals and merges this
    /// phone can decide, its action key, and tapped security notices. One for
    /// the app's life, over the rendezvous link every computer's client shares.
    var deviceApprovals: DeviceApprovalCenter {
        if let deviceApprovalsInstance { return deviceApprovalsInstance }
        let made = DeviceApprovalCenter.live(link: { [weak self] in
            if let link = await self?.linkForPairing() { return link }
            return PhoneLink(stateStoreNamespace: FedSettings.load().stateStoreNamespace)
        })
        deviceApprovalsInstance = made
        return made
    }

    @ObservationIgnored private var addComputersInstance: AddComputers?

    /// The new computers that this phone is adding.
    var addComputers: AddComputers {
        if let addComputersInstance { return addComputersInstance }
        let made = makeAddComputers()
        addComputersInstance = made
        return made
    }

    // Ignored by observation: it is made once, on first read, often while
    // a view's body is being evaluated, and a tracked write there would
    // invalidate that view for nothing.
    @ObservationIgnored private var deviceApprovalScreenInstance: DeviceApprovalScreenModel?

    /// What the device-approval screens hold between taps, shared by the
    /// bell's Account section, a tapped security notification's sheet and
    /// Settings, so an answer given in one shows in the others.
    var deviceApprovalScreen: DeviceApprovalScreenModel {
        if let deviceApprovalScreenInstance { return deviceApprovalScreenInstance }
        let made = DeviceApprovalScreenModel(center: deviceApprovals)
        made.losses = { [weak self] in await self?.accountLosses() ?? AccountLosses() }
        deviceApprovalScreenInstance = made
        return made
    }

    /// How many entries the bell's Account section shows. Reading
    /// `deviceApprovalScreen` would build the screen and its account client,
    /// which opens a network session, and that cost lands on the bell's first
    /// open. The pending cards and the approval key are already in the shared
    /// model, so the count reads them there until the screen exists.
    var deviceApprovalAccountCount: Int {
        if let deviceApprovalScreenInstance { return deviceApprovalScreenInstance.shownCount }
        return DeviceApprovalScreenModel.shownCount(in: deviceApprovalsInstance?.model ?? DeviceApprovalModel.shared)
    }

    /// The same without the requests that have ended. Before the screen exists none can have ended on it.
    var deviceApprovalWaitingCount: Int { deviceApprovalScreenInstance?.waitingCount ?? deviceApprovalAccountCount }

    var waitsForAnApprovedComputer: Bool { deviceApprovalScreenInstance?.waitsForAJoin ?? false }

    func forgetEndedDeviceApprovals() { deviceApprovalScreenInstance?.forgetFinished() }

    #if DEBUG
    var hasDeviceApprovalCenterForTesting: Bool { deviceApprovalsInstance != nil }
    #endif

    /// Re-reads the device approvals, on a phone signed in to an account.
    /// Fixture builds and tests hold no device token and call nothing.
    func refreshDeviceApprovals() async {
        guard !deletionGate.isDeleted, loginModel != nil, DeviceTokenStore().load() != nil else { return }
        await deviceApprovals.refresh()
        await addComputersInstance?.followUp()
    }

    /// Public model-choice and model-name prefetching also runs on simulators.
    func prefetchModelChoices() {
        let clients = computerClients.isEmpty ? [managementClient] : computerClients.map(\.client)
        for client in clients {
            Task(priority: .background) {
                await HeadModelChoicesStore.shared(client: client).prefetch(names: ModelNamesStore.shared(client: client))
                await ComputerPrograms.shared(by: client).prefetch()
            }
        }
    }

    private var flowsInstance: FlowsModel?

    /// The flows model, owned here so the Flows page opens on what it last
    /// read each time the menu shows it. It reads every paired computer; on
    /// fixtures, which have no paired computers, it reads `managementClient`.
    var flows: FlowsModel {
        if let flowsInstance { return flowsInstance }
        let accountID = pairingAccount()
        let canBindKeys = !deletionGate.isDeleted && !accountID.isEmpty && accountID == connectionsAccountID
        let computers = computerClients.isEmpty
            ? [FlowsModel.Computer(id: "fixture", name: HiringWords.unnamedComputer, client: managementClient)]
            : computerClients.map {
                let binding = canBindKeys ? pairingLeases.lease(accountID: accountID, computerKey: $0.computer.id) : nil
                return FlowsModel.Computer(id: $0.computer.id, name: $0.computer.name, client: $0.client, keyBinding: binding)
            }
        let made = FlowsModel(computers: computers)
        flowsInstance = made
        return made
    }

    private var secretsHomeInstance: SecretsHomeModel?
    #if DEBUG
    @ObservationIgnored var routeWalkSecretSession: (@MainActor @Sendable (any ManagementClient) -> SecretVaultSession)?
    #endif

    /// Where the paired computers keep this account's agent secrets, and the
    /// session over the home's client. Owned here so the Secrets page opens on
    /// what it last found each time the menu shows it, and so the one home
    /// found is shared by every read and change the page makes.
    var secretsHome: SecretsHomeModel {
        if let secretsHomeInstance { return secretsHomeInstance }
        let computers = Self.secretComputers(
            computerClients: computerClients, fallback: managementClient)
        #if DEBUG
        if let routeWalkSecretSession {
            let made = SecretsHomeModel(computers: computers, makeSession: routeWalkSecretSession)
            secretsHomeInstance = made
            return made
        }
        #endif
        let made = SecretsHomeModel(computers: computers, makeSession: ElicitationStore.deviceSecretSession)
        secretsHomeInstance = made
        return made
    }

    /// The Secrets page's model over `secretsHome`, kept for the app's life so
    /// the page opens on the list it last read.
    private var secretsInstance: SecretsViewModel?

    var secrets: SecretsViewModel {
        if let secretsInstance { return secretsInstance }
        let made = SecretsViewModel(home: secretsHome)
        secretsInstance = made
        return made
    }

    /// The computers the Secrets page asks where the secrets are: every paired
    /// computer. On fixtures, which have no paired computers, the fixture
    /// client stands in as the only computer.
    static func secretComputers(
        computerClients: [ComputerClient], fallback: any ManagementClient
    ) -> [SecretHomeComputer] {
        guard !computerClients.isEmpty else {
            return [SecretHomeComputer(key: "fixture", name: HiringWords.unnamedComputer, client: fallback)]
        }
        return computerClients.map {
            SecretHomeComputer(key: $0.computer.id, name: $0.computer.name, client: $0.client)
        }
    }

    init(
        managementClient: any ManagementClient,
        transportDescription: String,
        enrollmentService: any EnrollmentService,
        localNetworkWarmer: any LocalNetworkPermissionWarmer,
        pairingStateStore: any PairingStateStore,
        loginModel: LoginModel? = nil,
        accountEmails: AccountEmailRefresher? = nil,
        computerClients: [ComputerClient] = [],
        link: PhoneLink? = nil,
        accountDeletion: AccountDeletionCenter? = nil,
        deletionGate: AccountDeletionGate = .live,
        askDrafts: AskDraftStore = AskDraftStore(),
        diagnosticsVisibility: DiagnosticsVisibility = .shared,
        pages: AppPages = .all,
        pushBridge: LiveUpdateBridge = .shared,
        pairingAccount: @escaping @MainActor () -> String = {
            RemotePairingScope.accountID(account: FedSettings.load())
        }
    ) {
        self.accountEmails = accountEmails
        self.askDrafts = askDrafts
        self.accountDeletion = accountDeletion
        self.deletionGate = deletionGate
        self.diagnosticsVisibility = diagnosticsVisibility
        self.pages = pages
        self.pushBridge = pushBridge
        stores = .current
        self.managementClient = managementClient
        self.computerClients = computerClients
        self.link = link
        self.pairingAccount = pairingAccount
        self.transportDescription = transportDescription
        self.enrollmentService = enrollmentService
        self.localNetworkWarmer = localNetworkWarmer
        self.pairingStateStore = pairingStateStore
        self.loginModel = loginModel
        self.toasts = ToastCenter()
        accountDeletion?.onCancelled = { [weak toasts] in toasts?.show(AccountDeletionPresentation.cancelled, placement: .bottom) }
        followPairingProofs()
        if !computerClients.isEmpty {
            connectionsAccountID = pairingAccount()
            publishConnectionsComputers()
        }
    }

    /// Earlier builds kept signed answers to repository approval cards in
    /// `ManifestBindingJournal` below Application Support. Nothing reads those
    /// answers now, so launch removes the leftover folder.
    static func removeLeftoverManifestBindingJournal(in support: URL) {
        try? FileManager.default.removeItem(
            at: support.appendingPathComponent("ManifestBindingJournal", isDirectory: true))
    }

    /// Old approval pages kept their interrupted answers here. New answers are in `VaultAnswerStore`.
    static func removeLeftoverSecretApprovalJournal(in support: URL) {
        try? FileManager.default.removeItem(
            at: support.appendingPathComponent("SecretApprovalJournal", isDirectory: true))
    }

    /// Chooses the transport at launch: a live client for every saved
    /// computer, or fixtures when none is saved. A first computer is paired
    /// in the first-run flow; more can be paired from the Computers page.
    static func bootstrap() -> AppEnvironment {
        AppStores.current.leaveAccountIfRemovedEarlier()
        AppStores.current.startOverOnAnotherPhone()
        let settings = FedSettings.load()
        let transport = Self.transport(account: settings,
            computers: AccountDeletionGate.live.isDeleted ? [] : PairedComputerList.load())
        // Earlier builds saved the fleet listing here to paint it at launch.
        // Nothing reads it now, so the leftover folder is removed.
        let places = AppStores.current.places
        try? FileManager.default.removeItem(at: places.formerFleet)
        Self.removeLeftoverManifestBindingJournal(in: places.support)
        Self.removeLeftoverSecretApprovalJournal(in: places.support)
        LegacyChatKeySweep.removeShared(from: AppGroup.defaults)
        Task.detached(priority: .utility) { BackupExclusion.applyAtLaunch(places: places) }
        // The first chat is drawn with it, on the main thread.
        Task.detached(priority: .userInitiated) { [designs = AppStores.current.toolDesigns] in _ = designs.held }
        _ = AppStores.current.unsentDrafts

        let (loginModel, enrollment) = makeLiveSignIn()

        let environment = AppEnvironment(
            managementClient: transport.client,
            transportDescription: transport.description,
            enrollmentService: enrollment,
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            // Paired-ness derives from real provisioned trust, so a relaunch
            // goes straight to the surfaces instead of re-running first-run.
            pairingStateStore: DevProvisionedPairingStateStore(),
            loginModel: loginModel,
            accountEmails: AccountEmailRefresher(),
            computerClients: transport.computers,
            link: transport.link,
            accountDeletion: .live,
            askDrafts: .standard)
        environment.followSenderKeys(of: transport.computers)
        environment.shareDirectory = .live(
            root: ShareFolder.root(),
            stateStore: { [weak environment] in
                guard let link = await environment?.link else { throw CancellationError() }
                return try await link.stateStore()
            })
        environment.followShareFacts(of: transport.computers)
        VoiceComputers.paired = { [weak environment] in environment?.computerClients.compactMap { $0.client as? FedManagementClient } ?? [] }
        environment.startQueues(takesShares: true)
        // A completed enrollment replaces this phone's device token, which
        // every computer's client and the shared rendezvous socket
        // authenticate with. The login model reports it through
        // `onCredentialChanged`, and `credentialDidChange()` drops the
        // sessions built with the old token. Wired here because this is the
        // only place that holds both the login model and the environment.
        loginModel.onCredentialChanged = { [weak environment] in
            await environment?.credentialDidChange()
        }
        loginModel.onEnrollmentComplete = { [weak environment] enrollmentID in
            await environment?.enrollmentDidComplete(enrollmentID: enrollmentID)
        }
        loginModel.onSealingKeyReplaced = { [weak environment] in environment?.sealingKeyWasReplaced() }
        NotificationCenter.default.addObserver(environment, selector: #selector(experimentsSceneDidActivate),
                                               name: UIScene.didActivateNotification, object: nil)
        return environment
    }

    @objc nonisolated private func experimentsSceneDidActivate() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
            diagnosticsVisibility.foregroundDidActivate(hasSavedActivePreference:
                SendEffectSettings.shared.storedIsOn)
        }
    }

    static func makeLiveSignIn(
        availability: LoginAvailability = .all,
        makeLogin: (LoginAvailability) -> LoginModel = { LoginModel(availability: $0) }
    ) -> (LoginModel, LiveEnrollmentService) {
        let login = makeLogin(availability)
        return (login, LiveEnrollmentService(isLoginComplete: { @MainActor in login.step == .done }))
    }

    // MARK: What waits to be sent

    /// The environment owns its queues even if another root takes over the window.
    func startQueues(takesShares: Bool) {
        let reviews = stores.reviews
        reviews.outbox?.accountDeleted = { [weak self] in self?.deletionGate.isDeleted != false }
        sendsMessages = true
        followSendingComputers()
        startAccountQueues = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            if !computerClients.isEmpty { _ = rooms }
            await startOutbox()
            guard !Task.isCancelled else { return }
            if pages.account { await addComputers.resume() }
            if takesShares { startShareInbox() }
            reviews.start(resolve: { [weak self] computer in
                self?.computerClients.first { $0.computer.id == computer }?.client
            }, name: { [weak self] computer in
                self?.computerClients.first { $0.computer.id == computer }?.computer.name
            })
        }
    }

    func queuesHaveStarted() async { await startAccountQueues?.value }

    func retire() {
        startAccountQueues?.cancel()
        stores.sendingComputers.follow([], areAll: true)
        stores.reviews.stop()
        Task { [outbox = stores.outbox] in await outbox.stop() }
        retireConnectionModels()
    }

    /// Whether this is the live app. An environment of a test or a fixture leaves the phone's outbox alone.
    @ObservationIgnored private var sendsMessages = false
    @ObservationIgnored private var isOffline = false

    /// Messages and posts go to these computers. Out of its account, the phone has none.
    private func followSendingComputers() {
        guard sendsMessages else { return }
        stores.sendingComputers.follow(deletionGate.isDeleted ? [] : computerClients.map(\.client),
                                       areAll: !pages.account || deletionGate.isDeleted || PairedComputerList.savedComputerIDs() != nil)
        // It has stopped if the phone has left another account before.
        if !computerClients.isEmpty { Task { [outbox = stores.outbox] in await outbox.start() } }
    }

    private func startOutbox() async {
        let stores = self.stores, outbox = stores.outbox
        outbox.hands.around = { [weak self] _ in self?.wordsForSending ?? .init() }
        _ = stores.outboxFollower
        if pages.phone { outbox.followApp() }
        await outbox.start()
        guard !Task.isCancelled else { return }
        if stores.written.hasJustBeenDamaged() { toasts.show(String(localized: .Chat.chatStoreDamaged)) }
        let rows = stores.agentFleet.load(computerKeys: computerClients.map(\.computer.peerPublicKeyHex))?.rows ?? []
        let chats = Dictionary(rows.compactMap { row in
            row.residence.flatMap { there in there.session.map { ($0, (fonso: row.agentId, harness: there.harness)) } }
        }, uniquingKeysWith: { first, _ in first })
        await OutboxFromBefore(messages: stores.places.outbox, posts: stores.places.roomPostOutbox, shares: stores.places.unknownRoomShares)
            .bring(to: outbox, chat: { chats[$0] }, putBack: { await stores.unsentDrafts.keep($0, for: $1) })
    }

    /// The names and the language for what the app says about messages that haven't arrived.
    private var wordsForSending: SendingRules.Around {
        let names = computerDisplayNames, fonsos = stores.agentCreatures.namesByAgentID
        let computers = computerClients.compactMap { entry in names.label(for: entry.computer.id).map { (entry.computer.id, $0) } }
        return .init(languages: Bundle.main.preferredLocalizations, device: UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone,
                     isOffline: isOffline, computers: Dictionary(uniqueKeysWithValues: computers), fonsos: fonsos)
    }

    /// Adds `computer`, which this phone has just been paired with, to the
    /// saved list, and reconnects to every computer. If an entry for it is
    /// there already, the new pairing takes that one's place in the list, and
    /// nothing learned under the old one counts for it. That is so even if the
    /// computer doesn't count as unpaired any more (`EndedPairings`): it can
    /// have taken a session as soon as it accepted, before the person said yes
    /// here. It starts from the current stored list. Returns the saved list.
    @discardableResult
    func addPairedComputer(_ computer: PairedComputer) async -> [PairedComputer] {
        guard !deletionGate.isDeleted else { return PairedComputerList.load() }
        AddComputerStore(folder: stores.places.addingComputers).isPairedAnew(computer.id, by: nil)
        var saved = PairedComputerList.load()
        if let place = saved.firstIndex(where: { $0.id == computer.id }) {
            // Saved without the old entry first: the list forgets what belongs
            // to a pairing when the pairing leaves it.
            saved.remove(at: place)
            persistPairedList(saved)
            saved.insert(computer, at: place)
            persistPairedList(saved)
        } else {
            persistPairedComputer(computer)
        }
        await applyConnectionSettings(account: FedSettings.load())
        return PairedComputerList.load()
    }

    /// Drops the session to the computer that accepted the proof. Its next
    /// dial uses the new App Attest key without disturbing other computers.
    func reconnectAfterProof(computerID: String) async {
        guard !deletionGate.isDeleted,
              let entry = computerClients.first(where: { $0.computer.id == computerID }) else { return }
        await entry.client.disconnect(initiator: .proof, cause: .unproven)
    }

    private func followPairingProofs() {
        link?.onPairingProofStored = { [weak self] key in
            await self?.reconnectAfterProof(computerID: HexEncoding.encode(key))
        }
    }

    /// Takes the names the account's signed device list gives the paired
    /// computers, so a computer that renamed itself shows its new name on
    /// every screen built from here on. Each computer's client keeps the name
    /// it was built with for its own messages until it is built again.
    func adoptAccountNames(from rows: [RdvRegistryRow]) {
        AppStores.current.accountRemovalOffers.read(rows, in: AccountClient().removalScope)
        guard let renamed = AccountComputers.renamed(paired: PairedComputerList.load(), rows: rows) else { return }
        persistPairedList(renamed)
        computerClients = computerClients.map { entry in
            renamed.first { $0.id == entry.computer.id }
                .map { ComputerClient(computer: $0, client: entry.client) } ?? entry
        }
        publishConnectionsComputers()
    }

    private func publishConnectionsComputers(transportReplaced: Bool = false) {
        let accountID = pairingAccount()
        let sources = !deletionGate.isDeleted && accountID == connectionsAccountID ? computerClients : []
        let paired = Set(PairedComputerList.load().map(\.id))
        if !accountID.isEmpty, accountID == connectionsAccountID, !deletionGate.isDeleted {
            stores.computerReadings.retain(only: paired.subtracting(EndedPairings.computers(stores.settings)), account: accountID)
        }
        bindApprovalStandings(sources.filter { paired.contains($0.computer.id) }, account: accountID)
        revokeObsoleteLeases(accountID: accountID, computers: sources)
        connections.updateComputers(sources.map {
            PermissionsComputer(id: $0.computer.id, name: $0.computer.name, client: $0.client)
        }, accountID: accountID, reread: transportReplaced)
        syncPairingLeases()
    }

    private func bindApprovalStandings(_ sources: [ComputerClient], account: String) {
        let clients = Dictionary(uniqueKeysWithValues: sources.compactMap { source in
            (source.client as? FedManagementClient).map { (source.computer.id, $0) }
        })
        let registry = stores.configConsentKeys
        registry.approvalStandings.bind(clients, account: account, registry: registry)
    }

    /// Revokes the leases a coming change makes obsolete. A pending
    /// write can reach its final check on a background thread before
    /// anything observing the change runs, so this is called synchronously
    /// before the account, a client or the paired list changes. The
    /// replacements are made later, by `syncPairingLeases()`.
    private func revokeObsoleteLeases(accountID: @autoclosure () -> String?,
                                                computers: @autoclosure () -> [ComputerClient]) {
        guard let pairingLeasesInstance else { return }
        pairingLeasesInstance.revokeObsolete(accountID: accountID(), computers: computers().map {
            .init(publicKey: $0.computer.id, client: $0.client)
        })
    }

    /// Binds the leases to the signed-in account and the paired computers
    /// Connections accepts as current sources. There are none while the
    /// account is being deleted.
    func syncPairingLeases() {
        guard let pairingLeasesInstance else { return }
        let accountID = deletionGate.isDeleted ? nil : pairingAccount()
        // Connections hears of a removal only after the app has waited for other work, and the client of a pairing that has ended can stand here
        // until then, also beside a new pairing with the same key.
        let eligible = Set(connections.computerIDs), saved = Set(PairedComputerList.load().filter(\.isComplete).map(\.id))
        let previous = pairingLeasesInstance.account
        pairingLeasesInstance.set(accountID: accountID, computers: computerClients.filter {
            guard eligible.contains($0.computer.id) else { return false }
            guard let client = $0.client as? FedManagementClient else { return true }
            return saved.contains($0.computer.id) && client.pairingLifetime.isCurrent
        }.map {
            .init(publicKey: $0.computer.id, client: $0.client)
        })
        syncFolderComputers(pairingLeasesInstance)
        syncCatalogComputers(pairingLeasesInstance)
        syncMailComputers(pairingLeasesInstance)
        syncBotLinks(pairingLeasesInstance)
        syncComputerVersions(pairingLeasesInstance)
        if previous !== pairingLeasesInstance.account || leasedAccountObservation == nil {
            observeLeasedAccount(pairingLeasesInstance)
        }
    }

    private func syncCatalogComputers(_ leases: PairingLeases) {
        guard let catalogInstance else { return }
        guard catalogAccount === leases.account else {
            // The next account must not see what this one has asked for.
            catalogInstance.stop()
            (self.catalogInstance, catalogAccount) = (nil, nil)
            return
        }
        catalogInstance.know(catalogComputers(leases))
    }

    private func syncMailComputers(_ leases: PairingLeases) {
        guard let mailsInstance else { return }
        guard mailsAccount === leases.account else { stopMail(); return }
        let observation = UUID()
        mailMachineObservation = observation
        let computers = withObservationTracking {
            catalogComputers(leases)
        } onChange: { [weak self, weak leases] in
            Task { @MainActor in
                guard let self, let leases, self.mailMachineObservation == observation else { return }
                self.syncMailComputers(leases)
            }
        }
        let signIns = Set(connections.computerIDs)
        mailsInstance.know(computers.map {
            .init(key: $0.id, machine: $0.machine, name: $0.name, signsIn: signIns.contains($0.id),
                  client: $0.client as? any MailConnection, isLive: $0.isLive)
        })
    }

    private func stopMail() {
        mailMachineObservation = UUID()
        mailsInstance?.stop()
        (mailsInstance, mailsAccount) = (nil, nil)
    }

    private func syncBotLinks(_ leases: PairingLeases) {
        guard let botLinksInstance else { return }
        guard botLinksAccount === leases.account, let accountID = leases.accountID else { stopBotLinks(); return }
        let names = computerDisplayNames
        botLinksInstance.know(computerClients.compactMap { computer in
            let key = computer.computer.id
            guard let lease = leases.lease(accountID: accountID, computerKey: key),
                  let client = lease.client as? FedManagementClient else { return nil }
            return .init(key: key, name: names.label(for: key) ?? computer.computer.name, client: client,
                         isLive: { lease.isLive && client.pairingLifetime.isCurrent })
        })
    }

    private func stopBotLinks() {
        botLinksInstance?.stop()
        (botLinksInstance, botLinksAccount) = (nil, nil)
    }

    private func syncComputerVersions(_ leases: PairingLeases) {
        guard let id = leases.accountID else { stopComputerVersions(); return }
        if computerVersionsAccount !== leases.account { stopComputerVersions() }
        guard let one = computerVersionsInstance else { return }
        let names = computerDisplayNames
        let ended = EndedPairings.computers(stores.settings)
        let saved = PairedComputerList.load().filter { $0.isComplete && !ended.contains($0.id) }
        one.know(saved.map { computer in
            let key = computer.id
            let lease = leases.lease(accountID: id, computerKey: key)
            let fed = lease?.client as? FedManagementClient
            return .init(key: key, name: names.label(for: key) ?? computer.name, client: fed,
                         isLive: { lease?.isLive == true && fed?.pairingLifetime.isCurrent == true })
        })
    }

    private func stopComputerVersions() {
        computerVersionsInstance?.forgetAccount()
        (computerVersionsInstance, computerVersionsAccount) = (nil, nil)
    }

    private func catalogComputers(_ leases: PairingLeases) -> [CatalogDriver.Computer] {
        let names = computerDisplayNames, machines = ComputerMachineIDs.load(), accountID = pairingAccount()
        // The saved list says who is paired. A computer whose client is being replaced stays, because the Catalog forgets everything about one
        // that goes, also an installation under way.
        let others = computerClients.filter { !($0.client is FedManagementClient) }.map(\.computer)
        return (PairedComputerList.load().filter(\.isComplete) + others).map { computer in
            let key = computer.id, name = names.label(for: key) ?? computer.name
            guard let entry = computerClients.first(where: { $0.computer.id == key }), let client = entry.client as? any CatalogConnection,
                  !deletionGate.isDeleted, (entry.client as? FedManagementClient)?.pairingLifetime.isCurrent != false else {
                return .init(id: key, name: name, machine: machines[key], client: nil, isLive: { false })
            }
            // What is installed there can be read without a lease. Only a change needs one.
            let pairing = (entry.client as? FedManagementClient)?.pairingLifetime
            let lease = leases.lease(accountID: accountID, computerKey: key).flatMap { $0.client === entry.client ? $0 : nil }
            return .init(id: key, name: name, machine: machines[key], client: client, lease: lease,
                         isLive: { lease?.isLive == true && pairing?.isCurrent != false })
        }
    }

    private func syncFolderComputers(_ leases: PairingLeases) {
        guard let folders = folderApprovalsInstance else { return }
        let accountID = pairingAccount()
        if folderApprovalsAccount !== leases.account {
            // A new signed-in account must not inherit the previous account's page or outstanding decisions.
            folders.know([])
            folderApprovalsAccount = leases.account
        }
        let names = computerDisplayNames
        folders.know(computerClients.compactMap { entry -> FolderDriver.Computer? in
            let key = entry.computer.id
            guard let client = entry.client as? FedManagementClient else { return nil }
            guard let binding = leases.lease(accountID: accountID, computerKey: key),
                  binding.client === client else { return nil }
            return .init(key: key, name: names.label(for: key) ?? entry.computer.name, client: client,
                         isLive: { binding.isLive && client.pairingLifetime.isCurrent })
        })
    }

    /// Revokes the store's account bindings as soon as the account changes.
    /// A credential change begins another account visit even when the paired
    /// computers and their clients have not changed.
    private func observeLeasedAccount(_ store: PairingLeases) {
        let lifetime = store.account
        let observation = UUID()
        leasedAccountObservation = observation
        withObservationTracking {
            _ = connections.accountVisit
            _ = pairingAccount()
        } onChange: { [weak self] in
            lifetime.revoke()
            Task { @MainActor in
                guard let self, self.leasedAccountObservation == observation else { return }
                self.syncPairingLeases()
            }
        }
    }

    private func persistPairedComputer(_ computer: PairedComputer) {
        var saved = PairedComputerList.load()
        if !saved.contains(where: { $0.id == computer.id }) {
            saved.append(computer)
            persistPairedList(saved)
        }
    }

    private func persistPairedList(_ saved: [PairedComputer]) {
        // Remove the old pairing before changing the pins. Its client can
        // stay in memory while the other computers disconnect.
        let keys = Set(saved.filter(\.isComplete).map(\.id))
        let account = pairingAccount()
        bindApprovalStandings(account == connectionsAccountID && !deletionGate.isDeleted
            ? computerClients.filter { keys.contains($0.computer.id) } : [], account: account)
        revokeObsoleteLeases(accountID: pairingAccount(),
            computers: computerClients.filter { keys.contains($0.computer.id) })
        #if DEBUG
        beforeSavingPairedListForTesting?()
        #endif
        PairedComputerList.save(saved)
        link?.pairingPins.replace(with: saved)
        pairingBatches.pinsDidChange()
        if !account.isEmpty { stores.computerReadings.retain(only: keys, account: account) }
        if let pairingLeasesInstance { syncComputerVersions(pairingLeasesInstance) }
    }

    @discardableResult
    func savePairingGrant(_ computer: PairedComputer, accountID: String) -> Bool {
        // Check the credential on the same actor turn that persists the pin.
        guard !deletionGate.isDeleted, !accountID.isEmpty, pairingAccount() == accountID else { return false }
        AddComputerStore(folder: stores.places.addingComputers).isPairedAnew(computer.id, by: nil)
        persistPairedComputer(computer)
        // The offering computer's watch still carries the other grants.
        if let link, !computerClients.contains(where: { $0.computer.id == computer.id }),
           let client = try? FedManagementClient(computer: computer, account: FedSettings.load(), link: link) {
            let entry = ComputerClient(computer: computer, client: client)
            retireConnectionModels()
            if computerClients.isEmpty {
                managementClient = client
                connectionsAccountID = accountID
            }
            computerClients.append(entry)
            publishConnectionsComputers()
            followSenderKeys(of: [entry], appending: true)
            followShareFacts(of: [entry], appending: true)
        }
        return true
    }

    /// Removes the computer with `key` from the saved list and reconnects to
    /// the computers left. Returns the saved list. With none left, the root
    /// leads to the pairing page (`RootViewController`), as it does at a launch
    /// without a computer.
    ///
    /// After the account was deleted the copies stay, and so does what the
    /// person hadn't sent: `AccountDeletedPage` promises that the phone keeps its data.
    @discardableResult
    func removePairedComputer(key: String, clearsCopies: Bool = true) async -> [PairedComputer] {
        var saved = PairedComputerList.load()
        if let computerKey = HexEncoding.decode(key) {
            // Keep the computer paired if secure cleanup fails; forgetting the
            // pin must not leave a usable App Attest reference behind.
            do { try PhoneAppAttestKeys.current.delete(computerKey: computerKey) }
            catch { return saved }
        }
        saved.removeAll { $0.id == key }
        persistPairedList(saved)
        if clearsCopies { await ChatCompositionCache.shared.forget(computer: key) }
        PeerAddressCache().forget(peerPublicKeyHex: key)
        await applyConnectionSettings(account: FedSettings.load())
        // The copies don't say which computer they came from. The remaining
        // computers' chats and boards load again when they're opened.
        if clearsCopies { await clearCopies() }
        return PairedComputerList.load()
    }

    /// The link to pair a computer over. With a computer paired, it is the
    /// link every computer's client shares (`link`). Before the first
    /// computer there is none, so one is made here and kept: the first-run
    /// flow reads the account's devices over its rendezvous socket. Saving
    /// the computer then replaces the transport (`applyConnectionSettings`),
    /// which closes that socket first.
    func linkForPairing() -> PhoneLink {
        if let link { return link }
        let made = PhoneLink(stateStoreNamespace: FedSettings.load().stateStoreNamespace, deletionGate: deletionGate)
        made.pairingPins.replace(with: PairedComputerList.load())
        link = made
        return made
    }

    /// Pairs with the computer whose code was scanned, also over the account
    /// when the code's addresses don't reach it.
    func qrPairingDialer() -> FedQRPairingDialer {
        let link = linkForPairing()
        return FedQRPairingDialer { try await FedManagementClient.pairingRendezvous(account: FedSettings.load(), link: link) }
    }

    func remotePairingOwner(account: FedSettings, phoneKey: String?) -> RemotePairingOwner? {
        let accountID = RemotePairingScope.accountID(account: account)
        guard !accountID.isEmpty, let phoneKey, let key = HexEncoding.decode(phoneKey), key.count == 32 else { return nil }
        let scope = RemotePairingScope(accountID: accountID, phoneKey: key)
        if let owner = remotePairingOwners[scope] { return owner }
        guard let dialer = try? FedRemotePairingDialer(phoneKey: key, rendezvous: { [weak self] connect in
            guard let self else { throw CancellationError() }
            return try await FedManagementClient.pairingRendezvous(
                account: FedSettings.load(), link: self.linkForPairing(), connect: connect, scope: scope)
        }) else { return nil }
        let owner = RemotePairingOwner(dialer: dialer)
        remotePairingOwners[scope] = owner
        return owner
    }

    private func checkPairingBatchReceipt(_ receipt: PairingBatchReceipt, accountID: String) async throws
        -> PairingBatchSnapshot.Target.State
    {
        let account = FedSettings.load()
        let link = linkForPairing()
        guard let pins = link.pairingPins.provider(accountID: accountID),
              let phoneKey = HexEncoding.decode(try await DeviceIdentity.staticPublicKeyHex()),
              pairingAccount() == accountID else {
            throw FedRemotePairingError.unavailable
        }
        let scope = RemotePairingScope(accountID: accountID, phoneKey: phoneKey)
        let dialer = try FedRemotePairingDialer(phoneKey: phoneKey, pairingPins: pins) { connect in
            try await FedManagementClient.pairingRendezvous(account: account, link: link, connect: connect, scope: scope)
        }
        return try await dialer.checkBatchStatus(receipt)
    }

    /// Applies edited connection settings and computers: disconnects any live
    /// client and replaces the transport. Screens use the new client from
    /// their next poll.
    ///
    /// The model behind the home screen's agents, asks and approval cards
    /// (`ProjectsViewModel`) is dropped too. It keeps the client it was built
    /// with and lives longer than any screen, so keeping it would leave the
    /// home screen reading the previous computer, or fixture data, while Rooms
    /// read the new one. Its polling is stopped first (`stopPolling()`), so it
    /// makes no further calls; the next use builds a new model on the new
    /// client.
    func applyConnectionSettings(account: FedSettings) async {
        guard !deletionGate.isDeleted else { return }
        // Drop unpaired sources before disconnecting. A reconnect to the same
        // paired key keeps pending writes while the active client is replaced.
        publishConnectionsComputers()
        retireConnectionModels()
        let pairingChanged = Set(computerClients.map(\.computer.id)) != Set(PairedComputerList.load().map(\.id))
        for computer in computerClients {
            await computer.client.disconnect(initiator: pairingChanged ? .pairing : .settings,
                                             cause: pairingChanged ? .pairingChanged : .settingsChanged)
        }
        // Every session just ended, so clear the cached consent keys before
        // installing the replacement clients.
        ConfigConsentKeyRegistry.shared.forgetAll()
        await link?.dropRendezvous()
        #if DEBUG
        await beforeReadingPairedListForTesting?()
        #endif
        guard !deletionGate.isDeleted else { return }
        // A batch can persist another grant while the old clients disconnect.
        let transport = Self.transport(account: account, computers: PairedComputerList.load(), reusing: link)
        // An open screen can ask for a model while disconnecting suspends.
        // That model still belongs to the old client, not the replacement.
        retireConnectionModels()
        managementClient = transport.client
        transportDescription = transport.description
        computerClients = transport.computers
        connectionsAccountID = pairingAccount()
        publishConnectionsComputers(transportReplaced: true)
        link = transport.link
        followSenderKeys(of: transport.computers)
        followShareFacts(of: transport.computers)
    }

    func quiesceDeletedAccount() async {
        guard deletionGate.isDeleted else { return }
        stopMail()
        stopBotLinks()
        stopComputerVersions()
        stores.computerReadings.clear()
        stores.updateRounds.clear()
        bindApprovalStandings([], account: "")
        revokeObsoleteLeases(accountID: nil, computers: [])
        if let quiescingDeletedAccount { await quiescingDeletedAccount.value; return }
        let task = Task {
            accountDeletion?.reset()
            connections.updateComputers([], accountID: nil)
            syncPairingLeases()
            retireConnectionModels()
            followSenderKeys(of: [])
            let shareListeners = shareFactListeners
            followShareFacts(of: [])
            await link?.dropRendezvous()
            for computer in computerClients { await computer.client.disconnectForAccountDeletion() }
            for listener in shareListeners { await listener.value }
            try? await refuseDeletedAccountQueues()
        }
        quiescingDeletedAccount = task
        await task.value
    }

    /// What this phone would lose if it were removed from its account now.
    func accountLosses(computer: String? = nil) async -> AccountLosses {
        let stores = AppStores.current
        await startAccountQueues?.value
        return await AccountLosses.read(from: stores, computer: computer)
    }

    /// Deletes everything of the account that no longer has this phone, and
    /// opens the way to the sign-in page.
    ///
    /// The latch stays closed until the last step, and every step can be
    /// repeated: an app that ended in between, or a step that failed, does the
    /// whole of it again. Calls that overlap share one attempt.
    func leaveRemovedAccount() async throws {
        if let leavingAccount { return try await leavingAccount.value }
        guard deletionGate.reason?.isRemoval == true else { return }
        let task = Task {
            // Counted before the senders stop: stopping marks every message as
            // one that can't be sent, and nothing may be gone yet.
            if deletionGate.losses == nil { deletionGate.keepLosses(await accountLosses().counts) }
            await quiesceDeletedAccount()
            let stores = AppStores.current
            try await stores.forgetAccount()
            try await leaveAccount { [weak self] in
                guard let self else { throw CancellationError() }
                // A page that closed meanwhile can have written once more.
                try await stores.forgetAccount(alsoPins: true)
                try await stores.forgetConnectionState(exceptFor: FedSettings.legacyPeerLabel)
                #if DEBUG
                try await beforeOpeningLatchForTesting?()
                #endif
            }
        }
        leavingAccount = task
        defer { leavingAccount = nil }
        try await task.value
    }

    func signInAfterAccountDeletion() async throws {
        guard deletionGate.reason == .accountDeleted else { return }
        try await leaveAccount()
    }

    /// The way out that a deleted account and a removed phone share: the keys,
    /// the pins and the identity go, then the latch opens. `beforeOpening` runs
    /// last while it's still closed.
    private func leaveAccount(beforeOpening: (() async throws -> Void)? = nil) async throws {
        let isRemoval = deletionGate.reason?.isRemoval == true
        await quiesceDeletedAccount()
        try await refuseDeletedAccountQueues()
        let signOut: AccountDeletionSignOut
        #if DEBUG
        signOut = deletionSignOutForTesting ?? liveDeletionSignOut()
        #else
        signOut = liveDeletionSignOut()
        #endif
        for pair in signOut.pairs() {
            if let key = HexEncoding.decode(pair.id) { try await signOut.forgetPeerName(key) }
            let remaining = await signOut.unpair(pair.id)
            guard !remaining.contains(where: { $0.id == pair.id }) else { throw FedFailure.storeUnavailable }
        }
        try loginModel?.restartAfterAccountDeletion()
        try signOut.forgetKeys()
        signOut.forgetPins()
        accountEmails?.forgetDeletedAccount()
        accountDeletion?.forgetDeletedAccount()
        AppStores.current.addedComputers.forget()
        addComputers.forget()
        pairingBatches.credentialsDidChange()
        for owner in remotePairingOwners.values {
            await owner.dialer.cancelOperation()
            await owner.retirement?.value
        }
        remotePairingOwners.removeAll()
        await shareDirectory?.pauseForAccountDeletion()

        // Keep the gate latched across all of the reset steps. If one fails,
        // retry from the Noise reset before allowing any enrollment to start.
        // A removed phone starts again under the usual name, as earlier builds
        // could name its connection state after a computer.
        let resetStore = try await linkForPairing().retireForAccountDeletion(
            startingAgainAs: isRemoval ? FedSettings.legacyPeerLabel : nil)
        try await signOut.resetIdentity(resetStore)
        try await beforeOpening?()

        let blank = Self.transport(account: FedSettings.load(), computers: [])
        computerClients = []
        connectionsAccountID = nil
        managementClient = blank.client
        transportDescription = blank.description
        link = blank.link
        deviceApprovalsInstance = nil
        deviceApprovalScreenInstance = nil
        await pairingStateStore.setPaired(false)
        shareDirectory?.resumeAfterAccountDeletion()
        deletionGate.finishSigningOut()
        quiescingDeletedAccount = nil
    }

    private func refuseDeletedAccountQueues() async throws {
        guard let startAccountQueues else { return }
        await startAccountQueues.value
        followSendingComputers()
        try await shareInbox?.refuseDeletedAccount()
        try ReviewServices.shared.outbox?.refuseDeletedAccount()
    }

    private func liveDeletionSignOut() -> AccountDeletionSignOut {
        AccountDeletionSignOut(pairs: { PairedComputerList.load() }, forgetPeerName: { key in
            let store = try await self.linkForPairing().stateStore()
            let localKey = try await DeviceKeys.x25519PrivateKey().publicKey.rawRepresentation
            _ = try await store.open(localPublicKey: localKey)
            try await store.forgetPeerMachineID(forResponderPublicKey: key)
        }, unpair: { await self.removePairedComputer(key: $0, clearsCopies: false) }, forgetPins: {
            PairedComputerList.forgetDeletedAccountTrust()
            FedSettings.forgetDeletedAccountTrust()
            DeviceApprovalModel.forgetDeletedAccount()
            AccountEmailStore().save(nil)
        }, forgetKeys: {
            try Self.forgetKeysOfDeletedAccount()
        }, resetIdentity: { stateStore in
            try await Self.resetDeletedAccountIdentity(stateStore: stateStore, shareRoot: ShareFolder.root())
        })
    }

    static func forgetKeysOfDeletedAccount() throws {
        // The tap key first, so that it's deleted even if deleting another key fails.
        try AppStores.current.configConsentKeys.tapKeys?.forget()
        try DeviceTokenStore().forgetDeletedAccount()
        try PushSealingKey.shared.forgetDeletedAccount()
        // Unpairing removed the rows it knew of. A paired list that couldn't be
        // read named none.
        try PushSenderKeyStore.shared.retain(only: [])
        try KeychainDeviceApprovalActionKeyStore().delete()
    }

    static func resetDeletedAccountIdentity(
        stateStore: FedSQLiteStateStore, shareRoot: URL?, keyStore: FedKeychainPrivateKeyStore = .init()
    ) async throws {
        _ = try await FedIdentityReset.replaceNoiseKey(keyStore: keyStore, stateStore: stateStore)
        // `keyStore` is always in the device's own keychain.
        try DeviceKeys.replaceCompanionKey(service: keyStore.service, calls: SystemKeychainCalls())
        if let shareRoot {
            // Only SubcFed's replay state is erased. Refused drafts and their
            // attachments are kept separately in the app's share folders.
            try await FedIdentityReset.eraseShareState(
                directory: FedShareDirectory(directoryURL: shareRoot), ledger: FedShareLedger(directoryURL: shareRoot))
        }
    }

    private func retireConnectionModels() {
        projectsInstance?.stopPolling()
        projectsInstance?.askEngine.retireAttachmentCache()
        projectsInstance = nil
        fleetInstance = nil
        // The rooms, quotas and flows models hold the clients they were built
        // with, which this change replaces, so each is rebuilt on its next use.
        roomsInstance = nil
        noticesInstance = nil
        quotasInstance = nil
        flowsInstance = nil
        // The secrets models hold the clients they were built with too, and
        // the home resolved over them, so both are rebuilt on their next use.
        secretsHomeInstance = nil
        secretsInstance = nil
    }

    #if DEBUG
    /// Exercises the same observable identity transition without opening a transport.
    func replaceFixtureClientForTesting(_ client: any ManagementClient) {
        precondition(computerClients.isEmpty)
        retireConnectionModels()
        managementClient = client
    }
    #endif

    /// Starts sending the shares the share sheet leaves for the app, through
    /// whichever paired computers are current when each is tried. Once.
    func startShareInbox() {
        guard shareInbox == nil else { return }
        let importer = ShareInboxImporter(
            root: ShareFolder.root(),
            outbox: stores.outbox,
            isPaired: { [weak self] computer in self?.computerClients.contains { $0.computer.id == computer } == true },
            onShareRefused: { [weak self] text in self?.toasts.show(text) })
        shareInbox = importer
        importer.deletionGate = deletionGate
        importer.start()
    }

    /// Tells the share directory which computers are paired now, and follows
    /// each live client's share facts (`FedManagementClient.shareFacts`) for
    /// as long as this transport lasts: each new session, and each new set of
    /// learned addresses, refreshes the share sheet's snapshot.
    func followShareFacts(of computers: [ComputerClient], appending: Bool = false) {
        if !appending {
            for listener in shareFactListeners { listener.cancel() }
            shareFactListeners = []
        }
        guard let publisher = shareDirectory else { return }
        let ids = (appending ? computerClients : computers).map(\.computer.id)
        let generation = try? deletionGate.activeGeneration()
        Task { @MainActor [deletionGate] in
            guard generation == (try? deletionGate.activeGeneration()) else { return }
            await publisher.paired(ids)
        }
        shareFactListeners += computers.map { entry in
            let client = entry.client
            let computerID = entry.computer.id
            return Task { @MainActor in
                for await _ in client.shareFactsChanged {
                    var facts = await client.shareFacts()
                    let module = ModuleRoutedClient.sessionReaderModule
                    if let limit = await client.installedSessionUploadPayloadLimit(module: module),
                       let declaration = try? FedSharePayloadDeclaration(
                            module: module, method: FedOperation.uploadChunk.rawValue, maxBytes: limit) {
                        facts.payloadDeclarations = [declaration]
                    } else {
                        facts.payloadDeclarations = []
                    }
                    await publisher.learned(facts, forComputer: computerID)
                }
            }
        }
    }

    /// Ends the listeners of the previous transport's clients and starts one
    /// for each of `computers`: each new session a client installs runs a
    /// sender key sync for its computer through that same client, and reads
    /// (and when needed registers) this phone's consent key on that computer
    /// (`ConfigConsentKeyRegistry`), whose facts are dropped again when that
    /// session ends. Fixture transports have no computer clients, so they get
    /// neither.
    ///
    /// The sync runs in a child task of the listener, so a burst of sessions
    /// never queues behind one sync (`PushSenderKeySync` folds them into one
    /// more run), and ending the listener cancels a sync still going.
    /// Cancelling between storing the keys and acknowledging them is safe:
    /// keys are stored before anything is acknowledged.
    func followSenderKeys(of computers: [ComputerClient], appending: Bool = false) {
        if !appending {
            for listener in senderKeyListeners { listener.cancel() }
            senderKeyListeners = []
        }
        let sync = senderKeySync
        senderKeyListeners += computers.map { entry in
            let client = entry.client
            let computerID = entry.computer.id
            return Task {
                await ConfigConsentKeyRegistry.shared.followSessions(computerID: computerID, client: client) {
                    await sync.sync(computerID: computerID, client: client)
                }
            }
        }
    }

    /// Has every paired computer told the phone's new sealing key. Replacing the
    /// key ends the sessions, and each new one tells its computer anyway, but a
    /// session can have begun before the replacement was finished. The sync folds
    /// both into one run.
    ///
    /// Ended with the listeners when the transport is replaced, because a client
    /// that was discarded must not dial again.
    func sealingKeyWasReplaced() {
        guard !deletionGate.isDeleted else { return }
        let sync = senderKeySync
        let computers = computerClients.map { (id: $0.computer.id, client: $0.client as any ManagementClient) }
        senderKeyListeners.append(Task { await sync.syncAll(computers) })
    }

    /// Lifts the transport's store-loss fence after a completed enrollment.
    ///
    /// A device whose key outlives its federation state is refused before it
    /// reaches the network, because dialling would leak quota against a
    /// watermark it cannot produce. Enrollment is the ceremony that answers
    /// that, so the transport is told here.
    func enrollmentDidComplete(enrollmentID: String) async {
        // Through every computer's client, so the fence is lifted for each
        // computer the phone dials.
        for computer in computerClients {
            await computer.client.acknowledgeReenrollment(enrollmentID: enrollmentID)
        }
    }

    /// Drops every computer's live session, and the shared rendezvous socket,
    /// after this device's credential changes.
    ///
    /// Enrollment replaces the device token, and the token carries the account
    /// this device belongs to. Each client reads it once when it builds a
    /// session and then reuses that session while it stays healthy, so without
    /// this a device that just enrolled keeps authenticating as whoever it used
    /// to be, and the new credential sits unused until the app restarts.
    ///
    /// That failure is silent and reads as the enrollment not having worked:
    /// the screen shows the same unreachable computers for the same reason as
    /// before.
    func credentialDidChange() async {
        // Retire decisions for the old account before disconnecting can suspend.
        publishConnectionsComputers()
        pairingBatches.credentialsDidChange()
        guard !computerClients.isEmpty else { return }
        for computer in computerClients {
            await computer.client.disconnect(initiator: .enrollment, cause: .enrollmentChanged)
        }
        // The rendezvous socket authenticated with the old credential.
        await link?.dropRendezvous()
        transportDescription = String(localized: .Pairing.lineAgain)
    }

    /// Follows the device's network path for as long as the app runs.
    func watchNetworkPath() async {
        for await event in NetworkPathObserver.changes() {
            if isOffline == event.satisfied {
                isOffline = !event.satisfied
                stores.outbox.wordsMayHaveChanged()
                if !isOffline { addComputersInstance?.networkCameBack() }
            }
            await networkPathChanged(event)
        }
    }

    /// Reacts to a network hop (WiFi ↔ cellular): drops the live sessions AND
    /// the rendezvous client so the next call re-runs the whole construction
    /// on the new path — fresh mirror, fresh single-use relay grant — instead
    /// of timing out on a dead socket or redeeming an expired grant.
    ///
    /// The first path the observer reports is where the device already is,
    /// and the sessions launch opens run on it, so it drops nothing. Treating
    /// it as a hop closed the first session about 50 ms after it opened, and
    /// the launch's first call lost its reply even though the computer had
    /// run it.
    func networkPathChanged(_ event: NetworkPathEvent) async {
        guard !computerClients.isEmpty else { return }
        if event.isHop {
            for computer in computerClients { await computer.client.networkPathDidChange() }
            await link?.dropRendezvous()
            transportDescription = String(localized: event.satisfied ? .Pairing.lineAgain : .Pairing.lineOffline)
        } else if !event.satisfied {
            transportDescription = String(localized: .Pairing.lineOffline)
        }
    }

    /// Reflects the live session's connected path in the transport bar (the
    /// surfaces poll every few seconds; this rides the same cadence from
    /// RootView). "Via relay" is the normal, healthy off-WiFi state.
    func refreshTransportPath() async {
        guard let live = managementClient as? FedManagementClient else { return }
        // A dial in progress wins over the last connected path: while the app is
        // waiting for the computer to arrive on the relay, saying so beats showing
        // the previous session's route as though it were still live.
        let dialStatus = await live.dialStatus
        if let dialStatus {
            transportDescription = dialStatus
            return
        }
        let (snapshot, _) = await live.currentConnection()
        guard let path = snapshot.connectedVia else {
            if snapshot.isReady {
                transportDescription = String(localized: .Pairing.lineConnected)
                return
            }
            // A dial held back for the computer's handshake limit is a short wait with
            // a known end, not a computer that cannot be found.
            transportDescription = await live.lastDialPaced
                ? HandshakePacingError.readerMessage
                : String(localized: .Pairing.lineConnecting)
            return
        }
        transportDescription = Self.liveTransportDescription(path: path)
    }

    /// How the connection runs, for a person. The addresses and the reason why no direct way was found stand in Diagnostics.
    static func liveTransportDescription(path: FedManagementClient.ConnectionPath) -> String {
        let words: LocalizedStringResource = switch path {
        case .lanDirect: .Pairing.lineConnectedHere
        case .wanDirect: .Pairing.lineConnectedInternet
        case .relay: .Pairing.lineConnectedRelay
        }
        return String(localized: words)
    }

    /// What the app connects through: the client the screens read, and every
    /// paired computer's client with the link they share.
    struct Transport {
        let client: any ManagementClient
        let description: String
        let link: PhoneLink?
        let computers: [ComputerClient]
    }

    /// A live client for every complete saved computer, once per key, all
    /// sharing one `PhoneLink`. The first (`PairedComputerList.primary(of:)`)
    /// is the fallback client where nothing names a computer; fixtures when
    /// there is none.
    ///
    /// `reusing` is the link the previous transport used. It is kept while
    /// it serves the same identity namespace, so the process holds one
    /// transport state store per folder for its whole life: SubcFed locks
    /// that folder while a store has it open, and a client of the previous
    /// transport, which a screen can hold until its next poll, keeps the
    /// previous store open. A second store for the folder would be refused,
    /// and every computer would look unreachable until the first one closed.
    static func transport(
        account: FedSettings, computers: [PairedComputer], reusing previous: PhoneLink? = nil
    ) -> Transport {
        let link = previous.flatMap { $0.stateStoreNamespace == account.stateStoreNamespace ? $0 : nil }
            ?? PhoneLink(stateStoreNamespace: account.stateStoreNamespace)
        link.pairingPins.replace(with: computers)
        var seen = Set<String>()
        let clients = computers
            .filter { $0.isComplete && seen.insert($0.id).inserted }
            .compactMap { computer in
                (try? FedManagementClient(computer: computer, account: account, link: link))
                    .map { ComputerClient(computer: computer, client: $0) }
            }
        guard let first = clients.first else {
            // The link is kept even with no computer, so pairing the next
            // one reuses its store (`linkForPairing()`).
            return Transport(
                client: FixtureManagementClient(), description: String(localized: .Pairing.lineNoComputer),
                link: link, computers: [])
        }
        return Transport(
            client: first.client, description: String(localized: .Pairing.lineConnecting),
            link: link, computers: clients)
    }

    #if DEBUG
    /// A fixture transport whose asks change on a schedule, standing in for a
    /// live daemon so the live-update reactions can be watched on a simulator:
    /// a thread append, a withdrawal, and a newly arrived ask.
    static func fixtureLiveDemo() -> AppEnvironment {
        AppEnvironment(
            managementClient: FixtureManagementClient(liveDemo: true),
            transportDescription: "fixtures (live-update demo)",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            // Paired by fixture, like everything else here. Deriving it from a
            // provisioned peer would ask whether a real computer is configured, which
            // no part of this demo talks to — so a simulator that had never been
            // pointed at one showed the pairing flow instead, and the demo could
            // only be watched on a machine that had already been set up by hand.
            pairingStateStore: InMemoryPairingStateStore(paired: true))
    }
    #endif
}
