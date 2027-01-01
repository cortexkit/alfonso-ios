import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct MailDriverTests {
    @Test func aLostCommitAsksForItsResultAndIsNeverSentAgain() async throws {
        let rig = try MailTestRig(commit: .lost)
        defer { rig.mails.stop() }
        let rule = try await rig.edit()
        let commit = try #require(rule.main)
        rig.driver.send(.pressed(button: commit.number))
        try await rig.checkLostResult()
        #expect(rig.hands.ends[FedOperation.mailCommit.rawValue] == [.mayHaveArrived])
        rig.driver.send(.pressed(button: commit.number))
        // The clock stands still here, so an answer that the new connection cuts off would never be asked for again.
        try #require(await WatchTestSupport.eventually { rig.driver.list != nil })
        await rig.peer.install(2)
        try #require(await WatchTestSupport.eventually { rig.driver.list?.assign.works == true })
        #expect(await rig.peer.attempts == [1])
        #expect(await rig.peer.commits == [1])
    }

    @Test func aCommitProvenUnsentNeverChecksForAResult() async throws {
        let rig = try MailTestRig(commit: .held)
        defer { rig.mails.stop() }
        let rule = try await rig.edit()
        rig.driver.send(.pressed(button: try #require(rule.main).number))
        try #require(await WatchTestSupport.eventually { await rig.peer.attempts == [1] })
        await rig.peer.install(nil, publish: false)
        rig.driver.know([.init(key: MailSamples.key, client: rig.peer, offers: nil, isLive: { false },
                              page: .init(key: MailSamples.machine, name: "Birch", answers: false, parts: MailSamples.parts, signsIn: true))])
        await rig.peer.releaseCommit(as: .done)
        try #require(await WatchTestSupport.eventually { !rig.driver.turn.isChanging })
        #expect(rig.hands.ends[FedOperation.mailCommit.rawValue] == [.notSent])
        #expect(await rig.peer.commits.isEmpty)
        #expect(await rig.peer.resultReads == 0)
    }

    @Test func aCommitCannotLeaveOnANewerConnectionThanItsReview() async throws {
        let rig = try MailTestRig(commit: .held)
        defer { rig.mails.stop() }
        let rule = try await rig.edit()
        rig.driver.send(.pressed(button: try #require(rule.main).number))
        try #require(await WatchTestSupport.eventually { await rig.peer.attempts == [1] })
        await rig.peer.install(2, publish: false)
        rig.driver.know([.init(key: MailSamples.key, client: rig.peer, offers: .init(session: 2, parts: MailSamples.parts), isLive: { true },
                              page: .init(key: MailSamples.machine, name: "Birch", answers: true, parts: MailSamples.parts, signsIn: true))])
        await rig.peer.releaseCommit(as: .done)
        try #require(await WatchTestSupport.eventually { !rig.driver.turn.isChanging })
        #expect(await rig.peer.commits.isEmpty)
        #expect(await rig.peer.attempts == [1])
        #expect(rig.hands.ends[FedOperation.mailCommit.rawValue] == [.notSent])
    }

    @Test func twoVisitsShareOneDriverThatOutlivesThemUntilTheChangeIsSettled() async throws {
        let rig = try MailTestRig(commit: .held)
        defer { rig.mails.stop() }
        let second = UUID()
        #expect(rig.mails.visit(MailSamples.fonso, token: second) === rig.driver)
        let rule = try await rig.edit()
        rig.driver.send(.pressed(button: try #require(rule.main).number))
        try #require(await WatchTestSupport.eventually { await rig.peer.attempts == [1] })
        rig.driver.close()
        rig.mails.leave(MailSamples.fonso.id, token: second)
        rig.mails.leave(MailSamples.fonso.id, token: rig.visit)
        #expect(rig.driver.available)
        #expect(rig.hands.readsOfKept == 1)
        await rig.peer.releaseCommit(as: .lost)
        try await rig.checkLostResult()
        let again = UUID()
        let visit = try #require(rig.mails.visit(MailSamples.fonso, token: again))
        rig.mails.leave(MailSamples.fonso.id, token: again)
        #expect(!visit.available || visit.turn.isChanging)
    }

    @Test func leavingTheAccountVetoesAWaitingCommitAndClearsEveryList() async throws {
        let rig = try MailTestRig(commit: .held)
        let rule = try await rig.edit()
        rig.driver.send(.pressed(button: try #require(rule.main).number))
        try #require(await WatchTestSupport.eventually { await rig.peer.attempts == [1] })
        rig.mails.stop()
        #expect(!rig.driver.available)
        #expect(rig.mails.visit(MailSamples.fonso, token: UUID()) == nil)
        await rig.peer.releaseCommit(as: .done)
        try #require(await WatchTestSupport.eventually { rig.hands.ends[FedOperation.mailCommit.rawValue] == [.notSent] })
        #expect(await rig.peer.commits.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.hands.folder.path))
    }

    @Test func neitherOfTwoComputersWithOneMachineIDIsUsed() throws {
        let first = try RecordedMailPeer()
        let second = try RecordedMailPeer()
        let peers: [Mails.Peer] = [
            .init(key: "first", machine: MailSamples.machine, name: "Birch", signsIn: true, client: first, isLive: { true }),
            .init(key: "second", machine: MailSamples.machine, name: "Oak", signsIn: true, client: second, isLive: { true }),
            .init(key: "unknown", machine: nil, name: "Pine", signsIn: true, client: nil, isLive: { false }),
        ]
        #expect(Mails.uniqueMachines(peers).isEmpty)
    }

    @Test func setupIsHiddenBeforeACatalogOffersMailAndTheOfferRemainsKnownOffline() async throws {
        let hands = MailTestHands()
        let mails = Mails(hands: hands)
        defer { mails.stop() }
        let driver = try #require(mails.visit(MailSamples.fonso, token: UUID()))
        #expect(!driver.turn.row.isShown)
        let peer = try RecordedMailPeer()
        mails.know([.init(key: MailSamples.key, machine: MailSamples.machine, name: "Birch", signsIn: true, client: peer, isLive: { true })])
        try #require(await WatchTestSupport.eventually { driver.turn.row.isShown })
        await peer.install(nil)
        driver.open()
        #expect(driver.turn.row.isShown)
    }

    @Test func mailKeepsWatchingOnlyForTheLifeOfTheVisit() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        _ = try await rig.open()
        try #require(await WatchTestSupport.eventually { await rig.peer.watchOpens > 0 })
        let watches = await rig.peer.openedWatches
        rig.driver.close()
        rig.mails.leave(MailSamples.fonso.id, token: rig.visit)
        try #require(await WatchTestSupport.eventually { watches.allSatisfy(\.cancelCalled) })
        #expect(!rig.driver.available)
    }

    @Test func theRulesGetAChangedApprovalStandingWithoutReopeningThePage() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        _ = try await rig.edit()
        let reads = rig.hands.standingReads
        #expect(rig.driver.rule?.main?.checks == true)
        rig.hands.approvalStanding = .waits
        try #require(await WatchTestSupport.eventually { rig.hands.standingReads > reads })
        try #require(await WatchTestSupport.eventually { rig.driver.rule?.main == nil })
        rig.hands.approvalStanding = .counts
        try #require(await WatchTestSupport.eventually { rig.driver.rule?.main?.works == true })
    }

    @Test func oneKeptListDoesNotDeleteAnotherAndOnlyTheCompleteFleetPrunesIt() async throws {
        let hands = MailTestHands()
        defer { hands.clear() }
        let first = MailSamples.fonso.id, second = "agent_1123456789abcdef"
        let one = try MailSamples.taped(#""log_position":"0","assignments":[],"agent_id""#, #""sync_state":"current""#)
        let two = try MailSamples.taped(#""normalized_address":"billing@example.com""#)
        let firstText = String(decoding: one, as: UTF8.self), secondText = String(decoding: two, as: UTF8.self)
        hands.keep(firstText, for: first)
        hands.keep(secondText, for: second)
        #expect(await hands.kept(for: first) == firstText)
        #expect(await hands.kept(for: second) == secondText)
        hands.retain(only: [second])
        hands.keep(firstText, for: first)
        #expect(await hands.kept(for: first) == nil)
        #expect(await hands.kept(for: second) == secondText)
        hands.clear()
        #expect(await hands.kept(for: second) == nil)
    }

    /// The next account must not read what the one before has left.
    @Test func listsThatCouldNotBeDeletedAreNotRead() async throws {
        let folder = AppStores.current.places.caches.appending(path: "mail-lists-\(UUID().uuidString)")
        let lists = MailLists(folder: folder), files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        lists.keep("before", for: "ag-1")
        #expect(await lists.text(for: "ag-1") == "before")
        // Nothing can be deleted from a folder that is write-protected.
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        lists.clear()
        try #require(files.fileExists(atPath: folder.path))
        #expect(await lists.text(for: "ag-1") == nil)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(await lists.text(for: "ag-1") == nil)
        lists.keep("after", for: "ag-1")
        #expect(await lists.text(for: "ag-1") == "after")
    }

    /// With `.init(…)` right in an `#expect`, the test library takes any answer of a method with an optional parameter for true.
    private static func question(of change: CheckedChanges.Change) -> OperatorPresenceRequest.Kind {
        .init(module: change.module, code: "ask_mail_assign")
    }

    @Test func theCheckedWriteGateMayBeAskedTwiceButRegistersOnlyOnce() {
        let checks = CheckedChanges()
        let mark = CheckedChanges.Change(computer: MailSamples.key, session: 1, module: "entorhinal", codes: MailWire.questions)
        let gate = CheckedDispatch(mark, changes: checks)
        #expect(gate.allows(true))
        #expect(gate.allows(true))
        #expect(checks.take(computer: mark.computer, session: mark.session, kind: Self.question(of: mark)))
        #expect(!checks.take(computer: mark.computer, session: mark.session, kind: Self.question(of: mark)))
        gate.end()
    }

    @Test func aRefusedWriteDoesNotArmThePresenceSheet() {
        let checks = CheckedChanges()
        let mark = CheckedChanges.Change(computer: MailSamples.key, session: 1, module: "entorhinal", codes: MailWire.questions)
        for checkedBeforeVeto in [false, true] {
            let gate = CheckedDispatch(mark, changes: checks)
            if checkedBeforeVeto { #expect(gate.allows(true)) }
            #expect(!gate.allows(false))
            #expect(!checks.take(computer: mark.computer, session: mark.session, kind: Self.question(of: mark)))
            gate.end(isKnown: false)
        }
        _ = checks.begin(mark)
        #expect(checks.take(computer: mark.computer, session: mark.session, kind: Self.question(of: mark)), "none of them left")
    }
}
