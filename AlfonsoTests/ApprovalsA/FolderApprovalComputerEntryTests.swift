import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct FolderApprovalComputerEntryTests {
    @Test func sameNamedComputersKeepSeparateWorkspaceInventoriesAndApprovals() async throws {
        let account = FolderApprovalScenario.account
        let first = FolderApprovalScenario.key
        let second = String(repeating: "b", count: 64)
        let names = ComputerDisplayNames(names: [first: "Studio", second: "Studio"],
                                         machineIDs: [first: "aabbccdd11", second: "eeff001122"])
        let older = FolderApprovalDispatchClient(inventory: try FolderApprovalScenario.workspace())
        await older.setOffered([])
        let current = FolderApprovalDispatchClient(inventory: try FolderApprovalScenario.workspace(state: "approved"))
        let store = CatalogReviewStore()
        store.setLiveBindings(accountID: account, computers: [
            .init(publicKey: first, client: older), .init(publicKey: second, client: current),
        ])
        let coordinator = FolderApprovalCoordinator(resolveBinding: store.binding)
        func visit(_ key: String, _ client: FolderApprovalDispatchClient) throws -> FolderApprovalModel {
            let binding = try #require(store.binding(accountID: account, computerKey: key))
            return FolderApprovalModel(binding: binding, coordinator: coordinator,
                computerLabel: try #require(names.label(for: key)), offerCheck: { _, method in await client.offer(method) },
                sessionSerial: { client.session.current })
        }
        let oldPage = try visit(first, older)
        let newPage = try visit(second, current)
        await oldPage.refresh()
        #expect(await current.readCount == 0)
        await newPage.refresh()
        #expect(oldPage.computerLabel == "Studio · aabbccdd")
        #expect(newPage.computerLabel == "Studio · eeff0011")
        let oldRow = try #require(oldPage.workspaceRows.first)
        let newRow = try #require(newPage.workspaceRows.first)
        #expect(oldPage.action(for: oldRow) == .unavailable)
        #expect(oldPage.choice(for: oldRow) == nil)
        #expect(newPage.action(for: newRow) == .approved)
        #expect(await older.frames.isEmpty)
        #expect(await current.frames.isEmpty)
    }

    @Test func aReadFromBeforeBackgroundCannotRestoreTheOldRows() async throws {
        let scenario = FolderApprovalScenario(try FolderApprovalScenario.project())
        let model = try scenario.visit()
        await scenario.client.hold(.read(1))
        let stale = Task { await model.refresh() }
        defer { Task { await scenario.client.release(.read(1)) } }
        try await readTestProgress { await scenario.client.readCount == 1 }
        #expect(model.state == .reading)
        model.enterBackground()
        model.resume()
        await scenario.client.setInventory(try FolderApprovalScenario.workspace())
        await model.refresh()
        await scenario.client.release(.read(1))
        await stale.value
        #expect(model.state == .loaded)
        #expect(model.projectRows.isEmpty)
        #expect(model.workspaceRows.map(\.displayPath) == [FolderApprovalInventoryFixtures.workspaceRoot])
        #expect(await scenario.client.frames.isEmpty)
    }
}
