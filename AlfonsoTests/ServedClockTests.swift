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
    private static let approve = "Verify it’s you to approve"

    private struct Bench {
        let client: ConfigConsentClient
        let store: ElicitationStore
        let phone: ConfigConsentClock
        let steady: SteadyClock
    }

    /// One computer holding a settings card, read by a phone whose clock is
    /// `phoneOffBy` seconds away from the computer's.
    private static func bench(phoneOffBy seconds: Double) async throws -> Bench {
        let harness = try await ConfigPlanCardTests.harness()
        let phone = harness.clock
        phone.date = Date(timeIntervalSince1970: Double(filed) / 1_000 + seconds)
        let steady = SteadyClock()
        let store = ElicitationStore(clients: [harness.client], now: { phone.date }, dispatchNow: { steady.now },
                                     configConsent: harness.store.configConsent)
        return Bench(client: harness.client, store: store, phone: phone, steady: steady)
    }

    /// Serves the settings card to the next read, ending `expiresIn` after it
    /// was filed.
    private static func serve(expiresIn: Int64, servedAtMs: Int64, to client: ConfigConsentClient) async throws {
        await client.script(.consentGet, try ConfigPlanCardTests.served {
            $0["createdAtMs"] = filed
            $0["expiresAtMs"] = filed + expiresIn
            $0["servedAtMs"] = servedAtMs
        })
    }

    private static func load(_ store: ElicitationStore) async throws -> ElicitationRecord {
        let record = try #require(await store.loadRecord(id: "el_1"))
        store.configPlanModel(for: record).ownerCheck = .faceID
        return record
    }

    /// The card's page, opened as the app opens it, without a clock.
    private static func page(_ record: ElicitationRecord, _ store: ElicitationStore) throws -> (ElicitationScreen, ConfigPlanCardView) {
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"])
        screen.loadViewIfNeeded()
        let card = try #require(screen.view.subviews.compactMap { $0 as? ConfigPlanCardView }.first)
        card.refreshContent()
        return (screen, card)
    }

    @Test func aFreshCardIsOpenOnAPhoneTenMinutesAhead() async throws {
        let bench = try await Self.bench(phoneOffBy: 600)
        try await Self.serve(expiresIn: 300_000, servedAtMs: Self.filed, to: bench.client)
        let record = try await Self.load(bench.store)
        let (screen, card) = try Self.page(record, bench.store)
        defer { withExtendedLifetime(screen) {} }
        let labels = SecretUseSamples.accessibilityLabels(in: card)
        #expect(labels.contains("Expires in 5 min"))
        #expect(labels.contains(Self.approve))
        #expect(bench.store.configPlanModel(for: record).offersApprove(record, store: bench.store))
    }

    @Test func aCardThatEndedOffersNothingOnAPhoneTenMinutesBehind() async throws {
        let bench = try await Self.bench(phoneOffBy: -600)
        try await Self.serve(expiresIn: -60_000, servedAtMs: Self.filed, to: bench.client)
        let record = try await Self.load(bench.store)
        let (screen, card) = try Self.page(record, bench.store)
        defer { withExtendedLifetime(screen) {} }
        let labels = SecretUseSamples.accessibilityLabels(in: card)
        #expect(labels.contains("Expired"))
        #expect(!labels.contains(Self.approve))
        #expect(!labels.contains("Decline"))
        #expect(!bench.store.configPlanModel(for: record).offersApprove(record, store: bench.store))
    }

    /// Setting the phone's clock while the card is open doesn't move its
    /// countdown; time that really passes does.
    @Test func settingThePhonesClockLeavesAnOpenCardAlone() async throws {
        let bench = try await Self.bench(phoneOffBy: 0)
        try await Self.serve(expiresIn: 300_000, servedAtMs: Self.filed, to: bench.client)
        let record = try await Self.load(bench.store)
        let (screen, card) = try Self.page(record, bench.store)
        defer { withExtendedLifetime(screen) {} }
        bench.phone.date += 3_600
        bench.steady.advance(seconds: 60)
        card.secondDidChange()
        #expect(SecretUseSamples.accessibilityLabels(in: card).contains("Expires in 4 min"))
        bench.steady.advance(seconds: 240)
        card.secondDidChange()
        let labels = SecretUseSamples.accessibilityLabels(in: card)
        #expect(labels.contains("Expired"))
        #expect(!labels.contains(Self.approve))
    }

    /// The computer refuses an approval stamped outside its window, so the
    /// signed time is the computer's: here the one its last reply before
    /// signing carried.
    @Test func aSettingsApprovalIsSignedWithTheComputersTime() async throws {
        let bench = try await Self.bench(phoneOffBy: 600)
        for servedAfter in [0, 7_000, 9_000] as [Int64] {
            try await Self.serve(expiresIn: 300_000, servedAtMs: Self.filed + servedAfter, to: bench.client)
        }
        await bench.client.script(.consentAnswer, try ConfigPlanCardTests.reply("approve"))
        let record = try await Self.load(bench.store)
        await bench.store.configPlanModel(for: record).approve(record, store: bench.store)
        let answers = await bench.client.calls(.consentAnswer)
        try #require(answers.count == 1)
        let statement = try ConfigPlanCardTests.sentStatement(answers[0]).bytes
        let members = try #require(JSONSerialization.jsonObject(with: statement) as? [String: String])
        #expect(members["issued_at_ms"] == "1800000007000")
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
