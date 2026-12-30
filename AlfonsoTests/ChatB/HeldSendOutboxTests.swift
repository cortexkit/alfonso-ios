import Foundation
import QuartzCore
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

@MainActor
struct HeldSendOutboxTests {
    enum Arrival: CaseIterable { case waitingRowFirst, receiptFirst, storedRowFirst }

    @Test(arguments: Arrival.allCases)
    func theThinkingTrackerAcceptsTheSendOnlyOnce(arrival: Arrival) async throws {
        let rig = SendingRig()
        let address = SendingRules.Address(computer: "studio", harness: "opencode2", session: "ses_1")
        let own = ChatOwnMessages(outbox: rig.driver, store: .scratch(), chat: address, fonso: "mila")
        own.open()
        let tracker = ThinkingSendTracker.session(address.session, computer: address.computer, outbox: rig.driver)
        let owner = NSObject()
        let letter = SendingRig.letter("The message seeking a reply")
        var accepted: [String] = []
        tracker.observe(owner: owner) { event in
            if case let .accepted(id, _) = event { accepted.append(id) }
        }
        defer {
            withExtendedLifetime(owner) {}
            tracker.firstWords(id: letter.id)
            rig.studio.letGo()
            own.close()
        }
        rig.studio.answers(InstantSendTests.enqueue, .held(then: #"{"ok":true}"#))
        rig.studio.comes()
        tracker.tapped(id: letter.id, at: CACurrentMediaTime(), connection: "test-\(letter.id)", busy: false)
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.asked(InstantSendTests.enqueue).count == 1 })

        if arrival == .receiptFirst {
            try #require(await rig.eventually {
                rig.studio.letGo()
                return accepted == [letter.id]
            })
        }
        let sample = arrival == .storedRowFirst
            ? ChatListSample.person(letter.text, message: 1, id: letter.id)
            : ChatListSample.waiting(letter.text, id: letter.id)
        let row = try #require(ChatListEntry(sample.raw))
        own.list(.init(entries: [row], givesBack: true, isSure: true))
        if arrival == .receiptFirst {
            try #require(await rig.eventually { rig.driver.message(letter.id)?.offers.edit == true })
        } else {
            try #require(await rig.eventually { accepted == [letter.id] })
            rig.studio.letGo()
            await WatchTestSupport.settle()
        }
        #expect(accepted == [letter.id])
        #expect(rig.studio.asked(InstantSendTests.enqueue).count == 1)
    }

    private struct StoppedAtTheDisk: Error {}

    private final class Interruption: Sendable {
        enum When: Sendable { case beforeCommit, afterCommit }
        private let when = LockedValue<When?>(nil)
        func at(_ step: When) { when.withLock { $0 = step } }
        func interrupt(_ step: WrittenStore.Step) throws {
            let hit = when.withLock { when in
                switch (when, step) {
                case (.beforeCommit?, .beforeCommit), (.afterCommit?, .afterCommit):
                    when = nil
                    return true
                default: return false
                }
            }
            if hit { throw StoppedAtTheDisk() }
        }
    }

    @MainActor private struct Fixture {
        let rig = SendingRig()
        let interruption = Interruption()
        let id = OutboxDriver.newID()
        let bytes = Data("The map".utf8)

        func open() -> OutboxDriver {
            let storage = WrittenStore(directory: rig.folder, beforeDiskChange: interruption.interrupt)
            let outbox = OutboxDriver(store: storage, drafts: UnsentDraftStore(storage: storage), computers: rig.computers,
                                      clock: rig.clock.sending)
            outbox.hands.place = { [rig] in rig.fonsos[$0] }
            return outbox
        }

        func bringStoppedMessage(to driver: OutboxDriver) async throws {
            let photo = SendingRig.photo(bytes)
            let address = SendingRules.Address(computer: "studio", harness: "opencode2", session: "ses_1")
            let brought = SendingRules.Brought(id: id, firstID: nil, to: .fonso(fonso: "mila", mode: .steer), text: "One replacement",
                files: [photo.file], written: TurnedClock.begin,
                was: .stopped(why: .unknown, code: "runner_unavailable", since: TurnedClock.begin,
                              again: .newID(notBefore: nil), left: .chat(address)))
            try #require(await driver.takeIn(brought, from: .init(files: [photo.new])) == .done(id: id))
        }
    }

    private static let retry = "session.retry_unsent"

    /// A press that never gets an answer fails its test. Waiting for it would hold up all tests after it.
    private static func press(_ id: String, on driver: OutboxDriver) async throws -> SendingRules.Answer {
        var answer: SendingRules.Answer?
        let press = Task { answer = await driver.sendAgain(id) }
        defer { press.cancel() }
        try #require(await WatchTestSupport.eventually { answer != nil }, "the press got no answer")
        return try #require(answer)
    }

    private static func offers(_ page: ChatOwnMessages, _ id: String) -> Bool { page.buttons(of: id).contains { $0.command == .sendAgain } }

    @Test func aPressThatIsNotStoredSendsNothingAndLeavesTheMessageUsable() async throws {
        let fixture = Fixture(), studio = fixture.rig.studio
        let driver = fixture.open()
        try await fixture.bringStoppedMessage(to: driver)
        studio.comes()
        let page = fixture.rig.chatOffersAgain(fixture.id, by: driver)
        defer { page.close() }
        // The computer and the list are heard one after the other, and each can begin a write. The interruption is meant for the press.
        var quiet = 0
        try #require(await fixture.rig.eventually {
            quiet = Self.offers(page, fixture.id) && !driver.isWriting ? quiet + 1 : 0
            return quiet == 20
        })
        fixture.interruption.at(.beforeCommit)
        #expect(try await Self.press(fixture.id, on: driver) == .notStored)
        #expect(driver.messages().map(\.id) == [fixture.id])
        #expect(studio.asked(Self.retry).isEmpty)

        studio.answers(Self.retry, .accepted)
        try #require(await fixture.rig.eventually { Self.offers(page, fixture.id) })
        guard case let .done(replacement) = try await Self.press(fixture.id, on: driver) else {
            Issue.record("Couldn't send it again after storage recovered")
            return
        }
        let request = try #require(studio.asked(Self.retry).first)
        #expect(replacement != fixture.id && request["clientMessageId"] as? String == replacement)
        #expect(request["previousClientMessageId"] as? String == fixture.id)
        #expect(studio.asked("upload.chunk").isEmpty && studio.asked(InstantSendTests.enqueue).isEmpty, "the computer has its own copy")
    }

    /// The answer got lost and the app ended. The same request goes again, under the same new id.
    @Test func aPressGoesOnAfterTheAppHasEnded() async throws {
        let fixture = Fixture(), studio = fixture.rig.studio
        let first = fixture.open()
        try await fixture.bringStoppedMessage(to: first)
        studio.comes()
        studio.answers(Self.retry, .lost, .accepted)
        let page = fixture.rig.chatOffersAgain(fixture.id, by: first)
        try #require(await fixture.rig.eventually { Self.offers(page, fixture.id) })
        let press = Task { await first.sendAgain(fixture.id) }
        try #require(await fixture.rig.eventually { studio.asked(Self.retry).count == 1 && !first.isWriting })
        page.close()
        await first.stop()
        press.cancel()

        let reopened = fixture.open()
        await reopened.start()
        let after = fixture.rig.chatOffersAgain(fixture.id, by: reopened)
        defer { after.close() }
        fixture.rig.clock.turn(by: 60_000)
        reopened.tell(.tick)
        try #require(await fixture.rig.eventually { studio.asked(Self.retry).count == 2 })
        #expect(Set(studio.asked(Self.retry).map { $0["clientMessageId"] as? String }).count == 1)
        #expect(await fixture.rig.eventually { reopened.message(fixture.id) == nil })
        #expect(studio.asked("upload.chunk").isEmpty && studio.asked(InstantSendTests.enqueue).isEmpty)
    }

    @Test func aDeletedMessageStaysAwayAfterTheAppHasEnded() async throws {
        let fixture = Fixture()
        let first = fixture.open()
        try await fixture.bringStoppedMessage(to: first)
        fixture.interruption.at(.afterCommit)
        #expect(await first.delete(fixture.id) == .done(id: fixture.id))
        await first.stop()

        let reopened = fixture.open()
        await reopened.start()
        fixture.rig.studio.comes()
        await WatchTestSupport.settle()
        #expect(reopened.messages().isEmpty)
        #expect(fixture.rig.studio.asked.isEmpty)
    }
}
