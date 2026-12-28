import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor struct NoticeSnapshotTests {
    @Test func renderingRowsSortsAtMostOnce() async throws {
        let (store, model) = try await fixture(count: 100)
        var sorts = 0
        store.noticeSortDidRun = { sorts += 1 }
        let host = try host(model)
        defer { host.isHidden = true; host.rootViewController = nil }
        host.layoutIfNeeded()
        #expect(sorts <= 1, "Rendering rows must not sort the complete list for each unread dot")
        #expect(store.notices.count == 100)
    }

    @Test func byteIdenticalRefreshDoesNotInvalidateNotices() async throws {
        let (store, _) = try await fixture(count: 100)
        let callbacks = LockedValue(0)
        for _ in 0..<5 {
            withObservationTracking {
                _ = store.notices
            } onChange: {
                callbacks.withLock { $0 += 1 }
            }
            await store.refresh()
        }
        #expect(callbacks.withLock { $0 } == 0)
    }

    @Test func unchangedPageAndWatchReadsDoNotPublishListState() async throws {
        let row = try NoticeTestData.row()
        let mute = NoticeMute(muteId: 7, senderKind: "agent", senderId: "ada", senderName: "Ada", prefix: nil, until: nil)
        let client = NoticeTestClient(page: try NoticeTestData.page([row], cursor: "next", mutes: [mute]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        let callbacks = LockedValue(0)
        let key = NoticeKey(computer: "a", noticeID: row.id)
        withObservationTracking {
            _ = store.notices
            _ = store.notice(key)
            _ = store.showsUnread(key)
            _ = store.visibleUnreadKeys
            _ = store.unread
            _ = store.mutes
            _ = store.hasMore
            _ = store.readFailureSentences
        } onChange: {
            callbacks.withLock { $0 += 1 }
        }
        await store.loadMore()
        #expect(callbacks.withLock { $0 } == 0)
        try store.receiveWatchHint(Data(#"{"kind":"resync"}"#.utf8), computer: 0)
        // The hint schedules a list read, not an application of its own rows.
        for _ in 0..<1_000 {
            if await client.count(.noticeList) >= 3 && store.loading.isEmpty { break }
            await Task.yield()
        }
        #expect(await client.count(.noticeList) == 3)
        #expect(store.loading.isEmpty)
        #expect(callbacks.withLock { $0 } == 0)
    }

    @Test func snapshotAndIndexFollowChangedPagesAndKeepTieOrder() async throws {
        let first = try NoticeTestData.row(id: 1, updated: 10)
        let newerID = try NoticeTestData.row(id: 2, updated: 10)
        let newest = try NoticeTestData.row(id: 3, updated: 20, state: "read")
        let a = NoticeTestClient(page: try NoticeTestData.page([first, newerID, first]))
        let b = NoticeTestClient(page: try NoticeTestData.page([first, newest]))
        let store = NoticeStore(computers: [.init(id: "a", client: a), .init(id: "b", client: b)])
        var sorts = 0
        store.noticeSortDidRun = { sorts += 1 }
        await store.refresh()
        #expect(sorts == 2)
        let keys = [NoticeKey(computer: "b", noticeID: 3), .init(computer: "a", noticeID: 2),
                    .init(computer: "a", noticeID: 1), .init(computer: "b", noticeID: 1)]
        #expect(store.notices.map(\.id) == keys)
        for row in store.notices { #expect(store.notice(row.id) == row) }
        #expect(store.unread.map(\.id) == Array(keys.dropFirst()))
        #expect(store.visibleUnreadKeys == Set(keys.dropFirst()))
        await store.refresh()
        #expect(sorts == 2)
        await a.setPage(try NoticeTestData.page([]))
        await store.refresh()
        #expect(sorts == 3)
        #expect(store.notice(.init(computer: "a", noticeID: 1)) == nil)
        #expect(store.notice(.init(computer: "b", noticeID: 1))?.notice == first)
        #expect(store.notices.map(\.id) == [keys[0], keys[3]])
    }

    @Test func advancingAnOpaqueCursorOnlyPublishesWhenPaginationEnds() async throws {
        let row = try NoticeTestData.row()
        let client = NoticeTestClient(page: try NoticeTestData.page([row], cursor: "next"))
        try await client.setCursorPage(NoticeTestData.page([row], cursor: "last"), cursor: "next")
        try await client.setCursorPage(NoticeTestData.page([row]), cursor: "last")
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()

        let callbacks = LockedValue(0)
        withObservationTracking {
            _ = store.notices
            _ = store.hasMore
        } onChange: {
            callbacks.withLock { $0 += 1 }
        }

        await store.loadMore()
        #expect(store.hasMore)
        #expect(callbacks.withLock { $0 } == 0, "changing an opaque cursor shouldn't invalidate the list")

        await store.loadMore()
        #expect(!store.hasMore)
        #expect(callbacks.withLock { $0 } == 1, "the end of pagination must still invalidate the list")
        let calls = await client.calls
        #expect(calls.map { $0.1["cursor"] as? String } == [nil, "next", "last"])
    }

    @Test func inFlightOpenHidesOnlyItsDotAndFailureRestoresIt() async throws {
        let client = NoticeHeldReadClient(page: try NoticeTestData.page([NoticeTestData.row()]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        let key = NoticeKey(computer: "a", noticeID: 1)
        let opening = Task { await store.open(key) }
        await client.waitForRead()
        #expect(store.notice(key)?.notice.isUnread == true)
        #expect(store.unread.count == 1)
        #expect(!store.showsUnread(key))
        #expect(!store.visibleUnreadKeys.contains(key))
        await client.failRead()
        await opening.value
        #expect(store.showsUnread(key))
        #expect(store.visibleUnreadKeys == [key])
        #expect(store.sentence == nil)
    }

    @Test func lazyCardsKeepEagerHeightsAndSpacing() async throws {
        let (store, model) = try await fixture(count: 3)
        let now = Date(timeIntervalSince1970: 1_000)
        let window = try host(model, now: now)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let list = try #require(window.rootViewController as? AttentionListController)
        let frames = list.visibleNoticeFramesForTesting
        #expect(frames.count == 3)
        var expectedY: CGFloat = 12
        let width = window.bounds.width - 32
        let scale = window.traitCollection.displayScale
        func pixels(_ frame: CGRect) -> [CGFloat] {
            [frame.minX, frame.minY, frame.width, frame.height].map { ($0 * scale).rounded() }
        }
        for row in store.notices {
            let expected = NoticeRowLayout(content: NoticeCard(row: row, model: model, now: now, unread: true),
                                           width: width, disabled: false, actions: nil)
            #expect(frames[row.id].map(pixels) == pixels(CGRect(x: 16, y: expectedY, width: width, height: expected.height)))
            expectedY += expected.height + 12
        }
    }

    @Test func identicalRenderingDoesNotConfigureRowsOrApplySnapshots() async throws {
        let (store, model) = try await fixture(count: 200)
        let window = try host(model)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let list = try #require(window.rootViewController as? AttentionListController)
        let snapshots = list.snapshotsApplied
        let configurations = list.rowsConfigured
        #expect(snapshots > 0)
        #expect(configurations > 0 && configurations < 200)
        await store.refresh()
        list.refresh()
        list.updateClock()
        window.layoutIfNeeded()
        #expect(list.snapshotsApplied == snapshots)
        #expect(list.rowsConfigured == configurations)
    }

    @Test func reopenedNoticesReuseMeasurementsUntilTheDisplayedAgeChanges() async throws {
        let (_, model) = try await fixture(count: 12)
        func open(at time: TimeInterval) throws -> (Int, [String]) {
            let window = try host(model, now: Date(timeIntervalSince1970: time))
            defer { window.isHidden = true; window.rootViewController = nil }
            window.layoutIfNeeded()
            let list = try #require(window.rootViewController as? AttentionListController)
            return (list.rowMeasurementsForTesting, UIKitComparison.accessibility(in: window).compactMap(\.label))
        }
        let (first, original) = try open(at: 100)
        let (repeatOpen, repeated) = try open(at: 110)
        let (aged, updated) = try open(at: 120)
        #expect(first == 12)
        #expect(repeatOpen == 0)
        #expect(aged == 12)
        #expect(original.contains("1 min ago"))
        #expect(original == repeated)
        #expect(updated.contains("2 min ago"))
        #expect(!updated.contains("1 min ago"))
    }

    // Timing is opt-in so ordinary filtered runs only exercise deterministic assertions.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOTICE_BENCHMARK"] == "1"))
    func releaseLayoutAndLookupBenchmark() async throws {
        for count in [500, 1_000] {
            let (store, model) = try await fixture(count: count)
            let start = CACurrentMediaTime()
            let host = try host(model)
            host.layoutIfNeeded()
            let first = CACurrentMediaTime() - start
            let refreshStart = CACurrentMediaTime()
            await store.refresh()
            // Give Observation's scheduled view update a turn, as it gets in the app.
            try await Task.sleep(for: .milliseconds(1))
            host.layoutIfNeeded()
            let refresh = CACurrentMediaTime() - refreshStart
            let rows = store.notices
            let lookupStart = CACurrentMediaTime()
            var unread = 0
            for row in rows where store.showsUnread(row.id) { unread += 1 }
            let lookup = CACurrentMediaTime() - lookupStart
            #expect(unread == count)
            print(String(format: "NOTICE_BENCH rows=%d first_layout_ms=%.3f unchanged_refresh_layout_ms=%.3f all_lookups_ms=%.3f per_row_us=%.3f",
                         count, first * 1_000, refresh * 1_000, lookup * 1_000, lookup * 1_000_000 / Double(count)))
            host.isHidden = true
            host.rootViewController = nil
        }
    }

    private func fixture(count: Int) async throws -> (NoticeStore, AttentionModel) {
        let rows = try (1...count).map { try NoticeTestData.row(id: Int64($0), updated: Int64($0)) }
        let client = NoticeTestClient(page: try NoticeTestData.page(rows))
        let store = NoticeStore(computers: [.init(id: "fixture", client: client)])
        await store.refresh()
        let defaults = try #require(UserDefaults(suiteName: "NoticeSnapshot.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        model.notices = store
        model.unreadNoticeCount = count
        model.tab = .notices
        return (store, model)
    }

    private func host(_ model: AttentionModel, now: Date = Date(timeIntervalSince1970: 1_000)) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = AttentionListController(model: model, clock: .init(now: { now }, sleep: { _ in
            try await Task.sleep(for: .seconds(600))
        }), open: { _ in }, openAgent: { _ in })
        window.makeKeyAndVisible()
        window.setNeedsLayout()
        return window
    }
}

private actor NoticeHeldReadClient: ManagementClient {
    let page: Data
    private var heldRead: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    init(page: Data) { self.page = page }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.noticeRead.rawValue else { return page }
        await withCheckedContinuation { heldRead = $0; arrival?.resume(); arrival = nil }
        throw CancellationError()
    }

    func waitForRead() async {
        if heldRead != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func failRead() { heldRead?.resume(); heldRead = nil }
}
