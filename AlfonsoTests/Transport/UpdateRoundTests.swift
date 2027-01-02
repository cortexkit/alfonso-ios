import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// One confirmation, several computers, one after the other. The computers here answer as the service does, and the shared rules decide.
@MainActor
struct UpdateRoundTests {
    /// What Connected Devices takes and answers. A computer that isn't ready may have begun all the same, so that's no refusal.
    @Test func everyRecordedStepGoesOutAsItIsTakenAndIsReadAsItIsMeant() throws {
        let file = SignedSample.fixtures.appendingPathComponent("computer-update-v1/cases.json")
        let cases = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["cases"] as? [[String: Any]])
        var unclear: [String] = [], refused: [String] = [], steps = 0
        for one in cases {
            let name = try #require(one["name"] as? String), request = try #require(one["request"] as? [String: Any])
            let params = try #require(request["params"] as? [String: Any]), plan = try #require(params["plan_digest"] as? String)
            let approval = params["approval"] as? [String: String]
            let step = try approval.map { ComputerUpdateStep.accept(plan: plan, statement: try #require($0["statement"]), signature: try #require($0["signature"])) } ?? .start(plan: plan)
            // The phone takes nothing back, and it never names itself.
            if request["method"] as? String == step.operation.rawValue, params["device"] == nil {
                steps += 1
                #expect(NSDictionary(dictionary: step.params) == NSDictionary(dictionary: params), "\(name)")
            }
            guard let code = (one["error"] as? [String: Any])?["code"] as? String else { continue }
            switch ComputerUpdateReply(.refused(code: code, detail: nil, message: nil)) {
            case .refused(let read): refused.append(read)
            case .noAnswer: unclear.append(code)
            case .done: Issue.record("\(name) isn't done")
            }
        }
        #expect(steps == 16)
        #expect(unclear == ["not_ready"])
        #expect(Set(refused) == ["approval_expired", "bad_approval", "clocks_differ", "not_accepted", "not_an_approver", "not_detached", "plan_stale",
                                 "service_too_old", "bad_request"])
    }

    @Test func oneConfirmationUpdatesOneComputerAfterTheOther() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            let window = try #require(round.window)
            #expect(window.rows.map(\.id) == [birch.key, oak.key])
            #expect(window.rows.map(\.isTicked) == [true, true])
            round.confirm(window)
            try #require(await rig.turns { await birch.steps.contains(.start(plan: birch.plan)) })
            #expect(rig.signatures.count == 1, "one check for all")
            let accepted = await (birch.steps.first, oak.steps.first)
            guard case let .accept(plan, statement, signature)? = accepted.0, case let .accept(otherPlan, otherStatement, otherSignature)? = accepted.1 else {
                Issue.record("both computers get the confirmation before anything begins")
                return
            }
            let plans = await [birch.plan, oak.plan]
            #expect([plan, otherPlan] == plans)
            #expect(statement == otherStatement && signature == otherSignature)
            #expect(WanMaterial.dataFromBase64URL(statement) == rig.signatures.first)

            #expect(await rig.turns { round.stand?.lines.first?.state == .working })
            #expect(await oak.starts == 0, "one at a time")
            await birch.finish()
            try #require(await rig.turns { await oak.steps.contains(.start(plan: oak.plan)) })
            #expect(round.stand?.lines.first?.state == .updated)
            await oak.finish()
            #expect(await rig.turns { round.stand?.isOver == true })
            #expect(await birch.starts == 1)
            #expect(await oak.starts == 1)
            round.pageClosed()
            #expect(round.stand == nil)
            #expect(await rig.turns { await rig.driver.keptRound() == .nothing })
        }
    }

    @Test func theNextOneWaitsForAComputerThatWentAwayRightAfterItsStart() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.goSilentWithTheStart()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            rig.report(off: [rig.birch.key])
            for _ in 0 ..< 8 { await rig.turn(30_000) }
            #expect(await oak.starts == 0)
            #expect(round.stand?.lines.first?.state == .restarting)
            // After five minutes it should have been back.
            try #require(await rig.turns { round.stand?.lines.first?.state == .away })
            guard case .askToGoOn(let about, let then, _, _)? = round.stand?.next else {
                Issue.record("the person is asked, and nothing begins by itself")
                return
            }
            #expect((about, then) == (birch.key, oak.key))
            #expect(await oak.starts == 0)

            await birch.finish()
            await birch.speak()
            rig.report()
            #expect(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
            #expect(await birch.starts == 1, "its own answer says that it's done")
        }
    }

    @Test func thePersonCanGoOnWithoutAComputerThatIsGone() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), oak = rig.oak, birch = rig.birch
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            rig.report(off: [rig.birch.key])
            try #require(await rig.turns(by: 30_000) { if case .askToGoOn? = round.stand?.next { true } else { false } })
            #expect(await (birch.starts, oak.starts) == (1, 0))
            round.goOn(try #require(round.stand))
            #expect(await rig.turns { await oak.starts == 1 })
        }
    }

    /// The person ends the round after the computer that is being updated. That holds after the app was closed, too, and nobody is asked again.
    @Test(arguments: [false, true]) func theOthersStayAsTheyAreAfterAStop(appEnds: Bool) async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.map(\.state) == [.working, .waits] })
            let drawn = try #require(round.stand)
            #expect(drawn.stop?.id == birch.key)
            round.stopAfter(drawn)
            #expect(round.stand?.stop == nil && round.stand?.above != drawn.above)
            #expect(round.stand?.lines.map(\.state) == [.working, .notStarted])

            var now = rig
            if appEnds {
                await rig.turn(1_000)
                rig.appEnds()
                now = try rig.openedAgain(folder)
                try #require(await now.turns { now.driver.round?.stand != nil })
            }
            await birch.finish()
            #expect(await now.turns { now.driver.round?.stand?.next == .over }, "\(now.standing)")
            for _ in 0 ..< 6 { await now.turn(10_000) }
            #expect(await oak.starts == 0)
            #expect(now.driver.round?.stand?.lines.map(\.state) == [.updated, .notStarted])
        }
    }

    /// The sheet was drawn while the first one was at work. Meanwhile the next one has begun, and a press on the old button doesn't count for it.
    @Test func aStopCountsOnlyForTheComputerThatItNamed() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.stop != nil })
            let drawn = try #require(round.stand)
            await birch.finish()
            try #require(await rig.turns { await oak.starts == 1 })
            round.stopAfter(drawn)
            await oak.finish()
            #expect(await rig.turns { round.stand?.lines.map(\.state) == [.updated, .updated] }, "\(rig.standing)")
        }
    }

    /// Nothing else is stored until the computer is done, so the phone has to try that again by itself.
    @Test func aStopThatCouldNotBeStoredIsStoredLater() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            try rig.blockStorage(folder)
            round.stopAfter(try #require(round.stand))
            await rig.turn(1_000)
            try rig.freeStorage(folder)
            for _ in 0 ..< 4 { await rig.turn(5_000) }
            rig.appEnds()

            let next = try rig.openedAgain(folder)
            await birch.finish()
            #expect(await next.turns { next.driver.round?.stand?.next == .over }, "\(next.standing)")
            #expect(await oak.starts == 0)
        }
    }

    @Test func nothingIsSignedThatTheSheetDidNotShow() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder)
            let round = try await rig.opened(), drawn = try #require(round.window)
            await rig.birch.offer("c3")
            rig.driver.refresh()
            try #require(await rig.turns { round.window != drawn })
            round.confirm(drawn)
            await WatchTestSupport.settle()
            #expect(!round.isConfirming)
            #expect(rig.signatures.isEmpty)
            #expect(await rig.birch.steps.isEmpty)
        }
    }

    @Test func aClosedCheckSendsNothingAndLeavesTheTicks() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder, signs: .cancelled)
            let round = try await rig.opened()
            round.toggle(rig.oak.key)
            let window = try #require(round.window)
            #expect(window.rows.map(\.isTicked) == [true, false])
            round.confirm(window)
            #expect(await rig.turns { !round.isConfirming && rig.signatures.count == 1 })
            #expect(round.window == window)
            #expect(await rig.birch.steps.isEmpty)
            #expect(round.stand == nil)
        }
    }

    @Test func afterARestartTheRoundGoesOnWithoutASecondStart() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.goSilentWithTheStart()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            rig.appEnds()

            let next = try rig.openedAgain(folder)
            await birch.speak()
            #expect(await next.turns { next.driver.round?.stand?.lines.first?.state == .working }, "\(next.standing)")
            #expect(await (birch.starts, oak.starts) == (1, 0))
            await birch.finish()
            #expect(await next.turns { await oak.starts == 1 }, "\(next.standing)")
            #expect(await birch.starts == 1)
        }
    }

    /// Its last answer is from before the start. Only what the phone stored says that it was told to begin.
    @Test func afterARestartAComputerThatIsGoneStandsInTheWay() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.goSilentWithTheStart()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            rig.appEnds()

            let next = try rig.openedAgain(folder, off: [birch.key])
            try #require(await next.turns(by: 30_000) { if case .askToGoOn? = next.driver.round?.stand?.next { true } else { false } }, "\(next.standing)")
            #expect(next.driver.round?.stand?.lines.map(\.state) == [.away, .waits])
            #expect(await oak.starts == 0)
        }
    }

    /// The service answers the same start with the same update, so a start of which nobody knows anything is sent once more.
    @Test func aStartThatDidNotArriveGoesOutAgainBeforeAnyOther() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.loseStarts(1)
            round.confirm(try #require(round.window))
            #expect(await rig.turns { await birch.starts == 2 }, "\(rig.standing)")
            #expect(await rig.turns { round.stand?.lines.first?.state == .working })
            #expect(await oak.starts == 0)
            #expect(rig.signatures.count == 1)
        }
    }

    /// The refusal itself says that the computer is at work, so the next one doesn't begin because of it.
    @Test func aComputerThatIsBeingUpdatedAlreadyDoesNotLetTheNextOneBegin() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.beginThere()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            for _ in 0 ..< 12 { await rig.turn(5_000) }
            #expect(await oak.starts == 0, "\(rig.standing)")
            await birch.speak()
            #expect(await rig.turns { round.stand?.lines.first?.state == .busy }, "\(rig.standing)")
            #expect(await oak.starts == 0)
            await birch.finish()
            #expect(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
        }
    }

    @Test func aComputerThatIsUnpairedDuringItsUpdateEndsTheRound() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            rig.know(without: birch.key)
            for _ in 0 ..< 12 { await rig.turn(5_000) }
            #expect(await oak.starts == 0, "nobody can say any more how it ended")
            #expect(round.stand?.next == .over)
            #expect(await rig.driver.keptRound() == .nothing)
            round.pageClosed()
            #expect(round.stand == nil)
        }
    }

    @Test func aComputerThatIsOnlyOffGetsItsTurnAfterThePageHasClosed() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            rig.report(off: [oak.key])
            await birch.finish()
            try #require(await rig.turns { round.stand?.next == .done }, "\(rig.standing)")
            #expect(round.takesTicks, "others can be chosen meanwhile")
            round.pageClosed()
            #expect(round.stand?.lines.map(\.state) == [.updated, .offNow])
            rig.report()
            #expect(await rig.turns { await oak.starts == 1 })
        }
    }

    /// Otherwise the next one could begin because of an answer from before the phone lay in a pocket for an hour.
    @Test func afterTheAppComesBackEveryComputerIsAskedAnewBeforeTheNextOneBegins() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            rig.report(off: [oak.key])
            await birch.finish()
            try #require(await rig.turns { round.stand?.lines.first?.state == .updated })
            rig.driver.setActive(false)
            await birch.goSilent()
            rig.report()
            rig.driver.setActive(true)
            for _ in 0 ..< 6 { await rig.turn(5_000) }
            #expect(await oak.starts == 0, "\(rig.standing)")
            await birch.speak()
            #expect(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
        }
    }

    /// For thirty seconds the confirmation is sent again. Later it would begin something that the person doesn't see any more.
    @Test func theRoundBeginsWithoutAComputerThatDoesNotTakeTheConfirmation() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await oak.loseConfirmations(true)
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            let sent = await oak.steps.count
            #expect(sent > 1)
            await birch.finish()
            try #require(await rig.turns { if case .askAgain? = round.stand?.next { true } else { false } }, "\(rig.standing)")
            #expect(await oak.steps.count == sent)

            // The page closes while another confirmation is on its way, and nothing waits for it forever.
            round.open()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await oak.steps.count > sent })
            round.pageClosed()
            #expect(await rig.turns { !round.isConfirming })
            #expect(rig.signatures.count == 2)
        }
    }

    @Test func aComputerThatRefusesTheStartLosesItsTurn() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.refuseStarts(with: "not_detached")
            round.confirm(try #require(round.window))
            #expect(await rig.turns { await oak.starts == 1 })
            await oak.finish()
            #expect(await rig.turns { round.stand?.isOver == true })
            #expect(await birch.starts == 1, "it would refuse the next one as well")
            #expect(round.stand?.lines.first?.state == .notStarted)
            #expect(round.stand?.refusal(of: birch.key) != nil)
        }
    }

    @Test func whyAComputerRefusedStandsAtItsTickWhenThePersonIsAskedAgain() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.refuseConfirmations(with: "approval_expired")
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await oak.starts == 1 })
            await oak.finish()
            try #require(await rig.turns { if case .askAgain? = round.stand?.next { true } else { false } })
            round.open()
            #expect(round.window?.rows.filter(\.isTicked).map(\.id) == [birch.key])
            #expect(round.stand?.refusal(of: birch.key) != nil)

            await birch.refuseConfirmations(with: nil)
            round.confirm(try #require(round.window))
            #expect(await rig.turns { await birch.starts == 1 })
            #expect(await oak.starts == 1)
            #expect(rig.signatures.count == 2, "another confirmation is another check")
        }
    }

    /// For some minutes after a release a computer shows its old list. It finds the new one when its update begins, and updates nothing. Then one
    /// more check is enough for all, so the person is asked before the next computer begins.
    @Test func aChangedListIsAskedAboutWhileTheOthersStillWait() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.findsAnotherList("c4")
            round.confirm(try #require(round.window))
            try #require(await rig.turns { if case .askAgain(let ids, _)? = round.stand?.next { ids == [birch.key, oak.key] } else { false } }, "\(rig.standing)")
            #expect(await oak.starts == 0)
            #expect(round.stand?.lines.map(\.state) == [.notStarted, .waits])
            #expect(round.stand?.isOver == false, "the other one still waits for its turn")
            #expect(round.stand?.refusal(of: birch.key) != nil)
            round.open()
            #expect(round.window?.rows.filter(\.isTicked).map(\.id) == [birch.key, oak.key])

            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 2 }, "\(rig.standing)")
            await birch.finish()
            try #require(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
            await oak.finish()
            #expect(await rig.turns { round.stand?.isOver == true }, "\(rig.standing)")
            #expect(rig.signatures.count == 2)
        }
    }

    /// Somebody begins the update on that computer itself while the person confirms it here.
    @Test func nothingJoinsARoundThatWentOnDuringTheCheck() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.refuseConfirmations(with: "approval_expired")
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await oak.starts == 1 })
            await oak.finish()
            try #require(await rig.turns { if case .askAgain? = round.stand?.next { true } else { false } })
            await birch.refuseConfirmations(with: nil)
            round.open()
            let sent = await birch.steps.count
            rig.duringCheck.withLock { $0 = {
                await birch.updateThere()
                _ = await rig.turns { round.stand?.lines.first?.state == .busy }
            } }
            round.confirm(try #require(round.window))
            #expect(await rig.turns { !round.isConfirming && rig.signatures.count == 2 })
            #expect(round.stand?.lines.first?.state == .busy, "\(rig.standing)")
            #expect(await birch.steps.count == sent, "the computer gets nothing that it would have to refuse")
            #expect(round.window == nil && round.problem == nil)
        }
    }

    /// While the second confirmation is on its way, the computer of the first one comes back and says that it's done.
    @Test func aSecondConfirmationKeepsWhatWasLearntMeanwhile() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.toggle(oak.key)
            await birch.goSilentWithTheStart()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            rig.report(off: [birch.key])
            try #require(await rig.turns(by: 30_000) { round.stand?.lines.first?.state == .away && round.takesTicks }, "\(rig.standing)")

            round.open()
            if round.window?.rows.first(where: { $0.id == oak.key })?.isTicked == false { round.toggle(oak.key) }
            await oak.loseConfirmations(true)
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await !oak.steps.isEmpty })
            await birch.finish()
            await birch.speak()
            rig.report()
            for _ in 0 ..< 6 { await rig.turn(1_000) }
            #expect(round.isConfirming)
            await oak.loseConfirmations(false)
            #expect(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
            #expect(round.stand?.lines.first { $0.id == birch.key }?.state == .updated)
            #expect(await birch.starts == 1)
            rig.appEnds()
            let next = try rig.openedAgain(folder)
            #expect(await next.turns { next.driver.round?.stand?.lines.count == 2 }, "both are in what was stored")
        }
    }

    /// People pair a computer again exactly when it doesn't come back.
    @Test func aComputerThatIsPairedAnewDoesNotWakeARoundThatIsOver() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            rig.know(without: birch.key)
            rig.connect()
            for _ in 0 ..< 12 { await rig.turn(5_000) }
            #expect(round.stand?.next == .over, "\(rig.standing)")
            #expect(round.takesTicks, "the page has its button again")
            #expect(await oak.starts == 0)
            round.pageClosed()
            #expect(round.stand == nil)
        }
    }

    @Test func aConfirmationThatEndsAfterItsRoundIsOverBeginsANewOne() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.refuseConfirmations(with: "approval_expired")
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await oak.starts == 1 })
            await oak.finish()
            try #require(await rig.turns { if case .askAgain? = round.stand?.next { true } else { false } })
            await birch.refuseConfirmations(with: nil)
            round.open()
            rig.duringCheck.withLock { $0 = { rig.know(without: oak.key) } }
            round.confirm(try #require(round.window))
            #expect(await rig.turns { await birch.starts == 1 }, "\(rig.standing)")
            #expect(round.stand?.lines.map(\.id) == [birch.key])
        }
    }

    /// Its new version can take it away only after the update has ended well. Two would be down then, and the next one may be needed to repair it.
    @Test(arguments: [true, false]) func theNextOneDoesNotBeginWhileAnUpdatedOneIsGone(isConnected: Bool) async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder, hasWillow: true), birch = rig.birch, oak = rig.oak, willow = rig.willow
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            await birch.finish()
            try #require(await rig.turns { await oak.starts == 1 })
            #expect(round.stand?.lines.map(\.id) == [birch.key, oak.key, willow.key])
            await birch.goSilent()
            if !isConnected { rig.report(off: [birch.key]) }
            for _ in 0 ..< 20 { await rig.turn(5_000) }
            await oak.finish()
            try #require(await rig.turns(by: 5_000) { if case .askToGoOn? = round.stand?.next { true } else { false } }, "\(rig.standing)")
            #expect(round.stand?.lines.first?.state == .away)
            #expect(await willow.starts == 0)
            await birch.speak()
            rig.report()
            #expect(await rig.turns { await willow.starts == 1 }, "\(rig.standing)")
            #expect(round.stand?.lines.first?.state == .updated)
        }
    }

    @Test func goingOnWithoutAComputerEndsWithItsReturn() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder, hasWillow: true), birch = rig.birch, oak = rig.oak, willow = rig.willow
            let round = try await rig.opened()
            await birch.goSilentWithTheStart()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            rig.report(off: [birch.key])
            try #require(await rig.turns(by: 30_000) { if case .askToGoOn? = round.stand?.next { true } else { false } })
            round.goOn(try #require(round.stand))
            try #require(await rig.turns { await oak.starts == 1 })

            await birch.finish()
            await birch.speak()
            rig.report()
            try #require(await rig.turns { round.stand?.lines.first?.state == .updated }, "\(rig.standing)")
            rig.report(off: [birch.key])
            await oak.finish()
            #expect(await rig.turns(by: 30_000) { if case .askToGoOn? = round.stand?.next { true } else { false } }, "\(rig.standing)")
            #expect(await willow.starts == 0)
        }
    }

    /// The person went on without the first one, and the second one has taken its start but doesn't show it yet. Two would begin at once.
    @Test func aLostStartIsNotSentAgainWhileALaterOneIsInDoubt() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.loseStarts(1)
            await birch.goSilentWithTheStart()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await birch.starts == 1 })
            rig.report(off: [birch.key])
            try #require(await rig.turns(by: 30_000) { if case .askToGoOn? = round.stand?.next { true } else { false } }, "\(rig.standing)")
            await oak.hideItsUpdate(true)
            round.goOn(try #require(round.stand))
            try #require(await rig.turns { await oak.starts == 1 })

            await birch.speakAgain()
            rig.report()
            for _ in 0 ..< 30 { await rig.turn(1_000) }
            #expect(await birch.starts == 1, "\(rig.standing)")
            await oak.hideItsUpdate(false)
            for _ in 0 ..< 30 { await rig.turn(1_000) }
            #expect(await birch.starts == 1, "\(rig.standing)")
            await oak.finish()
            #expect(await rig.turns { await birch.starts == 2 }, "\(rig.standing)")
        }
    }

    @Test func thePersonCanGoOnWithoutAComputerThatNeverStarts() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            await birch.loseStarts(1_000)
            round.confirm(try #require(round.window))
            try #require(await rig.turns(by: 5_000) { if case .askToGoOn? = round.stand?.next { true } else { false } }, "\(rig.standing)")
            #expect(round.stand?.lines.first?.state == .doesntStart)
            #expect(await (birch.starts, oak.starts) == (15, 0))
            round.goOn(try #require(round.stand))
            #expect(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
        }
    }

    /// A broken new version can look like this: the connection stands or comes again and again, and no question is answered.
    @Test(arguments: ["stands", "comes anew", "is lost and comes back"])
    func aComputerThatSaysNothingDoesNotHoldTheRoundForever(connection: String) async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            await birch.goSilent()
            var isOff = false, minutes = 0
            while minutes < 20 {
                if case .askToGoOn? = round.stand?.next { break }
                switch connection {
                case "comes anew": await birch.reconnect()
                case "is lost and comes back":
                    isOff.toggle()
                    rig.report(off: isOff ? [birch.key] : [])
                default: break
                }
                for _ in 0 ..< 12 { await rig.turn(5_000) }
                minutes += 1
            }
            guard case .askToGoOn(let about, _, _, _)? = round.stand?.next else {
                Issue.record("nobody is asked: \(rig.standing)")
                return
            }
            #expect(about == birch.key)
            #expect((5 ... 8).contains(minutes), "after \(minutes) minutes")
            #expect(await oak.starts == 0)
        }
    }

    /// Otherwise a second one could be ticked in the moment in which the finger comes down.
    @Test func aComputerThatCanBeUpdatedOnlyLaterIsNotTickedByItself() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            await oak.goSilent()
            rig.connect()
            rig.driver.appear(UUID(), updates: true)
            try #require(await rig.turns { rig.driver.pages?.updates.updateButton?.computer == birch.key })
            let round = try #require(rig.driver.round)
            round.open()
            #expect(round.window?.rows.filter(\.isTicked).map(\.id) == [birch.key])
            await oak.speak()
            rig.driver.refresh()
            try #require(await rig.turns { round.window?.rows.allSatisfy { $0.planDigest != nil } == true && round.window?.rows.count == 2 })
            #expect(round.window?.rows.filter(\.isTicked).map(\.id) == [birch.key])
        }
    }

    /// Whether a computer was told to start isn't known then, and that isn't the same as no.
    @Test func nothingCanBeChosenBeforeTheStoredRoundCouldBeRead() async throws {
        try await withTemporaryFolder { folder in
            let name = SHA256.hash(data: Data("one".utf8)).map { String(format: "%02x", $0) }.joined()
            let place = folder.appending(path: "rounds/\(name).round", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let rig = try UpdateRoundRig(folder)
            rig.connect()
            rig.driver.appear(UUID(), updates: true)
            try #require(await rig.turns { rig.driver.computers.allSatisfy(rig.driver.isCurrent) })
            #expect(await rig.driver.keptRound() == .unreadable)
            let round = try #require(rig.driver.round)
            #expect(!round.takesTicks && rig.driver.pages?.updates.updateButton == nil)
            try FileManager.default.removeItem(at: place)
            #expect(await rig.turns { round.takesTicks && rig.driver.pages?.updates.updateButton != nil })
        }
    }

    @Test func theMainComputerIsUpdatedLast() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            await oak.say(main: ComputerFingerprint.of(Data(repeating: 0x0b, count: 32)))
            let round = try await rig.opened()
            try #require(await rig.turns { round.window?.rows.map(\.id) == [oak.key, birch.key] })
            round.confirm(try #require(round.window))
            #expect(await rig.turns { await oak.starts == 1 })
            #expect(await birch.starts == 0)
        }
    }

    @Test func aComputerWithAnotherTimeCannotBeTicked() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder)
            await rig.oak.setClock(ahead: 6 * 60_000)
            let round = try await rig.opened()
            try #require(await rig.turns { round.window?.rows.count == 2 })
            #expect(round.window?.rows.map { $0.planDigest != nil } == [true, false])
        }
    }

    @Test func nothingBeginsWhileTheAppIsNotInFront() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch, oak = rig.oak
            let round = try await rig.opened()
            round.confirm(try #require(round.window))
            try #require(await rig.turns { round.stand?.lines.first?.state == .working })
            rig.driver.setActive(false)
            await birch.finish()
            for _ in 0 ..< 6 { await rig.turn(10_000) }
            #expect(await oak.starts == 0)
            rig.driver.setActive(true)
            #expect(await rig.turns { await oak.starts == 1 })
        }
    }

    @Test func nothingGoesOutThatThePhoneCouldNotStore() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder), birch = rig.birch
            let round = try await rig.opened()
            try rig.blockStorage(folder)
            round.confirm(try #require(round.window))
            #expect(await rig.turns { round.problem == .notSaved })
            #expect(!round.isConfirming && round.window != nil && round.stand == nil)
            #expect(await birch.steps.isEmpty)

            // Or only the start can't be stored.
            try rig.freeStorage(folder)
            await rig.oak.loseConfirmations(true)
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await !birch.steps.isEmpty })
            try rig.blockStorage(folder)
            try #require(await rig.turns { round.stand != nil && round.problem == .notSaved })
            for _ in 0 ..< 4 { await rig.turn(5_000) }
            #expect(await birch.starts == 0)
            try rig.freeStorage(folder)
            #expect(await rig.turns { await birch.starts == 1 })
            #expect(round.problem == nil)
        }
    }

    /// The others go on meanwhile. Once somebody has allowed this phone there, the confirmation from before counts, and nobody confirms twice.
    @Test func aComputerThatAsksItsPersonFirstIsInNobodysWay() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder, counts: [UpdatableComputer.birch: .asksFirst]), birch = rig.birch, oak = rig.oak
            await birch.asksFirst()
            let round = try await rig.opened()
            try #require(await rig.turns { round.window?.rows.allSatisfy { $0.planDigest != nil } == true })
            #expect(round.window?.rows.map { $0.asksFirst != nil } == [true, false])
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
            #expect(round.stand?.lines.first?.state == .allowThere)
            await oak.finish()

            let before = await birch.confirmations.count
            for _ in 0 ..< 60 { await rig.turn(1_000) }
            let sent = await birch.confirmations
            #expect((4 ... 6).contains(sent.count - before), "\(sent.count - before) in a minute")
            #expect(sent.allSatisfy { $0 == sent.first })
            #expect(await birch.starts == 0)

            await birch.refuseConfirmations(with: nil)
            #expect(await rig.turns { await birch.starts == 1 }, "\(rig.standing)")
            #expect(rig.signatures.count == 1)
        }
    }

    /// A signature is too old after ten minutes, and it's gone when the app has ended. Then only the person can go on.
    @Test(arguments: [false, true])
    func nobodyHasAllowedThePhoneThereInTime(appEnds: Bool) async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder, counts: [UpdatableComputer.birch: .asksFirst]), birch = rig.birch, oak = rig.oak
            await birch.asksFirst()
            var round = try await rig.opened()
            try #require(await rig.turns { round.window?.rows.allSatisfy { $0.planDigest != nil } == true })
            round.confirm(try #require(round.window))
            try #require(await rig.turns { await oak.starts == 1 }, "\(rig.standing)")
            await oak.finish()
            try #require(await rig.turns { round.stand?.lines.map(\.state) == [.allowThere, .updated] }, "\(rig.standing)")
            var now = rig
            if appEnds {
                rig.appEnds()
                let before = await birch.confirmations.count
                now = try rig.openedAgain(folder, counts: [UpdatableComputer.birch: .asksFirst])
                now.driver.appear(UUID(), updates: true)
                round = try #require(now.driver.round)
                try #require(await now.turns { round.stand?.lines.first?.state == .allowThere }, "\(now.standing)")
                for _ in 0 ..< 10 { await now.turn(5_000) }
                #expect(await birch.confirmations.count == before)
            }
            try #require(await now.turns(by: 5_000) { if case .askAgain(let ids, _)? = round.stand?.next { ids == [birch.key] } else { false } }, "\(now.standing)")
            let sent = await birch.confirmations.count
            for _ in 0 ..< 10 { await now.turn(5_000) }
            #expect(await birch.confirmations.count == sent)
            #expect(round.takesTicks && rig.signatures.count == 1)
        }
    }

    @Test func aComputerWhereThisPhonesKeyIsNotListedCannotBeTicked() async throws {
        try await withTemporaryFolder { folder in
            let rig = try UpdateRoundRig(folder, counts: [UpdatableComputer.oak: .no])
            let round = try await rig.opened(), window = try #require(round.window)
            #expect(window.rows.map { $0.planDigest != nil } == [true, false])
            round.toggle(rig.oak.key)
            #expect(round.window?.rows.map(\.isTicked) == [true, false])
        }
    }
}

@MainActor
struct UpdateRoundRig {
    let clock: TurnedClock
    let driver: ComputerVersions
    let birch: UpdatableComputer
    let oak: UpdatableComputer
    /// Only in the rounds with three.
    let willow: UpdatableComputer
    private let peers: [UpdatableComputer]
    /// What was signed.
    private let signed: LockedValue<[Data]>
    var signatures: [Data] { signed.withLock { $0 } }
    /// What happens while the person looks at the phone or puts a finger on it.
    let duringCheck = LockedValue<(@MainActor @Sendable () async -> Void)?>(nil)

    init(_ folder: URL, clock: TurnedClock = .init(), languages: [String] = ["en"], birch: UpdatableComputer? = nil, oak: UpdatableComputer? = nil,
         onlyBirch: Bool = false, hasWillow: Bool = false, signs: UpdateRound.Signed = .signature(Data("signature".utf8)), counts: [String: AllComputers.CountsThere] = [:]) throws {
        let signed = LockedValue<[Data]>([]), duringCheck = duringCheck
        (self.clock, self.signed) = (clock, signed)
        self.birch = try birch ?? UpdatableComputer(UpdatableComputer.birch, clock: clock)
        self.oak = try oak ?? UpdatableComputer(UpdatableComputer.oak, clock: clock)
        willow = try UpdatableComputer(UpdatableComputer.willow, clock: clock)
        peers = onlyBirch ? [self.birch] : [self.birch, self.oak] + (hasWillow ? [willow] : [])
        driver = try ComputerVersions(
            accountID: "one", account: RevocableLease(), disk: ComputerReadings(folder: folder.appendingPathComponent("answers")),
            rounds: UpdateRoundStore(folder: folder.appendingPathComponent("rounds")), languages: languages, clock: clock.sending,
            hands: .init(me: { UpdatableComputer.phone }, pairing: { "pairing-\($0)" }, countsThere: { counts[$0] ?? .yes }, wantStandings: { _ in },
                         sign: { statement, _ in
                             signed.withLock { $0.append(statement) }
                             await duringCheck.withLock { $0 }?()
                             return signs
                         }),
            active: true, followApp: false)
    }

    func connect(off: Set<String> = []) {
        know()
        report(off: off)
    }

    func know(without gone: String? = nil) {
        driver.know(peers.filter { $0.key != gone }.map { one in
            .init(key: one.key, name: one.name, client: one, isLive: { true })
        })
    }

    /// A file stands where the folder would be made.
    func blockStorage(_ folder: URL) throws {
        try freeStorage(folder)
        try Data().write(to: folder.appendingPathComponent("rounds"))
    }

    func freeStorage(_ folder: URL) throws {
        let place = folder.appendingPathComponent("rounds")
        if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
    }

    func report(off: Set<String> = []) {
        driver.report(peers.map {
            .init(key: $0.key, name: $0.name, state: off.contains($0.key) ? .notAnswering(lastAnswered: nil) : .answering, agentCount: 0)
        })
    }

    /// For a failed test: how far each computer is, and what comes next.
    var standing: String {
        guard let stand = driver.round?.stand else { return "no round" }
        let next = switch stand.next {
        case .start: "start"
        case .wait: "wait"
        case .askToGoOn: "ask to go on"
        case .askAgain: "ask again"
        case .done: "done"
        case .over: "over"
        case .other: "other"
        }
        return "\(stand.lines.map { "\($0.state)" }), \(next)"
    }

    /// What was stored stays, and nothing is asked or sent any more.
    func appEnds() {
        driver.setActive(false)
        driver.round?.stop()
    }

    /// The app is opened once more, with the same computers and what was stored.
    func openedAgain(_ folder: URL, off: Set<String> = [], counts: [String: AllComputers.CountsThere] = [:]) throws -> Self {
        let next = try Self(folder, clock: clock, birch: birch, oak: oak, counts: counts)
        next.connect(off: off)
        return next
    }

    /// The page "Updates" and its sheet are open, and both computers have answered.
    func opened() async throws -> UpdateRound {
        connect()
        driver.appear(UUID(), updates: true)
        try #require(await turns { driver.pages?.updates.updateButton != nil && driver.computers.allSatisfy(driver.isCurrent) })
        let round = try #require(driver.round)
        round.open()
        return round
    }

    /// The clock only goes on once what is under way has had real time to finish, because storing and signing don't wait for it.
    func turn(_ milliseconds: Int64) async {
        await WatchTestSupport.settle()
        try? await Task.sleep(for: .milliseconds(2))
        await WatchTestSupport.settle()
        clock.turn(by: milliseconds)
        await WatchTestSupport.settle()
    }

    /// Lets time go by until it's so.
    func turns(by step: Int64 = 1_000, _ condition: () async -> Bool) async -> Bool {
        for _ in 0 ..< 400 {
            if await condition() { return true }
            await turn(step)
        }
        return await condition()
    }
}

/// A computer that keeps a confirmation, updates itself when it's told to, and says so in its answers as the CortexKit service does.
actor UpdatableComputer: ComputerVersionsConnection {
    static let phone = "75877bb41d393b5fb8455ce60ecd8dda"
    static let birch = String(repeating: "0b", count: 32), oak = String(repeating: "0a", count: 32), willow = String(repeating: "0e", count: 32)

    nonisolated let key: String
    nonisolated var name: String { [Self.birch: "Birch", Self.oak: "Oak server"][key] ?? "Willow" }
    private let clock: TurnedClock
    private var words: [String: Any]
    private(set) var plan: String
    private(set) var steps: [ComputerUpdateStep] = []
    private var kept: (plan: String, issuedAt: Int64)?
    /// The confirmation that its update has used up.
    private var begunWith: (plan: String, issuedAt: Int64)?
    private var run: [String: Any]?
    private var refusal: String?
    private var losesAnswer = false
    private var isSilent = false
    private var losesConfirmations = false
    private var lostStarts = 0
    private var hidesUpdate = false
    private var isBegunThere = false
    private var nextList: String?
    private var confirmationRefusal: String?
    private var main: String?
    private var ahead: Int64 = 0
    private let session = LockedValue<UInt64>(1)
    private var watchers: [AsyncStream<Void>.Continuation] = []

    init(_ key: String, clock: TurnedClock) throws {
        self.key = key
        self.clock = clock
        let sample = try JSONSerialization.jsonObject(with: ComputerVersionSamples.read(key == Self.birch ? "birch" : "oak-server")) as? [String: Any]
        words = try #require(sample?["computer"] as? [String: Any])
        plan = String(repeating: [Self.birch: "b1", Self.oak: "a2"][key] ?? "e3", count: 32)
    }

    var starts: Int { steps.count { if case .start = $0 { true } else { false } } }
    var confirmations: [ComputerUpdateStep] { steps.filter { if case .accept = $0 { true } else { false } } }

    func offer(_ plan: String) { self.plan = String(repeating: plan, count: 32) }
    func say(main: String) { self.main = main }
    func setClock(ahead: Int64) { self.ahead = ahead }
    /// Nobody has allowed this phone there yet, and it asks that on its own screen once a confirmation arrives.
    func asksFirst() {
        words["cortexkit"] = ["version": "0.25.84"]
        // Its Connected Devices has to pass that answer on.
        var parts = words["parts"] as? [[String: Any]] ?? []
        guard let passesOn = parts.firstIndex(where: { $0["module_id"] as? String == "callosum" }) else {
            Issue.record("The recorded computer has no Connected Devices"); return
        }
        parts[passesOn]["version"] = "0.1.26"
        words["parts"] = parts
        confirmationRefusal = "approver_waiting"
    }
    func mainComputer() -> String? { main }
    func refuseStarts(with code: String) { refusal = code }
    /// From the start on it says nothing, until `speak`.
    func goSilentWithTheStart() { losesAnswer = true }
    func goSilent() { isSilent = true }
    func speak() { isSilent = false }
    /// The connection is another one from now on.
    func reconnect() {
        session.withLock { $0 += 1 }
        for watcher in watchers { watcher.yield() }
    }
    /// It answers, and its next start isn't followed by silence any more.
    func speakAgain() { (isSilent, losesAnswer) = (false, false) }
    /// It has taken the start, and its answers don't show that for a moment: they still have the confirmation.
    func hideItsUpdate(_ hides: Bool) { hidesUpdate = hides }
    /// So many starts don't even reach it.
    func loseStarts(_ count: Int) { lostStarts = count }
    /// Somebody else updates it as soon as it has the confirmation, and it says nothing for a while.
    func beginThere() { isBegunThere = true }
    /// Somebody else updates it now.
    func updateThere() {
        kept = nil
        // The service doesn't say the plan of an update that runs or has ended, only who confirmed it and when.
        run = ["can_stop": false, "run_id": "other", "state": "running", "plan_digest": NSNull(), "started_at_ms": now, "by": "another device",
               "issued_at_ms": String(now), "progress": ["phase": "download", "done": 1, "of": 4]]
    }
    /// It still shows an old list. Its next update finds this one and ends before it has changed anything.
    func findsAnotherList(_ plan: String) { nextList = String(repeating: plan, count: 32) }
    func refuseConfirmations(with code: String?) { confirmationRefusal = code }
    /// They don't even reach it.
    func loseConfirmations(_ loses: Bool) { losesConfirmations = loses }

    func finish() {
        run?["state"] = "succeeded"
        run?["result"] = "updated"
        run?["finished_at_ms"] = now
        run?["worse"] = [String]()
    }

    private var now: Int64 { clock.sending.now().real + ahead }

    func sendComputerUpdate(_ step: ComputerUpdateStep, session: UInt64, whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerUpdateReply {
        guard whileCurrent() else { return .noAnswer }
        steps.append(step)
        switch step {
        case let .accept(plan, statement, _):
            if losesConfirmations { return .noAnswer }
            if let confirmationRefusal { return .refused(code: confirmationRefusal) }
            guard plan == self.plan else { return .refused(code: "plan_stale") }
            guard let bytes = WanMaterial.dataFromBase64URL(statement), let signed = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let issuedAt = (signed["issued_at_ms"] as? String).flatMap({ Int64($0) }) else { return .refused(code: "bad_approval") }
            kept = (plan, issuedAt)
            return .done
        case .start(let plan):
            if lostStarts > 0 {
                lostStarts -= 1
                return .noAnswer
            }
            if isBegunThere {
                isBegunThere = false
                isSilent = true
                updateThere()
                return .refused(code: "update_running")
            }
            if let refusal { return .refused(code: refusal) }
            guard let kept, kept.plan == plan else { return run == nil ? .refused(code: "not_accepted") : .done }
            isSilent = losesAnswer
            run = ["can_stop": false, "run_id": "run-\(key)", "state": "running", "plan_digest": NSNull(), "started_at_ms": now,
                   "by": Self.phone, "issued_at_ms": String(kept.issuedAt), "progress": ["phase": "download", "done": 1, "of": 4]]
            (self.kept, begunWith) = (nil, kept)
            if let nextList {
                run?.merge(["state": "failed", "result": "nothing_changed", "finished_at_ms": now, "progress": NSNull(),
                            "error": ["code": "plan_stale", "message": "The updates have changed."]]) { $1 }
                (self.plan, self.nextList) = (nextList, nil)
            }
            return losesAnswer ? .noAnswer : .done
        }
    }

    func readComputerVersion(_ request: ComputerVersionRequest, session: UInt64, whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerVersionReply {
        if isSilent { return .noAnswer }
        words["read_at_ms"] = now
        var updates = words["updates"] as? [String: Any] ?? [:], report = updates["report"] as? [String: Any] ?? [:]
        let run = hidesUpdate ? nil : run, kept = hidesUpdate ? begunWith ?? kept : kept
        let isRunning = run?["state"] as? String == "running", isDone = run != nil && !isRunning && run?["error"] == nil
        report["plan_digest"] = isDone ? NSNull() : plan
        if isDone { report["updates"] = [Any]() }
        updates["report"] = report
        updates["apply"] = run ?? NSNull()
        words["updates"] = updates
        var word: [String: Any] = isRunning ? ["possible": false, "code": "update_running", "sentence": "An update is running already."]
            : isDone ? ["possible": false, "code": "nothing_to_update", "sentence": "Everything is up to date."] : ["possible": true]
        if let kept {
            word["approvals"] = [["plan_digest": kept.plan, "good_until_ms": kept.issuedAt + 7_200_000, "issued_at_ms": String(kept.issuedAt), "by": Self.phone]]
        }
        words["update_from_here"] = word
        guard let bytes = try? JSONSerialization.data(withJSONObject: ["computer": words]) else { return .noAnswer }
        return .answer(bytes)
    }

    nonisolated func presenceSessionSerial() -> UInt64? { session.withLock { $0 } }

    func computerVersionOffers() -> ComputerVersionOffers? {
        .init(session: session.withLock { $0 }, hasOtherOperation: true, hasReadFeature: true, read: true, notes: true, updates: .offered)
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        watchers.append(continuation)
        continuation.yield()
        return stream
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
}
