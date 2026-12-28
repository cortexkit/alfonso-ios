import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FolderApprovalSettlementTests {
    @Test(arguments: ["reply", "refused", "notSent", "indeterminate", "unknown"])
    func secondVisitChecksEverySettledMutationOutcomeWithoutResending(_ outcome: String) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.workspace())
        let client = fixture.client
        let first = try fixture.visit()
        await first.refresh()
        await client.setWrite(Self.lost, withoutFrame: outcome == "notSent")
        await client.setLookup(.failure(FedSettledOutcomeError.timedOut))
        await first.approve(try FolderApprovalScenario.pick(first))
        #expect(first.pending.first?.phase == .unresolved)
        first.close()

        let second = try fixture.visit()
        await second.refresh()
        let status = try #require(second.pending.first)
        #expect(status.path.value == FolderApprovalScenario.Inventory.workspaceRoot)
        #expect(status.kind == .workspace)
        #expect(second.choice(for: try #require(second.rows.first)) == nil)
        switch outcome {
        case "reply": await client.setLookup(.success(Self.workspaceReceipt))
        case "refused": await client.setLookup(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        case "notSent": await client.setLookup(.failure(FedFailure.mutationNotSent(code: "not_sent")))
        case "indeterminate": await client.setLookup(.failure(FedFailure.indeterminateMutation))
        default: await client.setLookup(.failure(FedSettledOutcomeError.timedOut))
        }
        await client.hold(.lookup(2))
        let check = Task { await second.checkStatus(status) }
        await client.waitFor(.lookup(2))
        #expect(second.pending.first?.phase == .checking)
        await second.checkStatus(status)
        await client.release(.lookup(2))
        await check.value
        let lookups = await client.lookups
        #expect(lookups == Array(repeating: .init(effect: "effect", method: "approve_workspace_root_confirmed",
                                                timeout: SettledMutation.lookupTimeout), count: 2))
        #expect(await client.entered == ["approve_workspace_root_confirmed"])
        #expect(await client.frames.count == (outcome == "notSent" ? 0 : 1))
        if outcome != "notSent" {
            #expect(await client.frames.first?.params == ["workspaceId": Data("wk-one".utf8),
                                                          "expected_file_id": Data("file-1".utf8),
                                                          "expected_root": Data("/fixture/workspace".utf8)])
        }
        let row = try #require(second.rows.first)
        #expect(!row.showsApproved)
        switch outcome {
        case "refused", "notSent":
            #expect(second.pending.isEmpty)
            #expect(second.notice == (outcome == "refused" ? .refused(FolderApprovalRefusal.declined) : .notSent))
            #expect(second.choice(for: row) != nil)
        default:
            #expect(second.pending.first?.phase == .unresolved)
            #expect(second.notice == nil)
            #expect(second.choice(for: row) == nil)
        }
    }

    @Test(arguments: ["wrongReceipt", "validReceipt", "noEffect", "malformedReply", "unreadableInventory"])
    func ambiguousRepliesNeverEnableResendWhileEvidenceIsIncompleteOrUnapproved(_ outcome: String) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let client = fixture.client
        let model = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await model.refresh()
        let choice = try FolderApprovalScenario.pick(model)
        switch outcome {
        case "wrongReceipt": await client.setWrite(.success(.init(body: Self.projectReceipt(epoch: FolderApprovalScenario.newEpoch), effect: "effect")))
        case "validReceipt": await client.setWrite(.success(.init(body: Self.projectReceipt(), effect: "effect")))
        case "malformedReply":
            await client.setWrite(.failure(ManagementTrackedCallError(effect: nil, underlying:
                ManagementCallError(message: "private", code: "invalid_params", malformedReply: true))))
        default: break
        }
        if outcome == "unreadableInventory" {
            await client.hold(.reply(1))
            let tap = Task { await model.approve(choice) }
            await client.waitFor(.reply(1))
            await client.setInventory(nil)
            await client.release(.reply(1))
            await tap.value
            #expect(model.state == .unreadable)
        } else {
            await model.approve(choice)
        }
        #expect(model.pending.first?.phase == .unresolved)
        #expect(model.notice == nil)
        await model.approve(choice)
        let status = try #require(model.pending.first)
        await model.checkStatus(status)
        #expect(model.pending.first?.id == status.id)
        #expect(model.pending.first?.phase == .unresolved)
        #expect(await client.entered == ["approve_root_confirmed"])
        #expect(await client.frames.count == 1)
        #expect(await client.lookups.isEmpty)
    }

    @Test(arguments: ["incomplete", "approved", "absent", "changed", "replacement"])
    func onlyAnAttemptReadOfCompleteCurrentInventorySettlesIt(_ evidence: String) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let origin = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await origin.refresh()
        await origin.approve(try FolderApprovalScenario.pick(origin))
        origin.close()
        let replacement = try FolderApprovalDispatchClient(inventory: FolderApprovalScenario.project(state: "approved"))
        let current: FolderApprovalDispatchClient
        switch evidence {
        case "replacement":
            fixture.replace(with: replacement)
            current = replacement
        default: current = fixture.client
        }
        switch evidence {
        case "incomplete":
            await current.setInventory(try FolderApprovalScenario.Inventory.data(projects: [
                FolderApprovalScenario.Inventory.project(id: "different", roots: ["/fixture/other"]), 42,
            ]))
        case "approved": await current.setInventory(try FolderApprovalScenario.project(state: "approved"))
        case "absent": await current.setInventory(try FolderApprovalScenario.Inventory.data())
        case "changed": await current.setInventory(try FolderApprovalScenario.project(epoch: FolderApprovalScenario.newEpoch))
        default: break
        }
        let otherProject = try fixture.visit(scope: .project(fonsoID: Data("fonso".utf8), projectID: Data("different".utf8)))
        await otherProject.refresh()
        #expect(otherProject.pending.isEmpty)
        let second = try fixture.visit()
        await second.refresh()
        let status = try #require(second.pending.first)
        #expect(status.phase == .unresolved)
        #expect(status.path.value == FolderApprovalScenario.root)
        await second.checkStatus(status)
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.count == 1)
        #expect(await replacement.entered.isEmpty)
        #expect(await replacement.lookups.isEmpty)
        switch evidence {
        case "incomplete":
            #expect(second.pending.first == status)
            #expect(second.rows.count == 1)
            #expect(second.rows.first?.displayPath == "/fixture/other")
            #expect(second.notice == nil)
        case "absent", "changed":
            #expect(second.pending.isEmpty)
            #expect(second.notice == .changed)
            if evidence == "changed" { #expect(second.choice(for: try #require(second.rows.first)) != nil) }
        default:
            let row = try #require(second.rows.first)
            #expect(second.action(for: row) == .approved)
            #expect(second.pending.isEmpty)
            #expect(second.notice == nil)
        }
    }

    @Test(arguments: ["duplicateRoot", "unknownState", "unsafeRoot", "duplicateOwner"])
    func anUnverifiedReplacementCannotProveTheAttemptObsolete(_ evidence: String) async throws {
        let project = evidence == "duplicateOwner"
        let fixture = try FolderApprovalScenario(project ? FolderApprovalScenario.project() : FolderApprovalScenario.workspace())
        let origin = try fixture.visit()
        await origin.refresh()
        await origin.approve(try FolderApprovalScenario.pick(origin))
        origin.close()

        let moved = "/fixture/moved"
        let inventory: Data
        switch evidence {
        case "duplicateRoot": inventory = try FolderApprovalScenario.Inventory.data(workspaces: [
            FolderApprovalScenario.Inventory.workspace(root: moved),
            FolderApprovalScenario.Inventory.workspace(id: "wk-two", root: moved),
        ])
        case "unknownState": inventory = try FolderApprovalScenario.Inventory.data(workspaces: [
            FolderApprovalScenario.Inventory.workspace(id: "wk-two", state: "unknown"),
        ])
        case "unsafeRoot": inventory = try FolderApprovalScenario.Inventory.data(workspaces: [
            FolderApprovalScenario.Inventory.workspace(root: "/fixture/unsafe\u{202e}"),
        ])
        default: inventory = try FolderApprovalScenario.Inventory.data(projects: [
            FolderApprovalScenario.Inventory.project(id: "duplicate"),
            FolderApprovalScenario.Inventory.project(id: "duplicate", roots: [moved]),
        ])
        }
        await fixture.client.setInventory(inventory)
        let second = try fixture.visit()
        await second.refresh()
        let pending = try #require(second.pending.first)
        await second.checkStatus(pending)
        #expect(second.pending.first == pending)
        #expect(second.notice == nil)
        #expect(await fixture.client.frames.count == 1)
    }

    @Test func aReadDuringTheTrackedCallCanNeitherEraseTheLockNorRepaintANewerVisit() async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let client = fixture.client
        let origin = try fixture.visit()
        let second = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await origin.refresh()
        let choice = try FolderApprovalScenario.pick(origin)
        await client.hold(.reply(1))
        let tap = Task { await origin.approve(choice) }
        await client.waitFor(.reply(1))
        await client.setInventory(try FolderApprovalScenario.project(state: "approved"))
        let oldIndex = await client.nextRead
        await client.hold(.read(oldIndex))
        let oldRead = Task { await second.refresh() }
        await client.waitFor(.read(oldIndex))
        #expect(second.pending.first?.phase == .waiting)

        await client.setInventory(try FolderApprovalScenario.project())
        await client.release(.reply(1))
        await tap.value
        #expect(second.pending.first?.phase == .unresolved)
        await second.refresh()
        await client.release(.read(oldIndex))
        await oldRead.value
        #expect(await Self.eventually { second.state == .loaded })
        let row = try #require(second.rows.first)
        #expect(row.status == .unapproved)
        #expect(second.choice(for: row) == nil)
        #expect(second.pending.first?.phase == .unresolved)
        #expect(await client.frames.count == 1)
    }

    @Test(arguments: [false, true])
    func refusalRefreshesAnotherLoadedVisitOrSupersedesItsHeldInitialRead(_ holdInitialRead: Bool) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let client = fixture.client
        let origin = try fixture.visit()
        let second = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await origin.refresh()
        let readIndex = await client.nextRead
        if holdInitialRead { await client.hold(.read(readIndex)) }
        let otherRead = Task { await second.refresh() }
        await client.waitFor(.read(readIndex))
        let staleChoice: FolderApprovalModel.Choice?
        if holdInitialRead {
            staleChoice = nil
        } else {
            await otherRead.value
            staleChoice = try FolderApprovalScenario.pick(second)
        }
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await origin.approve(try FolderApprovalScenario.pick(origin))
        #expect(origin.notice == .refused(FolderApprovalRefusal.declined))
        #expect(await Self.eventually {
            second.state == .loaded && second.rows.contains { second.choice(for: $0) != nil }
        })
        if holdInitialRead { await client.release(.read(readIndex)) }
        await otherRead.value
        #expect(second.state == .loaded)
        #expect(second.pending.isEmpty)
        #expect(second.notice == nil)
        #expect(second.choice(for: try #require(second.rows.first)) != nil)
        if let staleChoice { await second.approve(staleChoice) }
        #expect(await client.entered == ["approve_root_confirmed"])
        #expect(await client.readCount == 5)
    }

    @Test func overlappingRecoveriesDoNotPublishAnOlderReadOrStrandEitherVisit() async throws {
        let firstRoot = FolderApprovalScenario.root
        let otherRoot = "/fixture/other"
        func inventory(otherState: String) throws -> Data {
            let wire = FolderApprovalScenario.Inventory.project(roots: [firstRoot, otherRoot], records: [
                FolderApprovalScenario.Inventory.record(root: firstRoot),
                FolderApprovalScenario.Inventory.record(root: otherRoot, state: otherState),
            ])
            return try FolderApprovalScenario.Inventory.data(projects: [wire])
        }
        let fixture = try FolderApprovalScenario(inventory(otherState: "unapproved"))
        let client = fixture.client
        let a = try fixture.visit()
        let b = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await a.refresh()
        await client.hold(.reply(1))
        await client.hold(.reply(2))
        let aChoice = try FolderApprovalScenario.pick(a)
        let aTap = Task { await a.approve(aChoice) }
        await client.waitFor(.reply(1))
        await b.refresh()
        let bRow = try #require(b.rows.first { $0.displayPath == otherRoot })
        let bChoice = try #require(b.choice(for: bRow))
        let bTap = Task { await b.approve(bChoice) }
        await client.waitFor(.reply(2))
        let oldRecovery = await client.nextRead
        await client.hold(.read(oldRecovery))
        await client.release(.reply(1))
        await client.waitFor(.read(oldRecovery))
        await client.setInventory(try inventory(otherState: "approved"))
        await client.release(.reply(2))
        await bTap.value
        await client.release(.read(oldRecovery))
        await aTap.value
        for visit in [a, b] {
            #expect(await Self.eventually {
                visit.state == .loaded && visit.rows.contains { $0.displayPath == otherRoot && visit.action(for: $0) == .approved }
            })
            #expect(visit.pending.count == 1)
            #expect(visit.pending.first?.path.value == firstRoot)
            #expect(visit.pending.first?.phase == .unresolved)
        }
        #expect(await client.frames.count == 2)
    }

    @Test func aReplacementNeverLooksUpTheOldEffectAndLateOldRefusalCannotClearIt() async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let client = fixture.client
        let origin = try fixture.visit()
        await origin.refresh()
        let choice = try FolderApprovalScenario.pick(origin)
        await client.setWrite(Self.lost)
        await client.setLookup(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.lookup(1))
        let tap = Task { await origin.approve(choice) }
        await client.waitFor(.lookup(1))
        let replacement = try FolderApprovalDispatchClient(inventory: FolderApprovalScenario.project())
        fixture.replace(with: replacement)
        let visit = try fixture.visit()
        #expect(visit.pending.first?.phase == .checking)
        await client.release(.lookup(1))
        await tap.value
        await visit.refresh()
        let unresolved = try #require(visit.pending.first)
        #expect(unresolved.phase == .unresolved)
        #expect(origin.notice == nil)
        await replacement.setInventory(try FolderApprovalScenario.project(state: "approved"))
        await visit.checkStatus(unresolved)
        #expect(visit.pending.isEmpty)
        #expect(visit.notice == nil)
        #expect(visit.action(for: try #require(visit.rows.first)) == .approved)
        #expect(await replacement.frames.isEmpty)
        #expect(await replacement.lookups.isEmpty)
        #expect(await client.lookups.count == 1)
    }

    @Test(arguments: ["operator_approval_stale", "operator_declined", "operator_presence_unavailable",
                      "operator_confirmation_busy", "write_not_permitted", "invalid_params", "undispatched"])
    func definiteRefusalAndTrueUndispatchedRequireAFreshVoluntaryTap(_ code: String) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let client = fixture.client
        let visit = try fixture.visit()
        await visit.refresh()
        let choice = try FolderApprovalScenario.pick(visit)
        let error = ManagementCallError(message: "raw private text", code: code)
        let undispatched = code == "undispatched"
        await client.setWrite(.failure(ManagementTrackedCallError(effect: nil,
            underlying: undispatched ? UndispatchedCallError(error) : error)), withoutFrame: undispatched)
        await visit.approve(choice)
        let message = switch code {
        case "operator_approval_stale": "The folder changed. Check it again."
        case "operator_declined": "The folder approval was declined or expired."
        case "operator_presence_unavailable", "operator_confirmation_busy": "Confirmation isn’t available right now."
        case "undispatched": "The request didn’t reach the computer."
        case "invalid_params": FolderApprovalRefusal.outdated
        default: "The computer refused the folder approval."
        }
        #expect(visit.notice?.message == message)
        #expect(visit.pending.isEmpty)
        #expect(await client.readCount == 3)
        #expect(await client.lookups.isEmpty)
        await visit.approve(choice)
        #expect(await client.entered == ["approve_root_confirmed"])
        #expect(await client.frames.count == (undispatched ? 0 : 1))
        #expect(visit.choice(for: try #require(visit.rows.first)) != nil)
    }

    @Test(arguments: [false, true])
    func revokedPairingOrAccountNeverPassesAnAttemptToANewBinding(_ changeAccount: Bool) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let client = fixture.client
        let visit = try fixture.visit()
        await visit.refresh()
        let choice = try FolderApprovalScenario.pick(visit)
        await client.hold(.reply(1))
        let tap = Task { await visit.approve(choice) }
        await client.waitFor(.reply(1))
        fixture.store.setLiveBindings(accountID: changeAccount ? "other" : FolderApprovalScenario.account,
                                      computers: changeAccount ? [fixture.computer] : [])
        fixture.coordinator.pruneRevokedBindings()
        fixture.replace(with: client)
        let newVisit = try fixture.visit()
        await newVisit.refresh()
        await client.release(.reply(1))
        await tap.value
        #expect(newVisit.pending.isEmpty)
        #expect(newVisit.notice == nil)
        #expect(visit.notice == nil)
        #expect(newVisit.choice(for: try #require(newVisit.rows.first)) != nil)
        #expect(await client.frames.count == 1)
    }

    /// Reopening with the first read held and then checking the earlier folder
    /// must not cost the reopened page the offer check of its first load.
    @Test func aStatusCheckDuringTheFirstLoadStillOffersTheReplacement() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let origin = try fixture.visit()
        await origin.refresh()
        await origin.approve(try S.pick(origin))
        #expect(origin.pending.first?.phase == .unresolved)
        origin.close()
        await client.setInventory(try S.project(epoch: S.newEpoch))

        let reopened = try fixture.visit()
        let firstRead = await client.nextRead
        await client.hold(.read(firstRead))
        let load = Task { await reopened.refresh() }
        try await fixture.reach(.read(firstRead))
        let status = try #require(reopened.pending.first)
        await reopened.checkStatus(status)
        #expect(reopened.notice == .changed)
        await client.release(.read(firstRead))
        await load.value
        try await readTestProgress("The reopened page never offered the replacement") {
            reopened.state == .loaded && reopened.rows.first.map { reopened.choice(for: $0) != nil } == true
        }
        #expect(reopened.notice == .changed)
        #expect(reopened.pending.isEmpty)
        #expect(reopened.rows.first?.target
            == .project(projectID: "pj-one", root: S.root, registrationEpoch: S.newEpoch))
        // The page became selectable only when the follow-up refresh published,
        // its last step, so that refresh has finished. Reads: origin load,
        // preflight and recovery; the held first read, the status read, and
        // exactly one follow-up read.
        #expect(await client.readCount == firstRead + 2)
        #expect(await client.entered.count == 1)
        #expect(await client.frames.count == 1)
    }

    private static let lost: Result<ManagementTrackedReply, any Error> = .failure(
        ManagementTrackedCallError(effect: "effect", underlying: FolderApprovalDispatchClient.Failure.synthetic))

    private static let workspaceReceipt = Data("""
        {"workspaceId":"wk-one","root":"/fixture/workspace","noop":false,"generation":1,"approval":{"state":"approved"}}
        """.utf8)

    private static func projectReceipt(epoch: String = FolderApprovalScenario.epoch) -> Data {
        Data("""
            {"canonicalRoot":"/fixture/project","registrationEpoch":"\(epoch)","generation":1,"noop":false}
            """.utf8)
    }

    private static func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

/// A definite result that arrives after the page is left is shown once, on
/// the next visit of the same page, beside the folder it was about.
extension FolderApprovalSettlementTests {
    @Test(arguments: ["approved", "refused", "notSent"], [false, true])
    func aResultSettledAfterLeavingShowsOnceOnlyOnItsOwnPage(_ outcome: String, _ onProject: Bool) async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let scope: FolderApprovalScope = onProject ? S.projectScope : .computer
        let otherScope: FolderApprovalScope = onProject ? .computer : S.projectScope
        let origin = try fixture.visit(scope: scope)
        await origin.refresh()
        let choice = try S.pick(origin)
        let expected: FolderApprovalCoordinator.Outcome
        let gate: FolderApprovalDispatchClient.Point
        switch outcome {
        case "approved":
            await client.setWrite(.success(.init(body: Self.projectReceipt(), effect: "effect")))
            expected = .approved
            gate = .reply(1)
        case "refused":
            await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
            expected = .refused(FolderApprovalRefusal.declined)
            gate = .reply(1)
        default:
            // Leaving revokes the permit, so the final check stops the frame
            // and the transport proves the request was never sent.
            expected = .notSent
            gate = .frame(1)
        }
        await client.hold(gate)
        let tap = Task { await origin.approve(choice) }
        try await fixture.reach(gate)
        origin.close()
        if outcome == "approved" { await client.setInventory(try S.project(state: "approved")) }
        await client.release(gate)
        await tap.value
        #expect(origin.notice == nil)
        #expect(origin.settled.isEmpty)
        let entered = await client.entered
        let frames = await client.frames.count
        #expect(entered == ["approve_root_confirmed"])
        #expect(frames == (outcome == "notSent" ? 0 : 1))

        let elsewhere = try fixture.visit(scope: otherScope)
        await elsewhere.refresh()
        #expect(elsewhere.settled.isEmpty)
        #expect(elsewhere.pending.isEmpty)
        elsewhere.close()

        let reads = await client.readCount
        let back = try fixture.visit(scope: scope)
        await back.refresh()
        let shown = try #require(back.settled.first)
        #expect(back.settled.count == 1)
        #expect(shown.path.value == S.root)
        #expect(shown.kind == .project)
        #expect(shown.target == .project(projectID: "pj-one", root: S.root, registrationEpoch: S.epoch))
        #expect(shown.phase == .settled(expected))
        #expect(back.pending.isEmpty)
        #expect(back.notice == nil)
        #expect(FolderApprovalLayout.Presentation(model: back, rows: back.rows).separate == [shown])
        // Showing the result neither reads status nor sends anything.
        #expect(await client.readCount == reads + 1)
        #expect(await client.entered == entered)
        #expect(await client.frames.count == frames)
        #expect(await client.lookups.isEmpty)
        back.close()
        #expect(back.settled.isEmpty)

        let again = try fixture.visit(scope: scope)
        await again.refresh()
        #expect(again.settled.isEmpty)
        #expect(FolderApprovalLayout.Presentation(model: again, rows: again.rows).separate.isEmpty)
        #expect(await client.entered == entered)
    }

    @Test func anUncertainResultAfterLeavingStaysUnresolvedWithCheckStatus() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let origin = try fixture.visit()
        await origin.refresh()
        let choice = try S.pick(origin)
        await client.setWrite(Self.lost)
        await client.setLookup(.failure(FedSettledOutcomeError.timedOut))
        await client.hold(.reply(1))
        let tap = Task { await origin.approve(choice) }
        try await fixture.reach(.reply(1))
        origin.close()
        await client.release(.reply(1))
        await tap.value

        let back = try fixture.visit()
        await back.refresh()
        #expect(back.settled.isEmpty)
        let status = try #require(back.pending.first)
        #expect(status.phase == .unresolved)
        #expect(FolderApprovalLayout.Presentation(model: back, rows: back.rows).separate.map(\.phase) == [.unresolved])
        #expect(back.choice(for: try #require(back.rows.first)) == nil)
        #expect(await client.frames.count == 1)
        #expect(await client.lookups.count == 1)
    }

    /// A page that lists the attempt when it settles is the one that reports
    /// it, so nothing is kept for a later visit.
    @Test(arguments: ["sameVisit", "computerPage"])
    func aResultSettledWhileAPageListsTheAttemptIsNotKept(_ watcher: String) async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let origin = try fixture.visit(scope: S.projectScope)
        await origin.refresh()
        let choice = try S.pick(origin)
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.reply(1))
        let tap = Task { await origin.approve(choice) }
        try await fixture.reach(.reply(1))
        let computer = try fixture.visit()
        if watcher == "computerPage" {
            await computer.refresh()
            #expect(computer.pending.first?.phase == .waiting)
            origin.close()
        }
        await client.release(.reply(1))
        await tap.value
        if watcher == "sameVisit" {
            #expect(origin.notice == .refused(FolderApprovalRefusal.declined))
            #expect(origin.settled.isEmpty)
        }
        origin.close()
        computer.close()

        let back = try fixture.visit(scope: S.projectScope)
        await back.refresh()
        #expect(back.settled.isEmpty)
        #expect(back.pending.isEmpty)
        #expect(await client.frames.count == 1)
    }

    @Test(arguments: ["absent", "changed"])
    func aKeptResultStaysWithItsPathWhenTheFolderIsGoneOrChanged(_ evidence: String) async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        try await Self.refuseAfterLeaving(fixture)
        await client.setInventory(evidence == "absent" ? try S.Inventory.data() : try S.project(epoch: S.newEpoch))

        let back = try fixture.visit()
        await back.refresh()
        let shown = try #require(back.settled.first)
        #expect(shown.path.value == S.root)
        #expect(shown.target == .project(projectID: "pj-one", root: S.root, registrationEpoch: S.epoch))
        #expect(shown.phase == .settled(.refused(FolderApprovalRefusal.declined)))
        #expect(FolderApprovalLayout.Presentation(model: back, rows: back.rows).separate == [shown])
        if evidence == "absent" {
            #expect(back.rows.isEmpty)
        } else {
            // Only the current row can be approved, and only for the new identity.
            let row = try #require(back.rows.first)
            #expect(row.target == .project(projectID: "pj-one", root: S.root, registrationEpoch: S.newEpoch))
            #expect(back.choice(for: row) != nil)
        }
        #expect(await client.entered.count == 1)
        #expect(await client.frames.count == 1)
    }

    @Test(arguments: ["account", "unpair"])
    func accountChangeOrUnpairingDropsAKeptResult(_ change: String) async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        defer { Task { await fixture.client.releaseAll() } }
        try await Self.refuseAfterLeaving(fixture)
        fixture.store.setLiveBindings(accountID: change == "account" ? "other" : S.account,
                                      computers: change == "account" ? [fixture.computer] : [])
        fixture.coordinator.pruneRevokedBindings()
        fixture.replace(with: fixture.client)

        let back = try fixture.visit()
        await back.refresh()
        #expect(back.settled.isEmpty)
        #expect(back.pending.isEmpty)
        #expect(back.notice == nil)
        #expect(await fixture.client.frames.count == 1)
    }

    /// Taps the first folder on the Computer page, leaves the page while the
    /// request is held, then lets the computer refuse it with no page open.
    private static func refuseAfterLeaving(_ fixture: FolderApprovalScenario) async throws {
        let client = fixture.client
        let origin = try fixture.visit()
        await origin.refresh()
        let choice = try FolderApprovalScenario.pick(origin)
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.reply(1))
        let tap = Task { await origin.approve(choice) }
        try await fixture.reach(.reply(1))
        origin.close()
        await client.release(.reply(1))
        await tap.value
    }
}
