import Foundation
import Observation

/// Ephemeral, per-computer pages. Neither notice text nor mute records are
/// cached on disk. A failed read leaves the last successful page visible.
@MainActor @Observable
final class NoticeStore {
    struct Computer: Sendable {
        let id: String
        /// Nil for a computer without a name.
        var name: String? = nil
        let client: any ManagementClient
    }
    private let computers: [Computer]
    @ObservationIgnored private var pages: [String: [UserNotice]] = [:]
    @ObservationIgnored private var heads: [String: [UserNotice]] = [:]
    private struct Archive {
        var rows: [UserNotice] = []
        var pageByID: [Int64: String] = [:]
        var next: String?
    }
    @ObservationIgnored private var archives: [String: Archive] = [:]
    private static let archiveLimit = 200
    private(set) var notices: [LocatedNotice] = []
    private var noticesByKey: [NoticeKey: LocatedNotice] = [:]
    @ObservationIgnored private var cursors: [String: String] = [:]
    private(set) var hasMore = false
    private var muted: [String: [NoticeMute]] = [:]
    private var openedUnread = Set<NoticeKey>()
    /// What "Mark all read" covers, until each computer has answered and its list has been read again.
    private var readingAll = Set<NoticeKey>()
    @ObservationIgnored private var revisions: [String: Int] = [:]
    private enum ReadOutcome {
        /// `cursor` names the page that was read, nil for the newest one, and
        /// `next` the page after it, nil at the end of the list.
        case applied(cursor: String?, next: String?)
        /// The computer no longer knew the page's cursor, so its newest page
        /// was read instead.
        case restarted
        /// A newer read of the same computer started first, so this reply was
        /// dropped.
        case overtaken
        case cancelled
        /// The computer gave no list, or doesn't offer one to this phone now.
        case unreadable
    }
    /// How each computer's newest read ended, once it has.
    @ObservationIgnored private var settledReads: [String: (revision: Int, outcome: ReadOutcome)] = [:]
    @ObservationIgnored private var readWaiters: [String: [CheckedContinuation<ReadOutcome, Never>]] = [:]
    private(set) var busy = Set<NoticeKey>()
    private(set) var loading = Set<String>()
    private(set) var failedReads = Set<String>()
    var sentence: String?
    var opened: NoticeKey?
    private let watches = ComputerWatchLoops()
    private let pacer: NoticeReadPacer
    /// Counts complete sorts in tests without observing individual comparisons.
    @ObservationIgnored var noticeSortDidRun: (() -> Void)?

    @ObservationIgnored private let hasEndedPairing: (String) -> Bool

    init(computers: [Computer], noticeReadGap: Duration = PollCadence.active,
         hasEndedPairing: @escaping (String) -> Bool = { EndedPairings.computers().contains($0) }) {
        self.computers = computers
        self.hasEndedPairing = hasEndedPairing
        pacer = NoticeReadPacer(gap: noticeReadGap)
    }

    private func setRows(_ rows: [UserNotice], computer: String) {
        guard rows != (pages[computer] ?? []) else { return }
        pages[computer] = rows
        noticeSortDidRun?()
        let sorted = pages.flatMap { computer, rows in rows.map { LocatedNotice(id: NoticeKey(computer: computer, noticeID: $0.id), notice: $0) } }
            .sorted {
                if $0.notice.updatedAt != $1.notice.updatedAt { return $0.notice.updatedAt > $1.notice.updatedAt }
                if $0.notice.id != $1.notice.id { return $0.notice.id > $1.notice.id }
                return $0.id.computer < $1.id.computer
            }
        guard sorted != notices else { return }
        noticesByKey = Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, $0) })
        notices = sorted
    }

    private func publish(_ computer: String) {
        var seen = Set<Int64>()
        let rows = (heads[computer] ?? []) + (archives[computer]?.rows ?? [])
        let name = computers.first { $0.id == computer }?.name
        setRows(rows.filter { seen.insert($0.id).inserted }.map { $0.said(by: name) }, computer: computer)
    }

    private func setCursor(_ cursor: String?, computer: String) {
        guard cursors[computer] != cursor else { return }
        cursors[computer] = cursor
        let canLoadMore = !cursors.isEmpty
        if hasMore != canLoadMore { hasMore = canLoadMore }
    }

    var unread: [LocatedNotice] { notices.filter { $0.notice.isUnread } }
    var isReadingAll: Bool { !readingAll.isEmpty }
    /// The unread notices without those that are being marked read all at once.
    var remainingUnread: [LocatedNotice] { unread.filter { !readingAll.contains($0.id) } }
    var mutes: [LocatedNoticeMute] {
        computers.flatMap { computer in (muted[computer.id] ?? []).map { LocatedNoticeMute(computer: computer.id, mute: $0) } }
    }
    var readFailureSentences: [String] { readFailureSentences(besides: []) }
    func readFailureSentences(besides explained: Set<String>) -> [String] {
        unreadComputers.filter { !explained.contains($0.id) }.map { String(localized: .Notices.noticesNotRead(name: $0.name)) }
    }
    /// The computers that couldn't be read and are tried again. One that ended its pairing isn't: the bell says that about it.
    private var unreadComputers: [Computer] { computers.filter { failedReads.contains($0.id) && !hasEndedPairing($0.id) } }
    var showsEmptyNotices: Bool { notices.isEmpty && unreadComputers.isEmpty }
    func notice(_ key: NoticeKey) -> LocatedNotice? { noticesByKey[key] }

    func attachmentScope(for key: NoticeKey) -> ChatLinkScope? {
        guard let computer = computers.first(where: { $0.id == key.computer }) else { return nil }
        let scope = ChatLinkScope(client: computer.client)
        scope.computerName = computer.name
        return scope
    }

    func showsUnread(_ key: NoticeKey) -> Bool {
        notice(key)?.notice.isUnread == true && !openedUnread.contains(key) && !readingAll.contains(key)
    }
    /// The local mark-read overlay hides dots while the request is in flight;
    /// server unread totals and the All tab's membership still use `unread`.
    var visibleUnreadKeys: Set<NoticeKey> {
        Set(notices.lazy.filter { $0.notice.isUnread }.map(\.id)).subtracting(openedUnread).subtracting(readingAll)
    }

    func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for index in computers.indices {
                group.addTask { await self.read(index, append: false) }
            }
        }
    }

    func loadMore() async {
        await withTaskGroup(of: Void.self) { group in
            for index in computers.indices where cursors[computers[index].id] != nil {
                group.addTask { await self.read(index, append: true) }
            }
        }
    }

    private func read(_ index: Int, append: Bool) async {
        _ = await readPage(index, append: append)
    }

    /// Reads one page. `cursor` names the page to append, and defaults to the
    /// next one the list hasn't loaded.
    private func readPage(
        _ index: Int, append: Bool, cursor: String? = nil, restartOnInvalidCursor: Bool = true
    ) async -> ReadOutcome {
        let id = computers[index].id
        // Revisions fence late poll/page replies against a mutation's fresh read.
        let revision = (revisions[id] ?? 0) + 1
        revisions[id] = revision
        if !loading.contains(id) { loading.insert(id) }
        let outcome = await requestPage(index, append: append, page: cursor, revision: revision,
                                        restartOnInvalidCursor: restartOnInvalidCursor)
        if revisions[id] == revision {
            loading.remove(id)
            settledReads[id] = (revision, outcome)
            for waiter in readWaiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: outcome) }
        }
        return outcome
    }

    /// Reads one page, and when a newer read of the computer overtook it, waits
    /// for that one and answers with how it ended.
    private func readPageOrNewer(_ index: Int, cursor: String?) async -> ReadOutcome {
        let outcome = await readPage(index, append: cursor != nil, cursor: cursor)
        guard case .overtaken = outcome else { return outcome }
        let id = computers[index].id
        if let settled = settledReads[id], settled.revision == revisions[id] { return settled.outcome }
        return await withCheckedContinuation { readWaiters[id, default: []].append($0) }
    }

    private func requestPage(
        _ index: Int, append: Bool, page requested: String?, revision: Int, restartOnInvalidCursor: Bool
    ) async -> ReadOutcome {
        let computer = computers[index]
        let hint = watches.coverage.pendingHint(index)
        guard await computer.client.isOperationAvailable(FedOperation.noticeList.rawValue) else {
            if Task.isCancelled { return .cancelled }
            return revisions[computer.id] == revision ? .unreadable : .overtaken
        }
        let cursor = append ? requested ?? cursors[computer.id] : nil
        do {
            let request = NoticeRequest.list(cursor: cursor)
            let body = try await computer.client.call(method: request.operation.rawValue, params: request.params)
            let page = try JSONDecoder().decode(NoticePage.self, from: body)
            guard !Task.isCancelled else { return .cancelled }
            guard revisions[computer.id] == revision else { return .overtaken }
            if let cursor, append {
                var archive = archives[computer.id] ?? Archive()
                let incoming = Set(page.notices.map(\.id))
                archive.rows.removeAll { incoming.contains($0.id) }
                archive.rows = Array((archive.rows + page.notices).suffix(Self.archiveLimit))
                for row in page.notices { archive.pageByID[row.id] = cursor }
                let kept = Set(archive.rows.map(\.id))
                archive.pageByID = archive.pageByID.filter { kept.contains($0.key) }
                // A repeated cursor is not the end of the list. Push lookup
                // tracks visited cursors separately to stop a repeating walk.
                archive.next = page.nextCursor
                archives[computer.id] = archive
            } else {
                let headIDs = Set((heads[computer.id] ?? []).map(\.id) + page.notices.map(\.id))
                heads[computer.id] = page.notices
                if page.nextCursor == nil {
                    archives[computer.id] = nil
                } else if var archive = archives[computer.id] {
                    archive.rows.removeAll { headIDs.contains($0.id) }
                    archive.pageByID = archive.pageByID.filter { !headIDs.contains($0.key) }
                    archives[computer.id] = archive
                }
            }
            publish(computer.id)
            if (muted[computer.id] ?? []) != page.mutes { muted[computer.id] = page.mutes }
            let next = archives[computer.id].map(\.next) ?? page.nextCursor
            setCursor(next, computer: computer.id)
            if failedReads.contains(computer.id) { failedReads.remove(computer.id) }
            if !append { watches.coverage.answered(index, through: hint) }
            watches.computerAnswered(index)
            return .applied(cursor: cursor, next: page.nextCursor)
        } catch {
            guard revisions[computer.id] == revision else { return Task.isCancelled ? .cancelled : .overtaken }
            if error.managementCode == "notice.cursor_invalid", restartOnInvalidCursor {
                setCursor(nil, computer: computer.id)
                archives[computer.id] = nil
                let outcome = await readPage(index, append: false, restartOnInvalidCursor: false)
                if cursor != nil, case .applied = outcome { return .restarted }
                return outcome
            }
            guard !Task.isCancelled else { return .cancelled }
            if !failedReads.contains(computer.id) { failedReads.insert(computer.id) }
            return .unreadable
        }
    }

    /// A tap's address is authoritative. Search pages only on that computer;
    /// an equal id from another computer must never open in its place.
    ///
    /// The notice is called unavailable only once every page of that
    /// computer's current list has been read without it. A computer that
    /// can't be read says so in `readFailureSentences` instead.
    func openPush(noticeID: Int64?, computerID: String?) async {
        sentence = nil
        guard let noticeID, let index = computers.firstIndex(where: { $0.id == computerID }) else {
            opened = nil
            return
        }
        let key = NoticeKey(computer: computers[index].id, noticeID: noticeID)
        var cursor: String?
        var visited = Set<String>()
        var restarted = false
        while !Task.isCancelled {
            let outcome = await readPageOrNewer(index, cursor: cursor)
            if notice(key) != nil {
                var verifiedByPaging = false
                if case let .applied(read?, _) = outcome, read == cursor { verifiedByPaging = true }
                await open(key, revalidateArchive: !verifiedByPaging)
                return
            }
            var isUnreadable = false
            switch outcome {
            case let .applied(read, next) where read == cursor:
                guard let next else {
                    opened = nil
                    sentence = String(localized: .Notices.noticesGone)
                    return
                }
                if visited.insert(next).inserted { cursor = next } else { isUnreadable = true }
            case .restarted where !restarted:
                restarted = true
                cursor = nil
                visited = []
            case .applied, .overtaken, .cancelled:
                // The read that finished was of another page, or was given up,
                // so this page is still to be read.
                break
            case .restarted, .unreadable:
                isUnreadable = true
            }
            if isUnreadable {
                opened = nil
                if !failedReads.contains(key.computer) { failedReads.insert(key.computer) }
                return
            }
        }
        opened = nil
    }

    func open(_ key: NoticeKey, revalidateArchive: Bool = true) async {
        if revalidateArchive { await revalidateArchivedNotice(key) }
        guard let row = notice(key) else { return }
        opened = key
        sentence = nil
        guard row.notice.isUnread, !busy.contains(key) else { return }
        openedUnread.insert(key)
        await mutate(.read(key.noticeID), computer: key.computer, key: key)
        if openedUnread.contains(key) { openedUnread.remove(key) }
    }

    /// Marks everything read that the computers have served until now. A notice that comes or changes after that stays unread, and what
    /// a computer refuses is unread again.
    func readAll() async {
        guard readingAll.isEmpty else { return }
        readingAll = Set(unread.map(\.id))
        sentence = nil
        await withTaskGroup(of: Void.self) { group in
            for index in computers.indices where readingAll.contains(where: { $0.computer == computers[index].id }) {
                group.addTask { await self.readAll(on: index) }
            }
        }
    }

    private func readAll(on index: Int) async {
        let id = computers[index].id, client = computers[index].client
        defer { readingAll = readingAll.filter { $0.computer != id } }
        guard let newest = pages[id]?.map(\.updatedAt).max() else { return }
        func send(_ request: NoticeRequest) async throws -> Data {
            try await client.callTrackedRetryingStoreBusy(method: request.operation.rawValue, params: request.params).body
        }
        func isGone(_ error: any Error) -> Bool {
            ((error as? ManagementTrackedCallError)?.underlying ?? error).managementCode == "notice.not_found"
        }
        do {
            do {
                struct Done: Decodable { let throughMs: Int64 }
                let reply = try await send(.readAll(throughMs: newest))
                guard try JSONDecoder().decode(Done.self, from: reply).throughMs == newest else { throw NoticeReplyError() }
            } catch where isGone(error) {
                // Versions before 0.1.15 of Agent Coordination read one notice at a time, and find none in a request that names a moment.
                for row in (pages[id] ?? []) where row.isUnread {
                    do { _ = try await send(.read(row.id)) } catch where isGone(error) { continue }
                }
            }
            func mark(_ row: UserNotice) -> UserNotice {
                guard row.isUnread, row.updatedAt <= newest else { return row }
                var row = row
                row.state = "read"
                return row
            }
            heads[id] = heads[id]?.map(mark)
            if var archive = archives[id] {
                archive.rows = archive.rows.map(mark)
                archives[id] = archive
            }
            publish(id)
        } catch {
            sentence = String(localized: .Notices.noticeChangeUnconfirmed)
        }
        await read(index, append: false)
    }

    /// Checking an old row is work for the open action, not every foreground poll.
    private func revalidateArchivedNotice(_ key: NoticeKey) async {
        guard heads[key.computer]?.contains(where: { $0.id == key.noticeID }) != true,
              let cursor = archives[key.computer]?.pageByID[key.noticeID],
              let index = computers.firstIndex(where: { $0.id == key.computer }) else { return }
        let revision = revisions[key.computer]
        let request = NoticeRequest.list(cursor: cursor)
        guard let body = try? await computers[index].client.call(method: request.operation.rawValue, params: request.params),
              let page = try? JSONDecoder().decode(NoticePage.self, from: body), !Task.isCancelled,
              revisions[key.computer] == revision,
              archives[key.computer]?.pageByID[key.noticeID] == cursor,
              heads[key.computer]?.contains(where: { $0.id == key.noticeID }) != true else { return }
        if let fresh = page.notices.first(where: { $0.id == key.noticeID }),
           let offset = archives[key.computer]?.rows.firstIndex(where: { $0.id == key.noticeID }) {
            archives[key.computer]?.rows[offset] = fresh
        } else {
            archives[key.computer]?.rows.removeAll { $0.id == key.noticeID }
            archives[key.computer]?.pageByID[key.noticeID] = nil
        }
        publish(key.computer)
    }

    func dismiss(_ key: NoticeKey) async { await mutate(.dismiss(key.noticeID), computer: key.computer, key: key) }
    func mute(_ key: NoticeKey, scope: NoticeMuteScope, duration: NoticeMuteDuration) async {
        await mutate(.mute(key.noticeID, scope, duration), computer: key.computer, key: key)
    }
    func unmute(_ mute: LocatedNoticeMute) async { await mutate(.unmute(mute.mute.muteId), computer: mute.computer, key: mute.id) }

    private func mutate(_ request: NoticeRequest, computer: String, key: NoticeKey) async {
        guard !busy.contains(key), let index = computers.firstIndex(where: { $0.id == computer }) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        sentence = nil
        do {
            // Prefrontal's store_busy proves nothing was committed. An ambiguous reply
            // is never resubmitted, even for operations prefrontal makes idempotent.
            let reply = try await computers[index].client.callTrackedRetryingStoreBusy(
                method: request.operation.rawValue, params: request.params)
            switch request {
            case .read, .dismiss:
                struct Transition: Decodable { let id: Int64; let state: String }
                let result = try JSONDecoder().decode(Transition.self, from: reply.body)
                guard result.id == key.noticeID else { throw NoticeReplyError() }
                if result.state == "dismissed" { remove(key) }
                else {
                    if let offset = heads[computer]?.firstIndex(where: { $0.id == key.noticeID }) {
                        heads[computer]?[offset].state = result.state
                    }
                    if let offset = archives[computer]?.rows.firstIndex(where: { $0.id == key.noticeID }) {
                        archives[computer]?.rows[offset].state = result.state
                    }
                    publish(computer)
                }
            case .mute: _ = try JSONDecoder().decode(NoticeMute.self, from: reply.body)
            case .unmute:
                struct Unmuted: Decodable { let muteId: Int64 }
                _ = try JSONDecoder().decode(Unmuted.self, from: reply.body)
            case .list, .watch, .readAll: break
            }
        } catch {
            let error = (error as? ManagementTrackedCallError)?.underlying ?? error
            if case .read = request {
                // Opening a notice marks it read without asking for an action.
                // A failed mark-read stays quiet; the fresh list restores its dot.
                if error.managementCode == "notice.not_found" { remove(key) }
            } else {
                switch error.managementCode {
                case "notice.not_found":
                    remove(key)
                    sentence = String(localized: .Notices.noticesGone)
                case "notice.mute_invalid": sentence = String(localized: .Notices.noticesNotMuted)
                default: sentence = String(localized: .Notices.noticeChangeUnconfirmed)
                }
            }
        }
        await read(index, append: false)
    }

    private func remove(_ key: NoticeKey) {
        heads[key.computer]?.removeAll { $0.id == key.noticeID }
        archives[key.computer]?.rows.removeAll { $0.id == key.noticeID }
        archives[key.computer]?.pageByID[key.noticeID] = nil
        publish(key.computer)
        if opened == key { opened = nil }
        if openedUnread.contains(key) { openedUnread.remove(key) }
    }

    func run(
        idleSeconds: @escaping @MainActor () -> TimeInterval = { 0 },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async {
        async let watching: Void = runWatches()
        while !Task.isCancelled {
            await withTaskGroup(of: Void.self) { group in
                for index in computers.indices where !watches.isOpen(index) ||
                    (watches.coverage.needsRead(index) && !pacer.isWaiting(index)) {
                    group.addTask {
                        await ManagementReadPriority.withBackground { await self.read(index, append: false) }
                    }
                }
            }
            guard !Task.isCancelled else { break }
            await ProjectsViewModel.waitForNextPoll(idleSeconds: idleSeconds, sleep: sleep)
        }
        _ = await watching
    }

    private func runWatches() async {
        await watches.run(Array(computers.indices)) { index, openChanged in
            WatchLoop(client: self.computers[index].client, request: {
                let request = NoticeRequest.watch
                return (request.operation.rawValue, request.params)
            }, apply: { [weak self] body in
                try self?.receiveWatchHint(body, computer: index)
            }, openChanged: openChanged)
        }
        pacer.cancel()
    }

    func receiveWatchHint(_ body: Data, computer index: Int) throws {
        guard computers.indices.contains(index) else { return }
        let hint = try JSONDecoder().decode(UserNoticeWatchHint.self, from: body)
        guard hint.isValid else { throw NoticeReplyError() }
        watches.coverage.noticed(index)
        pacer.noticed(index) { [weak self] in
            guard let self, watches.coverage.pendingHint(index) != nil else { return }
            Task { await read(index, append: false) }
        }
    }
}

private struct NoticeReplyError: Error {}
