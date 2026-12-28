import Foundation
import Testing
@testable import Alfonso

actor BatchTestPeer {
    private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var readyID: String?
    private var watchers: [UUID: AsyncStream<PairingBatchSnapshot>.Continuation] = [:]
    private var final: PairingBatchSnapshot?
    private var finishGate: BatchTestGate?
    private var openError: (any Error)?
    private(set) var opened: [String] = []
    private(set) var closed: [String] = []
    private(set) var accepted: [String] = []
    private(set) var declined: [String] = []
    private(set) var finished: [String] = []
    private(set) var processed = 0

    nonisolated var source: PairingBatchPeer {
        PairingBatchPeer(id: ObjectIdentifier(self), name: "mac-studio", changes: { self.events.stream },
                         session: { await self.session() })
    }

    func ready(_ id: String) { readyID = id; events.continuation.yield() }
    func disconnected() { readyID = nil; events.continuation.yield() }
    func setFinal(_ snapshot: PairingBatchSnapshot) { final = snapshot }
    func holdFinish(_ gate: BatchTestGate) { finishGate = gate }
    func refuseOpen(_ error: any Error) { openError = error }
    func finishStream() { for watcher in watchers.values { watcher.finish() } }
    func send(_ snapshot: PairingBatchSnapshot) {
        for watcher in watchers.values { watcher.yield(snapshot) }
    }

    private func session() -> PairingBatchSession? {
        guard let readyID else { return nil }
        return PairingBatchSession(id: readyID) { try await self.open(readyID) }
    }

    private func open(_ id: String) throws -> PairingBatchWatch {
        opened.append(id)
        if let openError { throw openError }
        let token = UUID()
        let pair = AsyncStream<PairingBatchSnapshot>.makeStream()
        watchers[token] = pair.continuation
        return PairingBatchWatch(listen: { receive in
            var received = false
            for await snapshot in pair.stream {
                received = true
                await receive(snapshot)
                await self.didProcess()
            }
            return received
        }, cancel: {
            await self.close(id, token: token)
        }, accept: { batch in
            await self.didAccept(batch)
        }, decline: { batch in
            await self.didDecline(batch)
        }, finish: { batch in
            await self.didFinish(batch)
        })
    }

    private func close(_ id: String, token: UUID) {
        watchers.removeValue(forKey: token)?.finish()
        closed.append(id)
    }

    private func didAccept(_ id: String) { accepted.append(id) }
    private func didDecline(_ id: String) { declined.append(id) }
    private func didProcess() { processed += 1 }
    private func didFinish(_ id: String) async -> PairingBatchSnapshot {
        finished.append(id)
        await finishGate?.wait()
        return final ?? .init(id: id, phase: .ended, targets: [], offerEndsBy: .distantPast)
    }
}

@MainActor final class BatchTestRig {
    var labels: [String: [PairingBatchReceipt]] = [:]
    var account = "account-one"
    var pins: Set<Data> = []
    var saved: [PairedComputer] = []
    var labelsAtSave: [[PairingBatchReceipt]] = []
    var checked: [PairingBatchReceipt] = []
    var answer: PairingBatchSnapshot.Target.State = .resultUnknown
    var statusError: (any Error)?
    var statusGate: BatchTestGate?
    var expireBackground: (() -> Void)?
    var releasedBackground = 0
    var date = Date()

    lazy var batches = makeBatches()

    private func makeBatches() -> PairingBatchCoordinator {
        PairingBatchCoordinator(save: { [weak self] computer, account in
            guard let self, self.account == account else { return false }
            self.labelsAtSave.append(self.labels[account] ?? [])
            self.saved.append(computer)
            return true
        },
        background: .init(begin: { [weak self] expire in
            self?.expireBackground = expire
            return { [weak self] in self?.releasedBackground += 1 }
        }), receipts: .init(read: { [weak self] account in self?.labels[account] ?? [] },
                            write: { [weak self] account, labels in self?.labels[account] = labels }),
        status: { [weak self] receipt, _ in
            guard let self else { return .resultUnknown }
            checked.append(receipt)
            await statusGate?.wait()
            if let statusError { throw statusError }
            return answer
        }, account: { [weak self] in self?.account ?? "" }, pins: { [weak self] in self?.pins ?? [] },
        now: { [weak self] in self?.date ?? Date() })
    }

    func accept(_ id: PairingBatchCoordinator.ID) {
        batches.accept(id, displayedKeys: batches.current?.snapshot.eligibleKeys ?? [])
    }

    func open(_ peers: BatchTestPeer...) async throws {
        batches.setPeers(peers.map(\.source))
        batches.setForeground(true)
        for (index, peer) in peers.enumerated() {
            await peer.ready("session-\(index)")
            try #require(await WatchTestSupport.eventually { await peer.opened.count == 1 })
        }
    }

    func currentID(_ batch: String) async throws -> PairingBatchCoordinator.ID {
        try #require(await WatchTestSupport.eventually { self.batches.current?.id.batch == batch })
        return try #require(batches.current?.id)
    }

    func stop() {
        batches.setForeground(false)
        batches.setPeers([])
    }
}

actor BatchTestGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var waiting: Bool { !waiters.isEmpty }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
