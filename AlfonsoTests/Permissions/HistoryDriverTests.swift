import Foundation
import SignedKit
import Synchronization
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct HistoryDriverTests: AsyncPredicateTestWaits {
    private typealias Computer = AnswerHistoryComputer
    private static let time = Computer.servedAt

    private func studio(count: Int = 1) -> Computer {
        Computer("studio", (0..<count).map { Computer.entry("\($0)", at: Self.time - Int64($0 + 1), title: "Request \($0)") })
    }

    @Test func aReadThatEndsAfterClosingDoesNotOpenTheHistoryAgain() async throws {
        let computer = studio(), gate = SecretTestGate()
        await computer.hold(on: gate)
        let driver = HistoryFixture.driver([computer])
        driver.open()
        await gate.waitUntilEntered()
        driver.close()
        await computer.hold(on: nil)
        await gate.release()
        #expect(driver.page() == nil && driver.answer() == nil)
        driver.open()
        try #require(await eventually { HistoryFixture.titles(driver) == ["Request 0"] })
        #expect(await computer.questions.count == 2)
    }

    @Test func aSlowComputersAnswerIsUsedWhenItComes() async throws {
        let clock = HistoryTestClock(), gate = SecretTestGate(), fast = studio()
        let slow = Computer("orchard", [Computer.entry("late", at: Self.time, title: "Late answer")])
        await slow.hold(on: gate)
        let driver = HistoryFixture.driver([fast, slow], clock: clock)
        driver.open()
        await gate.waitUntilEntered()
        #expect(HistoryFixture.titles(driver).isEmpty)
        clock.advance(5_001)
        try #require(await eventually { HistoryFixture.titles(driver) == ["Request 0"] })
        let says = PermissionSays(now: .now)
        #expect(driver.page()?.notes.contains { says($0.title).text.contains("Orchard") } == true)
        await gate.release()
        try #require(await eventually { HistoryFixture.titles(driver) == ["Late answer", "Request 0"] })
        #expect(driver.page()?.notes.isEmpty == true)
        #expect(await slow.questions.count == 1)
    }

    @Test func moreCarriesTheRulesCursorWithoutRepeatingARead() async throws {
        let computer = studio(count: 51)
        let driver = HistoryFixture.driver([computer])
        driver.open()
        try #require(await eventually { driver.page()?.more == .can })
        #expect(HistoryFixture.titles(driver) == (0..<50).map { "Request \($0)" })
        driver.more()
        driver.more()
        try #require(await eventually { HistoryFixture.titles(driver).count == 51 })
        #expect(HistoryFixture.titles(driver).last == "Request 50")
        #expect(await computer.questions == [
            .init(answeredBy: "person", agentID: nil, before: nil, limit: 50),
            .init(answeredBy: "person", agentID: nil, before: "50", limit: 50),
        ])
        #expect(driver.page()?.more == HistoryRules.More.none)
    }

    private func askDelete(_ driver: HistoryDriver) async throws -> HistoryRules.QuestionWords {
        driver.open()
        try #require(await eventually { driver.page()?.delete.map(\.computer) == ["studio"] })
        driver.tell(.pressDelete(computer: "studio"))
        return try #require(driver.question())
    }

    private func deletionEnded(_ driver: HistoryDriver) async throws -> String {
        try #require(await eventually { driver.page()?.deletions.first?.isOver == true })
        let status = try #require(driver.page()?.deletions.first)
        return PermissionSays(now: .now)(status.words.title).text
    }

    @Test func aRefusedDeleteHasExactlyOneCheckAndOneSend() async throws {
        let computer = studio(), reasons = Mutex<[String]>([])
        await computer.deletes(.refused)
        let driver = HistoryFixture.driver([computer], check: { reason in
            reasons.withLock { $0.append(reason) }
            return .verified
        })
        let question = try await askDelete(driver)
        #expect(await computer.deletions.isEmpty)
        driver.tell(.confirm(id: question.id))
        driver.tell(.confirm(id: question.id))
        let result = try await deletionEnded(driver)
        #expect(result.contains("refused"))
        #expect(reasons.withLock { $0 } == [PermissionSays(now: .now)(question.reason).text])
        #expect(await computer.deletions == [Data(#"{"userPresence":"verified"}"#.utf8)])
        #expect(await computer.settlements.isEmpty)
        #expect(HistoryFixture.titles(driver) == ["Request 0"])
    }

    @Test(arguments: [false, true])
    func aLostDeleteIsLookedUpAndNeverSentAgain(_ needsHistory: Bool) async throws {
        let computer = studio()
        let marker = Computer.entry("deleted", at: Self.time + 1_000, title: "History deleted", answer: "Deleted", effect: "delete",
                                    extra: ["kind": "history_deleted"])
        await computer.deletes(needsHistory ? .lostUnrecorded : .lostAfter, leaving: marker)
        let driver = HistoryFixture.driver([computer])
        let question = try await askDelete(driver)
        driver.tell(.confirm(id: question.id))
        _ = try await deletionEnded(driver)
        try #require(await eventually { HistoryFixture.titles(driver) == ["History deleted"] })
        #expect(await computer.deletions.count == 1)
        #expect(await computer.settlements == ["consent.history_delete/first-effect"])
        #expect(await computer.questions.count == (needsHistory ? 3 : 2))
    }

    @Test func cancellingTheCheckDoesNotSendADelete() async throws {
        let computer = studio(), driver = HistoryFixture.driver([computer], check: { _ in .cancelled })
        let question = try await askDelete(driver)
        driver.tell(.confirm(id: question.id))
        let result = try await deletionEnded(driver)
        #expect(result == "The history on Studio wasn’t deleted. Verifying it’s you didn’t complete.")
        #expect(await computer.deletions.isEmpty)
        #expect(HistoryFixture.titles(driver) == ["Request 0"])
    }

    @Test func aCheckThatExpiresWhileWaitingToWriteDoesNotSendADelete() async throws {
        let computer = studio(), clock = HistoryTestClock(), gate = SecretTestGate()
        await computer.holdDispatch(on: gate)
        let driver = HistoryFixture.driver([computer], clock: clock)
        let question = try await askDelete(driver)
        driver.tell(.confirm(id: question.id))
        await gate.waitUntilEntered()
        clock.advance(60_000)
        await gate.release()
        _ = try await deletionEnded(driver)
        let sent = await computer.deletions, lookedUp = await computer.settlements
        #expect(sent.isEmpty && lookedUp.isEmpty)
        #expect(HistoryFixture.titles(driver) == ["Request 0"])
    }

    @Test func aDeleteThatLeavesEndsEvenAfterThePageCloses() async throws {
        let computer = studio(), gate = SecretTestGate()
        await computer.holdReply(on: gate)
        let driver = HistoryFixture.driver([computer])
        let question = try await askDelete(driver)
        driver.tell(.confirm(id: question.id))
        await gate.waitUntilEntered()
        driver.close()
        let closedAt = driver.changes
        await gate.release()
        try #require(await eventually { driver.changes > closedAt })
        #expect(driver.page() == nil)
        #expect(await computer.questions.count == 1)
        driver.open()
        _ = try await deletionEnded(driver)
        try #require(await eventually { driver.page()?.empty != nil && driver.page()?.isReading == false })
        #expect(await computer.deletions.count == 1)
    }
}
