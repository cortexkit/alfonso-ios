import Foundation
import SignedKit
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Asks read from several paired computers. Every computer's pending asks are
/// listed together in the order they were asked, and each ask is answered,
/// dismissed, clarified and re-read through the computer that listed it.
@Suite @MainActor struct AskSeveralComputersTests {
    /// Both computers' asks are listed together, in the order they were asked.
    @Test func everyComputersAsksAreListedInAskedOrder() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000), Self.ask("ask_c", at: 3_000)])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()
        #expect(model.asks.map(\.requestID) == ["ask_a", "ask_b", "ask_c"])
        #expect(model.status == .live)
        #expect(model.unreachableComputers.isEmpty)
    }

    /// An answer goes to the computer that listed the ask, and only there.
    @Test func anAnswerGoesToTheComputerThatListedTheAsk() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000)])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()
        await Self.answer("ask_b", with: model)
        #expect(await vm.answered == ["ask_b"])
        #expect(await studio.answered.isEmpty)
    }

    /// A dismissal and a clarification question go to the listing computer
    /// too.
    @Test func dismissalsAndQuestionsGoToTheListingComputer() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000)])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()

        _ = await model.requestClarification(requestID: "ask_b", requestText: "Which branch?")
        #expect(await vm.questions == ["ask_b"])
        // The first tap arms the dismissal; the second sends it.
        _ = await model.dismissAsk(requestID: "ask_b", askerSessionID: "session_agent", expectedRevision: 1)
        let dismissed = await model.dismissAsk(requestID: "ask_b", askerSessionID: "session_agent", expectedRevision: 1)
        #expect(dismissed)
        #expect(await vm.dismissed == ["ask_b"])
        #expect(await studio.questions.isEmpty)
        #expect(await studio.dismissed.isEmpty)
        #expect(model.asks.map(\.requestID) == ["ask_a"])
    }

    /// A computer that can't be read keeps its last asks listed, and the list
    /// stays live; only that computer is reported unreachable.
    @Test func aComputerThatCantBeReadKeepsItsLastAsks() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000)])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()

        await vm.stopAnswering()
        await model.refresh()
        #expect(model.asks.map(\.requestID) == ["ask_a", "ask_b"])
        #expect(model.status == .live)
        #expect(model.unreachableComputers == [1])
    }

    /// A question keeps its id when its Fonso moves, so a half-written answer
    /// goes along to the computer that lists the question now. Words that are
    /// already kept there stay.
    @Test(arguments: [false, true])
    func aHalfWrittenAnswerFollowsItsQuestion(newComputerHasWords: Bool) async throws {
        let folder = ReviewVectors.temporaryURL("ask-drafts")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let listed = Self.ask("ask_b", at: 2_000)
        let before = AskListViewModel(clients: [AskComputer(asks: [listed], computerID: "studio"),
                                                AskComputer(asks: [], computerID: "vm")],
                                      askDrafts: AskDraftStore(directory: folder))
        await before.refresh()
        let ask = try #require(before.asks.first)
        before.preserveDraft(for: ask, clarification: nil, answer: "Ship it on")
        let written = try #require(before.preservedDraft(requestID: "ask_b"))
        let other = PreservedDraft(question: ask.question, answer: "Wait")
        let newKey = AskDraftStore.Key(computerID: "vm", requestID: "ask_b")
        if newComputerHasWords { before.askDrafts.save(other, for: newKey) }

        let after = AskListViewModel(clients: [AskComputer(asks: [], computerID: "studio"),
                                               AskComputer(asks: [listed], computerID: "vm")],
                                     askDrafts: AskDraftStore(directory: folder))
        await after.refresh()

        #expect(after.preservedDraft(requestID: "ask_b") == (newComputerHasWords ? other : written))
        let saved = AskDraftStore(directory: folder)
        #expect(saved.draft(for: newKey) == (newComputerHasWords ? other : written))
        #expect((saved.draft(for: .init(computerID: "studio", requestID: "ask_b")) == nil) == !newComputerHasWords)
    }

    /// The agent moved to another computer, and its ask was answered there. The silent computer's old copy leaves the list once the new one
    /// has answered a read that began after the move was known. Without a confirmed place nothing leaves.
    @Test(arguments: ["moved", "unconfirmed", "same", "bothSilent", "nameless"])
    func aSilentComputersAskLeavesOnceItsAgentLivesElsewhere(_ situation: String) async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000, agent: situation == "nameless" ? nil : "agent-lark")])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let joined = JoinedLists(clients: [studio, vm])
        let model = AskListViewModel(clients: [studio, vm], joined: joined)
        joined.hears([(0, .names(logPosition: 1, fonsos: ["agent-lark"])), (0, Self.place(.heldHere, 1)), (1, Self.place(.heldElsewhere, 1))])
        await model.refresh()
        #expect(model.asks.map(\.requestID) == ["ask_a", "ask_b"])

        await studio.stopAnswering()
        if situation == "bothSilent" { await vm.stopAnswering() }
        joined.hears([(0, .silent(5_000)), (1, Self.place(situation == "same" ? .heldElsewhere : .heldHere, situation == "same" ? 1 : 2,
                                                           isSure: situation != "unconfirmed"))])
        #expect(model.asks.contains { $0.requestID == "ask_a" }, "it left before its new computer was read again")
        await model.refresh()
        #expect(model.asks.map(\.requestID) == (situation == "moved" ? ["ask_b"] : ["ask_a", "ask_b"]))
    }

    /// While its agent moves, an ask is in neither computer's list for a moment. It stays, and with it its open page, until the new computer
    /// has delivered its own list.
    @Test(arguments: [true, false]) func anAskStaysWhileItsAgentMoves(arrives: Bool) async {
        let ask = Self.ask("ask_a", at: 1_000, agent: "agent-lark")
        let studio = AskComputer(asks: [ask], computerID: "studio"), vm = AskComputer(asks: [], computerID: "vm")
        let joined = JoinedLists(clients: [studio, vm])
        let model = AskListViewModel(clients: [studio, vm], joined: joined)
        joined.hears([(0, .names(logPosition: 1, fonsos: ["agent-lark"])), (0, Self.place(.heldHere, 1)), (1, Self.place(.heldElsewhere, 1))])
        await model.refresh()
        var asked = 0
        model.refreshPlaces = {
            asked += 1
            joined.hears([(0, Self.place(.heldElsewhere, 2)), (1, Self.place(.heldHere, 2))])
        }

        await studio.forget("ask_a")
        await vm.hold()
        let refresh = Task { await model.refresh() }
        await #expect(WatchTestSupport.eventually { asked == 1 && joined.questions.first?.listed == false })
        #expect(model.asks.map(\.requestID) == ["ask_a"])

        if arrives { await vm.list(ask, as: "ask_a") }
        await vm.letGo()
        _ = await refresh.value
        #expect(model.asks.map(\.requestID) == ["ask_a"], "the new computer's list was begun before the move was known")
        await model.refresh()
        #expect(model.asks.map(\.requestID) == (arrives ? ["ask_a"] : []))
        if arrives {
            await Self.answer("ask_a", with: model)
            #expect(await vm.answered == ["ask_a"])
        }
    }

    private static func place(_ status: OneList.PlaceStatus, _ epoch: Int64, isSure: Bool = true) -> OneList.Said.Part {
        .places([.init(fonso: "agent-lark", status: status, known: true, stale: !isSure, epoch: epoch, holderBox: nil, holderName: nil)])
    }

    /// When no computer's asks list can be read, the model keeps the asks it
    /// already had. The failed read is counted toward the home screen's
    /// out-of-date notice (`staleAskLists`, after `staleAfterFailedReads`
    /// failures in a row), and it doesn't change `status`, which an open ask
    /// page shows.
    @Test func noComputerReadableKeepsTheListAndLeavesTheStatus() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000)])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()

        await studio.stopAnswering()
        await vm.stopAnswering()
        let refreshed = await model.refresh()
        #expect(!refreshed)
        #expect(model.status == .live)
        #expect(model.asks.map(\.requestID) == ["ask_a", "ask_b"])
        #expect(model.unreachableComputers == [0, 1])
        #expect(model.staleAskLists.isEmpty, "one failed read already read as stale")
    }

    /// One ask listed by two computers, as after its agent moved, is listed
    /// once: the newer revision, answered through the computer whose copy
    /// that is.
    @Test func anAskTwoComputersListIsListedOnce() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000, revision: 1)])
        let vm = AskComputer(asks: [Self.ask("ask_a", at: 1_000, revision: 2)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()
        #expect(model.asks.map(\.requestID) == ["ask_a"])
        #expect(model.asks.first?.revision == 2)

        await Self.answer("ask_a", with: model)
        #expect(await vm.answered == ["ask_a"])
        #expect(await studio.answered.isEmpty)
    }

    /// An ask no computer has listed yet, as one opened from a notification, is
    /// looked for on every computer, and answered where it was found.
    @Test func anUnlistedAskIsFoundOnWhicheverComputerHasIt() async {
        let studio = AskComputer(asks: [])
        let vm = AskComputer(asks: [], records: ["ask_z": Self.ask("ask_z", at: 4_000)])
        let model = AskListViewModel(clients: [studio, vm])

        let detail = await model.loadDetail(requestID: "ask_z")
        #expect(detail?.requestID == "ask_z")
        await Self.answer("ask_z", with: model)
        #expect(await vm.answered == ["ask_z"])
        #expect(await studio.answered.isEmpty)
    }

    /// An ask is gone only when no computer has it: the computer that listed
    /// it may no longer, because its agent moved.
    @Test func anAskIsGoneOnlyWhenNoComputerHasIt() async {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000)])
        let vm = AskComputer(asks: [], records: ["ask_a": Self.ask("ask_a", at: 1_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()

        await studio.forget("ask_a")
        #expect(await model.loadDetail(requestID: "ask_a")?.requestID == "ask_a")
        #expect(model.actionNotice == nil)

        await vm.forget("ask_a")
        #expect(await model.loadDetail(requestID: "ask_a") == nil)
        #expect(model.actionNotice?.text == "Ask no longer exists")
    }

    /// A push about an ask reads it from the computer that has it. Read from
    /// the first computer alone, which doesn't have it, an open ask on the
    /// second was taken as settled and its screen closed.
    @Test func aPushAboutAnAskReadsItWhereItLives() async {
        let studio = AskComputer(asks: [])
        let vm = AskComputer(asks: [Self.ask("ask_b", at: 2_000)])
        let model = AskListViewModel(clients: [studio, vm])
        let hub = LiveUpdateHub(toasts: ToastCenter(lifetime: .seconds(600)))
        hub.attach(store: model)
        hub.focus("ask_b")

        await hub.deliverAndWait(.askAppeared(requestID: "ask_b", eventAtMs: 3_000))
        #expect(model.goneAsk == nil, "the open ask was taken as settled")
        #expect(model.liveRecord(for: "ask_b")?.isPending == true)
    }

    /// A tapped notification names the computer that sent it, so an ask no
    /// computer has listed yet is read from that computer first, and answered
    /// there.
    @Test func aNotifiedAskIsReadFromTheComputerThatSentIt() async throws {
        let studio = AskComputer(asks: [], records: ["ask_z": Self.ask("ask_z", at: 4_000)])
        let vm = AskComputer(asks: [], records: ["ask_z": Self.ask("ask_z", at: 4_000)])
        let model = AskListViewModel(clients: [studio, vm])
        model.notePushOrigin(requestID: "ask_z", computer: 1)

        #expect(try await model.lookUpRecord(requestID: "ask_z")?.requestID == "ask_z")
        #expect(await vm.gets == ["ask_z"])
        #expect(await studio.gets.isEmpty)
        await Self.answer("ask_z", with: model)
        #expect(await vm.answered == ["ask_z"])
        #expect(await studio.answered.isEmpty)
    }

    /// The computer that listed an ask still comes before the one a
    /// notification named, since an ask moves with its agent.
    @Test func theListingComputerComesBeforeTheNotifiedOne() async throws {
        let studio = AskComputer(asks: [Self.ask("ask_a", at: 1_000)])
        let vm = AskComputer(asks: [], records: ["ask_a": Self.ask("ask_a", at: 1_000)])
        let model = AskListViewModel(clients: [studio, vm])
        await model.refresh()
        model.notePushOrigin(requestID: "ask_a", computer: 1)

        _ = try await model.lookUpRecord(requestID: "ask_a")
        #expect(await studio.gets == ["ask_a"])
        #expect(await vm.gets.isEmpty)
    }

    /// A computer index outside the paired computers is ignored, and the ask
    /// is looked for in the usual order.
    @Test func aNotifiedComputerOutsideThePairedOnesIsIgnored() async throws {
        let studio = AskComputer(asks: [], records: ["ask_q": Self.ask("ask_q", at: 1_000)])
        let vm = AskComputer(asks: [])
        let model = AskListViewModel(clients: [studio, vm])
        model.notePushOrigin(requestID: "ask_q", computer: 5)

        #expect(try await model.lookUpRecord(requestID: "ask_q")?.requestID == "ask_q")
        #expect(await studio.gets == ["ask_q"])
    }

    /// Opening an ask from a notification tells a computer that can't be read
    /// apart from one that no longer has the ask, and names the computer the
    /// notification came from. Calling the ask withdrawn while its computer was
    /// offline is what the page used to do.
    @Test func openingAnAskTellsAnOfflineComputerFromAGoneAsk() async {
        let studio = AskComputer(asks: [])
        let vm = AskComputer(asks: [], records: ["ask_z": Self.ask("ask_z", at: 4_000)])
        let model = AskListViewModel(clients: [studio, vm])
        model.notePushOrigin(requestID: "ask_z", computer: 1)

        await vm.stopAnswering()
        guard case .unreachable(computer: 1) = await model.openRecord(requestID: "ask_z") else {
            Issue.record("an offline computer's ask wasn't reported as unreachable on that computer")
            return
        }
        await vm.startAnswering()
        guard case let .found(record) = await model.openRecord(requestID: "ask_z") else {
            Issue.record("the ask didn't open once its computer answered")
            return
        }
        #expect(record.requestID == "ask_z")
        await vm.forget("ask_z")
        guard case .gone(computer: 1) = await model.openRecord(requestID: "ask_z") else {
            Issue.record("an ask no computer has wasn't reported gone from its computer")
            return
        }
    }

    /// With no notification naming a computer, the one computer that failed
    /// is named; when several failed, none is.
    @Test func anOfflineComputerIsNamedOnlyWhenItIsTheOneThatFailed() async {
        let studio = AskComputer(asks: [])
        let vm = AskComputer(asks: [])
        let model = AskListViewModel(clients: [studio, vm])
        await vm.stopAnswering()
        guard case .unreachable(computer: 1) = await model.openRecord(requestID: "ask_q") else {
            Issue.record("the one computer that failed wasn't named")
            return
        }
        await studio.stopAnswering()
        guard case .unreachable(computer: nil) = await model.openRecord(requestID: "ask_q") else {
            Issue.record("a computer was named when several failed and none was expected")
            return
        }
    }

    /// Answers an ask the way the screen does: the first tap arms the answer
    /// and the second sends it.
    private static func answer(_ requestID: String, with model: AskListViewModel) async {
        let revision = model.liveRecord(for: requestID)?.revision ?? 1
        _ = await model.submitAnswer("Yes", requestID: requestID, expectedRevision: revision)
        _ = await model.submitAnswer("Yes", requestID: requestID, expectedRevision: revision)
    }

    private static func ask(_ id: String, at askedAt: Int64, revision: Int? = nil, agent: String? = nil) -> String {
        var fields: [String: Any] = [
            "requestID": id, "question": "A test ask.", "askedAt": askedAt,
            "askerSessionID": "session_agent", "options": [["label": "Yes"]],
        ]
        if let revision { fields["revision"] = revision }
        fields["askerAgentID"] = agent
        return String(data: try! JSONSerialization.data(withJSONObject: fields), encoding: .utf8)!
    }
}

/// One paired computer's prefrontal as the ask engine sees it: its pending asks, the
/// records `ask.get` serves, and every answer, dismissal and question it
/// receives.
private actor AskComputer: ManagementClient {
    nonisolated let computerID: String?
    private var asks: [String: String]
    private var order: [String]
    private var records: [String: String]
    private var answering = true
    private(set) var answered: [String] = []
    private(set) var dismissed: [String] = []
    private(set) var questions: [String] = []
    /// Every ask id `ask.get` was asked for, in order.
    private(set) var gets: [String] = []

    /// `asks` are the pending list, as record JSON in the order served;
    /// `records` are further records only `ask.get` finds.
    init(asks: [String], records: [String: String] = [:], computerID: String? = nil) {
        self.computerID = computerID
        var listed: [String: String] = [:]
        var order: [String] = []
        for json in asks {
            let id = LiveUpdateTestRecords.decode(json).requestID
            listed[id] = json
            order.append(id)
        }
        self.asks = listed
        self.order = order
        self.records = records
    }

    func stopAnswering() { answering = false }
    func startAnswering() { answering = true }

    private var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The next list doesn't come before `letGo`.
    func hold() { isHeld = true }
    func letGo() {
        isHeld = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func list(_ json: String, as id: String) {
        asks[id] = json
        order.append(id)
    }

    /// The computer stops listing the ask and no longer finds it.
    func forget(_ id: String) {
        asks[id] = nil
        order.removeAll { $0 == id }
        records[id] = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard answering else { throw ManagementCallError(message: "unreachable") }
        let id = params["requestID"] as? String ?? ""
        switch method {
        case FedOperation.askListPendingForUser.rawValue:
            if isHeld { await withCheckedContinuation { waiting.append($0) } }
            return Data("{\"asks\":[\(order.compactMap { asks[$0] }.joined(separator: ","))]}".utf8)
        case FedOperation.askGet.rawValue:
            gets.append(id)
            return Data((asks[id] ?? records[id] ?? "null").utf8)
        case FedOperation.askPersistAnswer.rawValue:
            answered.append(id)
            let reply: [String: Any] = [
                "ok": true,
                "request": [
                    "requestID": id, "askerSessionID": "session_agent", "question": "A test ask.",
                    "askedAt": 1_000, "answeredAt": 5_000, "answer": params["answer"] as? String ?? "",
                ],
            ]
            forget(id)
            return try JSONSerialization.data(withJSONObject: reply)
        case FedOperation.askResolveUserAskChecked.rawValue:
            dismissed.append(id)
            forget(id)
            return try JSONSerialization.data(withJSONObject: ["ok": true])
        case FedOperation.askRequestClarification.rawValue:
            questions.append(id)
            let reply: [String: Any] = [
                "requestID": id,
                "thread": [["who": "user", "text": params["requestText"] as? String ?? "", "atMs": 1_000]],
            ]
            return try JSONSerialization.data(withJSONObject: reply)
        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }
}
