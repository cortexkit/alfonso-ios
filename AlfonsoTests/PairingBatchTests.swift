import Foundation
import Testing
@testable import Alfonso

@MainActor struct PairingBatchTests {
    @Test func pinsAreSynchronousAndIncludeEverySavedKey() throws {
        let pins = PairingPinSnapshot()
        var account = FedSettings()
        pins.replace(with: [Self.computer(1), .init(peerPublicKeyHex: "ab", name: "incomplete")])
        #expect(pins.provider(accountID: account.accountULID) == nil)
        account.accountULID = "account"
        let provider = try #require(pins.provider(accountID: account.accountULID))
        #expect(provider() == [Self.key(1)])
        pins.replace(with: [Self.computer(1), Self.computer(2)])
        #expect(provider() == [Self.key(1), Self.key(2)])
        account.accountKeyId = "recovered signing key"
        let recovered = try #require(pins.provider(accountID: account.accountULID))
        #expect(recovered() == [Self.key(1), Self.key(2)])
        pins.replace(with: [Self.computer(2)])
        #expect(provider() == [Self.key(2)])
    }

    @Test func readySessionWatchOpensOnlyInFrontAndReopensOnReconnect() async throws {
        let first = BatchTestPeer()
        let second = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        rig.batches.setPeers([first.source, second.source])
        await first.ready("first")
        #expect(await first.opened.isEmpty)
        rig.batches.setForeground(true)
        try #require(await WatchTestSupport.eventually { await first.opened == ["first"] })
        #expect(await second.opened.isEmpty)
        await second.ready("second")
        try #require(await WatchTestSupport.eventually { await second.opened == ["second"] })
        await first.disconnected()
        try #require(await WatchTestSupport.eventually { await first.closed == ["first"] })
        await first.ready("successor")
        try #require(await WatchTestSupport.eventually { await first.opened == ["first", "successor"] })

        rig.batches.setForeground(false)
        try #require(await WatchTestSupport.eventually { await first.closed == ["first", "successor"] })
        try #require(await WatchTestSupport.eventually { await second.closed == ["second"] })
        await first.ready("after-background")
        #expect(await first.opened == ["first", "successor"])
        rig.batches.setForeground(true)
        try #require(await WatchTestSupport.eventually { await first.opened == ["first", "successor", "after-background"] })
        try #require(await WatchTestSupport.eventually { await second.opened == ["second", "second"] })
    }

    @Test func acceptAndDeclineUseTheWatchThatDeliveredTheOfferAndQueueTheNext() async throws {
        let first = BatchTestPeer()
        let second = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(first, second)
        await first.send(Self.snapshot("one"))
        let firstID = try await rig.currentID("one")
        rig.batches.markPresented(firstID)
        await second.send(Self.snapshot("two"))
        rig.accept(firstID)
        try #require(await WatchTestSupport.eventually { await first.accepted == ["one"] })
        #expect(rig.batches.current?.id == firstID)
        #expect(rig.batches.current?.snapshot.phase == .pairing)
        await first.send(Self.snapshot("one", phase: .finished, targets: [Self.target(1, .paired(Self.computer(1)))]))
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.phase == .finished })
        rig.batches.done(firstID)
        let secondID = try await rig.currentID("two")
        rig.batches.markPresented(secondID)
        rig.batches.decline(secondID)
        try #require(await WatchTestSupport.eventually { await second.declined == ["two"] })
        try #require(await WatchTestSupport.eventually { rig.batches.current == nil })
        #expect(await first.declined.isEmpty)
        #expect(await second.accepted.isEmpty)
    }

    @Test func onlyGrantsSaveAndLostAnswersCheckTheirOwnReceiptWithoutAcceptingAgain() async throws {
        let peer = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(peer)
        await peer.send(Self.snapshot("offer", targets: [Self.target(1, .eligible), Self.target(2, .eligible)]))
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.accept(id)
        let grant = Self.target(1, .paired(Self.computer(1)))
        await peer.send(Self.snapshot("offer", phase: .pairing, targets: [grant, Self.target(2, .waiting)]))
        try #require(await WatchTestSupport.eventually { rig.saved == [Self.computer(1)] })
        await peer.send(Self.snapshot("offer", phase: .finished, targets: [grant, Self.target(2, .resultUnknown),
            Self.target(3, .alreadyPaired), Self.target(4, .keyDisagrees), Self.target(5, .refused("fed_not_allowed"))]))
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.phase == .finished })
        #expect(rig.saved == [Self.computer(1)])
        let receipt = try #require(rig.batches.receipts.first)
        #expect(rig.batches.receipts.map(\.key) == [Self.key(2)])
        _ = await rig.batches.check(receipt)
        #expect(rig.checked == [receipt])
        #expect(rig.batches.current?.snapshot.targets[1].state == .resultUnknown)
        rig.batches.done(id)
        #expect(rig.batches.receipts == [receipt])
        rig.answer = .paired(Self.computer(2))
        _ = await rig.batches.check(receipt)
        #expect(rig.checked == [receipt, receipt])
        #expect(rig.saved == [Self.computer(1), Self.computer(2)])
        #expect(rig.batches.receipts.isEmpty)
        #expect(await peer.accepted == ["offer"])
    }

    @Test func backgroundTimeKeepsOnlyThePairingWatchAndExpirationFinishesTheBatch() async throws {
        let first = BatchTestPeer()
        let second = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(first, second)
        await first.send(Self.snapshot("offer"))
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.accept(id)
        try #require(await WatchTestSupport.eventually { await first.accepted == ["offer"] })
        await first.send(Self.snapshot("offer", phase: .pairing, targets: [Self.target(1, .pairing)]))
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.targets.first?.state == .pairing })
        await first.setFinal(Self.snapshot("offer", phase: .ended, targets: [Self.target(1, .expired)]))
        rig.batches.setForeground(false)
        #expect(rig.expireBackground != nil)
        try #require(await WatchTestSupport.eventually { await second.closed.count == 1 })
        #expect(await first.closed.isEmpty)
        #expect(await first.finished.isEmpty)
        rig.expireBackground?()
        try #require(await WatchTestSupport.eventually { await first.finished == ["offer"] })
        try #require(await WatchTestSupport.eventually { rig.releasedBackground == 1 })
        rig.batches.setForeground(true)
        #expect(rig.batches.current?.snapshot.phase == .finished)
        #expect(rig.batches.current?.snapshot.targets.map(\.state) == [.resultUnknown])
        #expect(rig.batches.receipts.map(\.key) == [Self.key(1)])
    }

    @Test func anAllAlreadyPairedOfferIsDeclinedAndShowsTheAlreadyPairedRows() async throws {
        let peer = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(peer)
        let targets = [Self.target(1, .alreadyPaired), Self.target(2, .alreadyPaired)]
        rig.pins = [Self.key(1), Self.key(2)]
        await peer.send(Self.snapshot("already", targets: targets))
        let id = try await rig.currentID("already")
        try #require(await WatchTestSupport.eventually { await peer.declined == ["already"] })
        let notice = try #require(rig.batches.current)
        let copy = PairingBatchCopy(snapshot: notice.snapshot, confirmer: notice.confirmer, pinnedKeys: notice.pinnedKeys)
        #expect(copy.title == "This offer ended. Nothing was paired.")
        #expect(copy.primaryAction == "Done")
        #expect(copy.rows == targets)
        #expect(copy.rows.map(copy.status) == ["Already paired", "Already paired"])
        rig.accept(id)
        #expect(await peer.accepted.isEmpty)
    }

    @Test func anOfferWithOnlyALeftOutKeyIsDeclinedAndKeepsTheWarning() async throws {
        let peer = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(peer)
        let target = PairingBatchSnapshot.Target(key: Self.key(1), fingerprint: "a1b2c3d4", name: nil,
                                                 offeredName: "studio-pc", state: .keyDisagrees)
        await peer.send(Self.snapshot("left-out", targets: [target]))
        _ = try await rig.currentID("left-out")
        try #require(await WatchTestSupport.eventually { await peer.declined == ["left-out"] })
        let notice = try #require(rig.batches.current)
        let copy = PairingBatchCopy(snapshot: notice.snapshot, confirmer: notice.confirmer)
        #expect(copy.title == "This offer ended. Nothing was paired.")
        #expect(copy.primaryAction == "Done")
        #expect(copy.rows.isEmpty)
        #expect(copy.leftOut == ["mac-studio offered “studio-pc” (key a1b2c3d4), but your account's list doesn't show that key, so it was left out."])
        #expect(await peer.accepted.isEmpty)
    }

    static func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }
    static func computer(_ byte: UInt8) -> PairedComputer {
        .init(peerPublicKeyHex: HexEncoding.encode(key(byte)), name: "Computer \(byte)", confirmedOn: "mac-studio")
    }

    static func target(_ byte: UInt8, _ state: PairingBatchSnapshot.Target.State) -> PairingBatchSnapshot.Target {
        .init(key: key(byte), fingerprint: "1a2b3c4d", name: "Computer \(byte)", offeredName: nil, state: state)
    }

    static func snapshot(_ id: String, phase: PairingBatchSnapshot.Phase = .offered,
                         targets: [PairingBatchSnapshot.Target]? = nil, endsBy: Date = .distantFuture) -> PairingBatchSnapshot {
        .init(id: id, phase: phase, targets: targets ?? [target(1, .eligible)], offerEndsBy: endsBy)
    }
}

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
