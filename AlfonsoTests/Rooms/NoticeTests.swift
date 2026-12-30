import Foundation
import Testing
import SubcFed
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Holds every notice list read until the test answers it, in any order.
private actor HeldNoticeListClient: ManagementClient {
    private var held: [Int: CheckedContinuation<Data, any Error>] = [:]
    private(set) var listReads = 0
    private(set) var markedRead = 0
    private let confirmsReading: Bool

    init(confirmsReading: Bool = true) { self.confirmsReading = confirmsReading }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.noticeList.rawValue else {
            if !confirmsReading { throw FedFailure.indeterminateMutation }
            markedRead += 1
            return Data(#"{"id":1,"state":"read"}"#.utf8)
        }
        listReads += 1
        let read = listReads
        return try await withCheckedThrowingContinuation { held[read] = $0 }
    }

    func answer(_ read: Int, _ result: Result<Data, any Error>) {
        held.removeValue(forKey: read)?.resume(with: result)
    }
}

/// A computer that reads one notice for each request, and finds none in a request that names a moment.
private actor OlderNoticeComputer: ManagementClient {
    private var page: [String: Any]
    private(set) var asked: [[String: Int64]] = []

    init(_ page: Data) throws { self.page = try #require(JSONSerialization.jsonObject(with: page) as? [String: Any]) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.noticeRead.rawValue else { return try JSONSerialization.data(withJSONObject: page) }
        asked.append(params.compactMapValues { $0 as? Int64 })
        var rows = try #require(page["notices"] as? [[String: Any]])
        guard let id = params["noticeId"] as? Int64, let row = rows.firstIndex(where: { $0["id"] as? Int64 == id }) else {
            throw ManagementCallError(message: "", code: "notice.not_found", detail: nil)
        }
        rows[row]["state"] = "read"
        page["notices"] = rows
        return try JSONSerialization.data(withJSONObject: ["id": id, "state": "read"] as [String: Any])
    }
}

@Suite @MainActor struct NoticeTests {
    @Test func producerSayRowsKeepMessagePresenceOnListsAndWatch() throws {
        let body = try SayNoticeTestData.decodeList(SayNoticeTestData.listReply())
        let page = try JSONDecoder().decode(NoticePage.self, from: body)
        #expect(page.notices.map(\.id) == [1, 3, 2])
        #expect(page.notices.map(\.hasMessage) == [true, true, true])

        let watch = try #require(SayNoticeTestData.sample()["watch"] as? [String: Any])
        let changes = try #require(watch["changes"] as? [[String: Any]])
        let watchPages = try changes.flatMap { change in
            try JSONDecoder().decode(UserNoticeWatchHint.self, from: NoticeTestData.bytes(change)).changed?.map(\.row) ?? []
        }
        #expect(watchPages.map { $0.notices.count } == [1, 2, 3, 3, 3])
        let unmarkedIDs = watchPages.flatMap(\.notices).filter { !$0.hasMessage }.map(\.id)
        #expect(unmarkedIDs.isEmpty)

        let notifyReply = try #require(NoticeTestData.samples().first?["reply"])
        let notifyBody = try FedManagementClient.decodeReply(body: NoticeTestData.bytes(notifyReply), method: "notice.list")
        let notifyPage = try JSONDecoder().decode(NoticePage.self, from: notifyBody)
        #expect(notifyPage.notices.map(\.hasMessage) == [false])
        #expect(try NoticeTestData.labeledSystemNotice().hasMessage == false)
    }

    /// Any non-null `message` marks a say notice, whatever it holds; a null one
    /// is treated as absent, so a notify row never loses its title to it.
    @Test func messagePresenceDoesNotDependOnItsContents() throws {
        var reply = try SayNoticeTestData.listReply()
        let rows = try #require(reply["notices"] as? [[String: Any]])
        let contents: [Any] = [["futureField": [1, 2]], "bad locator", NSNull()]
        reply["notices"] = zip(rows, contents).map { source, message in
            var row = source
            row["message"] = message
            return row
        }
        let page = try JSONDecoder().decode(NoticePage.self, from: SayNoticeTestData.decodeList(reply))
        #expect(page.notices.map(\.id) == [1, 3, 2])
        #expect(page.notices.map(\.hasMessage) == [true, true, false])
    }

    @Test func producerRequestsAndRepliesUseRealWireBuildingAndDecoders() throws {
        let samples = try NoticeTestData.samples()
        #expect(samples.count >= 15)
        var codes = Set<String>()
        var methods = Set<String>()
        for sample in samples {
            let request = try #require(sample["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            let params = try #require(request["params"] as? [String: Any])
            let operation = try #require(FedOperation(rawValue: method))
            methods.insert(method)
            var typed: NoticeRequest?
            switch operation {
            case .noticeList: typed = .list(limit: params["limit"] as? Int, cursor: params["cursor"] as? String)
            case .noticeRead:
                if let moment = (params["throughMs"] as? NSNumber)?.int64Value { typed = .readAll(throughMs: moment) }
                else if let id = params["noticeId"] as? Int64 { typed = .read(id) }
            case .noticeDismiss: typed = .dismiss(try #require(params["noticeId"] as? Int64))
            case .noticeUnmute: typed = .unmute(try #require(params["muteId"] as? Int64))
            case .noticeMute:
                if let scope = (params["scope"] as? String).flatMap(NoticeMuteScope.init),
                   let duration = (params["duration"] as? String).flatMap(NoticeMuteDuration.init) {
                    typed = .mute(try #require(params["noticeId"] as? Int64), scope, duration)
                }
            default: Issue.record("unexpected producer operation")
            }
            let raw: [String: any Sendable] = params.mapValues { value in
                if let value = value as? String { return value }
                return (value as? NSNumber)?.int64Value ?? 0
            }
            let wire = try FedManagementClient.wireParams(typed?.params ?? raw, harness: "must-not-leak",
                                                         sessionID: "must-not-leak", callerDirectory: "/must-not-leak", method: method)
            #expect(try wire.jsonData() == NoticeTestData.bytes(params))
            #expect(FedManagementClient.identityFreeOperations.contains(method))
            let reply = try NoticeTestData.bytes(#require(sample["reply"]))
            do {
                let body = try FedManagementClient.decodeReply(body: reply, method: method)
                switch operation {
                case .noticeList:
                    let page = try JSONDecoder().decode(NoticePage.self, from: body)
                    #expect(!page.notices.isEmpty)
                case .noticeMute:
                    let mute = try JSONDecoder().decode(NoticeMute.self, from: body)
                    #expect(mute.muteId > 0)
                default:
                    #expect((try JSONSerialization.jsonObject(with: body) as? [String: Any]) != nil)
                }
            } catch {
                let expected = try #require((sample["reply"] as? [String: Any])?["error"] as? [String: Any])
                #expect(error.managementCode == expected["code"] as? String)
                if let code = error.managementCode { codes.insert(code) }
            }
        }
        #expect(methods == ["notice.list", "notice.read", "notice.dismiss", "notice.mute", "notice.unmute"])
        #expect(codes == ["notice.not_found", "notice.mute_invalid", "notice.cursor_invalid", "invalid_params"])
        let watch = NoticeRequest.watch
        let fixture = try NoticeTestData.object("notice-watch")
        let request = try #require(fixture["request"] as? [String: Any])
        #expect(watch.operation.rawValue == request["method"] as? String)
        let wire = try FedManagementClient.wireParams(watch.params, harness: "unused", sessionID: "unused", callerDirectory: "unused", method: watch.operation.rawValue)
        #expect(try wire.jsonData() == NoticeTestData.bytes(#require(request["params"])))
        let hints = [try #require(fixture["reply"])] + (try #require(fixture["changes"] as? [Any]))
        for hint in hints {
            #expect(try JSONDecoder().decode(UserNoticeWatchHint.self, from: NoticeTestData.bytes(hint)).isValid)
        }
    }

    @Test func fleetSamplesKeepComputerTotalsSeparateFromHeadCounts() throws {
        let samples = try #require(NoticeTestData.object("notice-fleet-watch")["replies"] as? [[String: Any]])
        var reducer = FleetStatusWatch()
        var totals: [Int] = []
        for (index, sample) in samples.enumerated() {
            // The recorder replaces string cursors with null. Restore only
            // that placeholder; count fields are replayed without alteration.
            var sample = sample; sample["cursor"] = "sample-\(index)"
            let applied = try reducer.apply(NoticeTestData.bytes(sample))
            let rows = try #require(applied)
            totals.append(try #require(reducer.unreadNoticeCount))
            if index == 1 { #expect(rows.first?.unreadNoticeCount == 1) }
            if index == 3 { #expect(rows.first?.unreadNoticeCount == 0) }
        }
        #expect(totals == [0, 1, 0, 1])
        var cache = AgentFleetJoinCache()
        let status = try NoticeTestData.bytes(["token": "t", "unchanged": false, "agents": [], "unreadNoticeCount": 4])
        _ = try cache.update(identity: .success(NoticeTestData.bytes(["incarnation": "i", "generation": 1, "token": "i", "unchanged": false, "agents": []])), residence: .success(status))
        #expect(cache.unreadNoticeCount == 4)
    }

    @Test func fleetUnreadTotalsCommitOnlyWithTheFinalFragment() throws {
        var reducer = FleetStatusWatch()
        _ = try reducer.apply(NoticeTestData.bytes(["kind": "resync", "cursor": "first", "final": true,
                                                   "agents": [], "unreadNoticeCount": 2]))
        let pending = try reducer.apply(NoticeTestData.bytes(["kind": "changes", "cursor": "next", "final": false,
                                                             "agents": [], "unreadNoticeCount": 5]))
        #expect(pending == nil)
        #expect(reducer.unreadNoticeCount == 2)
        _ = try reducer.apply(NoticeTestData.bytes(["kind": "changes", "cursor": "next", "final": true, "agents": []]))
        #expect(reducer.unreadNoticeCount == 5)
    }

    @Test func fleetCountsSumEveryComputerEvenWithoutAnAgentRow() async throws {
        let empty = try NoticeTestData.bytes(["locations": []])
        let a = NoticeTestClient(page: empty), b = NoticeTestClient(page: empty)
        let identity = try NoticeTestData.bytes(["incarnation": "i", "generation": 1, "token": "identity",
                                                "unchanged": false, "agents": []])
        for client in [a, b] { await client.enqueue(.agentFleetIdentity, .body(identity)) }
        try await a.enqueue(.fleetStatus, .body(NoticeTestData.bytes(["token": "a", "unchanged": false,
                                                               "agents": [], "unreadNoticeCount": 2])))
        try await b.enqueue(.fleetStatus, .body(NoticeTestData.bytes(["token": "b", "unchanged": false,
                                                               "agents": [], "unreadNoticeCount": 3])))
        let fleet = AgentFleetStore(clients: [a, b])
        _ = try await fleet.fetch()
        #expect(fleet.unreadNoticeCount == 5)
    }

    @Test func computersMergeWithoutCollidingIDsAndMutationsReturnToTheirOrigin() async throws {
        let a = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row(id: 1, updated: 10)]))
        let b = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row(id: 1, updated: 20)]))
        let store = NoticeStore(computers: [.init(id: "a", client: a), .init(id: "b", client: b)])
        await store.refresh()
        #expect(store.notices.map(\.id.computer) == ["b", "a"])
        #expect(store.unread.count == 2)
        await b.enqueue(.noticeRead, .body(Data(#"{"id":1,"state":"read"}"#.utf8)))
        await b.setPage(try NoticeTestData.page([NoticeTestData.row(id: 1, updated: 20, state: "read")]))
        await store.open(NoticeKey(computer: "b", noticeID: 1))
        #expect(await a.count(.noticeRead) == 0)
        #expect(await b.count(.noticeRead) == 1)
        #expect(store.unread.map(\.id.computer) == ["a"])
        #expect(store.opened?.computer == "b")
    }

    @Test func paginationAndRefreshRetainTheLoadedRange() async throws {
        let first = try NoticeTestData.page([NoticeTestData.row(id: 2, updated: 20)], cursor: "opaque-next")
        let second = try NoticeTestData.page([NoticeTestData.row(id: 1, updated: 10)])
        let client = NoticeTestClient(page: first)
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        #expect(store.hasMore)
        await client.enqueue(.noticeList, .body(second))
        await store.loadMore()
        #expect(store.notices.map(\.notice.id) == [2, 1])
        #expect(!store.hasMore)
        await client.enqueue(.noticeList, .body(first))
        await store.refresh()
        #expect(store.notices.map(\.notice.id) == [2, 1])
        let calls = await client.calls
        #expect(calls.count == 3 && calls.last?.1["cursor"] == nil)
    }

    @Test func quietNoticeRefreshesDoNotReplayTheArchivedCursorChain() async throws {
        let head = try NoticeTestData.page([NoticeTestData.row(id: 10, updated: 20)], cursor: "page-9")
        let client = NoticeTestClient(page: head)
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        for id in (1...9).reversed() {
            let page = try NoticeTestData.page([NoticeTestData.row(id: Int64(id), updated: Int64(id))],
                                               cursor: id > 1 ? "page-\(id - 1)" : nil)
            await client.setCursorPage(page, cursor: "page-\(id)")
            await store.loadMore()
        }
        #expect(store.notices.count == 10)
        let before = await client.count(.noticeList)
        for _ in 0..<3 { await store.refresh() }
        #expect(await client.count(.noticeList) - before == 3)
        #expect(store.notices.count == 10)
        #expect(store.notice(.init(computer: "a", noticeID: 1)) != nil)
    }

    @Test func anUpdatedNoticeCanBecomeUnreadAgainAfterOpening() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row()]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        let key = NoticeKey(computer: "a", noticeID: 1)
        await store.refresh()
        await client.enqueue(.noticeRead, .body(Data(#"{"id":1,"state":"read"}"#.utf8)))
        await client.setPage(try NoticeTestData.page([NoticeTestData.row(state: "read")]))
        await store.open(key)
        #expect(!store.showsUnread(key))
        await client.setPage(try NoticeTestData.page([NoticeTestData.row(updated: 100)]))
        await store.refresh()
        #expect(store.showsUnread(key))
    }

    @Test func tabCountsMatchTheirCategoriesAndTheBellKeepsAsksOut() async throws {
        let defaults = try #require(UserDefaults(suiteName: "NoticeTests.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        let rows = try [NoticeTestData.row(id: 1), NoticeTestData.row(id: 2), NoticeTestData.row(id: 3),
                        NoticeTestData.row(id: 4, state: "read")]
        let client = NoticeTestClient(page: try NoticeTestData.page(rows))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        model.notices = store
        model.otherAsks = [.init(source: .ask(requestID: "q"), question: "Question", options: [], isBlocking: false,
                                 isHardToUndo: false, raisedAtMs: 0)]
        model.askGroups = [.init(agentID: "ada", name: "Ada", items: [.init(source: .ask(requestID: "grouped"),
            question: "Another question", options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: 0)])]
        model.approvals = [.init(source: .consent(cardKey: "approval"), question: "Allow access?", options: [],
                                 isBlocking: false, isHardToUndo: false, raisedAtMs: 0)]
        model.unreadNoticeCount = 3
        #expect(model.count(for: .all) == 6)
        #expect(model.count(for: .all, accountCount: 2) == 8)
        #expect(model.count(for: .approvals) == 1)
        #expect(model.count(for: .asks) == 2)
        #expect(model.count(for: .notices) == 3)
        #expect(model.badgeCount == 4)
        await store.refresh()
        #expect(store.unread.count == 3)
        #expect(store.notices.count == 4)
        model.unreadNoticeCount = 0
        model.otherAsks = []
        model.approvals = []
        model.askGroups = []
        #expect(model.hasAnything)
        model.tab = .notices
        #expect(AttentionModel(defaults: defaults).tab == .notices)
    }

    @Test func readingAllCoversWhatEachComputerHasServed() async throws {
        func page(_ rows: [(id: Int64, at: Int64, state: String)]) throws -> Data {
            try NoticeTestData.page(rows.map { try NoticeTestData.row(id: $0.id, updated: $0.at, state: $0.state) })
        }
        let a = NoticeTestClient(page: try page([(1, 10, "unread"), (2, 30, "read"), (3, 20, "unread")]))
        let b = NoticeTestClient(page: try page([(1, 40, "unread")])), quiet = NoticeTestClient(page: try page([(9, 5, "read")]))
        let store = NoticeStore(computers: [.init(id: "a", client: a), .init(id: "b", client: b), .init(id: "quiet", client: quiet)])
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "NoticeTests.\(UUID())")))
        model.notices = store
        model.unreadNoticeCount = 3
        await store.refresh()
        #expect(store.remainingUnread.count == 3 && model.badgeCount == 3)
        await a.enqueue(.noticeRead, .body(Data(#"{"throughMs":30,"readCount":2}"#.utf8)))
        await b.enqueue(.noticeRead, .body(Data(#"{"throughMs":40,"readCount":1}"#.utf8)))
        // One notice comes between the press and the list after it.
        await a.setPage(try page([(4, 50, "unread"), (2, 30, "read"), (3, 20, "read"), (1, 10, "read")]))
        await b.setPage(try page([(1, 40, "read")]))

        model.readAllNotices()
        try await readTestProgress { !store.isReadingAll && store.notice(NoticeKey(computer: "a", noticeID: 4)) != nil }
        #expect(await a.calls.filter { $0.0 == "notice.read" }.map { $0.1["throughMs"] as? Int64 } == [30])
        #expect(await b.calls.filter { $0.0 == "notice.read" }.map { $0.1["throughMs"] as? Int64 } == [40])
        #expect(await quiet.count(.noticeRead) == 0)
        #expect(store.remainingUnread.map(\.id) == [NoticeKey(computer: "a", noticeID: 4)])
        #expect(store.sentence == nil)
        model.unreadNoticeCount = 1
        #expect(model.unreadNoticeCount == 1)
    }

    /// The number goes with the press. What a computer doesn't confirm comes back.
    @Test func whatAComputerDoesNotConfirmIsUnreadAgain() async throws {
        let held = HeldNoticeListClient(confirmsReading: false)
        let store = NoticeStore(computers: [.init(id: "a", name: "Studio", client: held)])
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "NoticeTests.\(UUID())")))
        model.notices = store
        model.unreadNoticeCount = 1
        let page = try NoticeTestData.page([NoticeTestData.row(id: 1, updated: 10)])
        async let first: Void = store.refresh()
        try await readTestProgress { await held.listReads == 1 }
        await held.answer(1, .success(page))
        await first
        model.readAllNotices()
        // The list is being read again, and nothing is settled yet.
        try await readTestProgress { await held.listReads == 2 }
        #expect(store.remainingUnread.isEmpty && !store.showsUnread(NoticeKey(computer: "a", noticeID: 1)))
        #expect(model.unreadNoticeCount == 0)
        await held.answer(2, .success(page))
        try await readTestProgress { !store.isReadingAll }
        #expect(model.unreadNoticeCount == 1 && store.showsUnread(NoticeKey(computer: "a", noticeID: 1)))
        #expect(store.sentence?.contains("hasn’t confirmed") == true)
    }

    @Test func anOlderComputerIsAskedForOneNoticeAfterTheOther() async throws {
        let older = try OlderNoticeComputer(NoticeTestData.page([
            NoticeTestData.row(id: 1, updated: 10), NoticeTestData.row(id: 2, updated: 20), NoticeTestData.row(id: 3, updated: 30, state: "read")]))
        let store = NoticeStore(computers: [.init(id: "a", client: older)])
        await store.refresh()
        await store.readAll()
        #expect(await older.asked == [["throughMs": 30], ["noticeId": 1], ["noticeId": 2]])
        #expect(store.remainingUnread.isEmpty && store.notices.count == 3 && store.sentence == nil)
    }

    @Test func indeterminateMutationReloadsButNeverResends() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row()]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        await client.enqueue(.noticeDismiss, .error(.indeterminateMutation))
        await store.dismiss(NoticeKey(computer: "a", noticeID: 1))
        #expect(await client.count(.noticeDismiss) == 1)
        #expect(await client.count(.noticeList) == 2)
        #expect(store.notices.count == 1)
        #expect(store.sentence?.contains("hasn’t confirmed") == true)
    }

    @Test func failedMarkReadSilentlyReloadsAndRestoresTheDot() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row()]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        let key = NoticeKey(computer: "a", noticeID: 1)
        await store.refresh()
        await client.enqueue(.noticeRead, .error(.indeterminateMutation))
        await store.open(key)
        #expect(store.sentence == nil)
        #expect(store.showsUnread(key))
        #expect(await client.count(.noticeRead) == 1)
        #expect(await client.count(.noticeList) == 2)
    }

    @Test func missingNoticeOnMarkReadDisappearsQuietly() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row()]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        await client.enqueue(.noticeRead, .error(.moduleError(code: "notice.not_found")))
        await client.setPage(try NoticeTestData.page([]))
        await store.open(NoticeKey(computer: "a", noticeID: 1))
        #expect(store.sentence == nil)
        #expect(store.notices.isEmpty)
        #expect(store.opened == nil)
    }

    @Test func fallbackPollingExtendsItsWaitWhenTheReaderBecomesIdle() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        var waits: [Duration] = []
        let loop = Task {
            await store.run(idleSeconds: { waits.isEmpty ? 0 : PollCadence.idleAfter }, sleep: { duration in
                waits.append(duration)
                if waits.count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        await loop.value
        #expect(waits == [PollCadence.active, PollCadence.idle - PollCadence.active])
        #expect(await client.count(.noticeList) == 1)
    }

    @Test func noticeExcerptsFlattenParagraphsWithoutAddingPunctuation() {
        #expect(NoticeCard.excerpt("The release has not been published.\n\nI’m checking the fix.\r\nAn update follows.")
                == "The release has not been published. I’m checking the fix. An update follows.")
        #expect(NoticeCard.excerpt("One short sentence.") == "One short sentence.")
    }

    @Test func returningToNoticesClosesBothDetailAndMutedList() async throws {
        let defaults = try #require(UserDefaults(suiteName: "NoticeBack.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        let store = NoticeStore(computers: [])
        model.notices = store
        store.opened = NoticeKey(computer: "a", noticeID: 1)
        model.showsMutedNotices = true
        model.showNoticeList()
        #expect(model.tab == .notices)
        #expect(store.opened == nil)
        #expect(!model.showsMutedNotices)
        #expect(AttentionModel(defaults: defaults).tab == .notices)
    }

    @Test func refusalsHavePlainSentencesAndInvalidCursorsRestart() async throws {
        let page = try NoticeTestData.page([NoticeTestData.row()], cursor: "next")
        let client = NoticeTestClient(page: page)
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        await client.enqueue(.noticeList, .error(.moduleError(code: "notice.cursor_invalid")))
        await client.setPage(try NoticeTestData.page([NoticeTestData.row()]))
        await store.loadMore()
        let lists = await client.calls.filter { $0.0 == FedOperation.noticeList.rawValue }
        #expect(lists.count == 3)
        #expect(lists[1].1["cursor"] as? String == "next")
        #expect(lists[2].1["cursor"] == nil)
        await client.enqueue(.noticeMute, .error(.moduleError(code: "notice.mute_invalid")))
        let key = NoticeKey(computer: "a", noticeID: 1)
        await store.mute(key, scope: .prefix, duration: .day)
        #expect(store.sentence == "These notices can’t be muted with that choice.")
        #expect(store.notices.count == 1)
        await client.enqueue(.noticeDismiss, .error(.moduleError(code: "notice.not_found")))
        await client.setPage(try NoticeTestData.page([]))
        await store.dismiss(key)
        #expect(store.notices.isEmpty)
        #expect(store.sentence == "This notice is no longer available.")
    }

    @Test func pushTapOpensOnlyTheNamedComputerAndMissingNoticeStaysOnNotices() async throws {
        let page = try NoticeTestData.page([NoticeTestData.row()])
        let a = NoticeTestClient(page: page), b = NoticeTestClient(page: page)
        let store = NoticeStore(computers: [.init(id: "a", client: a), .init(id: "b", client: b)])
        await b.enqueue(.noticeRead, .body(Data(#"{"id":1,"state":"read"}"#.utf8)))
        let claim = NotificationTapClaim(userInfo: [PushPayloadKeys.noticeID: NSNumber(value: 1)])
        #expect(claim == .notice(1))
        await store.openPush(noticeID: 1, computerID: "b")
        #expect(store.opened == NoticeKey(computer: "b", noticeID: 1))
        #expect(await a.count(.noticeList) == 0)
        #expect(await b.count(.noticeRead) == 1)
        await store.openPush(noticeID: 999, computerID: "b")
        #expect(store.opened == nil)
        #expect(store.sentence == "This notice is no longer available.")
        #expect(NotificationTapClaim(userInfo: [PushPayloadKeys.noticeIDs: [1, 2]]) == .notice(nil))
        await store.openPush(noticeID: nil, computerID: "b")
        #expect(store.opened == nil)
        #expect(store.sentence == nil)
        #expect(NotificationTapClaim(userInfo: [PushPayloadKeys.noticeID: true]) == .nothing)
        #expect(NoticePushTap(noticeID: 1, computerID: "b").origin(computerIDs: ["a", "b"], machineIDs: [:]) == "b")
        #expect(NoticePushTap(noticeID: 1, computerID: nil, machineID: "machine-b")
            .origin(computerIDs: ["a", "b"], machineIDs: ["a": "machine-a", "b": "machine-b"]) == "b")
        #expect(NoticePushTap(noticeID: 1, computerID: "removed")
            .origin(computerIDs: ["a"], machineIDs: [:]) == nil)
        #expect(NoticePushTap(noticeID: 1, computerID: nil, machineID: "duplicate")
            .origin(computerIDs: ["a", "b"], machineIDs: ["a": "duplicate", "b": "duplicate"]) == nil)
    }

    /// Returning to the app reads every computer at the moment a tapped
    /// notification opens the bell, so the tap's own reply can be dropped as
    /// out of date. The tap then waits for the newer read.
    @Test func pushTapWaitsForTheReadThatOvertookItsOwn() async throws {
        let client = HeldNoticeListClient()
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        var tapFinished = false
        let tap = Task {
            await store.openPush(noticeID: 1, computerID: "a")
            tapFinished = true
        }
        try #require(await WatchTestSupport.eventually { await client.listReads == 1 })
        let poll = Task { await store.refresh() }
        try #require(await WatchTestSupport.eventually { await client.listReads == 2 })

        let page = try NoticeTestData.page([NoticeTestData.row()])
        await client.answer(1, .success(page))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!tapFinished, "the tap gave up on a reply that a newer read had overtaken")
        #expect(store.sentence == nil)

        await client.answer(2, .success(page))
        await poll.value
        // Opening the notice marks it read, which reads the list once more.
        try #require(await WatchTestSupport.eventually { await client.listReads == 3 })
        await client.answer(3, .success(try NoticeTestData.page([NoticeTestData.row(state: "read")])))
        await tap.value
        #expect(store.opened == NoticeKey(computer: "a", noticeID: 1))
        #expect(store.sentence == nil)
        #expect(await client.markedRead == 1)
    }

    /// Only a complete list can show that a notice is gone. A failed read,
    /// of the first page or of a later one, says the computer couldn't be read.
    @Test func pushTapDoesNotCallANoticeGoneWhenTheListCannotBeRead() async throws {
        let failure = "Couldn't read notices from home-mac. Trying again."
        for failsOnFirstPage in [true, false] {
            let client = NoticeTestClient(page: try NoticeTestData.page([]))
            let store = NoticeStore(computers: [.init(id: "a", name: "home-mac", client: client)])
            if !failsOnFirstPage {
                try await client.enqueue(.noticeList, .body(NoticeTestData.page([NoticeTestData.row(id: 2)], cursor: "older")))
            }
            await client.enqueue(.noticeList, .error(.moduleError(code: "decode_failed")))
            await store.openPush(noticeID: 1, computerID: "a")
            #expect(store.opened == nil)
            #expect(store.sentence == nil)
            #expect(store.readFailureSentences == [failure])
        }
    }

    /// Older pages loaded before new notices arrived don't join up with the
    /// newest page any more, so a tap reads the pages between them too.
    @Test func pushTapFindsANoticeBetweenTheNewestPageAndTheOlderOnesAlreadyLoaded() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row(id: 2, updated: 20)], cursor: "after-2"))
        try await client.setCursorPage(NoticeTestData.page([NoticeTestData.row(id: 1, updated: 10)]), cursor: "after-2")
        let store = NoticeStore(computers: [.init(id: "a", client: client)])
        await store.refresh()
        await store.loadMore()
        #expect(!store.hasMore)

        await client.setPage(try NoticeTestData.page([NoticeTestData.row(id: 4, updated: 40)], cursor: "after-4"))
        try await client.setCursorPage(NoticeTestData.page([NoticeTestData.row(id: 3, updated: 30)], cursor: "after-3"), cursor: "after-4")
        await client.enqueue(.noticeRead, .body(Data(#"{"id":3,"state":"read"}"#.utf8)))
        await store.openPush(noticeID: 3, computerID: "a")
        #expect(store.opened == NoticeKey(computer: "a", noticeID: 3))
        #expect(store.sentence == nil)
    }

    @Test func prefixLabelsDecodeFromProducerListsAndWatches() throws {
        let labeled = try NoticeTestData.labeledSystemNotice()
        #expect(labeled.prefixLabel == "stuck work")
        #expect(labeled.prefix == "exec")
        var agents: [UserNotice] = []
        for sample in try NoticeTestData.samples() {
            let request = sample["request"] as? [String: Any]
            guard request?["method"] as? String == "notice.list",
                  let reply = sample["reply"] as? [String: Any], reply["result"] != nil else { continue }
            let body = try FedManagementClient.decodeReply(body: NoticeTestData.bytes(#require(sample["reply"])), method: "notice.list")
            agents += try JSONDecoder().decode(NoticePage.self, from: body).notices.filter { $0.senderKind == "agent" }
        }
        #expect(!agents.isEmpty)
        #expect(agents.allSatisfy { $0.prefixLabel == nil })

        let fixture = try NoticeTestData.object("notice-watch")
        let changes = try #require(fixture["changes"] as? [Any])
        let watched = try changes.flatMap {
            try JSONDecoder().decode(UserNoticeWatchHint.self, from: NoticeTestData.bytes($0))
                .changed?.flatMap { $0.row.notices } ?? []
        }
        #expect(watched.first { $0.senderKind == "system" }?.prefixLabel == "stuck work")
        let watchedAgents = watched.filter { $0.senderKind == "agent" }
        #expect(!watchedAgents.isEmpty)
        #expect(watchedAgents.allSatisfy { $0.prefixLabel == nil })

        // Reads acknowledge the state transition rather than returning a notice row.
        let read = try #require(NoticeTestData.samples().last {
            ($0["request"] as? [String: Any])?["method"] as? String == "notice.read"
        })
        let body = try FedManagementClient.decodeReply(body: NoticeTestData.bytes(#require(read["reply"])), method: "notice.read")
        let transition = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(transition["id"] as? Int64 == labeled.id)
        #expect(transition["state"] as? String == "read")
    }

    @Test func muteCopyUsesReadableLabels() throws {
        let notice = try NoticeTestData.labeledSystemNotice()
        let row = LocatedNotice(id: .init(computer: "one", noticeID: notice.id), notice: notice)
        let mute = LocatedNoticeMute(computer: "one", mute: .init(muteId: 1, senderKind: "system",
            senderId: "system", senderName: "system", prefix: "exec", until: nil))
        #expect(NoticeMuteCopy.opened(notice, senderName: "Alfonso") == "From Alfonso about stuck work")
        #expect(NoticeMuteCopy.scope(.prefix, notice: notice, senderName: "Alfonso") == "Notices about stuck work from Alfonso")
        #expect(NoticeMuteCopy.muted(mute, notices: [row]) == "Notices about stuck work from Alfonso")
        #expect(NoticeMuteCopy.muted(mute, notices: []) == "Some notices from Alfonso")
    }

    @Test func mutedSystemPrefixKeepsItsOwnLabelWithoutLoadedNotices() throws {
        let expected = "Notices about stuck work from Alfonso"
        var conflicting = try NoticeTestData.labeledSystemNotice()
        conflicting.prefixLabel = "a different category"
        let loaded = LocatedNotice(id: .init(computer: "one", noticeID: conflicting.id), notice: conflicting)
        var servedCount = 0
        for sample in try NoticeTestData.samples() {
            let method = (sample["request"] as? [String: Any])?["method"] as? String
            guard method == "notice.mute" || method == "notice.list",
                  (sample["reply"] as? [String: Any])?["result"] != nil else { continue }
            let body = try FedManagementClient.decodeReply(
                body: NoticeTestData.bytes(#require(sample["reply"])), method: #require(method))
            let mutes = method == "notice.mute"
                ? [try JSONDecoder().decode(NoticeMute.self, from: body)]
                : try JSONDecoder().decode(NoticePage.self, from: body).mutes
            for mute in mutes where mute.senderKind == "system" && mute.prefix == "exec" {
                let row = LocatedNoticeMute(computer: "one", mute: mute)
                #expect(NoticeMuteCopy.muted(row, notices: []) == expected)
                #expect(NoticeMuteCopy.muted(row, notices: [loaded]) == expected)
                servedCount += 1
            }
        }
        #expect(servedCount == 2)

        let changes = try #require(NoticeTestData.object("notice-watch")["changes"] as? [Any])
        var watchedCount = 0
        var sawEmptyNoticePage = false
        for change in changes {
            let hint = try JSONDecoder().decode(UserNoticeWatchHint.self, from: NoticeTestData.bytes(change))
            for page in hint.changed?.map(\.row) ?? [] {
                for mute in page.mutes where mute.senderKind == "system" && mute.prefix == "exec" {
                    #expect(NoticeMuteCopy.muted(.init(computer: "one", mute: mute), notices: []) == expected)
                    watchedCount += 1
                    if page.notices.isEmpty { sawEmptyNoticePage = true }
                }
            }
        }
        #expect(watchedCount == 2)
        #expect(sawEmptyNoticePage)
    }

    @Test func muteCopyNeverShowsAnUnlabeledPrefix() throws {
        let prefix = "internal-release-key"
        let notice = try NoticeTestData.row(key: "\(prefix):build")
        let mute = LocatedNoticeMute(computer: "one", mute: .init(muteId: 1, senderKind: "agent",
            senderId: "ada", senderName: "ALE", prefix: prefix, until: nil))
        let shown = [NoticeMuteCopy.opened(notice, senderName: "ALE"),
                     NoticeMuteCopy.scope(.prefix, notice: notice, senderName: "ALE"),
                     NoticeMuteCopy.muted(mute, notices: [])]
        #expect(shown == Array(repeating: "Some notices from ALE", count: 3))
        #expect(shown.allSatisfy { !$0.contains(prefix) && !$0.contains("All notices") })
        var unknownSystem = try NoticeTestData.row(system: true, key: "unknown-internal:task")
        unknownSystem.prefixLabel = " \n"
        #expect(NoticeMuteCopy.opened(unknownSystem, senderName: "Alfonso") == "Some notices from Alfonso")
        #expect(NoticeMuteCopy.scope(.prefix, notice: unknownSystem, senderName: "Alfonso") == "Some notices from Alfonso")
    }

    @Test func senderWideMutesKeepAllNoticesWording() throws {
        let notice = try NoticeTestData.row(key: nil)
        let mute = LocatedNoticeMute(computer: "one", mute: .init(muteId: 1, senderKind: "agent",
            senderId: "ada", senderName: "Ada", prefix: nil, until: nil))
        #expect(NoticeMuteCopy.opened(notice, senderName: "Ada") == "All notices from Ada")
        #expect(NoticeMuteCopy.scope(.sender, notice: notice, senderName: "Ada") == "All notices from Ada")
        #expect(try NoticeMuteCopy.scope(.sender, notice: NoticeTestData.labeledSystemNotice(), senderName: "Alfonso") == "All notices from Alfonso")
        #expect(NoticeMuteCopy.muted(mute, notices: []) == "All notices from Ada")
    }

    @Test func mutedLabelsStayWithinTheirComputerSenderAndPrefix() throws {
        let notice = try NoticeTestData.labeledSystemNotice()
        let row = LocatedNotice(id: .init(computer: "one", noticeID: notice.id), notice: notice)
        let mismatches: [LocatedNoticeMute] = [
            .init(computer: "two", mute: .init(muteId: 1, senderKind: "system", senderId: "system", senderName: "system", prefix: "exec", until: nil)),
            .init(computer: "one", mute: .init(muteId: 1, senderKind: "agent", senderId: "system", senderName: "ALE", prefix: "exec", until: nil)),
            .init(computer: "one", mute: .init(muteId: 1, senderKind: "system", senderId: "other", senderName: "system", prefix: "exec", until: nil)),
            .init(computer: "one", mute: .init(muteId: 1, senderKind: "system", senderId: "system", senderName: "system", prefix: "unknown", until: nil))
        ]
        for mute in mismatches {
            #expect(NoticeMuteCopy.muted(mute, notices: [row]).hasPrefix("Some notices from "))
        }
    }

    @Test func muteChoicesRespectSenderKindAndKeys() throws {
        #expect(try NoticeTestData.row().muteScopes == [.prefix, .sender])
        #expect(try NoticeTestData.row(key: nil).muteScopes == [.sender])
        #expect(try NoticeTestData.row(system: true).muteScopes == [.prefix])
        #expect(try NoticeTestData.row(system: true, key: nil).muteScopes.isEmpty)
        #expect(try NoticeTestData.row().prefix == "release")
        #expect(try NoticeTestData.row(key: ":x").prefix == "")
    }

    @Test func watchRowsOnlyTriggerPacedFreshReads() async throws {
        let client = NoticeTestClient(page: try NoticeTestData.page([NoticeTestData.row(title: "From the list")]))
        let store = NoticeStore(computers: [.init(id: "a", client: client)], noticeReadGap: .milliseconds(100))
        await store.refresh()
        let fixture = try NoticeTestData.object("notice-watch")
        let changes = try #require(fixture["changes"] as? [[String: Any]])
        let hint = try NoticeTestData.bytes(#require(changes.first))
        try store.receiveWatchHint(hint, computer: 0)
        try #require(await WatchTestSupport.eventually { await client.count(.noticeList) == 2 })
        // The next hints arrive after the first read started, so they owe a
        // second read. Hints received before it starts can share that first read.
        for _ in 0..<2 { try store.receiveWatchHint(hint, computer: 0) }
        #expect(store.notices.first?.notice.title == "From the list")
        try await Task.sleep(for: .milliseconds(250))
        #expect(await client.count(.noticeList) == 3)
        #expect(store.notices.first?.notice.title == "From the list")
    }
}
