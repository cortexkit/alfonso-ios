import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FolderApprovalCoordinatorTests {
    @Test(arguments: ["epoch", "file", "missingEpoch", "missingFile", "rootBytes"])
    func changedOrMissingIdentityNeverEntersTrackedCall(_ change: String) async throws {
        let project = change != "file" && change != "missingFile"
        let root = change == "rootBytes" ? "/fixture/café" : FolderApprovalScenario.root
        let initial = try project ? FolderApprovalScenario.project(root: root) : FolderApprovalScenario.workspace()
        let fixture = FolderApprovalScenario(initial)
        let visit = try fixture.visit()
        await visit.refresh()
        let row = try #require(visit.rows.first)
        let choice = try #require(visit.choice(for: row))
        switch change {
        case "epoch": await fixture.client.setInventory(try FolderApprovalScenario.project(epoch: FolderApprovalScenario.newEpoch))
        case "file": await fixture.client.setInventory(try FolderApprovalScenario.workspace(fileID: "file-2"))
        case "missingEpoch": await fixture.client.setInventory(try FolderApprovalScenario.project(epoch: nil))
        case "missingFile": await fixture.client.setInventory(try FolderApprovalScenario.workspace(fileID: nil))
        default: await fixture.client.setInventory(try FolderApprovalScenario.project(root: "/fixture/cafe\u{301}"))
        }
        await visit.approve(choice)
        #expect(await fixture.client.entered.isEmpty)
        #expect(await fixture.client.frames.isEmpty)
        #expect(visit.pending.isEmpty)
        if !project || change != "rootBytes" { return }
        let replacement = try #require(visit.rows.first?.displayPath)
        #expect(replacement == root)
        #expect(!replacement.utf8.elementsEqual(root.utf8))
    }

    @Test func unavailableAndWithdrawnOffersNeverUseAFallback() async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        await fixture.client.setOffered([])
        let visit = try fixture.visit()
        await visit.refresh()
        let row = try #require(visit.rows.first)
        #expect(visit.action(for: row) == .unavailable)
        #expect(visit.choice(for: row) == nil)

        await fixture.client.setOffered([.projectApproveRootConfirmed])
        await visit.refresh()
        let choice = try #require(visit.choice(for: row))
        await fixture.client.setOffered([])
        await visit.approve(choice)
        #expect(visit.action(for: row) == .unavailable)
        #expect(await fixture.client.entered.isEmpty)
        #expect(await fixture.client.frames.isEmpty)
        #expect(visit.pending.isEmpty)
    }

    @Test(arguments: [false, true])
    func simultaneousComputerAndProjectTapsReserveOneFrameUnlessRolledBack(_ rollback: Bool) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let computer = try fixture.visit()
        let project = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await computer.refresh()
        await project.refresh()
        let row = try #require(computer.rows.first)
        let computerChoice = try #require(computer.choice(for: row))
        let projectChoice = try #require(project.choice(for: row))
        await fixture.client.hold(.frame(1))
        let preflight = await fixture.client.nextRead
        await fixture.client.hold(.read(preflight))
        let first = Task { await computer.approve(computerChoice) }
        await fixture.client.waitFor(.read(preflight))
        #expect(project.pending.first?.phase == .waiting)
        await project.approve(projectChoice)
        #expect(await fixture.client.entered.isEmpty)
        await fixture.client.release(.read(preflight))
        await fixture.client.waitFor(.frame(1))
        if rollback { computer.close() }
        await fixture.client.release(.frame(1))
        await first.value
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.count == (rollback ? 0 : 1))
        #expect(project.pending.first?.phase == (rollback ? nil : .unresolved))
        #expect(computer.notice == nil)
    }

    @Test(arguments: ["replacement", "removal", "account", "holder", "catalog", "serial", "background", "rename"])
    func finalPredicateUsesLiveAuthorityNotAValueCopiedBeforeSuspension(_ change: String) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let visit = try fixture.visit(scope: FolderApprovalScenario.projectScope)
        await visit.refresh()
        let row = try #require(visit.rows.first)
        let choice = try #require(visit.choice(for: row))
        await fixture.client.hold(.frame(1))
        let tap = Task { await visit.approve(choice) }
        await fixture.client.waitFor(.frame(1))
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.isEmpty)
        switch change {
        case "replacement": fixture.replace(with: FolderApprovalDispatchClient(inventory: try FolderApprovalScenario.project()))
        case "removal": fixture.store.setLiveBindings(accountID: FolderApprovalScenario.account, computers: [])
        case "account": fixture.store.setLiveBindings(accountID: "different-account", computers: [fixture.computer])
        case "holder": visit.updateScope(.project(fonsoID: Data("moved".utf8), projectID: Data("pj-one".utf8)))
        case "catalog":
            let refresh = await fixture.client.nextRead
            await fixture.client.setOffered([])
            await fixture.client.catalogChanged()
            await fixture.client.waitFor(.read(refresh))
        case "serial": fixture.client.session.replace()
        case "background": visit.enterBackground()
        default: visit.updateComputerLabel("Renamed · aabbccdd")
        }
        fixture.coordinator.pruneRevokedBindings()
        await fixture.client.release(.frame(1))
        await tap.value
        let frames = await fixture.client.frames
        if change == "rename" {
            #expect(visit.computerLabel == "Renamed · aabbccdd")
            #expect(frames == [.init(method: "approve_root_confirmed", params: [
                "root": Data(FolderApprovalScenario.root.utf8),
                "expected_registration_epoch": Data(FolderApprovalScenario.epoch.utf8),
            ])])
            #expect(visit.pending.first?.phase == .unresolved)
        } else {
            #expect(frames.isEmpty)
            #expect(visit.pending.isEmpty)
            #expect(visit.notice == (change == "catalog" || change == "serial" ? .notSent : nil))
        }
    }

    @Test(arguments: [false, true])
    func stalePositiveOfferCannotEnableApprove(_ replaceClient: Bool) async throws {
        let fixture = try FolderApprovalScenario(FolderApprovalScenario.project())
        let old = try fixture.visit()
        await fixture.client.hold(.offer(1))
        let probe = Task { await old.refresh() }
        await fixture.client.waitFor(.offer(1))
        if replaceClient {
            let replacement = try FolderApprovalDispatchClient(inventory: FolderApprovalScenario.project())
            await replacement.setOffered([])
            fixture.replace(with: replacement)
            let current = try fixture.visit()
            await current.refresh()
            #expect(current.action(for: try #require(current.rows.first)) == .unavailable)
        } else {
            let nextRead = await fixture.client.nextRead
            await fixture.client.setOffered([])
            await fixture.client.catalogChanged()
            await fixture.client.waitFor(.read(nextRead))
        }
        await fixture.client.release(.offer(1))
        await probe.value
        #expect(old.offered.isEmpty)
        #expect(old.rows.allSatisfy { old.choice(for: $0) == nil })
        #expect(await fixture.client.frames.isEmpty)
    }
}

extension FolderApprovalCoordinatorTests {
    @Test func aLateOutcomeCannotReplaceTheMessageForTheLastTap() async throws {
        typealias S = FolderApprovalScenario
        let paths = [S.root, "/fixture/second"]
        let roots = S.Inventory.project(roots: paths, records: paths.map { S.Inventory.record(root: $0) })
        let fixture = try S(S.Inventory.data(projects: [roots]))
        let page = try fixture.visit()
        await page.refresh()
        let client = fixture.client
        let first = try S.pick(page)
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.reply(1))
        let tap = Task { await page.approve(first) }
        await client.waitFor(.reply(1))
        defer { Task { await client.release(.reply(1)) } }
        await page.refresh()
        let second = try #require(page.rows.last.flatMap { page.choice(for: $0) })
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_approval_stale")))
        await page.approve(second)
        #expect(page.notice?.message == FolderApprovalRefusal.stale)
        await client.release(.reply(1))
        await tap.value
        #expect(page.notice?.message == FolderApprovalRefusal.stale)
        #expect(page.pending.isEmpty)
        #expect(await client.frames.map { $0.params["root"] } == paths.map { Data($0.utf8) })
    }

    @Test func bothPagesNeedAnUnambiguousProjectBeforeOfferingApproval() async throws {
        typealias S = FolderApprovalScenario
        var unreadable = S.Inventory.project(id: "other", roots: ["/fixture/other"])
        unreadable["projectId"] = nil
        let fixture = try S(S.Inventory.data(projects: [S.Inventory.project(), unreadable]))
        let computer = try fixture.visit()
        let project = try fixture.visit(scope: S.projectScope)
        await computer.refresh()
        await project.refresh()
        let row = try #require(computer.projectRows.first)
        #expect(row.displayPath == S.root)
        #expect(project.scopedProjectRows == nil)
        #expect(computer.choice(for: row) == nil)
        #expect(await fixture.client.entered.isEmpty)
    }

    @Test func anEmptyRootsListWithARegisteredFolderIsNotAnEmptyProject() async throws {
        typealias S = FolderApprovalScenario
        let contradicts = S.Inventory.project(roots: [], records: [S.Inventory.record()])
        let fixture = try S(S.Inventory.data(projects: [contradicts]))
        let project = try fixture.visit(scope: S.projectScope)
        await project.refresh()
        #expect(project.scopedProjectRows == nil)
        #expect(project.state == .unreadable)
    }

    /// The two pages share a pairing. A new owner or path can invalidate the
    /// selection even when the fields sent in the approval request are identical.
    @Test(arguments: ["owner", "workspace", "beforeOffer", "withdrawn", "unchanged"])
    func anotherReadCanVetoTheLastFrame(_ change: String) async throws {
        typealias S = FolderApprovalScenario
        let isWorkspace = change == "workspace"
        let fixture = try S(isWorkspace ? S.workspace() : S.project())
        let first = try fixture.visit(scope: isWorkspace ? .computer : S.projectScope)
        let other = try fixture.visit()
        await first.refresh()
        let choice = try S.pick(first)
        await fixture.client.hold(.frame(1))
        let tap = Task { await first.approve(choice) }
        await fixture.client.waitFor(.frame(1))
        switch change {
        case "owner", "beforeOffer":
            await fixture.client.setInventory(try S.Inventory.data(projects: [S.Inventory.project(id: "pj-other")]))
        case "workspace":
            await fixture.client.setInventory(try S.Inventory.data(workspaces: [
                S.Inventory.workspace(root: "/fixture/moved", fileID: "file-1"),
            ]))
        case "withdrawn": await fixture.client.setOffered([])
        default: break
        }
        if change == "beforeOffer" {
            // Project has already checked once for display and once at preflight.
            await fixture.client.hold(.offer(3))
            let refresh = Task { await first.refresh() }
            await fixture.client.waitFor(.offer(3))
            await fixture.client.release(.frame(1))
            await tap.value
            await fixture.client.release(.offer(3))
            await refresh.value
        } else {
            await other.refresh()
            await fixture.client.release(.frame(1))
            await tap.value
        }
        #expect(await fixture.client.entered.count == 1)
        #expect(await fixture.client.frames.count == (change == "unchanged" ? 1 : 0))
    }

    @Test func aStatusReadCannotOverrideNewerInventoryOrUnlockASecondTap() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let page = try fixture.visit()
        await page.refresh()
        await page.approve(try S.pick(page))
        let pending = try #require(page.pending.first)
        await fixture.client.setInventory(try S.project(state: "approved"))
        let read = await fixture.client.nextRead
        await fixture.client.hold(.read(read))
        let check = Task { await page.checkStatus(pending) }
        await fixture.client.waitFor(.read(read))
        await fixture.client.setInventory(try S.project())
        await page.refresh()
        await fixture.client.release(.read(read))
        await check.value
        #expect(page.rows.first?.status == .unapproved)
        #expect(page.pending == [pending])
        #expect(await fixture.client.frames.count == 1)
    }

    @Test func closingDuringPreflightReleasesOnlyTheUnsentReservation() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let first = try fixture.visit()
        await first.refresh()
        let choice = try S.pick(first)
        await fixture.client.hold(.read(2))
        let tap = Task { await first.approve(choice) }
        await fixture.client.waitFor(.read(2))
        first.close()
        let other = try fixture.visit(scope: S.projectScope)
        await other.refresh()
        #expect(other.pending.isEmpty)
        #expect(other.rows.contains { other.choice(for: $0) != nil })
        await fixture.client.release(.read(2))
        await tap.value
        #expect(await fixture.client.entered.isEmpty)
    }

    /// The folder's own approval is the answer, also when another project's folder is missing.
    @Test func aFoldersOwnApprovalSettlesAnUnresolvedAttempt() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let visit = try fixture.visit()
        await visit.refresh()
        await visit.approve(try S.pick(visit))
        let pending = try #require(visit.pending.first)
        await fixture.client.setInventory(try S.Inventory.data(projects: [
            S.Inventory.project(records: [S.Inventory.record(state: "approved")]),
            S.Inventory.project(id: "other", roots: [3], records: []),
        ]))
        await visit.checkStatus(pending)
        #expect(visit.pending.isEmpty)
        let row = try #require(visit.rows.first)
        try #require(row.showsApproved && row.target == pending.target)
        #expect(visit.action(for: row) == .approved)
        #expect(visit.choice(for: row) == nil)
    }

    @Test func aCatalogChangeDuringRecoveryRestoresSupportedChoices() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let page = try fixture.visit()
        await page.refresh()
        let choice = try S.pick(page)
        let client = fixture.client
        await client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.read(3))
        await client.hold(.read(4))
        let tap = Task { await page.approve(choice) }
        await client.waitFor(.read(3))
        await client.catalogChanged()
        await client.waitFor(.read(4))
        await client.release(.read(3))
        await tap.value
        await client.release(.read(4))
        try await readTestProgress { page.rows.contains { page.choice(for: $0) != nil } }
        #expect(page.notice == .refused(FolderApprovalRefusal.declined))
        #expect(page.pending.isEmpty)
        #expect(await client.frames.count == 1)
    }
}

extension FolderApprovalCoordinatorTests {
    /// The Computer read began after the Project tap reserved its folder, so it
    /// still disproves the owner once the tap's dispatch has moved the page
    /// revision on and the Computer page can no longer display that read.
    @Test func aReadBegunAfterReservationRevokesThePermitPastADispatchFence() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.offer(2))
        await client.hold(.frame(1))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        // The same root and registration epoch, now owned by another project.
        await client.setInventory(try S.Inventory.data(projects: [S.Inventory.project(id: "pj-other")]))
        await client.hold(.read(3))
        let read = Task { await computer.refresh() }
        try await fixture.reach(.read(3))
        await client.release(.offer(2))
        try await fixture.reach(.frame(1))
        await client.release(.read(3))
        await read.value
        await client.release(.frame(1))
        await tap.value
        #expect(await client.entered.count == 1)
        #expect(await client.frames.isEmpty)
        #expect(project.pending.isEmpty)
        #expect(project.notice == .notSent)
    }

    /// A preflight read that began before another folder was reserved cannot
    /// cancel that newer reservation while the newer offer check is waiting.
    @Test func anOlderPreflightReadCannotCancelANewerReservation() async throws {
        typealias S = FolderApprovalScenario
        let second = "/fixture/second"
        let roots = [S.root, second]
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let older = try S.pick(project)
        await client.hold(.read(2))
        await client.hold(.frame(1))
        let olderTap = Task { await project.approve(older) }
        try await fixture.reach(.read(2))
        await client.setInventory(try S.Inventory.data(projects: [
            S.Inventory.project(roots: roots, records: roots.map { S.Inventory.record(root: $0) }),
        ]))
        await computer.refresh()
        let row = try #require(computer.rows.first { $0.displayPath == second })
        let newer = try #require(computer.choice(for: row))
        await client.hold(.offer(4))
        let newerTap = Task { await computer.approve(newer) }
        try await fixture.reach(.offer(4))
        await client.release(.read(2))
        try await fixture.reach(.frame(1))
        #expect(computer.pending.first { $0.path.value == second }?.phase == .waiting)
        await client.release(.offer(4))
        try await fixture.reach(.frame(2))
        await client.release(.frame(1))
        await olderTap.value
        await newerTap.value
        let frames = await client.frames
        #expect(await client.entered.count == 2)
        #expect(Set(frames.compactMap { $0.params["root"] }) == Set(roots.map { Data($0.utf8) }))
    }

    /// The tap's own preflight read proves the displayed folder changed, so the
    /// page shows the existing message for a changed folder.
    @Test func aStaleSelectionStoppedByItsPreflightReadSaysTheFolderChanged() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let page = try fixture.visit()
        await page.refresh()
        let choice = try S.pick(page)
        await fixture.client.setInventory(try S.project(epoch: S.newEpoch))
        await page.approve(choice)
        #expect(page.notice == .changed)
        #expect(page.pending.isEmpty)
        #expect(await fixture.client.entered.isEmpty)
        let replacement = try #require(page.rows.first)
        #expect(replacement.target == .project(projectID: "pj-one", root: S.root, registrationEpoch: S.newEpoch))
        #expect(page.choice(for: replacement) != nil)
    }
}

extension FolderApprovalCoordinatorTests {
    private static let secondRoot = "/fixture/second"

    private static func bothRoots() throws -> Data {
        typealias S = FolderApprovalScenario
        let roots = [S.root, secondRoot]
        return try S.Inventory.data(projects: [
            S.Inventory.project(roots: roots, records: roots.map { S.Inventory.record(root: $0) }),
        ])
    }

    /// One folder's no-offer reply began before another folder was reserved,
    /// so it stops its own tap but cannot cancel the newer reservation.
    @Test func anOlderNoOfferReplyCannotCancelANewerReservation() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(Self.bothRoots())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        await computer.refresh()
        let older = try #require(project.rows.first { $0.displayPath == S.root }.flatMap { project.choice(for: $0) })
        let newer = try #require(computer.rows.first { $0.displayPath == Self.secondRoot }
            .flatMap { computer.choice(for: $0) })
        await client.setOffered([])
        await client.hold(.offer(4))
        let olderTap = Task { await project.approve(older) }
        try await fixture.reach(.offer(4))
        await client.setOffered([.projectApproveRootConfirmed, .workspaceApproveRootConfirmed])
        await client.hold(.offer(5))
        let newerTap = Task { await computer.approve(newer) }
        try await fixture.reach(.offer(5))
        await client.release(.offer(4))
        await olderTap.value
        #expect(computer.pending.first { $0.path.value == Self.secondRoot }?.phase == .waiting)
        await client.release(.offer(5))
        await newerTap.value
        let frames = await client.frames
        #expect(await client.entered.count == 1)
        #expect(frames.map { $0.params["root"] } == [Data(Self.secondRoot.utf8)])
    }

    /// A no-offer reply that began after the reservation still vetoes it, even
    /// though the dispatch fence stops the replying page from showing its list.
    @Test func aNoOfferReplyBegunAfterReservationRevokesThePermitPastADispatchFence() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.offer(2))
        await client.hold(.frame(1))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        await client.setOffered([])
        await client.hold(.offer(3))
        let load = Task { await computer.refresh() }
        try await fixture.reach(.offer(3))
        await client.release(.offer(2))
        try await fixture.reach(.frame(1))
        await client.release(.offer(3))
        await load.value
        await client.release(.frame(1))
        await tap.value
        #expect(await client.entered.count == 1)
        #expect(await client.frames.isEmpty)
        #expect(project.pending.isEmpty)
        #expect(project.notice == .notSent)
    }

    /// A no-offer reply cannot overrule an offer reply from a check that
    /// began after it, for the same waiting folder.
    @Test func anOlderNoOfferReplyCannotOverrideANewerOfferReply() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let stale = try fixture.visit()
        let current = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.offer(2))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        await client.setOffered([])
        await client.hold(.offer(3))
        let staleLoad = Task { await stale.refresh() }
        try await fixture.reach(.offer(3))
        await client.setOffered([.projectApproveRootConfirmed, .workspaceApproveRootConfirmed])
        await current.refresh()
        await client.release(.offer(3))
        await staleLoad.value
        #expect(project.pending.first?.phase == .waiting)
        await client.release(.offer(2))
        await tap.value
        #expect(await client.entered.count == 1)
        #expect(await client.frames.count == 1)
    }

    /// The refresh started before the tap but was still waiting for its
    /// subscription, so its inventory request began after the reservation
    /// and its new owner vetoes the queued frame.
    @Test func aRefreshHeldInSubscriptionCanVetoAReservationMadeBeforeItsRead() async throws {
        typealias S = FolderApprovalScenario
        let fixture = try S(S.project())
        let client = fixture.client
        defer { Task { await client.releaseAll() } }
        let project = try fixture.visit(scope: S.projectScope)
        let computer = try fixture.visit()
        await project.refresh()
        let choice = try S.pick(project)
        await client.hold(.subscribe(2))
        let load = Task { await computer.refresh() }
        try await fixture.reach(.subscribe(2))
        await client.hold(.offer(2))
        let tap = Task { await project.approve(choice) }
        try await fixture.reach(.offer(2))
        await client.setInventory(try S.Inventory.data(projects: [S.Inventory.project(id: "pj-other")]))
        await client.release(.subscribe(2))
        await load.value
        await client.release(.offer(2))
        await tap.value
        #expect(await client.entered.isEmpty)
        #expect(await client.frames.isEmpty)
        #expect(project.pending.isEmpty)
    }
}
