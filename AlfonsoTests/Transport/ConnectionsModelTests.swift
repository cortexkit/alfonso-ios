import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ConnectionsModelTests {
    private let fixture = ConnectionsFixture.self

    @Test func openingAnUnpairedRouteMakesNoCallsToAnotherSource() async {
        let away = ConnectionsFixtureClient("away")
        let model = ConnectionsModel()
        model.updateComputers([away.source], accountID: "signed-in")
        model.open(connection: fixture.key)
        model.refresh()
        model.setForeground(false)
        model.setForeground(true)
        #expect(model.detailState == .unpaired)
        #expect(await away.calls.isEmpty)
        #expect(await away.writes.isEmpty)
        model.close()
    }

    @Test func overviewPublishesEachSourceAndNeverConfusesDuplicateIDs() async throws {
        let home = ConnectionsFixtureClient()
        let away = ConnectionsFixtureClient("away")
        let stopped = ConnectionLatch()
        await home.enqueue(.connectionsOverview, .offline, gate: stopped)
        await away.respond(.connectionsOverview, .body(fixture.overview([
            fixture.row(), fixture.row(id: "borrowed", owner: "paired"), fixture.row(id: "old", state: "revoked"),
        ])))
        let model = ConnectionsModel()
        model.updateComputers([home.source, away.source], accountID: "signed-in")
        model.open()
        try await readTestProgress { model.rows.map(\.id.computerID) == ["away"] }
        #expect(model.overviews["home"] == .loading)
        #expect(!model.isEmpty)
        await stopped.release()
        try await readTestProgress { model.overviews["home"] == .offline }

        model.refresh()
        try await readTestProgress { model.rows.map(\.id.computerID) == ["home", "away"] }
        #expect(Set(model.rows.map(\.id)).count == 2)
        await home.respond(.connectionsOverview, .body(fixture.overview([])))
        await away.respond(.connectionsOverview, .body(fixture.data(["connections": [["broken": true]]])))
        model.refresh()
        try await readTestProgress { model.overviews["away"] == .answered([], partial: true) }
        #expect(!model.isEmpty)
        await away.respond(.connectionsOverview, .malformedOverview)
        model.refresh()
        try await readTestProgress { model.overviews["away"] == .unreadable }
        #expect(!model.isEmpty)
        await away.respond(.connectionsOverview, .body(fixture.overview([])))
        model.refresh()
        try await readTestProgress { model.isEmpty }
        model.close()
    }

    @Test(arguments: [false, true]) func historyEchoesCursorAndRejectsAnEarlierCursor(repeated: Bool) async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        try await readTestProgress { model.recent.hasReadPage }
        let page = try #require(model.presentation)
        await client.enqueue(.auditList, .body(fixture.audit(1, next: 987)))
        await client.enqueue(.auditList, .body(fixture.audit(2, next: repeated ? 23 : nil)))
        if repeated { await client.enqueue(.auditList, .body(fixture.audit(3, next: 987))) }
        model.showHistory(page)
        try await readTestProgress { model.history.nextCursor == 987 }
        #expect(model.history.entries.first?.verdict == .allowed)
        #expect(model.history.entries.first?.outcome == .failed)
        #expect(model.history.entries.first?.completed == false)
        model.loadMoreHistory(page)
        model.loadMoreHistory(page)
        try await readTestProgress { model.history.entries.count == 2 }
        if repeated {
            model.loadMoreHistory(page)
            try await readTestProgress { model.history.problem == .nonadvancingCursor }
            #expect(model.history.entries.map(\.id) == [1, 2])
        }
        #expect(model.history.finished)
        model.loadMoreHistory(page)
        let requests = await client.calls.filter { $0.method == FedOperation.auditList.rawValue }
        #expect(requests.compactMap { $0.params["limit"] as? UInt64 } == (repeated ? [5, 50, 50, 50] : [5, 50, 50]))
        #expect(requests.map { $0.params["cursor"] as? UInt64 } == (repeated ? [nil, nil, 987, 23] : [nil, nil, 987]))
        model.close()
    }

    @Test func rosterAndLateReadsStayOnTheirOriginalSource() async throws {
        let home = ConnectionsFixtureClient()
        let away = ConnectionsFixtureClient("away")
        await home.agents([("colliding", "Home agent"), ("only-home", "Home only")])
        await away.agents([("colliding", "Away agent"), ("only-away", "Away only")])
        let model = ConnectionsModel()
        model.updateComputers([home.source, away.source], accountID: "signed-in")
        model.open()
        try await readTestProgress { model.rows.count == 2 }
        let late = ConnectionLatch()
        await home.enqueue(.policiesList, .body(fixture.policies([fixture.policy(action: "only-home")])), gate: late)
        model.show(fixture.key)
        try await readTestProgress { model.holderName(.agent("colliding")) == "Home agent" }
        let staleRead = try #require(model.policyReadInProgress)
        #expect(model.whoChoices == [.anyLocal, .agent("colliding"), .agent("only-home")])
        model.show(.init(computerID: "away", connectionID: "connection"))
        try await readTestProgress { model.holderName(.agent("colliding")) == "Away agent" && model.policies.value != nil }
        await late.release()
        await staleRead.value
        #expect(model.holderName(.agent("only-home")) == "A Fonso")
        #expect(model.whoChoices == [.anyLocal, .agent("colliding"), .agent("only-away")])
        #expect(model.policyRow(for: "only-home") == nil)
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.agent("only-away"), in: draft)
        try await readTestProgress { model.canAdd(in: draft) }
        await away.agents([("colliding", "Away agent")])
        model.refresh()
        try await readTestProgress { model.draft?.who == nil }
        #expect(!model.canAdd(in: draft))
        #expect(await home.writes.isEmpty)
        #expect(await away.writes.isEmpty)
        model.close()
    }

    @Test func refreshCannotSubmitWithThePreviousRoster() async throws {
        let client = ConnectionsFixtureClient()
        await client.agents([("leaving", "Leaving agent")])
        let model = try await fixture.open(client)
        try await readTestProgress { model.whoChoices.contains(.agent("leaving")) }
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.agent("leaving"), in: draft)
        let staleDecision = try #require(model.ruleDecision(in: draft))

        let rosterRead = ConnectionLatch()
        await client.enqueue(.agentFleetIdentity, .offline, gate: rosterRead)
        await client.respond(.policiesList, .body(fixture.policies([fixture.policy(setting: "ask_first")])))
        model.refresh()
        try await readTestProgress {
            let reads = await client.calls.filter { $0.method == FedOperation.agentFleetIdentity.rawValue }.count
            return reads == 2 && model.policyRow(for: "send")?.setting == .explicit(.askFirst)
                && model.operations.contains(.rulesAdd)
        }

        #expect(model.draft?.who == .agent("leaving"))
        #expect(model.whoChoices == [.anyLocal])
        #expect(!model.canAdd(in: draft))
        let sent = model.submit(staleDecision)
        #expect(!sent)
        if sent { try await readTestProgress { await client.completedDispatchAttempts == 1 } }
        #expect(await client.writes.isEmpty)

        await rosterRead.release()
        if sent { model.close(); return }
        try await readTestProgress { model.draft?.who == nil }
        #expect(!model.submit(staleDecision))
        model.chooseWho(.anyLocal, in: draft)
        #expect(model.canAdd(in: draft))
        #expect(await client.writes.isEmpty)
        model.close()
    }

    @Test(arguments: ["account", "connector", "non-direct", "missing", "unpaired", "account-switch"])
    func observedContextChangeVetoesAnOldQueuedWrite(change: String) async throws {
        let home = ConnectionsFixtureClient()
        let away = ConnectionsFixtureClient("away")
        let model = try await fixture.open(home)
        let page = try #require(model.presentation)
        let decision = try #require(model.policyDecision("send", effect: .block, in: page))
        let draft = try #require(model.openRuleDraft(page))
        let hold = ConnectionLatch()
        await home.holdDispatch(hold)
        #expect(model.submit(decision))
        try await readTestProgress { await home.dispatchAttempts == 1 }
        switch change {
        case "unpaired": model.updateComputers([away.source], accountID: "signed-in")
        case "account-switch": model.updateComputers([home.source, away.source], accountID: "other-account")
        default:
            let rows: [[String: String]] = switch change {
            case "account": [fixture.row(account: "changed")]
            case "connector": [fixture.row(name: "Other connector")]
            case "non-direct": [fixture.row(owner: "paired")]
            default: []
            }
            await home.respond(.connectionsOverview, .body(fixture.overview(rows)))
            model.updateComputers([home.source, away.source], accountID: "signed-in")
        }
        try await readTestProgress { model.presentation != page && model.rows.contains { $0.id.computerID == "away" } }
        #expect(model.draft == nil)
        #expect(!model.submit(decision))
        #expect(!model.canAdd(in: draft))
        await hold.release()
        try await readTestProgress { await home.completedDispatchAttempts == 1 }
        #expect(await home.writes.isEmpty)
        #expect(await away.writes.isEmpty)
        if change == "unpaired" { #expect(model.detailState == .unpaired) }
        model.close()
    }

    @Test func anUnreachableOverviewDoesNotEndTheHistoryVisit() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        defer { model.close() }
        let page = try #require(model.presentation)
        model.showHistory(page)
        try await readTestProgress { model.history.hasReadPage }
        await client.respond(.connectionsOverview, .offline)
        model.refresh()
        try await readTestProgress { model.detailState == .offline }
        #expect(!model.accepts(page))
        #expect(model.history.entries.isEmpty)
        await client.respond(.connectionsOverview, .body(fixture.overview()))
        model.refresh()
        try await readTestProgress { model.history.hasReadPage }
        #expect(model.accepts(page))
        model.closeHistory()
        await client.respond(.connectionsOverview, .body(fixture.overview([fixture.row(account: "other")])))
        model.refresh()
        try await readTestProgress { model.selectedConnection?.account == "other" }
        #expect(!model.accepts(page))
    }

    @Test func closingStopsReadsAndForegroundReloadsTheCurrentSource() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await fixture.open(client)
        model.close()
        let count = await client.calls.filter { $0.method == FedOperation.connectionsOverview.rawValue }.count
        model.refresh()
        model.setForeground(false)
        model.setForeground(true)
        #expect(await client.calls.filter { $0.method == FedOperation.connectionsOverview.rawValue }.count == count)
        model.setForeground(false)
        model.open()
        model.show(fixture.key)
        #expect(model.presentation == nil)
        model.setForeground(true)
        try await readTestProgress { model.policies.value != nil }
        #expect(await client.calls.filter { $0.method == FedOperation.connectionsOverview.rawValue }.count == count + 1)
        model.close()
    }
}
