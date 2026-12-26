import Foundation
import Testing
@testable import Alfonso

/// What Approvals recorded for everyday cards, for which the person's setting
/// decides whether an allow needs Face ID. The card itself says so with
/// `requirePresence`; the phone knows nothing of the setting. For a command
/// outside the sandbox the phone asks in any case, and then has to say so if the
/// card needs it: without that, "Run once" did nothing after Face ID.
@MainActor
struct CardCheckSettingSamplesTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "card-check-setting-v1",
                                         manifest: "eec3447f7011224497c55d3703b55b02d48f03abc57800d7076e066c36e39c7e")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    private static func reply(_ card: String, _ setting: String, _ part: String) throws -> Data {
        try Samples.bytes(samples.object("phone", [card, setting, part, "reply"]))
    }

    /// Allows a card the way its page does, and says whether Face ID was asked for.
    private static func allow(_ card: ElicitationRecord, choice: String, in store: ElicitationStore,
                              check: ConsentAuthenticatorStub) async throws -> Bool {
        let before = await check.attempts
        if card.isSandboxEscape {
            // The phone asks for every command outside the sandbox: an older
            // computer needs that and doesn't say so on the card.
            await store.answerSandboxEscape(.runOnce, on: card) { _ in
                (try? await check.authenticate(action: .approveConsent)) != nil
            }
        } else {
            let option = try #require(card.option(id: choice))
            await store.tap(option, on: card)
            if store.isArmed(choiceID: choice, cardKey: card.id) { await store.tap(option, on: card) }
        }
        return await check.attempts > before
    }

    /// A store whose clock stands where the recorded cards are still open.
    private static func store(_ computer: ServedCardComputer, _ check: ConsentAuthenticatorStub) -> ElicitationStore {
        ElicitationStore(clients: [computer], now: { Date(timeIntervalSince1970: 20) }, consentAuthenticator: check)
    }

    @Test(arguments: [("website", "allow"), ("sandbox", "run_once")], [("tap", 0), ("tap_and_check", 1)])
    func theAllowAsksForFaceIDWhereTheCardSaysSo(kind: (card: String, choice: String), setting: (name: String, checks: Int)) async throws {
        let computer = ServedCardComputer(list: try Self.reply(kind.card, setting.name, "list"))
        await computer.serve(card: try Self.reply(kind.card, setting.name, "get"))
        await computer.serve(answer: try Self.reply(kind.card, setting.name, "answer"))
        let check = ConsentAuthenticatorStub(approve: true)
        let store = Self.store(computer, check)
        await store.refresh()
        let card = try #require(store.pending.first)
        #expect(card.requirePresence == (setting.checks == 1))
        let asked = try await Self.allow(card, choice: kind.choice, in: store, check: check)
        #expect(asked == (setting.checks == 1 || card.isSandboxEscape))
        let sent = try #require(await computer.answers.first)
        #expect(sent["userPresence"] as? String == (setting.checks == 1 ? "verified" : nil))
        #expect(sent["choiceId"] as? String == kind.choice && store.pending.isEmpty)
    }

    /// The setting became stricter after the phone read the card.
    @Test(arguments: [("website", "allow"), ("sandbox", "run_once")])
    func aTapThatNoLongerSufficesIsAskedForAgain(kind: (card: String, choice: String)) async throws {
        let computer = ServedCardComputer(list: try Self.reply(kind.card, "tap", "list"))
        let check = ConsentAuthenticatorStub(approve: true)
        let store = Self.store(computer, check)
        await store.refresh()
        let card = try #require(store.pending.first)
        await computer.serve(card: try Self.reply(kind.card, "tap", "get"))
        await computer.serve(answer: try Self.reply(kind.card, "tap_and_check", "answer_without_check_refused"))
        _ = try await Self.allow(card, choice: kind.choice, in: store, check: check)
        let now = try #require(store.pending.first)
        #expect(now.requirePresence && store.canAnswer(now))
        #expect(store.failure?.text == "Nothing was approved. This request now needs your confirmation.")

        await computer.serve(card: try Self.reply(kind.card, "tap_and_check", "get"))
        await computer.serve(answer: try Self.reply(kind.card, "tap_and_check", "answer"))
        let asked = try await Self.allow(now, choice: kind.choice, in: store, check: check)
        #expect(asked && store.pending.isEmpty)
        #expect(await computer.answers.map { $0["userPresence"] as? String } == [nil, "verified"])
    }

    /// A computer that says so itself: `requirePresence` is `false`, and not
    /// just missing, as it is from an older one.
    private static func tapIsEnough(_ part: String) throws -> Data {
        var reply = try samples.object("phone", ["sandbox", "tap", part, "reply"])
        var result = try #require(reply["result"] as? [String: Any])
        if var records = result["records"] as? [[String: Any]] {
            for index in records.indices { records[index]["requirePresence"] = false }
            result["records"] = records
        } else {
            result["requirePresence"] = false
        }
        reply["result"] = result
        return try Samples.bytes(reply)
    }

    @Test func aCommandRunsAfterASecondTapWhereATapIsEnough() async throws {
        let computer = ServedCardComputer(list: try Self.tapIsEnough("list"))
        await computer.serve(answer: try Self.reply("sandbox", "tap", "answer"))
        let store = Self.store(computer, ConsentAuthenticatorStub(approve: true))
        await store.refresh()
        let card = try #require(store.pending.first)
        func runOnce() async { await store.answerSandboxEscape(.runOnce, on: card) { _ in Issue.record("It asked for Face ID"); return false } }

        await runOnce()
        #expect(await computer.answers.isEmpty, "The first tap only arms the button.")
        store.armSandboxEscapeRunOnce(on: card)
        #expect(store.isArmed(choiceID: "run_once", cardKey: card.id))
        await runOnce()
        #expect(await computer.answers.map { $0["choiceId"] as? String } == ["run_once"])
        #expect(await computer.answers.first?["userPresence"] == nil && store.pending.isEmpty)
    }

    /// The setting became stricter while the button was armed.
    @Test func anArmedCommandIsntRunOnceTheCheckIsNeeded() async throws {
        let computer = ServedCardComputer(list: try Self.tapIsEnough("list"))
        let check = ConsentAuthenticatorStub(approve: true)
        let store = Self.store(computer, check)
        await store.refresh()
        let card = try #require(store.pending.first)
        store.armSandboxEscapeRunOnce(on: card)
        await computer.serve(list: try Self.reply("sandbox", "tap_and_check", "list"))
        await computer.serve(card: try Self.reply("sandbox", "tap_and_check", "get"))
        await computer.serve(answer: try Self.reply("sandbox", "tap_and_check", "answer"))
        await store.refresh()
        await store.answerSandboxEscape(.runOnce, on: card) { _ in true }
        #expect(await computer.answers.isEmpty, "The page still had the card from before.")
        let now = try #require(store.pending.first)
        #expect(now.requirePresence && !now.isTapEnough && !store.isArmed(choiceID: "run_once", cardKey: now.id))
        #expect(try await Self.allow(now, choice: "run_once", in: store, check: check))
        #expect(await computer.answers.map { $0["userPresence"] as? String } == ["verified"])
    }

    @Test func aCardOfAnOlderComputerDoesntSayThatATapIsEnough() throws {
        for part in ["list", "get"] {
            let reply = try FedManagementClient.decodeReply(body: Self.reply("sandbox", "tap", part), method: FedOperation.consentGet.rawValue)
            let result = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            let card = try ElicitationRecord(wire: (result["records"] as? [Any])?.first ?? result)
            #expect(!card.isTapEnough && !card.requirePresence)
        }
        let website = try Samples.card(get: Self.samples.object("phone", ["website", "tap", "get", "reply"]))
        #expect(!website.isTapEnough)
    }

    /// Each change of the setting sends the open card anew, with the same id.
    @Test func theOpenCardFollowsTheSetting() throws {
        let steps = try #require(Self.samples.object("switch-while-open", [])["steps"] as? [[String: Any]])
        var setting: String?, seen: [Bool] = [], ids: Set<String> = []
        for step in steps {
            if let changed = (step["setting"] as? [String: Any])?["card_check"] as? String { setting = changed }
            guard let item = step["watch_item"] as? [String: Any], item["card"] != nil else { continue }
            let card = try Samples.card(watch: item)
            ids.insert(card.id)
            if card.isPending { #expect(card.requirePresence == (setting == "tap_and_check")) }
            seen.append(card.requirePresence)
        }
        #expect(ids.count == 1 && Set(seen) == [true, false])
    }
}
