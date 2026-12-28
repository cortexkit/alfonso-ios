import Foundation
import SwiftUI
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct SilentComputerHomeLoopTests {
    @Test func homeLoopKeepsPollingWhileABackgroundBoardCallIsSilent() async throws {
        let silentBoard = ReadTestComputer("board", held: [FedOperation.boardVersions.rawValue])
        let fast = ReadTestComputer("fast")
        let loop = ReadTestClock()
        let coordinator = HomeShellLiveCoordinator(
            client: silentBoard, fleetClients: [silentBoard, fast], fleetCache: nil,
            now: loop.now,
            sleep: { try? await loop.sleep($0) })
        let controller = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: controller)
        coordinator.setSceneState(.foregroundActive)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        defer {
            coordinator.stopPolling()
            Task { await silentBoard.cancelAll(); await loop.sleeper.release() }
        }
        try await readTestProgress("the silent background board call must start") {
            await silentBoard.count(FedOperation.boardVersions.rawValue) == 1
        }
        try await readTestProgress("a board call must not delay the loop sleep") { await loop.sleeper.waiting }
        await loop.sleeper.release()
        try await readTestProgress("a second fleet poll must start") { await fast.count(FedOperation.agentFleetIdentity.rawValue) >= 2 }
        try await readTestProgress("a second fleet poll must finish") { await loop.sleeper.durations.count >= 2 }
        #expect(await silentBoard.count(FedOperation.boardVersions.rawValue) == 1, "a background read was duplicated")
        try await readTestProgress("the healthy computer's boards must still be checked") {
            await fast.count(FedOperation.boardVersions.rawValue) >= 1
        }
    }
}

@MainActor struct SilentProjectsFreshTests {
    @Test func projectsFreshRefreshStartsAsksAndCardsWhileAllOldReadsAreSilent() async throws {
        let a = ReadTestComputer("a", held: ["*"])
        let b = ReadTestComputer("b", held: ["*"])
        let model = ProjectsViewModel(client: a, computerClients: [a, b])
        let old = Task { await model.refresh() }
        defer { old.cancel(); Task { await a.cancelAll(); await b.cancelAll() } }
        let methods = [FedOperation.askListPendingForUser.rawValue, FedOperation.consentListPending.rawValue]
        for method in methods { try await readTestProgress { await a.count(method) == 1 } }
        let fresh = Task { await model.refresh() }
        defer { fresh.cancel() }
        for method in methods {
            try await readTestProgress {
                let first = await a.count(method)
                let second = await b.count(method)
                return first == 2 && second == 2
            }
        }
        #expect(model.pendingAsks.isEmpty)
        #expect(model.elicitations.pending.isEmpty)
    }
}

@MainActor struct SilentComputerHomeSkipTests {
    @Test func pendingComputerIsSkippedForBackgroundBoardsAndChats() async throws {
        let a = ReadTestComputer("a")
        let b = ReadTestComputer("b")
        let clock = ReadTestClock()
        // Only a chat that this phone keeps is read in the background.
        let copies = AppStores.current.chatCopies
        func key(_ client: ReadTestComputer) -> ChatListCopies.Key {
            .init(computer: client.computerID, harness: "opencode", session: client.sessionID)
        }
        for client in [a, b] {
            await client.serveChat(on: "broca")
            await copies.write(Data("kept".utf8), for: key(client))
        }
        let registry = SessionRouteRegistry()
        let coordinator = HomeShellLiveCoordinator(
            client: a, fleetClients: [a, b], routeRegistry: registry, fleetCache: nil,
            now: clock.now, readSleep: clock.sleep)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        defer {
            coordinator.stopPolling()
            Task {
                await a.cancelAll(); await b.cancelAll()
                await clock.sleeper.release()
                for client in [a, b] { await copies.remove(key(client)) }
            }
        }
        _ = await coordinator.pollOnce()
        let focused = try #require(controller.focusedAgentID)
        let fast = focused == "a" ? a : b
        let slow = focused == "a" ? b : a
        // First reach the real background paths while both computers answered.
        // Then hold the non-focused computer, whose chat was eligible and read.
        coordinator.launchBackgroundRefreshes()
        try await readTestProgress("the background chat's directory lookup must finish") {
            registry.gate(base: ScriptedSender([]), session: slow.sessionID,
                          computerID: slow.computerID)?.confirmedThisLaunch == true
                && coordinator.backgroundReadCount == 0
        }
        coordinator.launchBackgroundRefreshes()
        try await readTestProgress("the answered computer's kept chat must be read") {
            await slow.count(FedOperation.sessionChatWatch.rawValue) == 1
        }
        try await readTestProgress("the initial background reads must finish") { coordinator.backgroundReadCount == 0 }
        #expect(await slow.count(FedOperation.boardVersions.rawValue) == 1)
        try #require(await copies.has(key(slow)), "without its copy the chat wouldn't be read again anyway")
        await slow.hold(["*"])
        var returned = false
        let poll = Task { _ = await coordinator.pollOnce(); returned = true }
        defer { poll.cancel() }
        try await readTestProgress { await clock.sleeper.waiting }
        await clock.sleeper.release()
        try await readTestProgress { returned }
        clock.advance(120)
        coordinator.launchBackgroundRefreshes()
        try await readTestProgress("pending computers must not start background calls") { coordinator.backgroundReadCount == 0 }
        #expect(await fast.count(FedOperation.boardVersions.rawValue) == 2)
        #expect(await slow.count(FedOperation.boardVersions.rawValue) == 1)
        #expect(await slow.count(FedOperation.sessionChatWatch.rawValue) == 1)
    }
}

@MainActor struct HomeBackgroundEmptyPassTests {
    @Test func emptyBackgroundPassDoesNotPostponeFirstAnsweredBoardCheck() async throws {
        let a = ReadTestComputer("a")
        let b = ReadTestComputer("b")
        let coordinator = HomeShellLiveCoordinator(client: a, fleetClients: [a, b], fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        let now = Date(timeIntervalSince1970: 100)
        await coordinator.refreshBoardsInBackground(now: now)
        _ = await coordinator.pollOnce()
        await coordinator.refreshBoardsInBackground(now: now)
        #expect(await a.count(FedOperation.boardVersions.rawValue) == 1)
        #expect(await b.count(FedOperation.boardVersions.rawValue) == 1)
        coordinator.stopPolling()
    }
}
