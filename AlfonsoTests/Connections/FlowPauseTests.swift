import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the next Automations sends about pausing and resuming, read through
/// the client's own reply handling.
struct FlowPauseSampleTests {
    private static func files(_ prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: FlowSamples.folder.path).filter { $0.hasPrefix(prefix) }.sorted()
    }

    @Test func everyListAndPageOfTheNextVersionReadsWithItsActions() throws {
        let lists = try Self.files("overview").filter { $0 != "overview-watch.json" }
        let pages = try Self.files("details")
        #expect(lists.count == 16 && pages.count == 15)
        for file in lists + pages {
            let isPage = file.hasPrefix("details")
            let body = try FlowSamples.served(file, method: isPage ? .flowDetails : .flowOverview, in: FlowSamples.folder)
            let root = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let sent = isPage ? [root] : try #require(root["flows"] as? [[String: Any]])
            let rows = isPage ? [try FlowDetails(reply: body).flow] : try JSONDecoder().decode(FlowOverview.self, from: body).flows
            #expect(!sent.isEmpty && rows.map(\.flowId) == sent.compactMap { $0["flow_id"] as? String }, "\(file) lost a row")
            for (row, raw) in zip(rows, sent) {
                let words = try #require(raw["allowed_actions"] as? [String], "\(file) has a row without its actions")
                #expect(FlowPresentation.offered(row, served: Set(FlowAction.allCases)).map(\.rawValue) == words, "\(file)")
            }
        }
    }

    @Test func theRecordedAnswersNameTheNewState() async throws {
        for (action, word, state) in [(FlowAction.pause, "pause", "disabled"), (.resume, "resume", "enabled")] {
            for file in try Self.files("\(word)-") {
                let computer = FlowComputer()
                await computer.answer(action.operation, with: .success(
                    try FlowSamples.served(file, method: action.operation, in: FlowSamples.folder)))
                let outcome = await FlowSwitchOutcome.sending(action, flowID: "flow-phone-paused", through: computer)
                #expect(outcome == .answered(state: state), "\(file)")
                let call = try #require(await computer.switchCalls.first)
                #expect(call.method == (action == .pause ? "flow.disable" : "flow.enable"))
                #expect(call.params.count == 1 && call.params["flow_id"] as? String == "flow-phone-paused",
                        "a pause or resume carries only the flow's id, never a reason")
            }
        }
        #expect(try Self.files("pause-").count == 4 && Self.files("resume-").count == 4)
    }

    @Test func anAnswerAboutAnotherFlowOrStateIsNoAnswer() async throws {
        let computer = FlowComputer()
        await computer.answer(.flowDisable, with: .success(try FlowSamples.served(
            "resume-phone.json", method: .flowDisable, in: FlowSamples.folder)))
        #expect(await FlowSwitchOutcome.sending(.pause, flowID: "flow-phone-paused", through: computer) == .failed(.unknown))
        await computer.answer(.flowDisable, with: .success(try FlowSamples.served(
            "pause-phone.json", method: .flowDisable, in: FlowSamples.folder)))
        #expect(await FlowSwitchOutcome.sending(.pause, flowID: "another", through: computer) == .failed(.unknown))
    }

    /// The answer to Resume when the automation needs the person's approval first, as Automations has described it.
    static func waiting(_ detail: String = #""card_filed":true,"elicitation_id":"el_7""#) throws -> any Error {
        let causes = #""causes":[{"code":"waiting_for_card","group":"wait"}]"#
        let body = #"{"error":{"code":"waiting_for_card","message":"The automation is still paused.","detail":{\#(causes),\#(detail)}}}"#
        do { _ = try FedManagementClient.decodeReply(body: Data(body.utf8), method: FedOperation.flowEnable.rawValue) } catch { return error }
        throw ManagementCallError(message: "a refusal decoded as a reply")
    }

    /// Without the word that it has been filed there may be no request to open.
    @Test func onlyAFiledRequestCanBeOpened() throws {
        #expect(FlowCallFailure(try Self.waiting()) == .waitsForCard(id: "el_7"))
        #expect(FlowActionLedger.Notice.waitsForCard(id: "el_7").place(on: "studio") == .approval(computerKey: "studio", id: "el_7"))
        for detail in [#""card_filed":false,"elicitation_id":"el_7""#, #""elicitation_id":"el_7""#, #""card_filed":true"#, #""card_filed":true,"elicitation_id":"""#] {
            guard case let .refused(code, causes) = FlowCallFailure(try Self.waiting(detail)) else {
                Issue.record("\(detail) names a request to open")
                continue
            }
            let notice = FlowActionLedger.Notice.refused(code: code, causes: causes)
            #expect(notice.place(on: "studio") == nil && notice.trouble(on: "studio") != nil)
        }
    }

    /// Automations' recordings of Resume after a restore, when the automation has to be approved anew.
    @Test func aResumeAfterARestoreSaysWhatTheAutomationWaitsFor() throws {
        let folder = TestFolders.fixtures.appendingPathComponent("restore-resume-v1-pretag")
        func sample(_ name: String) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name + ".json"))) as? [String: Any])
        }
        func said(_ name: String, _ member: String = "enable") throws -> String {
            let body = try JSONSerialization.data(withJSONObject: #require(sample(name)[member]))
            do { _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.flowEnable.rawValue) } catch {
                let key = FlowActionLedger.Key(computerID: "studio", flowID: "saved-report")
                var ledger = FlowActionLedger()
                let began = ledger.begin(.resume, key)
                #expect(began)
                ledger.end(.failed(FlowCallFailure(error)), key)
                let notice = try #require(ledger.notices[key])
                #expect(notice.place(on: "studio") == (name == "card-confirmed" ? .approval(computerKey: "studio", id: "example-card") : nil))
                return notice.trouble(on: "studio").map { CauseText().string($0.first.says) } ?? notice.message(computerName: "studio")
            }
            return "resumed"
        }
        #expect(try said("card-confirmed") == "This automation needs your approval.")
        #expect(try said("card-confirmed", "enable_repeat") == "This automation needs your approval.")
        #expect(try said("delivery-unconfirmed") == "This automation needs your approval.")
        #expect(try said("waiting-for-key") == "A key this automation needs hasn’t been confirmed yet.")
        #expect(try said("provider-refused") == "studio refused the request.")
        #expect(try said("temporarily-unsent") == "It's still paused. Try Resume again.")
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) where file.hasSuffix(".json") && file != "ordinary-resume.json" {
            let all = try sample(String(file.dropLast(5)))
            let row = try JSONDecoder().decode(FlowSummary.self, from: JSONSerialization.data(withJSONObject: #require(all["overview"])))
            let page = try FlowDetails(reply: JSONSerialization.data(withJSONObject: #require(all["details"]))).flow
            let served = try #require((all["overview"] as? [String: Any])?["allowed_actions"] as? [String])
            #expect(FlowPresentation.offered(row, served: Set(FlowAction.allCases)).map(\.rawValue) == served && page.state == row.state, "\(file)")
        }
    }

    /// The row's word about the approval is newer than why the automation was paused.
    @Test(arguments: [("card-confirmed", "This automation needs your approval."), ("no-request", nil as String?)])
    func thePausedRowSaysWhatBecameOfItsApproval(name: String, says: String?) throws {
        let url = TestFolders.fixtures.appendingPathComponent("restore-resume-v1-pretag/\(name).json")
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for before in [nil, "agent_retired"] {
            var row = try #require(all["overview"] as? [String: Any]), off = try #require(row["disabled"] as? [String: Any])
            if let before { off["causes"] = [["code": before, "group": "not_found"]] }
            row["disabled"] = off
            let flow = try JSONDecoder().decode(FlowSummary.self, from: JSONSerialization.data(withJSONObject: row))
            let said = flow.trouble(on: "studio").map { CauseText().string($0.first.says) }
            #expect(says == nil ? (said == nil) == (before == nil) : said == says)
        }
    }

    @Test func eachRefusalGivesItsSentence() throws {
        let vouched = " couldn't confirm this request came from your paired phone, so it refused it."
        let recorded: [(String, FedOperation, String)] = [
            ("refusal-resume-persona-off.json", .flowEnable,
             "It's switched off for all Fonsos with this persona. Switch it on there first."),
            ("refusal-resume-agent-retired.json", .flowEnable, "Its Fonso has retired, so it can't run again."),
            ("refusal-enable-flow-removed.json", .flowEnable, "It was uninstalled, so it can't be turned back on."),
            ("refusal-pause-operator-carrier-required.json", .flowDisable, "studio" + vouched),
            ("refusal-resume-operator-carrier-required.json", .flowEnable, "studio" + vouched),
        ]
        for (file, method, sentence) in recorded {
            guard case let .refused(code, _) = FlowCallFailure(try FlowSamples.refusal(file, method: method, in: FlowSamples.folder)) else {
                Issue.record("\(file) lost its code")
                continue
            }
            #expect(FlowActionLedger.Notice.refused(code: code).message(computerName: "studio") == sentence, "\(file)")
        }
        func said(_ code: String, _ name: String? = "studio") -> String {
            FlowActionLedger.Notice.refused(code: code).message(computerName: name)
        }
        #expect(said("not_found") == "studio no longer has it.")
        #expect(said("not_found", nil) == "The computer no longer has it.")
        #expect(said("not_permitted") == FlowRefusal.sentence(for: "not_permitted", computerName: "studio"))
        for code in ["store_error", "managed_by_core", "invalid_params", "brand_new"] {
            #expect(said(code) == "studio refused the request.")
        }
        #expect(said("brand_new", nil) == "The computer refused the request.")
        #expect(FlowActionLedger.Notice.notSent.message(computerName: "studio") == "Couldn't reach studio. Nothing was changed.")
        #expect(FlowActionLedger.Notice.notSent.message(computerName: nil) == "Couldn't reach the computer. Nothing was changed.")
        #expect(FlowActionLedger.Notice.unsure.message(computerName: "studio") == "Couldn't tell whether that worked. Try again.")
    }
}

/// Which buttons a row gets.
struct FlowOfferedTests {
    private let all = Set(FlowAction.allCases)

    private func row(_ actions: String?, state: String = "enabled") throws -> FlowSummary {
        let member = actions.map { #","allowed_actions":\#($0)"# } ?? ""
        return try JSONDecoder().decode(FlowSummary.self, from: Data(#"{"flow_id":"f","owner":"a","state":"\#(state)"\#(member)}"#.utf8))
    }

    @Test func theRowSaysWhatIsOffered() throws {
        #expect(FlowPresentation.offered(try row(#"["pause","uninstall"]"#), served: all) == [.pause, .uninstall])
        #expect(FlowPresentation.offered(try row(#"["resume"]"#, state: "disabled"), served: all) == [.resume])
        #expect(FlowPresentation.offered(try row("[]"), served: all) == [])
        #expect(FlowPresentation.offered(try row(#"["archive","pause",7]"#), served: all) == [.pause])
        #expect(FlowPresentation.offered(try row(#""pause""#), served: all) == [], "an unreadable list offers nothing")
    }

    @Test func withoutTheMemberOnlyUninstallIsOfferedByTheOlderRule() throws {
        #expect(FlowPresentation.offered(try row(nil), served: all) == [.uninstall])
        #expect(FlowPresentation.offered(try row(nil, state: "removed"), served: all) == [])
        let workspace = FlowSummary(flowId: "f", audience: FlowAudience(kind: "workspace", id: "w"))
        #expect(FlowPresentation.offered(workspace, served: all) == [])
    }

    @Test func aButtonNeedsItsOperationInTheCatalog() throws {
        let row = try row(#"["pause","uninstall"]"#)
        #expect(FlowPresentation.offered(row, served: [.uninstall]) == [.uninstall])
        #expect(FlowPresentation.offered(row, served: [.pause, .resume]) == [.pause])
        #expect(FlowPresentation.offered(row, served: []) == [])
    }
}

/// How answers, lost answers and lists settle a tap, without a connection.
struct FlowActionLedgerTests {
    private let key = FlowActionLedger.Key(computerID: "studio", flowID: "f")

    private func row(_ state: String) -> FlowSummary {
        FlowSummary(flowId: "f", state: state, allowedActions: [state == "disabled" ? .resume : .pause, .uninstall])
    }

    private func begin(_ action: FlowAction, _ ledger: inout FlowActionLedger) {
        let began = ledger.begin(action, key)
        #expect(began)
    }

    private func paused(_ outcome: FlowSwitchOutcome) -> FlowActionLedger {
        var ledger = FlowActionLedger()
        begin(.pause, &ledger)
        ledger.end(outcome, key)
        return ledger
    }

    @Test func anAnswerStandsUntilAListThatWasAskedForLater() {
        var ledger = FlowActionLedger()
        let before = ledger.moment
        begin(.pause, &ledger)
        #expect(ledger.corrected(row("enabled"), computerID: "studio") == row("enabled"), "nothing is paused before its computer says so")
        ledger.end(.answered(state: "disabled"), key)
        #expect(ledger.underway.isEmpty && ledger.notices.isEmpty)

        ledger.listed([row("enabled")], computerID: "studio", asked: before)
        let shown = ledger.corrected(row("enabled"), computerID: "studio")
        #expect(shown.state == "disabled" && shown.disabled == FlowDisable(by: "operator"))
        #expect(shown.allowedActions == [.resume, .uninstall])
        #expect(ledger.corrected(row("enabled"), computerID: "desk") == row("enabled"), "a flow belongs to its computer")

        ledger.listed([row("enabled")], computerID: "studio", asked: ledger.moment)
        #expect(ledger.corrected(row("enabled"), computerID: "studio") == row("enabled"), "the newer list had no say")
    }

    @Test func aLostAnswerIsDecidedByTheNextList() {
        for (state, notice) in [("disabled", nil), ("enabled", FlowActionLedger.Notice.unsure)] {
            var ledger = paused(.failed(.unknown))
            #expect(ledger.underway[key] == .pause, "the tap ended before a list could decide")
            ledger.listed([row("disabled")], computerID: "studio", asked: 0)
            #expect(ledger.underway[key] == .pause, "a list from before decided")
            ledger.listed([row(state)], computerID: "studio", asked: ledger.moment)
            #expect(ledger.underway.isEmpty && ledger.notices[key] == notice)
            #expect(ledger.corrected(row(state), computerID: "studio") == row(state))
        }
    }

    @Test func aListThatComesLaterStillTakesTheDoubtAway() {
        var ledger = paused(.failed(.unknown))
        ledger.leaveUndecided(key)
        #expect(ledger.underway.isEmpty && ledger.notices[key] == .unsure)
        ledger.listed([row("enabled")], computerID: "studio", asked: ledger.moment)
        #expect(ledger.notices[key] == .unsure)
        ledger.listed([row("disabled")], computerID: "studio", asked: ledger.moment)
        #expect(ledger.notices.isEmpty)
    }

    @Test func aRefusalAndACallThatNeverLeftEndTheTap() {
        #expect(paused(.failed(.notSent)).notices[key] == .notSent)
        var ledger = paused(.failed(.refused(code: "persona_off")))
        #expect(ledger.underway.isEmpty && ledger.notices[key] == .refused(code: "persona_off"))
        #expect(ledger.corrected(row("enabled"), computerID: "studio") == row("enabled"))
        begin(.pause, &ledger)
        #expect(ledger.notices.isEmpty, "a new tap kept the old sentence")
    }

    /// The link leads to one request. It goes with that request, also when the automation then waits for something else.
    @Test(arguments: ["runs", "waits_for_key", "declined"])
    func theLinkToTheApprovalGoesWithItsRequest(then: String) {
        func waits(_ code: String) -> FlowSummary {
            var waiting = row("disabled")
            waiting.causes = .init(object: Data(#"{"causes":[{"code":"\#(code)","group":"wait"}]}"#.utf8))
            return waiting
        }
        var ledger = FlowActionLedger()
        begin(.resume, &ledger)
        let before = ledger.moment
        ledger.end(.failed(.waitsForCard(id: "el_7")), key)
        ledger.listed([row("disabled")], computerID: "studio", asked: before)
        #expect(ledger.notices[key] != nil, "a list from before the press knows nothing about the request")
        ledger.listed([waits("waiting_for_card")], computerID: "studio", asked: ledger.moment)
        #expect(ledger.underway.isEmpty && ledger.notices[key] == .waitsForCard(id: "el_7"))
        let after = switch then {
        case "runs": row("enabled")
        case "waits_for_key": waits("waiting_for_key")
        default: waits("approval_declined")
        }
        ledger.listed([after], computerID: "studio", asked: ledger.moment)
        #expect(ledger.notices.isEmpty)
    }

    /// The computer was brought back from a backup after the list was read, so its automations wait until the person has chosen
    /// whether they go on. The newer row says that itself.
    @Test func aRefusalForAnOpenChoiceGoesOnceTheRowSaysIt() {
        var ledger = FlowActionLedger()
        begin(.resume, &ledger)
        ledger.end(.failed(.refused(code: "restore_pending")), key)
        ledger.listed([row("disabled")], computerID: "studio", asked: ledger.moment)
        #expect(ledger.notices[key] == .refused(code: "restore_pending"), "nothing else on the page would say why")
        var held = row("disabled")
        held.restore = Data("{}".utf8)
        ledger.listed([held], computerID: "studio", asked: ledger.moment)
        #expect(ledger.notices.isEmpty)
    }

    @Test func onlyOneThingIsUnderWayForAFlow() {
        var ledger = FlowActionLedger()
        begin(.pause, &ledger)
        let again = [ledger.begin(.pause, key), ledger.begin(.uninstall, key)]
        #expect(again == [false, false])
        let others = [ledger.begin(.resume, .init(computerID: "studio", flowID: "other")),
                      ledger.begin(.pause, .init(computerID: "desk", flowID: "f"))]
        #expect(others == [true, true])
    }

    /// A flow that needs reconciliation is listed so after a resume; it isn't paused any more.
    @Test func aResumedFlowMayNeedReconciliation() {
        var ledger = FlowActionLedger()
        begin(.resume, &ledger)
        ledger.end(.failed(.unknown), key)
        ledger.listed([row("needs_reconcile")], computerID: "studio", asked: ledger.moment)
        #expect(ledger.underway.isEmpty && ledger.notices.isEmpty)
    }
}

/// The two models that send the taps.
@MainActor
struct FlowPauseModelTests: TwentyYieldTestScheduling {
    private static let id = "flow-phone-paused"
    private let lost = ManagementCallError(message: "the connection dropped")

    private static func list(_ state: String) -> Data {
        var row = FlowComputer.flow(id, state: state, owner: "agent_a")
        row["allowed_actions"] = [state == "disabled" ? "resume" : "pause", "uninstall"]
        return FlowComputer.overview([row])
    }

    private func pauseReply() throws -> Result<Data, any Error> {
        .success(try FlowSamples.data("pause-phone.json", in: FlowSamples.folder))
    }

    private func model(_ computer: FlowComputer) async -> FlowsModel {
        await computer.serve(Self.list("enabled"))
        let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)])
        await model.refresh()
        return model
    }

    private func state(_ model: FlowsModel) -> String? { model.lists.first?.flows.first?.state }

    @Test func thePageFollowsTheAnswerAndAnOlderListCantTurnItBack() async throws {
        let computer = FlowComputer()
        let model = await model(computer)
        let controls = model.controls(flowID: Self.id, computerID: "studio")
        await computer.answer(.flowDisable, with: try pauseReply())

        // A list is asked for before the tap, and arrives after its answer.
        await computer.hold()
        let older = Task { await model.refresh() }
        #expect(await WatchTestSupport.eventually { await computer.overviewCalls.count == 2 })
        await computer.holdNoMore()
        // The list that follows the answer fails, so only the older one arrives.
        await computer.fail(with: lost)
        await controls.change(.pause)
        #expect(state(model) == "disabled" && controls.row()?.state == "disabled")
        #expect(controls.offered(try #require(controls.row())) == [.resume, .uninstall])
        await computer.release()
        await older.value
        #expect(state(model) == "disabled", "a list from before the answer turned the page back")

        // Somebody resumed it, and a newer list says so.
        await computer.serve(Self.list("enabled"))
        await model.refresh()
        #expect(state(model) == "enabled")
    }

    @Test func aLostAnswerAsksForTheListAndSaysWhatItShows() async throws {
        for (shown, notice) in [("disabled", nil), ("enabled", FlowActionLedger.Notice.unsure)] {
            let computer = FlowComputer()
            let model = await model(computer)
            await computer.answer(.flowDisable, with: .failure(lost))
            await computer.serve(Self.list(shown))
            await model.change(.pause, flowID: Self.id, computerID: "studio")
            let controls = model.controls(flowID: Self.id, computerID: "studio")
            #expect(controls.underway == nil && controls.notice == notice)
            #expect(state(model) == shown)
            #expect(await computer.switchCalls.count == 1, "a lost pause was sent again by itself")
        }
    }

    @Test func aCallThatNeverLeftIsNotSentLater() async throws {
        let computer = FlowComputer()
        let model = await model(computer)
        await computer.answer(.flowDisable, with: .failure(UndispatchedCallError(lost)))
        await model.change(.pause, flowID: Self.id, computerID: "studio")
        #expect(model.controls(flowID: Self.id, computerID: "studio").notice == .notSent)
        await model.refresh()
        #expect(await computer.switchCalls.count == 1)
        #expect(state(model) == "enabled")
    }

    @Test func twoTapsSendOneRequestAndUninstallWaits() async throws {
        let computer = FlowComputer()
        let model = await model(computer)
        let controls = model.controls(flowID: Self.id, computerID: "studio")
        await computer.answer(.flowDisable, with: try pauseReply())
        await computer.hold()
        let first = Task { await controls.change(.pause) }
        #expect(await WatchTestSupport.eventually { await computer.switchCalls.count == 1 })
        #expect(controls.underway == .pause)
        #expect(state(model) == "enabled", "the page said paused before its computer did")
        let second = Task { await controls.change(.pause) }
        let uninstall = Task { await model.uninstall(flowID: Self.id, computerID: "studio") }
        await drain()
        #expect(await computer.switchCalls.count == 1)
        #expect(await computer.uninstallCalls.isEmpty, "an uninstall went out beside the pause")
        await computer.serve(Self.list("disabled"))
        await computer.release()
        await first.value
        await second.value
        #expect(await uninstall.value == .busy)
        #expect(controls.underway == nil && state(model) == "disabled")
    }

    @Test func theAgentsOwnListPausesTheSameWay() async throws {
        let computer = FlowComputer()
        await computer.serve(Self.list("enabled"))
        let model = AgentFlowsModel(agentID: "agent_a", client: computer)
        await model.refresh()
        let controls = model.controls(flowID: Self.id)
        await computer.answer(.flowDisable, with: try pauseReply())
        await computer.fail(with: lost)
        await controls.change(.pause)
        #expect(model.flows.first?.state == "disabled")
        #expect(controls.offered(try #require(controls.row())) == [.resume, .uninstall])

        // On another computer the same id is another flow.
        let other = FlowComputer()
        await other.serve(Self.list("enabled"))
        model.setClient(other)
        await model.refresh()
        #expect(model.flows.first?.state == "enabled")
        #expect(controls.row() == nil && controls.served().isEmpty)
        await controls.change(.resume)
        #expect(await other.switchCalls.isEmpty, "a page of the old computer's flow changed the new one's")
    }
}
