import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// insula's samples for using a Codex account's saved reset, recorded in its
/// repository at the annotated tag `quota-phone-v2.2` and copied here byte for
/// byte. `use-saved-reset-request.json` is a routed request whose `params` is
/// the request body; `success-*` files are reply bodies exactly as insula
/// sends them, `{"result": …}` included, and `error-*` files the bodies of
/// insula's refusals; the two `usage-get-row-*` files are one account's
/// `usage.get` row before and after a reset was used.
private enum ResetSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/quota-phone-v2.2")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A recorded reply body exactly as insula served it. Nothing is added:
    /// a test that wraps the body itself would pass a reply the live
    /// client can't read.
    static func reply(_ name: String) throws -> Data {
        try data("\(name).json")
    }
}

struct QuotaSavedResetVectorTests {
    @Test func theSamplesMatchTheirPinnedDigests() throws {
        let sums = try ResetSamples.data("SHA256SUMS")
        #expect(ResetSamples.sha256(sums) == "2b914882470aa4ec51695a346bc569df13c99cbfd412d5f08ae11f929abff89a",
                "quota-phone-v2.2's SHA256SUMS changed")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 15, "SHA256SUMS no longer lists the fifteen files")
        for line in lines {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            #expect(ResetSamples.sha256(try ResetSamples.data(String(parts[1]))) == String(parts[0]),
                    "\(parts[1]) differs from SHA256SUMS")
        }
    }

    /// Each recorded reply reads as the outcome it names, after the same
    /// conversion the live client gives every insula reply. A repeat whose
    /// first copy already used the reset counts as the reset.
    @Test func eachRecordedReplyReadsAsItsOutcome() throws {
        let expected: [(String, SavedResetOutcome)] = [
            ("success-reset", .reset), ("success-already_redeemed", .reset),
            ("success-no_credit", .noCredit), ("success-nothing_to_reset", .nothingToReset),
        ]
        for (name, outcome) in expected {
            let reply = try FedManagementClient.decodeReply(
                body: ResetSamples.reply(name), method: FedOperation.usageUseSavedReset.rawValue)
            #expect(SavedResetOutcome(reply: reply) == outcome, "\(name)")
            #expect(outcome.settlesRequest, "\(name) leaves the request open")
        }
        #expect(SavedResetOutcome(reply: Data("{}".utf8)) == .unconfirmed,
                "an unreadable reply proves nothing about the reset")
    }

    /// Before 8 Nov 2026 insula sent this success reply bare, with no
    /// `result` member, and the live client refused every one of them, so a
    /// phone could never see a reset succeed. A reply in that shape must not
    /// read as anything; the served shape must read as the reset.
    @Test func onlyTheServedReplyShapeReadsAsAReset() throws {
        let bare = Data(#"{"outcome":"reset","request_id":"phone-request-0001"}"#.utf8)
        #expect(throws: (any Error).self) {
            try FedManagementClient.decodeReply(body: bare, method: FedOperation.usageUseSavedReset.rawValue)
        }
        let served = try FedManagementClient.decodeReply(
            body: ResetSamples.reply("success-reset"), method: FedOperation.usageUseSavedReset.rawValue)
        #expect(SavedResetOutcome(reply: served) == .reset)
    }

    /// A recorded refusal as the phone's client throws it: insula's code,
    /// message and detail.
    static func refusal(_ name: String) throws -> FedFailure {
        struct Body: Decodable {
            let code: String
            let message: String?
            let detail: FedJSONValue?
        }
        let body = try JSONDecoder().decode(Body.self, from: ResetSamples.data(name))
        return FedFailure.moduleError(code: body.code, message: body.message, detail: body.detail)
    }

    /// Each refusal insula records reads as its code says, and only
    /// `provider_unavailable`, which insula says to repeat under the same
    /// request id, leaves the request open. The two that carry detail use it.
    @Test func eachRecordedRefusalSettlesAsInsulaSays() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: ResetSamples.folder.path)
            .filter { $0.hasPrefix("error-") }.sorted()
        #expect(names.count == 7)
        let lastReset = try #require(SavedResetOutcome.date(rfc3339: "2026-07-14T11:48:00Z"))
        for name in names {
            let error = try Self.refusal(name)
            guard case let .moduleError(code, _, _, _) = error else { Issue.record("\(name)"); continue }
            let outcome = SavedResetOutcome(failure: error)
            switch code {
            case "recently_reset": #expect(outcome == .recentlyReset(lastResetAt: lastReset), "\(name)")
            case "provider_refused": #expect(outcome == .providerRefused(said: "synthetic provider refusal"), "\(name)")
            default: #expect(outcome == .refused(code: code), "\(name)")
            }
            #expect(outcome.settlesRequest == (code != "provider_unavailable"), "\(name)")
            #expect(!outcome.message.contains(code) || code == "invalid_request",
                    "\(name) has no sentence of its own")
        }
    }

    /// The sentences say when the account was reset and when to try again,
    /// and quote OpenAI; without the detail they say it plainly.
    @Test func refusalSentencesUseTheirDetail() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let english = Locale(identifier: "en_US")
        let reset = try SavedResetOutcome(failure: Self.refusal("error-recently_reset.json"))
        #expect(reset.message(locale: english, timeZone: utc)
                == "This account was reset at 11:48\u{202F}AM. Try again after 12:18\u{202F}PM.")
        let refused = try SavedResetOutcome(failure: Self.refusal("error-provider_refused.json"))
        #expect(refused.message(locale: english, timeZone: utc) == "OpenAI refused the reset: “synthetic provider refusal”")
        #expect(SavedResetOutcome(failure: FedFailure.moduleError(code: "recently_reset")).message
                == "This account was reset less than 30 minutes ago. Try again later.")
        #expect(SavedResetOutcome(failure: FedFailure.moduleError(code: "provider_refused")).message
                == "OpenAI refused the reset.")
    }

    /// A refusal's extra facts travel in `detail`, singular, the member every
    /// module's error body uses; a reader of that body drops `details`.
    @Test func refusalDetailsTravelInTheSingularMember() throws {
        for name in ["error-recently_reset.json", "error-provider_refused.json"] {
            let body = try ResetSamples.object(name)
            #expect(body["detail"] is [String: Any], "\(name) has no detail object")
            #expect(body["details"] == nil, "\(name) still writes details")
        }
    }

    /// The account's row before and after: one saved reset fewer.
    @Test func theRowsBeforeAndAfterShowOneResetUsed() throws {
        let before = try JSONDecoder().decode(QuotaEntry.self, from: ResetSamples.data("usage-get-row-before.json"))
        let after = try JSONDecoder().decode(QuotaEntry.self, from: ResetSamples.data("usage-get-row-after.json"))
        #expect(before.provider == "codex" && before.account == "synthetic-codex-id")
        #expect(before.savedResets?.availableCount == 2)
        #expect(after.savedResets?.availableCount == 1)
    }
}

@MainActor
@Suite(.serialized)
struct QuotaSavedResetTests {
    private static let request = "use-saved-reset-request.json"

    private func entry(provider: String = "codex", account: String? = "synthetic-codex-id",
                       resets: Int = 2) -> QuotaEntry {
        QuotaEntry(provider: provider, account: account, savedResets: QuotaSavedResets(availableCount: resets))
    }

    private func defaults() -> UserDefaults {
        let suite = "saved-reset-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func model(_ computer: ResetComputer, id: String = "a", defaults: UserDefaults) -> QuotasModel {
        QuotasModel(computers: [.init(id: id, name: "home-mac", client: computer)], defaults: defaults)
    }

    @Test func anOpenResetStaysOnItsComputerUntilItsLostReplySettles() async throws {
        let store = defaults()
        let a = ResetComputer(replies: [.failure(FedFailure.disconnected)], settled: .failure(FedSettledOutcomeError.timedOut))
        let b = ResetComputer(replies: [try resetReply(echo: QuotaPersonSamples.seatA)])
        let model = resetFleet(a, b, defaults: store)
        await a.setUsageResponse(.success(try fleetReading(at: "2026-07-14T12:00:00Z")))
        await b.setUsageResponse(.success(try fleetReading(at: "2026-07-14T12:05:00Z")))
        await model.refresh()
        let original = try #require(model.accounts.first?.accounts.first)
        #expect(original.readingComputerID == "b")
        #expect(model.savedResetTarget(for: original).computerID == "b")

        try openRecordedRequestID(for: original.entry, in: store)
        let id = try #require(try recordedSeatRequest().params["request_id"] as? String)
        #expect(model.savedResetTarget(for: original).computerID == "a")
        #expect(await model.useSavedReset(for: original).outcome == .unconfirmed)
        #expect(await a.sent.map { $0.params["request_id"] as? String } == [id])
        #expect(await b.sent.isEmpty)

        await a.setUsageResponse(.failure(.disconnected))
        await model.refresh()
        #expect(model.unanswered.map(\.wasRead) == [true])
        #expect(model.savedResetTarget(for: original).computerID == "a")
        await a.setUsageResponse(.success(Data("[]".utf8)))
        await model.refresh()
        let onlyB = try #require(model.accounts.first?.accounts.first)
        #expect(onlyB.computerIDs == ["b"])
        #expect(model.savedResetTarget(for: onlyB).computerID == "a")
        #expect(model.savedResetTarget(for: onlyB).hasReplyToCheck)

        await a.setRecorded(try resetReply(echo: QuotaPersonSamples.seatA))
        #expect(await model.checkSavedReset(for: onlyB)?.outcome == .reset)
        #expect(await a.lookedUpEffects == ["e1", "e1"])
        #expect(await a.sent.count == 1)
        #expect(await b.sent.isEmpty)
        #expect(await b.lookedUpEffects.isEmpty)
        #expect(model.savedResetTarget(for: onlyB).computerID == "b")

        #expect(await model.useSavedReset(for: onlyB).outcome == .reset)
        let freshID = try #require(await b.sent.first?.params["request_id"] as? String)
        #expect(freshID != id)
        #expect(await b.sent.count == 1)
        #expect(await a.sent.count == 1)
    }

    @Test func anInFlightHoldBlocksTheAccountEvenAfterAnotherReadingWins() async throws {
        let a = ResetComputer(replies: [try resetReply(echo: QuotaPersonSamples.seatA)])
        let b = ResetComputer(replies: [])
        let model = resetFleet(a, b, defaults: defaults())
        await a.setUsageResponse(.success(try fleetReading(at: "2026-07-14T12:05:00Z")))
        await b.setUsageResponse(.success(try fleetReading(at: "2026-07-14T12:00:00Z")))
        let newer = try fleetReading(at: "2026-07-14T12:10:00Z")
        await model.refresh()
        let original = try #require(model.accounts.first?.accounts.first)
        let gate = SecretTestGate()
        await a.holdNextBody(on: gate)
        let held = Task { await model.useSavedReset(for: original) }
        guard await WatchTestSupport.eventually({ await a.sent.count == 1 }) else {
            await gate.release()
            Issue.record("The first computer never received its hold: \(await held.value.outcome)")
            return
        }
        await b.setUsageResponse(.success(newer))
        await model.refresh()
        if let latest = model.accounts.first?.accounts.first {
            #expect(latest.readingComputerID == "b")
            #expect(model.savedResetTarget(for: latest).computerID == "a")
            #expect(model.savedResetTarget(for: latest).inFlight)
            #expect(await model.useSavedReset(for: latest).outcome == .notSent)
            #expect(await model.useSavedReset(latest.entry, computerID: "b") == .notSent)
        } else {
            Issue.record("The joined seat disappeared while its reset was in flight")
        }
        await gate.release()
        #expect(await held.value.outcome == .reset)
        #expect(await a.sent.count == 1)
        #expect(await b.sent.isEmpty)
        if let latest = model.accounts.first?.accounts.first {
            #expect(!model.savedResetTarget(for: latest).inFlight)
            #expect(model.savedResetTarget(for: latest).computerID == "b")
        }
    }

    @Test func resetRoutingPrefersFlightThenTheFirstPairedOpenRequest() {
        let closed = SavedResetRouting.ComputerState(id: "a", hasOpenRequest: false, inFlight: false)
        let open = SavedResetRouting.ComputerState(id: "b", hasOpenRequest: true, inFlight: false)
        let alsoOpen = SavedResetRouting.ComputerState(id: "c", hasOpenRequest: true, inFlight: false)
        let settling = SavedResetRouting.ComputerState(id: "c", hasOpenRequest: false, inFlight: true)
        #expect(SavedResetRouting.computerID(reading: "c", states: [closed]) == "c")
        #expect(SavedResetRouting.computerID(reading: "a", states: [closed, open, alsoOpen]) == "b")
        #expect(SavedResetRouting.computerID(reading: "a", states: [closed, open, settling]) == "c")
        #expect(SavedResetRouting.computerID(reading: "a", states: [closed, alsoOpen]) == "c")
    }

    @Test(arguments: [true, false])
    func theOpenClaudeKindAndHoldAvailabilityComeFromThePinnedComputer(offersReset: Bool) async throws {
        func usage(at time: String) throws -> Data {
            let prefix = #"[{"provider":"claude","account":"synthetic-claude-account","fetchedAt":"\#(time)","savedResets":"#
            return Data(prefix.utf8) + (try ClaudeResetSamples.data("usage-get-row-saved-resets")) + Data("}]".utf8)
        }
        let store = defaults()
        let ledger = SavedResetRequests(defaults: store)
        let key = ["a", "claude", "synthetic-claude-account"].joined(separator: "\u{1}")
        let request = try #require(ledger.request(for: key, kind: "weekly"))
        let a = ResetComputer(replies: [.wireBody(try ClaudeResetSamples.data("success-reset"))], offersReset: offersReset)
        let b = ResetComputer(replies: [])
        await a.setUsageResponse(.success(try usage(at: "2026-07-14T12:00:00Z")))
        await b.setUsageResponse(.success(try usage(at: "2026-07-14T12:05:00Z")))
        let model = resetFleet(a, b, defaults: store)
        model.now = { SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z")! }
        await model.refresh()
        let account = try #require(model.accounts.first?.accounts.first)
        #expect(account.readingComputerID == "b")
        let target = model.savedResetTarget(for: account)
        #expect(target.computerID == "a" && target.openKind == "weekly" && target.offersHold == offersReset)
        #expect(await model.useSavedReset(for: account, kind: "session").outcome == .notSent)
        #expect(await model.useSavedReset(for: account, kind: "weekly").outcome == (offersReset ? .reset : .notSent))
        let sent = await a.sent
        #expect(sent.compactMap { $0.params["request_id"] as? String } == (offersReset ? [request.id] : []))
        #expect(sent.compactMap { $0.params["kind"] as? String } == (offersReset ? ["weekly"] : []))
        #expect(await b.sent.isEmpty)
        #expect(model.savedResetTarget(for: account).computerID == (offersReset ? "b" : "a"))
    }

    private func resetFleet(_ a: ResetComputer, _ b: ResetComputer, defaults: UserDefaults) -> QuotasModel {
        QuotasModel(computers: [.init(id: "a", name: "Studio", client: a),
                                .init(id: "b", name: "Desk", client: b)], defaults: defaults)
    }

    @Test(arguments: [86_399.0, 86_400.0])
    func anUnansweredResetPinsOnlyWhileItIsLessThanADayOld(age: TimeInterval) async throws {
        let store = defaults()
        let a = ResetComputer(replies: [try resetReply(echo: QuotaPersonSamples.seatA)])
        let b = ResetComputer(replies: [try resetReply(echo: QuotaPersonSamples.seatA)])
        await a.setUsageResponse(.success(try fleetReading(at: "2026-07-14T12:00:00Z")))
        await b.setUsageResponse(.success(try fleetReading(at: "2026-07-14T12:05:00Z")))
        let model = resetFleet(a, b, defaults: store)
        let sentAt = Date(timeIntervalSince1970: 2_000_000_000)
        model.now = { sentAt.addingTimeInterval(age) }
        await model.refresh()
        let account = try #require(model.accounts.first?.accounts.first)
        let id = try #require(try recordedSeatRequest().params["request_id"] as? String)
        try openRecordedRequestID(for: account.entry, in: store, at: sentAt)
        let key = ["a", "codex", try #require(account.entry.account), QuotaPersonSamples.seatA]
            .map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
        SavedResetRequests(defaults: store).rememberEffect("expired-effect", for: key)

        #expect(account.readingComputerID == "b")
        let fresh = age < 86_400
        let target = model.savedResetTarget(for: account)
        #expect(target.computerID == (fresh ? "a" : "b"))
        #expect(target.hasReplyToCheck == fresh)
        if !fresh { #expect(await model.checkSavedReset(for: account) == nil) }
        let reply = await model.useSavedReset(for: account)
        #expect(reply.outcome == .reset && reply.computerID == (fresh ? "a" : "b"))
        let sentA = await a.sent
        let sentB = await b.sent
        if fresh {
            #expect(sentA.count == 1 && sentA.first?.params["request_id"] as? String == id)
            #expect(sentB.isEmpty)
        } else {
            let newID = try #require(sentB.first?.params["request_id"] as? String)
            #expect(sentB.count == 1 && newID != id)
            #expect(sentA.isEmpty)
        }
        #expect(await a.lookedUpEffects.isEmpty)
        #expect(await b.lookedUpEffects.isEmpty)
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == true)
    }

    @Test func aByteDifferentLegacyAccountDoesNotPinTheOtherComputer() async throws {
        let store = defaults()
        let a = ResetComputer(replies: [])
        let b = ResetComputer(replies: [])
        let model = resetFleet(a, b, defaults: store)
        let composed = "\u{e9}"
        let decomposed = "e\u{301}"
        let ledger = SavedResetRequests(defaults: store)
        _ = ledger.request(for: ["a", "claude", composed].joined(separator: "\u{1}"), kind: "weekly")
        await b.setUsageResponse(.success(Data(#"[{"provider":"claude","account":"\#(decomposed)"}]"#.utf8)))
        await model.refresh()
        let account = try #require(model.accounts.first(where: { $0.name == "claude" })?.accounts.first {
            $0.readingComputerID == "b" && $0.entry.account == decomposed
        })
        #expect(model.savedResetTarget(for: account).computerID == "b")
    }

    private func fleetReading(at time: String) throws -> Data {
        let row = try #require(QuotaPersonSamples.rows(QuotaPersonSamples.twoSeats()).first)
        let reply = row.merging(["fetchedAt": time, "savedResets": ["availableCount": 2]]) { _, new in new }
        return try QuotaPersonSamples.reply([reply])
    }

    @Test func aSeatWithAResetInFlightDoesNotBlockAnotherSeat() async throws {
        let seats = try JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.twoSeats()).entries
        try #require(seats.count == 2)
        let computer = ResetComputer(replies: [try resetReply(echo: QuotaPersonSamples.seatA),
                                               try resetReply(echo: QuotaPersonSamples.seatB)])
        let model = model(computer, defaults: defaults())
        let gate = SecretTestGate()
        await computer.holdNextBody(on: gate)
        let first = Task { await model.useSavedReset(seats[0], computerID: "a") }
        await gate.waitUntilEntered()
        let second = await model.useSavedReset(seats[1], computerID: "a")
        await gate.release()
        #expect(await first.value == .reset)
        #expect(second == .reset)

        let presses = await computer.sent
        try #require(presses.count == 2)
        #expect(presses.map { $0.params["person_id"] as? String } == [QuotaPersonSamples.seatA, QuotaPersonSamples.seatB])
        #expect(presses[0].params["account"] as? String == QuotaPersonSamples.workspace)
        #expect(Set(presses[0].params.keys) == ["provider", "account", "person_id", "request_id"])
        #expect(presses[0].params["request_id"] as? String != presses[1].params["request_id"] as? String)
    }

    @Test func anUnconfirmedSeatKeepsItsOwnRequestIDWithoutClaimingTheAccount() async throws {
        let decoder = JSONDecoder()
        let seats = try decoder.decode(QuotaReading.self, from: QuotaPersonSamples.twoSeats()).entries
        let account = try #require(try decoder.decode(QuotaReading.self, from: QuotaPersonSamples.personUnknown()).entries.first)
        try #require(seats.count == 2)
        let store = defaults()
        let computer = ResetComputer(replies: [try resetReply(echo: QuotaPersonSamples.seatB),
                                               try resetReply(echo: QuotaPersonSamples.seatB),
                                               try resetReply(echo: nil),
                                               try resetReply(echo: QuotaPersonSamples.seatA)])
        let model = model(computer, defaults: store)
        #expect(await model.useSavedReset(seats[0], computerID: "a") == .unconfirmed)
        #expect(await model.useSavedReset(seats[1], computerID: "a") == .reset)
        #expect(await model.useSavedReset(account, computerID: "a") == .reset)
        #expect(await model.useSavedReset(seats[0], computerID: "a") == .reset)

        let presses = await computer.sent
        try #require(presses.count == 4)
        #expect(presses[2].params["person_id"] == nil)
        let ids = try presses.map { press in try #require(press.params["request_id"] as? String) }
        #expect(Set(ids).count == 3 && ids[0] == ids[3])
    }

    @Test func aRecordedResetNeedsAnExactEchoOfTheSentPersonID() async throws {
        let rows = try QuotaPersonSamples.rows(QuotaPersonSamples.twoSeats())
        let person = " seat-e\u{301} "
        let otherBytes = " seat-\u{E9} "
        let row = try #require(rows.first).merging(["personId": person]) { _, new in new }
        let reading = try JSONDecoder().decode(QuotaReading.self, from: QuotaPersonSamples.reply([row]))
        let entry = try #require(reading.entries.first)
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected)], settled: try resetReply(echo: nil))
        let model = model(computer, defaults: defaults())
        #expect(await model.useSavedReset(entry, computerID: "a") == .unconfirmed)
        let sent = try #require(await computer.sent.first?.params["person_id"] as? String)
        #expect(Array(sent.utf8) == Array(person.utf8))
        await computer.setRecorded(try resetReply(echo: otherBytes))
        #expect(await model.checkSavedReset(entry, computerID: "a") == .unconfirmed)
        await computer.setRecorded(try resetReply(echo: person))
        #expect(await model.checkSavedReset(entry, computerID: "a") == .reset)
        #expect(!model.hasSavedResetToCheck(entry, computerID: "a"))
        #expect(await computer.sent.count == 1)
    }

    @Test func personRequiredUsesTheExistingGenericRefusal() {
        let outcome = SavedResetOutcome(failure: FedFailure.moduleError(code: "person_required"))
        #expect(outcome == .refused(code: "person_required"))
        #expect(outcome.message == "The computer refused the reset.")
    }

    private func seatModel(_ computer: ResetComputer, defaults: UserDefaults) -> QuotasModel {
        let model = model(computer, defaults: defaults)
        model.now = { SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:30Z")! }
        return model
    }

    private func taggedSeats() throws -> [QuotaEntry] {
        let entries = try JSONDecoder().decode(
            QuotaReading.self, from: QuotaPersonSamples.served(QuotaPersonSamples.twoSeats())).entries
        try #require(entries.count == 2)
        return entries
    }

    private func taggedMerged() throws -> QuotaEntry {
        try #require(try JSONDecoder().decode(
            QuotaReading.self, from: QuotaPersonSamples.served(QuotaPersonSamples.personUnknown())).entries.first)
    }

    private func tagged(_ name: String) throws -> ResetComputer.Reply {
        .wireBody(try QuotaPersonSamples.data(name))
    }

    /// insula's recorded request for one seat: its method and `params`.
    private func recordedSeatRequest() throws -> (method: String, params: [String: Any]) {
        let object = try #require(try JSONSerialization.jsonObject(
            with: QuotaPersonSamples.data("use-saved-reset-request.json")) as? [String: Any])
        let method = try #require(object["method"] as? String)
        let params = try #require(object["params"] as? [String: Any])
        return (method, params)
    }

    /// Leaves the recorded request id open for the entry, as an earlier
    /// unsettled press would, so the phone's next press repeats that id and
    /// its request can be compared in full with the one insula recorded. A seat's key is its
    /// fields in base64 joined by colons; an account-wide key joins them with
    /// U+0001, as `QuotasModel` stores them.
    private func openRecordedRequestID(for entry: QuotaEntry, in store: UserDefaults, at date: Date = Date()) throws {
        let account = try #require(entry.account)
        let fields = ["a", entry.provider, account]
        let key = entry.personId.map { person in
            (fields + [person]).map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
        } ?? fields.joined(separator: "\u{1}")
        let id = try #require(try recordedSeatRequest().params["request_id"] as? String)
        store.set([key: ["id": id, "sentAt": String(date.timeIntervalSince1970)]], forKey: SavedResetRequests.defaultsKey)
    }

    /// The phone's press for the first seat sends exactly insula's recorded
    /// request, `person_id` included, and settles on the recorded reset.
    @Test func aSeatPressSendsTheRecordedRequestAndSettlesOnTheRecordedReset() async throws {
        let seat = try taggedSeats()[0]
        let store = defaults()
        try openRecordedRequestID(for: seat, in: store)
        let computer = ResetComputer(replies: [try tagged("success-reset.json")])
        await computer.setUsageResponse(.success(try QuotaPersonSamples.served(QuotaPersonSamples.twoSeats())))
        let model = seatModel(computer, defaults: store)
        let outcome = await model.useSavedReset(seat, computerID: "a")
        #expect(outcome == .reset)
        #expect(!outcome.allowsAnotherPress)

        let recorded = try recordedSeatRequest()
        let sent = try #require(await computer.sent.first)
        #expect(await computer.sent.count == 1)
        #expect(sent.method == recorded.method)
        #expect(sent.params as NSDictionary == recorded.params as NSDictionary)
        let strings: [String: any Sendable] = sent.params.compactMapValues { $0 as? String }
        let wire = try FedManagementClient.wireParams(strings, harness: "ck-app", sessionID: "s", callerDirectory: "/d",
                                                       method: FedOperation.usageUseSavedReset.rawValue)
        let object = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
        #expect(object == recorded.params as NSDictionary, "the wire request differs from insula's recorded one")

        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(await computer.lookedUpEffects.isEmpty)
        #expect(await computer.usageReads == 1)
    }

    /// A press whose reply was lost is repeated with the same request id and
    /// person, and insula answers the repeat from its journal. The reset is
    /// settled once, and the repeat reads as an earlier reset that used
    /// nothing now, because it was sent well after insula's decision time.
    @Test func aRepeatedSeatPressSettlesOnceOnTheRecordedReplay() async throws {
        let seat = try taggedSeats()[0]
        let store = defaults()
        try openRecordedRequestID(for: seat, in: store)
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected), try tagged("success-replay.json")])
        let model = seatModel(computer, defaults: store)
        #expect(await model.useSavedReset(seat, computerID: "a") == .unconfirmed)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.count == 1)
        #expect(await computer.usageReads == 0)

        model.now = { SavedResetOutcome.date(rfc3339: "2026-07-14T12:10:00Z")! }
        let redeemedAt = try #require(SavedResetOutcome.date(rfc3339: "2026-07-14T12:00:00Z"))
        let replay = await model.useSavedReset(seat, computerID: "a")
        #expect(replay == .replayedReset(redeemedAt: redeemedAt))
        #expect(replay.settlesRequest)
        #expect(replay.message(locale: Locale(identifier: "en_GB"), timeZone: .gmt)
                == "An earlier reset from 14 Jul finished. No saved reset was used now. Hold again to use one.")

        let recorded = try recordedSeatRequest()
        let presses = await computer.sent
        try #require(presses.count == 2)
        #expect(presses.allSatisfy { $0.params as NSDictionary == recorded.params as NSDictionary },
                "the repeat changed its request id or person")
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(await computer.usageReads == 1)
    }

    /// When the reply is lost but the transport kept insula's answer, the
    /// phone reads that recorded replay instead of sending the request again.
    @Test func aLostSeatReplyReadsTheRecordedReplayWithoutSendingAgain() async throws {
        let seat = try taggedSeats()[0]
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected)], settled: try tagged("success-replay.json"))
        let model = seatModel(computer, defaults: store)
        #expect(await model.useSavedReset(seat, computerID: "a") == .reset)
        #expect(await computer.sent.count == 1)
        #expect(await computer.lookedUpEffects == ["e1"])
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == true)
        #expect(!model.hasSavedResetToCheck(seat, computerID: "a"))
    }

    /// A merged row's press carries no person. insula refuses it with
    /// `person_required` once the workspace has two people: the refusal is
    /// definite, so nothing is sent again, and the sheet shows the existing
    /// generic refusal line.
    @Test func aMergedPressRefusedForANamedPersonIsNotResent() async throws {
        let merged = try taggedMerged()
        let store = defaults()
        try openRecordedRequestID(for: merged, in: store)
        let computer = ResetComputer(replies: [.failure(try QuotaPersonSamples.refusal("error-person_required.json"))])
        let model = seatModel(computer, defaults: store)
        let outcome = await model.useSavedReset(merged, computerID: "a")
        #expect(outcome == .refused(code: "person_required"))
        #expect(outcome.settlesRequest)
        #expect(outcome.message(locale: .current, timeZone: .current) == "The computer refused the reset.")

        var expected = try recordedSeatRequest().params
        expected.removeValue(forKey: "person_id")
        let presses = await computer.sent
        try #require(presses.count == 1)
        #expect(presses[0].params as NSDictionary == expected as NSDictionary)
        #expect(await computer.lookedUpEffects.isEmpty)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(!model.hasSavedResetToCheck(merged, computerID: "a"))
    }

    /// After `person_required` the merged row is out of date: the computer
    /// now knows two people in the workspace. The phone reads usage once more,
    /// without sending the press again, so the two seats replace the merged
    /// row, and a sheet still open on the merged row stops offering its
    /// press-and-hold reset button.
    @Test func aPersonRequiredRefusalReadsTheSeatsInPlaceOfTheMergedRow() async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(try QuotaPersonSamples.refusal("error-person_required.json"))])
        await computer.setUsageResponse(.success(try QuotaPersonSamples.served(QuotaPersonSamples.personUnknown())))
        let model = seatModel(computer, defaults: store)
        await model.refresh()
        let merged = try #require(model.readings.first?.reading.entries.first)
        try #require(model.readings.first?.reading.entries.count == 1 && merged.personId == nil)
        #expect(model.offersSavedReset(merged, computerID: "a"))

        await computer.setUsageResponse(.success(try QuotaPersonSamples.served(QuotaPersonSamples.twoSeats())))
        let outcome = await model.useSavedReset(merged, computerID: "a")
        #expect(outcome == .refused(code: "person_required"))
        #expect(outcome.message(locale: .current, timeZone: .current) == "The computer refused the reset.")
        #expect(!outcome.allowsAnotherPress, "an open sheet on the merged row still offers the hold")
        #expect(await computer.usageReads == 2, "the refusal didn't read usage again")
        #expect(await computer.sent.count == 1)
        #expect(await computer.lookedUpEffects.isEmpty)

        let after = try #require(model.readings.first?.reading.entries)
        #expect(after.map(\.personId) == [QuotaPersonSamples.seatA, QuotaPersonSamples.seatB])
        #expect(after.allSatisfy { $0.account == QuotaPersonSamples.workspace })
        #expect(after.allSatisfy { model.offersSavedReset($0, computerID: "a") })
    }

    /// A seat's press refused with `unknown_account`, because the workspace
    /// is back to one merged row, is definite: nothing is sent again, the
    /// sheet shows the existing line and stops offering the hold, and the
    /// page reads the merged row in place of both seats.
    @Test func aSeatPressRefusedForAMergedWorkspaceIsNotResent() async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(try QuotaPersonSamples.refusal("error-unknown_account.json"))])
        await computer.setUsageResponse(.success(try QuotaPersonSamples.served(QuotaPersonSamples.twoSeats())))
        let model = seatModel(computer, defaults: store)
        await model.refresh()
        let seats = try #require(model.readings.first?.reading.entries)
        try #require(seats.count == 2)
        let seat = seats[0]
        #expect(seat.personId == QuotaPersonSamples.seatA)
        try openRecordedRequestID(for: seat, in: store)

        await computer.setUsageResponse(.success(try QuotaPersonSamples.served(QuotaPersonSamples.personUnknown())))
        let outcome = await model.useSavedReset(seat, computerID: "a")
        #expect(outcome == .refused(code: "unknown_account"))
        #expect(outcome.settlesRequest && !outcome.allowsAnotherPress)
        #expect(outcome.message(locale: .current, timeZone: .current)
                == "The computer no longer has a Codex login for this account.")

        let recorded = try recordedSeatRequest().params
        let presses = await computer.sent
        try #require(presses.count == 1)
        #expect(presses[0].params as NSDictionary == recorded as NSDictionary)
        #expect(await computer.lookedUpEffects.isEmpty)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(await computer.usageReads == 2)
        let after = try #require(model.readings.first?.reading.entries)
        #expect(after.count == 1 && after[0].personId == nil && after[0].account == QuotaPersonSamples.workspace)
        #expect(model.offersSavedReset(after[0], computerID: "a"))
    }

    @Test func anUnknownSeatIsNotRetriedAndNeedsAFreshReadingBeforeReofferingReset() async throws {
        let rows = try QuotaPersonSamples.rows(QuotaPersonSamples.twoSeats()).map { row in
            row.merging(["savedResets": ["availableCount": 1]]) { _, new in new }
        }
        let reply = try QuotaPersonSamples.reply(rows)
        let computer = ResetComputer(replies: [.failure(FedFailure.moduleError(code: "unknown_account"))])
        await computer.setUsageResponse(.success(reply))
        let model = model(computer, defaults: defaults())
        await model.refresh()
        let seats = try #require(model.readings.first?.reading.entries)
        try #require(seats.count == 2)
        #expect(seats.allSatisfy { model.offersSavedReset($0, computerID: "a") })

        await computer.setUsageResponse(.failure(.disconnected))
        #expect(await model.useSavedReset(seats[0], computerID: "a") == .refused(code: "unknown_account"))
        #expect(await computer.usageReads == 2)
        #expect(!model.offersSavedReset(seats[0], computerID: "a"))
        #expect(model.offersSavedReset(seats[1], computerID: "a"))
        #expect(!model.hasSavedResetToCheck(seats[1], computerID: "a"))
        #expect(await model.useSavedReset(seats[0], computerID: "a") == .notSent)
        #expect(await computer.sent.count == 1)

        await computer.setUsageResponse(.success(reply))
        await model.refresh()
        #expect(model.offersSavedReset(seats[0], computerID: "a"))
        #expect(await computer.sent.count == 1)
    }

    private func resetReply(echo personID: String?) throws -> ResetComputer.Reply {
        var result = ["outcome": "reset"]
        result["person_id"] = personID
        return .wireBody(try JSONSerialization.data(withJSONObject: ["result": result]))
    }

    @Test func aLostReplyReadsTheRecordedResetWithoutSendingAgain() async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected), .success("success-reset")],
                                     settled: .success("success-reset"))
        let model = model(computer, defaults: store)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        #expect(await computer.sent.count == 1)
        #expect(await computer.lookedUpEffects == ["e1"])
        #expect(await computer.lookupTimeouts == [.seconds(20)])
        #expect(await computer.usageReads == 1)
        #expect(store.dictionary(forKey: "quotas.savedResetOpenRequests")?.isEmpty == true)

        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        let ids = await computer.sent.map { $0.params["request_id"] as? String }
        #expect(ids.count == 2 && ids[0] != ids[1])
    }

    @Test(arguments: ["recently_reset", "provider_unavailable"])
    func aLostReplyReadsTheRecordedRefusal(code: String) async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected)],
                                     settled: .failure(FedFailure.moduleError(code: code)))
        let model = model(computer, defaults: store)
        let expected: SavedResetOutcome = code == "recently_reset"
            ? .recentlyReset(lastResetAt: nil) : .refused(code: code)
        #expect(await model.useSavedReset(entry(), computerID: "a") == expected)
        #expect(await computer.sent.count == 1)
        #expect(await computer.lookedUpEffects == ["e1"])
        #expect(await computer.usageReads == 0)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == expected.settlesRequest)
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == expected.settlesRequest)
    }

    @Test func aLostReplyRecordedAsNotSentKeepsItsRequestOpen() async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected), .success("success-reset")],
                                     settled: .failure(FedFailure.mutationNotSent(code: "session_lost_before_write")))
        let model = model(computer, defaults: store)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .notSent)
        #expect(await computer.sent.count == 1)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.count == 1)
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.values.first as? String == "e1")
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        let ids = await computer.sent.map { $0.params["request_id"] as? String }
        #expect(ids.count == 2 && ids[0] == ids[1])
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == true)
    }

    @Test(arguments: [FedSettledOutcomeError.unknownEffect, .resultNotRetained, .timedOut, .storeClosed])
    func anUnresolvedLostReplyKeepsItsEffectForAnotherCheck(error: FedSettledOutcomeError) async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected)], settled: .failure(error))
        let model = model(computer, defaults: store)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .unconfirmed)
        #expect(await computer.sent.count == 1)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.count == 1)
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.values.first as? String == "e1")
        #expect(await model.checkSavedReset(entry(), computerID: "a") == .unconfirmed)
        #expect(await computer.sent.count == 1)
        #expect(await computer.lookedUpEffects == ["e1", "e1"])
    }

    @Test(arguments: ["success-reset", "success-already_redeemed"])
    func aRelaunchReadsTheOpenEffectWithoutSending(name: String) async throws {
        let store = defaults()
        let first = ResetComputer(replies: [.failure(FedFailure.disconnected)],
                                  settled: .failure(FedSettledOutcomeError.timedOut))
        #expect(await model(first, defaults: store).useSavedReset(entry(), computerID: "a") == .unconfirmed)
        let second = ResetComputer(replies: [], settled: .success(name))
        let relaunched = model(second, defaults: store)
        #expect(await relaunched.checkSavedReset(entry(), computerID: "a") == .reset)
        #expect(await second.sent.isEmpty)
        #expect(await second.lookedUpEffects == ["e1"])
        #expect(await second.usageReads == 1)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(store.dictionary(forKey: SavedResetRequests.effectsKey)?.isEmpty == true)
        #expect(await relaunched.checkSavedReset(entry(), computerID: "a") == nil)
        #expect(await second.lookedUpEffects == ["e1"])
    }

    @Test func aSheetCheckUsesTheSameSettlementRuleAsAPress() async throws {
        let store = defaults()
        let key = ["a", "codex", "synthetic-codex-id"].joined(separator: "\u{1}")
        let requests = SavedResetRequests(defaults: store)
        let id = requests.requestID(for: key)
        requests.rememberEffect("e1", for: key)
        let computer = ResetComputer(replies: [], settled: .failure(FedFailure.mutationNotSent(code: "session_lost_before_write")))
        let model = model(computer, defaults: store)
        #expect(await model.checkSavedReset(entry(), computerID: "a") == .notSent)
        #expect(requests.requestID(for: key) == id)
        #expect(requests.effect(for: key) == "e1")

        await computer.setRecorded(.failure(FedFailure.moduleError(code: "provider_unavailable")))
        #expect(await model.checkSavedReset(entry(), computerID: "a") == .refused(code: "provider_unavailable"))
        #expect(requests.requestID(for: key) == id)
        #expect(requests.effect(for: key) == "e1")

        await computer.setRecorded(.failure(FedFailure.moduleError(code: "recently_reset")))
        #expect(await model.checkSavedReset(entry(), computerID: "a") == .recentlyReset(lastResetAt: nil))
        #expect(requests.effect(for: key) == nil)
        #expect(store.dictionary(forKey: SavedResetRequests.defaultsKey)?.isEmpty == true)
        #expect(await computer.sent.isEmpty)
    }

    @Test func aResetRefreshesOnlyTheComputerThatUsedIt() async throws {
        let first = ResetComputer(replies: [.success("success-reset")],
                                  usageRows: ["usage-get-row-before.json", "usage-get-row-after.json"])
        let other = ResetComputer(replies: [])
        let model = QuotasModel(computers: [.init(id: "a", name: "First", client: first),
                                           .init(id: "b", name: "Other", client: other)], defaults: defaults())
        await model.refresh()
        #expect(model.readings.first?.reading.entries.first?.savedResets?.availableCount == 2)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        #expect(await first.usageReads == 2)
        #expect(await other.usageReads == 1)
        #expect(model.readings.first?.reading.entries.first?.savedResets?.availableCount == 1)
    }

    @Test func aSheetChecksOnlyAnOpenRequestWithAnEffect() async throws {
        let store = defaults()
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected)],
                                     settled: .failure(FedSettledOutcomeError.timedOut))
        let model = model(computer, defaults: store)
        #expect(!model.hasSavedResetToCheck(entry(), computerID: "a"))

        let requests = SavedResetRequests(defaults: store)
        let key = ["a", "codex", "synthetic-codex-id"].joined(separator: "\u{1}")
        _ = requests.requestID(for: key)
        #expect(!model.hasSavedResetToCheck(entry(), computerID: "a"))

        #expect(await model.useSavedReset(entry(), computerID: "a") == .unconfirmed)
        #expect(model.hasSavedResetToCheck(entry(), computerID: "a"))
        await computer.setRecorded(.success("success-reset"))
        #expect(await model.checkSavedReset(entry(), computerID: "a") == .reset)
        #expect(!model.hasSavedResetToCheck(entry(), computerID: "a"))
        #expect(await computer.sent.count == 1)
    }

    @Test func anOpenIDFromBeforeEffectTrackingIsStillReused() async throws {
        let store = defaults()
        let key = ["a", "codex", "synthetic-codex-id"].joined(separator: "\u{1}")
        store.set([key: ["id": "ckios-open-before-upgrade", "sentAt": String(Date().timeIntervalSince1970)]],
                  forKey: "quotas.savedResetOpenRequests")
        let computer = ResetComputer(replies: [.success("success-already_redeemed")])
        let model = model(computer, defaults: store)
        #expect(await model.checkSavedReset(entry(), computerID: "a") == nil)
        #expect(await computer.lookedUpEffects.isEmpty)
        #expect(await computer.sent.isEmpty)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        #expect(await computer.sent.first?.params["request_id"] as? String == "ckios-open-before-upgrade")
    }

    /// The phone sends exactly the recorded request's fields, as built: no
    /// identity fields, snake_case kept, and a request id insula accepts.
    @Test func thePressSendsExactlyTheRecordedFields() async throws {
        let computer = ResetComputer(replies: [.success("success-reset")])
        let model = model(computer, defaults: defaults())
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)

        let recorded = try ResetSamples.object(Self.request)
        let recordedParams = try #require(recorded["params"] as? [String: Any])
        let sent = try #require(await computer.sent.first)
        #expect(sent.method == recorded["method"] as? String)
        #expect(Set(sent.params.keys) == Set(recordedParams.keys))
        #expect(sent.params["provider"] as? String == "codex")
        #expect(sent.params["account"] as? String == "synthetic-codex-id")
        let id = try #require(sent.params["request_id"] as? String)
        #expect(id.count >= 8 && id.count <= 128
                && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") },
                "insula refuses the request id \(id)")

        #expect(FedManagementClient.moduleOverrides[FedOperation.usageUseSavedReset.rawValue] == "insula")
        let wire = try FedManagementClient.wireParams(
            ["provider": "codex", "account": "x", "request_id": id],
            harness: "ck-app", sessionID: "s", callerDirectory: "/d",
            method: FedOperation.usageUseSavedReset.rawValue)
        let object = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
        #expect(Set(object.keys) == ["provider", "account", "request_id"],
                "identity fields were added to the saved-reset request")
    }

    /// A press whose reply was lost is repeated under the same request id, so
    /// it can't use a second reset; once the computer answers, the next press
    /// is a new request.
    @Test func aLostReplyIsRepeatedUnderTheSameID() async throws {
        let computer = ResetComputer(replies: [
            .failure(FedFailure.disconnected), .success("success-reset"), .success("success-reset"),
        ])
        let model = model(computer, defaults: defaults())
        #expect(await model.useSavedReset(entry(), computerID: "a") == .unconfirmed)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        let ids = await computer.sent.map { $0.params["request_id"] as? String }
        #expect(ids[0] == ids[1], "the repeat of a lost press got a new id")
        #expect(ids[1] != ids[2], "a press after a settled one reused its id")
    }

    /// The open request id outlives the app: a relaunched model repeats it.
    @Test func theOpenIDSurvivesARelaunch() async throws {
        let store = defaults()
        let first = ResetComputer(replies: [.failure(FedFailure.disconnected)])
        #expect(await model(first, defaults: store).useSavedReset(entry(), computerID: "a") == .unconfirmed)
        let second = ResetComputer(replies: [.success("success-already_redeemed")])
        #expect(await model(second, defaults: store).useSavedReset(entry(), computerID: "a") == .reset)
        let before = await first.sent.first?.params["request_id"] as? String
        let after = await second.sent.first?.params["request_id"] as? String
        #expect(before != nil && before == after)
    }

    /// `provider_unavailable` keeps the request open; any other refusal
    /// settles it.
    @Test func onlyProviderUnavailableKeepsTheRequestOpen() async throws {
        let computer = ResetComputer(replies: [
            .failure(FedFailure.moduleError(code: "provider_unavailable")),
            .failure(FedFailure.moduleError(code: "recently_reset")),
            .success("success-reset"),
        ])
        let model = model(computer, defaults: defaults())
        #expect(await model.useSavedReset(entry(), computerID: "a") == .refused(code: "provider_unavailable"))
        #expect(await model.useSavedReset(entry(), computerID: "a") == .recentlyReset(lastResetAt: nil))
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
        let ids = await computer.sent.map { $0.params["request_id"] as? String }
        #expect(ids[0] == ids[1])
        #expect(ids[1] != ids[2])
    }

    /// A request that never left the phone used nothing. Its id stays open,
    /// so the next press repeats it, which is safe: insula never saw it.
    @Test func aRequestThatNeverLeftUsedNothing() async throws {
        let computer = ResetComputer(replies: [
            .failure(UndispatchedCallError(FedFailure.disconnected)), .success("success-reset"),
        ])
        let model = model(computer, defaults: defaults())
        #expect(await model.useSavedReset(entry(), computerID: "a") == .notSent)
        #expect(await model.useSavedReset(entry(), computerID: "a") == .reset)
    }

    /// Each account on each computer has its own open request.
    @Test func eachAccountHasItsOwnRequest() async throws {
        let computer = ResetComputer(replies: [.failure(FedFailure.disconnected), .failure(FedFailure.disconnected)])
        let model = model(computer, defaults: defaults())
        _ = await model.useSavedReset(entry(account: "one"), computerID: "a")
        _ = await model.useSavedReset(entry(account: "two"), computerID: "a")
        let ids = await computer.sent.map { $0.params["request_id"] as? String }
        #expect(ids.count == 2 && ids[0] != ids[1])
    }

    /// The button shows only for a Codex account with a reset left, on a
    /// computer that serves the operation.
    @Test func theButtonShowsOnlyWhereAResetCanBeUsed() async throws {
        let serving = ResetComputer(replies: [], offersReset: true)
        let model = model(serving, defaults: defaults())
        await model.refresh()
        #expect(model.offersSavedReset(entry(), computerID: "a"))
        #expect(!model.offersSavedReset(entry(resets: 0), computerID: "a"))
        #expect(!model.offersSavedReset(entry(provider: "claude"), computerID: "a"))
        #expect(!model.offersSavedReset(entry(account: nil), computerID: "a"))
        #expect(!model.offersSavedReset(entry(), computerID: "b"))

        let notServing = ResetComputer(replies: [], offersReset: false)
        let other = self.model(notServing, defaults: defaults())
        await other.refresh()
        #expect(!other.offersSavedReset(entry(), computerID: "a"))
    }

    @Test func theFootnoteNamesWhatAPressUses() {
        #expect(SavedResetControl.footnote(remaining: 2)
                == "Resets this Codex account's usage limit now, using 1 of your 2 saved resets. This can't be undone.")
        #expect(SavedResetControl.footnote(remaining: 1)
                == "Resets this Codex account's usage limit now, using your last saved reset. This can't be undone.")
    }

    /// After a used reset or none left, the sheet stops offering the button,
    /// so a stale count can't invite a second press.
    @Test func aUsedResetTakesTheButtonAway() {
        #expect(!SavedResetOutcome.reset.allowsAnotherPress)
        #expect(!SavedResetOutcome.noCredit.allowsAnotherPress)
        #expect(SavedResetOutcome.unconfirmed.allowsAnotherPress)
        #expect(SavedResetOutcome.refused(code: "provider_unavailable").allowsAnotherPress)
        #expect(!SavedResetOutcome.refused(code: "forbidden").allowsAnotherPress)
    }
}

/// Answers `usage.use_saved_reset` from a script of recorded replies and
/// refusals, `usage.get` with insula's recorded reading, and keeps each
/// request it was sent.
private actor ResetComputer: ManagementClient {
    enum Reply: Sendable {
        case success(String)
        case wireBody(Data)
        case failure(any Error)
    }

    struct Sent: @unchecked Sendable {
        let method: String
        let params: [String: Any]
    }

    private var replies: [Reply]
    private var bodyGate: SecretTestGate?
    private var settled: Reply?
    private var usageRows: [String]
    private var usageResponse: Result<Data, FedFailure>?
    private let offersReset: Bool
    private(set) var sent: [Sent] = []
    private(set) var lookedUpEffects: [String] = []
    private(set) var lookupTimeouts: [Duration] = []
    private(set) var usageReads = 0

    init(replies: [Reply], offersReset: Bool = true, settled: Reply? = nil, usageRows: [String] = []) {
        self.replies = replies
        self.offersReset = offersReset
        self.settled = settled
        self.usageRows = usageRows
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return try await ManagementTrackedReply(body: call(method: method, params: params), effect: "e1")
        } catch {
            throw ManagementTrackedCallError(effect: settled == nil ? nil : "e1", underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookedUpEffects.append(effect)
        lookupTimeouts.append(timeout)
        switch settled {
        case let .success(name):
            return try FedManagementClient.decodeReply(body: ResetSamples.reply(name), method: method)
        case let .wireBody(data):
            return try FedManagementClient.decodeReply(body: data, method: method)
        case let .failure(error):
            throw error
        case nil:
            throw FedSettledOutcomeError.unknownEffect
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.usageUseSavedReset.rawValue ? offersReset : true
    }

    func setRecorded(_ reply: Reply) { settled = reply }
    func holdNextBody(on gate: SecretTestGate) { bodyGate = gate }
    func setUsageResponse(_ reply: Result<Data, FedFailure>) { usageResponse = reply }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        if method == FedOperation.usageGet.rawValue {
            usageReads += 1
            if let usageResponse { return try usageResponse.get() }
            if let row = usageRows.first {
                if usageRows.count > 1 { usageRows.removeFirst() }
                return Data("[".utf8) + (try ResetSamples.data(row)) + Data("]".utf8)
            }
            return try Data(contentsOf: folder.appendingPathComponent("quota-phone-v1/usage-get.json"))
        }
        let body = try JSONSerialization.data(withJSONObject: params)
        sent.append(Sent(method: method,
                         params: try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]))
        guard !replies.isEmpty else { throw FedFailure.disconnected }
        switch replies.removeFirst() {
        case let .success(name):
            return try FedManagementClient.decodeReply(body: ResetSamples.reply(name), method: method)
        case let .wireBody(data):
            if let bodyGate {
                self.bodyGate = nil
                await bodyGate.wait()
            }
            return try FedManagementClient.decodeReply(body: data, method: method)
        case let .failure(error):
            throw error
        }
    }
}
