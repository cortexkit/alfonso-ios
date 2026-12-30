import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The rules behind the home shell's agent page: what the header says about an
/// agent, what counts as needing the reader, which lanes come first and start
/// open, and the short counts on folded lanes and delegated work.
///
/// The page is read in a glance while the dock is scrubbed, so the two
/// properties that matter most are that nothing here invents a value the fleet
/// does not carry, and that an empty needs-you block takes no space.
@MainActor
@Suite("Agent page presentation")
struct AgentPagePresentationTests {
    @Test func clockLabelsReuseFormattersWithoutChangingTheirOutput() {
        let cache = AgentPagePresentation.ClockFormatters()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for locale in [Locale(identifier: "en_US"), Locale(identifier: "fr_FR")] {
            for (age, template) in [(0, "jmm"), (2, "EEEjmm"), (20, "dMMM")] {
                let date = calendar.date(byAdding: .day, value: -age, to: now)!
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                let expected = formatter.string(from: date)
                for _ in 0..<150 {
                    #expect(AgentPagePresentation.clockText(Int64(date.timeIntervalSince1970 * 1_000),
                        now: now, calendar: calendar, locale: locale, formatters: cache) == expected)
                }
            }
        }
        #expect(cache.count == 6)
        calendar.timeZone = TimeZone(secondsFromGMT: 3_600)!
        _ = AgentPagePresentation.clockText(nowMs, now: now, calendar: calendar,
                                           locale: Locale(identifier: "en_US"), formatters: cache)
        #expect(cache.count == 7)
    }

    @Test func waitingRequestsAreIndexedOnceForEveryAgent() throws {
        let rows = try (0..<40).map { try fleetRow(agentID: "agent-\($0)") }
        let asks = try (0..<150).map { try ask(id: "ask-\($0)", session: "ses_a") }
        var visits = 0
        let groups = AgentPagePresentation.needsYouGroups(rows: rows, asks: asks, consents: [],
                                                          didVisitRequest: { visits += 1 })
        for row in rows {
            #expect(groups.first { $0.agentID == row.agentId }?.items == AgentPagePresentation.needsYou(
                agentID: row.agentId, session: row.residence?.session, asks: asks, consents: [],
                fleetAgentIDs: Set(rows.map(\.agentId))))
        }
        #expect(visits == 150)
        #expect(AgentPagePresentation.unplaced(rows: rows, asks: asks, consents: []).asks.isEmpty)
    }


    /// 2026-06-10 14:30:00 UTC, a Wednesday.
    private let now = Date(timeIntervalSince1970: 1_781_101_800)
    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1_000) }

    // MARK: Header state line

    @Test func anAgentCoreHasNoRowForReadsAsLocationUnknown() throws {
        let row = try fleetRow(residence: .absent)
        #expect(row.state == .unknown)
        #expect(stateLine(row) == "Location unknown")
        #expect(tone(row) == .away)
    }

    @Test func anAgentCoreReportsWithoutAResidenceReadsAsNotRunning() throws {
        let row = try fleetRow(residence: .stopped, latestActivityMs: nowMs - 60_000)
        #expect(row.state == .notRunning)
        #expect(stateLine(row) == "Not running")
        #expect(tone(row) == .away)
    }

    /// A module that the person hasn't allowed yet, or has refused, keeps the chat from starting. Nothing is starting then.
    @Test(arguments: [("waiting_for_permission", "Waits for a permission"), ("not_allowed", "Waits for a permission"),
                      ("computer_away", "Starting its chat")])
    func aChatThatWaitsForAPermissionSaysSo(_ code: String, line: String) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "agentId": "ada", "status": ["state": "waiting", "code": code, "text": "Ada waits for your yes.", "card_id": "el_1"],
        ])
        #expect(stateLine(try JSONDecoder().decode(AgentFleetRow.self, from: data)) == line)
    }

    @Test(arguments: [
        (AgentComputerMove(computer: "Test VM", waits: false), "Moving to Test VM"),
        (AgentComputerMove(computer: "Test VM", waits: true), "Waiting for Test VM"),
        (AgentComputerMove(computer: nil, waits: false), "Moving to another computer"),
        (AgentComputerMove(computer: nil, waits: true), "Waiting for the other computer"),
    ])
    func anOpenMoveToAnotherComputerIsTheState(_ move: AgentComputerMove, _ expected: String) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "agentId": "ada", "activity": "busy", "residence": ["state": "active", "harness": "opencode", "session": "chat"],
        ])
        var row = try JSONDecoder().decode(AgentFleetRow.self, from: data)
        #expect(stateLine(row) == "Working")
        row.computerMove = move
        #expect(stateLine(row) == expected && tone(row) == .quiet)
        // A move read before the app closed can be over by its next start.
        #expect(try JSONDecoder().decode(AgentFleetRow.self, from: JSONEncoder().encode(row)).computerMove == nil)
    }

    /// A turn at its account's usage limit is still under way for the computer, but nobody works on it.
    @Test func aPausedTurnSaysWhenItIsTriedAgainInPlaceOfWorking() throws {
        func row(_ paused: Any, activity: String = "busy") throws -> AgentFleetRow {
            try JSONDecoder().decode(AgentFleetRow.self, from: JSONSerialization.data(withJSONObject: [
                "agentId": "ada", "activity": activity, "paused": paused, "last_turn_failed": ["at_ms": 1_700_000_000_000, "code": "x"],
                "residence": ["state": "active", "harness": "opencode", "session": "chat"],
            ]))
        }
        let later = now.addingTimeInterval(120), words = SentenceValues(now: now)
        for activity in ["busy", "unknown"] {
            let paused = try row(["reason": "account_limit", "since_ms": nowMs, "next_ms": nowMs + 120_000], activity: activity)
            #expect(stateLine(paused) == "Paused, next try \(words.moment(later))" && tone(paused) == .quiet)
            // It's still so after the app has read its own copy.
            #expect(stateLine(try JSONDecoder().decode(AgentFleetRow.self, from: JSONEncoder().encode(paused))) == stateLine(paused))
        }
        #expect(stateLine(try row(["reason": "later_reason", "next_ms": nowMs + 120_000])) == "Paused")
        #expect(stateLine(try row(["reason": "account_limit", "next_ms": nowMs - 1])) == "Paused")
        #expect(stateLine(try row(NSNull())) == "Working")
    }

    @Test(arguments: ["waiting", "failed"])
    func chatStartComesAfterComputerReachButBeforeOrdinaryAgentState(_ state: String) throws {
        let expected = state == "failed" ? "Chat didn't start" : "Starting its chat"
        let expectedTone: AgentPagePresentation.StateLine.Tone = state == "failed" ? .fault : .quiet
        for residence in [NSNull(), ["state": "active", "harness": "opencode", "session": "older-chat"]] as [Any] {
            let data = try JSONSerialization.data(withJSONObject: [
                "agentId": "ada", "activity": "busy", "residence": residence,
                "status": ["state": state, "text": "The chat's start status."],
            ])
            let row = try JSONDecoder().decode(AgentFleetRow.self, from: data)
            #expect(stateLine(row) == expected)
            #expect(tone(row) == expectedTone)
            let silent = AgentPagePresentation.stateLine(for: row, now: now, reach: .silent(lastAnswered: nil))
            #expect(silent.text == "Not answering")
            #expect(silent.tone == .away)
            let unconfirmed = AgentPagePresentation.stateLine(for: row, now: now, reach: .unconfirmed)
            #expect(unconfirmed.text == UnconfirmedAppWords.state)
        }
    }

    @Test func aFailedReplyShowsOnlyWhereNothingNewerDoes() throws {
        func row(_ members: [String: Any]) throws -> AgentFleetRow {
            let all = ["agentId": "ada", "activity": "idle", "last_turn_failed": ["at_ms": 1_700_000_000_000, "code": "model_error"],
                       "residence": ["state": "active", "harness": "opencode", "session": "chat"]].merging(members) { $1 }
            return try JSONDecoder().decode(AgentFleetRow.self, from: JSONSerialization.data(withJSONObject: all))
        }
        let failed = try row([:])
        #expect(stateLine(failed) == "Stopped by an error" && tone(failed) == .fault)
        #expect(try JSONDecoder().decode(AgentFleetRow.self, from: JSONEncoder().encode(failed)) == failed)
        #expect(try stateLine(row(["activity": "unknown"])) == "Stopped by an error")
        #expect(try stateLine(row(["activity": "busy"])) == "Working")
        #expect(try stateLine(row(["residence": NSNull()])) == "Not running")
        #expect(try stateLine(row(["status": ["state": "failed", "text": "Its chat needs a module."]])) == "Chat didn't start")
        #expect(try stateLine(row(["last_turn_failed": ["at": "unreadable"]])) == "Idle")
        #expect(AgentPagePresentation.stateLine(for: failed, now: now, reach: .silent(lastAnswered: nil)).text == "Not answering")
    }

    /// A row whose `activity` is "busy" reads "Working", even when the
    /// board's status says the agent is blocked: `activity` reports what the
    /// agent is doing now, the board only what it last posted.
    @Test func aBusyAgentReadsWorking() throws {
        let row = try fleetRow(statusState: "blocked", activity: "busy", activityAtMs: nowMs - 4 * 60_000)
        #expect(stateLine(row) == "Working")
        #expect(tone(row) == .working)
    }

    /// An idle agent says how long ago its last turn ended.
    @Test func anIdleAgentSaysWhenItWasLastActive() throws {
        let row = try fleetRow(activity: "idle", activityAtMs: nowMs - 28 * 60_000)
        #expect(stateLine(row) == "Idle · active 28m ago")
        #expect(tone(row) == .quiet)
    }

    @Test func aLegacySleepingResidenceReadsAsIdle() throws {
        let row = try fleetRow(residenceState: "sleeping", activity: "idle", activityAtMs: nowMs - 3 * 3_600_000)
        #expect(stateLine(row) == "Idle · active 3h ago")
        #expect(stateLine(try fleetRow(residenceState: "sleeping")) == "Idle")
    }

    @Test(arguments: ["person-hold", "restart-hold", "restart-clear", "person-clear", "three-layers-active"])
    func fleetDNDRepliesKeepTheRunningAgentIdle(_ sample: String) throws {
        let url = TestFolders.fixtures
            .appendingPathComponent("agent-dnd-v1/fleet-\(sample).json")
        let bytes = try Data(contentsOf: url)
        // The older three-layers-active sample contains only the reply body, not the transport envelope.
        let residence = sample == "three-layers-active" ? bytes
            : try FedManagementClient.decodeReply(body: bytes, method: FedOperation.fleetStatus.rawValue)
        let identity = Data(#"{"incarnation":"id","generation":1,"token":"id:1","unchanged":false,"agents":[{"agentId":"agent_*","displayName":"Alfonso","tag":"alfonso","labels":[],"role":"assistant"}]}"#.utf8)
        var cache = AgentFleetJoinCache()
        let snapshot = try cache.update(identity: .success(identity), residence: .success(residence))

        #expect(snapshot.staleSources.isEmpty)
        #expect(snapshot.rows.map(\.agentId) == ["agent_*"])
        let row = try #require(snapshot.rows.first)
        #expect(row.state == .running)
        #expect(row.residence?.session == "ses_caller")
        #expect(stateLine(row) == "Idle")
    }

    /// An idle agent whose prefrontal doesn't say when its turn ended shows no time.
    @Test func anIdleAgentWithNoEndTimeShowsNoTime() throws {
        let row = try fleetRow(activity: "idle")
        #expect(stateLine(row) == "Idle")
    }

    /// When prefrontal can't say what the head is doing, the board's status words
    /// stand in, with no time: the row's other time is when the agent last
    /// asked or posted a status, not when it last worked.
    @Test func withoutActivityTheBoardStandsInWithNoTime() throws {
        for activity in [nil, "unknown", "a word added later"] as [String?] {
            let working = try fleetRow(statusState: "working", latestActivityMs: nowMs - 12 * 60_000, activity: activity)
            #expect(stateLine(working) == "Working")
            #expect(tone(working) == .working)
            let blocked = try fleetRow(statusState: "blocked", latestActivityMs: nowMs - 30_000, activity: activity)
            #expect(stateLine(blocked) == "Blocked")
            #expect(tone(blocked) == .quiet)
            let idle = try fleetRow(latestActivityMs: nowMs - 28 * 60_000, activity: activity)
            #expect(stateLine(idle) == "Idle")
        }
    }

    /// With two or more computers paired, the details page names the
    /// computer running the agent after its project, or alone when the agent
    /// has no project; with one computer it shows the project only.
    @Test func thePlaceListsTheProjectThenTheComputer() {
        typealias Item = AgentPagePresentation.PlaceItem
        let project = Item(label: "Project", symbol: "folder", value: "alfonso-ios")
        let computer = Item(label: "Computer", symbol: "desktopcomputer", value: "Test VM")
        #expect(AgentPagePresentation.placeItems(project: "alfonso-ios", computer: "Test VM")
            == [project, computer])
        #expect(AgentPagePresentation.placeItems(project: nil, computer: "Test VM") == [computer])
        #expect(AgentPagePresentation.placeItems(project: "alfonso-ios", computer: nil) == [project])
        #expect(AgentPagePresentation.placeItems(project: nil, computer: nil).isEmpty)
    }

    @Test func theDetailsPageShowsThePlaceWithThePagesComputer() async throws {
        let source = try await AgentDetailsTestPage.source(client: DetailsUITestComputer(), computer: "Studio")
        let page = AgentDetailsPageController(source: source)
        let window = try await AgentDetailsTestPage.show(page)
        defer { window.isHidden = true }
        let places = AgentDetailsTestPage.labels(in: page.view).compactMap(\.accessibilityLabel)
        #expect(places.contains("Computer: Studio"), "the details page doesn't show the computer running the agent")
        #expect(places.contains("Project: Release"))
    }

    /// The header's words hide while the creature's travelling copy is drawn,
    /// and come back when it lands: the page's creature reports both, and the
    /// words' opacity follows. They hide at once, with no fade-out, because
    /// the sliding page carries them under the creature from its first frame;
    /// only their return fades.
    @Test func theDetailsHeaderHidesItsWordsWhileTheCreatureTravels() async throws {
        let source = try await AgentDetailsTestPage.source(client: DetailsUITestComputer(), computer: "Studio")
        let page = AgentDetailsPageController(source: source)
        let window = try await AgentDetailsTestPage.show(page)
        defer { window.isHidden = true }
        let creature = try #require(CreatureAnchor.find(.details, in: page.view))
        let project = try #require(AgentDetailsTestPage.labels(in: page.view).first { $0.accessibilityLabel == "Project: Release" })
        #expect(project.alpha == 1)
        creature.setConcealed(true)
        #expect(project.alpha == 0 && project.layer.animationKeys()?.isEmpty != false)
        creature.setConcealed(false)
        #expect(project.alpha == 1)
    }

    @Test func projectFallsBackToTheRootsLastComponent() throws {
        let named = try fleetRow(project: ["id": "prj_1", "name": "alfonso-ios"])
        #expect(AgentPagePresentation.projectName(for: named) == "alfonso-ios")
        let unnamed = try fleetRow(project: ["id": "prj_2", "canonicalRoot": "/Users/me/src/prefrontal"])
        #expect(AgentPagePresentation.projectName(for: unnamed) == "prefrontal")
        let none = try fleetRow()
        #expect(AgentPagePresentation.projectName(for: none) == nil)
    }

    // MARK: Needs you

    /// When nothing waits on the reader the block is absent, not an empty
    /// list a view could still draw a heading over. Asks from another session
    /// and settled consent cards do not count.
    @Test func needsYouTakesNoSpaceWhenNothingWaits() throws {
        let items = AgentPagePresentation.needsYou(
            agentID: "agt_a", session: "ses_a",
            asks: [try ask(id: "ask_other", session: "ses_b")],
            consents: [try consent(id: "eli_done", agent: "agt_a", state: "answered")])
        #expect(items == nil)
    }

    @Test func needsYouIsAbsentForAnAgentWithNoSessionAndNoCards() throws {
        let items = AgentPagePresentation.needsYou(
            agentID: "agt_a", session: nil,
            asks: [try ask(id: "ask_any", session: "ses_a")], consents: [])
        #expect(items == nil)
    }

    @Test func needsYouListsBlockingItemsFirstThenTheLongestWaiting() throws {
        let items = try #require(AgentPagePresentation.needsYou(
            agentID: "agt_a", session: "ses_a",
            asks: [
                try ask(id: "ask_new", session: "ses_a", askedAt: 3_000),
                try ask(id: "ask_old", session: "ses_a", askedAt: 1_000,
                        options: ["Ship", "Hold"], reversibility: 0.2),
                try ask(id: "ask_blocking", session: "ses_a", askedAt: 5_000, blocking: true),
            ],
            consents: [
                try consent(id: "eli_mid", agent: "agt_a", createdAtMs: 2_000, materialDamage: true),
                try consent(id: "eli_elsewhere", agent: "agt_b"),
            ]))

        #expect(items.map(\.id) == [
            "ask:ask_blocking", "ask:ask_old", "consent:" + ElicitationRecord.key("eli_mid", computer: 0), "ask:ask_new",
        ])
        #expect(items[0].isBlocking)
        #expect(!items[1].isBlocking)
        #expect(items[1].options == ["Ship", "Hold"])
        #expect(items[1].isHardToUndo)
        #expect(items[2].question == "Allow the deploy?")
        #expect(items[2].options == ["Allow once", "Decline"])
        #expect(items[2].isHardToUndo)
        #expect(!items[3].isHardToUndo)
    }

    /// Asks and cards that no agent's page can show are listed for the
    /// menu's Needs you row, by the same rules the pages use to place them: an
    /// ask from a session no listed agent runs, and a pending card naming no
    /// listed agent, or no agent at all. A card for a stopped agent stays on
    /// that agent's page.
    @Test func whatNoAgentPageShowsIsListedForTheMenu() throws {
        let rows = [try fleetRow(), try fleetRow(agentID: "agt_stopped", residence: .stopped)]
        let leftOver = AgentPagePresentation.unplaced(
            rows: rows,
            asks: [
                try ask(id: "ask_placed", session: "ses_a"),
                try ask(id: "ask_elsewhere", session: "ses_gone"),
            ],
            consents: [
                try consent(id: "eli_placed", agent: "agt_a"),
                try consent(id: "eli_stopped", agent: "agt_stopped"),
                try consent(id: "eli_unknown", agent: "agt_gone"),
                try consent(id: "eli_none", agent: nil),
                try consent(id: "eli_settled", agent: nil, state: "answered"),
            ])
        #expect(leftOver.asks.map(\.requestID) == ["ask_elsewhere"])
        #expect(leftOver.consents.map(\.elicitationID) == ["eli_unknown", "eli_none"])
    }

    @Test func aConsentCardWithABlockDeadlineIsBlocking() throws {
        let items = try #require(AgentPagePresentation.needsYou(
            agentID: "agt_a", session: nil, asks: [],
            consents: [try consent(id: "eli_wait", agent: "agt_a", blockUntilMs: 9_000)]))
        #expect(items.map(\.source) == [.consent(cardKey: ElicitationRecord.key("eli_wait", computer: 0))])
        #expect(items[0].isBlocking)
    }

    // MARK: Lanes

    @Test func lanesWaitingOnTheReaderThenOverdueThenMostRecent() {
        let entries: [BoardLaneEntry] = [
            .lane(lane("ln_recent", updated: 9_000, items: [item(state: "active")])),
            .lane(lane("ln_overdue", updated: 2_000, items: [
                item(state: "active", etaMs: nowMs - 3_600_000),
            ])),
            .lane(lane("ln_user", updated: 1_000, items: [
                item(state: "blocked", wait: userWait),
            ])),
            .lane(lane("ln_older", updated: 5_000, items: [item(state: "pending")])),
        ]

        let order = AgentPagePresentation.orderedLanes(entries, now: now).map(\.id)

        #expect(order == ["ln_user", "ln_overdue", "ln_recent", "ln_older"])
    }

    @Test func lanesWaitingOnTheReaderOrOverdueOpenByDefault() {
        let waiting = lane("ln_user", items: [item(state: "blocked", wait: userWait)])
        let overdue = lane("ln_late", items: [item(state: "active", etaMs: nowMs - 60_000)])
        let quiet = lane("ln_quiet", items: [
            item(state: "active", etaMs: nowMs + 3_600_000),
            item(state: "blocked", wait: BoardLaneWait(on: "ci", sinceMs: nowMs)),
        ])
        // A finished item's deadline no longer matters.
        let finished = lane("ln_done", items: [item(state: "done", etaMs: nowMs - 60_000)])

        // A wait on the user whose ask has finished no longer needs their attention.
        var answeredWait = userWait
        answeredWait.refState = "terminal"
        let answered = lane("ln_answered", items: [item(state: "blocked", wait: answeredWait)])

        #expect(AgentPagePresentation.opensByDefault(waiting, now: now))
        #expect(AgentPagePresentation.opensByDefault(overdue, now: now))
        #expect(!AgentPagePresentation.opensByDefault(quiet, now: now))
        #expect(!AgentPagePresentation.opensByDefault(finished, now: now))
        #expect(!AgentPagePresentation.opensByDefault(answered, now: now))
    }

    @Test func foldedSummaryCountsOpenAndOverdueItems() {
        let busy = lane("ln_busy", items: [
            item(state: "active", etaMs: nowMs - 60_000),
            item(state: "pending"),
            item(state: "blocked", wait: userWait),
            item(state: "done"),
        ])
        #expect(AgentPagePresentation.foldedSummary(busy, now: now) == "3 open · 1 overdue")

        let calm = lane("ln_calm", items: [item(state: "active"), item(state: "pending")])
        #expect(AgentPagePresentation.foldedSummary(calm, now: now) == "2 open")

        let finished = lane("ln_finished", items: [item(state: "done")])
        #expect(AgentPagePresentation.foldedSummary(finished, now: now) == "All done")

        let empty = lane("ln_empty", items: [])
        #expect(AgentPagePresentation.foldedSummary(empty, now: now) == "No items")
    }

    /// A state this build cannot name may still be unfinished work.
    @Test func anUnknownItemStateCountsAsOpen() {
        let lane = lane("ln_future", items: [item(state: "reviewing")])
        #expect(AgentPagePresentation.foldedSummary(lane, now: now) == "1 open")
    }

    // MARK: Beads and the line under each item

    /// A wait on the reader outranks lateness, lateness outranks the plain
    /// state, and an unknown state is never drawn as done.
    @Test func eachItemGetsTheBeadThatSaysWhatMattersMost() {
        func bead(_ item: BoardLaneItem) -> AgentPagePresentation.Bead {
            AgentPagePresentation.bead(for: item, now: now)
        }
        #expect(bead(item(state: "done", etaMs: nowMs - 60_000)) == .done)
        #expect(bead(item(state: "blocked", wait: userWait, etaMs: nowMs - 60_000)) == .waitingOnYou)
        // Once the ask it waits on has finished, the item no longer waits on
        // the user and takes the bead of its plain state.
        var answered = userWait
        answered.refState = "terminal"
        #expect(bead(item(state: "blocked", wait: answered)) == .waitingElsewhere)
        #expect(bead(item(state: "active", etaMs: nowMs - 60_000)) == .overdue)
        #expect(bead(item(state: "active", etaMs: nowMs + 60 * 60_000)) == .active)
        #expect(bead(item(state: "blocked", wait: BoardLaneWait(on: "ci", sinceMs: nowMs))) == .waitingElsewhere)
        #expect(bead(item(state: "pending")) == .pending)
        #expect(bead(item(state: "reviewing")) == .unknown)
    }

    /// A folded lane's beads come in the open thread's order, finished first,
    /// so an item that waits sits last in both, not first in one and last in
    /// the other.
    @Test func aFoldedLanesBeadsFollowTheOpenThreadsOrder() {
        let elsewhere = BoardLaneWait(on: "agent_ale", sinceMs: nowMs)
        let lane = lane("ln_push", items: [
            item(state: "blocked", wait: elsewhere),
            item(state: "done"), item(state: "done"), item(state: "done"), item(state: "done"),
        ])
        #expect(AgentPagePresentation.beadRow(for: lane, now: now, maximum: 12)
                == .init(beads: [.done, .done, .done, .done, .waitingElsewhere]))
    }

    /// Past the maximum, finished beads give up their room before open ones
    /// and are counted before the row. Only open items beyond the maximum
    /// itself are counted, after the row.
    @Test func aLongLaneDropsFinishedBeadsBeforeOpenOnes() {
        let elsewhere = BoardLaneWait(on: "agent_ale", sinceMs: nowMs)
        let mostlyDone = lane("ln_long",
            items: Array(repeating: item(state: "done"), count: 11)
                + [item(state: "blocked", wait: elsewhere), item(state: "done")])
        #expect(AgentPagePresentation.beadRow(for: mostlyDone, now: now, maximum: 12)
                == .init(hiddenBefore: 1,
                         beads: Array(repeating: .done, count: 11) + [.waitingElsewhere]))

        // More open items than the row holds: no finished bead, and the open
        // ones past the maximum are counted after the row.
        let mostlyOpen = lane("ln_open",
            items: Array(repeating: item(state: "pending"), count: 14)
                + [item(state: "done"), item(state: "done")])
        #expect(AgentPagePresentation.beadRow(for: mostlyOpen, now: now, maximum: 12)
                == .init(hiddenBefore: 2, beads: Array(repeating: .pending, count: 12), hiddenAfter: 2))
    }

    /// The folded row is prepared from `beadRow`, not rebuilt from items in
    /// wire order. The control shows that the scan can tell them apart.
    @Test func theFoldedRowIsDrawnFromTheSharedOrder() throws {
        func drawsFromBeadRow(_ source: String) -> Bool {
            source.contains("AgentPagePresentation.beadRow(for: lane")
                && !source.contains("lane.items.map { AgentPagePresentation.bead(for:")
        }
        #expect(!drawsFromBeadRow("let beads = lane.items.map { AgentPagePresentation.bead(for: $0, now: now) }"),
                "the check passes the board-order mapping")
        let root = TestFolders.repository
        #expect(drawsFromBeadRow(try String(
            contentsOf: root.appendingPathComponent("Alfonso/Home/AgentBoardRows.swift"), encoding: .utf8)))
    }

    /// One line under an open item: what it waits on, else its deadline, else
    /// its age. A raw agent id never reaches the reader.
    @Test func eachOpenItemCarriesOneMetaLine() {
        func meta(_ item: BoardLaneItem) -> AgentPagePresentation.ItemMeta {
            AgentPagePresentation.meta(for: item, now: now) { id in id == "agent_ale" ? "ALE" : nil }
        }
        let onAsk = BoardLaneWait(on: BoardLanePresentation.waitOnUser, ref: "ask:ask_1",
                                  sinceMs: nowMs - 24 * 60_000)
        #expect(meta(item(state: "blocked", wait: onAsk)) == .yourAnswer(askID: "ask_1", waited: "24m"))
        // A wait whose subject has finished says so, with the time since it
        // finished when the board gives that time, instead of still asking
        // for the user's answer.
        var answered = BoardLaneWait(on: BoardLanePresentation.waitOnUser, ref: "ask:ask_2",
                                     refState: "terminal", sinceMs: nowMs - 60_000)
        #expect(meta(item(state: "blocked", wait: answered))
            == .waitEnded(label: "No longer waiting on you", ago: nil))
        answered.refTerminalAtMs = nowMs - 2 * 3_600_000
        #expect(meta(item(state: "blocked", wait: answered))
            == .waitEnded(label: "No longer waiting on you", ago: "2h"))
        var agentDone = BoardLaneWait(on: "agent_ale", sinceMs: nowMs - 86_400_000, agentId: "agent_ale")
        agentDone.refState = "terminal"
        #expect(meta(item(state: "blocked", wait: agentDone)) == .waitEnded(label: "ALE's part is done", ago: nil))
        agentDone.refEnd = "removed"
        #expect(meta(item(state: "blocked", wait: agentDone)) == .waitEnded(label: "ALE's part was removed", ago: nil))
        var strangerDone = BoardLaneWait(on: "agent_xyz", sinceMs: nowMs, agentId: "agent_xyz")
        strangerDone.rotten = true
        #expect(meta(item(state: "blocked", wait: strangerDone))
            == .waitEnded(label: "Another Fonso's part is done", ago: nil))
        var ciDone = BoardLaneWait(on: "ci", sinceMs: nowMs)
        ciDone.refState = "terminal"
        #expect(meta(item(state: "blocked", wait: ciDone)) == .waitEnded(label: "CI finished", ago: nil))
        let onAgent = BoardLaneWait(on: "agent_ale", sinceMs: nowMs - 4 * 86_400_000, agentId: "agent_ale")
        #expect(meta(item(state: "blocked", wait: onAgent))
            == .waitingOn(label: "ALE", agentID: "agent_ale", waited: "4d"))
        let onStranger = BoardLaneWait(on: "agent_xyz", sinceMs: nowMs, agentId: "agent_xyz")
        #expect(meta(item(state: "blocked", wait: onStranger))
            == .waitingOn(label: "another Fonso", agentID: "agent_xyz", waited: "now"))
        #expect(meta(item(state: "blocked", wait: BoardLaneWait(on: "ag_root_leaf", sinceMs: nowMs)))
            == .waitingOn(label: "another Fonso", agentID: nil, waited: "now"))
        #expect(meta(item(state: "active", etaMs: nowMs - 40 * 60_000)) == .eta("overdue 40m", overdue: true))
        #expect(meta(BoardLaneItem(id: "i", text: "t", state: "pending", changedAtMs: nowMs - 3 * 3_600_000))
            == .updated("3h ago"))
        #expect(meta(item(state: "done")) == .none)
    }

    /// A question the person parked waits for them no longer, so its lane
    /// isn't lifted, opened or marked for it.
    @Test func aParkedQuestionNoLongerAsksForAnAnswer() {
        let parked = item(state: "blocked", wait: BoardLaneWait(
            on: BoardLanePresentation.waitOnUser, ref: "ask:ask_1", sinceMs: nowMs - 60_000))
        let mark = AskParkMark(atMs: nowMs - 5 * 86_400_000, note: nil)
        #expect(AgentPagePresentation.meta(for: parked, now: now, parked: ["ask_1": mark])
            == .parked(askID: "ask_1", text: "Parked for later · 5d"))
        #expect(AgentPagePresentation.bead(for: parked, now: now, parked: ["ask_1"]) == .waitingElsewhere)
        let quiet = BoardLaneBlock(id: "parked", title: "Parked", status: "", updatedAtMs: nowMs - 10, items: [parked])
        let newer = BoardLaneBlock(id: "newer", title: "Newer", status: "", updatedAtMs: nowMs,
                                   items: [item(state: "active")])
        #expect(!AgentPagePresentation.opensByDefault(quiet, now: now, parked: ["ask_1"]))
        #expect(AgentPagePresentation.orderedLanes([.lane(quiet), .lane(newer)], now: now, parked: ["ask_1"]).map(\.id)
            == ["newer", "parked"])
        #expect(AgentPagePresentation.orderedLanes([.lane(quiet), .lane(newer)], now: now).map(\.id) == ["parked", "newer"])
    }

    // MARK: Work

    @Test func workSummaryCountsUnfinishedAttachmentsOnce() {
        let lanes = [
            lane("ln_a", items: [], attached: [
                BoardLaneAttachment(id: "w1", kind: "work", status: "running"),
                BoardLaneAttachment(id: "c1", kind: "consult", status: "fanout", terminal: false),
                BoardLaneAttachment(id: "w0", kind: "work", status: "done", terminal: true),
            ]),
            lane("ln_b", items: [], attached: [
                BoardLaneAttachment(id: "w2", kind: "work", status: "running"),
                BoardLaneAttachment(id: "w3", kind: "work", status: "running"),
                // The same workload attached to a second lane.
                BoardLaneAttachment(id: "w1", kind: "work", status: "running"),
            ]),
        ]
        #expect(AgentPagePresentation.workSummary(lanes) == "3 workers running · 1 consult")
    }

    @Test func workSummarySaysPlainlyWhenNothingRuns() {
        let lanes = [lane("ln_a", items: [], attached: [
            BoardLaneAttachment(id: "w0", kind: "work", status: "done", terminal: true),
        ])]
        #expect(AgentPagePresentation.workSummary(lanes) == "No delegated work running")
        #expect(AgentPagePresentation.workSummary([]) == "No delegated work running")
    }

    // MARK: Status

    /// The board module writes its own counters (blocks of kind `health`) onto
    /// the status lane beside the agent's status posts. The status line is the
    /// agent's newest status post, so a newer counter block must neither
    /// replace that sentence nor blank it. Both blocks go through the
    /// production decoder, which reads a counter block as one this build has
    /// no shape for.
    @Test func theBoardModulesCountersNeverBecomeTheStatusLine() throws {
        func block(_ id: String, kind: String, props: String) throws -> BoardBlock {
            let json = #"{"blockId":"\#(id)","rev":1,"lane":"status","kind":"\#(kind)","#
                + #""digest":{"title":"Board update"},"props":\#(props)}"#
            return try JSONDecoder().decode(BoardBlock.self, from: Data(json.utf8))
        }
        let status = try block("b_status", kind: "status", props: #"{"text":"Reviewing the release"}"#)
        let counters = try block("b_health", kind: "health", props: #"{"enforced":3}"#)
        let board = BoardStatePresentation(
            state: BoardState(roomId: "rm_a", sessionId: "ses_a", vocabulary: "v3", servedSeq: 2,
                              lanes: ["status"], blocks: [status, counters]),
            statusWaitsByBlockID: [:])
        #expect(AgentPagePresentation.statusText(row: try fleetRow(), board: board) == "Reviewing the release")
    }

    // MARK: Helpers

    private func stateLine(_ row: AgentFleetRow) -> String {
        AgentPagePresentation.stateLine(for: row, now: now).text
    }

    private func tone(_ row: AgentFleetRow) -> AgentPagePresentation.StateLine.Tone {
        AgentPagePresentation.stateLine(for: row, now: now).tone
    }

    private enum Residence {
        case running, stopped, absent
    }

    /// Through the production decoder, so the difference between a missing
    /// residence (unknown) and a null one (stopped) is the wire's own.
    private func fleetRow(
        agentID: String = "agt_a",
        residence: Residence = .running,
        residenceState: String = "active",
        statusState: String? = nil,
        latestActivityMs: Int64? = nil,
        activity: String? = nil,
        activityAtMs: Int64? = nil,
        project: [String: String]? = nil
    ) throws -> AgentFleetRow {
        var json: [String: Any] = ["agentId": agentID, "displayName": "Alfonso"]
        switch residence {
        case .running:
            json["residence"] = ["harness": "opencode", "state": residenceState, "session": "ses_a"]
        case .stopped:
            json["residence"] = NSNull()
        case .absent:
            break
        }
        if let statusState { json["board"] = ["statusState": statusState] }
        if let latestActivityMs { json["latestActivityMs"] = latestActivityMs }
        if let activity { json["activity"] = activity }
        if let activityAtMs { json["activityAtMs"] = activityAtMs }
        if let project { json["project"] = project }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(AgentFleetRow.self, from: data)
    }

    private func ask(
        id: String, session: String, askedAt: Int64 = 1_000,
        options: [String] = [], reversibility: Double? = nil, blocking: Bool? = nil
    ) throws -> AskRequest {
        var json: [String: Any] = [
            "requestID": id,
            "askerSessionID": session,
            "question": "Question \(id)?",
            "askedAt": askedAt,
        ]
        if !options.isEmpty { json["options"] = options.map { ["label": $0] } }
        if let reversibility { json["reversibility"] = reversibility }
        if let blocking { json["blocking"] = blocking }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    /// A consent card for `agent`, or for no agent when nil, as a module on
    /// the computer may raise one.
    private func consent(
        id: String, agent: String?, state: String = "pending",
        createdAtMs: Int64? = nil, blockUntilMs: Int64? = nil, materialDamage: Bool? = nil
    ) throws -> ElicitationRecord {
        var subject: [String: Any] = ["label": "Alfonso"]
        if let agent {
            subject["agentId"] = agent
            subject["headAgentId"] = agent
        }
        var json: [String: Any] = [
            "elicitationId": id,
            "prompt": "Allow the deploy?",
            "subject": subject,
            "state": state,
            "kind": "consent",
            "options": [
                ["id": "allow_once", "label": "Allow once", "effect": "grant"],
                ["id": "decline", "label": "Decline", "effect": "decline"],
            ],
        ]
        if let createdAtMs { json["createdAtMs"] = createdAtMs }
        if let blockUntilMs { json["blockUntilMs"] = blockUntilMs }
        if let materialDamage { json["materialDamage"] = materialDamage }
        return try ElicitationRecord(wire: json)
    }

    private var userWait: BoardLaneWait {
        BoardLaneWait(on: BoardLanePresentation.waitOnUser, sinceMs: nowMs - 60_000)
    }

    private func lane(
        _ id: String, updated: Int64 = 1_000, items: [BoardLaneItem],
        attached: [BoardLaneAttachment]? = nil
    ) -> BoardLaneBlock {
        BoardLaneBlock(
            id: id, title: id, status: "status", updatedAtMs: updated,
            items: items, attached: attached)
    }

    private func item(
        state: String, wait: BoardLaneWait? = nil, etaMs: Int64? = nil
    ) -> BoardLaneItem {
        BoardLaneItem(id: UUID().uuidString, text: "item", state: state, wait: wait, etaMs: etaMs)
    }
}
