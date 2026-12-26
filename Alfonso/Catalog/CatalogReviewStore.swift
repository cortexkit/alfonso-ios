import Foundation
import Observation
import Synchronization

/// A revoked binding stays revoked even if the same account or client returns.
final class CatalogReviewLifetime: Sendable {
    private let live = Mutex(true)
    private let gate: AccountDeletionGate?
    private let generation: UUID?

    init(gate: AccountDeletionGate? = nil) {
        self.gate = gate
        generation = try? gate?.activeGeneration()
    }

    var isLive: Bool {
        // Deletion can latch before the main actor receives the notification.
        // Clearing the latch for a new sign-in must not revive the old account.
        guard live.withLock({ $0 }) else { return false }
        guard let gate else { return true }
        return generation != nil && (try? gate.activeGeneration()) == generation
    }
    func revoke() { live.withLock { $0 = false } }
}

/// A pending decision belongs to the account, not to an individual scene.
@MainActor @Observable final class CatalogReviewStore {
    struct Binding: Sendable {
        let installed: CatalogInstalledBinding
        let client: any ManagementClient & AnyObject
        fileprivate let account: CatalogReviewLifetime
        let pairing: CatalogReviewLifetime
        fileprivate let connection: CatalogReviewLifetime

        var isLive: Bool { account.isLive && pairing.isLive && connection.isLive }
        var stillPaired: Bool { account.isLive && pairing.isLive }
    }

    final class Authorization: Sendable {
        private struct State: Sendable {
            enum Phase: Sendable { case open, claimed, finished }
            var phase = Phase.open
            var valid = true
            var readFailure: CatalogReviewReadFailure?
        }

        let offer: CatalogReviewOffer
        let binding: Binding
        let baseline: CatalogReviewOffer.BaselineLease
        let reviewIdentity: CatalogReview.Identity?
        fileprivate let keySlots: Set<CatalogKeyBinding.Slot>
        private let state = Mutex(State())

        fileprivate init(offer: CatalogReviewOffer, binding: Binding, reviewIdentity: CatalogReview.Identity?,
                         keySlots: Set<CatalogKeyBinding.Slot>) {
            self.offer = offer
            self.binding = binding
            self.reviewIdentity = reviewIdentity
            self.keySlots = keySlots
            baseline = offer.makeBaselineLease()
        }

        var isCurrent: Bool { binding.isLive && baseline.isCurrent && state.withLock { $0.valid } }
        var canStartRead: Bool {
            binding.isLive && baseline.isCurrent && state.withLock {
                if case .open = $0.phase { return $0.valid }
                return false
            }
        }
        var latchedFailure: CatalogReviewReadFailure? { state.withLock { $0.readFailure } }

        fileprivate func claim() -> Bool {
            state.withLock {
                guard $0.valid, case .open = $0.phase else { return false }
                $0.phase = .claimed
                return true
            }
        }

        fileprivate func dispatchReturned() { state.withLock { $0.phase = .finished } }
        func invalidate() { state.withLock { $0.valid = false } }
        func endPresentation() {
            state.withLock { if case .open = $0.phase { $0.valid = false } }
        }

        /// Returns true only for an unsubmitted review whose navigation still
        /// needs to handle the failure. Claimed reviews leave that to the apply result.
        func invalidateFromRead(_ failure: CatalogReviewReadFailure) -> Bool {
            guard binding.isLive, failure.invalidatesReview else { return false }
            return state.withLock {
                guard $0.valid else { return false }
                switch $0.phase {
                case .open:
                    $0.valid = false
                    return true
                case .claimed:
                    $0.valid = false
                    $0.readFailure = failure
                    return false
                case .finished:
                    return false
                }
            }
        }
    }

    struct Link: Equatable, Sendable {
        let package: CatalogPackageID
        let title: String
    }

    enum Origin: Equatable, Sendable { case ownKey, reviewOnly }

    struct Notice: Equatable, Sendable {
        let computerKey: String
        let outcome: CatalogReviewOutcome
        let origin: Origin
    }

    enum Pending: Equatable, Sendable {
        case applying(computerKey: String)
        case ambiguous(computerKey: String, origin: Origin, canCheck: Bool, checking: Bool, readFailed: Bool)
    }

    private enum Selector {
        case own(key: String, target: CatalogReview.DirectTarget)
        case review(id: String, target: CatalogReview.DirectTarget)

        var target: CatalogReview.DirectTarget {
            switch self {
            case .own(_, let target), .review(_, let target): target
            }
        }

        var origin: Origin {
            switch self {
            case .own: .ownKey
            case .review: .reviewOnly
            }
        }

        var wire: CatalogReviewRequest.StatusSelector {
            switch self {
            case .own(let key, _): .requestKey(key)
            case .review(let id, _): .reviewID(id)
            }
        }
    }

    private enum Phase { case applying, ambiguous(effect: String?, lookupUnknown: Bool) }
    typealias DidFinish = @MainActor (CatalogReviewDispatch.Result) -> Bool

    private struct Entry {
        let id = UUID()
        let link: Link
        let computerKey: String
        let selector: Selector
        let didFinish: DidFinish?
        weak var owner: Authorization? = nil
        var phase: Phase
        var check: UUID?
        var readFailed = false
    }

    private struct UnshownNotice {
        let link: Link
        let notice: Notice
        let target: CatalogReview.DirectTarget
    }

    private struct WeakAuthorization { weak var value: Authorization? }

    private struct DisprovedReview: Hashable {
        let pairing: ObjectIdentifier
        let id: Data
        let digest: String

        init(_ identity: CatalogReview.Identity, on binding: Binding) {
            pairing = ObjectIdentifier(binding.pairing)
            id = Data(identity.id.utf8)
            digest = identity.digest
        }
    }

    private struct KeySaveGate {
        let lease: CatalogKeyBinding.Lease
        let close: @MainActor () -> Void
    }

    struct KeySaveReference: Equatable, Sendable {
        let id: UUID
        let slot: CatalogKeyBinding.Slot
        let review: CatalogReview.Identity
        // A later review can reuse this connection for different packages.
        // A receipt still describes the request that was displayed at Save.
        let group: CatalogKeyBinding.Group
        let originNames: [String]
        let providerName: String
    }

    enum KeySaveOpening: Equatable, Sendable {
        case initial
        case replacing(KeySaveReference)
    }

    enum KeySaveStatus: Equatable {
        case sending
        case outcome(CatalogKeyClient.Outcome, checking: Bool)
    }

    private struct KeySaveEntry {
        let reference: KeySaveReference
        let peer: Binding
        var outcome: CatalogKeyClient.Outcome?
        var checking = false
    }

    private(set) var accountID: String?
    private(set) var accountLifetime = CatalogReviewLifetime()
    private var peers: [String: Binding] = [:]
    private var entries: [CatalogPackageID: Entry] = [:]
    private var notices: [CatalogPackageID: UnshownNotice] = [:]
    private var barriers: [CatalogPackageID: CatalogReviewRefreshBarrier] = [:]
    private var disprovedReviews: [DisprovedReview: CatalogReviewReadFailure] = [:]
    private var keySaveGates: [UUID: KeySaveGate] = [:]
    private var keySaveReservations: [CatalogKeyBinding.Slot: UUID] = [:]
    private var keySaveEntries: [CatalogKeyBinding.Slot: KeySaveEntry] = [:]
    private(set) var baselineRevision = 0
    @ObservationIgnored private var authorizations: [WeakAuthorization] = []
    @ObservationIgnored private weak var installed: CatalogInstalledStore?
    @ObservationIgnored private var installedAccountID: String?
    let nowMilliseconds: @Sendable () -> Int
    private let makeRequestKey: () -> String
    private let connectionAvailable: (any ManagementClient) -> Bool
    private let deletionGate: AccountDeletionGate?

    init(nowMilliseconds: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
         makeRequestKey: @escaping () -> String = { UUID().uuidString },
         deletionGate: AccountDeletionGate? = nil,
         connectionAvailable: @escaping (any ManagementClient) -> Bool = { client in
             if let client = client as? FedManagementClient, case .closed = client.reachabilitySnapshot.state { return false }
             return true
         }) {
        self.nowMilliseconds = nowMilliseconds
        self.deletionGate = deletionGate
        self.makeRequestKey = makeRequestKey
        self.connectionAvailable = connectionAvailable
    }

    /// Revoke obsolete authorizations before a paired list or credential is
    /// changed. The new bindings cannot be used until the change is published.
    func revokeObsoleteBindings(accountID: String?, computers: [CatalogInstalledStore.Computer]) {
        defer {
            closeStaleKeySaves()
            pruneKeySaves()
        }
        let accountID = accountID.flatMap { $0.isEmpty ? nil : $0 }
        guard self.accountID == accountID else { accountLifetime.revoke(); return }
        let incoming = Dictionary(computers.map { ($0.publicKey, $0.clientID) }, uniquingKeysWith: { first, _ in first })
        for (key, peer) in peers {
            if let clientID = incoming[key] {
                if clientID != peer.installed.clientID { peer.connection.revoke() }
            } else {
                peer.pairing.revoke()
            }
        }
    }

    func setLiveBindings(accountID: String?, computers: [CatalogInstalledStore.Computer]) {
        let accountID = accountID.flatMap { $0.isEmpty ? nil : $0 }
        revokeObsoleteBindings(accountID: accountID, computers: computers)
        if self.accountID != accountID || !accountLifetime.isLive {
            accountLifetime.revoke()
            accountLifetime = CatalogReviewLifetime(gate: deletionGate)
            self.accountID = accountID
            peers = [:]
            entries = [:]
            notices = [:]
            barriers = [:]
            disprovedReviews = [:]
        }
        guard let accountID else { return }
        var next: [String: Binding] = [:]
        for computer in computers where next[computer.publicKey] == nil {
            let identity = computer.installedBinding(accountID: accountID)
            let prior = peers[computer.publicKey]
            if let prior, prior.isLive, prior.installed == identity {
                next[computer.publicKey] = prior
            } else {
                let pairing: CatalogReviewLifetime
                if let prior, prior.pairing.isLive { pairing = prior.pairing }
                else { pairing = CatalogReviewLifetime() }
                next[computer.publicKey] = Binding(installed: identity, client: computer.client, account: accountLifetime,
                                                  pairing: pairing, connection: CatalogReviewLifetime())
            }
        }
        let revokedKeys = Set(peers.compactMap { key, peer in !peer.pairing.isLive ? key : nil })
        if peers.mapValues({ ObjectIdentifier($0.connection) }) != next.mapValues({ ObjectIdentifier($0.connection) }) {
            for (package, entry) in entries where peers[entry.computerKey]?.connection !== next[entry.computerKey]?.connection {
                entries[package]?.check = nil
            }
            peers = next
            let pairings = Set(next.values.map { ObjectIdentifier($0.pairing) })
            disprovedReviews = disprovedReviews.filter { pairings.contains($0.key.pairing) }
            entries = entries.filter { next[$0.value.computerKey] != nil && !revokedKeys.contains($0.value.computerKey) }
            notices = notices.filter { next[$0.value.notice.computerKey] != nil && !revokedKeys.contains($0.value.notice.computerKey) }
            barriers = barriers.filter { next[$0.value.computerKey] != nil && !revokedKeys.contains($0.value.computerKey) }
        }
    }

    func binding(accountID: String, computerKey: String) -> Binding? {
        guard self.accountID == accountID, let peer = peers[computerKey], peer.isLive else { return nil }
        return peer
    }

    func authorize(_ offer: CatalogReviewOffer, on binding: Binding,
                   reviewIdentity: CatalogReview.Identity? = nil, keyGroups: [CatalogKeyBinding.Group] = []) -> Authorization? {
        guard binding.isLive, binding.installed == offer.binding,
              entries[offer.package] == nil, notices[offer.package] == nil else { return nil }
        let authorization = Authorization(offer: offer, binding: binding, reviewIdentity: reviewIdentity,
                                          keySlots: Set(keyGroups.map { $0.slot(on: binding.installed.computerKey) }))
        authorizations.removeAll { $0.value == nil }
        authorizations.append(.init(value: authorization))
        if reviewIdentity != nil { pruneKeySaves() }
        return authorization
    }

    func keySaveReadFailure(_ review: CatalogReview.Identity, on binding: Binding) -> CatalogReviewReadFailure? {
        disprovedReviews[DisprovedReview(review, on: binding)]
    }

    func invalidateFromKeySave(_ failure: CatalogReviewReadFailure, for lease: CatalogKeyBinding.Lease) -> Bool {
        let binding = lease.binding
        guard failure.invalidatesReview, binding.peer.isLive else { return false }
        let disproved = DisprovedReview(binding.review, on: binding.peer)
        var retirePresenter = false
        for item in authorizations {
            guard let authorization = item.value, authorization.binding.pairing === binding.peer.pairing,
                  let review = authorization.reviewIdentity, DisprovedReview(review, on: authorization.binding) == disproved
            else { continue }
            let unsubmitted = authorization.invalidateFromRead(failure)
            if authorization === binding.authorization { retirePresenter = unsubmitted }
        }
        disprovedReviews[disproved] = failure
        closeStaleKeySaves(except: lease.id)
        return retirePresenter
    }

    func registerKeySave(_ save: CatalogKeySave) {
        keySaveGates[save.lease.id] = KeySaveGate(lease: save.lease, close: { [weak save] in save?.close() })
    }

    func endKeySave(_ id: UUID) {
        guard let gate = keySaveGates.removeValue(forKey: id) else { return }
        let slot = gate.lease.binding.slot
        if keySaveReservations[slot] == id { keySaveReservations[slot] = nil }
    }

    func availableKeySaveOpening(for slot: CatalogKeyBinding.Slot, authorization: Authorization) -> KeySaveOpening? {
        guard keySaveReservations[slot] == nil else { return nil }
        return keySaveOpening(for: slot, authorization: authorization)
    }

    func canOpenKeySave(_ binding: CatalogKeyBinding) -> Bool {
        availableKeySaveOpening(for: binding.slot, authorization: binding.authorization) == binding.opening
    }

    private func keySaveOpening(for slot: CatalogKeyBinding.Slot, authorization: Authorization) -> KeySaveOpening? {
        let peer = authorization.binding
        guard authorization.canStartRead, authorization.keySlots.contains(slot) else { return nil }
        guard let entry = keySaveEntries[slot] else { return .initial }
        guard entry.peer.stillPaired, entry.peer.pairing === peer.pairing,
              !entry.checking, entry.outcome == .notSent else { return nil }
        return .replacing(entry.reference)
    }

    /// Reserve before any await, so only the form that owns the input can authenticate.
    func reserveKeySave(_ lease: CatalogKeyBinding.Lease) -> Bool {
        closeStaleKeySaves()
        pruneKeySaves()
        let binding = lease.binding
        guard lease.isLive, keySaveGates[lease.id]?.lease === lease, canOpenKeySave(binding) else { return false }
        keySaveReservations[binding.slot] = lease.id
        return true
    }

    /// From the moment the request enters transport, closing the form no longer releases the slot.
    func beginKeySave(_ lease: CatalogKeyBinding.Lease) -> KeySaveReference? {
        let binding = lease.binding
        let slot = binding.slot
        guard lease.isLive, keySaveReservations[slot] == lease.id,
              keySaveOpening(for: slot, authorization: binding.authorization) == binding.opening else { return nil }
        let reference = KeySaveReference(id: lease.id, slot: slot, review: binding.review, group: binding.group,
                                         originNames: binding.originNames, providerName: binding.provider.name)
        keySaveEntries[slot] = KeySaveEntry(reference: reference, peer: binding.peer)
        keySaveReservations[slot] = nil
        return reference
    }

    func finishKeySave(_ reference: KeySaveReference, outcome: CatalogKeyClient.Outcome) {
        guard let entry = keySaveEntries[reference.slot], entry.reference == reference,
              entry.peer.stillPaired, entry.outcome == nil else { return }
        keySaveEntries[reference.slot]?.outcome = Self.keySaveOutcome(outcome, on: entry.peer)
        pruneKeySaves()
    }

    func keySaveReference(for slot: CatalogKeyBinding.Slot, on peer: Binding) -> KeySaveReference? {
        guard peer.isLive, let entry = keySaveEntries[slot], entry.peer.stillPaired,
              entry.peer.pairing === peer.pairing else { return nil }
        return entry.reference
    }

    func keySaveStatus(for action: CatalogKeyOutcomeBinding) -> KeySaveStatus? {
        guard let entry = keySaveEntry(for: action) else { return nil }
        guard let outcome = entry.outcome else { return .sending }
        return .outcome(Self.keySaveOutcome(outcome, on: entry.peer), checking: entry.checking)
    }

    func checkKeySave(_ action: CatalogKeyOutcomeBinding) -> Task<Void, Never>? {
        guard let entry = keySaveEntry(for: action), !entry.checking,
              entry.peer.isLive, case .checkable(let effect)? = entry.outcome else { return nil }
        let reference = entry.reference
        let slot = reference.slot
        keySaveEntries[slot]?.checking = true
        return Task {
            guard entry.peer.stillPaired, keySaveEntries[slot]?.reference == reference else { return }
            let outcome: CatalogKeyClient.Outcome
            if entry.peer.isLive {
                outcome = await CatalogKeyClient(management: entry.peer.client).checkStatus(effect: effect)
            } else {
                outcome = .unconfirmed
            }
            guard entry.peer.stillPaired, keySaveEntries[slot]?.reference == reference else { return }
            keySaveEntries[slot]?.outcome = Self.keySaveOutcome(outcome, on: entry.peer)
            keySaveEntries[slot]?.checking = false
            pruneKeySaves()
        }
    }

    private func keySaveEntry(for action: CatalogKeyOutcomeBinding) -> KeySaveEntry? {
        let peer = action.authorization.binding
        let slot = action.group.slot(on: peer.installed.computerKey)
        guard action.isCurrent, action.authorization.keySlots.contains(slot),
              keySaveReference(for: slot, on: peer) == action.entry else { return nil }
        return keySaveEntries[slot]
    }

    private static func keySaveOutcome(_ outcome: CatalogKeyClient.Outcome, on peer: Binding) -> CatalogKeyClient.Outcome {
        if case .checkable = outcome, !peer.isLive { return .unconfirmed }
        return outcome
    }

    private func pruneKeySaves() {
        guard !keySaveEntries.isEmpty else { return }
        let now = nowMilliseconds()
        keySaveEntries = keySaveEntries.filter { slot, entry in
            guard entry.peer.stillPaired else { return false }
            if entry.outcome == nil || entry.checking { return true }
            let review = entry.reference.review
            if now < review.expiresAtMilliseconds, keySaveReadFailure(review, on: entry.peer) == nil { return true }
            // A different live review may still expose the same connection slot.
            return authorizations.contains {
                guard let authorization = $0.value, authorization.canStartRead,
                      authorization.binding.pairing === entry.peer.pairing, authorization.keySlots.contains(slot),
                      let review = authorization.reviewIdentity, now < review.expiresAtMilliseconds else { return false }
                return keySaveReadFailure(review, on: authorization.binding) == nil
            }
        }
    }

    func hasActiveKeySave(for authorization: Authorization) -> Bool {
        keySaveGates.values.contains {
            let binding = $0.lease.binding
            return binding.peer.pairing === authorization.binding.pairing && binding.review == authorization.reviewIdentity
                && $0.lease.isLive
        }
    }

    private func closeStaleKeySaves(for package: CatalogPackageID? = nil, except id: UUID? = nil) {
        for gate in keySaveGates.values where gate.lease.id != id {
            guard !gate.lease.isLive || gate.lease.binding.authorization.offer.package == package else { continue }
            gate.close()
        }
    }

    func attachInstalled(_ installed: CatalogInstalledStore, accountID: String) {
        if let previous = self.installed, previous !== installed { retireUnwatchedReviews() }
        self.installed?.didCompleteRead = nil
        self.installed?.probeReview = nil
        self.installed = installed
        self.installedAccountID = accountID
        installed.didCompleteRead = { [weak self] in self?.observe($0) }
        installed.probeReview = { [weak self] identity in
            guard let self, let binding = binding(accountID: identity.accountID, computerKey: identity.computerKey),
                  binding.installed == identity else { return nil }
            // A closed connection is a definite no until it reconnects. A nil
            // answer would make later computers wait for a probe that never ran.
            guard connectionAvailable(binding.client) else { return .unavailable }
            let support = await CatalogReviewOffer.Support.probe(binding.client) { binding.isLive }
            return binding.isLive ? support : nil
        }
    }

    func detachInstalled(_ installed: CatalogInstalledStore) {
        guard self.installed === installed else { return }
        retireUnwatchedReviews()
        installed.didCompleteRead = nil
        installed.probeReview = nil
        self.installed = nil
        installedAccountID = nil
    }

    /// Installed reads are what keep each review's baseline current. When the
    /// store that reports them is replaced or detached, no review can rely on
    /// its earlier reads, so every open key save closes and every review must
    /// be checked again.
    private func retireUnwatchedReviews() {
        for gate in keySaveGates.values { gate.close() }
        authorizations.removeAll { $0.value == nil }
        for authorization in authorizations { authorization.value?.baseline.invalidate() }
        baselineRevision &+= 1
    }

    func observe(_ completion: CatalogInstalledCompletion) {
        guard binding(accountID: completion.binding.accountID, computerKey: completion.binding.computerKey)?.installed
                == completion.binding else { return }
        authorizations.removeAll { $0.value == nil }
        var invalidated = false
        for lease in authorizations {
            guard let baseline = lease.value?.baseline, baseline.isCurrent else { continue }
            baseline.observe(completion)
            if !baseline.isCurrent { invalidated = true }
        }
        if invalidated { baselineRevision &+= 1 }
        closeStaleKeySaves()
        for (key, var barrier) in barriers where barrier.awaitingPreparingRead {
            barrier.observe(completion)
            if !barrier.awaitingPreparingRead { barriers[key] = barrier }
        }
    }

    func barrier(for package: CatalogPackageID) -> CatalogReviewRefreshBarrier? { barriers[package] }

    func pendingChange(for package: CatalogPackageID, accountID: String) -> CatalogReviewRequest.Change? {
        guard self.accountID == accountID, accountLifetime.isLive else { return nil }
        return entries[package]?.selector.target.change
    }

    func ownsPendingReview(for package: CatalogPackageID, accountID: String, authorization: Authorization) -> Bool {
        guard self.accountID == accountID, accountLifetime.isLive else { return false }
        return entries[package]?.owner === authorization
    }

    func sharedDisplay(for package: CatalogPackageID, accountID: String) -> (link: Link, change: CatalogReviewRequest.Change)? {
        guard self.accountID == accountID, accountLifetime.isLive else { return nil }
        if let entry = entries[package] { return (entry.link, entry.selector.target.change) }
        if let notice = notices[package] { return (notice.link, notice.target.change) }
        return nil
    }

    func pending(for package: CatalogPackageID, accountID: String) -> Pending? {
        guard self.accountID == accountID, accountLifetime.isLive, let entry = entries[package] else { return nil }
        switch entry.phase {
        case .applying: return .applying(computerKey: entry.computerKey)
        case .ambiguous:
            // The live client's connection state is protected by a lock, not
            // Observation. Re-evaluate the button when that state changes.
            _ = installed?.connectionRevision
            let available = binding(accountID: accountID, computerKey: entry.computerKey).map { connectionAvailable($0.client) } ?? false
            return .ambiguous(computerKey: entry.computerKey, origin: entry.selector.origin,
                              canCheck: available && entry.check == nil, checking: entry.check != nil,
                              readFailed: entry.readFailed)
        }
    }

    func links(accountID: String) -> [Link] {
        guard self.accountID == accountID, accountLifetime.isLive else { return [] }
        return (entries.values.map(\.link) + notices.values.map(\.link)).sorted {
            ($0.package.kind, $0.package.name) < ($1.package.kind, $1.package.name)
        }
    }

    func consumeNotice(for package: CatalogPackageID, accountID: String)
        -> (notice: Notice, pairing: CatalogReviewLifetime, target: CatalogReview.DirectTarget, link: Link)? {
        guard let pending = notices[package],
              let peer = binding(accountID: accountID, computerKey: pending.notice.computerKey) else { return nil }
        notices[package] = nil
        return (pending.notice, peer.pairing, pending.target, pending.link)
    }

    func notice(for package: CatalogPackageID, accountID: String) -> Notice? {
        guard self.accountID == accountID, accountLifetime.isLive else { return nil }
        return notices[package]?.notice
    }

    func suppressesOffer(for package: CatalogPackageID) -> Bool {
        entries[package] != nil || notices[package] != nil
    }

    func rememberApplyingReview(_ id: String, on binding: Binding, link: Link, target: CatalogReview.DirectTarget) {
        guard binding.isLive, !suppressesOffer(for: link.package) else { return }
        closeStaleKeySaves(for: link.package)
        entries[link.package] = Entry(link: link, computerKey: binding.installed.computerKey, selector: .review(id: id, target: target),
                                      didFinish: nil, phase: .ambiguous(effect: nil, lookupUnknown: false))
    }

    /// Claim on the main actor before creating the task. The transport closes over
    /// immutable request data and revocable bindings, not the visit or its picks.
    ///
    /// `signed` are the permissions for ticks that need a signature, so there's no pending installation before there is one. `isKeyCurrent`
    /// says up to the last moment whether the computer still knows the key that has signed.
    func claim(review: CatalogReview, selections: [String: [String]], flowAccess: Set<CatalogReview.PackageVersion> = [],
               signed: SignedReviewGrants? = nil, isKeyCurrent: @escaping @Sendable () -> Bool = { true }, authorization: Authorization,
               didFinish: @escaping DidFinish) -> Task<Void, Never>? {
        let package = authorization.offer.package
        let now = nowMilliseconds
        guard !suppressesOffer(for: package), !hasActiveKeySave(for: authorization),
              keySaveReadFailure(review.identity, on: authorization.binding) == nil,
              authorization.isCurrent, authorization.reviewIdentity == review.identity,
              let decision = try? review.decision(for: authorization.offer.target, selections: selections, flowAccess: flowAccess,
                                                  signed: signed, nowMilliseconds: now()), authorization.claim() else { return nil }
        let key = makeRequestKey()
        let binding = authorization.binding
        let entry = Entry(link: .init(package: package, title: review.subject.title ?? package.name),
                          computerKey: binding.installed.computerKey, selector: .own(key: key, target: decision.target),
                          didFinish: didFinish, owner: authorization, phase: .applying)
        closeStaleKeySaves(for: package)
        entries[package] = entry
        let client = CatalogReviewClient(management: binding.client)
        // Too late for the review is too late for its permissions, and the other way round.
        let expiry = min(decision.identity.expiresAtMilliseconds, signed.map { Int(clamping: $0.cutoffMs) } ?? .max)
        return Task {
            var result = await CatalogReviewDispatch.apply(decision, key: key, client: client, didReturn: {
                authorization.dispatchReturned()
            }) {
                now() < expiry && authorization.isCurrent && isKeyCurrent()
            }
            guard binding.stillPaired else { return }
            // A direct receipt still belongs to this pairing. A new read, on
            // the other hand, must never start on a client that was replaced.
            if case .ambiguous(let effect?, true) = result,
               let current = self.binding(accountID: binding.installed.accountID, computerKey: entry.computerKey) {
                let lookup = await CatalogReviewDispatch.lookup(effect, client: CatalogReviewClient(management: current.client))
                guard binding.stillPaired else { return }
                if current.isLive { result = lookup.result }
            }
            finish(result, package: package, id: entry.id, accountID: binding.installed.accountID)
        }
    }

    func checkStatus(for package: CatalogPackageID, accountID: String) -> Task<Void, Never>? {
        guard var entry = entries[package], case .ambiguous(let effect, let lookupUnknown) = entry.phase,
              entry.check == nil, let binding = binding(accountID: accountID, computerKey: entry.computerKey),
              connectionAvailable(binding.client) else { return nil }
        let check = UUID()
        entry.check = check
        entry.readFailed = false
        entries[package] = entry
        let client = CatalogReviewClient(management: binding.client)
        return Task {
            defer {
                if entries[package]?.check == check { entries[package]?.check = nil }
            }
            guard binding.isLive, entries[package]?.check == check else { return }
            if let effect, lookupUnknown {
                let lookup = await CatalogReviewDispatch.lookup(effect, client: client)
                guard binding.isLive, entries[package]?.check == check else { return }
                finish(lookup.result, package: package, id: entry.id, accountID: accountID, check: check)
                // While the retained answer is unknown, a key may belong to a
                // different request. Only a final lookup failure permits a read now.
                guard lookup.readKeyNow, entries[package]?.check == check else { return }
            }
            do {
                let body = try await client.read(CatalogReviewRequest.status(entry.selector.wire))
                guard binding.isLive, entries[package]?.check == check,
                      let outcome = CatalogReviewOutcome.status(body) else { return }
                finish(.terminal(outcome), package: package, id: entry.id, accountID: accountID, check: check)
            } catch {
                guard binding.isLive, entries[package]?.check == check else { return }
                entries[package]?.readFailed = true
            }
        }
    }

    private func finish(_ result: CatalogReviewDispatch.Result, package: CatalogPackageID, id: UUID, accountID: String,
                        check: UUID? = nil) {
        guard self.accountID == accountID, accountLifetime.isLive,
              let entry = entries[package], entry.id == id, entry.check == check else { return }
        switch result {
        case .ambiguous(let effect, let lookupUnknown):
            entries[package]?.phase = .ambiguous(effect: effect, lookupUnknown: lookupUnknown)
        case .notSent:
            entries[package] = nil
            _ = entry.didFinish?(result)
        case .terminal(let outcome, _):
            if case .applied = outcome {
                let cutoff = ContinuousClock.now
                barriers[package] = .init(package: package, accountID: accountID, computerKey: entry.computerKey, outcomeAt: cutoff)
                if installedAccountID == accountID {
                    installed?.refreshInstalled(accountID: accountID, startedAfter: cutoff)
                }
            }
            entries[package] = nil
            if entry.didFinish?(result) != true {
                let notice = Notice(computerKey: entry.computerKey, outcome: outcome, origin: entry.selector.origin)
                notices[package] = UnshownNotice(link: entry.link, notice: notice, target: entry.selector.target)
            }
        }
    }
}
