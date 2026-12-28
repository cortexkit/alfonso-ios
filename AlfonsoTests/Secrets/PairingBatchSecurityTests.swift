import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct PairingBatchSecurityTests {
    typealias Target = PairingBatchSnapshot.Target

    @Test func unacceptedSnapshotsCannotSaveOrChangeRecoveryLabels() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        let existing = receipt(2, batch: "older")
        rig.labels[rig.account] = [existing]
        try await rig.open(peer)
        let forged = PairingBatchTestsHelpers.target(2, .paired(PairingBatchTestsHelpers.computer(2)))
        try await send(PairingBatchTestsHelpers.snapshot("offer", targets: [PairingBatchTestsHelpers.target(1, .eligible), forged,
            PairingBatchTestsHelpers.target(3, .resultUnknown)]), to: peer)
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        #expect(rig.saved.isEmpty)
        #expect(rig.batches.receipts == [existing])
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .pairing, targets: [.init(key: PairingBatchTestsHelpers.key(1),
            fingerprint: "1a2b3c4d", name: "Computer 1", offeredName: nil, state: .paired(PairingBatchTestsHelpers.computer(1)))]), to: peer)
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [forged]), to: peer)
        #expect(rig.saved.isEmpty)
        #expect(rig.batches.receipts == [existing])
        #expect(rig.batches.current?.snapshot.phase == .ended)
    }

    @Test func grantsAndLabelsAreRestrictedToTheKeysAcceptedAtTheTap() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        rig.labels[rig.account] = [receipt(2, batch: "older")]
        try await rig.open(peer)
        let targets = [PairingBatchTestsHelpers.target(1, .eligible), PairingBatchTestsHelpers.target(2, .alreadyPaired)]
        try await send(PairingBatchTestsHelpers.snapshot("offer", targets: targets), to: peer)
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.accept(id)
        #expect(rig.batches.receipts == [receipt(2, batch: "older"), receipt(1, batch: "offer")])
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [
            PairingBatchTestsHelpers.target(1, .paired(PairingBatchTestsHelpers.computer(1))), PairingBatchTestsHelpers.target(2, .paired(PairingBatchTestsHelpers.computer(2))),
            PairingBatchTestsHelpers.target(3, .paired(PairingBatchTestsHelpers.computer(3))), PairingBatchTestsHelpers.target(4, .resultUnknown),
        ]), to: peer)
        #expect(rig.saved == [PairingBatchTestsHelpers.computer(1)])
        #expect(rig.labelsAtSave.first?.contains(receipt(1, batch: "offer")) == true)
        #expect(rig.batches.receipts == [receipt(2, batch: "older")])
    }

    @Test func expiryDeclinesAndSealsTheSheetWithoutHidingTheWarning() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        try await rig.open(peer)
        let deadline = rig.date.addingTimeInterval(120)
        let excluded = Target(key: PairingBatchTestsHelpers.key(2), fingerprint: "a1b2c3d4", name: nil,
                              offeredName: "excluded", state: .keyDisagrees)
        try await send(PairingBatchTestsHelpers.snapshot("offer", targets: [PairingBatchTestsHelpers.target(1, .eligible), excluded], endsBy: deadline), to: peer)
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.date = deadline
        rig.batches.expirePending()
        try #require(await WatchTestSupport.eventually { await peer.declined == ["offer"] })
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [.init(key: PairingBatchTestsHelpers.key(1), fingerprint: "1a2b3c4d",
            name: "Computer 1", offeredName: nil, state: .paired(PairingBatchTestsHelpers.computer(1)))]), to: peer)
        let ended = try #require(rig.batches.current)
        #expect(ended.snapshot.phase == .ended)
        #expect(PairingBatchCopy(snapshot: ended.snapshot, confirmer: ended.confirmer).leftOut.count == 1)
        #expect(rig.saved.isEmpty && rig.batches.receipts.isEmpty)
    }

    @Test(arguments: [false, true]) func interruptionFinishesInsteadOfExpiringAndKeepsTheRecoveryLabel(reconnect: Bool) async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        _ = try await acceptOffer(on: peer, rig: rig)
        let owed = try #require(rig.batches.receipts.first)
        #expect(owed.batchID == "offer")
        await peer.setFinal(PairingBatchTestsHelpers.snapshot("offer", phase: .ended, targets: [PairingBatchTestsHelpers.target(1, .expired)]))
        if reconnect { await peer.ready("successor") } else { await peer.finishStream() }
        try #require(await WatchTestSupport.eventually { await peer.finished == ["offer"] })
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.phase == .finished })
        #expect(rig.batches.current?.snapshot.targets.map(\.state) == [.resultUnknown])
        #expect(rig.batches.receipts == [owed])
    }

    @Test func firstTerminalWatchAnswerWinsOverAFinishReplyAndALateWatchAnswer() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        let finish = BatchTestGate()
        defer { rig.stop(); Task { await finish.open() } }
        _ = try await acceptOffer(on: peer, rig: rig)
        let grant = PairingBatchTestsHelpers.target(1, .paired(PairingBatchTestsHelpers.computer(1)))
        await peer.holdFinish(finish)
        await peer.setFinal(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [grant]))
        rig.batches.setForeground(false)
        rig.expireBackground?()
        try #require(await WatchTestSupport.eventually { await finish.waiting })
        rig.batches.setForeground(true)
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [PairingBatchTestsHelpers.target(1, .refused("fed_not_allowed"))]), to: peer)
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [grant]), to: peer)
        await finish.open()
        await WatchTestSupport.settle()
        #expect(rig.batches.current?.snapshot.targets.map(\.state) == [.refused("fed_not_allowed")])
        #expect(rig.saved.isEmpty && rig.batches.receipts.isEmpty)
    }

    @Test func anUnrelatedFinishReplyCannotSaveAnAcceptedKey() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        _ = try await acceptOffer(on: peer, rig: rig)
        await peer.setFinal(PairingBatchTestsHelpers.snapshot("another-batch", phase: .finished, targets: [PairingBatchTestsHelpers.target(1, .paired(PairingBatchTestsHelpers.computer(1)))]))
        await peer.finishStream()
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.phase == .finished })
        #expect(rig.saved.isEmpty)
        #expect(rig.batches.receipts == [receipt(1, batch: "offer")])
    }

    @Test func backgroundTimeEndsEvenWhileFinishIsSuspended() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        let finish = BatchTestGate()
        defer { rig.stop(); Task { await finish.open() } }
        _ = try await acceptOffer(on: peer, rig: rig)
        await peer.holdFinish(finish)
        rig.batches.setForeground(false)
        rig.expireBackground?()
        #expect(rig.releasedBackground == 1)
        try #require(await WatchTestSupport.eventually { await finish.waiting })
        #expect(rig.batches.receipts == [receipt(1, batch: "offer")])
        await finish.open()
    }

    @Test func aReclassifiedOfferRequiresATapOnItsNewEligibleSet() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        try await rig.open(peer)
        try await send(PairingBatchTestsHelpers.snapshot("offer", targets: [PairingBatchTestsHelpers.target(1, .eligible), PairingBatchTestsHelpers.target(2, .eligible),
            PairingBatchTestsHelpers.target(3, .refused("fed_not_allowed"))]), to: peer)
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        let shown = try #require(rig.batches.current)
        let copy = PairingBatchCopy(snapshot: shown.snapshot, confirmer: shown.confirmer)
        #expect(copy.primaryAction == "Pair with 2 computers")
        try await send(PairingBatchTestsHelpers.snapshot("offer", targets: [PairingBatchTestsHelpers.target(1, .alreadyPaired), PairingBatchTestsHelpers.target(2, .eligible),
            PairingBatchTestsHelpers.target(3, .refused("fed_not_allowed"))]), to: peer)
        rig.batches.accept(id, displayedKeys: shown.snapshot.eligibleKeys)
        #expect(rig.batches.current?.snapshot.phase == .offered)
        #expect(rig.batches.receipts.isEmpty)
        rig.accept(id)
        try #require(await WatchTestSupport.eventually { await peer.accepted == ["offer"] })
        #expect(rig.batches.current?.attemptedCount == 1)
        #expect(rig.batches.receipts.map(\.key) == [PairingBatchTestsHelpers.key(2)])
    }

    @Test func changingAccountDropsAnOutstandingWatchGrantAndDoesNotMoveItsLabel() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        _ = try await acceptOffer(on: peer, rig: rig)
        let originalAccount = rig.account
        rig.account = "account-two"
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [PairingBatchTestsHelpers.target(1, .paired(PairingBatchTestsHelpers.computer(1)))]), to: peer)
        #expect(rig.saved.isEmpty)
        #expect(rig.batches.receipts.isEmpty)
        #expect(rig.labels[originalAccount] == [receipt(1, batch: "offer")])
    }

    @Test func aStatusReadCannotSaveAfterAnAccountChange() async throws {
        let rig = BatchTestRig()
        let gate = BatchTestGate()
        defer { Task { await gate.open() } }
        let originalAccount = rig.account
        let label = receipt(1, batch: "older")
        rig.labels[originalAccount] = [label]
        rig.answer = .paired(PairingBatchTestsHelpers.computer(1))
        rig.statusGate = gate
        let check = Task { await rig.batches.check(label) }
        try #require(await WatchTestSupport.eventually { await gate.waiting })
        rig.account = "account-two"
        await gate.open()
        #expect(await check.value == .resultUnknown)
        #expect(rig.saved.isEmpty && rig.batches.receipts.isEmpty)
        #expect(rig.labels[originalAccount] == [label])
    }

    @Test func aStatusReadForAnotherBatchDoesNotUpdateTheVisibleRun() async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        _ = try await acceptOffer(on: peer, rig: rig)
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [PairingBatchTestsHelpers.target(1, .resultUnknown)]), to: peer)
        let other = receipt(1, batch: "other")
        rig.labels[rig.account]?.append(other)
        rig.answer = .refused("fed_pairing_failed")
        #expect(await rig.batches.check(other) == .refused("fed_pairing_failed"))
        #expect(rig.batches.current?.snapshot.targets.map(\.state) == [.resultUnknown])
        #expect(rig.batches.receipts == [receipt(1, batch: "offer")])
    }

    @Test(arguments: [FedRemotePairingError.unavailable, .invalidTarget])
    func unavailableOrInvalidReceiptReadsLeaveTheAnswerUndecided(_ error: FedRemotePairingError) async {
        let rig = BatchTestRig()
        let label = receipt(1, batch: "offer")
        rig.labels[rig.account] = [label]
        rig.statusError = error
        #expect(await rig.batches.check(label) == .resultUnknown)
        #expect(rig.batches.receipts == [label])
        #expect(rig.saved.isEmpty)
    }

    @Test(arguments: [FedRemotePairingError.unavailable, .invalidTarget])
    func unavailableOrInvalidWatchOpenDoesNotRetryTheSameSession(_ error: FedRemotePairingError) async throws {
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        defer { rig.stop() }
        await peer.refuseOpen(error)
        try await rig.open(peer)
        await peer.ready("session-0")
        await WatchTestSupport.settle()
        #expect(await peer.opened == ["session-0"])
    }

    private func receipt(_ byte: UInt8, batch: String, confirmer: String = "mac-studio") -> PairingBatchReceipt {
        .init(key: PairingBatchTestsHelpers.key(byte), name: "Computer \(byte)", fingerprint: "1a2b3c4d", confirmer: confirmer, batchID: batch)
    }

    private func acceptOffer(on peer: BatchTestPeer, rig: BatchTestRig) async throws -> PairingBatchCoordinator.ID {
        try await rig.open(peer)
        try await send(PairingBatchTestsHelpers.snapshot("offer"), to: peer)
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.accept(id)
        try #require(await WatchTestSupport.eventually { await peer.accepted == ["offer"] })
        try await send(PairingBatchTestsHelpers.snapshot("offer", phase: .pairing, targets: [PairingBatchTestsHelpers.target(1, .pairing)]), to: peer)
        return id
    }

    private func send(_ snapshot: PairingBatchSnapshot, to peer: BatchTestPeer) async throws {
        let previous = await peer.processed
        await peer.send(snapshot)
        try #require(await WatchTestSupport.eventually { await peer.processed > previous })
    }
}
