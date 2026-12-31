import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the pages of Automations make of small made-up lists and of a computer's recordings. Which row stands where is tested with the
/// shared rules, so these look at what the app tells them and at what it draws from the answer.
struct AutomationListTests {
    private static let zone = "Europe/Madrid"
    /// 09:41 in Madrid on 31 December.
    private static let now = Date(timeIntervalSince1970: 1_798_706_460)

    private static func ms(_ hours: Double) -> Int64 { Int64((now.timeIntervalSince1970 + hours * 3_600) * 1_000) }

    private static func flow(_ id: String, _ kind: String? = "watch", state: String = FlowState.enabled, by: String? = nil, code: String? = nil,
                             failed: Bool = false, at: Int64? = nil, params: [String: JSONValue]? = nil, update: FlowPendingUpdate? = nil,
                             persona: FlowPersona? = nil, waitingOn: String? = nil, declined: String? = nil) -> FlowSummary {
        FlowSummary(flowId: id, title: id, purpose: "A long purpose.", owner: "maple", state: state,
                    disabled: by.map { FlowDisable(by: $0, code: code) }, lastRun: failed ? FlowLastRun(atMs: ms(-1), outcome: "failed") : nil,
                    persona: persona, params: params, updatePending: update,
                    when: at.map { _ in FlowTrigger(schedule: nil, events: nil, repeats: false) }, waitingOn: waitingOn,
                    installDeclineReason: declined, kind: kind.map { FlowKind(id: $0, title: $0.capitalized, summary: "Watches.") },
                    summary: "Short.", nextRunAtMs: at)
    }

    private static func located(_ flow: FlowSummary, on computer: String = "Studio", held: Bool = false) -> LocatedFlow {
        LocatedFlow(flow: flow, computerID: computer, computerName: computer, held: held ? .init(canGoOn: true, label: nil, reason: nil) : nil)
    }

    @MainActor private static func maker(_ rows: [LocatedFlow], templates: [FlowTemplate] = [], zone: String = zone, now: Date = now) -> AutomationRowMaker {
        let lookup = FlowLookup(catalog: FlowCatalogIndex(computers: [("Studio", "Studio", templates)]),
                                dates: FlowDateText(now: now, zoneID: zone), agentName: { $0.capitalized })
        return AutomationRowMaker(rows, lookup: lookup, now: now, zoneID: zone, showsComputer: false)
    }

    /// The cards of the main page, each row as its title and number.
    @MainActor private static func titles(_ maker: AutomationRowMaker) -> [[String]] {
        maker.main(removed: false, links: false).cards.map { $0.rows.map { [$0.title, $0.trailing].compactMap(\.self).joined(separator: " ") } }
    }

    @MainActor @Test func whoNeedsThePersonStandsFirstAndWhoWasPausedDoesNot() {
        let off = FlowPersona(id: "p", package: "p", off: true)
        let rows = [
            Self.flow("stopped", nil, state: "disabled", by: "auto"), Self.flow("moved", nil, state: "disabled", by: "move", code: "not_ready"),
            Self.flow("not installed", nil, state: "pending_approval", declined: "keys_ended"),
            Self.flow("failed", nil, failed: true), Self.flow("decision", nil, state: "needs_reconcile"),
            Self.flow("update", nil, update: .init(version: 2, cardID: "card", code: nil)),
            Self.flow("update key", nil, update: .init(version: 2, cardID: nil, code: nil, waitingOn: "keys")),
            Self.flow("approval", nil, state: "pending_approval"), Self.flow("key", nil, state: "pending_approval", waitingOn: "keys"),
            // None of these: a person or a Fonso turned them off, or they simply run.
            Self.flow("paused", nil, state: "disabled", by: "operator", failed: true), Self.flow("by its Fonso", nil, state: "disabled", by: "owner"),
            Self.flow("switched off", nil, state: "disabled", by: "core", persona: off),
            Self.flow("said no", nil, state: "pending_approval", by: "move", code: "declined"), Self.flow("fine", nil),
        ].map { Self.located($0) }
            // The card of the review above the list speaks for this one.
            + [Self.located(Self.flow("held", nil, state: "disabled", by: "core"), held: true)]
        let maker = Self.maker(rows), cards = maker.main(removed: false, links: false).cards
        #expect(Self.titles(maker) == [
            ["approval", "key", "update", "update key", "decision", "failed", "moved", "not installed", "stopped"],
            ["decision", "failed", "fine", "update", "update key"], ["Paused 4"],
        ])
        #expect(cards.first?.rows.map(\.tone) == [.waits, .waits, .waits, .waits, .failed, .failed, .failed, .failed, .failed])
        #expect(cards.first?.rows.allSatisfy { $0.isMarked && $0.small != nil } == true)
    }

    /// Over two computers, one of which is too old to say the kind.
    @MainActor @Test func oneRowStandsForEachKindAndItsPageHasThemAll() throws {
        var rows = (0..<5).map { Self.located(Self.flow("w\($0)", failed: $0 < 3)) } + [Self.located(Self.flow("only one", "backup"))]
        rows += [Self.located(.init(flowId: "old", template: "watch"), on: "Attic"), Self.located(Self.flow("asleep", state: "disabled", by: "operator"))]
        rows.append(Self.located(Self.flow("odd", state: "a_state_of_a_later_version")))
        let maker = Self.maker(rows), main = maker.main(removed: false, links: false)
        #expect(Self.titles(maker) == [["Watch"], ["Watch 6", "odd", "only one"], ["Paused 1"]])
        #expect(main.cards.first?.rows.first?.small == "3 of 6 failed")
        #expect(main.cards[1].rows.first?.small == "Watches.")
        let kind = try #require(maker.kind("watch"))
        #expect(kind.title == "Watch" && kind.about == "A long purpose.")
        #expect(kind.cards.map { $0.rows.map(\.title) } == [["w0", "w1", "w2", "odd", "old", "w3", "w4"], ["asleep"]])
        #expect(kind.first.map(\.title) == ["w0", "w1", "w2"])
        #expect(maker.kind("gone") == nil)
        #expect(AutomationFacts.kindID(.init(flowId: "old", persona: .init(id: "p", package: "acme--tidy"))) == "acme--tidy")
        // A copy that a persona keeps, from a computer that doesn't name its kind yet.
        let kept = FlowSummary(flowId: "acme--flow-board-tidy_6a8ccf582f173466", managedBy: .init(kind: "persona"))
        #expect(AutomationFacts.kindID(kept) == "acme--flow-board-tidy")
        #expect(AutomationFacts.kindID(.init(flowId: "my_6a8ccf582f173466")) == nil)
    }

    @MainActor @Test func remindersSayWhenInThePersonsZone() throws {
        // 09:41 on the 31st in Madrid is 21:41 on the 31st in Auckland, so what is due in five hours is due tomorrow there.
        let rows = [("late", -20.0), ("soon", 5), ("tomorrow", 20), ("later", 90)].map { Self.located(Self.flow($0.0, "remind", at: Self.ms($0.1))) }
        func days(_ zone: String) throws -> [[String]] { try #require(Self.maker(rows, zone: zone).kind("remind")).cards.map { $0.rows.map(\.title) } }
        #expect(try days("Europe/Madrid") == [["late", "soon"], ["tomorrow"], ["later"]])
        #expect(try days("Pacific/Auckland") == [["late"], ["soon", "tomorrow"], ["later"]])
        let row = try #require(Self.maker(rows).main(removed: false, links: false).cards.first?.rows.first)
        #expect(row.small == "Next: today at 14:41" && row.trailing == "4")
        #expect(try #require(Self.maker(rows).kind("remind")).cards.first?.rows.last?.trailing == "14:41")
    }

    @MainActor @Test func theSearchFindsInWhatTheRowDoesNotShowAndShowsIt() {
        let maker = Self.maker([
            Self.located(Self.flow("Ring the café", params: ["note": .string("Ask for Rosa")])),
            Self.located(Self.flow("Café menu", state: "disabled", by: "operator")),
        ])
        func found(_ typed: String) -> [String] {
            maker.foundCards(typed).flatMap(\.rows).map { [$0.title, $0.small, $0.trailing].compactMap(\.self).joined(separator: "|") }
        }
        #expect(found("CAFE") == ["Café menu|Watch|Paused", "Ring the café|Watch"])
        #expect(found("rosa") == ["Ring the café|Ask for Rosa"])
        #expect(found("nothing").isEmpty)
    }

    // MARK: The recordings

    private static func recorded(_ name: String) throws -> Data {
        try Data(contentsOf: TestFolders.fixtures.appendingPathComponent("flows-phone-v1-kind-summary-pretag/\(name)"))
    }

    @MainActor @Test func theRecordedListReadsAndArrangesItself() throws {
        #expect(FlowSamples.sha256(try Self.recorded("SHA256SUMS")) == "9ae5ea6c3419f307b9440c9dcdb79b95cfd416c2db5378b6f3301841c16bbe2a")
        for line in String(decoding: try Self.recorded("SHA256SUMS"), as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ").map(String.init)
            #expect(FlowSamples.sha256(try Self.recorded(parts[1])) == parts[0], "\(parts[1])")
        }
        let overview = try JSONDecoder().decode(FlowOverview.self, from: Self.recorded("overview.json"))
        let templates = try JSONDecoder().decode(FlowTemplates.self, from: Self.recorded("templates.json")).templates
        #expect(overview.unreadable == 0 && overview.flows.count == 7)
        #expect(templates.map(\.summary) == ["Send a reminder at a chosen time.", "A test flow.", "A test flow."])
        let old = try FlowDetails(reply: Self.recorded("details-old-reminder.json")).flow
        #expect(old.kind?.id == "cortexkit--flow-remind-at" && old.template == "remind-at" && old.nextRunAtMs == 1_777_595_400_000)
        let maker = Self.maker(overview.flows.map { Self.located($0) }, templates: templates, now: Date(timeIntervalSince1970: 1_777_593_600))
        #expect(Self.titles(maker).map(\.count) == [4])
        let reminders = try #require(maker.main(removed: false, links: false).cards.first?.rows.first)
        #expect(reminders.title == "Timed reminder" && reminders.trailing == "4" && reminders.small?.hasPrefix("Next: today at ") == true)
        #expect(maker.kind("cortexkit--flow-remind-at")?.cards.isEmpty == false)
    }

    @Test func anotherFormOfTheNewWordsNeverHidesARow() throws {
        let row = Data(#"{"flow_id":"f","state":"enabled","kind":"watch","summary":["x"],"next_run_at_ms":"soon"}"#.utf8)
        let flow = try JSONDecoder().decode(FlowSummary.self, from: row)
        #expect(flow.kind == nil && flow.summary == nil && flow.nextRunAtMs == nil)
        let template = Data(#"{"name":"t","version":1,"copies":0,"params":[],"made_by":{},"summary":7}"#.utf8)
        #expect(try JSONDecoder().decode(FlowTemplate.self, from: template).summary == nil)
    }
}
