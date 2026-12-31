import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The recorded answers of Automations with their causes. `README.md` beside them says what each file holds.
private enum FlowCauseSamples {
    static let folder = SignedSample.fixtures.appendingPathComponent("flows-causes-v1")
    static let now = Date(timeIntervalSince1970: 1_777_593_900)
    static let noFlow = "Automations couldn’t find this automation."
    static let unreadable = "Automations couldn’t read the requested information."

    static func answer(_ name: String, in file: String = "phone-extra") throws -> Any {
        let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("\(file).json"))) as? [String: Any])
        return try #require(all[name], "\(name)")
    }

    static func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    private static func flows(_ list: Any) throws -> [FlowSummary] {
        try JSONDecoder().decode(FlowOverview.self, from: data(list)).flows
    }

    /// Every row of these recorded lists, with its causes and as an older Automations sends it.
    static func rows() throws -> [(now: FlowSummary, before: FlowSummary)] {
        var lists: [Any] = []
        for (name, file) in [("overview-states", "phone-extra"), ("overview-moved.json", "phone-moved"), ("overview.json", "phone"),
                             ("overview-persona-off.json", "phone")] {
            lists.append(try answer(name, in: file))
        }
        for name in ["overview-first-waiting.json", "overview-first-ended.json", "overview-first-deadline.json"] {
            let exchange = try #require(try answer(name, in: "catalog-keys") as? [String: Any])
            lists.append(try #require((exchange["response"] as? [String: Any])?["result"]))
        }
        var rows: [(now: FlowSummary, before: FlowSummary)] = []
        for list in lists {
            let now = try flows(list), before = try flows(CausesBesideTestsHelpers.withoutCauses(list))
            #expect(now.map(\.flowId) == before.map(\.flowId))
            for (row, older) in zip(now, before) { rows.append((now: row, before: older)) }
        }
        return rows
    }

    static func row(_ id: String) throws -> FlowSummary {
        let found = try rows().first { $0.now.flowId == id }
        return try #require(found?.now, "\(id)")
    }

    static func details(_ name: String, in file: String = "phone-extra", change: (inout [String: Any]) -> Void = { _ in }) throws -> FlowDetails {
        var object = try #require(try answer(name, in: file) as? [String: Any])
        change(&object)
        return try FlowDetails(reply: data(object))
    }

    static func refusal(_ name: String, in file: String = "phone-extra", method: FedOperation = .flowEnable,
                        change: (inout [String: Any]) -> Void = { _ in }) throws -> any Error {
        var body = try #require(try answer(name, in: file) as? [String: Any])
        change(&body)
        do { _ = try FedManagementClient.decodeReply(body: data(body), method: method.rawValue) } catch { return error }
        throw ManagementCallError(message: "\(name) decoded as a reply")
    }

    static func withoutCauses(_ body: inout [String: Any]) {
        body = CausesBesideTestsHelpers.withoutCauses(body) as? [String: Any] ?? [:]
    }
}

@MainActor
struct FlowTroubleTests {
    private let now = FlowCauseSamples.now

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private func texts(_ boxes: [MenuBox]) -> [String] {
        boxes.flatMap { views(UILabel.self, in: $0.make()) }.compactMap { $0.attributedText?.string ?? $0.text }
    }

    private var lookup: FlowLookup {
        FlowLookup(catalog: FlowCatalogIndex(), dates: FlowDateText(now: now, zoneID: "UTC"), agentName: { _ in "Cedar" })
    }

    private func maker(_ flow: FlowSummary) -> (AutomationRowMaker, LocatedFlow) {
        let located = LocatedFlow(flow: flow, computerID: "studio", computerName: "studio")
        return (AutomationRowMaker([located], lookup: lookup, now: now, zoneID: "UTC", showsComputer: false), located)
    }

    /// The row of a list, whichever one the automation stands in.
    private func row(_ flow: FlowSummary) throws -> AutomationRow {
        let (maker, located) = maker(flow)
        guard flow.state != FlowState.removed else { return maker.removed(located, lookup: lookup) }
        // One that needs the person and is on stands twice, first with the reason.
        return try #require((maker.main(removed: false, links: false).cards + maker.pausedCards).flatMap(\.rows).first { $0.target == nil || $0.target == .automation(located.id) })
    }

    private func need(_ flow: FlowSummary) -> AutomationFacts.Need? {
        AutomationFacts(LocatedFlow(flow: flow, computerID: "studio", computerName: "studio"), lookup: lookup).need
    }

    private func sheetTexts(_ flow: FlowSummary, openPlace: ((TroublePlace) -> Void)? = nil) -> [String] {
        let sheet = FlowSheet(flow: flow, audience: "Cedar", computerName: "studio", agentName: { _ in "Cedar" },
                              loadDetails: { FlowDetails(flow: flow) }, uninstall: nil, clock: MenuPageClock(now: { FlowCauseSamples.now }))
        sheet.openPlace = openPlace
        return texts(sheet.render(width: 361, category: .large))
    }

    // MARK: What the app decides

    /// Undoing a restore ends what may have happened already. Its row in the history says so, and offers nothing.
    @Test(arguments: [("phone-undo-reminder", "may already have been sent"), ("phone-undo-automation", "may already have run")])
    func whatAnUndoEndedSaysWhy(_ file: String, _ said: String) throws {
        func answer(_ name: String, change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
            let recorded = SignedSample.fixtures.appendingPathComponent("flows-causes-undo-v1-pretag/\(file).json")
            let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: recorded)) as? [String: [String: Any]])
            var object = try #require(all[name])
            change(&object)
            return try FlowCauseSamples.data(object)
        }
        let listed = try #require(try JSONDecoder().decode(FlowOverview.self, from: answer("overview")).flows.first)
        // A cause that a later version adds shows the computer's own words.
        let later = try FlowDetails(reply: answer("details") { $0["causes"] = [["code": "a_code_of_a_later_version", "group": "other"]] })
        for ended in [listed, try FlowDetails(reply: answer("details")).flow, later.flow] {
            #expect(try #require(ended.endedBecause(on: "studio")).contains(said))
            #expect(ended.trouble(on: "studio") == nil)
        }
        // Somebody has removed this one, and the row stays as it was.
        let removed = try FlowDetails(reply: answer("details") { $0["over_reason"] = nil }).flow
        #expect(removed.endedBecause(on: "studio") == nil)
    }

    @Test func aCauseNeverChangesWhatTheAppDoesWithAFlow() throws {
        let rows = try FlowCauseSamples.rows()
        #expect(rows.count { $0.now.causes != nil || $0.now.disabled?.causes != nil } > 20)
        for (now, before) in rows {
            #expect(CausesBesideTestsHelpers.unsaid(now) == before, "\(now.flowId)")
            let all = Set(FlowAction.allCases)
            #expect(FlowPresentation.offered(now, served: all) == FlowPresentation.offered(before, served: all))
            #expect(FlowPresentation.attentionRank(now) == FlowPresentation.attentionRank(before))
            #expect(FlowPresentation.tone(now) == FlowPresentation.tone(before) && FlowPresentation.isOff(now) == FlowPresentation.isOff(before))
            #expect(FlowPresentation.stateLabel(now) == FlowPresentation.stateLabel(before))
            func facts(_ flow: FlowSummary) -> AutomationFacts {
                AutomationFacts(LocatedFlow(flow: flow, computerID: "studio", computerName: "studio"), lookup: lookup)
            }
            #expect(facts(now) == facts(before))
        }
    }

    /// A phone's own pause or resume makes a new state, and the reason was about the one before.
    @Test func aReasonGoesWithTheStateThatItWasAbout() throws {
        for (id, action, state) in [("rate", FlowAction.resume, FlowState.enabled), ("reconcile", .pause, FlowState.disabled)] {
            let flow = try FlowCauseSamples.row(id), key = FlowActionLedger.Key(computerID: "studio", flowID: id)
            #expect(flow.trouble(on: "studio") != nil)
            var ledger = FlowActionLedger()
            _ = ledger.begin(action, key)
            ledger.end(.answered(state: state), key)
            #expect(ledger.corrected(flow, computerID: "studio").trouble(on: "studio") == nil, "\(id)")
        }
    }

    // MARK: A row of the list

    @Test func onlyTheRowOfAFlowThatFailedOrWasStoppedSaysItsReason() throws {
        for (now, before) in try FlowCauseSamples.rows() {
            let said = try row(now), older = try row(before)
            if let need = need(now), !need.onlyWaits, let reason = now.trouble(on: "studio") {
                #expect(said.small?.hasSuffix(CauseText().string(reason.short)) == true && said.tone == .failed, "\(now.flowId)")
            } else if now.state != FlowState.removed {
                #expect(said == older, "\(now.flowId)")
            }
        }
        #expect(try row(FlowCauseSamples.row("grant")).small == "This automation lost a permission it needs.")
        // The person said no after the move, so it asks for nothing any more. Its page says why it's off.
        #expect(try need(FlowCauseSamples.row("flow-phone-moved-declined")) == nil)
        for id in ["flow-phone-moved-card", "failed", "cancelled", "reconcile"] {
            #expect(try row(FlowCauseSamples.row(id)).small?.contains("automation needs your approval") != true, "\(id)")
            #expect(try !FlowPresentation.isOff(FlowCauseSamples.row(id)), "\(id)")
        }
    }

    @Test func aRowTellsVoiceOverTheLanguageOfTheReason() throws {
        let card = AutomationCard(rows: [try row(FlowCauseSamples.row("grant"))])
        let boxes = AutomationRowLayout(layout: FlowBrowserLayout(width: 361, category: .large), avatar: { _ in nil }, open: { _ in }).boxes([card])
        let spoken = try #require(boxes.flatMap { views(UIButton.self, in: $0.make()) }.first?.accessibilityAttributedLabel)
        let reason = (spoken.string as NSString).range(of: "This automation lost a permission it needs.")
        try #require(reason.location != NSNotFound)
        #expect(spoken.attribute(.accessibilitySpeechLanguage, at: 0, effectiveRange: nil) == nil)
        #expect(spoken.attribute(.accessibilitySpeechLanguage, at: reason.location, effectiveRange: nil) as? String == "en")
    }

    @Test func causesThatAreNoListReadAsNone() throws {
        let list = try #require(try FlowCauseSamples.answer("overview-states") as? [String: Any])
        var row = try #require((list["flows"] as? [[String: Any]])?.first { $0["flow_id"] as? String == "grant" })
        var off = try #require(row["disabled"] as? [String: Any])
        func flow() throws -> FlowSummary {
            row["disabled"] = off
            return try JSONDecoder().decode(FlowSummary.self, from: FlowCauseSamples.data(row))
        }
        off["causes"] = nil
        let (without, page) = try (self.row(flow()), sheetTexts(flow()))
        for unreadable in ["no list", [String](), ["code": "permission_lost"], NSNull()] as [Any] {
            off["causes"] = unreadable
            #expect(try self.row(flow()) == without && sheetTexts(flow()) == page)
        }
    }

    // MARK: The page of one flow

    @Test func thePageSaysWhyAFlowIsPausedAndWhatToDo() throws {
        let flow = try FlowCauseSamples.row("grant")
        let now = sheetTexts(flow, openPlace: { _ in }), before = sheetTexts(CausesBesideTestsHelpers.unsaid(flow))
        #expect(now.contains { $0.hasPrefix("Paused") } && before.contains { $0.hasPrefix("Paused") })
        #expect(Set(now).subtracting(before) == ["This automation lost a permission it needs.",
            "Check its permissions. If it stays paused after you restore them, choose Resume.", "Open Permissions"])
        #expect(Set(before).subtracting(now).isEmpty)
        #expect(!sheetTexts(flow).contains("Open Permissions"), "a page that can't open the place has no button")
    }

    @Test func aReasonTakesThePlaceOfTheEnglishOfAutomationsAfterAMove() throws {
        let flow = try FlowCauseSamples.row("flow-phone-moved-declined"), english = try #require(flow.disabled?.reason)
        let now = sheetTexts(flow), before = sheetTexts(CausesBesideTestsHelpers.unsaid(flow))
        #expect(before.contains(english) && !now.contains(english))
        #expect(now.contains("You declined the request to run this automation."))
        #expect(now.contains { $0.hasPrefix("Not running") } && before.contains { $0.hasPrefix("Not running") })
    }

    @Test func aFlowThatWaitsForAnApprovalLeadsToTheApprovals() throws {
        let page = try sheetTexts(FlowCauseSamples.row("flow-phone-moved-card"), openPlace: { _ in })
        #expect(page.contains { $0.hasPrefix("Waiting for approval") } && page.contains("This automation needs your approval.") && page.contains("Open approvals"))
    }

    @Test func aCodeThatTheWordsDoNotKnowStandsOnThePageWithItsDetails() throws {
        var flow = try FlowCauseSamples.row("grant")
        flow.disabled?.causes = TroubleSamples.causes(TroubleSamples.unknown)
        let trouble = try #require(flow.trouble(on: "studio")), sentence = CauseText().string(trouble.first.says)
        #expect(trouble.unknownCode == "plan_on_hold")
        #expect(trouble.details.contains("basal") && trouble.details.contains("Message: grant_lost") && trouble.details.contains("Computer: studio"))
        let page = sheetTexts(flow)
        #expect(page.contains(sentence) && page.contains("plan_on_hold") && page.contains("Copy details"))
        #expect(try row(flow).small == CauseText().string(trouble.short))
    }

    // MARK: Runs

    @Test func aRunSaysWhatItsOutcomeMeans() throws {
        let says: [(String, String)] = [
            ("details-failed", "The run failed. Some steps may have finished."),
            ("details-cancelled", "The run was cancelled. Some steps may have finished."),
            ("details-mismatch", "This run can’t continue because the program that runs it has changed."),
            ("details-reconcile", "Automations can’t tell whether a step of this automation finished."),
        ]
        for (name, sentence) in says {
            let run = try #require(FlowCauseSamples.details(name).runs.first)
            #expect(run.trouble(on: "studio").map { CauseText().string($0.first.says) } == sentence, "\(name)")
        }
    }

    /// Only the automation's own script knows what its error says. Everything else in that line is Automations' own, once even JSON.
    @Test func onlyTheErrorOfAScriptStaysBesideAReason() throws {
        let script = try #require(FlowCauseSamples.details("details.json", in: "phone").runs.first)
        #expect(script.errorKind == "script" && script.errorLine(hasReason: true) == "Synthetic failure second line")
        let unsure = try #require(FlowCauseSamples.details("details-reconcile").runs.first)
        #expect(unsure.errorLine(hasReason: true) == nil)
        #expect(unsure.errorLine(hasReason: false)?.hasPrefix("{\"positions\"") == true)
    }

    // MARK: Refusals

    @Test(arguments: [
        ("refusal-resume-persona-off.json", "phone", "The persona that provides this automation is off."),
        ("refusal-resume-agent-retired.json", "phone", "This automation needs a Fonso that has been retired."),
        ("refusal-enable-flow-removed.json", "phone", "This automation has been removed."),
        ("refusal-uninstall-managed-by-core.json", "phone", "You can’t remove this automation from the list of automations."),
        ("refusal-uninstall-not-found.json", "phone", FlowCauseSamples.noFlow),
        ("archived", "phone-extra", "The Fonso that owns this automation is archived."),
        ("moved", "phone-extra", "The Fonso has moved to another computer."),
        ("moving", "phone-extra", "The Fonso is moving to another computer."),
        ("non-object-detail", "phone-extra", "Automations couldn’t confirm whether the change took effect."),
    ])
    func aRefusalSaysItsReasonAndItsCodeStillDecides(_ name: String, _ file: String, _ sentence: String) throws {
        let refused = try FlowCauseSamples.refusal(name, in: file)
        let older = try FlowCauseSamples.refusal(name, in: file, change: FlowCauseSamples.withoutCauses)
        guard case let .refused(code, causes) = FlowCallFailure(refused), case let .refused(before, none) = FlowCallFailure(older) else {
            Issue.record("\(name) isn't a refusal")
            return
        }
        #expect(code == before && causes != nil && none == nil)
        let key = FlowActionLedger.Key(computerID: "studio", flowID: "f")
        func notice(_ error: any Error) -> FlowActionLedger.Notice? {
            var ledger = FlowActionLedger()
            _ = ledger.begin(.resume, key)
            ledger.end(.failed(FlowCallFailure(error)), key)
            #expect(ledger.underway.isEmpty)
            return ledger.notices[key]
        }
        let (now, then) = try (#require(notice(refused)), #require(notice(older)))
        let trouble = try #require(now.trouble(on: "studio"))
        #expect(CauseText().string(trouble.first.says) == sentence)
        #expect(!trouble.first.canTryAgain || code != "store_failure", "a change that may have happened must not be offered again")
        #expect(then.trouble(on: "studio") == nil && then.message(computerName: "studio") == now.message(computerName: "studio"))
        let uninstall = FlowUninstallOutcome(failure: refused)
        #expect(uninstall.trouble(on: "studio") == trouble && !uninstall.changedTheList)
        #expect(FlowUninstallOutcome(failure: older).trouble(on: "studio") == nil)
    }

    @Test func aCallThatFailedOnItsWayHasNoReason() {
        #expect(FlowCallFailure(ManagementCallError(message: "lost")) == .unknown)
        #expect(FlowActionLedger.Notice.notSent.trouble(on: "studio") == nil && FlowUninstallOutcome.busy.trouble(on: "studio") == nil)
        #expect(FlowActionLedger.Notice.refused(code: "store_error").trouble(on: "studio") == nil)
    }

    // MARK: A list that can't be read

    private func model(_ computers: [(String, FlowComputer)]) -> FlowsModel {
        FlowsModel(computers: computers.map { .init(id: $0.0, name: $0.0, client: $0.1) })
    }

    private func pageTexts(_ model: FlowsModel) -> [String] {
        texts(FlowsPage(model: model, sceneState: .foregroundInactive, clock: MenuPageClock(now: { FlowCauseSamples.now }))
            .render(width: 361, category: .large))
    }

    @Test func aListThatCannotBeReadSaysWhy() async throws {
        let computer = FlowComputer()
        await computer.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview))
        let one = model([("studio", computer)])
        await one.refresh()
        #expect(one.served["studio"]?.lastReadFailed == true && one.served["studio"]?.unavailable == false)
        let now = pageTexts(one)
        #expect(now.contains(FlowCauseSamples.unreadable) && now.contains("Try again") && !now.contains("The automations could not be read."))

        await computer.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview, change: FlowCauseSamples.withoutCauses))
        await one.refresh()
        let before = pageTexts(one)
        #expect(before.contains("The automations could not be read.") && before.contains("Try again") && !before.contains(FlowCauseSamples.unreadable))

        await computer.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview) {
            $0["error"] = ["code": "store_failure", "message": "x", "detail": ["causes": [["code": "plan_on_hold", "group": "internal"]]]]
        })
        await one.refresh()
        let unknown = pageTexts(one)
        #expect(unknown.contains("plan_on_hold") && unknown.contains("Copy details") && !unknown.contains("The automations could not be read."))
    }

    @Test func theNameLeadsWithSeveralComputersAndOneWithoutAnAnswerKeepsItsSentence() async throws {
        let (studio, attic) = (FlowComputer(), FlowComputer())
        await studio.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview))
        await attic.fail(with: ManagementCallError(message: "no route"))
        let both = model([("studio", studio), ("attic", attic)])
        await both.refresh()
        let none = pageTexts(both)
        #expect(none.contains("studio · \(FlowCauseSamples.unreadable)"))
        #expect(none.contains("attic didn't answer. Its automations aren't in this list."))

        await attic.serve(FlowComputer.overview([FlowComputer.flow("fine")]))
        await both.refresh()
        #expect(pageTexts(both).contains("studio · \(FlowCauseSamples.unreadable) Its automations aren't in this list."))
    }

    @Test func anOlderListSaysTheReasonBeforeItsTime() async throws {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("fine")]))
        let one = model([("studio", computer)])
        await one.refresh()
        await computer.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview))
        await one.refresh()
        #expect(one.lists.first?.flows.map(\.flowId) == ["fine"])
        let served = try #require(one.served["studio"]), read = Date(timeIntervalSince1970: 1)
        let day = try #require(CheckedTime.otherDay(read, now: now)), time = "\(day), \(CheckedTime.clock(read))"
        #expect(pageTexts(one).contains("\(FlowCauseSamples.unreadable) This list is from \(time)."))
        func note(_ served: FlowsModel.Served, several: Bool) -> String? {
            FlowPresentation.gap(served, computerName: "studio", showComputer: several, now: now)?.text
        }
        #expect(note(served, several: true) == "studio · \(FlowCauseSamples.unreadable) This list is from \(time).")
        var silent = served
        silent.causes = nil
        #expect(note(silent, several: false) == "studio didn't answer. Its automations are from \(time).")

        await computer.serve(FlowComputer.overview([FlowComputer.flow("fine")]))
        await one.refresh()
        #expect(one.served["studio"]?.causes == nil)
    }

    @Test func removedFlowsThatCannotBeReadSayWhy() async throws {
        let computer = FlowComputer(), listed = model([("studio", computer)])
        let browser = FlowBrowserData(model: listed, catalog: FlowCatalog(), zoneID: { nil }, agentName: { _ in nil }, personaName: { $0 },
                                      avatar: { _ in nil })
        func page() async -> [String] {
            let removed = RemovedFlowsModel(computers: listed.computers, counts: ["studio": 2])
            await removed.loadFirstPages()
            #expect(removed.sections.first?.failed == true)
            return texts(RemovedFlowsPage(model: removed, browser: browser, clock: MenuPageClock(now: { FlowCauseSamples.now }))
                .render(width: 361, category: .large))
        }
        await computer.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview))
        let now = await page()
        #expect(now.contains(FlowCauseSamples.unreadable) && now.contains("Try again") && !now.contains("The automations could not be read."))
        await computer.fail(with: try FlowCauseSamples.refusal("read-failure", method: .flowOverview, change: FlowCauseSamples.withoutCauses))
        #expect(await page().contains("The automations could not be read."))
    }

    // MARK: On the way from the computer

    /// `CauseWords` looks a value up by its name, so the names must arrive as they were sent, with their underscores.
    @Test func theNamesInTheValuesArriveAsTheyWereSent() throws {
        let cause: [String: Any] = ["code": "module_not_running", "group": "wait", "values": ["retry_after_ms": 9_007_199_254_740_991 as Int64]]
        let refused = try FlowCauseSamples.refusal("read-failure", method: .flowOverview) {
            $0["error"] = ["code": "store_failure", "message": "x", "detail": ["causes": [cause]]]
        }
        let told = try #require(Trouble.Causes(refusal: refused))
        #expect(String(decoding: told.object, as: UTF8.self).contains(#""retry_after_ms":9007199254740991"#))

        var frame = try #require(try FlowCauseSamples.answer("snapshot", in: "watch") as? [String: Any])
        var body = try #require(frame["body"] as? [String: Any]), rows = try #require(body["flows"] as? [[String: Any]])
        rows[0]["causes"] = [cause]
        body["flows"] = rows
        frame["body"] = body
        let notice = FedManagementWatch.normalised(try FlowCauseSamples.data(frame), verbatim: FedManagementClient.verbatimReplyOperations
            .contains(FedOperation.flowOverviewWatch.rawValue))
        var state = FlowWatchState()
        guard case let .show(list, _) = try state.receive(notice) else { return #expect(Bool(false), "the notice didn't become a list") }
        let kept = try #require(list.flows.first?.causes)
        #expect(String(decoding: kept.object, as: UTF8.self).contains(#""retry_after_ms":9007199254740991"#))
    }
}

/// Draws where a reason stands on the pages of Automations. A run with `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
@MainActor @Suite(.serialized)
struct FlowTroubleRenderTests {
    enum State: String, CaseIterable {
        case rows, paused, unknownCode = "unknown-code", runs, refusedResume = "refused-resume",
             neededApproval = "needed-approval", unread, oldList = "old-list", removed
    }

    private static let clock = MenuPageClock(now: { FlowCauseSamples.now })

    private static func model(_ computer: FlowComputer) -> FlowsModel {
        FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)])
    }

    private static func listed(_ ids: [String]) throws -> Data {
        let list = try #require(try FlowCauseSamples.answer("overview-states") as? [String: Any])
        let rows = try #require(list["flows"] as? [[String: Any]])
        return FlowComputer.overview(rows.filter { ids.contains($0["flow_id"] as? String ?? "") })
    }

    private static func sheet(_ flow: FlowSummary, details: FlowDetails? = nil) -> FlowSheet {
        let shown = details ?? FlowDetails(flow: flow)
        let sheet = FlowSheet(flow: flow, audience: "Cedar", computerName: "studio", agentName: { _ in "Cedar" }, showsClose: true,
                              loadDetails: { shown }, uninstall: { .busy }, clock: clock)
        sheet.openPlace = { _ in }
        return sheet
    }

    private static func controller(_ state: State) async throws -> UIViewController {
        let computer = FlowComputer(), model = Self.model(computer)
        func page() -> UIViewController { FlowsPage(model: model, sceneState: .foregroundInactive, clock: clock) }
        let failure = try FlowCauseSamples.refusal("read-failure", method: .flowOverview)
        switch state {
        case .rows:
            await computer.serve(try listed(["grant", "rate", "settings-invalid"]))
            await model.refresh()
            return page()
        case .paused: return sheet(try FlowCauseSamples.row("grant"))
        case .unknownCode:
            var flow = try FlowCauseSamples.row("grant")
            flow.disabled?.causes = TroubleSamples.causes(TroubleSamples.unknown)
            return sheet(flow)
        case .runs:
            let details = try FlowCauseSamples.details("details.json", in: "phone")
            return sheet(details.flow, details: details)
        case .refusedResume:
            await computer.serve(try listed(["grant"]))
            await model.refresh()
            await computer.answer(.flowEnable, with: .failure(try FlowCauseSamples.refusal("refusal-resume-persona-off.json", in: "phone")))
            await model.change(.resume, flowID: "grant", computerID: "studio")
            let opened = sheet(try #require(model.lists.first?.flows.first))
            opened.controls = model.controls(flowID: "grant", computerID: "studio")
            #expect(opened.controls?.notice != nil)
            return opened
        case .neededApproval:
            await computer.serve(try listed(["grant"]))
            await model.refresh()
            return try await neededApproval(model, computer)
        case .unread:
            await computer.fail(with: failure)
            await model.refresh()
            return page()
        case .oldList:
            await computer.serve(try listed(["success"]))
            await model.refresh()
            await computer.fail(with: failure)
            await model.refresh()
            return page()
        case .removed:
            await computer.fail(with: failure)
            let removed = RemovedFlowsModel(computers: model.computers, counts: ["studio": 2])
            await removed.loadFirstPages()
            let browser = FlowBrowserData(model: model, catalog: FlowCatalog(), zoneID: { nil }, agentName: { _ in nil }, personaName: { $0 },
                                          avatar: { _ in nil })
            return RemovedFlowsPage(model: removed, browser: browser, clock: clock)
        }
    }

    /// Automations has answered a tap on Resume with the request that the person has to approve first.
    private static func neededApproval(_ model: FlowsModel, _ computer: FlowComputer) async throws -> FlowSheet {
        await computer.answer(.flowEnable, with: .failure(try FlowPauseSampleTests.waiting()))
        await model.change(.resume, flowID: "grant", computerID: "studio")
        let opened = sheet(try #require(model.lists.first?.flows.first))
        opened.controls = model.controls(flowID: "grant", computerID: "studio")
        return opened
    }

    @Test func theButtonOpensTheVeryRequest() async throws {
        let computer = FlowComputer(), model = Self.model(computer)
        await computer.serve(try Self.listed(["grant"]))
        await model.refresh()
        let sheet = try await Self.neededApproval(model, computer)
        var opened: [TroublePlace] = []
        sheet.openPlace = { opened.append($0) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 1_200))
        window.rootViewController = sheet
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let button = try #require(WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "Open approvals" } as? UIButton)
        #expect(!UIKitComparison.visibleTexts(in: window).contains { $0.contains("gone through") })
        button.sendActions(for: .touchUpInside)
        #expect(opened == [.approval(computerKey: "studio", id: "el_7")])
    }

    /// Each is the whole or a part of what one label shows.
    private static let sentences: [State: [String]] = [
        .rows: ["This automation lost a permission it needs.", "Automations paused this automation because it repeatedly reached its limit.",
                "The settings of this automation don’t work on the new computer."],
        .paused: ["This automation lost a permission it needs.", "Check its permissions.", "Open Permissions"],
        .unknownCode: ["plan_on_hold", "Copy details"],
        .runs: ["The run failed. Some steps may have finished.", "Synthetic failure second line"],
        .refusedResume: ["The persona that provides this automation is off.", "Turn the persona back on."],
        .neededApproval: ["This automation needs your approval.", "Review the approval request.", "Open approvals"],
        .unread: ["Automations couldn’t read the requested information.", "Try again in a moment."],
        .oldList: ["Automations couldn’t read the requested information. This list is from "],
        .removed: ["Automations couldn’t read the requested information.", "Try again in a moment."],
    ]

    @Test(arguments: State.allCases, [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyReasonIsDrawnInFull(_ state: State, category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("flow-trouble")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
            // Tall enough for the end of the page, because rows outside the window aren't made.
            window.frame = CGRect(x: 0, y: 0, width: 402, height: category == .large ? 1_200 : 3_600)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(Self.controller(state), in: window)
            if state == .runs {
                func link() -> UIButton? {
                    WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "All runs" } as? UIButton
                }
                try await readTestProgress("the runs were not read") { link() != nil }
                link()?.sendActions(for: .touchUpInside)
            }
            let wanted = try #require(Self.sentences[state])
            func missing() -> [String] {
                window.layoutIfNeeded()
                let drawn = UIKitComparison.visibleTexts(in: window)
                return wanted.filter { sentence in !drawn.contains { $0.contains(sentence) } }
            }
            _ = await WatchTestSupport.eventually { missing().isEmpty }
            #expect(missing().isEmpty, "\(missing()) missing in \(UIKitComparison.visibleTexts(in: window))")
            let cut = UIKitComparison.truncations(in: window)
            // A row has one line for its reason, and the page behind it has all of it. The largest letters wrap in the list, too.
            #expect(cut.isEmpty || state == .rows && category == .large, "\(state.rawValue): \(cut.map(\.text))")
            if let folder {
                let name = "\(state.rawValue)-\(style == .dark ? "dark" : "light")-\(category == .large ? "normal" : "largest")"
                // A window much taller than the screen can't always be drawn, and the words don't depend on the picture.
                if let picture = try? UIKitComparison.capture(window) {
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(picture.png, named: name)
                }
            }
        }
    }
}
