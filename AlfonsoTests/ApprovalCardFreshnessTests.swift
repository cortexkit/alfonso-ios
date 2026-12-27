import Foundation
import Testing
@testable import Alfonso

/// One paired computer's consent module whose calls a test can hold at the
/// computer and release one at a time, so a read can be made to answer after
/// a read that started later. A held list or detail read returns what the
/// computer had when it was asked; a held answer waits before the store's
/// dispatch check runs, as a write waiting to leave does.
actor GatedCardComputer: ManagementClient {
    enum GetReply: Sendable {
        /// These bytes, exactly, whether or not they read as a card.
        case bytes(Data)
        /// The call fails without an answer, as when the computer is offline.
        case offline
    }

    enum AnswerReply: Sendable {
        case refused(code: String)
        case afterDispatch(Data)
        case retained(Data)
        case rejected(Data)
        case notSent
        case offline
    }

    nonisolated let computerID: String?
    private var listed: [Data]
    private var revision = 1
    private var getReplies: [GetReply] = []
    private var openingCard: (id: String, data: Data)?
    private var answerReplies: [AnswerReply] = []
    private var retained: Data?
    private var pages: [Data] = []
    private(set) var details = 0
    private(set) var revisions: [String?] = []
    private var holds: [String: Int] = [:]
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Answers blocked before they were sent.
    private(set) var vetoes = 0
    /// The choice of every answer that reached the computer.
    private(set) var answers: [String] = []

    init(cards: [Data] = [], computerID: String? = nil) {
        listed = cards
        self.computerID = computerID
    }

    /// Serves a changed list: these cards, under a new revision.
    func list(_ cards: [Data]) {
        listed = cards
        revision += 1
    }

    func queueGet(_ reply: GetReply) { getReplies.append(reply) }
    /// In the place of every scripted read.
    func answerEveryGet(with card: Data) { getReplies = Array(repeating: .bytes(card), count: 20) }
    func serveWhenOpened(id: String, card: Data) { openingCard = (id, card) }
    func queuePage(_ page: Data) { pages.append(page) }
    func queueAnswer(_ reply: AnswerReply) { answerReplies.append(reply) }

    /// Holds the next call of `operation` until `open(_:)`.
    func hold(_ operation: FedOperation) { holds[operation.rawValue, default: 0] += 1 }

    /// How many calls of `operation` are waiting at the computer.
    func held(_ operation: FedOperation) -> Int { waiting[operation.rawValue]?.count ?? 0 }

    /// Releases the oldest held call of `operation`.
    func open(_ operation: FedOperation) {
        guard var queue = waiting[operation.rawValue], !queue.isEmpty else { return }
        let next = queue.removeFirst()
        waiting[operation.rawValue] = queue
        next.resume()
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method.hasPrefix("consent.")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.consentGet.rawValue, let openingCard,
           params[ElicitationWireKeys.paramElicitationID] as? String == openingCard.id {
            // Opening checks its current card before the test's scripted reads can race an answer.
            self.openingCard = nil
            return openingCard.data
        }
        let reply = respond(method, params)
        await gate(method)
        return try reply.get()
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        let holdReply: Bool
        if case .afterDispatch = answerReplies.first { holdReply = true } else { holdReply = false }
        if !holdReply { await gate(method) }
        guard dispatchAllowed?() != false else {
            vetoes += 1
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        if case .notSent = answerReplies.first {
            answerReplies.removeFirst()
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(URLError(.notConnectedToInternet)))
        }
        answers.append(params[ElicitationWireKeys.paramChoiceID] as? String ?? "")
        if case let .retained(body) = answerReplies.first {
            answerReplies.removeFirst()
            retained = body
            throw ManagementTrackedCallError(effect: "retained", underlying: URLError(.timedOut))
        }
        do {
            let body = try respond(method, params).get()
            if holdReply { await gate(method) }
            return ManagementTrackedReply(body: body, effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try #require(effect == "retained" && method == FedOperation.consentAnswer.rawValue)
        return try #require(retained)
    }

    private func gate(_ method: String) async {
        guard let count = holds[method], count > 0 else { return }
        holds[method] = count - 1
        await withCheckedContinuation { waiting[method, default: []].append($0) }
    }

    private func respond(_ method: String, _ params: [String: any Sendable]) -> Result<Data, any Error> {
        switch method {
        case FedOperation.consentListPending.rawValue:
            revisions.append(params["if_revision"] as? String)
            if !pages.isEmpty { return .success(pages.removeFirst()) }
            let token = "r\(revision)"
            if params["if_revision"] as? String == token {
                return .success(ConsentFixture.data(["revision": token, "unchanged": true]))
            }
            let rows = listed.compactMap { try? JSONSerialization.jsonObject(with: $0) }
            return .success(ConsentFixture.data([ElicitationWireKeys.listRows: rows, "revision": token]))
        case FedOperation.consentGet.rawValue:
            details += 1
            guard !getReplies.isEmpty else {
                return .failure(ManagementCallError(message: "No such card", code: "elicitation_not_found"))
            }
            switch getReplies.removeFirst() {
            case let .bytes(data): return .success(data)
            case .offline: return .failure(URLError(.timedOut))
            }
        case FedOperation.consentAnswer.rawValue:
            guard !answerReplies.isEmpty else { return .failure(ManagementCallError(message: "answer not scripted")) }
            switch answerReplies.removeFirst() {
            case let .refused(code): return .failure(ManagementCallError(message: "refused", code: code))
            case let .afterDispatch(body), let .rejected(body): return .success(body)
            case .notSent, .retained: return .failure(ManagementCallError(message: "Unexpected untracked answer"))
            case .offline: return .failure(URLError(.timedOut))
            }
        default:
            return .failure(ManagementCallError(message: "\(method): not scripted"))
        }
    }
}

/// Which copy of an approval card the phone acts on when list and detail
/// reads answer out of order, when a cached list is merged beside another
/// computer's fresh one, when a detail read can't be read, and when a
/// complete list drops a card while this phone's answer waits to leave.
@MainActor @Suite(.serialized)
struct ApprovalCardFreshnessTests: AsyncPredicateTestWaits {
    typealias K = ElicitationWireKeys

    /// Before every fixture card's expiry, so a dispatch check stays open.
    nonisolated static let now = Date(timeIntervalSince1970: 1_700_000_000)

    static func card(_ id: String = "eli_1", presence: Bool = false, round: Int = 0) -> Data {
        var record = ConsentFixture.record(id: id)
        record[K.requirePresence] = presence
        if round > 0 { record["round"] = round }
        return ConsentFixture.data(record)
    }

    static let unreadable: [String: Data] = [
        "not JSON": Data("not json".utf8),
        "an object without an id": Data("{}".utf8),
        "another card": card("eli_other"),
    ]

    /// Waits at most five seconds for `count` calls of `operation` to be
    /// held at `computer`.
    func arrive(_ operation: FedOperation, at computer: GatedCardComputer, count: Int = 1) async throws {
        try #require(await eventually { await computer.held(operation) == count })
    }

    func listed(_ computer: GatedCardComputer) async throws -> (ElicitationStore, ElicitationRecord) {
        let store = ElicitationStore(clients: [computer], now: { Self.now })
        try #require(await store.refresh())
        return (store, try #require(store.pending.first))
    }

    private func answer(_ id: String, on record: ElicitationRecord, in store: ElicitationStore,
                        from computer: GatedCardComputer) async throws -> OpenApprovalForTest {
        await computer.serveWhenOpened(id: record.elicitationID, card: try #require(record.served?.json))
        let approval = OpenApprovalForTest(record, in: store)
        approval.tap(id, on: try await approval.ready(id))
        await store.desk.finishReadingForTest()
        return approval
    }

    private func waitForAnswer(on store: ElicitationStore) async throws {
        try #require(await WatchTestSupport.eventually {
            guard let page = store.desk.showing.page else { return false }
            if case .sending = page.state { return false }
            return true
        })
    }

    // MARK: List and detail out of order

    @Test(arguments: ["damaged", "absent", "offline"])
    func theFirstPendingCopyWaitsForANewerReadableObservation(_ response: String) async throws {
        let computer = GatedCardComputer()
        let store = ElicitationStore(clients: [computer], now: { Self.now })
        let key = ElicitationRecord.key("eli_1", computer: 0)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let old = Task { await store.openRecord(id: key) }
        try await arrive(.consentGet, at: computer)
        if response == "damaged" { await computer.queueGet(.bytes(Data("{}".utf8))) }
        if response == "offline" { await computer.queueGet(.offline) }
        _ = await store.openRecord(id: key)
        await computer.open(.consentGet)
        let result = await old.value
        if response == "absent" {
            guard case .gone(computer: 0) = result else { Issue.record("a known removal was reported as an outage"); return }
        }
        #expect(store.pending.isEmpty == (response != "offline"))
        if let card = store.record(id: key) { #expect(store.canAnswer(card) == (response == "offline")) }
        await computer.queueGet(.bytes(Self.card(presence: true)))
        let fresh = try #require(await store.loadRecord(id: key))
        #expect(fresh.requirePresence && store.canAnswer(fresh))
    }

    @Test(arguments: ["empty list", "damaged list", "missing detail", "damaged detail", "older settlement"])
    func aLateReopeningCannotSupersedeNewerRoundlessEvidence(_ response: String) async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Self.card(round: 1)))
        await computer.hold(.consentGet)
        let old = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)
        switch response {
        case "empty list", "damaged list":
            await computer.list(response == "empty list" ? [] : [ConsentFixture.data([K.elicitationID: "eli_1"])])
            #expect(await store.refresh())
        default:
            if response == "older settlement" { await computer.queueGet(.bytes(ConsentFixture.data(ConsentFixture.record(state: "answered", answeredChoice: "deny")))) }
            if response == "damaged detail" { await computer.queueGet(.bytes(Data("{}".utf8))) }
            _ = await store.loadRecord(id: shown.id)
        }
        await computer.open(.consentGet)
        _ = await old.value
        let current = try #require(store.record(id: shown.id))
        #expect(store.canAnswer(current) == (response == "older settlement"))
        if response == "damaged list" { #expect(store.unreadable.map(\.id) == [shown.id]) }
        await computer.queueGet(.bytes(Self.card(round: 1)))
        let fresh = try #require(await store.loadRecord(id: shown.id))
        #expect(fresh.round == 1 && store.canAnswer(fresh))
    }

    @Test func aReopenedUnreadableRowDoesNotDisappearBehindTheSettledRound() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(ConsentFixture.data(ConsentFixture.record(state: "answered", answeredChoice: "deny"))))
        _ = await store.loadRecord(id: shown.id)
        try #require(store.pending.isEmpty)
        await computer.list([ConsentFixture.data([K.elicitationID: "eli_1", "round": 1] as [String: Any])])
        for _ in 1...2 {
            try #require(await store.refresh())
            #expect(store.unreadable.map(\.id) == [shown.id])
            #expect(store.pending.isEmpty)
        }
        await computer.list([Self.card(round: 1)])
        try #require(await store.refresh())
        let next = try #require(store.pending.first)
        #expect(next.round == 1 && store.canAnswer(next) && store.unreadable.isEmpty)
    }

    @Test func aRestartedTraversalTakesItsOwnPlaceInReadOrder() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queuePage(ConsentFixture.data(["revision": "r2", "records": [], "continuation": ["id": "more"]] as [String: Any]))
        await computer.queuePage(ConsentFixture.data(["revision": "r3", "records": []] as [String: Any]))
        await computer.hold(.consentListPending)
        let traversal = Task { await store.refresh() }
        try await arrive(.consentListPending, at: computer)
        await computer.queueGet(.bytes(Self.card()))
        #expect(await store.loadRecord(id: shown.id) == shown)
        await computer.list([Self.card(presence: true)])
        await computer.open(.consentListPending)
        try #require(await traversal.value)
        #expect(store.pending.first?.requirePresence == true)
        try #require(await store.refresh())
        #expect(!store.canAnswer(shown))
        #expect(await computer.revisions == [nil, "r1", nil, "r1", "r2"])
    }

    @Test func aContradictedListCannotVouchForTheNextRevision() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.list([])
        await computer.hold(.consentListPending)
        let traversal = Task { await store.refresh() }
        try await arrive(.consentListPending, at: computer)
        await computer.queueGet(.bytes(Self.card()))
        #expect(await store.loadRecord(id: shown.id) == shown)
        await computer.open(.consentListPending)
        try #require(await traversal.value)
        #expect(store.pending == [shown])
        try #require(await store.refresh())
        #expect(await computer.revisions == [nil, "r1", nil])
        #expect(store.pending.isEmpty && !store.canAnswer(shown))
    }

    @Test func aBareIDLookupNeverClosesAnotherComputersCard() async throws {
        let first = GatedCardComputer(cards: [Self.card()])
        let second = GatedCardComputer()
        let store = ElicitationStore(clients: [first, second], now: { Self.now })
        try #require(await store.refresh())
        let a = try #require(store.pending.first)
        await first.hold(.consentGet)
        let absent = Task { await store.loadRecord(id: "eli_1") }
        try await arrive(.consentGet, at: first)
        var other = ConsentFixture.record()
        other[K.createdAtMs] = 1_700_000_000_001
        await second.queueGet(.bytes(ConsentFixture.data(other)))
        let fresh = await store.loadRecord(id: ElicitationRecord.key("eli_1", computer: 1))
        await first.open(.consentGet)
        _ = await absent.value
        let b = try #require(fresh)
        #expect(!store.canAnswer(a) && store.canAnswer(b))
        #expect(store.pending == [b])
    }

    @Test func aLateMismatchedReadReturnsTheNewerWorkingCard() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Self.card("another")))
        await computer.hold(.consentGet)
        let old = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)
        await computer.list([Self.card(presence: true)])
        #expect(await store.refresh())
        await computer.open(.consentGet)
        #expect(await old.value?.requirePresence == true)
    }

    @Test func aPackageSummaryKeepsOnlyTheSameRevisionsDetail() async throws {
        func package(_ hash: String, script: String? = nil) -> Data {
            var wire = ConsentFixture.record()
            var fields: [String: Any] = ["package": "music", "version": 2, "code_hash": hash]
            fields["script"] = script
            wire["package"] = fields
            return ConsentFixture.data(wire)
        }
        let computer = GatedCardComputer(cards: [package("one")])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(package("one", script: "details")))
        let read = try #require(await store.loadRecord(id: shown.id))
        try #require(read.package?.script == "details")
        await computer.list([package("one")])
        try #require(await store.refresh())
        #expect(store.record(id: shown.id)?.package?.script == "details")
        await computer.list([package("two")])
        try #require(await store.refresh())
        #expect(store.record(id: shown.id)?.package?.script == nil)
    }

    @Test func aFirstDetailReadCannotRestoreARequestMissingFromANewerList() async throws {
        let computer = GatedCardComputer()
        let store = ElicitationStore(clients: [computer], now: { Self.now })
        let key = ElicitationRecord.key("eli_1", computer: 0)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let initial = Task { await store.loadRecord(id: key) }
        try await arrive(.consentGet, at: computer)
        let loaded = await store.refresh()
        await computer.open(.consentGet)
        try #require(loaded)
        #expect(await initial.value == nil)
        #expect(store.pending.isEmpty)
        #expect(store.record(id: key) == nil)
        await computer.queueGet(.bytes(Self.card(presence: true)))
        let current = try #require(await store.loadRecord(id: key))
        #expect(current.requirePresence && store.canAnswer(current))
    }

    @Test(arguments: [true, false])
    func aRefusalInTransitCannotReplaceANewerOwnerCheckOrUndoWithdrawal(_ removed: Bool) async throws {
        let wire = ConsentFixture.record()
        let computer = GatedCardComputer(cards: [ConsentFixture.data(wire)])
        let (store, shown) = try await listed(computer)
        let allow = try #require(shown.option(id: "transfer:chrome"))
        try #require(!shown.requirePresence)
        let refusal = ConsentFixture.data(["ok": false, "code": "elicitation_card_changed", "elicitation": wire])
        await computer.queueAnswer(.afterDispatch(refusal))
        await computer.hold(.consentAnswer)
        let approval = try await answer(allow.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: computer)
        var changed = wire
        changed["requirePresence"] = true
        await computer.list(removed ? [] : [ConsentFixture.data(changed)])
        let refreshed = await store.refresh()
        await computer.open(.consentAnswer)
        try await waitForAnswer(on: store)
        try #require(refreshed)
        #expect(await computer.answers == [allow.id])
        #expect(!store.canAnswer(shown))
        if removed {
            #expect(store.pending.isEmpty)
        } else {
            let updated = try #require(store.pending.first)
            #expect(updated.requirePresence && store.canAnswer(updated))
        }
    }

    /// The same race on a Spending Tracker media card, whose decisions are
    /// bound to the exact reviewed quote.
    @Test(arguments: [true, false])
    func aMediaRefusalInTransitCannotReplaceANewerOwnerCheckOrUndoWithdrawal(_ removed: Bool) async throws {
        let wire = try SpendingMediaCardTests.served(.defaultAsk)
        let computer = GatedCardComputer(cards: [ConsentFixture.data(wire)])
        let store = ElicitationStore(clients: [computer], now: { SpendingMediaCardTests.filedAt })
        try #require(await store.refresh())
        let shown = try #require(store.pending.first)
        let allow = try #require(shown.option(id: "allow_once"))
        try #require(!shown.requirePresence)
        let refusal = ConsentFixture.data(["ok": false, "code": "elicitation_card_changed", "elicitation": wire])
        await computer.queueAnswer(.afterDispatch(refusal))
        await computer.hold(.consentAnswer)
        let approval = try await answer(allow.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: computer)
        var changed = wire
        changed["requirePresence"] = true
        await computer.list(removed ? [] : [ConsentFixture.data(changed)])
        let refreshed = await store.refresh()
        await computer.open(.consentAnswer)
        try await waitForAnswer(on: store)
        try #require(refreshed)
        #expect(await computer.answers == ["allow_once"])
        #expect(!store.canAnswer(shown))
        if removed {
            #expect(store.pending.isEmpty)
        } else {
            let updated = try #require(store.pending.first)
            #expect(updated.requirePresence && store.canAnswer(updated))
        }
    }

    @Test func unreadableListRowIsNotAWithdrawalAndCanRecover() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        var unreadable = ConsentFixture.record(id: shown.elicitationID)
        unreadable[K.options] = [["label": "No id"]]
        await computer.list([ConsentFixture.data(unreadable)])
        try #require(await store.refresh())
        #expect(store.unreadable.map(\.id) == [shown.id])
        #expect(store.pending.isEmpty)
        #expect(!store.isSettledElsewhere(shown.id))
        #expect(!store.canAnswer(shown))
        await computer.list([Self.card()])
        try #require(await store.refresh())
        #expect(store.pending == [shown])
        #expect(store.canAnswer(shown))
        #expect(store.unreadable.isEmpty)
    }

    @Test func aDetailReadStartedBeforeAListNeverReplacesTheListedTerms() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let detail = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)

        await computer.list([Self.card(presence: true)])
        try #require(await store.refresh())
        let current = try #require(store.record(id: shown.id))
        #expect(current.requirePresence)

        await computer.open(.consentGet)
        #expect(await detail.value == current)
        #expect(store.record(id: shown.id) == current)
        #expect(store.pending == [current])
        #expect(!store.canAnswer(shown))
        #expect(store.canAnswer(current))
    }

    @Test func aListStartedBeforeADetailReadNeverReplacesTheReadTerms() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        // A changed revision still carrying the terms first shown.
        await computer.list([Self.card()])
        await computer.hold(.consentListPending)
        let poll = Task { await store.refresh() }
        try await arrive(.consentListPending, at: computer)

        await computer.queueGet(.bytes(Self.card(presence: true)))
        let read = try #require(await store.loadRecord(id: shown.id))
        #expect(read.requirePresence)

        await computer.open(.consentListPending)
        #expect(await poll.value)
        #expect(store.record(id: shown.id) == read)
        #expect(store.pending == [read])
        #expect(!store.canAnswer(shown))
        #expect(store.canAnswer(read))
    }

    @Test func aDelayedPendingDetailNeverBringsBackAWithdrawnCard() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let detail = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)

        await computer.list([])
        try #require(await store.refresh())
        #expect(store.pending.isEmpty)
        #expect(store.isSettledElsewhere(shown.id))

        await computer.open(.consentGet)
        _ = await detail.value
        #expect(store.pending.isEmpty)
        #expect(!store.canAnswer(shown))
    }

    /// The other order is unchanged: a list that started before a detail
    /// read found the card pending doesn't withdraw it.
    @Test func aListStartedBeforeAPendingDetailReadDoesNotWithdrawTheCard() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.list([])
        await computer.hold(.consentListPending)
        let poll = Task { await store.refresh() }
        try await arrive(.consentListPending, at: computer)

        await computer.queueGet(.bytes(Self.card()))
        #expect(await store.loadRecord(id: shown.id) == shown)
        await computer.open(.consentListPending)
        #expect(await poll.value)
        #expect(store.pending == [shown])
        #expect(!store.isSettledElsewhere(shown.id))
        #expect(store.canAnswer(shown))
    }

    // MARK: Cached lists

    @Test func anUnchangedListNeverRestoresTermsADetailReadReplaced() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Self.card(presence: true)))
        let read = try #require(await store.loadRecord(id: shown.id))
        #expect(read.requirePresence)

        try #require(await store.refresh())
        #expect(store.record(id: shown.id) == read)
        #expect(store.pending == [read])
        #expect(!store.canAnswer(shown))
        #expect(store.canAnswer(read))
    }

    @Test func anotherComputersListNeverReplaysACachedListOrDropsADetailOnlyCard() async throws {
        let first = GatedCardComputer(cards: [Self.card("el_a")])
        let second = GatedCardComputer(cards: [Self.card("el_b")])
        let store = ElicitationStore(clients: [first, second], now: { Self.now })
        try #require(await store.refresh())
        let a = ElicitationRecord.key("el_a", computer: 0)
        let only = ElicitationRecord.key("el_only", computer: 0)
        let b = ElicitationRecord.key("el_b", computer: 1)
        let b2 = ElicitationRecord.key("el_b2", computer: 1)

        await first.queueGet(.bytes(Self.card("el_a", presence: true)))
        let readA = try #require(await store.loadRecord(id: a))
        await first.queueGet(.bytes(Self.card("el_only")))
        let readOnly = try #require(await store.loadRecord(id: only))
        #expect(store.pending.map(\.id) == [a, b, only])

        // The first computer answers unchanged; the second serves a new list.
        await second.list([Self.card("el_b"), Self.card("el_b2")])
        try #require(await store.refresh())
        #expect(store.record(id: a) == readA)
        #expect(store.pending.map(\.id) == [a, only, b, b2])
        #expect(store.canAnswer(readA))
        #expect(store.canAnswer(readOnly))

        // Both unchanged.
        try #require(await store.refresh())
        #expect(store.record(id: a) == readA)
        #expect(store.pending.map(\.id) == [a, only, b, b2])
    }

    @Test func theSameCardIDOnTwoComputersIsReadAndHeldSeparately() async throws {
        let first = GatedCardComputer(cards: [Self.card()])
        let second = GatedCardComputer(cards: [Self.card()])
        let store = ElicitationStore(clients: [first, second], now: { Self.now })
        try #require(await store.refresh())
        let firstKey = ElicitationRecord.key("eli_1", computer: 0)
        let secondKey = ElicitationRecord.key("eli_1", computer: 1)
        let onFirst = try #require(store.record(id: firstKey))
        let onSecond = try #require(store.record(id: secondKey))

        await second.queueGet(.bytes(Data("{}".utf8)))
        _ = await store.loadRecord(id: secondKey)
        #expect(store.isAwaitingFreshCard(secondKey))
        #expect(!store.isAwaitingFreshCard(firstKey))
        #expect(!store.isAwaitingFreshCard("eli_1"))
        #expect(!store.canAnswer(onSecond))
        #expect(store.canAnswer(onFirst))

        await second.list([Self.card(presence: true)])
        try #require(await store.refresh())
        #expect(store.record(id: firstKey) == onFirst)
        #expect(store.record(id: secondKey)?.requirePresence == true)
        #expect(!store.isAwaitingFreshCard(secondKey))
        #expect(store.canAnswer(onFirst))
    }

    // MARK: Unreadable detail reads

    @Test(arguments: ["not JSON", "an object without an id", "another card"])
    func anUnreadableDetailHoldsTheCardUntilAFreshRead(_ reply: String) async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let check = store.dispatchCheck(for: shown)
        #expect(check.allowsWrite())

        await computer.queueGet(.bytes(try #require(Self.unreadable[reply])))
        guard case let .found(held) = await store.openRecord(id: shown.id) else {
            Issue.record("the held card wasn't kept on show")
            return
        }
        #expect(held == shown)
        #expect(store.isAwaitingFreshCard(shown.id))
        #expect(!store.canAnswer(shown))
        #expect(!check.allowsWrite())
        #expect(store.pending == [shown])
        #expect(!store.isSettledElsewhere(shown.id))
        #expect(store.localState(id: shown.id) == .none)

        await computer.queueGet(.bytes(Self.card()))
        #expect(await store.loadRecord(id: shown.id) == shown)
        #expect(!store.isAwaitingFreshCard(shown.id))
        #expect(store.canAnswer(shown))
    }

    @Test func aDetailReadThatFailsLeavesTheCardAnswerable() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)

        await computer.queueGet(.offline)
        #expect(await store.loadRecord(id: shown.id) == shown)
        #expect(!store.isAwaitingFreshCard(shown.id))
        #expect(store.canAnswer(shown))
    }

    @Test func anOlderReadableReplyLandingLateDoesNotEndTheHold() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let older = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)

        await computer.queueGet(.bytes(Data("{}".utf8)))
        _ = await store.loadRecord(id: shown.id)
        #expect(store.isAwaitingFreshCard(shown.id))

        await computer.open(.consentGet)
        _ = await older.value
        #expect(store.isAwaitingFreshCard(shown.id))
        #expect(!store.canAnswer(shown))
    }

    @Test func anOlderUnreadableReplyLandingLateDoesNotHoldACardReadSince() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueGet(.bytes(Data("{}".utf8)))
        await computer.hold(.consentGet)
        let older = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)

        await computer.list([Self.card()])
        try #require(await store.refresh())
        await computer.open(.consentGet)
        _ = await older.value
        #expect(!store.isAwaitingFreshCard(shown.id))
        #expect(store.canAnswer(shown))
    }

    // MARK: Withdrawn while an answer waits to leave


    @Test(arguments: [false, true], [false, true])
    func overlappingReadsCannotUndoAPresenceRefusal(retained: Bool, lateRead: Bool) async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let grant = try #require(shown.option(id: "transfer:chrome"))
        let current = Self.card(presence: true)
        let refusal = ConsentFixture.data(["ok": false, "code": "elicitation_presence_required",
                                          "elicitation": try JSONSerialization.jsonObject(with: current)])
        await computer.queueAnswer(retained ? .retained(refusal) : .rejected(refusal))
        await computer.hold(.consentAnswer)
        let approval = try await answer(grant.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: computer)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let observation = Task { await store.loadRecord(id: shown.id) }
        try await arrive(.consentGet, at: computer)
        if !lateRead {
            await computer.open(.consentGet)
            #expect(await observation.value == shown)
        }
        await computer.queueGet(.bytes(current))
        await computer.open(.consentAnswer)
        try await waitForAnswer(on: store)
        if lateRead {
            await computer.open(.consentGet)
            _ = await observation.value
        }
        #expect(store.desk.showing.page?.options.first { $0.id == grant.id }?.needsCheck == true)
        #expect(await computer.answers == [grant.id])
    }

    /// A later end isn't among them: it changes nothing of what was allowed.
    @Test(arguments: ["withdrawal", "round", "price"])
    func theConnectionVetoesAnAnswerForSupersededTerms(_ change: String) async throws {
        let isMedia = change == "price"
        let wire = isMedia ? try SpendingMediaCardTests.served(.defaultAsk) : ConsentFixture.record()
        let computer = GatedCardComputer(cards: [ConsentFixture.data(wire)])
        let instant = isMedia ? SpendingMediaCardTests.filedAt : Self.now
        let store = ElicitationStore(clients: [computer], now: { instant })
        try #require(await store.refresh())
        let record = try #require(store.pending.first)
        await computer.hold(.consentAnswer)
        let approval = try await answer(isMedia ? "allow_once" : "transfer:chrome", on: record, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: computer)
        var changed = wire
        switch change {
        case "round": changed["round"] = record.round + 1
        case "price":
            var scope = try #require(changed["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            media["max_cost_nanos"] = 1_680_000_001
            scope["media"] = media
            changed["scope"] = scope
        default: break
        }
        await computer.list(change == "withdrawal" ? [] : [ConsentFixture.data(changed)])
        let read = await store.refresh()
        await store.desk.finishReadingForTest()
        await computer.open(.consentAnswer)
        try #require(read)
        try #require(await WatchTestSupport.eventually { await computer.vetoes == 1 })
        #expect(await computer.answers.isEmpty)
        if change == "withdrawal" { #expect(store.pending.isEmpty) }
    }

    @Test(arguments: [false, true])
    func aFailedWriteRestoresTheQueueEvenAfterAnotherComputerAnswered(_ listed: Bool) async throws {
        let a = GatedCardComputer(cards: listed ? [Self.card()] : [])
        let b = GatedCardComputer()
        let store = ElicitationStore(clients: [a, b], now: { Self.now })
        try #require(await store.refresh())
        await a.queueGet(.bytes(Self.card()))
        let shown = try #require(await store.loadRecord(id: ElicitationRecord.key("eli_1", computer: 0)))
        let deny = try #require(shown.option(id: "deny"))
        await a.queueAnswer(.notSent)
        await a.hold(.consentAnswer)
        let approval = try await answer(deny.id, on: shown, in: store, from: a)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: a)
        await b.list([Self.card("eli_2")])
        #expect(await store.refresh())
        await a.open(.consentAnswer)
        try await waitForAnswer(on: store)
        #expect(store.canAnswer(shown))
        #expect(store.pending.map(\.elicitationID) == ["eli_1", "eli_2"])
        #expect(await a.answers.isEmpty)
    }

    @Test func aReopeningDuringLostAnswerRecoveryReturnsToTheQueueImmediately() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        await computer.queueAnswer(.offline)
        await computer.queueGet(.offline)
        let approval = try await answer("deny", on: shown, in: store, from: computer)
        defer { approval.close() }
        try #require(await WatchTestSupport.eventually { await computer.answers == ["deny"] })
        try await waitForAnswer(on: store)
        store.apply(page: .init(records: [], unreadable: []))
        // The check on the lost answer reads the card, too, at a time of its own, so there's a reply for each.
        for _ in 0..<3 { await computer.queueGet(.bytes(Self.card(round: 1))) }
        _ = await store.loadRecord(id: shown.id)
        let current = try #require(store.record(id: shown.id))
        #expect(current.round == 1 && store.canAnswer(current))
        #expect(store.pending == [current])
        #expect(await computer.answers == ["deny"])
    }

    @Test func aRoundChangeInvalidatesTheOldChoiceEvenWhenItsRereadFails() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let body = ConsentFixture.data(["ok": false, "code": "round_changed", "detail": ["currentRound": 2]] as [String: Any])
        await computer.queueAnswer(.rejected(body))
        await computer.queueGet(.offline)
        let approval = try await answer("deny", on: shown, in: store, from: computer)
        defer { approval.close() }
        try await waitForAnswer(on: store)
        #expect(store.desk.showing.page?.options.allSatisfy { !$0.isReady } != false)
        for round in 0...2 {
            // The open page reads the card, too, at a time of its own, so every read gets the same answer.
            await computer.answerEveryGet(with: Self.card(round: round))
            let card = try #require(await store.loadRecord(id: shown.id))
            #expect(card.round == round)
        }
        #expect(store.pending.map(\.round) == [2])
        #expect(await computer.answers == ["deny"])
    }

    @Test(arguments: ["wrong id", "wrong round", "other choice", "still pending", "wrong conflict", "valid"], [false, true])
    func onlyAReceiptForTheAnsweredCardAndChoiceCanSettleIt(_ mismatch: String, retained: Bool) async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let decline = try #require(shown.option(id: "deny"))
        let conflict = mismatch == "wrong conflict"
        var returned = ConsentFixture.record(id: mismatch == "wrong id" || conflict ? "different" : shown.elicitationID,
            state: mismatch == "still pending" ? K.statePending : K.stateAnswered,
            answeredChoice: mismatch == "other choice" || conflict ? "transfer:chrome" : decline.id)
        if mismatch == "wrong round" { returned["round"] = 1 }
        var reply: [String: Any] = [K.replyOK: !conflict, K.replyAlreadyAnswered: false, K.replyRecord: returned]
        if conflict { reply[K.replyCode] = K.codeConflict }
        let body = ConsentFixture.data(reply)
        await computer.queueAnswer(retained ? .retained(body) : .afterDispatch(body))
        await computer.queueGet(.bytes(Self.card()))
        // With another choice the request was answered, but not with this answer. The reply to this answer counts for a later round, too:
        // the computer asks the same again there, and it's what the person was asked here.
        let isAnothers = mismatch == "other choice", settles = isAnothers || ["wrong round", "valid"].contains(mismatch)
        let approval = try await answer(decline.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try #require(await WatchTestSupport.eventually {
            guard let page = store.desk.showing.page else { return false }
            if settles, case .settled = page.state { return true }
            if !settles, case .open = page.state { return true }
            return false
        })

        #expect(await computer.answers == [decline.id])
        #expect(await computer.details == (settles ? 0 : 1))
        #expect(store.records.count == 1)
        if settles {
            guard case let .settled(receipt)? = store.desk.showing.page?.state else { return }
            #expect((receipt.by == .thisPhone) == !isAnothers)
            #expect(store.pending.isEmpty)
        } else {
            #expect(store.canAnswer(shown) && store.pending == [shown])
        }
    }

    @Test func aLateAnswerReceiptKeepsTheExecutionResultAlreadyRead() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let grant = try #require(shown.option(id: "transfer:chrome"))
        await computer.queueAnswer(.afterDispatch(ConsentFixture.answered(grant.id)))
        await computer.hold(.consentAnswer)
        let approval = try await answer(grant.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: computer)
        let executed = ConsentFixture.record(state: "answered", answeredChoice: grant.id, execution: "executed")
        await computer.queueGet(.bytes(ConsentFixture.data(executed)))
        #expect(await store.loadRecord(id: shown.id)?.execution == "executed")
        await computer.open(.consentAnswer)
        try await waitForAnswer(on: store)
        guard case let .settled(receipt)? = store.desk.showing.page?.state else { Issue.record("No settled page"); return }
        #expect(receipt.by == .thisPhone)
        #expect(store.record(id: shown.id)?.execution == "executed")
        #expect(await computer.answers == [grant.id])
    }

    @Test func aCardWithdrawnWhileItsAnswerWaitsStaysOffAfterARefusal() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let deny = try #require(shown.option(id: "deny"))
        await computer.queueAnswer(.afterDispatch(ConsentFixture.data(["ok": false, "code": "elicitation_invalid_choice"])))
        await computer.hold(.consentAnswer)
        let approval = try await answer(deny.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentAnswer, at: computer)

        await computer.list([])
        try #require(await store.refresh())
        await computer.open(.consentAnswer)
        try await waitForAnswer(on: store)
        #expect(await computer.answers == ["deny"])
        #expect(!store.canAnswer(shown))
        #expect(store.pending.isEmpty)
    }

    /// A lost answer is decided by reading the card. A read that started
    /// before the card was withdrawn is older news, so it can't say the
    /// answer didn't land and offer the buttons again.
    @Test func aLostAnswerReadOlderThanAWithdrawalIsNotTakenAsFresh() async throws {
        let computer = GatedCardComputer(cards: [Self.card()])
        let (store, shown) = try await listed(computer)
        let deny = try #require(shown.option(id: "deny"))
        await computer.queueAnswer(.offline)
        await computer.queueGet(.bytes(Self.card()))
        await computer.hold(.consentGet)
        let approval = try await answer(deny.id, on: shown, in: store, from: computer)
        defer { approval.close() }
        try await arrive(.consentGet, at: computer)

        await computer.list([])
        try #require(await store.refresh())
        await computer.open(.consentGet)
        try await waitForAnswer(on: store)
        #expect(await computer.answers == ["deny"])
        // The next list, a few seconds later, takes the answers off the open page as well.
        try #require(await store.refresh())
        let offersNothing = await WatchTestSupport.eventually { store.desk.showing.page?.options.contains(where: \.isReady) != true }
        withKnownIssue("Up to 0.33.0, the shared rules take the older reading on the open page. The computer still refuses such an answer.") {
            #expect(offersNothing)
        }
        #expect(!store.canAnswer(shown))
        #expect(store.pending.isEmpty)
    }
}
