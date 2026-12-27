import Foundation
import Synchronization
import Testing
import UIKit
@testable import Alfonso

/// A steady clock a test moves by hand.
private final class SteadyClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(seconds: Int) { instant.withLock { $0 += .seconds(seconds) } }
}

struct ServedClockTests {
    private static let served: Int64 = 1_800_000_000_000

    private static func card(_ servedAtMs: Any) -> [String: Any] {
        var card = ConsentFixture.record()
        card["servedAtMs"] = servedAtMs
        return card
    }

    @Test func aReplyCountsFromWhenItsRequestWasSent() {
        let steady = SteadyClock()
        let clock = ServedClock(steadyNow: { steady.now })
        let sent = clock.moment()
        steady.advance(seconds: 2)
        clock.set(from: [Self.card(Self.served)], at: sent)
        #expect(clock.nowMillis() == 1_800_000_002_000)
        steady.advance(seconds: 60)
        #expect(clock.nowMillis() == 1_800_000_062_000)
    }

    @Test func aReplyOvertakenByANewerRequestChangesNothing() {
        let steady = SteadyClock()
        let clock = ServedClock(steadyNow: { steady.now })
        let older = clock.moment()
        steady.advance(seconds: 5)
        let newer = clock.moment()
        clock.set(from: [Self.card(Self.served)], at: newer)
        clock.set(from: [Self.card(Self.served + 900_000)], at: older)
        #expect(clock.nowMillis() == 1_800_000_000_000)
    }

    /// A time the phone can't use counts as missing: the clock keeps what it
    /// knew, and the card reads as it would without it.
    @Test func anUnusableTimeCountsAsMissing() throws {
        let plain = try ElicitationRecord(wire: ConsentFixture.record())
        let unusable: [Any] = [0, -1, 1_800_000_000_000.5, true, "1800000000000", NSNull(), UInt64.max, [1]]
        for value in unusable {
            let steady = SteadyClock()
            let clock = ServedClock(steadyNow: { steady.now })
            clock.set(from: [Self.card(value)], at: clock.moment())
            #expect(clock.nowMillis() == nil, "\(value)")
            clock.set(from: [Self.card(Self.served)], at: clock.moment())
            clock.set(from: [Self.card(value)], at: clock.moment())
            #expect(clock.nowMillis() == 1_800_000_000_000, "\(value)")
            #expect(try ElicitationRecord(wire: Self.card(value)) == plain, "\(value)")
        }
    }
}

/// Approvals' own recordings of the computer's time (`served-time-v1`). Its
/// clock moves between the calls, and stands in January 1970, so the phone's
/// own clock would call both cards expired.
@MainActor
struct ServedTimeSamplesTests {
    static func object(_ file: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/served-time-v1/\(file).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// A recorded reply as the phone's client hands it to the store.
    private static func reply(_ file: String, _ step: String) throws -> Data {
        let call = try #require(try object(file)[step] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(call["reply"]))
        return try FedManagementClient.decodeReply(body: body, method: try #require(call["method"] as? String))
    }

    private static func bench(_ file: String) async throws -> (ElicitationStore, ScriptedConsentClient, SteadyClock) {
        let client = ScriptedConsentClient(), steady = SteadyClock()
        await client.setList(try reply(file, "list"))
        await client.setGet(try reply(file, "get"))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 20) }, dispatchNow: { steady.now })
        await store.refresh()
        return (store, client, steady)
    }

    @Test(arguments: ["phone-consent", "phone-tool-permission"])
    func everyReplySetsTheComputersTime(_ file: String) async throws {
        let (store, client, steady) = try await Self.bench(file)
        let shown = try #require(store.pending.first)
        #expect(store.nowMillis(for: 0) == 15_000)
        await client.setGet(try Self.reply(file, "get"))
        #expect(await store.loadRecord(id: shown.id) == shown)
        #expect(store.nowMillis(for: 0) == 20_000)

        await client.setAnswer(try Self.reply(file, "answer"))
        let once = try #require(shown.options.first { $0.id == "allow_once" })
        steady.advance(seconds: 2)
        #expect(store.nowMillis(for: 0) == 22_000)
        let approval = OpenApprovalForTest(shown, in: store)
        defer { approval.close() }
        approval.tap(once.id, on: try await approval.ready(once.id))
        try #require(await WatchTestSupport.eventually { store.pending.isEmpty })
        #expect(await client.lastChoice() == "allow_once")
        #expect(store.nowMillis(for: 0) == 30_000)
        guard case .settled? = store.desk.showing.page?.state else { Issue.record("No settled page"); return }
    }

    @Test(arguments: ["phone-consent", "phone-tool-permission"])
    func anAnswerThatCameTooLateSetsItToo(_ file: String) async throws {
        let (store, client, _) = try await Self.bench(file)
        let shown = try #require(store.pending.first)
        await client.setAnswer(try Self.reply(file, "conflict"))
        let decline = try #require(shown.options.first { $0.effect.isDecline })
        let approval = OpenApprovalForTest(shown, in: store)
        defer { approval.close() }
        approval.tap(decline.id, on: try await approval.ready(decline.id))
        try #require(await WatchTestSupport.eventually { store.pending.isEmpty })
        #expect(await client.lastChoice() == "deny")
        #expect(store.nowMillis(for: 0) == 40_000)
    }
}

/// Cards are timed by the computer that holds them. `servedAtMs` is added to
/// recorded cards of kinds that Approvals hasn't recorded with it.
@MainActor
struct ComputerTimeStoreTests {
    /// The computer's time when it served the first card.
    private static let filed: Int64 = 1_800_000_000_000
    private struct Bench {
        let client: ScriptedConsentClient
        let store: ElicitationStore
        let phone: WallClock
        let steady: SteadyClock
    }

    private final class WallClock: Sendable {
        private let value: Synchronization.Mutex<Date>
        init(_ date: Date) { value = Synchronization.Mutex(date) }
        var date: Date { value.withLock { $0 } }
        func setAhead(seconds: Double) { value.withLock { $0 += seconds } }
    }

    private static func bench(phoneOffBy seconds: Double) -> Bench {
        let client = ScriptedConsentClient(), steady = SteadyClock()
        let phone = WallClock(Date(timeIntervalSince1970: Double(filed) / 1_000 + seconds))
        let store = ElicitationStore(clients: [client], now: { phone.date }, dispatchNow: { steady.now })
        return Bench(client: client, store: store, phone: phone, steady: steady)
    }

    private static func read(expiresIn: Int64, servedAtMs: Int64, in bench: Bench) async throws -> ElicitationRecord {
        let wire = try ConfigConsentSamples.typedCard {
            $0["createdAtMs"] = filed
            $0["expiresAtMs"] = filed + expiresIn
            $0["expiresInMs"] = max(0, filed + expiresIn - servedAtMs)
            $0["servedAtMs"] = servedAtMs
        }
        await bench.client.setGet(ConsentFixture.data(wire))
        let id = try #require(wire["elicitationId"] as? String)
        return try #require(await bench.store.loadRecord(id: id))
    }

    private static func page(_ record: ElicitationRecord, in bench: Bench) throws -> ApprovalPageTests.Phone {
        let wallTime = Int64(bench.phone.date.timeIntervalSince1970 * 1_000)
        return try ApprovalSignedPageTests.open(#require(record.served?.json), at: wallTime,
                                              servedAt: Int64(bench.store.nowMillis(for: record.computer)))
    }

    @Test func aFreshCardIsOpenOnAPhoneTenMinutesAhead() async throws {
        let bench = Self.bench(phoneOffBy: 600)
        let record = try await Self.read(expiresIn: 300_000, servedAtMs: Self.filed, in: bench)
        let phone = try Self.page(record, in: bench)
        let page = try #require(phone.page)
        guard case let .at(steady) = page.end else { Issue.record("No served deadline"); return }
        #expect(steady - phone.steady == 300_000)
        #expect(page.signed?.yes?.choice.id == "approve")
        #expect(UIKitComparison.visibleTexts(in: phone.view).contains { $0.contains("Expires in 5 min") })
    }

    @Test func aCardThatEndedOffersNothingOnAPhoneTenMinutesBehind() async throws {
        let bench = Self.bench(phoneOffBy: -600)
        let record = try await Self.read(expiresIn: -60_000, servedAtMs: Self.filed, in: bench)
        let phone = try Self.page(record, in: bench)
        let page = try #require(phone.page)
        guard case .over = page.state else { Issue.record("The page did not expire: \(page.state)"); return }
        #expect(page.signed?.yes == nil)
        #expect(!page.options.contains { $0.isReady })
    }

    @Test func settingThePhonesClockLeavesAnOpenCardAlone() async throws {
        let bench = Self.bench(phoneOffBy: 0)
        let record = try await Self.read(expiresIn: 300_000, servedAtMs: Self.filed, in: bench)
        let phone = try Self.page(record, in: bench)
        bench.phone.setAhead(seconds: 3_600)
        bench.steady.advance(seconds: 60)
        phone.advance(60_000)
        #expect(bench.store.nowMillis(for: record.computer) == UInt64(Self.filed + 60_000))
        let page = try #require(phone.page)
        guard case let .at(steady) = page.end else { Issue.record("No served deadline"); return }
        #expect(steady - phone.steady == 240_000)
        // At its end the card is read once more, and by then the computer's clock has gone on, too.
        let served = try #require(record.served?.json)
        var later = try #require(JSONSerialization.jsonObject(with: served) as? [String: Any])
        later["servedAtMs"] = Self.filed + 300_000
        let ended = ConsentFixture.data(later)
        phone.readCard = { [unowned phone] _ in .answered(body: ended, age: phone.age) }
        bench.steady.advance(seconds: 240)
        phone.advance(240_000)
        #expect(bench.store.nowMillis(for: record.computer) == UInt64(Self.filed + 300_000))
        guard case .over? = phone.page?.state else { Issue.record("The steady clock did not end the card"); return }
        #expect(phone.page?.signed?.yes == nil)
    }

    @Test func aSettingsApprovalIsSignedWithTheComputersTime() async throws {
        let bench = Self.bench(phoneOffBy: 600)
        _ = try await Self.read(expiresIn: 300_000, servedAtMs: Self.filed, in: bench)
        let record = try await Self.read(expiresIn: 300_000, servedAtMs: Self.filed + 7_000, in: bench)
        let phone = try Self.page(record, in: bench)
        phone.advance(1_000)
        let page = try #require(phone.page), yes = try #require(page.signed?.yes)
        phone.tell(.allow(version: page.version, length: yes.choice.id, things: yes.things))
        let expected: String
        if let confirmation = phone.page, let armed = confirmation.signed?.yes, armed.isArmed {
            phone.advance(1_000)
            phone.tell(.allow(version: confirmation.version, length: armed.choice.id, things: armed.things))
            expected = "1800000009000"
        } else {
            expected = "1800000008000"
        }
        guard case let .sign(_, _, statement)? = phone.asked.last(where: { if case .sign = $0 { true } else { false } }) else {
            Issue.record("No settings approval was prepared"); return
        }
        let members = try #require(JSONSerialization.jsonObject(with: statement) as? [String: String])
        #expect(members["issued_at_ms"] == expected)
    }

    /// Two computers whose clocks differ, and one whose Approvals is too old
    /// to send its time, which the phone's own clock stands in for.
    @Test func eachCardIsTimedByItsOwnComputer() async throws {
        let served: [Int64?] = [Self.filed + 600_000, Self.filed - 600_000, nil]
        var clients: [ScriptedConsentClient] = []
        for time in served {
            var card = try SandboxEscapeSamples.pending()
            card["expiresAtMs"] = Self.filed + 300_000
            card["expiresInMs"] = time.map { max(0, Self.filed + 300_000 - $0) }
            card["servedAtMs"] = time
            let client = ScriptedConsentClient()
            await client.setList(ConsentFixture.list([card]))
            await client.setGet(ConsentFixture.data(card))
            clients.append(client)
        }
        let phone = Date(timeIntervalSince1970: Double(Self.filed) / 1_000)
        let steady = SteadyClock()
        let store = ElicitationStore(clients: clients, now: { phone }, dispatchNow: { steady.now })
        await store.refresh()
        #expect(store.pending.map(\.computer) == [0, 1, 2])
        #expect((0..<3).map { store.nowMillis(for: $0) } == [1_800_000_600_000, 1_799_999_400_000, 1_800_000_000_000])
        for card in store.pending {
            let approval = OpenApprovalForTest(card, in: store)
            defer { approval.close() }
            let no = try #require(card.soleOrdinaryOption(effect: .decline))
            if card.computer == 0 {
                try #require(await WatchTestSupport.eventually {
                    guard let page = store.desk.showing.page else { return false }
                    if case .over = page.state { return true }
                    if case let .settled(receipt) = page.state, case .expired = receipt.how { return true }
                    return false
                })
                approval.tap(no.id, on: try #require(store.desk.showing.page))
            } else {
                approval.tap(no.id, on: try await approval.ready(no.id))
                let client = clients[card.computer]
                try #require(await WatchTestSupport.eventually { await client.answerCount() == 1 })
            }
        }
        // The first computer's card ended five minutes ago by its own clock.
        var answered: [Int] = []
        for client in clients { answered.append(await client.answerCount()) }
        #expect(answered == [0, 1, 1])
    }

    /// The computer's time differs in every reply. It never makes the card a
    /// changed one, so a choice waiting for its second tap keeps waiting.
    @Test func aLaterTimeOnTheSameCardIsNoChange() async throws {
        var card = ConsentFixture.record()
        card["servedAtMs"] = 1_700_000_001_000
        var options = try #require(card["options"] as? [[String: Any]])
        let grant = try #require(options.firstIndex { $0["effect"] as? String == "grant" })
        options[grant]["group"] = "danger"
        card["options"] = options
        let client = ScriptedConsentClient()
        await client.setList(ConsentFixture.list([card]))
        await client.setGet(ConsentFixture.data(card))
        let steady = SteadyClock()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_001) }, dispatchNow: { steady.now })
        await store.refresh()
        let shown = try #require(store.pending.first)
        let approval = OpenApprovalForTest(shown, in: store)
        defer { approval.close() }
        let yes = try #require(shown.options.first { $0.effect.isGrant }).id
        approval.tap(yes, on: try await approval.ready(yes))
        try #require(await WatchTestSupport.eventually { store.desk.showing.page?.options.contains { $0.id == yes && $0.isArmed } == true })
        let armed = try #require(store.desk.showing.page)
        steady.advance(seconds: 5)
        card["servedAtMs"] = 1_700_000_006_000
        await client.setList(ConsentFixture.list([card]))
        await store.refresh()
        #expect(store.nowMillis(for: 0) == 1_700_000_006_000)
        #expect(store.pending == [shown])
        #expect(store.desk.showing.page?.version == armed.version)
        #expect(store.desk.showing.page?.options.contains { $0.id == yes && $0.isArmed } == true)
    }

    @Test func anAnswersReplySetsTheClock() async throws {
        let client = ScriptedConsentClient()
        await client.setList(ConsentFixture.list([ConsentFixture.record()]))
        await client.setGet(ConsentFixture.data(ConsentFixture.record()))
        var settled = ConsentFixture.record(state: ElicitationWireKeys.stateAnswered, answeredChoice: "deny")
        settled["servedAtMs"] = 1_700_000_042_000
        await client.setAnswer(ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": settled]))
        let steady = SteadyClock()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_001) }, dispatchNow: { steady.now })
        await store.refresh()
        let shown = try #require(store.pending.first)
        let decline = try #require(shown.options.first { $0.effect.isDecline })
        let approval = OpenApprovalForTest(shown, in: store)
        defer { approval.close() }
        approval.tap(decline.id, on: try await approval.ready(decline.id))
        try #require(await WatchTestSupport.eventually { store.pending.isEmpty })
        guard case .settled? = store.desk.showing.page?.state else { Issue.record("No settled page"); return }
        #expect(store.nowMillis(for: 0) == 1_700_000_042_000)
    }
}
