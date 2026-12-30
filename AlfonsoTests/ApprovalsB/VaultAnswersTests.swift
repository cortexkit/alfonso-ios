import Foundation
import SignedKit
import Synchronization
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the app does around the shared rules that bring a signed yes to its vault: it keeps the yes before it sends it, sends the same bytes
/// again, and takes them up after a new start. When something is sent, and what an answer means, is tested in `alfonso-rules`.
struct VaultAnswersTests {
    private static let vault = "aabbcc", cards = "ddeeff"
    /// Texts that change if somebody reads them and writes them anew.
    private static let params = " \n{\t\"large\" : 18446744073709551616123,\n \"signed\": \"\\u0041\"}\t"
    private static let answer = "{  \"choiceId\":\"allow\", \"elicitationId\":\"card:fiction\", \"text\":\"\\/\"}"
    private static let granted = Data(#"{"result":{"results":[{"request_id":"r1","outcome":"granted"}]}}"#.utf8)

    private final class Hands: VaultAnswerHands {
        struct State {
            var steady: Int64 = 0
            var sent: [ApprovalMachine.Call] = [], kept: [[String]] = []
            /// What the next calls end with. Without one, a call has no end.
            var ends: [SignedAnswers.Outcome] = []
            var failures = 0
        }

        let state = Synchronization.Mutex(State())
        let folder: URL
        init(_ folder: URL) { self.folder = folder }

        func now() -> ApprovalMachine.Now { let steady = state.withLock { $0.steady }; return .init(steady: steady, real: 10_000_000 + steady) }
        func sleep(_ duration: Duration) async throws {
            let until = now().steady + Int64(duration / .milliseconds(1))
            while now().steady < until { try await Task.sleep(for: .milliseconds(1)) }
        }
        func send(_ call: ApprovalMachine.Call, within milliseconds: Int64) async -> SignedAnswers.Outcome {
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            let end = state.withLock { state in
                state.sent.append(call)
                state.kept.append(files)
                return state.ends.isEmpty ? nil : state.ends.removeFirst()
            }
            guard let end else { try? await Task.sleep(for: .seconds(600)); return .unknown }
            return end
        }
        func register(on computer: String) async {}
        func note(_ failure: ApprovalMachine.Failure) { state.withLock { $0.failures += 1 } }
        func note(_ said: SignedAnswers.Said) {}
    }

    /// One run of the app. Its folder stays for the next one.
    private final class Run: Sendable {
        let hands: Hands, answers: VaultAnswers, folder: URL
        let news = Synchronization.Mutex<[ApprovalMachine.VaultNews]>([]), ofRecords = Synchronization.Mutex<[VaultAnswers.RecordsNews]>([])
        let handed = Synchronization.Mutex<[ApprovalMachine.Handed]>([])
        private let work: [Task<Void, Never>]

        init(_ folder: URL, computers: Set<String> = [vault, cards], ends: [SignedAnswers.Outcome]) {
            let hands = Hands(folder), answers = VaultAnswers(hands: hands, store: VaultAnswerStore(folder: folder), computers: computers)
            hands.state.withLock { $0.ends = ends }
            (self.hands, self.answers, self.folder) = (hands, answers, folder)
            let (told, more) = AsyncStream<ApprovalMachine.VaultNews>.makeStream(), (toldOfRecords, moreOfRecords) = AsyncStream<VaultAnswers.RecordsNews>.makeStream()
            work = [Task { await answers.run() }, Task { for await one in answers.news { more.yield(one) } },
                    Task { for await one in answers.recordsNews() { moreOfRecords.yield(one) } }]
            let news = self
            Task { [weak news] in for await one in toldOfRecords { news?.ofRecords.withLock { $0.append(one) } } }
            Task { [weak news] in for await one in told { news?.news.withLock { $0.append(one) } } }
            for computer in computers { answers.tell(computer, isHere: true) }
        }

        deinit { work.forEach { $0.cancel() } }

        func allow() {
            answers.take(.init(card: .init(computer: cards, id: "card:fiction", round: 2), vault: vault, call: .secretApprove, params: params, requests: ["r1"],
                               allOrNothing: false, answer: answer, tapped: 0, until: 10_900_000)) { [weak self] end in self?.handed.withLock { $0.append(end) } }
        }

        func confirm() {
            answers.take(.init(computer: vault, ids: ["r-one", "r-two"], params: params, about: "about them", until: 10_900_000))
        }

        var sent: [ApprovalMachine.Call] { hands.state.withLock { $0.sent } }
        var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

        func until(_ what: Comment, _ isSo: () -> Bool) async throws {
            for _ in 0..<5_000 where !isSo() {
                hands.state.withLock { $0.steady += 50 }
                try await Task.sleep(for: .milliseconds(2))
            }
            try #require(isSo(), what)
        }
    }

    private static func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("vault-answers-\(UUID().uuidString)") }

    @Test func aYesIsKeptBeforeItLeavesAndItsRequestHearsOfItAfterTheVault() async throws {
        let run = Run(Self.folder(), ends: [.ran(answer: .body(body: Self.granted)), .ran(answer: .body(body: Data(#"{"result":{"ok":true}}"#.utf8)))])
        run.allow()
        try await run.until("the request was told") { run.sent.count == 2 && run.files.isEmpty }
        #expect(run.handed.withLock { $0 } == [.kept])
        #expect(run.sent.map(\.computer) == [Self.vault, Self.cards] && run.sent.map(\.params) == [Self.params, Self.answer])
        #expect(run.hands.state.withLock { $0.kept[0] }.contains { $0.hasSuffix(".vault.json") })
        #expect(run.hands.state.withLock { $0.kept[1] }.contains { $0.hasSuffix(".card.json") })
        #expect(run.hands.state.withLock { $0.failures } == 0)
    }

    @Test func aLostAnswerSendsTheSameBytesAgainAlsoAfterANewStart() async throws {
        let folder = Self.folder()
        var run: Run? = Run(folder, ends: [.unknown])
        run?.allow()
        try await run?.until("it left twice") { run?.sent.count == 2 }
        #expect(run?.sent.map(\.params) == [Self.params, Self.params])
        run = nil

        let next = Run(folder, ends: [.ran(answer: .body(body: Self.granted)), .ran(answer: .body(body: Data(#"{"result":{"ok":true}}"#.utf8)))])
        try await next.until("the new start went on") { next.sent.count == 2 }
        #expect(next.sent.map(\.params) == [Self.params, Self.answer])
        try await next.until("the page knows") { next.news.withLock { $0 }.contains { if case .allowed = $0.stage { true } else { false } } }
        #expect(next.handed.withLock { $0 }.isEmpty)
    }

    @MainActor @Test func recoveringAnAnswerDoesNotPlayFeedback() async throws {
        let name = "VaultAnswersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = SharedPreferences(shared: defaults, legacy: defaults)
        let events = Mutex(0)
        try await SharedPreferences.$injected.withValue(preferences) {
            try await Haptics.$recordingSink.withValue({ _ in events.withLock { $0 += 1 } }) {
                try await aLostAnswerSendsTheSameBytesAgainAlsoAfterANewStart()
            }
        }
        #expect(events.withLock { $0 } == 0)
    }

    /// Without its line on the disk, nobody could ask again after the app's end.
    @Test func aYesThatCannotBeKeptDoesNotLeave() async throws {
        let folder = Self.folder()
        try Data().write(to: folder)
        let run = Run(folder, ends: [.ran(answer: .body(body: Self.granted))])
        run.allow()
        try await run.until("the page heard") { !run.handed.withLock { $0 }.isEmpty }
        await run.answers.finishForTest()
        #expect(run.handed.withLock { $0 } == [.notSent] && run.sent.isEmpty)
    }

    @Test func signedRecordsAreKeptBeforeTheyLeaveAndGoAgainAfterANewStart() async throws {
        let folder = Self.folder()
        var run: Run? = Run(folder, ends: [.unknown])
        run?.confirm()
        try await run?.until("they left twice") { run?.sent.count == 2 }
        #expect(run?.hands.state.withLock { $0.kept[0] }.contains { $0.hasSuffix(".records.json") } == true)
        #expect(run?.sent.allSatisfy { $0.operation == "fleet.record_publish" && $0.computer == Self.vault && $0.params == Self.params } == true)
        run = nil

        let taken = Data(#"{"records":[{"id":"r-one","state":"queued"},{"id":"r-two","state":"queued"}]}"#.utf8)
        let next = Run(folder, ends: [.ran(answer: .body(body: taken))])
        try await next.until("the computer has them") { next.files.isEmpty && next.ofRecords.withLock { $0 }.last?.state == .taken }
        #expect(next.sent.map(\.params) == [Self.params])
        #expect(next.ofRecords.withLock { $0 }.allSatisfy { $0.about == "about them" && $0.computer == Self.vault })
        #expect(next.hands.state.withLock { $0.failures } == 0)
    }

    @Test func whatIsLeftOfARemovedComputerGoes() async throws {
        let folder = Self.folder()
        var run: Run? = Run(folder, ends: [])
        run?.allow()
        try await run?.until("it left") { run?.sent.count == 1 }
        run = nil
        let next = Run(folder, computers: [Self.cards], ends: [])
        try await next.until("its line is gone") { next.files.isEmpty }
        #expect(next.sent.isEmpty)
    }

    /// The names on the disk give nothing away, and an id of any length has a file.
    @Test func aLineHasOneFileOfItsOwn() throws {
        let store = VaultAnswerStore(folder: Self.folder()), long = String(repeating: "x/", count: 900)
        let cards = [("a", UInt64(1)), ("a", 2), (long, 1)].map { SignedAnswers.Card(computer: Self.cards, id: $0.0, round: $0.1) }
        for card in cards { try store.write(.yes(line: .init(card: card, vault: Self.vault, content: "c\(card.round)"))) }
        #expect(try store.found().vaults.map(\.card.id).sorted() == ["a", "a", long])
        try store.write(.yes(line: .init(card: cards[0], vault: Self.vault, content: "new")))
        #expect(try store.found().vaults.map(\.content).sorted() == ["c1", "c2", "new"])
        try store.deleteVaultLine(of: cards[0])
        try store.deleteVaultLine(of: cards[0])
        #expect(try store.found().vaults.count == 2 && store.found().computers == [Self.cards, Self.vault])
        store.forgetAll()
        #expect(try store.found().vaults.isEmpty)
    }
}
