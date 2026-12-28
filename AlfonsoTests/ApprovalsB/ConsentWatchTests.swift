import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Cingulate's card watch samples (cingulate tag `consent-watch-pending-v1`),
/// read from their source folder rather than the test bundle.
private enum ConsentWatchVectors {
    static let root = TestFolders.fixtures
        .appendingPathComponent("consent-watch-pending-v1")

    static func data(_ file: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(file))
    }

    static func object(_ file: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data(file)) as! [String: Any]
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct ConsentWatchVectorTests {
    @Test func theSamplesMatchTheirManifest() throws {
        let manifest = try ConsentWatchVectors.data("SHA256SUMS")
        #expect(ConsentWatchVectors.digest(manifest) == "034af23b7f1787a528e12ee10ea7b87f71b59f35b1322704fff65bdb5019e6ee")
        var listed: [String: String] = [:]
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            listed[String(try #require(parts.last))] = String(parts[0])
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: ConsentWatchVectors.root.path))
        #expect(actual == Set(listed.keys).union(["SHA256SUMS"]))
        #expect(listed.count == 16)
        for (name, digest) in listed {
            #expect(ConsentWatchVectors.digest(try ConsentWatchVectors.data(name)) == digest, "\(name) changed")
        }
    }

    /// Every item Cingulate serves is one the phone knows, so none closes the
    /// watch as unreadable.
    @Test func everyServedItemIsAKnownNotice() throws {
        let expected = [
            "live-01-reread.json": ConsentWatchNotice.reread,
            "live-02-created.json": ConsentWatchNotice.changed,
            "live-03-answered.json": ConsentWatchNotice.changed,
            "live-04-created.json": ConsentWatchNotice.changed,
            "live-05-withdrawn.json": ConsentWatchNotice.changed,
            "live-06-pruned.json": ConsentWatchNotice.removed,
            "live-07-pruned.json": ConsentWatchNotice.removed,
            "replay-01.json": ConsentWatchNotice.removed,
            "replay-02.json": ConsentWatchNotice.removed,
            "oversized-reread.json": ConsentWatchNotice.reread,
            "stale-cursor-reread.json": ConsentWatchNotice.reread,
        ]
        for (file, type) in expected {
            let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: ConsentWatchVectors.data(file))
            #expect(notice.type == type, "\(file)")
            #expect(ConsentWatchNotice.known.contains(notice.type), "\(file)")
        }
    }

    /// The card watch's notices pass through without key conversion, as the
    /// card reads do.
    @Test func theCardWatchIsServedVerbatimByCingulate() {
        let watch = FedOperation.consentWatchPending.rawValue
        #expect(FedManagementClient.moduleOverrides[watch] == "cingulate")
        #expect(FedManagementClient.verbatimReplyOperations.contains(watch))
    }
}

/// One watch the store opened: the operation and the names of every field in
/// its body.
private struct CardWatchOpen: Equatable, Sendable {
    let method: String
    let keys: [String]
    let features: [String]?
}

/// A computer whose Cingulate serves the pending cards and the card watch:
/// each open takes the next scripted outcome queued, a watch or a refusal, and
/// is refused when none is.
private actor CardComputer: ManagementClient {
    private var cards: [[String: Any]] = []
    private var revision = 1
    private var queued: [Result<ScriptedWatch, ManagementWatchEnd>] = []
    private(set) var listReads = 0
    private var failingReads = 0
    private(set) var watchOpens: [CardWatchOpen] = []

    /// Adds a card given as its JSON object, the bytes Cingulate serves.
    func add(_ card: Data) throws {
        cards.append(try JSONSerialization.jsonObject(with: card) as! [String: Any])
        revision += 1
    }

    func queue(_ watch: ScriptedWatch) { queued.append(.success(watch)) }

    /// The next `count` reads of the list fail, as while Approvals starts.
    func failReads(_ count: Int) { failingReads = count }

    func queueRefusal(_ reason: String) { queued.append(.failure(ManagementWatchEnd(reason: reason))) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.consentListPending.rawValue else {
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
        listReads += 1
        if failingReads > 0 {
            failingReads -= 1
            throw ManagementCallError(message: "still starting")
        }
        return try JSONSerialization.data(withJSONObject: ["revision": "rev-\(revision)", "records": cards])
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        watchOpens.append(CardWatchOpen(
            method: method, keys: params.keys.sorted(),
            features: params[ElicitationWireKeys.paramClientFeatures] as? [String]))
        guard !queued.isEmpty else { throw ManagementWatchEnd(reason: "not_watch") }
        return try queued.removeFirst().get()
    }
}

@MainActor
struct ConsentWatchStoreTests {
    private static func createdCard() throws -> Data {
        try JSONSerialization.data(withJSONObject: ConsentWatchVectors.object("live-02-created.json")["card"]!)
    }

    private static func notice(_ file: String) throws -> ManagementWatchEvent {
        .notice(try ConsentWatchVectors.data(file))
    }

    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        await WatchTestSupport.eventually(condition)
    }

    /// The watch opens without a resume point and declares the card features
    /// the reads declare. A notice is a hint: it starts a read of that
    /// computer's cards at once, and the read brings the new card.
    @Test func aNoticeReadsThatComputersCardsAtOnce() async throws {
        let computer = CardComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        #expect(await computer.watchOpens == [CardWatchOpen(
            method: FedOperation.consentWatchPending.rawValue, keys: [ElicitationWireKeys.paramClientFeatures],
            features: CingulateClientFeatures.declared)])

        try await computer.add(Self.createdCard())
        watch.send(try Self.notice("live-02-created.json"))
        #expect(await eventually { store.pending.map(\.elicitationID) == ["el_1"] })
        #expect(await computer.listReads == 2)
        task.cancel()
        await task.value
    }

    /// A notice's card carries the computer's time, which counts from when the
    /// notice arrived.
    @Test func aNoticeSetsTheComputersClock() async throws {
        let computer = CardComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let steady = ContinuousClock.now
        let store = ElicitationStore(clients: [computer], dispatchNow: { steady }, noticeReadGap: .zero)
        await store.refresh()
        let task = Task { await store.runWatches() }
        let recorded = try ServedTimeSamplesTestsHelpers.object("phone-consent")
        watch.send(WatchTestSupport.notice(try #require(recorded["watch_item"] as? [String: Any])))
        #expect(await eventually { store.servesTime(0) })
        #expect(store.nowMillis(for: 0) == 10_000)
        task.cancel()
        await task.value
    }

    /// Card notices on one computer start reads at least the gap apart, here
    /// one second: a notice a moment after a read waits for the gap, then one
    /// read covers it.
    @Test func cardNoticesSoonerThanTheGapShareOneRead() async throws {
        let computer = CardComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let store = ElicitationStore(clients: [computer], noticeReadGap: .seconds(1))
        await store.refresh()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        watch.send(try Self.notice("live-02-created.json"))
        #expect(await eventually { await computer.listReads == 2 }, "the first notice didn't read at once")
        watch.send(try Self.notice("live-02-created.json"))
        watch.send(try Self.notice("live-02-created.json"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await computer.listReads == 2, "a notice a moment after a read wasn't paced")
        #expect(await eventually { await computer.listReads == 3 }, "the paced read never came")
        task.cancel()
        await task.value
    }

    /// While a computer's watch is open, the regular poll skips that computer,
    /// because the watch's notices start its reads; a fresh refresh still
    /// reads it.
    @Test func thePollLeavesAWatchedComputerToItsNotices() async throws {
        let computer = CardComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        let task = Task { await store.runWatches() }
        watch.send(try Self.notice("live-01-reread.json"))
        #expect(await eventually { await computer.listReads == 2 })

        await store.refresh(fresh: false)
        await WatchTestSupport.settle()
        #expect(await computer.listReads == 2, "the poll read a computer whose watch is open")
        await store.refresh(fresh: true)
        #expect(await computer.listReads == 3)
        task.cancel()
        await task.value
    }

    /// After a restart, Approvals says once that the list has to be read. A
    /// read that comes too early mustn't be the last one: the watch stays open
    /// and says nothing more.
    @Test func aFailedReadUnderAnOpenWatchIsMadeAgainByThePoll() async throws {
        let computer = CardComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        try await computer.add(Self.createdCard())
        await computer.failReads(1)
        watch.send(try Self.notice("live-01-reread.json"))
        #expect(await eventually { await computer.listReads == 2 })
        await WatchTestSupport.settle()
        #expect(store.pending.isEmpty)

        await store.refresh(fresh: false)
        #expect(store.pending.map(\.elicitationID) == ["el_1"])
        await store.refresh(fresh: false)
        await WatchTestSupport.settle()
        #expect(await computer.listReads == 3, "a read that worked leaves the computer to its notices again")
        task.cancel()
        await task.value
    }

    /// An item of a type the phone doesn't know closes the watch without a
    /// read, and the poll reads that computer again.
    @Test func anUnknownItemClosesTheWatchAndThePollReadsAgain() async throws {
        let computer = CardComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        watch.send(WatchTestSupport.notice(["type": "snapshot"]))
        #expect(await eventually { watch.cancelCalled })
        await WatchTestSupport.settle()
        #expect(await computer.listReads == 1)

        // The store hears of the watch's end a moment after the watch itself.
        #expect(await eventually { await store.refresh(fresh: false); return await computer.listReads == 2 },
                "the poll left a closed watch's computer unread")
        task.cancel()
        await task.value
    }

    /// A newer run's watch can open before an older run's watch on the same
    /// computer has closed, as when the home screen is rebuilt. The older
    /// watch closing leaves the computer watched, so the poll still leaves it
    /// to the newer watch's notices.
    @Test func anOlderWatchClosingLeavesANewerOneInChargeOfThePoll() async throws {
        let computer = CardComputer()
        await computer.queue(ScriptedWatch())
        await computer.queue(ScriptedWatch())
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        let older = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        let newer = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 2 })
        older.cancel()
        await older.value
        let reads = await computer.listReads
        await store.refresh(fresh: false)
        await WatchTestSupport.settle()
        #expect(await computer.listReads == reads, "the poll read a computer whose newer watch is open")
        newer.cancel()
        await newer.value
    }

    /// The older run's ending also leaves the newer run's loop in place, so a
    /// read the computer answers still reopens the newer run's watch.
    @Test func anEndingRunLeavesANewerRunsCardWatchAlone() async throws {
        let computer = CardComputer()
        await computer.queue(ScriptedWatch())
        await computer.queueRefusal(ManagementWatchEnd.sessionLost)
        await computer.queue(ScriptedWatch())
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        let older = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        let newer = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 2 })
        older.cancel()
        await older.value
        await store.refresh(fresh: false)
        #expect(await eventually { await computer.watchOpens.count == 3 },
                "the older run's ending dropped the newer run's card watch")
        newer.cancel()
        await newer.value
    }

    /// A watch that couldn't open for want of a session waits for its computer
    /// to answer again: the next read of that computer's cards reopens it.
    @Test func aComputerThatAnswersAgainReopensItsCardWatch() async throws {
        let computer = CardComputer()
        await computer.queueRefusal(ManagementWatchEnd.sessionLost)
        await computer.queue(ScriptedWatch())
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        let task = Task { await store.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        await WatchTestSupport.settle()
        #expect(await computer.watchOpens.count == 1, "the watch reopened before its computer answered")

        await store.refresh(fresh: false)
        #expect(await eventually { await computer.watchOpens.count == 2 },
                "a read its computer answered didn't reopen the card watch")
        task.cancel()
        await task.value
    }
}
