import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct PairingBatchTests {
@Test func pinsAreSynchronousAndIncludeEverySavedKey() throws {
        let pins = PairingPinSnapshot()
        var account = FedSettings()
        pins.replace(with: [PairingBatchTestsHelpers.computer(1), .init(peerPublicKeyHex: "ab", name: "incomplete")])
        #expect(pins.provider(accountID: account.accountULID) == nil)
        account.accountULID = "account"
        let provider = try #require(pins.provider(accountID: account.accountULID))
        #expect(provider() == [PairingBatchTestsHelpers.key(1)])
        pins.replace(with: [PairingBatchTestsHelpers.computer(1), PairingBatchTestsHelpers.computer(2)])
        #expect(provider() == [PairingBatchTestsHelpers.key(1), PairingBatchTestsHelpers.key(2)])
        account.accountKeyId = "recovered signing key"
        let recovered = try #require(pins.provider(accountID: account.accountULID))
        #expect(recovered() == [PairingBatchTestsHelpers.key(1), PairingBatchTestsHelpers.key(2)])
        pins.replace(with: [PairingBatchTestsHelpers.computer(2)])
        #expect(provider() == [PairingBatchTestsHelpers.key(2)])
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
        await first.send(PairingBatchTestsHelpers.snapshot("one"))
        let firstID = try await rig.currentID("one")
        rig.batches.markPresented(firstID)
        await second.send(PairingBatchTestsHelpers.snapshot("two"))
        rig.accept(firstID)
        try #require(await WatchTestSupport.eventually { await first.accepted == ["one"] })
        #expect(rig.batches.current?.id == firstID)
        #expect(rig.batches.current?.snapshot.phase == .pairing)
        await first.send(PairingBatchTestsHelpers.snapshot("one", phase: .finished, targets: [PairingBatchTestsHelpers.target(1, .paired(PairingBatchTestsHelpers.computer(1)))]))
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
        await peer.send(PairingBatchTestsHelpers.snapshot("offer", targets: [PairingBatchTestsHelpers.target(1, .eligible), PairingBatchTestsHelpers.target(2, .eligible)]))
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.accept(id)
        let grant = PairingBatchTestsHelpers.target(1, .paired(PairingBatchTestsHelpers.computer(1)))
        await peer.send(PairingBatchTestsHelpers.snapshot("offer", phase: .pairing, targets: [grant, PairingBatchTestsHelpers.target(2, .waiting)]))
        try #require(await WatchTestSupport.eventually { rig.saved == [PairingBatchTestsHelpers.computer(1)] })
        await peer.send(PairingBatchTestsHelpers.snapshot("offer", phase: .finished, targets: [grant, PairingBatchTestsHelpers.target(2, .resultUnknown),
            PairingBatchTestsHelpers.target(3, .alreadyPaired), PairingBatchTestsHelpers.target(4, .keyDisagrees), PairingBatchTestsHelpers.target(5, .refused("fed_not_allowed"))]))
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.phase == .finished })
        #expect(rig.saved == [PairingBatchTestsHelpers.computer(1)])
        let receipt = try #require(rig.batches.receipts.first)
        #expect(rig.batches.receipts.map(\.key) == [PairingBatchTestsHelpers.key(2)])
        _ = await rig.batches.check(receipt)
        #expect(rig.checked == [receipt])
        #expect(rig.batches.current?.snapshot.targets[1].state == .resultUnknown)
        rig.batches.done(id)
        #expect(rig.batches.receipts == [receipt])
        rig.answer = .paired(PairingBatchTestsHelpers.computer(2))
        _ = await rig.batches.check(receipt)
        #expect(rig.checked == [receipt, receipt])
        #expect(rig.saved == [PairingBatchTestsHelpers.computer(1), PairingBatchTestsHelpers.computer(2)])
        #expect(rig.batches.receipts.isEmpty)
        #expect(await peer.accepted == ["offer"])
    }

@Test func backgroundTimeKeepsOnlyThePairingWatchAndExpirationFinishesTheBatch() async throws {
        let first = BatchTestPeer()
        let second = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(first, second)
        await first.send(PairingBatchTestsHelpers.snapshot("offer"))
        let id = try await rig.currentID("offer")
        rig.batches.markPresented(id)
        rig.accept(id)
        try #require(await WatchTestSupport.eventually { await first.accepted == ["offer"] })
        await first.send(PairingBatchTestsHelpers.snapshot("offer", phase: .pairing, targets: [PairingBatchTestsHelpers.target(1, .pairing)]))
        try #require(await WatchTestSupport.eventually { rig.batches.current?.snapshot.targets.first?.state == .pairing })
        await first.setFinal(PairingBatchTestsHelpers.snapshot("offer", phase: .ended, targets: [PairingBatchTestsHelpers.target(1, .expired)]))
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
        #expect(rig.batches.receipts.map(\.key) == [PairingBatchTestsHelpers.key(1)])
    }

@Test func anAllAlreadyPairedOfferIsDeclinedAndShowsTheAlreadyPairedRows() async throws {
        let peer = BatchTestPeer()
        let rig = BatchTestRig()
        defer { rig.stop() }
        try await rig.open(peer)
        let targets = [PairingBatchTestsHelpers.target(1, .alreadyPaired), PairingBatchTestsHelpers.target(2, .alreadyPaired)]
        rig.pins = [PairingBatchTestsHelpers.key(1), PairingBatchTestsHelpers.key(2)]
        await peer.send(PairingBatchTestsHelpers.snapshot("already", targets: targets))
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
        let target = PairingBatchSnapshot.Target(key: PairingBatchTestsHelpers.key(1), fingerprint: "a1b2c3d4", name: nil,
                                                 offeredName: "studio-pc", state: .keyDisagrees)
        await peer.send(PairingBatchTestsHelpers.snapshot("left-out", targets: [target]))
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
}
