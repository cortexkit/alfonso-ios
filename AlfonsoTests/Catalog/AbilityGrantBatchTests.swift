import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Turning on several abilities in one request, which the computer saves as a whole or not at all.
///
/// The bodies are written here in the shapes the contract records. Its recordings aren't published under a release
/// tag yet, so they stay out of `Fixtures` and are read only from a folder named by
/// `ABILITY_GRANT_ITEMS_PRIVATE_SAMPLES`.
@MainActor
struct AbilityGrantBatchTests {
    nonisolated static let samples = ProcessInfo.processInfo.environment["ABILITY_GRANT_ITEMS_PRIVATE_SAMPLES"].map { URL(fileURLWithPath: $0) }
    nonisolated static let notSaved = "Not saved. Your changes are still here."
    nonisolated static let calendar = "@cortexkit/ability-calendar"
    nonisolated static let notes = "@example/ability-notes"
    nonisolated static let reminders = "@cortexkit/ability-reminders"
    nonisolated static let items = [
        GrantItem(ability: calendar, reach_digest: "sha256:calendar", picks: ["calendar": ["work"]]),
        GrantItem(ability: notes, reach_digest: "sha256:notes", picks: ["apps": ["editor"]]),
        GrantItem(ability: reminders, reach_digest: "sha256:reminders", picks: ["list": ["home"]]),
    ]

    // MARK: Accepted

    @Test(arguments: [3, 16])
    func oneRequestTurnsOnEveryAbility(limit: Int) async throws {
        // An existing grant left alone does not occupy a place in the request.
        let run = try await prepare(reply: accepted(), limit: limit, contactsGranted: true)
        await run.model.save()

        let requests = await run.host.writes
        #expect(requests.map(\.operation) == [.abilityAccessGrant])
        let sent = try JSONDecoder().decode(GrantRequest.self, from: try #require(requests.first).body)
        #expect(sent.params.agent_id == "settings-agent")
        #expect(sent.params.items == Self.items)
        #expect(requests.first?.keys == ["agent_id", "items"])
        #expect(run.model.abilities?.first { $0.ability == GrantHost.contacts }?.state == "granted")
        await expectSaved(run)
    }

    /// A computer that can also let a Fonso change items says so beside each saved ability.
    @Test func anItemThatSaysMoreAboutWhatWasSavedIsConfirmed() async throws {
        let reply = json(["result": ["items": Self.items.map {
            ["ability": $0.ability, "state": "granted", "changes": false] as [String: Any]
        }]])
        let run = try await prepare(reply: reply)
        await run.model.save()

        #expect(await run.host.settlementReads == 0)
        await expectSaved(run)
    }

    @Test(arguments: Malformed.allCases, [false, true])
    func anUnreadableSuccessIsCheckedAndNeverPartlyAccepted(_ body: Malformed, allLanded: Bool) async throws {
        let run = try await prepare(reply: body.reply())
        // The transport kept the same unreadable answer, so only the list can say what was saved.
        await run.host.settle(.recorded)
        let landed = allLanded ? Self.items : Array(Self.items.prefix(1))
        await run.host.land(landed)
        await run.model.save()

        #expect(await run.host.settlementReads == 1)
        if allLanded { await expectSaved(run) } else { await expectNothingAccepted(run, status: Self.notSaved) }
    }

    @Test(arguments: [false, true])
    func anUnreadableSuccessWithoutARecordIsStillChecked(allLanded: Bool) async throws {
        let run = try await prepare(reply: Malformed.missing.reply(), tracked: false)
        if allLanded { await run.host.land(Self.items) }
        await run.model.save()

        #expect(await run.host.settlementReads == 0)
        if allLanded { await expectSaved(run) } else { await expectNothingAccepted(run, status: Self.notSaved) }
    }

    // MARK: Refused

    @Test func aRefusalNamingOneAbilityMarksOnlyItsRow() async throws {
        let run = try await prepare(reply: refusal("ability_changed", ability: Self.reminders))
        await run.model.save()

        #expect(await run.host.choiceReadsAfterWrite == [Self.reminders])
        #expect(run.model.showsChoices(Self.reminders))
        await expectNothingAccepted(run, status: Self.notSaved, errors: [Self.reminders: changedLine("Reminders")])
    }

    @Test func everyAbilityWithChangedChoicesIsReadAgainAndStaysOpen() async throws {
        let run = try await prepare(reply: refusal("ability_changed", ability: Self.calendar,
                                                   abilities: [Self.calendar, Self.reminders]))
        await run.model.save()

        #expect(await run.host.choiceReadsAfterWrite == [Self.calendar, Self.reminders])
        #expect(run.model.showsChoices(Self.calendar) && run.model.showsChoices(Self.reminders))
        #expect(!run.model.showsChoices(Self.notes))
        await expectNothingAccepted(run, status: Self.notSaved,
                                    errors: [Self.calendar: changedLine("Calendar"), Self.reminders: changedLine("Reminders")])
        #expect(run.model.draft.abilities[Self.notes] == .turnOn(reachDigest: "sha256:notes", picks: ["apps": ["editor"]]))

        // Both need a new choice, and switching one off leaves the other's choices on the page.
        #expect(run.model.hold == "Choose at least one calendar first.")
        run.model.switchAbility(try #require(run.model.abilities?.first { $0.ability == Self.reminders }))
        #expect(run.model.showsChoices(Self.calendar) && !run.model.showsChoices(Self.reminders))
        let section = try #require(run.model.abilityEdits[Self.calendar]?.choices.sections.first)
        run.model.togglePick("other", section: section, ability: Self.calendar)
        #expect(run.model.canSave)
    }

    @Test func aReasonThatHoldsForTheFirstAbilityIsNotRepeatedOnTheOthers() async throws {
        let run = try await prepare(reply: refusal("ability_store_unavailable", ability: Self.calendar,
                                                   abilities: [Self.calendar, Self.reminders]))
        await run.model.save()

        #expect(await run.host.choiceReadsAfterWrite.isEmpty)
        await expectNothingAccepted(run, status: Self.notSaved,
                                    errors: [Self.calendar: "Calendar stays off: what it reads isn’t on Home."])
    }

    @Test(arguments: ["operator_confirmation_declined", "operator_confirmation_unavailable"])
    func aRefusedCheckIsSaidOnceOnThePage(code: String) async throws {
        let run = try await prepare(reply: refusal(code))
        await run.model.save()
        await expectNothingAccepted(run, status: "Not saved. Your changes are still here. Verifying it’s you didn’t complete.")
        #expect(run.model.canSave)
    }

    @Test func aRefusalNamingNoAbilityIsSaidOnceOnThePage() async throws {
        let run = try await prepare(reply: refusal("ability_grants_unavailable"))
        await run.model.save()
        await expectNothingAccepted(run, status: Self.notSaved)
    }

    @Test(arguments: [
        #"{"ability":"@cortexkit/ability-mail"}"#,
        #"{"ability":7}"#,
        #"{"abilities":["@cortexkit/ability-calendar","@example/ability-notes"]}"#,
        #"{"ability":"@cortexkit/ability-calendar","abilities":["@cortexkit/ability-calendar","@cortexkit/ability-mail"]}"#,
        #"{"ability":"@cortexkit/ability-calendar","abilities":["@example/ability-notes","@cortexkit/ability-calendar"]}"#,
        #"{"ability":"@cortexkit/ability-calendar","abilities":["@cortexkit/ability-calendar"]}"#,
        #"{"ability":"@cortexkit/ability-calendar","abilities":["@cortexkit/ability-calendar",7]}"#,
    ])
    func aRefusalWhoseNamesDoNotFitTheRequestMarksNoRow(detail: String) async throws {
        let run = try await prepare(reply: Data(#"{"outcome":"ability_changed","detail":\#(detail)}"#.utf8))
        await run.model.save()
        #expect(await run.host.choiceReadsAfterWrite.isEmpty)
        await expectNothingAccepted(run, status: Self.notSaved)
    }

    // MARK: Lost replies

    @Test func aLostReplyWaitsWithoutResendingThenTakesTheRecordedAnswer() async throws {
        for recorded in [accepted(), refusal("ability_changed", ability: Self.calendar, abilities: [Self.calendar, Self.reminders])] {
            let run = try await prepare(reply: recorded, loseReply: true)
            // The list shows one of them granted, but the request may still be on its way.
            await run.host.land(Array(Self.items.prefix(1)))
            await run.model.save()
            #expect(run.model.awaitingReadBack)
            #expect(!run.model.canSave)
            #expect(run.model.savedPicks.isEmpty && run.model.draft.abilities.count == 3)
            await run.model.save()

            await run.host.settle(.recorded)
            await run.model.refresh()
            #expect(!run.model.awaitingReadBack)
            #expect(await run.host.settlementReads == 2)
            if recorded == accepted() {
                await expectSaved(run)
            } else {
                await expectNothingAccepted(run, status: Self.notSaved, errors: [
                    Self.calendar: changedLine("Calendar"), Self.reminders: changedLine("Reminders"),
                ])
            }
        }
    }

    @Test(arguments: [0, 1, 2, 3])
    func withNoRecordedAnswerTheListDecidesForAllOfThem(landed: Int) async throws {
        let run = try await prepare(reply: accepted(), loseReply: true)
        await run.host.settle(.gone)
        await run.host.land(Array(Self.items.prefix(landed)))
        await run.model.save()

        #expect(!run.model.awaitingReadBack)
        if landed == 3 { await expectSaved(run) } else { await expectNothingAccepted(run, status: Self.notSaved) }
    }

    @Test func aListShowingEveryGrantSettlesARequestStillInFlight() async throws {
        let run = try await prepare(reply: accepted(), loseReply: true)
        await run.host.land(Self.items)
        await run.model.save()
        #expect(!run.model.awaitingReadBack)
        await expectSaved(run)
    }

    @Test func aRequestThatNeverLeftIsNotSaved() async throws {
        let run = try await prepare(reply: accepted(), loseReply: true)
        await run.host.settle(.notSent)
        await run.model.save()
        await expectNothingAccepted(run, status: Self.notSaved)
    }

    @Test(arguments: [false, true])
    func anAbilityThatWasOnMustShowTheNewPicks(saved: Bool) async throws {
        let run = try await prepare(reply: accepted(), loseReply: true, repickFirst: true)
        #expect(run.model.savedPicks[Self.calendar] == ["calendar": ["other"]])
        await run.host.settle(.gone)
        // Every ability reads as granted either way; only Calendar's picks tell whether the request was saved.
        await run.host.land(saved ? Self.items : Array(Self.items.dropFirst()))
        await run.model.save()

        #expect(await run.host.writes.count == 1)
        #expect(await run.host.choiceReadsAfterWrite == [Self.calendar])
        #expect(run.model.draft.abilities.count == (saved ? 0 : 3))
        #expect(run.model.savedPicks[Self.calendar] == ["calendar": [saved ? "work" : "other"]])
        #expect(run.model.status == (saved ? "Saved" : Self.notSaved))
    }

    // MARK: What goes in the request

    @Test(arguments: [nil, 16] as [Int?])
    func olderComputersAndASingleAbilityUseTheSingleRequest(limit: Int?) async throws {
        let run = try await prepare(items: limit == nil ? Self.items : Array(Self.items.prefix(1)), reply: accepted(), limit: limit)
        await run.model.save()

        let calls = await run.host.writes
        #expect(calls.map(\.operation) == Array(repeating: .abilityAccessGrant, count: run.items.count))
        #expect(calls.compactMap(\.ability) == run.items.map(\.ability).sorted())
        #expect(calls.allSatisfy { $0.keys == ["agent_id", "ability", "reach_digest", "picks"] })
        #expect(run.model.status == "Saved")
    }

    @Test(arguments: [false, true])
    func turningOneOffInTheSameSaveIsItsOwnRequest(groupRefused: Bool) async throws {
        let run = try await prepare(reply: groupRefused ? refusal("ability_grants_unavailable") : accepted(), turnOffContacts: true)
        await run.model.save()

        let calls = await run.host.writes
        #expect(calls.map(\.operation) == [.abilityAccessGrant, .abilityAccessRevoke])
        #expect(calls.last?.ability == GrantHost.contacts)
        #expect(calls.last?.keys == ["agent_id", "ability"])
        #expect(run.model.abilities?.first { $0.ability == GrantHost.contacts }?.state == "none")
        #expect(run.model.draft.abilities[GrantHost.contacts] == nil)
        #expect(run.model.draft.abilities.count == (groupRefused ? 3 : 0))
        #expect(run.model.status == (groupRefused ? Self.notSaved : "Saved"))
    }

    @Test(arguments: [16, 2])
    func exceedingTheLimitSendsNoneOfTheSave(limit: Int) async throws {
        let items = (0...limit).map { GrantItem(ability: "@example/ability-\($0)", reach_digest: "digest", picks: [:]) }
        let run = try await prepare(items: items, reply: accepted(), limit: limit, turnOffContacts: true)
        run.model.change(.init(kind: .capability, id: "web.search/v1")) { $0.checked = true; $0.delivery = "pinned" }
        try #require(!run.model.draft.items.isEmpty)
        let changes = run.model.draft.count
        await run.model.save()

        #expect(await run.host.writes.isEmpty)
        #expect(run.model.draft.count == changes)
        #expect(run.model.status == "Turn on or update at most \(limit) abilities in one save.")
        #expect(run.model.canSave)
    }

    @Test func changingPicksCountsTowardTheLimit() async throws {
        let run = try await prepare(reply: accepted(), limit: 2, repickFirst: true)
        await run.model.save()

        #expect(await run.host.writes.isEmpty)
        #expect(run.model.draft.abilities.count == 3)
        #expect(run.model.status == "Turn on or update at most 2 abilities in one save.")
    }

    /// The list allows 16, but the text of the check can hold fewer when the names are long.
    @Test func aSaveTooLongForTheCheckSaysHowManyFit() async throws {
        let run = try await prepare(reply: json(["outcome": "invalid_request",
                                                 "detail": ["field": "/items", "max": 2, "reason": "invalid_value"] as [String: Any]]))
        await run.model.save()
        await expectNothingAccepted(run, status: "Turn on or update at most 2 abilities in one save.")
        #expect(run.model.canSave)
    }

    /// A limit the save already keeps isn't one.
    @Test(arguments: [0, 3, 4])
    func aLimitTheSaveAlreadyKeepsIsAnOrdinaryRefusal(_ limit: Int) async throws {
        let run = try await prepare(reply: json(["outcome": "invalid_request",
                                                 "detail": ["field": "/items", "max": limit, "reason": "invalid_value"] as [String: Any]]))
        await run.model.save()
        await expectNothingAccepted(run, status: Self.notSaved)
    }

    // MARK: Recorded exchanges

    @Test(.enabled(if: AbilityGrantBatchTests.samples != nil)) func theRecordedListAdvertisesTheLimit() throws {
        let body = try FedManagementClient.decodeReply(body: recorded("list.reply"), method: FedOperation.abilityAccessList.rawValue)
        let list: ConfigurationWire.Abilities = try ConfigurationClient.decode(body)
        #expect(list.grantBatchLimit == 16)
        #expect(list.abilities.map(\.title) == ["Calendar", "Contacts", "Reminders"])
    }

    @Test(.enabled(if: AbilityGrantBatchTests.samples != nil),
          arguments: ["accepted", "declined", "invalid-item", "changed", "several-changed", "titles-too-long"])
    func theRecordedExchangesReadAsWritten(_ name: String) async throws {
        let request = try recorded("\(name).request")
        let items = try JSONDecoder().decode(GrantRequest.self, from: request).params.items
        let run = try await prepare(items: items, reply: recorded("\(name).reply"))
        await run.model.save()

        // The test's computer lists the recorded digests and picks, so the phone must send the recorded bytes exactly.
        #expect(await run.host.writes.first?.body == Data(request.dropLast()))
        switch name {
        case "accepted": await expectSaved(run)
        case "declined":
            await expectNothingAccepted(run, status: "Not saved. Your changes are still here. Verifying it’s you didn’t complete.")
        case "titles-too-long":
            await expectNothingAccepted(run, status: "Turn on or update at most 3 abilities in one save.")
        case "invalid-item":
            await expectNothingAccepted(run, status: Self.notSaved, errors: [Self.reminders: changedLine("Reminders")])
        case "changed":
            await expectNothingAccepted(run, status: Self.notSaved, errors: [Self.calendar: changedLine("Calendar")])
        default:
            await expectNothingAccepted(run, status: Self.notSaved, errors: [
                Self.calendar: changedLine("Calendar"), Self.reminders: changedLine("Reminders"),
            ])
        }
    }

    // MARK: The page

    @Test func thePageSaysNothingWasSavedNextToTheChoicesToMakeAgain() async throws {
        let run = try await prepare(reply: refusal("ability_changed", ability: Self.calendar, abilities: [Self.calendar, Self.reminders]))
        let page = ConfigurationPage(model: run.model, startRead: false)
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Abilities", in: page)
        await run.model.save()

        let labels = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.filter { $0 == Self.notSaved }.count == 1)
        #expect(labels.contains("Choose at least one calendar first."))
        #expect(labels.filter { $0 == changedLine("Calendar") }.count == 1)
        #expect(labels.filter { $0 == changedLine("Reminders") }.count == 1)
        #expect(labels.contains("Pick calendar") && labels.contains("Pick list"))
        #expect(!labels.contains("Pick apps"))
    }

    @Test func thePageShowsADeclinedCheckOnce() async throws {
        let run = try await prepare(reply: refusal("operator_confirmation_declined"))
        let page = ConfigurationPage(model: run.model, startRead: false)
        page.loadViewIfNeeded()
        try ConfigurationModelTestsHelpers.tapTab("Abilities", in: page)
        await run.model.save()

        let labels = ConfigurationModelTestsHelpers.descendants(page.view).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.filter { $0.contains(VerificationWords.incomplete) }
            == ["Not saved. Your changes are still here. Verifying it’s you didn’t complete."])
    }
}

/// Bodies that aren't exactly the requested abilities, in order, each granted.
enum Malformed: String, CaseIterable, Sendable {
    case missing, extra, repeated, reordered, stranger, off, unknownState, refused, refusedAndGranted, noState, notAList, noItems

    func reply() -> Data {
        func granted(_ id: String) -> [String: Any] { ["ability": id, "state": "granted"] }
        let first = granted(AbilityGrantBatchTests.calendar), second = granted(AbilityGrantBatchTests.notes), third = granted(AbilityGrantBatchTests.reminders)
        let refusal: [String: Any] = ["outcome": "ability_changed"]
        let result: [String: Any] = switch self {
        case .missing: ["items": [first, second]]
        case .extra: ["items": [first, second, third, granted("@cortexkit/ability-mail")]]
        case .repeated: ["items": [first, second, second]]
        case .reordered: ["items": [first, third, second]]
        case .stranger: ["items": [first, second, granted("@cortexkit/ability-mail")]]
        case .off: ["items": [first, second, ["ability": AbilityGrantBatchTests.reminders, "state": "none"]]]
        case .unknownState: ["items": [first, second, ["ability": AbilityGrantBatchTests.reminders, "state": "later"]]]
        case .refused: ["items": [first, second, ["ability": AbilityGrantBatchTests.reminders, "refusal": refusal]]]
        case .refusedAndGranted: ["items": [first, second, ["ability": AbilityGrantBatchTests.reminders, "state": "granted", "refusal": refusal]]]
        case .noState: ["items": [first, second, ["ability": AbilityGrantBatchTests.reminders]]]
        case .notAList: ["items": "granted"]
        case .noItems: ["state": "granted"]
        }
        return json(["result": result])
    }
}

private extension AbilityGrantBatchTests {
    struct Run {
        let model: ConfigurationModel
        let host: GrantHost
        let items: [GrantItem]
    }

    func accepted() -> Data {
        json(["result": ["items": Self.items.map { ["ability": $0.ability, "state": "granted"] }]])
    }

    func refusal(_ code: String, ability: String? = nil, abilities: [String]? = nil) -> Data {
        var detail: [String: Any] = [:]
        detail["ability"] = ability
        detail["abilities"] = abilities
        return json(detail.isEmpty ? ["outcome": code] : ["outcome": code, "detail": detail])
    }

    func recorded(_ name: String) throws -> Data {
        try Data(contentsOf: try #require(Self.samples).appendingPathComponent("\(name).json"))
    }

    func changedLine(_ title: String) -> String {
        "\(title)’s choices changed on Home. The page shows the new list; choose again."
    }

    /// A page with every item switched on and its picks made, ready to save.
    func prepare(items: [GrantItem] = AbilityGrantBatchTests.items, reply: Data, limit: Int? = 16, contactsGranted: Bool = false,
                 turnOffContacts: Bool = false, loseReply: Bool = false, tracked: Bool = true,
                 repickFirst: Bool = false) async throws -> Run {
        let host = GrantHost(items: items, reply: reply, limit: limit, contactsGranted: contactsGranted || turnOffContacts,
                             loseReply: loseReply, tracked: tracked, repicked: repickFirst ? items.first : nil)
        let model = ConfigurationModel(client: .init(management: host),
                                       agent: .init(id: "settings-agent", name: "Settings", computer: "Home", elsewhere: false))
        await model.refresh()
        for item in items {
            let row = try #require(model.abilities?.first { $0.ability == item.ability })
            if row.state == "granted" { model.openChoices(row) } else { model.switchAbility(row) }
            try await ConfigurationModelTests().waitForChoices(model, id: item.ability)
            let edit = try #require(model.abilityEdits[item.ability])
            for section in edit.choices.sections {
                for id in item.picks[section.key, default: []] { model.togglePick(id, section: section, ability: item.ability) }
            }
        }
        if turnOffContacts {
            model.switchAbility(try #require(model.abilities?.first { $0.ability == GrantHost.contacts }))
        }
        try #require(model.canSave)
        return Run(model: model, host: host, items: items)
    }

    func expectSaved(_ run: Run) async {
        #expect(await run.host.writes.count == 1)
        #expect(run.model.status == "Saved")
        #expect(run.model.draft.count == 0)
        #expect(run.model.abilityErrors.isEmpty)
        for item in run.items {
            #expect(run.model.abilities?.first { $0.ability == item.ability }?.state == "granted")
            #expect(run.model.savedPicks[item.ability] == item.picks)
        }
    }

    func expectNothingAccepted(_ run: Run, status: String, errors: [String: String] = [:]) async {
        #expect(await run.host.writes.count == 1)
        #expect(!run.model.awaitingReadBack)
        #expect(run.model.status == status)
        #expect(run.model.abilityErrors == errors)
        #expect(run.model.savedPicks.isEmpty)
        #expect(Set(run.model.draft.abilities.keys) == Set(run.items.map(\.ability)))
        #expect(run.model.draft.abilities.values.allSatisfy { $0.on })
        for item in run.items {
            #expect(run.model.abilities?.first { $0.ability == item.ability }?.state == "none")
        }
    }
}

struct GrantItem: Decodable, Equatable, Sendable {
    let ability: String
    let reach_digest: String
    let picks: [String: [String]]

    var title: String { ability.split(separator: "-").last.map { $0.capitalized } ?? ability }
}

private struct GrantRequest: Decodable {
    struct Params: Decodable {
        let agent_id: String
        let items: [GrantItem]
    }

    let params: Params
}

private func json(_ object: [String: Any]) -> Data {
    // Only literals written in this file reach here.
    try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
}

/// A computer that answers one group grant as told, and can lose that answer on the way back.
private actor GrantHost: ManagementClient {
    struct Write: Sendable {
        let operation: FedOperation
        let body: Data
        let ability: String?
        let keys: Set<String>
    }

    /// What the connection library says about the request.
    enum Record: Sendable { case inFlight, recorded, gone, notSent }

    static let contacts = "@cortexkit/ability-contacts"
    private let fallback = ConfigurationTestHost()
    private let items: [GrantItem]
    private let reply: Data
    private let limit: Int?
    private let contactsGranted: Bool
    private let loseReply: Bool
    private let effect: String?
    private let repicked: GrantItem?
    private var record = Record.inFlight
    /// The grants the computer shows once the request was sent.
    private var landed: [GrantItem] = []
    private(set) var writes: [Write] = []
    private(set) var choiceReadsAfterWrite: [String] = []
    private(set) var settlementReads = 0

    init(items: [GrantItem], reply: Data, limit: Int?, contactsGranted: Bool, loseReply: Bool, tracked: Bool, repicked: GrantItem?) {
        self.items = items
        self.reply = reply
        self.limit = limit
        self.contactsGranted = contactsGranted
        self.loseReply = loseReply
        effect = tracked ? "ability-effect" : nil
        self.repicked = repicked
    }

    func settle(_ record: Record) { self.record = record }
    func land(_ items: [GrantItem]) { landed = items }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .abilityAccessList: return try list()
        case .abilityAccessChoices: return try choices(try #require(params["ability"] as? String))
        default: return try await fallback.call(method: method, params: params)
        }
    }

    private func picks(_ id: String) -> [String: [String]]? {
        if !writes.isEmpty, let item = landed.first(where: { $0.ability == id }) { return item.picks }
        return repicked?.ability == id ? repicked?.picks.mapValues { _ in ["other"] } : nil
    }

    private func list() throws -> Data {
        func row(_ id: String, _ title: String, granted: Bool) -> [String: Any] {
            ["ability": id, "title": title, "state": granted ? "granted" : "none", "version": "1.0.0", "acts": false]
        }
        var rows = items.map { row($0.ability, $0.title, granted: picks($0.ability) != nil) }
        if contactsGranted { rows.append(row(Self.contacts, "Contacts", granted: true)) }
        var result: [String: Any] = ["abilities": rows]
        if let limit { result["grant_items"] = ["max": limit] }
        return try FedManagementClient.decodeReply(body: json(["result": result]), method: FedOperation.abilityAccessList.rawValue)
    }

    private func choices(_ id: String) throws -> Data {
        if !writes.isEmpty, id != Self.contacts { choiceReadsAfterWrite.append(id) }
        let item = items.first { $0.ability == id }
        let sections: [[String: Any]] = (item?.picks ?? [:]).map { key, options in
            ["key": key, "label": "Pick \(key)", "item_noun": key, "min": 1, "max": 1,
             "options": (options + ["other"]).map { ["id": $0, "label": $0] }]
        }
        var result: [String: Any] = ["reach_digest": item?.reach_digest ?? "", "sections": sections]
        result["picks"] = picks(id)
        return try FedManagementClient.decodeReply(body: json(["result": result]), method: FedOperation.abilityAccessChoices.rawValue)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let operation = try #require(FedOperation(rawValue: method))
        let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "unused", method: method)
        let body = Data("{\"method\":\"\(method)\",\"params\":".utf8) + (try wire.jsonData()) + Data("}".utf8)
        writes.append(.init(operation: operation, body: body, ability: params["ability"] as? String, keys: Set(params.keys)))
        do {
            let result: Data
            switch operation {
            case .abilityAccessGrant where params["items"] != nil:
                if loseReply { throw FedFailure.disconnected }
                result = try FedManagementClient.decodeReply(body: reply, method: method)
            case .abilityAccessGrant: result = try ConfigurationSamples.ability("grant", operation)
            case .abilityAccessRevoke: result = try ConfigurationSamples.ability("revoke", operation)
            default: throw ManagementCallError(message: "Unexpected write \(method)")
            }
            return ManagementTrackedReply(body: result, effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(effect == self.effect)
        #expect(method == FedOperation.abilityAccessGrant.rawValue)
        settlementReads += 1
        switch record {
        case .inFlight: throw FedSettledOutcomeError.timedOut
        case .recorded: return try FedManagementClient.decodeReply(body: reply, method: method)
        case .gone: throw FedSettledOutcomeError.resultNotRetained
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        }
    }
}
