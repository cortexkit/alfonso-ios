import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct FolderDriverTests {
    private typealias Peer = PretendFolders

    private func ready(_ driver: FolderDriver, _ visit: FolderDriver.Visit) async throws -> FolderRules.Sheet {
        try await readTestProgress { driver.page(visit)?.projects.first?.button != nil }
        let row = try #require(driver.page(visit)?.projects.first?.key)
        driver.press(row, on: visit)
        try await readTestProgress { driver.page(visit)?.sheet?.approve != nil }
        return try #require(driver.page(visit)?.sheet)
    }

    private func setup() throws -> (FolderDriver, Peer, FolderDriver.Visit) {
        let client = Peer(try Peer.list(projects: [Peer.project()]))
        let driver = FolderDriver(languages: ["en"])
        driver.know([.init(key: Peer.key, name: "Orchard", client: client)])
        return (driver, client, driver.open(on: Peer.key))
    }

    private func words(_ sentence: SharedSentence?) -> String? { sentence.map { CauseText().string($0) } }

    @Test func aReplacedConnectionSendsExactlyTheFolderShownAndTheReplacementCanRefuseIt() async throws {
        let (driver, client, visit) = try setup()
        let sheet = try await ready(driver, visit)
        await client.changeSession(nil)
        try await readTestProgress { driver.page(visit)?.sheet?.approve == nil }
        driver.approve(sheet.id, on: visit)
        #expect(await client.calls == 0)
        await client.setReply(.failure(ManagementCallError(message: "private", code: "operator_approval_stale")))
        await client.changeSession(8)
        try await readTestProgress { driver.page(visit)?.sheet?.approve != nil }
        let current = try #require(driver.page(visit)?.sheet)
        #expect(current.path == sheet.path)
        driver.approve(current.id, on: visit)
        try await readTestProgress { words(driver.page(visit)?.projects.first?.why) == "The folder changed. Check it again." }
        let frames = await client.frames
        #expect(frames == [.init(session: 8, method: "approve_root_confirmed", params: [
            "root": Data(Peer.root.utf8), "expected_registration_epoch": Data(Peer.epoch.utf8),
        ])])
        #expect(words(driver.page(visit)?.projects.first?.status) != "Approved")
    }

    @Test func aRefusalIsNotAnApprovalAndIsNotLookedUp() async throws {
        let (driver, client, visit) = try setup()
        let sheet = try await ready(driver, visit)
        await client.setReply(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        driver.approve(sheet.id, on: visit)
        try await readTestProgress { words(driver.page(visit)?.projects.first?.why) == "You didn’t approve it." }
        #expect(words(driver.page(visit)?.projects.first?.status) != "Approved")
        #expect(await client.lookups.isEmpty)
        #expect(await client.calls == 1)
    }

    @Test func aLostReplyIsLookedUpOnceAndOnlyTheNewListProvesApproval() async throws {
        let (driver, client, visit) = try setup()
        let sheet = try await ready(driver, visit)
        await client.setReply(.failure(ManagementTrackedCallError(effect: "original", underlying: Peer.Failure.noReply)))
        await client.setInventory(try Peer.list(projects: [Peer.project(state: "approved")]))
        await client.hold(.read(3))
        defer { Task { await client.release(.read(3)) } }
        driver.approve(sheet.id, on: visit)
        try await readTestProgress { await client.reached.contains(.read(3)) }
        #expect(words(driver.page(visit)?.projects.first?.status) != "Approved")
        #expect(await client.lookups == [.init(effect: "original", method: "approve_root_confirmed", timeout: .seconds(300))])
        #expect(await client.calls == 1)
        await client.release(.read(3))
        try await readTestProgress { words(driver.page(visit)?.projects.first?.status) == "Approved" }
    }

    @Test func aSecondTapDoesNotSendAndTheFirstApprovalEndsWhileThePageIsClosed() async throws {
        let (driver, client, visit) = try setup()
        let sheet = try await ready(driver, visit)
        await client.hold(.reply(1))
        defer { Task { await client.release(.reply(1)) } }
        driver.approve(sheet.id, on: visit)
        driver.approve(sheet.id, on: visit)
        try await readTestProgress { await client.reached.contains(.reply(1)) }
        driver.close(visit)
        await client.setInventory(try Peer.list(projects: [Peer.project(state: "approved")]))
        let before = driver.changes
        await client.release(.reply(1))
        try await readTestProgress { driver.changes > before }
        #expect(driver.page(visit) == nil)
        #expect(await client.reads == 2)
        #expect(await client.calls == 1)

        let reopened = driver.open(on: Peer.key)
        try await readTestProgress { words(driver.page(reopened)?.projects.first?.status) == "Approved" }
        #expect(await client.reads == 3)
    }

    @Test func aRevokedPairingVetoesAnApprovalThatHasNotBeenWritten() async throws {
        let client = Peer(try Peer.list(projects: [Peer.project()]))
        let driver = FolderDriver(languages: ["en"])
        let lifetime = CatalogReviewLifetime()
        driver.know([.init(key: Peer.key, name: "Orchard", client: client, isLive: { lifetime.isLive })])
        let visit = driver.open(on: Peer.key)
        let sheet = try await ready(driver, visit)
        await client.hold(.frame(1))
        defer { Task { await client.release(.frame(1)) } }
        driver.approve(sheet.id, on: visit)
        try await readTestProgress { await client.reached.contains(.frame(1)) }
        lifetime.revoke()
        driver.know([])
        let before = driver.changes
        await client.release(.frame(1))
        try await readTestProgress { driver.changes > before }
        #expect(await client.frames.isEmpty)
        #expect(await client.lookups.isEmpty)
        #expect(driver.page(visit) == nil)
    }

    @Test func anOldConnectionReplyEndsItsOwnCallAndNotTheNewConnectionsCall() async throws {
        let (driver, client, visit) = try setup()
        let otherID = "pj-fern", otherRoot = "/work/fern"
        let two = try Peer.list(projects: [Peer.project(), Peer.project(otherID, name: "Fern", root: otherRoot)])
        await client.setInventory(two)
        driver.look(visit)
        try await readTestProgress { driver.page(visit)?.projects.count == 2 }

        func sheet(for root: String) async throws -> FolderRules.Sheet {
            let row = try #require(driver.page(visit)?.projects.first {
                FolderMarkedText.plain($0.path.flatMap(\.parts)) == root
            }?.key)
            driver.press(row, on: visit)
            try await readTestProgress { driver.page(visit)?.sheet?.approve != nil }
            return try #require(driver.page(visit)?.sheet)
        }
        await client.setReply(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await client.hold(.reply(1))
        await client.hold(.reply(2))
        defer { Task { await client.release(.reply(1)); await client.release(.reply(2)) } }
        let old = try await sheet(for: Peer.root)
        driver.approve(old.id, on: visit)
        try await readTestProgress { await client.reached.contains(.reply(1)) }
        let before = await client.reads
        await client.changeSession(8)
        try await readTestProgress { await client.reads > before }
        let new = try await sheet(for: otherRoot)
        driver.approve(new.id, on: visit)
        try await readTestProgress { await client.reached.contains(.reply(2)) }
        await client.release(.reply(1))
        try await readTestProgress { driver.page(visit)?.projects.contains { words($0.why) == "You didn’t approve it." } == true }
        let other = try #require(driver.page(visit)?.projects.first { FolderMarkedText.plain($0.path.flatMap(\.parts)) == otherRoot })
        #expect(words(other.status) == "Waiting for confirmation…")
        #expect(other.why == nil)
        #expect(await client.frames.map(\.session) == [7, 8])
    }

    @Test func anOlderComputerCanListFoldersButCannotApproveThem() async throws {
        let client = Peer(try Peer.list(projects: [Peer.project()], workspaces: [Peer.workspace()]), offersApproval: false)
        let other = Peer(try Peer.list(projects: [Peer.project()]))
        let driver = FolderDriver(languages: ["en"])
        driver.know([.init(key: Peer.key, name: "Orchard", client: client), .init(key: "other", name: "Orchard", client: other)])
        let visit = driver.open(on: Peer.key)
        try await readTestProgress { driver.page(visit)?.workspaces.count == 1 && driver.page(visit)?.projects.count == 1 }
        let page = try #require(driver.page(visit))
        #expect((page.projects + page.workspaces).allSatisfy { $0.button == nil })
        let key = try #require(page.projects.first?.key)
        driver.press(key, on: visit)
        #expect(driver.page(visit)?.sheet == nil)
        #expect(await client.calls == 0)
        #expect(await other.reads == 0)
    }
}
