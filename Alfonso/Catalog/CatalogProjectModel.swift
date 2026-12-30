import Foundation
import Observation
import SignedKit

@MainActor @Observable final class CatalogProjectModel {
    typealias Action = CatalogProjectAction

    struct Pack: Equatable {
        enum Status: Equatable {
            case unreadable, unset, unavailable, notLocal, unknown

            func label(on computer: String?) -> String {
                switch self {
                case .unreadable: String(localized: .Catalog.projectPackUnread)
                case .unset: String(localized: .Catalog.projectNotSet)
                case .unavailable: String(localized: .Catalog.projectPackUnavailable(computer: computer))
                case .notLocal: String(localized: .Catalog.projectPackNotThere(computer: computer))
                case .unknown: String(localized: .Catalog.catStateUnknown)
                }
            }
        }

        var name: String? = nil
        var version: String? = nil
        var status: Status? = nil
        var installed: CatalogInstalledVersion? = nil
    }

    private enum Read: Sendable {
        case kinds([CatalogComputerWire.ProjectKinds.Kind])
        case domain(Result<String?, Error>)
        case pack(ConfigurationWire.ProjectPack?)
        case installed(CatalogInstalledAnswer?)
        case offered(Set<FedOperation>)
    }

    /// The current pack assignment as the page last read it.
    private enum Assignment {
        case followsDefault
        case explicit(Action.Package)
        /// The read failed, or the answer had no exact name and version.
        case unknown
    }

    /// A write whose reply was lost. Only the client that sent it can read its outcome back.
    private struct LostReply {
        let effect: String
        let write: CatalogProjectWire.Write
        let client: any ManagementClient & AnyObject
        let review: Action.Review
    }

    /// The preview and the three writes behind the controls, checked on the exact computer.
    nonisolated private static let operations: [FedOperation] = [
        .projectSetDomain, .projectPackChangePreview, .projectSetPack, .projectClearPack,
    ]

    private let projectID: String
    private let owner: () -> CatalogInstalledStore.Computer?
    /// The last check before a write's frame is written, which runs off the
    /// main actor. Nil keeps the page read-only.
    private let writeLiveness: (CatalogInstalledStore.Computer) -> (@Sendable () -> Bool)?
    private let makeRequestKey: () -> String
    private let folderDriver: ((CatalogInstalledStore.Computer) -> FolderDriver?)?
    private let markFolderPath: (String) -> [FolderRules.PathStep]
    @ObservationIgnored private var foldersVisible = false
    private(set) var folderApprovals: FolderPageVisit?
    /// The computer whose facts are being read or shown.
    private var bound: CatalogInstalledStore.Computer?
    @ObservationIgnored private var activeKey: String?
    @ObservationIgnored private var ownerCheck: UInt64 = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var acting: Task<Void, Never>?
    @ObservationIgnored private var readGeneration = 0
    /// Revoked when the decision is cancelled or replaced or loses its owner,
    /// so a write still waiting for its connection is never sent.
    @ObservationIgnored private var lease: CatalogReviewLifetime?
    @ObservationIgnored private var operation = UUID()
    @ObservationIgnored private var lostReply: LostReply?

    private var kinds: [CatalogComputerWire.ProjectKinds.Kind] = []
    private var domain: Result<String?, Error>?
    private var pack: Pack?
    private var packAnswer: ConfigurationWire.ProjectPack?
    private var installed: CatalogInstalledAnswer?
    private var offered: Set<FedOperation>?
    private var former: Action.Former?
    private(set) var step: Action.Step?
    /// A change on its way to the computer can be hidden and shown again.
    private(set) var sheetHidden = false
    /// Capture this when drawing a control, not when it fires: the step can
    /// change before a tap arrives.
    private(set) var displayID = UUID()

    init(projectID: String, owner: @escaping () -> CatalogInstalledStore.Computer?,
         writeLiveness: @escaping (CatalogInstalledStore.Computer) -> (@Sendable () -> Bool)? = { _ in nil },
         folderDriver: ((CatalogInstalledStore.Computer) -> FolderDriver?)? = nil,
         markFolderPath: @escaping (String) -> [FolderRules.PathStep],
         makeRequestKey: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.projectID = projectID
        self.owner = owner
        self.writeLiveness = writeLiveness
        self.folderDriver = folderDriver
        self.markFolderPath = markFolderPath
        self.makeRequestKey = makeRequestKey
    }

    isolated deinit {
        reading?.cancel()
        following?.cancel()
        acting?.cancel()
        lease?.revoke()
        folderApprovals?.close()
    }

    /// The kind and the memory pack arrive in one read, each with its own
    /// answer, and a failed answer still counts as read.
    var isReadingFacts: Bool { bound != nil && (domain == nil || pack == nil) }

    var kindLine: String? {
        switch domain {
        case nil: nil
        case .failure: String(localized: .Catalog.projectKindUnread)
        case .success(nil): String(localized: .Catalog.projectNotSet)
        case .success(let id?): kindTitle(id)
        }
    }

    var packLine: Pack? {
        guard var pack else { return nil }
        if let name = pack.name, let version = pack.version {
            let id = CatalogInstalledVersion.ID(package: .init(kind: "memory-profile", name: name), version: version)
            pack.installed = installed?.versions.first { $0.id == id }
        }
        return pack
    }

    @discardableResult
    func start(on computerKey: String?) -> Task<Void, Never>? {
        guard activeKey == nil, let computerKey else { return nil }
        activeKey = computerKey
        checkOwner(on: computerKey)
        return reading
    }

    /// Home can still be finding which computer runs this Fonso when the
    /// page opens. Keep observing while the answer is unknown. Only a new
    /// page may bind a replacement client, even if the public key is the same.
    private func checkOwner(on key: String, replacing previous: UInt64? = nil) {
        guard activeKey == key, previous == nil || previous == ownerCheck else { return }
        // projectHolderWillChange and the owner observation can both fire.
        // Only the first callback may register the next observation.
        ownerCheck &+= 1
        let currentCheck = ownerCheck
        let current = withObservationTracking {
            owner()
        } onChange: { [weak self] in
            Task { @MainActor in self?.checkOwner(on: key, replacing: currentCheck) }
        }
        guard let current, current.publicKey == key else {
            closeFolders()
            clearFacts()
            return
        }
        if let bound, bound.client !== current.client {
            stop()
            return
        }
        openFolders(on: current)
        guard reading == nil else { return }
        bound = current
        readGeneration += 1
        reading = read(current, generation: readGeneration)
        follow(current)
    }

    private func read(_ computer: CatalogInstalledStore.Computer, generation: Int) -> Task<Void, Never> {
        let reader = CatalogComputerReader(management: computer.client)
        let client = computer.client
        let projectID = projectID
        return Task { [weak self] in
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: Read.self) { reads in
                reads.addTask { .kinds((try? await reader.projectKinds()) ?? []) }
                reads.addTask {
                    do { return .domain(.success(try await reader.projectDomain(projectID))) }
                    catch { return .domain(.failure(error)) }
                }
                reads.addTask { .pack(try? await reader.projectPack(projectID)) }
                reads.addTask { .installed(try? await reader.installed()) }
                reads.addTask { .offered(await Self.probe(client)) }
                for await reply in reads {
                    // A later read replaces this one, even if this one answers last.
                    guard !Task.isCancelled, let self, self.readGeneration == generation else { break }
                    // A reply can arrive before the queued observation of an owner change.
                    guard let current = self.owner(), current.publicKey == computer.publicKey,
                          current.client === computer.client else {
                        self.clearFacts()
                        break
                    }
                    switch reply {
                    case .kinds(let kinds): self.kinds = kinds
                    case .domain(let domain): self.domain = domain
                    case .pack(let pack):
                        self.packAnswer = pack
                        self.pack = Self.describe(pack)
                    case .installed(let installed): self.installed = installed
                    case .offered(let offered): self.offered = offered
                    }
                }
                reads.cancelAll()
            }
        }
    }

    /// The computer's operation list can change without a new client, for
    /// example when it grants this phone more operations. Check them again.
    private func follow(_ computer: CatalogInstalledStore.Computer) {
        following?.cancel()
        following = nil
        guard let source = computer.client as? any ManagementCatalogSource else { return }
        let client = computer.client
        following = Task { [weak self] in
            let changes = await source.reachabilityChanges(includeSessionReplacements: false, includeCatalogChanges: true)
            for await _ in changes {
                guard !Task.isCancelled, self?.liveOwner()?.client === client else { break }
                let offered = await Self.probe(client)
                guard !Task.isCancelled, let self, self.liveOwner()?.client === client else { break }
                self.offered = offered
            }
        }
    }

    nonisolated private static func probe(_ client: any ManagementClient) async -> Set<FedOperation> {
        var offered: Set<FedOperation> = []
        for operation in operations {
            if await client.offersCatalogOperation(operation.rawValue) { offered.insert(operation) }
        }
        return offered
    }

    /// Reads every fact again on the bound client. Replies from an earlier
    /// read are ignored from now on.
    private func reread() {
        guard let computer = liveOwner() else { return }
        reading?.cancel()
        readGeneration += 1
        reading = read(computer, generation: readGeneration)
    }

    func stop() {
        setFoldersVisible(false)
        activeKey = nil
        bound = nil
        clearFacts()
    }

    func setFoldersVisible(_ visible: Bool) {
        foldersVisible = visible
        if !visible { closeFolders() }
        else if let computer = liveOwner() { openFolders(on: computer) }
    }

    func knownFolderPath(_ path: String) -> [FolderRules.PathStep] {
        markFolderPath(path)
    }

    // Close the old project's confirmation before the project moves to another computer. The page notices such a
    // move by itself only a moment later, and until then a tap could land on that sheet.
    func projectHolderWillChange() {
        closeFolders()
        guard let key = activeKey else { return }
        let currentCheck = ownerCheck
        Task { [weak self] in self?.checkOwner(on: key, replacing: currentCheck) }
    }

    private func openFolders(on computer: CatalogInstalledStore.Computer) {
        guard foldersVisible, folderApprovals?.isOpen != true, let driver = folderDriver?(computer) else { return }
        folderApprovals = FolderPageVisit(driver: driver, computer: computer.publicKey, project: projectID)
    }

    private func closeFolders() {
        folderApprovals?.close()
        folderApprovals = nil
    }

    private func clearFacts() {
        reading?.cancel()
        reading = nil
        following?.cancel()
        following = nil
        retire()
        kinds = []
        domain = nil
        pack = nil
        packAnswer = nil
        installed = nil
        offered = nil
        former = nil
    }

    private static func describe(_ answer: ConfigurationWire.ProjectPack?) -> Pack {
        guard let answer else { return .init(status: .unreadable) }
        if answer.state == "unset" { return .init(status: .unset) }
        let status: Pack.Status?
        if answer.status?.blocked == true { status = .unavailable }
        else if answer.local == false { status = .notLocal }
        else if answer.state == "set", answer.local == true, answer.status?.state == "available",
                answer.status?.blocked == false { status = nil }
        else { status = .unknown }
        return .init(name: answer.pack?.name, version: answer.pack?.version, status: status)
    }

    private func kindTitle(_ id: String) -> String {
        kinds.lazy.filter { $0.domain.utf8.elementsEqual(id.utf8) }.compactMap { CatalogJSON.requiredString($0.title) }.first ?? id
    }
}

// MARK: - Controls

extension CatalogProjectModel {
    /// The kind choices, or nil when the kind can't be changed from here.
    var kindChoices: [Action.KindChoice]? {
        guard writable([.projectSetDomain]) != nil, case .success(let current)? = domain else { return nil }
        var choices: [Action.KindChoice] = []
        for kind in kinds where CatalogJSON.isNotBlank(kind.domain)
            && !choices.contains(where: { Action.sameDomain($0.domain, kind.domain) }) {
            choices.append(.init(domain: kind.domain, title: kindTitle(kind.domain),
                                 isCurrent: Action.sameDomain(current, kind.domain)))
        }
        guard !choices.isEmpty else { return nil }
        // The computer accepts an explicit null domain. Use the page's words for it.
        choices.append(.init(domain: nil, title: String(localized: .Catalog.projectNotSet), isCurrent: current == nil))
        return choices
    }

    /// The pack choices, or nil when the pack can't be changed from here.
    var packChoices: [Action.PackChoice]? {
        guard writable([.projectPackChangePreview]) != nil, let packAnswer else { return nil }
        let domain: String? = if case .success(let value)? = self.domain { value } else { nil }
        let choices = CatalogProjectChoices(current: packAnswer, domain: domain, kinds: kinds,
                                            sameComputerInstalled: installed.map { .init(answer: $0, freshness: .current) })
        var rows: [Action.PackChoice] = []
        switch (choices.checked, assignment) {
        case (.followsDefault?, .followsDefault):
            rows.append(.init(target: nil, title: String(localized: .Catalog.projectUseDefault), name: nil, version: nil, scope: nil, isCertified: false, isCurrent: true))
        case (.explicit(let current)?, .explicit):
            rows.append(.init(target: nil, title: Self.label(current.installed?.title, name: current.name), name: current.name,
                              version: current.version, scope: current.installed?.publisherScope,
                              isCertified: current.isCertified, isCurrent: true))
            if writable([.projectPackChangePreview, .projectClearPack]) != nil {
                rows.append(.init(target: .followDefault, title: String(localized: .Catalog.projectUseDefault), name: nil, version: nil, scope: nil,
                                  isCertified: false, isCurrent: false))
            }
        default:
            return nil
        }
        if writable([.projectPackChangePreview, .projectSetPack]) != nil {
            for row in choices.selectable {
                guard let package = try? Action.Package(name: row.name, version: row.version) else { continue }
                rows.append(.init(target: .pack(package), title: Self.label(row.title, name: row.name), name: row.name,
                                  version: row.version, scope: row.publisherScope, isCertified: row.isCertified, isCurrent: false))
            }
        }
        return rows.contains { $0.target != nil } ? rows : nil
    }

    /// The link back to the assignment a confirmed pack change replaced, shown
    /// only while that assignment can be reviewed again.
    var backTo: Action.PackChoice? {
        guard let former, step == nil, let rows = packChoices else { return nil }
        let target: Action.PackTarget = switch former {
        case .followDefault: .followDefault
        case .pack(let package): .pack(package)
        }
        return rows.first { $0.target == target }
    }

    var isBusy: Bool { step != nil }

    /// Whether the displayed review can still be confirmed on this computer.
    var canConfirm: Bool {
        guard case .review(let review)? = step, lease?.isLive == true else { return false }
        return writable([review.operation]) != nil
    }

    /// Titles can repeat across publishers, so the sheet shows the name beside it.
    private static func label(_ title: String?, name: String) -> String {
        CatalogJSON.requiredString(title) ?? name
    }

    @discardableResult
    func openKinds() -> Bool {
        guard step == nil, let choices = kindChoices else { return false }
        begin(.kinds(choices))
        return true
    }

    @discardableResult
    func openPacks() -> Bool {
        guard step == nil, let choices = packChoices else { return false }
        begin(.packs(choices))
        return true
    }

    func showSheet() {
        guard step != nil, sheetHidden else { return }
        sheetHidden = false
        displayID = UUID()
    }

    /// Cancel and a swipe both end the decision. A change already on its way
    /// keeps going, and the page can show its result again.
    func dismissSheet() {
        switch step {
        case nil: return
        case .sending?, .finished(.unknown(canCheck: true), _)?:
            sheetHidden = true
            displayID = UUID()
        default:
            retire()
        }
    }

    @discardableResult
    func chooseKind(_ choice: Action.KindChoice, displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, case .kinds(let choices)? = step, choices.contains(choice), !choice.isCurrent,
              case .success(let current)? = domain, !Action.sameDomain(current, choice.domain),
              let computer = writable([.projectSetDomain]), lease?.isLive == true else { return nil }
        let subject = Action.Subject.kind(domain: choice.domain, title: choice.title)
        let change = CatalogProjectWire.Change.setDomain(choice.domain)
        switch assignment {
        case .explicit:
            // A kind change never removes the named pack. Show its current status.
            review(subject, change: change, effect: .kind(.keepsPack(packLine ?? .init())))
            return nil
        case .unknown:
            // A failed pack read never means the project follows its default.
            review(subject, change: change, effect: .kind(.unknown))
            return nil
        case .followsDefault:
            guard offered?.contains(.projectPackChangePreview) == true else {
                review(subject, change: change, effect: .kind(.unknown))
                return nil
            }
        }
        show(.checking(subject))
        let token = operation
        let wire = CatalogProjectWire(management: computer.client)
        let projectID = projectID
        let task = Task { [weak self] in
            let result: Result<CatalogProjectWire.KindEffect, Error>
            do { result = .success(try await wire.previewKind(projectID: projectID, kind: choice.domain)) }
            catch { result = .failure(error) }
            guard let self, isCurrent(token, on: computer) else { return }
            acting = nil
            switch result {
            case .success(.uses(let chosen, let affected)):
                review(subject, change: change, effect: .kind(.uses(chosen.package, affected: affected)))
            case .success(.stopsSaving): review(subject, change: change, effect: .kind(.stopsSaving))
            case .success(.unknown): review(subject, change: change, effect: .kind(.unknown))
            case .failure(let error) where Self.isStale(error): finishStale(subject)
            case .failure: review(subject, change: change, effect: .kind(.unknown))
            }
        }
        acting = task
        return task
    }

    @discardableResult
    func choosePack(_ choice: Action.PackChoice, displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, case .packs(let rows)? = step, rows.contains(choice), let target = choice.target,
              lease?.isLive == true else { return nil }
        return checkPack(target, subject: subject(for: choice))
    }

    /// Opens a new review of the assignment a confirmed change replaced.
    @discardableResult
    func returnToFormer(displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, step == nil, let choice = backTo, let target = choice.target else { return nil }
        begin(nil)
        guard let task = checkPack(target, subject: subject(for: choice)) else {
            retire()
            return nil
        }
        return task
    }

    /// A refused or lost preview gets a fresh preview, never a write.
    @discardableResult
    func checkAgain(displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, case .finished(.notChecked(let target), let subject)? = step,
              lease?.isLive == true else { return nil }
        return checkPack(target, subject: subject)
    }

    @discardableResult
    func confirm(displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, case .review(let review)? = step, let lease, lease.isLive,
              let computer = writable([review.operation]), let live = writeLiveness(computer), live() else { return nil }
        let write = CatalogProjectWire.Write(projectID: projectID, change: review.change, requestKey: review.requestKey)
        show(.sending(review, checkingLostReply: false))
        let token = operation
        let wire = CatalogProjectWire(management: computer.client)
        let task = Task { [weak self] in
            let result: Result<Data, Error>
            do { result = .success(try await wire.confirm(write) { lease.isLive && live() }.body) }
            catch { result = .failure(error) }
            guard let self, isCurrent(token, on: computer) else { return }
            acting = nil
            switch result {
            case .success(let body): accept(body, write: write, review: review)
            case .failure(let error):
                let tracked = error as? ManagementTrackedCallError
                if let effect = tracked?.lostReplyEffect {
                    lostReply = .init(effect: effect, write: write, client: computer.client, review: review)
                    readLostReply()
                } else {
                    settle(refusal: tracked?.underlying ?? error, review: review)
                }
            }
        }
        acting = task
        return task
    }

    /// Reads a lost reply back from the original client. Never sends the write again.
    @discardableResult
    func checkStatus(displayed: UUID) -> Task<Void, Never>? {
        guard displayed == displayID, case .finished(.unknown(canCheck: true), _)? = step else { return nil }
        return readLostReply()
    }
}

// MARK: - Decisions

private extension CatalogProjectModel {
    private var assignment: Assignment {
        guard let packAnswer else { return .unknown }
        if packAnswer.state == "unset" { return packAnswer.pack == nil ? .followsDefault : .unknown }
        guard packAnswer.state == "set", let pack = packAnswer.pack, let version = pack.version,
              let package = try? Action.Package(name: pack.name, version: version) else { return .unknown }
        return .explicit(package)
    }

    func liveOwner() -> CatalogInstalledStore.Computer? {
        guard let key = activeKey, let bound, let current = owner(), current.publicKey == key,
              current.client === bound.client else { return nil }
        return current
    }

    /// The owner, its write binding and the computer's offered operations
    /// must all allow a control.
    func writable(_ needed: [FedOperation]) -> CatalogInstalledStore.Computer? {
        guard let offered, needed.allSatisfy(offered.contains), let computer = liveOwner(),
              writeLiveness(computer)?() == true else { return nil }
        return computer
    }

    func isCurrent(_ token: UUID, on computer: CatalogInstalledStore.Computer) -> Bool {
        operation == token && !Task.isCancelled && liveOwner()?.client === computer.client
    }

    /// Wrong identities and malformed replies can't be reviewed. Read again instead.
    static func isStale(_ error: any Error) -> Bool {
        error is CatalogProjectWire.ReplyError || error is DecodingError
    }

    func subject(for choice: Action.PackChoice) -> Action.Subject? {
        guard case .pack(let package)? = choice.target else { return nil }
        return .pack(package, title: choice.title, scope: choice.scope, isCertified: choice.isCertified)
    }

    /// Starts a decision with its own lease. Nil leaves the step for the caller.
    func begin(_ next: Action.Step?) {
        retire()
        lease = CatalogReviewLifetime()
        if let next { show(next) }
    }

    func show(_ next: Action.Step) {
        step = next
        displayID = UUID()
    }

    /// Ends the displayed decision. Its pending replies are ignored, and a
    /// write still waiting for its connection is not sent.
    func retire() {
        operation = UUID()
        lease?.revoke()
        lease = nil
        acting?.cancel()
        acting = nil
        lostReply = nil
        step = nil
        sheetHidden = false
        displayID = UUID()
    }

    func review(_ subject: Action.Subject, change: CatalogProjectWire.Change, effect: Action.Effect,
                former: Action.Former? = nil) {
        show(.review(.init(subject: subject, change: change, effect: effect, requestKey: makeRequestKey(), former: former)))
    }

    func finish(_ finish: Action.Finish, subject: Action.Subject?) {
        show(.finished(finish, subject: subject))
    }

    func finishStale(_ subject: Action.Subject?) {
        finish(.stale, subject: subject)
        reread()
    }

    func checkPack(_ target: Action.PackTarget, subject: Action.Subject?) -> Task<Void, Never>? {
        let needed: [FedOperation] = switch target {
        case .followDefault: [.projectPackChangePreview, .projectClearPack]
        case .pack: [.projectPackChangePreview, .projectSetPack]
        }
        guard let computer = writable(needed) else { return nil }
        let current: Action.Package?
        switch assignment {
        case .followsDefault: current = nil
        case .explicit(let package): current = package
        case .unknown: return nil
        }
        let proposed: Action.Package?
        switch target {
        case .followDefault:
            guard current != nil else { return nil }
            proposed = nil
        case .pack(let package):
            guard current != package else { return nil }
            proposed = package
        }
        let former: Action.Former = current.map { .pack($0) } ?? .followDefault
        show(.checking(subject))
        let token = operation
        let wire = CatalogProjectWire(management: computer.client)
        let projectID = projectID
        let task = Task { [weak self] in
            let result: Result<CatalogProjectWire.Preview, Error>
            do { result = .success(try await wire.preview(projectID: projectID, current: current, proposed: proposed)) }
            catch { result = .failure(error) }
            guard let self, isCurrent(token, on: computer) else { return }
            acting = nil
            switch result {
            case .success(let preview):
                if let proposed, let subject {
                    review(subject, change: .setPack(proposed), effect: .count(preview.count), former: former)
                } else if let chosen = preview.chosenDefault {
                    // Only a chosen default with a known selector identifies the replacement.
                    review(.followDefault(chosen), change: .clearPack, effect: .count(preview.count), former: former)
                } else {
                    finish(.noReplacement, subject: nil)
                }
            case .failure(let error) where Self.isStale(error): finishStale(subject)
            case .failure: finish(.notChecked(target), subject: subject)
            }
        }
        acting = task
        return task
    }

    func accept(_ body: Data, write: CatalogProjectWire.Write, review: Action.Review) {
        lostReply = nil
        guard let receipt = try? write.checkedReceipt(from: body) else {
            // Not a denial and not a save: the page shows what the computer reports now.
            finish(.unconfirmed, subject: review.subject)
            reread()
            return
        }
        if !receipt.noop {
            switch review.change {
            case .setDomain: former = nil
            case .setPack, .clearPack: former = review.former
            }
        }
        lease?.revoke()
        lease = nil
        step = nil
        sheetHidden = false
        displayID = UUID()
        reread()
    }

    func settle(refusal error: any Error, review: Action.Review) {
        lostReply = nil
        if error.provedNotSent {
            finish(.notSent, subject: review.subject)
            return
        }
        switch error.managementCode {
        case "operator_declined"?:
            finish(.declined, subject: review.subject)
        case "operator_approval_stale"?, "pin_conflict"?, "project_unknown"?:
            finishStale(review.subject)
        case let code?:
            finish(.refused(code: code), subject: review.subject)
        case nil:
            finish(.unknown(canCheck: false), subject: review.subject)
            reread()
        }
    }

    @discardableResult
    func readLostReply() -> Task<Void, Never>? {
        guard let lost = lostReply, let computer = liveOwner(), computer.client === lost.client else { return nil }
        show(.sending(lost.review, checkingLostReply: true))
        let token = operation
        let task = Task { [weak self] in
            let settled = await lost.client.settledMutation(effect: lost.effect, method: lost.write.method)
            guard let self, isCurrent(token, on: computer) else { return }
            acting = nil
            switch settled {
            case .reply(let body): accept(body, write: lost.write, review: lost.review)
            case .refused(let error): settle(refusal: error, review: lost.review)
            case .notSent:
                lostReply = nil
                finish(.notSent, subject: lost.review.subject)
            case .indeterminate:
                lostReply = nil
                finish(.unknown(canCheck: false), subject: lost.review.subject)
                reread()
            case .unknown:
                finish(.unknown(canCheck: true), subject: lost.review.subject)
                reread()
            }
        }
        acting = task
        return task
    }
}
