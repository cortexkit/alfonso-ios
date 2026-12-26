import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The prefrontal service's watch samples (git tag `phone-watch-v1.11` in the
/// prefrontal repository, where the prefrontal service is built), one
/// folder per operation, read from their source folder rather than the test
/// bundle.
enum CoreWatchVectors {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-watch-v1")

    static func data(_ file: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(file))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct CoreWatchVectorTests {
    @Test func theSamplesMatchTheirManifest() throws {
        let manifest = try CoreWatchVectors.data("SHA256SUMS")
        #expect(CoreWatchVectors.digest(manifest) == "4ee046038fa39ec3f9283c566560d40d81c83e1519e0cc1c1356ed808d908ae3")
        var listed: [String: String] = [:]
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            listed[String(try #require(parts.last))] = String(parts[0])
        }
        // Every file below the folder, as a path from it. The operation
        // folders' names contain dots, so files are told from folders by
        // asking the file system.
        let files = try FileManager.default.subpathsOfDirectory(atPath: CoreWatchVectors.root.path).filter { path in
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(
                atPath: CoreWatchVectors.root.appendingPathComponent(path).path, isDirectory: &isFolder)
            return exists && !isFolder.boolValue
        }
        #expect(Set(files) == Set(listed.keys).union(["SHA256SUMS", "README.md", "session.transcript_watch/README.md"]))
        #expect(listed.count == 44)
        for (name, digest) in listed {
            #expect(CoreWatchVectors.digest(try CoreWatchVectors.data(name)) == digest, "\(name) changed")
        }
    }

    /// Every notice the prefrontal service's list watches send is a kind the phone
    /// knows, so none closes a watch as unreadable.
    @Test(arguments: [
        "ask.watch_pending_for_user/changes.json": CoreListWatchNotice.changes,
        "ask.watch_pending_for_user/terminal.json": CoreListWatchNotice.changes,
        "ask.watch_pending_for_user/resync.json": CoreListWatchNotice.resync,
        "ask.watch_pending_for_user/oversize-resync.json": CoreListWatchNotice.resync,
        "board.versions_watch/full.json": CoreListWatchNotice.changes,
        "board.versions_watch/changes.json": CoreListWatchNotice.changes,
        "board.versions_watch/error-entry.json": CoreListWatchNotice.changes,
        "board.versions_watch/refused-entry.json": CoreListWatchNotice.changes,
        "rooms.watch_for_user/changes.json": CoreListWatchNotice.changes,
        "rooms.watch_for_user/removed.json": CoreListWatchNotice.changes,
        "rooms.watch_for_user/resync.json": CoreListWatchNotice.resync,
        "rooms.watch_for_user/oversize-resync.json": CoreListWatchNotice.resync,
        "rooms.posts_watch/changes.json": CoreListWatchNotice.changes,
        "rooms.posts_watch/resync-oversize.json": CoreListWatchNotice.resync,
    ])
    func everyListNoticeIsAKnownKind(file: String, kind: String) throws {
        let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: CoreWatchVectors.data(file))
        #expect(notice.kind == kind)
        #expect(notice.isKnown)
    }

    @Test func aNoticeOfAnotherKindIsNotKnown() throws {
        let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: Data(#"{"kind":"snapshot"}"#.utf8))
        #expect(!notice.isKnown)
    }

    /// The room list rows a `rooms.watch_for_user` notice carries decode
    /// through the list row, with the additive unread and mention counts the
    /// phone shows. A notice stays a hint: the test reads the row the notice
    /// carries, as the next list read serves it.
    @Test(arguments: [
        "rooms.watch_for_user/changes.json",
        "rooms.watch_for_user/removed.json",
    ])
    func theRoomListWatchRowsCarryUnreadAndMentionCounts(file: String) throws {
        let object = try #require(
            try JSONSerialization.jsonObject(with: CoreWatchVectors.data(file)) as? [String: Any])
        let rows = try #require((object["changed"] as? [[String: Any]])?.compactMap { $0["row"] })
        #expect(!rows.isEmpty)
        for row in rows {
            let data = try JSONSerialization.data(withJSONObject: row)
            let decoded = try JSONDecoder().decode(RoomsListRow.self, from: data)
            #expect(decoded.unreadCount == 0)
            #expect(decoded.mentionCount == 0)
        }
    }

    /// The asks watch goes to the prefrontal service and its notices keep their keys
    /// as served, as the asks reads do: a form's answers are keyed by question
    /// id.
    @Test func theAsksWatchIsServedVerbatimByTheCoreService() {
        let watch = FedOperation.askWatchPendingForUser.rawValue
        #expect(FedManagementClient.moduleOverrides[watch] == nil)
        #expect(FedManagementClient.verbatimReplyOperations.contains(watch))
        #expect(FedManagementClient.moduleOverrides[FedOperation.fleetStatusWatch.rawValue] == nil)
    }
}

/// A computer whose prefrontal service serves pending asks and the asks watch: each
/// open takes the next scripted outcome queued, a watch or a refusal, and is
/// refused when none is.
private actor AskComputer: ManagementClient {
    private var queued: [Result<ScriptedWatch, ManagementWatchEnd>] = []
    private(set) var listReads = 0
    private(set) var watchOpens: [[String]] = []
    private var holdsLists = false
    private var nextListFails = false

    func queue(_ watch: ScriptedWatch) { queued.append(.success(watch)) }

    func queueRefusal(_ reason: String) { queued.append(.failure(ManagementWatchEnd(reason: reason))) }

    func holdLists(_ hold: Bool) { holdsLists = hold }

    func failNextList() { nextListFails = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.askListPendingForUser.rawValue else {
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
        listReads += 1
        if nextListFails {
            nextListFails = false
            throw URLError(.networkConnectionLost)
        }
        if holdsLists { try await Task.sleep(for: .seconds(60)) }
        return Data(#"{"asks":[]}"#.utf8)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.askWatchPendingForUser.rawValue else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
        watchOpens.append(params.keys.sorted())
        guard !queued.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        return try queued.removeFirst().get()
    }
}

@MainActor
struct AskWatchTests {
    @Test func aFailedWatchHintKeepsTheFallbackReadOwedUntilSuccess() async throws {
        let computer = AskComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .zero)
        await engine.refresh()
        let watching = Task { await engine.runWatches() }
        defer { watching.cancel() }
        #expect(await eventually { await computer.watchOpens == [["clientFeatures"]] })

        await computer.failNextList()
        watch.send(try Self.notice("ask.watch_pending_for_user/changes.json"))
        #expect(await eventually { engine.computerStates[0] == .failed })

        _ = await engine.readPendingAsks(fresh: false)
        #expect(await computer.listReads == 3, "the failed hint must retry while the watch is still open")
        #expect(engine.computerStates[0] == .answered)
        _ = await engine.readPendingAsks(fresh: false)
        #expect(await computer.listReads == 3, "covered computers should not keep polling after recovery")
        #expect(!watch.readerStopped)
        watching.cancel()
        await watching.value
    }

    @Test func anUnreadWatchedComputerPreventsGlobalAskReconciliation() async {
        let a = AskComputer()
        let b = AskComputer()
        await b.holdLists(true)
        let watch = ScriptedWatch()
        await b.queue(watch)
        let model = ProjectsViewModel(client: a, computerClients: [a, b])
        var inputs: [PendingAsks] = []
        model.captureReconciliationForTesting = { pending, _ in inputs.append(pending) }
        let watching = Task { await model.askEngine.runWatches() }
        defer { watching.cancel() }
        #expect(await eventually { await b.watchOpens == [["clientFeatures"]] })
        await WatchTestSupport.settle()

        let polling = model.startPolling(sleep: { _ in try? await Task.sleep(for: .seconds(600)) })
        #expect(await eventually { inputs.count == 1 })
        #expect(inputs == [.unavailable], "the unread computer's notifications would be cleared by a partial list")
        model.stopPolling()
        await polling.value

        await b.holdLists(false)
        await model.refresh()
        #expect(inputs.last == .known([]), "a successful empty list from both computers can reconcile")
        watching.cancel()
        await watching.value
    }

    @Test func anOpenWatchWithoutItsFirstListIsNotAnEmptySuccess() async throws {
        let computer = AskComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .zero)
        let task = Task { await engine.runWatches() }
        #expect(await eventually { await computer.watchOpens == [["clientFeatures"]] })
        await WatchTestSupport.settle()

        await computer.failNextList()
        let unread = await engine.readPendingAsks(fresh: false)
        if case .success = unread { Issue.record("an unread computer was reported as an empty success") }
        #expect(await computer.listReads == 1, "an open watch without a baseline must still try the list")

        let read = try await engine.readPendingAsks(fresh: false).get()
        #expect(read.asks.isEmpty)
        #expect(read.coveredComputers == [0])
        task.cancel()
        await task.value
    }

    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        await WatchTestSupport.eventually(condition)
    }

    private static func notice(_ file: String) throws -> ManagementWatchEvent {
        .notice(try CoreWatchVectors.data(file))
    }

    /// The watch opens without a cursor. A notice is a hint: a `resync` and a
    /// `changes` notice each start one read of that computer's asks.
    @Test func eachNoticeReadsThatComputersAsksAtOnce() async throws {
        let computer = AskComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .zero)
        await engine.refresh()
        let task = Task { await engine.runWatches() }
        #expect(await eventually { await computer.watchOpens == [["clientFeatures"]] }, "the watch didn't open, or with other parameters than the list")

        watch.send(try Self.notice("ask.watch_pending_for_user/resync.json"))
        #expect(await eventually { await computer.listReads == 2 }, "a resync didn't read the asks")
        watch.send(try Self.notice("ask.watch_pending_for_user/changes.json"))
        #expect(await eventually { await computer.listReads == 3 }, "a change didn't read the asks")
        task.cancel()
        await task.value
    }

    /// Asks notices on one computer start reads at least the gap apart, here
    /// one second: a notice a moment after a read waits for the gap, then one
    /// read covers it.
    @Test func asksNoticesSoonerThanTheGapShareOneRead() async throws {
        let computer = AskComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .seconds(1))
        await engine.refresh()
        let task = Task { await engine.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        watch.send(try Self.notice("ask.watch_pending_for_user/resync.json"))
        #expect(await eventually { await computer.listReads == 2 }, "the first notice didn't read at once")
        watch.send(try Self.notice("ask.watch_pending_for_user/changes.json"))
        watch.send(try Self.notice("ask.watch_pending_for_user/changes.json"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await computer.listReads == 2, "a notice a moment after a read wasn't paced")
        #expect(await eventually { await computer.listReads == 3 }, "the paced read never came")
        task.cancel()
        await task.value
    }

    /// While a computer's watch is open, the regular poll skips it, because
    /// the watch's notices start its reads; a fresh refresh still reads it.
    @Test func thePollLeavesAComputerWithAnOpenAsksWatchToItsNotices() async throws {
        let computer = AskComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .zero)
        await engine.refresh()
        let task = Task { await engine.runWatches() }
        watch.send(try Self.notice("ask.watch_pending_for_user/resync.json"))
        #expect(await eventually { await computer.listReads == 2 })

        _ = await engine.readPendingAsks(fresh: false)
        await WatchTestSupport.settle()
        #expect(await computer.listReads == 2, "the poll read a computer whose asks watch is open")
        await engine.refresh(fresh: true)
        #expect(await computer.listReads == 3)
        task.cancel()
        await task.value
    }

    /// A notice of a kind the phone doesn't know closes the watch without a
    /// read, and the poll reads that computer again.
    @Test func anUnknownNoticeClosesTheAsksWatchAndThePollReadsAgain() async throws {
        let computer = AskComputer()
        let watch = ScriptedWatch()
        await computer.queue(watch)
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .zero)
        await engine.refresh()
        let task = Task { await engine.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        watch.send(WatchTestSupport.notice(["kind": "snapshot"]))
        #expect(await eventually { watch.cancelCalled })
        await WatchTestSupport.settle()
        #expect(await computer.listReads == 1)

        _ = await engine.readPendingAsks(fresh: false)
        #expect(await computer.listReads == 2, "the poll left a closed watch's computer unread")
        task.cancel()
        await task.value
    }

    /// A watch that couldn't open because no session was available waits for
    /// its computer to answer again: the next asks read that computer answers
    /// reopens the watch.
    @Test func aComputerThatAnswersAgainReopensItsAsksWatch() async throws {
        let computer = AskComputer()
        await computer.queueRefusal(ManagementWatchEnd.sessionLost)
        await computer.queue(ScriptedWatch())
        let engine = AskListViewModel(clients: [computer], noticeReadGap: .zero)
        let task = Task { await engine.runWatches() }
        #expect(await eventually { await computer.watchOpens.count == 1 })
        await WatchTestSupport.settle()
        #expect(await computer.watchOpens.count == 1, "the watch reopened before its computer answered")

        _ = await engine.readPendingAsks(fresh: false)
        #expect(await eventually { await computer.watchOpens.count == 2 },
                "a read its computer answered didn't reopen the asks watch")
        task.cancel()
        await task.value
    }
}
