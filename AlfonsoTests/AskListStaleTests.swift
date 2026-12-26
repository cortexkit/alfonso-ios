import Foundation
import Testing
@testable import Alfonso

/// A failed asks list read is background state. It never shows on an open
/// ask page, which reports only what the reader did there. After
/// `staleAfterFailedReads` failures in a row it puts a quiet line on the home
/// screen, since otherwise questions waiting on the reader could go missing
/// or out of date without a word.
@Suite @MainActor struct AskListStaleTests {
    /// An answer the computer records is followed by a list read. When that
    /// read is refused, the ask page still says only "Answer sent.": the
    /// refusal belongs to the list, not to the answer.
    @Test func aRefusedListReadAfterAnAnswerLeavesTheAskPageQuiet() async {
        let computer = ListRefusingComputer()
        let model = AskListViewModel(client: computer)
        _ = await model.loadDetail(requestID: "ask_a")
        // The first call arms the answer; the second sends it.
        _ = await model.submitAnswer("Yes", requestID: "ask_a", expectedRevision: 1)
        _ = await model.submitAnswer("Yes", requestID: "ask_a", expectedRevision: 1)

        #expect(await computer.answered == ["ask_a"])
        #expect(await computer.listReads >= 1, "the answer wasn't followed by a list read")
        #expect(AskDetailView.noticeText(for: "ask_a", notice: model.actionNotice) == "Answer sent.")
        #expect(model.status.message == nil,
                "the list refusal showed on the ask page: \(model.status.message ?? "")")
    }

    /// The list counts as out of date only after `staleAfterFailedReads`
    /// failed reads in a row, and a good read ends the run. The stale entry is
    /// false while the list has never been read successfully, and true once
    /// it has.
    @Test func severalFailedReadsInARowMakeTheListStale() async {
        let computer = ListRefusingComputer()
        let model = AskListViewModel(client: computer)
        for _ in 1..<AskListViewModel.staleAfterFailedReads { await model.refresh() }
        #expect(model.staleAskLists.isEmpty, "the list read as stale before enough failures")
        await model.refresh()
        #expect(model.staleAskLists == [0: false])

        await computer.setListError(nil)
        await model.refresh()
        #expect(model.staleAskLists.isEmpty, "a good read didn't end the run")

        await computer.setListError(URLError(.networkConnectionLost))
        for _ in 0..<AskListViewModel.staleAfterFailedReads { await model.refresh() }
        #expect(model.staleAskLists == [0: true])
    }

    /// A read stopped because its task was cancelled says nothing about the
    /// computer, so it never counts toward the run.
    @Test func aCancelledListReadIsNotCounted() async {
        let computer = ListRefusingComputer()
        await computer.setListError(CancellationError())
        let model = AskListViewModel(client: computer)
        for _ in 0..<(AskListViewModel.staleAfterFailedReads + 2) { await model.refresh() }
        #expect(model.staleAskLists.isEmpty)
    }

    /// A computer whose asks list keeps failing is listed behind the bell as
    /// what is true of it: "can't be refreshed" only when its list was read
    /// before, and "can't be read" when it never was, since asks are held only
    /// in memory and then none of its asks are on show. Each failing computer
    /// is named.
    @Test func eachFailingAsksListIsListedAsWhatIsTrue() {
        func titles(_ stale: [Int: Bool], approvals: [Int: Bool] = [:]) -> [String] {
            ComputerProblem.problems(
                computers: [(key: "studio", name: "Studio"), (key: "vm", name: "Test VM")],
                unreachable: [], asksStale: stale, approvalsStale: approvals, previous: [], now: Date()
            ).map(\.title)
        }
        #expect(titles([:]) == [])
        #expect(titles([0: false]) == ["Asks from Studio can't be read"])
        #expect(titles([0: true]) == ["Asks from Studio can't be refreshed"])
        #expect(titles([0: true, 1: false]) == ["Asks from Studio can't be refreshed", "Asks from Test VM can't be read"])
        #expect(titles([:], approvals: [0: true]) == ["Approvals from Studio can't be refreshed"])
        #expect(titles([1: true], approvals: [1: false])
            == ["Asks from Test VM can't be refreshed", "Approvals from Test VM can't be read"])
    }

    /// A computer whose agent list can't be read is listed as not answering,
    /// which explains its out-of-date asks and approval cards too, so neither
    /// is listed beside it.
    @Test func notAnsweringTakesThePlaceOfItsAsksAndApprovals() {
        let problems = ComputerProblem.problems(
            computers: [(key: "studio", name: "Studio")], unreachable: [0], asksStale: [0: true],
            approvalsStale: [0: true], previous: [], now: Date())
        #expect(problems.map(\.kind) == [.notAnswering])
    }


    /// The live home screen passes `askEngine.staleAskLists` and
    /// `elicitations.staleComputers` to its coordinator. No test here builds
    /// the SwiftUI view that makes the coordinator, so this checks the source
    /// of `HomeShellLiveHost.swift` for those lines instead. It first checks
    /// that the match rejects samples without either line, so it can't pass
    /// by matching nothing.
    @Test func theLiveHomeScreenPassesTheEnginesStaleLists() throws {
        func wired(_ source: String) -> Bool {
            let flat = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return flat.contains("asksStale: { projects.askEngine.staleAskLists },")
                && flat.contains("approvalsStale: { projects.elicitations.staleComputers },")
        }
        let sample = """
            unreadable: { (projects.unreadableAsks, projects.elicitations.unreadable) },
            asksStale: { projects.askEngine.staleAskLists },
            approvalsStale: { projects.elicitations.staleComputers },
            """
        #expect(wired(sample))
        #expect(!wired(sample.replacingOccurrences(of: "projects.askEngine.staleAskLists", with: "[:]")),
                "the check passes a home screen that never reads the stale asks lists")
        #expect(!wired(sample.replacingOccurrences(of: "projects.elicitations.staleComputers", with: "[:]")),
                "the check passes a home screen that never reads the stale approval lists")

        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)
        #expect(source.contains("func makeCoordinator() -> HomeShellLiveCoordinator"),
                "the scan didn't reach the home screen")
        #expect(wired(source), "the home screen doesn't pass the stale asks and approval lists to its coordinator")
    }
}

/// A fake computer that serves `ask.get` and records answers, but whose asks
/// list request (`ask.list_pending_for_user`) fails, by default with the
/// refusal code `session_scope_required`. `setListError` replaces that error,
/// and nil lets the list request succeed.
private actor ListRefusingComputer: ManagementClient {
    private(set) var listReads = 0
    private(set) var answered: [String] = []
    private var listError: (any Error)? = ManagementCallError(
        message: "head/session actions require a scoped route", code: "session_scope_required")

    func setListError(_ error: (any Error)?) { listError = error }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let id = params["requestID"] as? String ?? ""
        switch method {
        case FedOperation.askListPendingForUser.rawValue:
            listReads += 1
            if let listError { throw listError }
            return Data(#"{"asks":[]}"#.utf8)
        case FedOperation.askGet.rawValue:
            let record: [String: Any] = [
                "requestID": id, "question": "A test ask.", "askedAt": 1_000,
                "askerSessionID": "session_agent", "options": [["label": "Yes"]],
            ]
            return try JSONSerialization.data(withJSONObject: record)
        case FedOperation.askPersistAnswer.rawValue:
            answered.append(id)
            let reply: [String: Any] = [
                "ok": true,
                "request": [
                    "requestID": id, "askerSessionID": "session_agent", "question": "A test ask.",
                    "askedAt": 1_000, "answeredAt": 5_000, "answer": params["answer"] as? String ?? "",
                ],
            ]
            return try JSONSerialization.data(withJSONObject: reply)
        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }
}
