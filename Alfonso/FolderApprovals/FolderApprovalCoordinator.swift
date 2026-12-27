import Foundation
import Observation
import SubcFed

/// A Project visit uses the identity established by resolving the Fonso's
/// current holder, not the project inferred from a folder path or display name.
enum FolderApprovalScope: Equatable, Sendable {
    case computer
    case project(fonsoID: Data, projectID: Data)

    func includes(_ target: FolderApprovalTarget) -> Bool {
        switch (self, target) {
        case (.computer, _): true
        case let (.project(_, projectID), .project(owner, _, _)): projectID == Data(owner.utf8)
        default: false
        }
    }
}

@MainActor @Observable
final class FolderApprovalCoordinator {
    typealias Binding = CatalogReviewStore.Binding
    typealias ResolveBinding = @MainActor (String, String) -> Binding?

    struct Peer: Hashable {
        let account: String
        let key: String
        let pairing: ObjectIdentifier

        init(_ binding: Binding) {
            account = binding.installed.accountID
            key = binding.installed.computerKey
            pairing = ObjectIdentifier(binding.pairing)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pairing == rhs.pairing && lhs.account.utf8.elementsEqual(rhs.account.utf8)
                && lhs.key.utf8.elementsEqual(rhs.key.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(pairing)
            hasher.combine(Data(account.utf8))
            hasher.combine(Data(key.utf8))
        }
    }

    struct Key: Hashable {
        let peer: Peer
        let method: FedOperation
        let locator: Data

        init(_ binding: Binding, _ target: FolderApprovalTarget) {
            peer = Peer(binding)
            method = target.operation
            switch target {
            case let .project(_, root, _): locator = Data(root.utf8)
            case let .workspace(id, _, _): locator = Data(id.utf8)
            }
        }
    }

    enum Phase: Equatable {
        case waiting
        case checking
        case unresolved
        /// A definite result kept for the next visit of the attempt's page.
        case settled(Outcome)
    }

    /// The definite results worth showing after the page is left. A folder
    /// that changed after a possible send, or a request withdrawn before it
    /// was handed to the transport, is not one of them.
    enum Outcome: Equatable {
        case approved
        case refused(String)
        case notSent

        init?(_ notice: Notice?) {
            switch notice {
            case .refused(let text): self = .refused(text)
            case .notSent: self = .notSent
            case .changed, nil: return nil
            }
        }
    }

    struct Status: Equatable, Identifiable {
        let id: UUID
        let path: FolderApprovalPath
        let target: FolderApprovalTarget
        let phase: Phase

        var kind: FolderApprovalKind { target.kind }
    }

    enum Notice: Equatable {
        case changed, notSent, refused(String)

        var message: String {
            switch self {
            case .changed: FolderApprovalRefusal.stale
            case .notSent: String(localized: .FolderApprovals.foldersRequestNotSent)
            case .refused(let text): text
            }
        }
    }

    struct Recovery {
        let binding: Binding
        let inventory: FolderApprovalInventory?
        let revision: UInt64
        let notice: Notice?
        let canPresentInventory: Bool
    }

    struct ReadCompletion: Sendable {
        let revision: UInt64
        let recipient: ObjectIdentifier?
    }

    struct Attempt {
        let id = UUID()
        let key: Key
        let binding: Binding
        let scope: FolderApprovalScope
        let target: FolderApprovalTarget
        let path: FolderApprovalPath
        let permit: CatalogReviewLifetime

        func mayDispatch(sessionIsCurrent: @Sendable () -> Bool) -> Bool {
            binding.isLive && sessionIsCurrent() && permit.isLive
        }
    }

    private struct Entry {
        let attempt: Attempt
        var phase: Phase = .waiting
        var enteredTrackedCall = false
        var effect: String?
        /// The start order of the newest inventory read applied to this queued
        /// attempt. It begins at the last read ID issued when the attempt was
        /// reserved, so only reads that began after the reservation count.
        var evidence: UInt64
        /// The same ordering for answers about whether the computer offers
        /// this attempt's operation, kept apart from inventory reads.
        var offerEvidence: UInt64
    }

    /// A result is kept with the binding, page and exact folder it belongs to.
    private struct Kept {
        let binding: Binding
        let scope: FolderApprovalScope
        let status: Status
    }

    /// A page visit that lists this binding's attempts while its lifetime is live.
    private struct OpenVisit {
        let binding: Binding
        let scope: FolderApprovalScope
        let lifetime: CatalogReviewLifetime
    }

    private struct ReadBarrier {
        let binding: Binding
        let revision: UInt64
        var latestRead: UInt64 = 0
    }

    private let resolveBinding: ResolveBinding
    private var entries: [Key: Entry] = [:]
    private var barriers: [Peer: ReadBarrier] = [:]
    /// In memory only: an app restart forgets these results.
    @ObservationIgnored private var kept: [Kept] = []
    @ObservationIgnored private var openVisits: [ObjectIdentifier: OpenVisit] = [:]
    @ObservationIgnored private var readers: [Peer: [UUID: AsyncStream<ReadCompletion>.Continuation]] = [:]
    @ObservationIgnored private var revision: UInt64 = 0

    init(resolveBinding: @escaping ResolveBinding) {
        self.resolveBinding = resolveBinding
    }

    func pruneRevokedBindings() {
        entries = entries.filter { $0.value.attempt.binding.stillPaired }
        barriers = barriers.filter { $0.value.binding.stillPaired }
        kept = kept.filter { $0.binding.stillPaired }
        openVisits = openVisits.filter { $0.value.binding.stillPaired && $0.value.lifetime.isLive }
    }

    /// Records a page visit as open and hands it, once, the results kept for
    /// exactly its page on its binding. A result handed out is forgotten.
    func openVisit(_ lifetime: CatalogReviewLifetime, on binding: Binding,
                   in scope: FolderApprovalScope) -> [Status] {
        openVisits = openVisits.filter { $0.value.lifetime.isLive }
        guard binding.isLive, lifetime.isLive else { return [] }
        openVisits[ObjectIdentifier(lifetime)] = OpenVisit(binding: binding, scope: scope, lifetime: lifetime)
        let peer = Peer(binding)
        var claimed: [Status] = []
        kept.removeAll { result in
            guard result.binding.stillPaired, Peer(result.binding) == peer, result.scope == scope else { return false }
            claimed.append(result.status)
            return true
        }
        return claimed.sorted { $0.path.value.utf8.lexicographicallyPrecedes($1.path.value.utf8) }
    }

    private func isListedByOpenVisit(_ attempt: Attempt) -> Bool {
        openVisits.values.contains {
            $0.lifetime.isLive && $0.binding.isLive && Peer($0.binding) == attempt.key.peer
                && $0.scope.includes(attempt.target)
        }
    }

    /// Clears a settled attempt. A page listing it reports the result itself;
    /// otherwise a definite result is kept for the next visit of its page.
    private func settle(_ attempt: Attempt, as outcome: Outcome?) {
        entries[attempt.key] = nil
        guard let outcome, attempt.binding.stillPaired, !isListedByOpenVisit(attempt) else { return }
        kept.removeAll {
            Peer($0.binding) == attempt.key.peer && $0.scope == attempt.scope && $0.status.target == attempt.target
        }
        kept.append(Kept(binding: attempt.binding, scope: attempt.scope, status: Status(
            id: attempt.id, path: attempt.path, target: attempt.target, phase: .settled(outcome))))
    }

    func statuses(on binding: Binding, in scope: FolderApprovalScope) -> [Status] {
        guard binding.isLive else { return [] }
        let peer = Peer(binding)
        return entries.values.compactMap { entry in
            let attempt = entry.attempt
            guard attempt.binding.stillPaired, attempt.key.peer == peer, scope.includes(attempt.target) else { return nil }
            return Status(id: attempt.id, path: attempt.path, target: attempt.target, phase: entry.phase)
        }.sorted { $0.path.value.utf8.lexicographicallyPrecedes($1.path.value.utf8) }
    }

    func reservedTarget(for target: FolderApprovalTarget, on binding: Binding) -> FolderApprovalTarget? {
        guard let attempt = entries[Key(binding, target)]?.attempt, attempt.binding.stillPaired else { return nil }
        return attempt.target
    }

    func reserve(_ target: FolderApprovalTarget, path: FolderApprovalPath, on binding: Binding,
                 in scope: FolderApprovalScope) -> Attempt? {
        guard binding.isLive, scope.includes(target), path.value.utf8.elementsEqual(target.root.utf8) else { return nil }
        let key = Key(binding, target)
        guard entries[key] == nil else { return nil }
        let attempt = Attempt(key: key, binding: binding, scope: scope, target: target,
                              path: path, permit: CatalogReviewLifetime())
        entries[key] = Entry(attempt: attempt, evidence: revision, offerEvidence: revision)
        return attempt
    }

    func abandonBeforeCall(_ attempt: Attempt) {
        attempt.permit.revoke()
        // After handoff only the transport can prove whether the request left.
        if isCurrent(attempt), entries[attempt.key]?.enteredTrackedCall == false { entries[attempt.key] = nil }
    }

    /// Any visit can disprove a queued selection. Do this before awaiting
    /// offers, and before asking whether the reading page may draw its list:
    /// the ID from beginInventoryRead, not the page revision, decides which
    /// attempts a read can speak for. A read that began before an attempt was
    /// reserved, or before a read already applied to it, is ignored for it.
    func observe(_ inventory: FolderApprovalInventory?, readID: UInt64, on binding: Binding) {
        guard binding.isLive else { return }
        let peer = Peer(binding)
        for (key, entry) in entries where entry.phase == .waiting && entry.attempt.key.peer == peer
            && entry.evidence < readID {
            entries[key]?.evidence = readID
            if inventory?.canSelect(entry.attempt.target) != true { abandonBeforeCall(entry.attempt) }
        }
    }

    /// Takes the next ID in the read sequence when an offer check starts. It
    /// orders the answer against reservations and other answers, but is not
    /// an inventory read, so it never supersedes a status read.
    func beginOfferCheck() -> UInt64 {
        revision &+= 1
        return revision
    }

    /// A no-offer answer stops waiting attempts for its operation only if its
    /// check began after the attempt was reserved and after the newest answer
    /// already applied to it. An offer answer only records that newer fact.
    func observeOffer(_ offered: Bool, for operation: FedOperation, offerID: UInt64, on binding: Binding) {
        guard binding.isLive else { return }
        let peer = Peer(binding)
        for (key, entry) in entries where entry.phase == .waiting && entry.attempt.key.peer == peer
            && entry.attempt.key.method == operation && entry.offerEvidence < offerID {
            entries[key]?.offerEvidence = offerID
            if !offered { abandonBeforeCall(entry.attempt) }
        }
    }

    /// A later inventory request supersedes a status read without making the
    /// other open pages refresh one another on every ordinary read.
    @discardableResult
    func beginInventoryRead(on binding: Binding) -> UInt64 {
        revision &+= 1
        barriers[Peer(binding), default: ReadBarrier(binding: binding, revision: 0)].latestRead = revision
        return revision
    }

    func readRevision(on binding: Binding) -> UInt64 { barriers[Peer(binding)]?.revision ?? 0 }

    func completedReads(on binding: Binding) -> AsyncStream<ReadCompletion> {
        let peer = Peer(binding)
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ReadCompletion.self, bufferingPolicy: .bufferingNewest(1))
        readers[peer, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                self?.readers[peer]?[id] = nil
                if self?.readers[peer]?.isEmpty == true { self?.readers[peer] = nil }
            }
        }
        return stream
    }

    private func fenceReads(on binding: Binding) -> UInt64 {
        revision &+= 1
        barriers[Peer(binding)] = ReadBarrier(binding: binding, revision: revision)
        return revision
    }

    private func completeRead(on binding: Binding, recipient: ObjectIdentifier?) -> UInt64 {
        let revision = fenceReads(on: binding)
        if let observers = readers[Peer(binding)] {
            for continuation in observers.values {
                continuation.yield(ReadCompletion(revision: revision, recipient: recipient))
            }
        }
        return revision
    }

    private func isCurrent(_ attempt: Attempt) -> Bool {
        attempt.binding.stillPaired && entries[attempt.key]?.attempt.id == attempt.id
    }

    private func liveBinding(for attempt: Attempt) -> Binding? {
        let peer = attempt.key.peer
        guard let binding = resolveBinding(peer.account, peer.key), binding.isLive, Peer(binding) == peer else { return nil }
        return binding
    }

    func dispatch(_ attempt: Attempt, recipient: ObjectIdentifier,
                  sessionIsCurrent: @escaping @Sendable () -> Bool) async -> Recovery? {
        guard isCurrent(attempt), attempt.mayDispatch(sessionIsCurrent: sessionIsCurrent) else {
            abandonBeforeCall(attempt)
            return nil
        }
        let request = FolderApprovalWire.request(for: attempt.target)
        entries[attempt.key]?.enteredTrackedCall = true
        _ = fenceReads(on: attempt.binding)
        let notice: Notice?
        let effect: String?
        do {
            let reply = try await attempt.binding.client.callTracked(
                method: request.method, params: request.params,
                dispatchAllowed: { attempt.mayDispatch(sessionIsCurrent: sessionIsCurrent) })
            validateReceipt(reply.body, for: attempt.target)
            notice = nil
            effect = nil
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let cause = tracked?.underlying ?? error
            if Self.isNotSent(cause) {
                notice = .notSent
                effect = nil
            } else if (cause as? ManagementCallError)?.malformedReply != true, cause.managementCode != nil {
                notice = .refused(FolderApprovalRefusal.message(for: cause))
                effect = nil
            } else {
                notice = nil
                effect = tracked?.effect
            }
        }
        attempt.permit.revoke()
        guard isCurrent(attempt) else { return nil }
        // A read begun before the tracked call returned is never post-write evidence.
        _ = fenceReads(on: attempt.binding)
        entries[attempt.key]?.phase = .checking
        entries[attempt.key]?.effect = effect
        return await recover(attempt, notice: notice, recipient: recipient)
    }

    private static func isNotSent(_ error: any Error) -> Bool {
        if error is UndispatchedCallError || error is ManagementDispatchVeto { return true }
        if case .mutationNotSent? = error.managementFedFailure { return true }
        return false
    }

    func checkStatus(_ id: UUID, on binding: Binding, in scope: FolderApprovalScope,
                     recipient: ObjectIdentifier) async -> Recovery? {
        guard binding.isLive, let entry = entries.values.first(where: { $0.attempt.id == id }),
              entry.phase == .unresolved, isCurrent(entry.attempt), entry.attempt.key.peer == Peer(binding),
              scope.includes(entry.attempt.target) else { return nil }
        entries[entry.attempt.key]?.phase = .checking
        return await recover(entry.attempt, notice: nil, recipient: recipient)
    }

    private func recover(_ attempt: Attempt, notice initialNotice: Notice?, recipient: ObjectIdentifier) async -> Recovery? {
        var notice = initialNotice
        let original = attempt.binding
        if notice == nil, original.isLive, let effect = entries[attempt.key]?.effect {
            let outcome = await original.client.settledMutation(effect: effect, method: attempt.key.method.rawValue)
            guard isCurrent(attempt) else { return nil }
            // A lookup that returned after its binding was replaced does not
            // resolve the attempt. The current client can only read inventory.
            if original.isLive {
                switch outcome {
                case .reply(let body): validateReceipt(body, for: attempt.target)
                case .refused(let error):
                    let message = error.managementCode == nil ? FolderApprovalRefusal.refused
                        : FolderApprovalRefusal.message(for: error)
                    notice = .refused(message)
                case .notSent: notice = .notSent
                case .unknown, .indeterminate: break
                }
            }
        }

        guard isCurrent(attempt), let binding = liveBinding(for: attempt) else {
            finishWithoutRead(attempt, notice: notice)
            return nil
        }
        let readID = beginInventoryRead(on: binding)
        let inventory = try? await Self.read(binding.client)
        // Queued attempts take this evidence by read order even when the
        // status read itself can no longer settle or present anything.
        observe(inventory, readID: readID, on: binding)
        guard isCurrent(attempt), binding.isLive else {
            finishWithoutRead(attempt, notice: notice)
            return nil
        }
        // A superseded status read must neither retire the reservation nor
        // redraw an old list. A definite refusal still settles its own request.
        let canPresent = barriers[attempt.key.peer]?.latestRead == readID
        var clear = notice != nil
        var approved = false
        if !clear && canPresent {
            switch inventory?.lookup(attempt.target) {
            case .unchanged(.approved):
                clear = true
                approved = true
            case .absent, .changed:
                clear = true
                notice = .changed
            default: break
            }
        }
        if clear { settle(attempt, as: approved ? .approved : Outcome(notice)) }
        else { entries[attempt.key]?.phase = .unresolved }
        let completedAt = completeRead(on: binding, recipient: canPresent ? recipient : nil)
        return Recovery(binding: binding, inventory: inventory, revision: completedAt, notice: notice,
                        canPresentInventory: canPresent)
    }

    private func finishWithoutRead(_ attempt: Attempt, notice: Notice?) {
        guard isCurrent(attempt) else { return }
        if notice != nil { settle(attempt, as: Outcome(notice)) }
        else { entries[attempt.key]?.phase = .unresolved }
        if let current = liveBinding(for: attempt) {
            _ = completeRead(on: current, recipient: nil)
        }
    }

    /// Validate both direct and recovered replies without giving either reply
    /// authority over the row. Even a valid receipt requires a new inventory.
    private func validateReceipt(_ body: Data, for target: FolderApprovalTarget) {
        switch target {
        case .project: _ = try? FolderApprovalWire.projectReceipt(body, for: target)
        case .workspace: _ = try? FolderApprovalWire.workspaceReceipt(body, for: target)
        }
    }

    nonisolated static func read(_ client: any ManagementClient) async throws -> FolderApprovalInventory {
        let body = try await client.call(method: FedOperation.userScopeInventory.rawValue, params: [:])
        return try FolderApprovalInventory.decode(body)
    }
}
