import Foundation
import Observation

@MainActor @Observable final class PairingBatchCoordinator {
    struct ID: Hashable, Sendable {
        let peer: ObjectIdentifier
        let batch: String
        let watch: UUID
    }

    struct Presentation: Equatable {
        let id: ID
        let confirmer: String
        let snapshot: PairingBatchSnapshot
        let attemptedCount: Int?
        let checking: Set<Data>
        let pinnedKeys: Set<Data>
    }

    private final class Peer {
        let source: PairingBatchPeer
        var changes: Task<Void, Never>?
        var watch: Task<Void, Never>?
        var retiredWatch: Task<Void, Never>?
        var sessionID: String?
        var generation = UUID()

        init(_ source: PairingBatchPeer) { self.source = source }
    }

    @MainActor private final class WatchContext {
        let id = UUID()
        let generation: UUID
        let account: String
        let watch: PairingBatchWatch
        var run: Run?
        var closed = false

        init(generation: UUID, account: String, watch: PairingBatchWatch) {
            self.generation = generation
            self.account = account
            self.watch = watch
        }
    }

    @MainActor private final class Run {
        let id: ID
        let confirmer: String
        let generation: UUID
        let account: String
        let watch: PairingBatchWatch
        var snapshot: PairingBatchSnapshot
        var accepted: Set<Data>?
        var shown = false
        var sealed = false
        var finishing = false
        var saved: Set<Data> = []
        var checked: [Data: PairingBatchSnapshot.Target.State] = [:]
        var expiry: Task<Void, Never>?

        init(id: ID, confirmer: String, context: WatchContext, snapshot: PairingBatchSnapshot) {
            self.id = id
            self.confirmer = confirmer
            generation = context.generation
            account = context.account
            watch = context.watch
            self.snapshot = snapshot
        }
    }

    private(set) var current: Presentation?
    private var receiptRevision = 0
    var receipts: [PairingBatchReceipt] {
        _ = receiptRevision
        return receiptStore.read(account())
    }

    @ObservationIgnored private var peers: [ObjectIdentifier: Peer] = [:]
    @ObservationIgnored private var queue: [Run] = []
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var endBackgroundTime: (@MainActor () -> Void)?
    @ObservationIgnored private var backgroundRun: ID?
    private struct ReceiptCheck: Hashable { let account: String; let key: Data }
    @ObservationIgnored private var checking: Set<ReceiptCheck> = []
    private let save: @MainActor (PairedComputer, String) -> Bool
    private let background: PairingBatchBackgroundTime
    private let receiptStore: PairingBatchReceipt.Store
    private let status: @MainActor (PairingBatchReceipt, String) async throws -> PairingBatchSnapshot.Target.State
    private let account: () -> String
    private let pins: () -> Set<Data>
    private let now: () -> Date

    init(save: @escaping @MainActor (PairedComputer, String) -> Bool, background: PairingBatchBackgroundTime,
         receipts: PairingBatchReceipt.Store = .init(read: { _ in [] }, write: { _, _ in }),
         status: @escaping @MainActor (PairingBatchReceipt, String) async throws -> PairingBatchSnapshot.Target.State = { _, _ in .resultUnknown },
         account: @escaping () -> String, pins: @escaping () -> Set<Data> = { [] },
         now: @escaping () -> Date = Date.init) {
        self.save = save
        self.background = background
        receiptStore = receipts
        self.status = status
        self.account = account
        self.pins = pins
        self.now = now
    }

    func pinsDidChange() { publish() }

    func credentialsDidChange() {
        receiptRevision += 1
        releaseBackgroundTime()
        for peer in peers.values { stopWatch(peer) }
        let currentAccount = account()
        for run in queue.filter({ $0.account != currentAccount }) { remove(run) }
        publish()
    }

    func setPeers(_ sources: [PairingBatchPeer]) {
        let ids = Set(sources.map(\.id))
        for id in Array(peers.keys) where !ids.contains(id) {
            guard let peer = peers.removeValue(forKey: id) else { continue }
            peer.changes?.cancel()
            stopWatch(peer)
        }
        for source in sources where peers[source.id] == nil {
            let peer = Peer(source)
            peers[source.id] = peer
            peer.changes = Task { [weak self] in
                for await _ in await source.changes() {
                    guard !Task.isCancelled else { break }
                    await self?.reconcile(source)
                }
            }
        }
        receiptRevision += 1
    }

    func setForeground(_ active: Bool) {
        guard active != foreground else { return }
        foreground = active
        if active {
            releaseBackgroundTime()
            for peer in peers.values {
                let source = peer.source
                Task { [weak self] in await self?.reconcile(source) }
            }
        } else {
            let pairing = queue.first { $0.accepted != nil && !$0.sealed && $0.account == account() }
            for peer in peers.values where peer.source.id != pairing?.id.peer { stopWatch(peer) }
            if let pairing {
                backgroundRun = pairing.id
                let id = pairing.id
                let end = background.begin { [weak self] in self?.backgroundExpired(id) }
                guard backgroundRun == id else { end?(); return }
                endBackgroundTime = end
                if endBackgroundTime == nil { backgroundExpired(pairing.id) }
            }
        }
    }

    private func reconcile(_ source: PairingBatchPeer) async {
        guard let peer = peers[source.id], foreground || peer.watch != nil else { return }
        let ready = await source.session()
        guard peers[source.id] === peer, ready?.id != peer.sessionID else { return }
        stopWatch(peer)
        guard foreground, let ready else { return }
        peer.sessionID = ready.id
        let generation = peer.generation
        let previous = peer.retiredWatch
        peer.watch = Task { [weak self] in
            await previous?.value
            while !Task.isCancelled, let account = self?.account(), !account.isEmpty,
                  let watch = try? await ready.open() {
                if Task.isCancelled { await watch.cancel(); break }
                let context = WatchContext(generation: generation, account: account, watch: watch)
                let received = await watch.listen { [weak self] snapshot in
                    await self?.receive(snapshot, from: source, context: context)
                }
                let reopen = self?.watchEnded(source.id, context: context) == true
                await watch.cancel()
                guard reopen, received else { break }
            }
        }
    }

    private func stopWatch(_ peer: Peer) {
        let generation = peer.generation
        peer.generation = UUID()
        for run in queue.filter({ $0.id.peer == peer.source.id && $0.generation == generation }) {
            interrupt(run)
        }
        if let watch = peer.watch {
            watch.cancel()
            peer.retiredWatch = watch
        }
        peer.watch = nil
        peer.sessionID = nil
    }

    private func watchEnded(_ peer: ObjectIdentifier, context: WatchContext) -> Bool {
        context.closed = true
        guard peers[peer]?.generation == context.generation else { return false }
        if let run = context.run { interrupt(run) }
        // A watch ends after a batch. Keep listening on the same live session
        // for the next one, but don't spin if the watch ended without an offer.
        return foreground
    }

    private func interrupt(_ run: Run) {
        guard !run.sealed, live(run) else { return }
        if run.accepted != nil { finish(run) }
        else { endOffer(run) }
    }

    private func receive(_ snapshot: PairingBatchSnapshot, from source: PairingBatchPeer, context: WatchContext) {
        guard !context.closed, peers[source.id]?.generation == context.generation, context.account == account() else { return }
        if let run = context.run {
            guard live(run), !run.sealed, snapshot.id == run.id.batch else { return }
            if run.accepted != nil { update(run, with: snapshot) }
            else if snapshot.phase == .offered, now() < run.snapshot.offerEndsBy {
                refreshOffer(run, with: snapshot)
            } else if snapshot.phase != .pairing {
                if snapshot.phase == .offered { expire(run.id) }
                else { endOffer(run) }
            }
            return
        }
        guard foreground, snapshot.phase == .offered, now() < snapshot.offerEndsBy else { return }
        let id = ID(peer: source.id, batch: snapshot.id, watch: context.id)
        let run = Run(id: id, confirmer: source.name, context: context, snapshot: snapshot)
        context.run = run
        queue.append(run)
        let delay = snapshot.offerEndsBy.timeIntervalSince(now())
        run.expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, min(120, delay))))
            guard !Task.isCancelled else { return }
            self?.expire(id)
        }
        refreshOffer(run, with: snapshot)
    }

    private func refreshOffer(_ run: Run, with snapshot: PairingBatchSnapshot) {
        let targets = snapshot.targets.map { row in
            var row = row
            switch row.state {
            case .paired, .resultUnknown: row.state = .unknown
            default: break
            }
            return row
        }
        run.snapshot = .init(id: snapshot.id, phase: .offered, targets: targets,
                             offerEndsBy: min(run.snapshot.offerEndsBy, snapshot.offerEndsBy))
        if run.snapshot.eligibleKeys.isEmpty {
            run.sealed = true
            run.snapshot.phase = .noEligible
            answerDecline(run, closesSheet: false)
        }
        publish()
    }

    private func update(_ run: Run, with snapshot: PairingBatchSnapshot, authoritative: Bool = true) {
        guard let accepted = run.accepted, live(run), !run.sealed, account() == run.account,
              snapshot.id == run.id.batch, snapshot.phase != .offered, snapshot.phase != .noEligible else { return }
        let terminal = snapshot.phase != .pairing
        guard terminal || run.snapshot.phase != .finished else { return }
        let interrupted = run.finishing || snapshot.phase == .ended || snapshot.phase == .declined
        // Seal before applying any side effects. An accepted run can receive the
        // same terminal snapshot both through the watch and through finish.
        if terminal && authoritative { run.sealed = true }
        var answers = [Data: PairingBatchSnapshot.Target]()
        for row in snapshot.targets where accepted.contains(row.key) { answers[row.key] = row }
        for index in run.snapshot.targets.indices {
            let before = run.snapshot.targets[index]
            guard accepted.contains(before.key), run.checked[before.key] == nil else { continue }
            guard !run.saved.contains(before.key) else { continue }
            var after = answers[before.key] ?? before
            if interrupted && after.state == .expired && (before.state == .pairing || before.state == .resultUnknown) {
                after.state = .resultUnknown
            }
            if terminal {
                switch after.state {
                case .eligible, .waiting, .pairing: after.state = .resultUnknown
                case .unknown where interrupted: after.state = .resultUnknown
                default: break
                }
            }
            switch after.state {
            case let .paired(computer):
                if HexEncoding.decode(computer.id) == before.key, save(computer, run.account) {
                    run.saved.insert(before.key)
                    clearReceipt(for: before.key, run: run)
                } else {
                    after.state = .resultUnknown
                }
            case .alreadyPaired, .keyDisagrees, .declined, .refused, .expired, .mismatch:
                clearReceipt(for: before.key, run: run)
            default: break
            }
            run.snapshot.targets[index] = after
        }
        if terminal {
            run.snapshot.phase = .finished
            pairingStopped(run)
        }
        publish()
    }

    func markPresented(_ id: ID) {
        guard let run = queue.first, run.id == id else { return }
        run.shown = true
    }

    func expirePending() {
        for run in queue.filter({ now() >= $0.snapshot.offerEndsBy }) {
            expire(run.id)
        }
    }

    private func expire(_ id: ID) {
        guard let run = queue.first(where: { $0.id == id }) else { return }
        if run.snapshot.phase == .offered, !run.sealed {
            let shown = run.shown
            endOffer(run)
            if shown, run.account == account() { answerDecline(run, closesSheet: false) }
        }
        else if run.snapshot.phase == .noEligible, !run.shown { remove(run) }
    }

    func accept(_ id: ID, displayedKeys: Set<Data>) {
        expirePending()
        guard let run = queue.first, run.id == id, run.shown, !run.sealed,
              run.snapshot.phase == .offered, account() == run.account,
              !displayedKeys.isEmpty, displayedKeys == run.snapshot.eligibleKeys else { return }
        run.accepted = displayedKeys
        run.expiry?.cancel()
        var savedReceipts = receiptStore.read(run.account)
        savedReceipts.removeAll { displayedKeys.contains($0.key) }
        for target in run.snapshot.targets where displayedKeys.contains(target.key) {
            savedReceipts.append(.init(key: target.key, name: target.name ?? target.fingerprint,
                                       fingerprint: target.fingerprint, confirmer: run.confirmer, batchID: id.batch))
        }
        // Save each accepted computer's name and key before asking for the
        // pairing, so a phone that stops mid-pairing still lists it under
        // Computers with Check again, which asks that computer what happened.
        record(savedReceipts, account: run.account)
        run.snapshot.phase = .pairing
        for index in run.snapshot.targets.indices where run.snapshot.targets[index].state == .eligible {
            run.snapshot.targets[index].state = .waiting
        }
        publish()
        Task { [weak self] in
            guard let self, live(run), !run.sealed, !run.finishing, account() == run.account,
                  peers[id.peer]?.generation == run.generation else { return }
            do { try await run.watch.accept(id.batch) }
            catch { finish(run) }
        }
    }

    func decline(_ id: ID) {
        expirePending()
        guard let run = queue.first, run.id == id, run.shown, !run.sealed,
              run.snapshot.phase == .offered, account() == run.account else { return }
        run.sealed = true
        run.expiry?.cancel()
        answerDecline(run, closesSheet: true)
    }

    private func answerDecline(_ run: Run, closesSheet: Bool) {
        Task { [weak self] in
            guard let self, account() == run.account else { return }
            do {
                try await run.watch.decline(run.id.batch)
                if closesSheet { remove(run) }
            } catch {
                _ = await run.watch.finish(run.id.batch)
                if closesSheet { endOffer(run) }
            }
        }
    }

    func done(_ id: ID) {
        guard let run = queue.first, run.id == id,
              run.snapshot.phase == .finished || run.snapshot.phase == .ended || run.snapshot.phase == .noEligible else { return }
        remove(run)
    }

    @discardableResult
    func check(_ receipt: PairingBatchReceipt) async -> PairingBatchSnapshot.Target.State {
        let accountID = account()
        let operation = ReceiptCheck(account: accountID, key: receipt.key)
        guard !accountID.isEmpty, let savedReceipt = receiptStore.read(accountID).first(where: { $0.matches(receipt) }),
              checking.insert(operation).inserted else { return .resultUnknown }
        publish()
        defer { checking.remove(operation); publish() }
        let state = (try? await status(savedReceipt, accountID)) ?? .resultUnknown
        guard account() == accountID, receiptStore.read(accountID).contains(savedReceipt) else { return .resultUnknown }
        switch state {
        case let .paired(computer):
            guard HexEncoding.decode(computer.id) == receipt.key, save(computer, accountID) else { return .resultUnknown }
        case .refused, .mismatch: break
        default: return .resultUnknown
        }
        record(receiptStore.read(accountID).filter { $0 != savedReceipt }, account: accountID)
        if let run = queue.first, run.account == accountID,
           receipt.belongs(to: run.id.batch, confirmer: run.confirmer),
           run.accepted?.contains(receipt.key) == true,
           let index = run.snapshot.targets.firstIndex(where: {
            $0.key == receipt.key && $0.state == .resultUnknown
        }) {
            run.checked[receipt.key] = state
            if case .paired = state { run.saved.insert(receipt.key) }
            run.snapshot.targets[index].state = state
        }
        return state
    }

    private func clearReceipt(for key: Data, run: Run) {
        let labels = receiptStore.read(run.account).filter {
            $0.key != key || !$0.belongs(to: run.id.batch, confirmer: run.confirmer)
        }
        record(labels, account: run.account)
    }

    private func record(_ updated: [PairingBatchReceipt], account accountID: String) {
        guard account() == accountID, updated != receiptStore.read(accountID) else { return }
        receiptStore.write(accountID, updated)
        receiptRevision += 1
    }

    private func backgroundExpired(_ id: ID) {
        guard backgroundRun == id else { return }
        releaseBackgroundTime()
        if let run = queue.first(where: { $0.id == id }) { finish(run) }
    }

    private func finish(_ run: Run) {
        guard live(run), run.accepted != nil, !run.sealed, !run.finishing else { return }
        run.finishing = true
        let id = run.id
        Task { [weak self] in
            let snapshot = await run.watch.finish(id.batch)
            guard let self, live(run), run.id == id, !run.sealed else { return }
            guard account() == run.account else { remove(run); return }
            if snapshot.id == id.batch && !snapshot.targets.isEmpty
                && ![.offered, .pairing, .noEligible].contains(snapshot.phase) {
                update(run, with: snapshot)
            } else {
                // A missing or unrelated finish reply cannot settle any target.
                update(run, with: .init(id: id.batch, phase: .ended, targets: [], offerEndsBy: run.snapshot.offerEndsBy),
                       authoritative: false)
            }
        }
    }

    private func endOffer(_ run: Run) {
        guard live(run), run.accepted == nil else { return }
        run.sealed = true
        run.expiry?.cancel()
        if !run.shown { remove(run); return }
        run.snapshot.phase = .ended
        publish()
    }

    private func pairingStopped(_ run: Run) {
        if backgroundRun == run.id { releaseBackgroundTime() }
        if !foreground, let peer = peers[run.id.peer], peer.generation == run.generation { stopWatch(peer) }
    }

    private func releaseBackgroundTime() {
        endBackgroundTime?()
        endBackgroundTime = nil
        backgroundRun = nil
    }

    private func live(_ run: Run) -> Bool { queue.contains { $0 === run } }

    private func remove(_ run: Run) {
        run.expiry?.cancel()
        queue.removeAll { $0 === run }
        publish()
    }

    private func publish() {
        let accountID = account()
        let next = queue.first.flatMap { run -> Presentation? in
            guard run.account == accountID else { return nil }
            return Presentation(id: run.id, confirmer: run.confirmer, snapshot: run.snapshot,
                                attemptedCount: run.accepted?.count,
                                checking: Set(checking.filter { $0.account == accountID }.map(\.key)), pinnedKeys: pins())
        }
        if current != next { current = next }
    }
}
