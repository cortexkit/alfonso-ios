import Foundation
import Observation

/// A visit lasts through child pages and backgrounding. Only the installed
/// package watches and polls pause when the app leaves the foreground.
@MainActor @Observable final class CatalogSessionModel {
    enum Selection: Hashable {
        case package(CatalogPackageID)
        case directory(Int)
    }

    private let accountID: String
    private let profileStore: UserProfileStore
    private let readers: CatalogSession
    private let installed: CatalogInstalledStore
    private let machineIDs: () -> [String: String]
    private var reviewStore: CatalogReviewStore?
    private(set) var reviewDecision: CatalogReviewDecisionModel?
    /// The shared automatic package updates switch above the filters.
    let autoUpdates: CatalogAutoUpdatesModel

    private(set) var filter: CatalogFilter = .all
    var query = ""
    private(set) var scrollOffset: CGFloat = 0
    private(set) var selection: Selection?
    private(set) var directoryEligible = false
    private(set) var directoryState: CatalogDirectoryState = .off
    private(set) var browse: CatalogBrowseResult?
    private(set) var refreshingBrowse = false
    private var computerKeys: [String] = []
    private var computerNames: [String: String] = [:]
    private var fleet: [AgentFleetRow] = []
    private var fleetNames: (agents: [String: String], projects: [String: String])?
    @ObservationIgnored private var bindings: [ObjectIdentifier] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var publicRead: Task<Void, Never>?
    @ObservationIgnored private var directoryRead: Task<Void, Never>?
    @ObservationIgnored private var directoryReset: Task<Void, Never>?

    init(accountID: String, profileStore: UserProfileStore, readers: CatalogSession = .init(),
         installed: CatalogInstalledStore = .init(), machineIDs: @escaping () -> [String: String] = { ComputerMachineIDs.load() },
         makeRequestKey: @escaping () -> String = { UUID().uuidString }) {
        self.accountID = accountID
        self.profileStore = profileStore
        self.readers = readers
        self.installed = installed
        self.machineIDs = machineIDs
        autoUpdates = CatalogAutoUpdatesModel(makeRequestKey: makeRequestKey)
    }

    isolated deinit { stop() }

    var canOfferDirectory: Bool { directoryEligible && filter == .plugins }
    var directoryEnabled: Bool { directoryState != .off }
    var names: CatalogUseNames {
        let pairedMachineIDs = computerKeys.isEmpty ? [:] : machineIDs()
        if let fleetNames {
            return .init(agents: fleetNames.agents, projects: fleetNames.projects,
                         computers: computerNames, machineIDs: pairedMachineIDs)
        }
        return .init(fleet: fleet, computers: computerNames, machineIDs: pairedMachineIDs)
    }

    func updateFleetNames(agents: [String: String], projects: [String: String]) {
        guard started, !closed, fleetNames?.agents != agents || fleetNames?.projects != projects else { return }
        fleetNames = (agents, projects)
    }
    var content: CatalogListContent {
        .init(browse: browse, snapshots: installed.snapshots, computerKeys: computerKeys)
    }

    func start(computers: [CatalogInstalledStore.Computer] = [], computerNames: [String: String] = [:],
               fleet: [AgentFleetRow] = []) {
        guard !started, !closed else { return }
        reviewStore?.attachInstalled(installed, accountID: accountID)
        connectAutoUpdates()
        started = true
        update(computers: computers, computerNames: computerNames, fleet: fleet)
        observeProfile()
        refreshBrowse()
    }

    func setForeground(_ foreground: Bool) {
        autoUpdates.setForeground(foreground)
        installed.setForeground(foreground)
    }

    func update(computers: [CatalogInstalledStore.Computer], computerNames: [String: String], fleet: [AgentFleetRow]) {
        guard started, !closed else { return }
        let keys = computers.map(\.publicKey)
        var pairedNames: [String: String] = [:]
        for key in keys { pairedNames[key] = computerNames[key] ?? "" }
        reviewDecision?.pairedNamesWillChange(to: pairedNames)
        let clientIDs = computers.map(\.clientID)
        if computerKeys != keys || bindings != clientIDs {
            autoUpdates.pairingWillChange()
            // Rebind before ending the previous run so unchanged key/client pairs retain stale evidence.
            installed.bind(computers: computers, accountID: accountID)
            computerKeys = keys
            bindings = clientIDs
        }
        if self.computerNames != pairedNames { self.computerNames = pairedNames }
        if self.fleet != fleet { self.fleet = fleet }
    }

    @discardableResult
    func refreshBrowse() -> Task<Void, Never>? {
        guard started, !closed, publicRead == nil else { return nil }
        refreshingBrowse = true
        let reader = readers.publicReader
        let read = Task { [weak self] in
            let result = await reader.refresh()
            guard !Task.isCancelled, let self else { return }
            browse = result
            refreshingBrowse = false
            publicRead = nil
        }
        publicRead = read
        return read
    }

    func setFilter(_ filter: CatalogFilter) {
        guard self.filter != filter, !closed else { return }
        self.filter = filter
        if filter != .plugins { turnDirectoryOff() }
    }

    func rememberScroll(_ offset: CGFloat) {
        if !closed { scrollOffset = offset }
    }

    func select(_ target: Selection) -> Bool {
        guard started, !closed else { return false }
        switch target {
        case .package(let id): guard package(id) != nil || pendingReviewLink(for: id) != nil else { return false }
        case .directory(let index): guard directoryEntry(index) != nil else { return false }
        }
        if target != selection {
            reviewDecision?.close()
            reviewDecision = nil
        }
        selection = target
        return true
    }

    func package(_ id: CatalogPackageID) -> CatalogPackageRow? { content.packages.first { $0.id == id } }

    func useReviewStore(_ store: CatalogReviewStore) {
        guard !started, !closed else { return }
        reviewStore = store
    }

    var pendingReviewLinks: [CatalogReviewStore.Link] { reviewStore?.links(accountID: accountID) ?? [] }
    var reviewAccountLifetime: CatalogReviewLifetime? { reviewStore?.accountLifetime }

    func pendingReviewLink(for package: CatalogPackageID) -> CatalogReviewStore.Link? {
        pendingReviewLinks.first { $0.package == package }
    }

    func pendingReview(for package: CatalogPackageID) -> CatalogReviewStore.Pending? {
        reviewStore?.pending(for: package, accountID: accountID)
    }

    func pendingChange(for package: CatalogPackageID) -> CatalogReviewRequest.Change? {
        reviewStore?.pendingChange(for: package, accountID: accountID)
    }

    func hasReviewNotice(for package: CatalogPackageID) -> Bool {
        reviewStore?.notice(for: package, accountID: accountID) != nil
    }

    func reviewOffer(for package: CatalogPackageID) -> CatalogReviewOffer? {
        guard let reviewStore, !closed, !reviewStore.suppressesOffer(for: package) else { return nil }
        var readers: [CatalogReviewOffer.Reader] = []
        for (key, clientID) in zip(computerKeys, bindings) {
            guard let binding = reviewStore.binding(accountID: accountID, computerKey: key),
                  binding.installed.clientID == clientID else { return nil }
            let installedBinding = binding.installed
            readers.append(.init(binding: installedBinding, snapshot: installed.snapshots[key], support: installed.reviewSupport[installedBinding]))
        }
        return CatalogReviewOffer.select(package: package, browse: browse, readers: readers, barrier: reviewStore.barrier(for: package))
    }

    func approvalOffer(for version: CatalogInstalledVersion.ID, on key: String) -> CatalogReviewOffer? {
        guard let reviewStore, !closed, !reviewStore.suppressesOffer(for: version.package),
              let index = computerKeys.firstIndex(of: key),
              let binding = reviewStore.binding(accountID: accountID, computerKey: key)?.installed,
              bindings[index] == binding.clientID else { return nil }
        let reader = CatalogReviewOffer.Reader(binding: binding, snapshot: installed.snapshots[key],
                                               support: installed.reviewSupport[binding])
        return CatalogReviewOffer.approval(of: version, reader: reader, barrier: reviewStore.barrier(for: version.package))
    }

    func reviewModel(for link: CatalogReviewStore.Link) -> CatalogReviewDecisionModel? {
        guard !closed, let reviewStore else { return nil }
        if let reviewDecision, reviewDecision.link.package == link.package, reviewDecision.state != .closed {
            return reviewDecision
        }
        reviewDecision?.close()
        let model = CatalogReviewDecisionModel(accountID: accountID, link: link, store: reviewStore, browse: { [weak self] in
            self?.browse
        }, computerNames: { [weak self] in
            self?.names.computers ?? [:]
        }, reader: { [weak self] binding, support in
            let key = binding.installed.computerKey
            let snapshot: CatalogInstalledSnapshot?
            if let self, let index = computerKeys.firstIndex(of: key), bindings[index] == binding.installed.clientID {
                snapshot = installed.snapshots[key]
            } else { snapshot = nil }
            return .init(binding: binding.installed, snapshot: snapshot, support: support)
        })
        reviewDecision = model
        return model
    }

    func directoryEntry(_ index: Int) -> CatalogDirectoryEntry? {
        guard canOfferDirectory, case .loaded(let entries) = directoryState, entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    @discardableResult
    func setDirectoryEnabled(_ enabled: Bool) -> Task<Void, Never>? {
        guard enabled else { turnDirectoryOff(); return nil }
        guard directoryState == .off else { return nil }
        return fetchDirectory()
    }

    @discardableResult
    func retryDirectory() -> Task<Void, Never>? {
        guard directoryState == .failed else { return nil }
        return fetchDirectory()
    }

    private func fetchDirectory() -> Task<Void, Never>? {
        guard started, !closed, canOfferDirectory else { return nil }
        directoryState = .loading
        let reader = readers.directoryReader
        let reset = directoryReset
        let read = Task { [weak self] in
            // An opt-out reset must complete before a later opt-in can start a new read.
            await reset?.value
            guard !Task.isCancelled else { return }
            let result = await reader.refresh()
            guard !Task.isCancelled, let self else { return }
            directoryState = result
            directoryRead = nil
        }
        directoryRead = read
        return read
    }

    private func turnDirectoryOff() {
        if case .directory = selection { selection = nil }
        guard directoryState != .off else { return }
        directoryState = .off
        directoryRead?.cancel()
        directoryRead = nil
        let reader = readers.directoryReader
        let earlierReset = directoryReset
        directoryReset = Task {
            await earlierReset?.value
            await reader.reset()
        }
    }

    /// Whether the list shows the shared automatic updates switch: only paired
    /// computers can report or change it.
    var showsAutoUpdates: Bool { started && !closed && !computerKeys.isEmpty }

    private func connectAutoUpdates() {
        installed.didReadAutoUpdates = { [weak self] binding, setting in
            guard let self, !closed, binding.accountID == accountID else { return }
            autoUpdates.absorb(setting, reportedBy: binding.computerKey)
        }
        installed.didChangeAutoUpdatesSources = { [weak self] in
            guard let self, !closed else { return }
            autoUpdates.sourcesDidChange()
        }
        autoUpdates.connect(sources: { [weak self] in
            self?.autoUpdatesSources() ?? []
        }, writer: { [weak self] in
            self?.autoUpdatesWriter(for: $0)
        }, refresh: { [weak self] in
            guard let self, started, !closed else { return }
            installed.refreshInstalled(accountID: accountID)
        })
    }

    private func autoUpdatesSources() -> [CatalogAutoUpdatesModel.Source] {
        guard started, !closed else { return [] }
        return zip(computerKeys, bindings).map { key, clientID in
            let binding = CatalogInstalledBinding(accountID: accountID, computerKey: key, clientID: clientID)
            return .init(binding: binding, snapshot: installed.snapshots[key],
                         offersWrite: installed.autoUpdatesWritable[binding] == true)
        }
    }

    /// The account's live binding to the exact client the installed reads used.
    /// It is revoked synchronously before an account, pairing or client change.
    private func autoUpdatesWriter(for target: CatalogInstalledBinding) -> CatalogAutoUpdatesModel.Writer? {
        guard started, !closed, target.accountID == accountID,
              let index = computerKeys.firstIndex(of: target.computerKey), bindings[index] == target.clientID,
              let binding = reviewStore?.binding(accountID: accountID, computerKey: target.computerKey),
              binding.installed == target, binding.isLive else { return nil }
        return .init(client: binding.client, isLive: { binding.isLive })
    }

    private func observeProfile() {
        guard !closed else { return }
        let eligible = withObservationTracking {
            let hasRead = profileStore.hasRead
            let offline = profileStore.offline
            let savviness = profileStore.profile?.user.computerSavviness
            return hasRead && !offline && (savviness == 2 || savviness == 3)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeProfile() }
        }
        if directoryEligible != eligible { directoryEligible = eligible }
        if !eligible { turnDirectoryOff() }
    }

    func stop() {
        guard !closed else { return }
        reviewDecision?.close()
        closed = true
        reviewDecision = nil
        autoUpdates.stop()
        installed.didReadAutoUpdates = nil
        installed.didChangeAutoUpdatesSources = nil
        reviewStore?.detachInstalled(installed)
        turnDirectoryOff()
        publicRead?.cancel()
        publicRead = nil
        installed.stop()
        directoryEligible = false
        refreshingBrowse = false
        browse = nil
        selection = nil
        filter = .all
        query = ""
        scrollOffset = 0
        computerKeys = []
        computerNames = [:]
        fleet = []
        fleetNames = nil
        bindings = []
    }
}

/// The account's shared automatic package updates setting. Each computer
/// reports the setting of the registry it follows, a shared fleet's or its
/// own when it is standalone, with the log position of that registry's last
/// change. Positions are compared only within one registry, where the newest
/// wins. Once seen during this visit, a newer position is never replaced by an
/// older read, a replayed reply or a late one, even after the computer that
/// reported it stops answering.
@MainActor @Observable final class CatalogAutoUpdatesModel {
    enum Status: Equatable {
        case unavailable, checking, changedElsewhere, unconfirmed, notChanged, notReady, declined, checkUnavailable

        var line: String {
            switch self {
            case .unavailable: String(localized: .Catalog.catSwitchUnavailable)
            case .checking: String(localized: .Catalog.catSwitchChecking)
            case .changedElsewhere: String(localized: .Catalog.catSwitchChangedElsewhere)
            case .unconfirmed: String(localized: .Catalog.catSwitchUnconfirmed)
            case .notChanged: String(localized: .Catalog.catSwitchNotChanged)
            case .notReady: String(localized: .Catalog.catSwitchNotReady)
            case .declined, .checkUnavailable: "\(String(localized: .Catalog.catSwitchNotChanged)) \(VerificationWords.incomplete)"
            }
        }
    }

    /// The log a setting's positions belong to: a shared fleet's, or one
    /// standalone computer's own. Positions from different registries are
    /// never compared, even when they are equal.
    enum Registry: Hashable {
        case fleet(String)
        case standalone(computerKey: String)

        init(_ setting: CatalogAutoUpdates, reportedBy computerKey: String) {
            if let fleet = setting.fleet {
                self = .fleet(fleet)
            } else {
                self = .standalone(computerKey: computerKey)
            }
        }
    }

    /// The revision a tap would change, its registry, and the computer it
    /// would be sent to. Capture it when drawing the switch: a tap carrying an
    /// earlier token, from before a newer read, a failed attempt, a pairing
    /// change or a return to the foreground, does nothing.
    struct Token: Hashable {
        let setting: CatalogAutoUpdates
        let target: CatalogInstalledBinding
        let registry: Registry
        fileprivate let epoch: UInt64

        /// Lets a page key a retained view by the exact token it was drawn with.
        func hash(into hasher: inout Hasher) {
            hasher.combine(setting.on)
            hasher.combine(setting.logPosition)
            hasher.combine(setting.fleet)
            hasher.combine(target)
            hasher.combine(registry)
            hasher.combine(epoch)
        }
    }

    struct Display: Equatable {
        /// Nil while the setting is unknown, so the panel never shows a false Off.
        let on: Bool?
        let status: Status?
        /// Present only while a tap may send a change.
        let token: Token?
    }

    /// One paired computer, in paired order.
    struct Source {
        let binding: CatalogInstalledBinding
        let snapshot: CatalogInstalledSnapshot?
        let offersWrite: Bool
    }

    /// The client a write goes to, and the check run just before its frame is written.
    struct Writer {
        let client: any ManagementClient & AnyObject
        let isLive: @Sendable () -> Bool
    }

    private enum Newest: Equatable {
        case setting(CatalogAutoUpdates)
        /// Two different settings were reported at the same log position.
        case conflict(position: Int)
    }

    private struct Revision: Equatable {
        let registry: Registry
        let setting: CatalogAutoUpdates
    }

    /// What a tap could send, apart from the token's epoch.
    private struct Offer: Equatable {
        let setting: CatalogAutoUpdates
        let target: CatalogInstalledBinding
        let registry: Registry
    }

    /// The newest setting per registry, including what the paired computers
    /// report now, and the registries they report.
    private struct View {
        var newest: [Registry: Newest]
        var visible: Set<Registry> = []
    }

    private enum Phase {
        case idle
        /// Waiting for the write to `Token.target` to be answered.
        case sending(Token)
        /// Saved at `position` in the registry; waiting for a current read to report it.
        case settling(Registry, position: Int)
        case failed(Status)
    }

    private let makeRequestKey: () -> String
    @ObservationIgnored private var sources: () -> [Source] = { [] }
    @ObservationIgnored private var writer: (CatalogInstalledBinding) -> Writer? = { _ in nil }
    @ObservationIgnored private var refresh: () -> Void = {}
    private var newest: [Registry: Newest] = [:]
    /// A revision a computer refused as out of date (`setting_changed`). No
    /// tap is offered against it again; a read reporting anything else
    /// replaces it on the switch.
    private var refused: Revision?
    private var phase = Phase.idle
    private var epoch: UInt64 = 0
    /// The revision and target last found sendable. Losing it moves `epoch`.
    @ObservationIgnored private var lastOffer: Offer?
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private var operation = UUID()
    /// Revoked when a newer setting is seen or the pairing or foreground
    /// changes, so a write still waiting for its connection is never sent.
    @ObservationIgnored private var lease: CatalogReviewLifetime?
    @ObservationIgnored private var acting: Task<Void, Never>?

    init(makeRequestKey: @escaping () -> String) {
        self.makeRequestKey = makeRequestKey
    }

    isolated deinit {
        lease?.revoke()
        acting?.cancel()
    }

    func connect(sources: @escaping () -> [Source], writer: @escaping (CatalogInstalledBinding) -> Writer?,
                 refresh: @escaping () -> Void) {
        self.sources = sources
        self.writer = writer
        self.refresh = refresh
    }

    var display: Display {
        let sources = sources()
        let view = Self.view(of: sources, remembered: newest)
        let status: Status?
        var busy = false
        switch phase {
        case .idle: status = nil
        case .sending:
            status = .checking
            busy = true
        case .settling(let registry, let position):
            if Self.isSettled(registry, at: position, newest: view.newest, sources: sources) {
                status = nil
            } else {
                status = .checking
                busy = true
            }
        case .failed(let failure): status = failure
        }
        // Computers following different registries don't share one setting,
        // so there is no single value to show or change.
        guard view.visible.count <= 1 else {
            return Display(on: nil, status: busy ? .checking : .unavailable, token: nil)
        }
        guard case let (registry, shown)? = Self.shown(in: view, sources: sources) else {
            // The computer's own reply proves the saved value while the re-read is on its way.
            if busy, case .settling(let saving, let position) = phase, view.visible.isSubset(of: [saving]),
               case .setting(let saved)? = view.newest[saving], saved.logPosition == position {
                return Display(on: saved.on, status: .checking, token: nil)
            }
            return Display(on: nil, status: status ?? .unavailable, token: nil)
        }
        let offerable = !busy && refused != Revision(registry: registry, setting: shown)
        let offer = offerable ? self.offer(in: view, sources: sources) : nil
        return Display(on: shown.on, status: status, token: offer.map {
            Token(setting: $0.setting, target: $0.target, registry: $0.registry, epoch: epoch)
        })
    }

    /// Records a setting a read or a confirmed write reported, under the
    /// registry it names or, for a standalone computer, that computer's own.
    func absorb(_ setting: CatalogAutoUpdates, reportedBy computerKey: String) {
        let registry = Registry(setting, reportedBy: computerKey)
        var next = newest[registry]
        Self.merge(setting, into: &next)
        guard next != newest[registry] else { return }
        newest[registry] = next
        if case .sending = phase { lease?.revoke() }
    }

    func setForeground(_ value: Bool) {
        guard value != foreground else { return }
        foreground = value
        advance()
    }

    func pairingWillChange() { advance() }

    /// Stops a write still waiting to leave the phone once its target no
    /// longer currently reports the tapped revision, or no longer offers the
    /// change: a malformed or missing setting, a failed read, a watch notice,
    /// a connection or availability change. A write already sent is still
    /// followed to its answer.
    ///
    /// Also ends a saved change's pending state as soon as a current read
    /// confirms it, so a later outage or rebind can't bring back the saved
    /// value with "Checking the setting…". And once the switch can no longer
    /// send the revision it last offered, every token drawn for it is
    /// retired, even if the same revision becomes sendable again later.
    func sourcesDidChange() {
        let sources = sources()
        if case .sending(let token) = phase, lease?.isLive == true {
            let target = sources.first { $0.binding == token.target }
            let stillOffered = target.map { $0.offersWrite && Self.reports(token.setting, $0) } ?? false
            if !stillOffered || writer(token.target) == nil { lease?.revoke() }
        }
        let view = Self.view(of: sources, remembered: newest)
        if case .settling(let registry, let position) = phase,
           Self.isSettled(registry, at: position, newest: view.newest, sources: sources) {
            phase = .idle
        }
        let offer = self.offer(in: view, sources: sources)
        // An unchanged read offers the same revision and keeps its tokens.
        if lastOffer != nil, offer != lastOffer { epoch &+= 1 }
        lastOffer = offer
    }

    /// Sends one change to the computer the displayed token names. The switch
    /// keeps showing what the computers report until a read confirms the change.
    @discardableResult
    func set(_ on: Bool, displayed token: Token?) -> Task<Void, Never>? {
        guard let token, display.token == token, on != token.setting.on,
              let writer = writer(token.target), writer.isLive() else { return nil }
        let write = CatalogComputerWire.AutoUpdatesWrite(on: on, expectLogPosition: token.setting.logPosition,
                                                         expectFleet: token.setting.fleet, requestKey: makeRequestKey())
        let lease = CatalogReviewLifetime()
        self.lease = lease
        let operation = UUID()
        self.operation = operation
        phase = .sending(token)
        let reader = CatalogComputerReader(management: writer.client)
        let isLive = writer.isLive
        let client = writer.client
        let task = Task { [weak self] in
            let result: Result<Data, any Error>
            do { result = .success(try await reader.setAutoUpdates(write) { lease.isLive && isLive() }.body) }
            catch { result = .failure(error) }
            guard let self, self.operation == operation else { return }
            acting = nil
            switch result {
            case .success(let body): accept(body, write: write, token: token)
            case .failure(let error):
                let tracked = error as? ManagementTrackedCallError
                let underlying = tracked?.underlying ?? error
                if underlying.unwrappingUndispatched is ManagementDispatchVeto {
                    // A newer view replaced the one tapped before the write
                    // left the phone. That view is the answer.
                    self.lease = nil
                    phase = .idle
                } else if let effect = tracked?.lostReplyEffect {
                    readBack(effect: effect, write: write, token: token, client: client, operation: operation)
                } else {
                    refuse(underlying, token: token)
                }
            }
        }
        acting = task
        return task
    }

    func stop() {
        operation = UUID()
        lease?.revoke()
        lease = nil
        acting?.cancel()
        acting = nil
        newest = [:]
        refused = nil
        lastOffer = nil
        phase = .idle
        epoch &+= 1
        sources = { [] }
        writer = { _ in nil }
        refresh = {}
    }

    private func advance() {
        epoch &+= 1
        if case .sending = phase { lease?.revoke() }
    }

    private func accept(_ body: Data, write: CatalogComputerWire.AutoUpdatesWrite, token: Token) {
        guard let setting = try? write.checkedSetting(from: body) else {
            fail(.unconfirmed)
            return
        }
        absorb(setting, reportedBy: token.target.computerKey)
        lease = nil
        epoch &+= 1
        phase = .settling(token.registry, position: setting.logPosition)
        // A read may already have reported the saved position.
        sourcesDidChange()
        refresh()
    }

    private func refuse(_ error: any Error, token: Token) {
        if error.provedNotSent {
            fail(.notChanged)
            return
        }
        switch error.managementCode {
        case "setting_changed"?:
            // The tapped revision is out of date: a newer change, or the
            // computer now follows another registry, possibly at the same
            // position. Never offered again; the re-read shows the current one.
            refused = Revision(registry: token.registry, setting: token.setting)
            fail(.changedElsewhere)
        case "operator_declined"?: fail(.declined)
        case "operator_presence_unavailable"?: fail(.checkUnavailable)
        case "hub_not_ready"?: fail(.notReady)
        case _?: fail(.notChanged)
        case nil: fail(.unconfirmed)
        }
    }

    /// Every failure invalidates the tokens already drawn, so only a fresh tap
    /// on the redrawn switch can send again.
    private func fail(_ status: Status) {
        lease = nil
        epoch &+= 1
        phase = .failed(status)
        refresh()
    }

    /// Reads a lost reply back from the client that sent the write. Never sends it again.
    private func readBack(effect: String, write: CatalogComputerWire.AutoUpdatesWrite, token: Token,
                          client: any ManagementClient & AnyObject, operation: UUID) {
        acting = Task { [weak self] in
            let settled = await client.settledMutation(effect: effect, method: write.method)
            guard let self, self.operation == operation else { return }
            acting = nil
            switch settled {
            case .reply(let body): accept(body, write: write, token: token)
            case .refused(let error): refuse(error, token: token)
            case .notSent: fail(.notChanged)
            case .indeterminate, .unknown: fail(.unconfirmed)
            }
        }
    }

    private static func view(of sources: [Source], remembered: [Registry: Newest]) -> View {
        var view = View(newest: remembered)
        for source in sources {
            guard let setting = source.snapshot?.answer?.autoUpdates else { continue }
            let registry = Registry(setting, reportedBy: source.binding.computerKey)
            view.visible.insert(registry)
            merge(setting, into: &view.newest[registry])
        }
        return view
    }

    /// The one setting to show: exactly one registry is visible and a current
    /// computer reports that registry's newest setting.
    private static func shown(in view: View, sources: [Source]) -> (Registry, CatalogAutoUpdates)? {
        guard view.visible.count == 1, let registry = view.visible.first, case .setting(let shown)? = view.newest[registry],
              sources.contains(where: { reports(shown, $0) }) else { return nil }
        return (registry, shown)
    }

    /// The first computer, in paired order, that currently reports the shown
    /// setting, offers the change and has a live connection.
    private func offer(in view: View, sources: [Source]) -> Offer? {
        guard case let (registry, shown)? = Self.shown(in: view, sources: sources),
              let target = sources.first(where: { $0.offersWrite && Self.reports(shown, $0) && writer($0.binding) != nil })
        else { return nil }
        return Offer(setting: shown, target: target.binding, registry: registry)
    }

    private static func reports(_ setting: CatalogAutoUpdates, _ source: Source) -> Bool {
        source.snapshot?.freshness == .current && source.snapshot?.answer?.autoUpdates == setting
    }

    /// A saved change stops showing as pending once a current read reports
    /// its registry at that position or later, two settings tie at or past
    /// it, or a current computer reports another registry, after which the
    /// saved registry's position no longer decides what the switch shows.
    private static func isSettled(_ registry: Registry, at position: Int, newest: [Registry: Newest],
                                  sources: [Source]) -> Bool {
        if case .conflict(let conflict)? = newest[registry], conflict >= position { return true }
        return sources.contains { source in
            guard source.snapshot?.freshness == .current, let setting = source.snapshot?.answer?.autoUpdates else { return false }
            return Registry(setting, reportedBy: source.binding.computerKey) != registry || setting.logPosition >= position
        }
    }

    private static func merge(_ setting: CatalogAutoUpdates, into newest: inout Newest?) {
        switch newest {
        case nil:
            newest = .setting(setting)
        case .setting(let known)?:
            if setting.logPosition > known.logPosition {
                newest = .setting(setting)
            } else if setting.logPosition == known.logPosition, setting != known {
                newest = .conflict(position: known.logPosition)
            }
        case .conflict(let position)?:
            if setting.logPosition > position { newest = .setting(setting) }
        }
    }
}
