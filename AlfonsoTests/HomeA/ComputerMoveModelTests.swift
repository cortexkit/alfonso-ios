import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The rules of a move between computers, with the real model and computers that answer as they're told.
@MainActor
struct ComputerMoveModelTests {
    // MARK: Whether it's offered

    @Test func itIsOfferedOnlyWithAllFiveOperationsAndByAConnectedComputer() async throws {
        for missing in ComputerMoveWire.operations {
            let rig = MoveRig()
            await rig.studio.offer(ComputerMoveWire.operations.subtracting([missing]))
            try await rig.ready()
            rig.model.setVisible(true)
            await WatchTestSupport.settle()
            #expect(!rig.model.offered && !rig.model.canChoose && rig.model.card == nil, "\(missing)")
            #expect(await rig.studio.calls.isEmpty, "\(missing)")
        }
        let rig = MoveRig()
        rig.fleet.computers[0].isConnected = false
        try await rig.ready()
        rig.model.setVisible(true)
        await WatchTestSupport.settle()
        #expect(!rig.model.canChoose)
        #expect(await rig.studio.calls.isEmpty)
        // It stands there once the computer answers, without another visit.
        rig.fleet.computers[0].isConnected = true
        rig.publish()
        try #require(await WatchTestSupport.eventually { rig.model.canChoose })
        #expect(rig.model.computerName == "Studio")
        #expect(await rig.home.calls.isEmpty)
    }

    @Test func aRefusedOrUnknownPlaceOffersNothing() async throws {
        let refused = MoveRig()
        try await refused.ready()
        await refused.studio.answer(.agentMoves, try MoveSamples.refusal("caller_forbidden"))
        refused.model.setVisible(true)
        try #require(await WatchTestSupport.eventually { await refused.studio.count(.agentMoves) == 1 })
        await WatchTestSupport.settle()
        #expect(!refused.model.offered && !refused.pauses.isWaiting)

        let nowhere = MoveRig()
        nowhere.fleet.holder = nil
        try await nowhere.ready()
        nowhere.model.setVisible(true)
        await WatchTestSupport.settle()
        #expect(!nowhere.model.canChoose && nowhere.model.computerName == nil)
        #expect(await nowhere.studio.calls.isEmpty)
    }

    @Test func aListThatCouldNotBeReadIsReadAgain() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentMoves, .lost, try MoveSamples.moves([]))
        rig.model.setVisible(true)
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { rig.model.canChoose })
        #expect(rig.pauses.asked == [.seconds(10)])
    }

    // MARK: The computers

    @Test func theRecordedComputersAreListedWithoutItsOwn() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentArchiveTargets, try MoveSamples.named("live-targets", in: "targets").answer)
        await rig.model.readTargets()
        let tiles = rig.model.tiles(now: MoveRig.now)
        #expect(tiles.map(\.member) == [MoveSamples.b, MoveSamples.c, MoveSamples.d])
        #expect(tiles.map(\.name) == ["Computer B", "A computer with no name", "A computer with no name"])
        #expect(tiles.map(\.line) == ["Paired · can take it", "Can’t read its Runner data yet", "Can’t take it yet"])
        #expect(tiles.map(\.canTake) == [true, false, false])
        #expect(rig.model.firstPick(tiles) == MoveSamples.b)
        #expect(await rig.home.calls.isEmpty)
    }

    /// Data that waits for a module doesn't keep a computer from being picked. Only `can_take` does.
    @Test func aComputerWithoutAModuleCanBePickedAndSaysWhatWaits() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentArchiveTargets, try MoveSamples.named("live-target-missing-modules", in: "targets").answer)
        await rig.model.readTargets()
        let recorded = try #require(rig.model.tiles(now: MoveRig.now).last)
        #expect(recorded.canTake && recorded.warnings.last
            == "A computer with no name doesn’t run Optional and Runner. What those services keep for Cedar stays behind until they do.")

        let one = [["kind": "waits_for_module", "module": "colliculus"]]
        let voice = "Home doesn’t run Voice and Media. What that service keeps for Cedar stays behind until it does."
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.b: ["reasons": one]]))
        #expect(try await rig.tile(MoveSamples.b).warnings == [voice])
        let two = one + [["kind": "waits_for_module", "module": "basal"]]
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.b: ["reasons": two]]))
        #expect(try await rig.tile(MoveSamples.b).warnings
            == ["Home doesn’t run Voice and Media and Automations. What those services keep for Cedar stays behind until they do."])
        // The connection is said first.
        rig.fleet.computers[1].isConnected = false
        rig.publish()
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.b: ["reasons": one]]))
        #expect(try await rig.tile(MoveSamples.b).warnings
            == ["Home isn’t connected. Until it is, Cedar can’t answer, and you can still stop the move.", voice])
    }

    @Test func aComputerThatIsOffSaysSinceWhen() async throws {
        let rig = MoveRig()
        rig.fleet.computers[1].isConnected = false
        rig.fleet.computers[1].lastHeard = MoveRig.now - 3 * 3_600
        try await rig.ready()
        let tile = try await rig.tile(MoveSamples.b)
        #expect(tile.line == "Not connected · Last heard from 3 h ago" && tile.canTake)
        #expect(tile.warnings == ["Home isn’t connected. Until it is, Cedar can’t answer, and you can still stop the move."])
        // One that can't take the Fonso keeps its own reason.
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.b: [
            "can_take": false, "reasons": [["kind": "version_pair_untested", "module": "magic-context"]]]]))
        let old = try await rig.tile(MoveSamples.b)
        #expect(old.line == "Can’t read its memory yet" && old.warnings.isEmpty && !old.canTake)
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.b: [
            "can_take": false, "reasons": [["kind": "different_runner", "module": "broca"]]]]))
        #expect(try await rig.tile(MoveSamples.b).line == "Doesn’t run Model Runner")
    }

    @Test func aComputerThisPhoneIsNotPairedWithSaysSo() async throws {
        let rig = MoveRig(homeIsPaired: false)
        try await rig.ready()
        let tile = try await rig.tile(MoveSamples.b)
        #expect(tile.line == "Not paired with this phone · can take it" && tile.canTake)
        #expect(tile.warnings == [
            "This phone isn’t paired with Home. After the move you can’t reach Cedar from here until you add it."])
        // A paired computer that hasn't told its id yet may be this one, so nothing is claimed.
        rig.fleet.computers.append(.init(client: rig.home, member: nil, name: "Home", isConnected: false))
        rig.publish()
        #expect(try await rig.tile(MoveSamples.b) == .init(member: MoveSamples.b, name: "Home", line: "Paired · can take it", canTake: true, warnings: []))
        // The same for two computers with one id, after one was restored from the other's backup.
        rig.fleet.computers[1].member = MoveSamples.b
        rig.fleet.computers.append(.init(client: MovingComputer("copy"), member: MoveSamples.b, name: "Copy", isConnected: false))
        rig.publish()
        #expect(try await rig.tile(MoveSamples.b).warnings.isEmpty)
    }

    @Test func aFailedListSaysSoAndCanBeReadAgain() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentArchiveTargets, try MoveSamples.refusal("claim_unavailable"))
        await rig.model.readTargets()
        #expect(rig.model.listing == .failed(code: "claim_unavailable") && rig.model.tiles(now: MoveRig.now).isEmpty)
        await rig.studio.answer(.agentArchiveTargets, .lost)
        await rig.model.readTargets()
        #expect(rig.model.listing == .failed(code: nil))
        await rig.studio.answer(.agentArchiveTargets, try rig.targets())
        #expect(try await rig.tile(MoveSamples.b).name == "Home")
    }

    // MARK: Starting

    @Test func aStartIsFollowedOnTheComputerItLeaves() async throws {
        let rig = MoveRig()
        try await rig.ready()
        try await rig.open()
        let tile = try await rig.tile(MoveSamples.b)
        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["step": "preparing", "status": NSNull()])))
        #expect(await rig.model.start(to: tile))
        #expect(await rig.studio.calls.last { $0.method == "agent.move" }?.params
            == #"{"agent_id":"agent_0000000000000042","request_key":"key-1","to":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}"#)
        #expect(rig.starts[MoveSamples.agentID] == nil)
        #expect(rig.model.isMoving && !rig.model.canChoose)
        #expect(rig.steps().first?.mark == .running)
        try #require(await WatchTestSupport.eventually { rig.action() == .stop })
        #expect(rig.placeChecks == 1)

        // It's read every two seconds, also once the other computer holds the Fonso. That one is only asked whether it's stuck.
        for reads in 2...4 {
            try await rig.tick()
            try #require(await WatchTestSupport.eventually { await rig.studio.count(.agentMoveStatus) == reads })
            if reads == 2 {
                rig.fleet.holder = 1
                rig.fleet.confirmedMember = MoveSamples.b
                rig.publish()
            }
        }
        #expect(rig.pauses.asked.allSatisfy { $0 == .seconds(2) })
        #expect(await rig.home.calls.allSatisfy { $0.method == "agent.move_status" })
        #expect(try await rig.studio.requests(.agentMoveStatus).allSatisfy { $0.count == 1 && $0["cut_id"] as? String == String(repeating: "0", count: 31) + "1" })
    }

    @Test func aRefusedStartEndsItsKeyAndSaysWhy() async throws {
        let rig = MoveRig()
        try await rig.ready()
        try await rig.open()
        let tile = try await rig.tile(MoveSamples.b)
        await rig.studio.answer(.agentMove, try MoveSamples.refusal("operator_declined"), try MoveSamples.named("move-accepted", in: "progress").answer)
        #expect(await !rig.model.start(to: tile))
        #expect(rig.model.startNotice == "You didn’t confirm, so Cedar didn’t move.")
        #expect(rig.starts[MoveSamples.agentID] == nil && !rig.model.isMoving)
        #expect(await rig.model.start(to: tile))
        #expect(try await rig.studio.keys(.agentMove) == ["key-1", "key-2"])
        #expect(rig.model.startNotice == nil)
    }

    @Test func aLostAnswerFindsItsMoveAndStartsNothingTwice() async throws {
        let rig = MoveRig()
        try await rig.ready()
        try await rig.open()
        let tile = try await rig.tile(MoveSamples.b)
        await rig.studio.answer(.agentMove, .lost)
        await rig.studio.answer(.agentMoves, try MoveSamples.moves([MoveSamples.move(["request_key": "somebody-else", "step": "aborted"]),
                                                                    MoveSamples.move(["request_key": "key-1"])]))
        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["request_key": "key-1"])))
        #expect(await rig.model.start(to: tile))
        #expect(rig.model.isMoving && rig.starts[MoveSamples.agentID] == nil)
        #expect(await rig.studio.count(.agentMove) == 1)
        #expect(await !rig.model.start(to: tile))
        #expect(await rig.studio.count(.agentMove) == 1)
    }

    @Test func aStartWithoutAnAnswerKeepsItsKeyForTheSameComputerAndBlocksAnother() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.d: ["can_take": true]]))
        try await rig.open()
        let tile = try await rig.tile(MoveSamples.b), other = try await rig.tile(MoveSamples.d)
        await rig.studio.answer(.agentMove, .lost)
        #expect(await !rig.model.start(to: tile))
        #expect(rig.model.startNotice == "The change may not have been made.")
        #expect(rig.model.firstPick(rig.model.tiles(now: MoveRig.now)) == MoveSamples.b)

        // The person may still verify it's them there, so an empty list proves nothing yet.
        rig.pass(60)
        #expect(await !rig.model.start(to: other))
        #expect(rig.model.startNotice == "The change may not have been made.")
        #expect(try await rig.studio.keys(.agentMove) == ["key-1"])
        // Another app start knows the key, too.
        let again = ComputerMoveModel(agentID: MoveSamples.agentID, name: "Cedar", starts: rig.starts, now: { MoveRig.now + 60 }, makeKey: { "new" })
        again.update(name: "Cedar", fleet: rig.fleet)
        #expect(await !again.start(to: tile))
        #expect(try await rig.studio.keys(.agentMove) == ["key-1", "key-1"])

        // Once the computer can't be waiting any more, its list decides, and another computer gets another key.
        rig.pass(600)
        await rig.studio.answer(.agentMove, try MoveSamples.named("move-accepted", in: "progress").answer)
        #expect(await rig.model.start(to: other))
        let sent = try await rig.studio.requests(.agentMove)
        #expect(sent.count == 3 && sent.last?["to"] as? String == MoveSamples.d && sent.last?["request_key"] as? String != "key-1")
    }

    @Test func anotherStartWaitsWhileTheFirstCannotBeLookedUp() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentArchiveTargets, try rig.targets([MoveSamples.d: ["can_take": true]]))
        try await rig.open()
        let tile = try await rig.tile(MoveSamples.b), other = try await rig.tile(MoveSamples.d)
        await rig.studio.answer(.agentMove, .lost)
        await rig.studio.answer(.agentMoves, .lost)
        #expect(await !rig.model.start(to: tile))
        rig.pass(3_600)
        #expect(await !rig.model.start(to: other))
        #expect(await rig.studio.count(.agentMove) == 1)
        // A row that this app can't read may be the move.
        await rig.studio.answer(.agentMoves, try MoveSamples.moves([["side": "source"]]))
        #expect(await !rig.model.start(to: other))
        #expect(await rig.studio.count(.agentMove) == 1)
    }

    @Test func whatTheTransportKnowsOfALostStartCounts() async throws {
        let refused = MoveRig()
        try await refused.ready()
        try await refused.open()
        await refused.studio.answer(.agentMove, .lostWithEffect("effect"))
        await refused.studio.settle("effect", try MoveSamples.refusal("move_cap"))
        let first = try await refused.tile(MoveSamples.b)
        #expect(await !refused.model.start(to: first))
        #expect(refused.model.startNotice == "Studio is already moving four Fonsos. Try again once one of them has moved.")
        #expect(refused.starts[MoveSamples.agentID] == nil)

        let accepted = MoveRig()
        try await accepted.ready()
        try await accepted.open()
        await accepted.studio.answer(.agentMove, .lostWithEffect("effect"))
        await accepted.studio.settle("effect", try MoveSamples.named("move-accepted", in: "progress").answer)
        let second = try await accepted.tile(MoveSamples.b)
        #expect(await accepted.model.start(to: second))
        #expect(await accepted.studio.count(.agentMove) == 1)
        #expect(accepted.model.isMoving)

        let unsent = MoveRig()
        try await unsent.ready()
        try await unsent.open()
        await unsent.studio.answer(.agentMove, .notSent)
        let tile = try await unsent.tile(MoveSamples.b)
        #expect(await !unsent.model.start(to: tile))
        #expect(await !unsent.model.start(to: tile))
        #expect(try await unsent.studio.keys(.agentMove) == ["key-1", "key-1"])
    }

    // MARK: Finding

    @Test func aPageFindsAMoveThatBeganElsewhere() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentMoves, try MoveSamples.moves([
            MoveSamples.move(["agent_id": "agent_other"]), MoveSamples.move(["side": "receiver"]), MoveSamples.move(["step": "aborted"]),
            MoveSamples.move(["cut_id": "desktops"]),
        ]))
        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["cut_id": "desktops", "step": "sealed"])))
        rig.model.setVisible(true)
        try #require(await WatchTestSupport.eventually { rig.model.isMoving })
        #expect(rig.steps()[2].mark == .running && !rig.model.canChoose)
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { rig.steps()[1].mark == .running })
        #expect(try await rig.studio.requests(.agentMoveStatus).first?["cut_id"] as? String == "desktops")
        #expect(await rig.studio.count(.agentMove) == 0)
    }

    @Test func aMoveThatBeginsElsewhereWhileThePageIsOpenIsFound() async throws {
        let rig = MoveRig()
        try await rig.ready()
        try await rig.open()
        #expect(!rig.pauses.isWaiting)
        await rig.studio.hold(.agentMoves)
        await rig.studio.answer(.agentMoves, try MoveSamples.moves([MoveSamples.move()]))
        rig.fleet.leaving = AgentComputerMove(computer: "Computer B", waits: false)
        rig.publish()
        #expect(rig.model.card == .moving(title: "Moving to Computer B", alert: nil, steps: [], action: nil, note: nil))
        #expect(!rig.model.canChoose)
        await rig.studio.release()
        try #require(await WatchTestSupport.eventually { rig.action() == .stop })
    }

    @Test func nothingIsReadOnceThePageHasGoneAndTheMoveIsThereAgain() async throws {
        let rig = MoveRig()
        try await rig.ready()
        await rig.studio.answer(.agentMoves, try MoveSamples.moves([MoveSamples.move()]))
        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move()))
        rig.model.setVisible(true)
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { rig.pauses.isWaiting && rig.pauses.asked.count == 2 })
        rig.model.setVisible(false)
        await WatchTestSupport.settle()
        let calls = await rig.studio.calls.count
        rig.pauses.pass()
        await WatchTestSupport.settle()
        #expect(await rig.studio.calls.count == calls && !rig.pauses.isWaiting)

        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["step": "released", "status": NSNull()])))
        rig.model.setVisible(true)
        #expect(rig.steps()[2].mark == .running)
        let done = ComputerMoveCard.done(title: "Moved to Computer B", banner: "Cedar now lives on Computer B.", losses: nil)
        try #require(await WatchTestSupport.eventually { rig.model.card == done })
        #expect(rig.model.computerName == "Computer B" && !rig.model.canChoose && !rig.model.isMoving)
        await WatchTestSupport.settle()
        #expect(!rig.pauses.isWaiting)
        // The end shows until the page goes.
        rig.model.setVisible(false)
        #expect(rig.model.card == nil)
    }

    // MARK: Stuck at the other computer

    /// The recorded answers of computer B, which the Fonso goes to, beside a move that computer A still calls published.
    private func handedOver(_ sample: MoveSamples.Case) async throws -> MoveRig {
        let rig = MoveRig()
        rig.fleet.confirmedMember = MoveSamples.b
        let cut = try #require(sample.params["cut_id"] as? String)
        await rig.home.answer(.agentMoveStatus, sample.answer)
        try await moving(rig, ["cut_id": cut])
        return rig
    }

    private func alert(_ rig: MoveRig) -> String? {
        if case .moving(_, let alert, _, _, _)? = rig.model.card { return alert }
        return nil
    }

    @Test func aComputerThatCannotTakeTheFonsoOverSaysSoAndNothingElse() async throws {
        let sample = try MoveSamples.named("status-held-as-fork", in: "outcomes")
        let rig = try await handedOver(sample)
        try await rig.tick()
        let words = "The move is stuck: Runner on Computer B couldn’t take Cedar over, so it waits for a repair."
        try #require(await WatchTestSupport.eventually { self.alert(rig) == words })
        #expect(rig.steps()[3] == .init(words: "Handing Cedar over to Computer B", mark: .failed, note: "Didn’t finish"))
        #expect(rig.action() == nil)
        #expect(await rig.home.calls.allSatisfy { $0.method == "agent.move_status" })
        #expect(try await rig.home.requests(.agentMoveStatus).first?["cut_id"] as? String == sample.params["cut_id"] as? String)

        // No answer changes nothing, and neither does a computer that doesn't know the move.
        for answer in [.lost, try MoveSamples.refusal("unknown_move")] as [MovingComputer.Answer] {
            await rig.home.answer(.agentMoveStatus, answer)
            let reads = await rig.home.count(.agentMoveStatus)
            try await rig.tick()
            try #require(await WatchTestSupport.eventually { await rig.home.count(.agentMoveStatus) > reads })
            await WatchTestSupport.settle()
            #expect(alert(rig) == words)
        }
        // An answer that no longer says it takes it away.
        let going = try MoveSamples.move(["cut_id": sample.params["cut_id"] ?? "", "side": "receiver", "step": "activating", "status": NSNull()])
        await rig.home.answer(.agentMoveStatus, try MoveSamples.result(going))
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { self.alert(rig) == nil })
        #expect(rig.steps()[3].mark == .running)
    }

    @Test func theEndComesFromTheComputerItLeavesAlone() async throws {
        let rig = try await handedOver(try MoveSamples.named("status-done-with-losses", in: "outcomes"))
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { await rig.home.count(.agentMoveStatus) >= 1 })
        await WatchTestSupport.settle()
        // Computer B is done, and computer A hasn't said so.
        #expect(rig.model.isMoving && alert(rig) == nil && rig.steps()[3].mark == .running)

        let stuck = try MoveSamples.named("status-held-as-fork", in: "outcomes")
        let ended = try await handedOver(stuck)
        try await ended.tick()
        try #require(await WatchTestSupport.eventually { self.alert(ended) != nil })
        await ended.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["cut_id": stuck.params["cut_id"] ?? "", "step": "released"])))
        try await ended.tick()
        try #require(await WatchTestSupport.eventually { !ended.model.isMoving })
        #expect(ended.model.card == .done(title: "Moved to Computer B", banner: "Cedar now lives on Computer B.", losses: nil))
    }

    @Test func theOtherComputerIsAskedOnlyAfterTheHandoverAndWhenItCanAnswer() async throws {
        let sample = try MoveSamples.named("status-held-as-fork", in: "outcomes")
        let cases: [(String, @MainActor (MoveRig) async -> Void)] = [
            ("before the handover", { $0.fleet.confirmedMember = MoveSamples.a }),
            ("place not confirmed", { $0.fleet.confirmedMember = nil }),
            ("not connected", { $0.fleet.computers[1].isConnected = false }),
            ("two with one id", { $0.fleet.computers.append(.init(client: MovingComputer("copy"), member: MoveSamples.b, isConnected: true)) }),
            ("not offered", { await $0.home.offer([]) }),
        ]
        for (name, change) in cases {
            let rig = MoveRig()
            rig.fleet.confirmedMember = MoveSamples.b
            await change(rig)
            await rig.home.answer(.agentMoveStatus, sample.answer)
            try await moving(rig)
            try await rig.tick()
            try await rig.tick()
            await WatchTestSupport.settle()
            #expect(await rig.home.calls.isEmpty, "\(name)")
            #expect(alert(rig) == nil, "\(name)")
        }
    }

    // MARK: Stopping

    private func moving(_ rig: MoveRig, _ changes: [String: Any] = [:]) async throws {
        try await rig.ready()
        await rig.studio.answer(.agentMoves, try MoveSamples.moves([MoveSamples.move(changes)]))
        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(changes)))
        rig.model.setVisible(true)
        try #require(await WatchTestSupport.eventually { rig.model.isMoving })
    }

    @Test func aStopIsSentToTheComputerItLeavesAndShowsItsEnd() async throws {
        let rig = MoveRig()
        try await moving(rig)
        await rig.studio.answer(.agentMoveAbort, try MoveSamples.result(MoveSamples.move(["abort_requested": ["reason": "operator"]])))
        await rig.model.stop()
        #expect(await rig.studio.calls.last { $0.method == "agent.move_abort" }?.params
            == #"{"cut_id":"00000000000000000000000000000001","request_key":"key-1"}"#)
        #expect(rig.action() == .stopping)
        await rig.model.stop()
        #expect(await rig.studio.count(.agentMoveAbort) == 1)
        #expect(await rig.home.calls.isEmpty)
        await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["step": "aborted", "reason": "operator"])))
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { !rig.model.isMoving })
        #expect(rig.model.card == .stopped(title: "The move stopped", first: "Cedar stays on Studio and works as before.",
                                           second: "You stopped the move before Computer B took it over."))
        // It can be moved again from there.
        #expect(rig.model.canChoose)
    }

    @Test func aReadAskedBeforeTheStopChangesNothing() async throws {
        let rig = MoveRig()
        try await moving(rig)
        await rig.studio.hold(.agentMoveStatus)
        try await rig.tick()
        try #require(await WatchTestSupport.eventually { await rig.studio.count(.agentMoveStatus) == 1 })
        await rig.studio.answer(.agentMoveAbort, try MoveSamples.result(MoveSamples.move(["abort_requested": ["reason": "operator"]])))
        await rig.model.stop()
        await rig.studio.release()
        try #require(await WatchTestSupport.eventually { rig.pauses.isWaiting })
        #expect(rig.action() == .stopping)
    }

    @Test func aStopThatComesTooLateSaysSo() async throws {
        let rig = MoveRig()
        try await moving(rig)
        await rig.studio.answer(.agentMoveAbort, try MoveSamples.named("abort-after-boundary", in: "progress").answer)
        await rig.model.stop()
        #expect(rig.action() == .late("It can’t be stopped now: Computer B has started taking it over. It finishes on Computer B."))
        #expect(await rig.studio.count(.agentMoveStatus) >= 1)
        #expect(rig.note() == nil)
    }

    @Test func aRefusedStopSaysWhyAndALostOneKeepsItsKey() async throws {
        let rig = MoveRig()
        try await moving(rig)
        await rig.studio.answer(.agentMoveAbort, .lost, try MoveSamples.refusal("operator_declined"), .lost)
        await rig.model.stop()
        #expect(rig.note() == "The change may not have been made." && rig.action() == .stop)
        await rig.model.stop()
        #expect(rig.note() == "You didn’t confirm, so nothing changed.")
        await rig.model.stop()
        #expect(try await rig.studio.keys(.agentMoveAbort) == ["key-1", "key-1", "key-2"])
    }

    @Test func whereTheFonsoLivesDecidesWhetherItCanBeStopped() async throws {
        let rig = MoveRig()
        try await moving(rig)
        #expect(rig.action() == .stop)
        rig.fleet.confirmedMember = nil
        rig.publish()
        #expect(rig.action() == nil)
        await rig.model.stop()
        #expect(await rig.studio.count(.agentMoveAbort) == 0)
        rig.fleet.confirmedMember = MoveSamples.b
        rig.publish()
        #expect(rig.steps()[3].mark == .running)
        #expect(rig.action() == .late("It can’t be stopped now: Computer B has started taking it over. It finishes on Computer B."))
        rig.fleet.computers[0].isConnected = false
        rig.publish()
        #expect(rig.action() == .paused("Studio can’t be reached right now."))
        let reads = await rig.studio.count(.agentMoveStatus)
        try await rig.tick()
        await WatchTestSupport.settle()
        #expect(await rig.studio.count(.agentMoveStatus) == reads)
    }

    @Test func aStuckStopCannotBeTriedFromThePhone() async throws {
        let rig = MoveRig()
        try await moving(rig, ["status": "abort_stuck", "step": "exported", "abort_requested": ["reason": "operator"],
                               "hold": ["code": "digest_mismatch", "module_id": "basal"]])
        #expect(rig.model.card == .stuck(title: "Moving to Computer B", first: "Stopping the move is stuck, so Cedar stays paused on Studio.",
                                         second: "Automations wouldn’t undo its part. Once it’s fixed, try again in Alfonso on Studio."))
        await rig.model.stop()
        #expect(await rig.studio.count(.agentMoveAbort) == 0)
        #expect(!rig.model.canChoose)
    }

    @Test func theWaitForAComputerThatIsOffIsAnAmberStep() async throws {
        let rig = MoveRig()
        rig.fleet.computers[1].isConnected = false
        try await moving(rig)
        #expect(rig.steps()[2] == .init(words: "Waiting for Computer B", mark: .waiting,
                                        note: "It isn’t connected, and Cedar can’t answer until it is."))
        rig.fleet.computers[1].isConnected = true
        rig.publish()
        #expect(rig.steps()[2] == .init(words: "Waiting for Computer B to take it", mark: .running, note: nil))
    }
}
