import Foundation
import SignedKit
import Synchronization
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the app does around the shared rules for permissions: it reads each computer, carries each piece of work out once, and keeps the lists.
/// What is asked, shown and said is tested in `alfonso-rules`.
@MainActor
struct PermissionDriverTests {
    private typealias Rules = PermissionRules
    private nonisolated static let now = Date(timeIntervalSince1970: 1_060)
    private static let ale = Rules.HolderKey.fonso(id: "agent-alf")

    private func driver(_ hands: PretendPermissions, computers: [String] = ["studio"], delivery: VaultAnswers? = nil, disk: KeptLists? = nil) -> PermissionDriver {
        PermissionDriver(computers: computers.map { .init(id: $0, name: $0) }, hands: hands, delivery: delivery, disk: disk, now: { Self.now })
    }

    private func recorded() throws -> Data { try PretendPermissions.recorded("permissions-v1/list-all-ok.json", "reply") }

    private func subjects(_ driver: PermissionDriver, _ key: Rules.HolderKey = ale) -> [String] {
        driver.holder(key)?.rows.map { PermissionSays(now: Self.now).whole($0.title).text } ?? []
    }

    @Test func aComputerIsNotReadAgainWhileItsAnswerIsAwaited() async throws {
        let hands = PretendPermissions(["studio": .answer(body: try recorded())])
        let driver = driver(hands, computers: ["studio", "laptop"])
        driver.read()
        driver.read()
        await driver.readForTest()
        #expect(hands.said.reads.sorted() == ["laptop", "studio"])
        #expect(subjects(driver).contains("github.com"))
        await driver.readForTest()
        #expect(hands.said.reads.count == 4)
    }

    /// It answers before all its parts are there. While a page shows the lists, the computer is read again after five seconds, and behind another
    /// page it isn't.
    @Test func aComputerThatHasJustStartedIsReadAgainSoonWhileAPageIsInFront() async throws {
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: TestFolders.fixtures
            .appendingPathComponent("permissions-catalog-state-v1/cases.json"))) as? [String: Any])
        let steps = try #require((cases["cases"] as? [String: Any])?["no-module-local-desktop"] as? [[String: Any]])
        let hands = PretendPermissions(["studio": .answer(body: try JSONSerialization.data(withJSONObject: #require(steps.first?["reply"])))])
        let moment = LockedValue(Int64(0)), waits = LockedValue([Int64]())
        let clock = SendingClock(steady: { moment.withLock { $0 } }, wait: { left in
            waits.withLock { $0.append(left) }
            let end = moment.withLock { $0 } + left
            while moment.withLock({ $0 }) < end { try await Task.sleep(for: .milliseconds(5)) }
        })
        let driver = PermissionDriver(computers: [.init(id: "studio", name: "studio")], hands: hands, now: { Self.now }, clock: clock)
        await driver.readForTest()
        #expect(driver.page()?.empty.map { CauseText().string($0) } == "studio is still starting, so some of its permissions may be missing here.")
        #expect(waits.withLock { $0 }.isEmpty)

        let page = Task { await driver.follow() }
        try #require(await eventually { hands.said.reads.count == 2 && !waits.withLock { $0 }.isEmpty })
        moment.withLock { $0 += 5_000 }
        try #require(await eventually { hands.said.reads.count == 3 })
        page.cancel()
        await page.value
        moment.withLock { $0 += 60_000 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(hands.said.reads.count == 3)
    }

    @Test func aRevokeLeavesOnceAndIsProvenByTheNextList() async throws {
        var list = try #require(JSONSerialization.jsonObject(with: recorded()) as? [String: Any])
        let hands = PretendPermissions(["studio": .answer(body: try recorded())])
        let driver = driver(hands)
        await driver.readForTest()
        let row = try #require(driver.search("github.com")?.groups.first?.rows.first)
        hands.change { $0.end = .answer(body: (try? PretendPermissions.recorded("permissions-v1/revoke-revoked.json", "reply")) ?? Data()) }
        driver.tell(.press(row: row.key))
        try #require(await eventually { if case .question? = driver.asking() { true } else { false } })
        guard case let .question(question) = driver.asking() else { return }
        #expect(hands.said.calls.isEmpty)

        list["version"] = "after"
        var modules = try #require(list["modules"] as? [[String: Any]])
        modules[0]["grants"] = (modules[0]["grants"] as? [[String: Any]])?.filter { $0["id"] as? String != "grt_03" }
        list["modules"] = modules
        let after = try JSONSerialization.data(withJSONObject: list)
        hands.change { $0.lists["studio"] = .answer(body: after) }
        let choice = try #require(question.choices.first?.id)
        driver.tell(.confirm(id: question.id, choice: choice))
        driver.tell(.confirm(id: question.id, choice: choice))
        try #require(await eventually { !subjects(driver).contains("github.com") })
        #expect(hands.said.calls.map(\.params) == [#"{"module":"cerebellum","id":"grt_03"}"#])
        #expect(driver.asking() == nil)
    }

    /// The list from the last run stands there before anything is answered. One of an older build is of no use and goes.
    @Test func theListOfTheLastRunStandsThereAtOnce() async throws {
        let folder = URL.temporaryDirectory.appending(path: "permissions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appending(path: "older-build.json")
        try Data("{}".utf8).write(to: old)
        // One memory, as in the app: what it still has to write is on the disk before it looks what is there.
        let memory = KeptLists(folder: folder)
        let first = driver(PretendPermissions(["studio": .answer(body: try recorded())]), disk: memory)
        await first.readForTest()
        let shown = subjects(first)
        #expect(!shown.isEmpty)

        let next = driver(PretendPermissions(), disk: memory)
        try #require(await eventually { next.hasBegun })
        #expect(subjects(next) == shown)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        let other = driver(PretendPermissions(), computers: ["laptop"], disk: memory)
        try #require(await eventually { other.hasBegun })
        #expect(subjects(other).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }


    /// The sheet that asks for a signature, after a press on "Allow again…".
    private func sheet(of driver: PermissionDriver) async throws -> Rules.Sheet {
        await driver.readForTest()
        let row = try #require(driver.holder(.anyFonso)?.rows.first { $0.buttons.contains { $0.command == .allowAgain } })
        driver.tell(.press(row: row.key))
        try #require(await eventually { if case .sheet? = driver.asking() { true } else { false } })
        guard case let .sheet(sheet) = driver.asking() else { throw CancellationError() }
        return sheet
    }

    @Test func whatIsSignedGoesToTheDeliveryAndItsEndComesBack() async throws {
        let folder = URL.temporaryDirectory.appending(path: "signed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (list, preparation, now) = try PretendPermissions.liftPreparation()
        let hands = PretendPermissions(["studio": .answer(body: list)], now: now)
        hands.change { $0.preparation = .answer(body: preparation) }
        let carrier = Carrier()
        let delivery = VaultAnswers(hands: carrier, store: VaultAnswerStore(folder: folder), computers: ["studio"])
        let carrying = Task { await delivery.run() }
        defer { carrying.cancel() }
        delivery.tell("studio", isHere: true)
        let driver = driver(hands, computers: ["studio", "laptop"], delivery: delivery)
        let sheet = try await sheet(of: driver)
        #expect(hands.said.prepared.count == 1)
        let reads = hands.said.reads.count
        await driver.sign(sheet, reason: "")
        #expect(hands.said.signed.count == 1)
        try #require(await eventually { carrier.sent.withLock { $0.count } == 1 })
        let call = try #require(carrier.sent.withLock { $0.first })
        #expect(call.operation == "fleet.record_publish")
        // The delivery's news has reached the rules: they read the computer again.
        try #require(await eventually { hands.said.reads.count > reads })
    }

    @Test func theSystemsQuestionClosesWithItsSheet() async throws {
        let (list, preparation, now) = try PretendPermissions.liftPreparation()
        let hands = PretendPermissions(["studio": .answer(body: list)], now: now)
        hands.change { ($0.preparation, $0.leavesTheCheckOpen) = (.answer(body: preparation), true) }
        let driver = driver(hands, computers: ["studio", "laptop"])
        let sheet = try await sheet(of: driver)
        let signing = Task { await driver.sign(sheet, reason: "") }
        try #require(await eventually { hands.said.signed.count == 1 })
        // The rows aren't there any more, so there's nothing to say yes to.
        hands.change { $0.lists["studio"] = try? PretendPermissions.list([], module: "plexus", version: "later") }
        // A read that is still under way can bring the old rows.
        driver.read(only: "studio")
        try #require(await eventually { hands.said.closedChecks == 1 })
        await signing.value
    }

    private final class Carrier: VaultAnswerHands {
        let sent = Synchronization.Mutex<[ApprovalMachine.Call]>([])
        func now() -> ApprovalMachine.Now { .init(steady: 0, real: 20_000) }
        func sleep(_ duration: Duration) async throws { try await Task.sleep(for: .seconds(600)) }
        func send(_ call: ApprovalMachine.Call, within milliseconds: Int64) async -> SignedAnswers.Outcome {
            sent.withLock { $0.append(call) }
            return .ran(answer: .refused(code: "invalid_request", detail: nil, message: nil))
        }
        func register(on computer: String) async {}
        func note(_ failure: ApprovalMachine.Failure) {}
        func note(_ said: SignedAnswers.Said) {}
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}
