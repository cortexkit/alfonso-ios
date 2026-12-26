import Foundation
import SwiftUI
import Testing
@testable import Alfonso

/// A computer that serves no reads and opens one watch operation, `serves`,
/// with the next scripted outcome: a watch, or a refusal. Every other watch is
/// refused as one its catalog doesn't offer and isn't recorded, so watches
/// that open side by side can't take each other's outcomes.
private actor WatchOnlyComputer: ManagementClient {
    private let serves: String
    private var outcomes: [Result<ScriptedWatch, ManagementWatchEnd>]
    private(set) var watchOpens: [String] = []

    init(_ outcomes: [Result<ScriptedWatch, ManagementWatchEnd>], serves: FedOperation = .agentFleetIdentityWatch) {
        self.outcomes = outcomes
        self.serves = serves.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "not served by this fixture: \(method)")
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == serves else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        watchOpens.append(method)
        guard !outcomes.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        return try outcomes.removeFirst().get()
    }
}

@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    await WatchTestSupport.eventually(condition)
}

/// The home screen runs the agent directory's and the approval cards' watches
/// while the app is in the foreground. They open when it first appears, stay
/// open while another screen covers it or the app is briefly inactive, and
/// close in the background. A section change lets a watch that went back to
/// polling try again.
@MainActor
struct HomeWatchLifetimeTests {
    private func startedHome(
        _ computer: WatchOnlyComputer, cards: ElicitationStore? = nil
    ) -> (HomeShellLiveCoordinator, HomeViewController) {
        let coordinator = HomeShellLiveCoordinator(
            client: computer,
            runAttentionWatches: { await cards?.runWatches() },
            retryAttentionWatches: { cards?.retryWatches() },
            fleetCache: nil, sleep: { _ in try? await Task.sleep(for: .seconds(600)) })
        let controller = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: controller)
        coordinator.setSceneState(.foregroundActive)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        return (coordinator, controller)
    }

    @Test func theWatchesStayOpenInTheForegroundAndCloseInTheBackground() async {
        let watch = ScriptedWatch()
        let computer = WatchOnlyComputer([.success(watch)])
        let (coordinator, _) = startedHome(computer)
        #expect(await eventually { await computer.watchOpens == [FedOperation.agentFleetIdentityWatch.rawValue] })
        coordinator.setSceneState(.foregroundInactive)
        await WatchTestSupport.settle()
        #expect(watch.readerStopped == false, "a moment of inactivity closed the watch")
        coordinator.setSceneState(.background)
        #expect(await eventually { watch.readerStopped }, "the watch stayed open in the background")
        #expect(await computer.watchOpens.count == 1)
    }

    /// Another screen covering the home screen, such as an ask opened from an
    /// agent's page, stops the poll but not the watches, so coming back costs
    /// no new subscribe.
    @Test func theWatchesStayOpenWhileAnotherScreenCoversTheHome() async {
        let watch = ScriptedWatch()
        let computer = WatchOnlyComputer([.success(watch)])
        let (coordinator, controller) = startedHome(computer)
        #expect(await eventually { await computer.watchOpens.count == 1 })
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        await WatchTestSupport.settle()
        #expect(watch.readerStopped == false, "covering the home screen closed the watch")
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        await WatchTestSupport.settle()
        #expect(await computer.watchOpens.count == 1, "uncovering the home screen opened the watch again")
        coordinator.stopWatches()
    }

    @Test func aSectionChangeRetriesAWatchThatWentBackToPolling() async {
        let watch = ScriptedWatch()
        let computer = WatchOnlyComputer([.failure(ManagementWatchEnd(reason: "not_watch")), .success(watch)])
        let (coordinator, controller) = startedHome(computer)
        #expect(await eventually { await computer.watchOpens.count == 1 })
        await WatchTestSupport.settle()
        #expect(await computer.watchOpens.count == 1)
        controller.show(.rooms)
        #expect(await eventually { await computer.watchOpens.count == 2 },
                "a section change didn't let the refused watch try again")
        coordinator.stopPolling()
        coordinator.stopWatches()
    }

    @Test func theApprovalCardWatchOpensInTheForegroundAndClosesInTheBackground() async {
        let watch = ScriptedWatch()
        let cards = WatchOnlyComputer([.success(watch)], serves: .consentWatchPending)
        let (coordinator, _) = startedHome(WatchOnlyComputer([]), cards: ElicitationStore(clients: [cards], noticeReadGap: .zero))
        #expect(await eventually { await cards.watchOpens == [FedOperation.consentWatchPending.rawValue] })
        coordinator.setSceneState(.background)
        #expect(await eventually { watch.readerStopped }, "the card watch stayed open in the background")
    }

    /// The live home screen hands the approval-card store's and the ask
    /// engine's watches to the coordinator. The tests in this suite pass their
    /// own store instead, so this checks the live wiring in the source.
    @Test func theLiveHomeScreenRunsTheAskAndApprovalCardWatches() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let host = try String(
            contentsOf: root.appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)
        #expect(host.contains("async let cards: Void = projects.elicitations.runWatches()"))
        #expect(host.contains("async let asks: Void = projects.askEngine.runWatches()"))
        #expect(host.contains("projects.elicitations.retryWatches()"))
        #expect(host.contains("projects.askEngine.retryWatches()"))
    }

    @Test func aSectionChangeRetriesAnApprovalCardWatch() async {
        let cards = WatchOnlyComputer(
            [.failure(ManagementWatchEnd(reason: "not_watch")), .success(ScriptedWatch())], serves: .consentWatchPending)
        let (coordinator, controller) = startedHome(WatchOnlyComputer([]), cards: ElicitationStore(clients: [cards], noticeReadGap: .zero))
        #expect(await eventually { await cards.watchOpens.count == 1 })
        await WatchTestSupport.settle()
        #expect(await cards.watchOpens.count == 1)
        controller.show(.rooms)
        #expect(await eventually { await cards.watchOpens.count == 2 },
                "a section change didn't let the refused card watch try again")
        coordinator.stopPolling()
        coordinator.stopWatches()
    }
}
