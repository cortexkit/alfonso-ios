import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct AgentDetailsPageTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func unchangedPollAndMinuteTickDoNotRebuildRows() async throws {
        let source = try await AgentDetailsTestPage.source(client: DetailsUITestComputer(), computer: "Studio")
        let (prefs, cleanup) = AgentDetailsTestPage.preferences()
        defer { cleanup() }
        let page = AgentDetailsPageController(source: source, preferences: prefs, now: { now })
        let mounted = try await DetailsWindow(page)
        defer { mounted.close() }
        let counts = (page.preparations, page.snapshotsApplied, page.cellsConfigured, page.measurements)
        #expect(counts.0 > 0 && counts.1 > 0 && counts.2 > 0 && counts.3 > 0)
        let before = page.rowIDs.compactMap(page.preparedRow)
        let beforeText = AgentDetailsTestPage.labels(in: page.view).compactMap(\.text)
        await source.details.refresh()
        source.update(row: source.row, needsYou: source.needsYou, creature: nil)
        page.refresh()
        try await Task.sleep(for: .milliseconds(40))
        #expect(counts == (page.preparations, page.snapshotsApplied, page.cellsConfigured, page.measurements))

        page.minuteTick(at: now.addingTimeInterval(60))
        let afterText = AgentDetailsTestPage.labels(in: page.view).compactMap(\.text)
        #expect(beforeText != afterText, "the unchanged counters must not mean that clock text froze")
        #expect(counts == (page.preparations, page.snapshotsApplied, page.cellsConfigured, page.measurements))
        #expect(before == page.rowIDs.compactMap(page.preparedRow))
    }

    @Test func theRealTabsDrawTheirPreparedHeightsAndRouteTheirActions() async throws {
        let client = DetailsUITestComputer()
        let source = try await AgentDetailsTestPage.source(client: client, computer: "Studio")
        await source.shells.refresh()
        source.update(row: source.row, needsYou: [.init(source: .ask(requestID: "open"), question: "Should it ship?", options: [],
                                                      isBlocking: true, isHardToUndo: false, raisedAtMs: nil)], creature: nil)
        let (prefs, cleanup) = AgentDetailsTestPage.preferences()
        defer { cleanup() }
        var asks: [String] = []
        var transcripts: [AgentWorkKey] = []
        let page = AgentDetailsPageController(source: source, preferences: prefs, openAsk: { asks.append($0) },
                                              openTranscript: { entry in { transcripts.append(entry.key) } }, now: { now })
        let mounted = try await DetailsWindow(page, height: 1_350)
        defer { mounted.close() }
        let expected: [(AgentHistoryTab, AgentDetailsRow.ID)] = [
            (.work, .work(.init(kind: "mason", id: "running"), .running)), (.asks, .ask("closed")),
            (.timeline, .timeline("status")), (.shells, .shell("worker-shell")),
        ]
        for (tab, wanted) in expected {
            page.perform(.tab(tab))
            try #require(await WatchTestSupport.eventually { page.preparationSettled && page.rowIDs.contains(wanted) })
            for (index, id) in page.rowIDs.enumerated() {
                let path = IndexPath(item: index, section: 0)
                page.collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
                page.collectionView.layoutIfNeeded()
                let row = try #require(page.preparedRow(id))
                let cell = try #require(page.collectionView.cellForItem(at: path))
                #expect(cell.bounds.height == AgentDetailsRow.height(for: row, width: row.width))
                #expect(cell.bounds.width == row.width)
            }
        }
        let worker = try #require(page.preparedRow(.shell("worker-shell")))
        for action in worker.pieces.compactMap(\.action) { page.perform(action) }
        #expect(transcripts == [.init(kind: "mason", id: "running")])
        page.perform(.tab(.asks))
        try #require(await WatchTestSupport.eventually { page.rowIDs.contains(.note("ask:open")) })
        let closed = try #require(page.preparedRow(.ask("closed"))?.action)
        page.perform(closed)
        #expect(asks == ["closed"])
        page.perform(.older(.asks))
        try #require(await WatchTestSupport.eventually { page.rowIDs.contains(.ask("older")) })
        #expect(prefs.tab == .asks)
    }

    @Test func showingASixthDetailsPageReleasesTheLeastRecentDetachedPageNotItsSource() async throws {
        let ids = (0..<7).map { "details-cache-\($0)" }
        let coordinator = HomeShellLiveCoordinator(client: BoardUITestComputer(lanes: [], agents: ids), fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: home)
        _ = await coordinator.pollOnce()
        home.openDetails(ids[0])
        weak var first = coordinator.detailsController(for: ids[0])
        let firstSource = try #require((first as? AgentDetailsPageController)?.source)
        for id in ids[1...4] { home.openDetails(id) }
        #expect(first != nil)
        home.openDetails(ids[5])
        try #require(await WatchTestSupport.eventually { first == nil })
        let mounted = coordinator.detailsController(for: ids[5])
        #expect(mounted.parent === home)
        let remounted = try #require(coordinator.detailsController(for: ids[0]) as? AgentDetailsPageController)
        #expect(remounted.source === firstSource)
        for id in ids where id != ids[5] { _ = coordinator.detailsController(for: id) }
        #expect(coordinator.detailsController(for: ids[5]) === mounted)
    }

    @Test func theTabItemStaysPinnedAndDayNamesChangeWithoutLayout() async throws {
        let source = try await AgentDetailsTestPage.source(client: DetailsUITestComputer())
        let (prefs, cleanup) = AgentDetailsTestPage.preferences()
        defer { cleanup() }
        let page = AgentDetailsPageController(source: source, preferences: prefs, now: { now })
        let mounted = try await DetailsWindow(page, height: 350)
        defer { mounted.close() }
        let collection = page.collectionView
        let layout = try #require(collection.collectionViewLayout as? AgentDetailsLayout)
        let path = try #require(layout.tabsIndexPath)
        let original = try #require(layout.originalTabFrame)
        collection.contentOffset.y = original.minY - collection.adjustedContentInset.top + 30
        collection.layoutIfNeeded()
        let tabs = try #require(collection.cellForItem(at: path))
        #expect(tabs.frame.minY == collection.contentOffset.y + collection.adjustedContentInset.top)

        page.perform(.tab(.timeline))
        try #require(await WatchTestSupport.eventually { page.preparationSettled && page.rowIDs.contains(.timeline("status")) })
        collection.contentOffset.y = original.minY - collection.adjustedContentInset.top + 8
        collection.layoutIfNeeded()
        let date = Date(timeIntervalSince1970: 1_699_999_700)
        func dayVisible(_ word: String) -> Bool { AgentDetailsTestPage.labels(in: collection).contains { $0.text == word.uppercased() } }
        let before = AgentHistoryPresentation.dayHeading(Int64(date.timeIntervalSince1970 * 1_000), now: now)
        #expect(dayVisible(before))
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: now))
        let snapshots = page.snapshotsApplied
        page.minuteTick(at: nextDay)
        #expect(dayVisible("Yesterday"))
        #expect(page.snapshotsApplied == snapshots)
    }

    @Test func bothTabBarsSlideTheSamePillAndReduceMotionSnapsIt() async throws {
        let (prefs, cleanup) = AgentDetailsTestPage.preferences()
        defer { cleanup() }
        let source = try await AgentDetailsTestPage.source(client: DetailsUITestComputer())
        let details = AgentDetailsPageController(source: source, preferences: prefs)
        do {
            let mounted = try await DetailsWindow(details)
            defer { mounted.close() }
            let detailsPill = try #require(AgentDetailsTestPage.first(AgentPageTabPill.self, in: details.collectionView))
            let workX = detailsPill.frame.minX
            details.perform(.tab(.asks))
            try #require(await WatchTestSupport.eventually {
                details.collectionView.layoutIfNeeded()
                return detailsPill.frame.minX > workX
            })
            #expect(detailsPill === AgentDetailsTestPage.first(AgentPageTabPill.self, in: details.collectionView))
            #expect((detailsPill.layer.animation(forKey: AgentPageTabPill.animationKey) != nil) == !UIAccessibility.isReduceMotionEnabled)
        }

        let boardSource = try await BoardUITestComputer(lanes: []).source()
        let suite = "board-pill-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = AgentBoardPageController(source: boardSource, defaults: defaults, openAsk: { _ in }, openConsent: { _ in })
        let boardWindow = try await BoardUITestComputer.show(board)
        defer { boardWindow.isHidden = true }
        let boardPill = try #require(AgentDetailsTestPage.first(AgentPageTabPill.self, in: board.collectionView))
        let threadsFrame = boardPill.frame
        board.perform(.tab(.artifacts))
        try #require(await WatchTestSupport.eventually {
            board.collectionView.layoutIfNeeded()
            return boardPill.frame.minX > threadsFrame.minX
        })
        #expect(boardPill === AgentDetailsTestPage.first(AgentPageTabPill.self, in: board.collectionView))
        #expect((boardPill.layer.animation(forKey: AgentPageTabPill.animationKey) != nil) == !UIAccessibility.isReduceMotionEnabled)
        boardPill.move(to: threadsFrame, animated: true, reduceMotion: true)
        #expect(boardPill.frame == threadsFrame)
        #expect(boardPill.layer.animation(forKey: AgentPageTabPill.animationKey) == nil)
    }

    @Test func runningWorkDrawsTheAccentBadgeAndPulsesTheWorkHalo() async throws {
        let source = try await AgentDetailsTestPage.source(client: DetailsUITestComputer())
        let (prefs, cleanup) = AgentDetailsTestPage.preferences()
        defer { cleanup() }
        let page = AgentDetailsPageController(source: source, preferences: prefs)
        let mounted = try await DetailsWindow(page)
        defer { mounted.close() }
        let running = try #require(page.preparedRow(.work(.init(kind: "mason", id: "running"), .running)))
        #expect(running.pieces.contains { $0.content == .shape(.accent, alpha: 0.15, radius: 19) && $0.frame.width == 38 })
        #expect(running.pieces.contains { $0.content == .symbol("hammer.fill", 38 * 0.4, .accent, weight: .semibold) })
        #expect(running.pieces.contains { $0.content == .shape(.card, alpha: 0, radius: 20, stroke: .accent, strokeAlpha: 0.35, strokeWidth: 1) })
        let dot = try #require(AgentDetailsTestPage.first(AgentPageLiveDot.self, in: page.collectionView))
        #expect((dot.halo.ring.animation(forKey: PulseHaloView.animationKey) != nil) == !UIAccessibility.isReduceMotionEnabled)
        dot.configureHalo(reduceMotion: false)
        let pulse = try #require(dot.halo.ring.animation(forKey: PulseHaloView.animationKey) as? CAAnimationGroup)
        let grow = try #require(pulse.animations?.compactMap { $0 as? CABasicAnimation }.first { $0.keyPath == "transform.scale" })
        #expect((grow.toValue as? NSNumber)?.doubleValue == 2)
        #expect(abs((dot.halo.ring.backgroundColor?.alpha ?? 0) - 0.3) < 0.001)
        dot.configureHalo(reduceMotion: true)
        #expect(dot.halo.ring.animation(forKey: PulseHaloView.animationKey) == nil)
    }

    @MainActor private final class DetailsWindow {
        private let window: UIWindow
        private weak var previous: UIWindow?

        init(_ page: AgentDetailsPageController, height: CGFloat = 874) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.overrideUserInterfaceStyle = .light
            do {
                try await AppearanceProbe().show(page, in: window)
                page.view.frame = window.bounds
                window.layoutIfNeeded()
                try #require(await WatchTestSupport.eventually { page.preparationSettled && !page.rowIDs.isEmpty })
                page.collectionView.layoutIfNeeded()
            } catch {
                close()
                throw error
            }
        }

        func close() {
            window.isHidden = true
            previous?.makeKey()
        }
    }
}
