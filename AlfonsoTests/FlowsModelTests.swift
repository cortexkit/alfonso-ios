import Foundation
import Testing
@testable import Alfonso

/// How the Flows page and an agent's Flows tab read: only while they show,
/// with the filters on the wire, keeping the last good list, and never mixing
/// two computers or two filters.
@MainActor
struct FlowsModelTests: TwentyYieldTestScheduling {
    /// Waits, up to two seconds, for `condition` to hold.
    private func until(_ condition: () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func menuModel(_ computers: FlowComputer...) -> FlowsModel {
        FlowsModel(computers: computers.enumerated().map { index, computer in
            FlowsModel.Computer(id: "c\(index)", name: "computer \(index)", client: computer)
        })
    }

    @Test func flowReadsRunOnlyWhileThePageShowsAndTheAppIsActive() async {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        let model = menuModel(computer)
        let waits = FlowWaits()
        model.sleep = { await waits.wait($0) }

        await drain()
        #expect(await computer.overviewCalls.isEmpty, "a page off screen read its flows")

        model.setInView(true)
        await until { await waits.durations.count == 1 }
        #expect(await computer.overviewCalls.count == 1)
        #expect(model.lists.first?.flows.map(\.flowId) == ["f1"])
        #expect(await waits.durations == [FlowsModel.refreshInterval])
        #expect(FlowsModel.refreshInterval == .seconds(30))

        await waits.release()
        await until { await waits.durations.count == 2 }
        #expect(await computer.overviewCalls.count == 2, "a page that stayed on screen didn't read again")

        model.setSceneActive(false)
        await waits.release()
        await drain()
        #expect(await computer.overviewCalls.count == 2, "a page in the background kept reading")

        model.setSceneActive(true)
        await until { await waits.durations.count == 3 }
        #expect(await computer.overviewCalls.count == 3, "coming back to the app didn't read at once")

        model.setInView(false)
        await waits.release()
        await drain()
        #expect(await computer.overviewCalls.count == 3, "a page that left the screen kept reading")
    }

    /// Each filter goes out as basal's own parameter, and a change reads at
    /// once: the waits are held, so only an immediate read can be counted.
    @Test func theFlowFiltersSendTheirParams() async {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        let model = menuModel(computer)
        let waits = FlowWaits()
        model.sleep = { await waits.wait($0) }
        model.setInView(true)
        await until { await computer.overviewCalls.count == 1 }
        #expect(same(await computer.overviewCalls.last, [:]))

        model.setFilter(.workspace(id: "w1"))
        await until { await computer.overviewCalls.count == 2 }
        #expect(await computer.overviewCalls.count == 2, "a filter change didn't read at once")
        #expect(same(await computer.overviewCalls.last, ["workspace_id": "w1"]))

        model.setShowRemoved(true)
        await until { await computer.overviewCalls.count == 3 }
        #expect(same(await computer.overviewCalls.last, ["workspace_id": "w1", "include_removed": true]))

        model.setFilter(.agent(id: "agent_a", computerID: nil))
        await until { await computer.overviewCalls.count == 4 }
        #expect(same(await computer.overviewCalls.last, ["agent_id": "agent_a", "include_removed": true]))

        model.setShowRemoved(false)
        await until { await computer.overviewCalls.count == 5 }
        #expect(same(await computer.overviewCalls.last, ["agent_id": "agent_a"]))
        model.setInView(false)
    }

    @Test func aFailedFlowReadKeepsTheLastList() async {
        let computer = FlowComputer()
        let model = menuModel(computer)
        await computer.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        await model.refresh()
        await computer.fail(with: ManagementCallError(message: "busy"))
        await model.refresh()
        #expect(model.lists.first?.flows.map(\.flowId) == ["f1"], "a failed read blanked the list")
        #expect(model.served["c0"]?.lastReadFailed == true)

        await computer.serve(FlowComputer.overview([FlowComputer.flow("f2")]))
        await model.refresh()
        #expect(model.lists.first?.flows.map(\.flowId) == ["f2"])
        #expect(model.served["c0"]?.lastReadFailed == false, "a good read left the failure mark")
    }

    @Test func aComputerWithoutFlowsIsSkipped() async {
        let without = FlowComputer()
        await without.setOffered([])
        let with = FlowComputer()
        await with.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        let model = menuModel(without, with)
        await model.refresh()
        #expect(await without.calls.isEmpty, "a computer that doesn't offer flow.overview was called")
        #expect(model.served["c0"]?.unavailable == true)
        #expect(model.lists.map(\.computer.id) == ["c1"])
    }

    /// basal refuses this device's reads until it is the paired phone's
    /// attested route, so the computer reads as offering no flows, with the
    /// code kept for its sentence.
    @Test func aRefusedFlowReadIsUnavailable() async throws {
        let computer = FlowComputer()
        await computer.fail(with: try FlowSamples.refusal(
            "refusal-overview-not-permitted.json", method: .flowOverview))
        let model = menuModel(computer)
        await model.refresh()
        #expect(model.served["c0"]?.unavailable == true)
        #expect(model.served["c0"]?.refusalCode == "not_permitted")
        #expect(model.served["c0"]?.lastReadFailed == false)
    }

    /// The workspaces to choose from are those the unfiltered lists hold,
    /// one per id across computers, and they stay while a filter narrows
    /// the list.
    @Test func theWorkspaceChoicesComeFromTheUnfilteredList() async {
        let first = FlowComputer()
        await first.serve(FlowComputer.overview([
            FlowComputer.flow("f1", audience: ["kind": "workspace", "id": "w1", "name": NSNull()]),
            FlowComputer.flow("f2", audience: ["kind": "workspace", "id": "w2", "name": "Two"]),
            FlowComputer.flow("f3", audience: ["kind": "global"]),
        ]))
        let second = FlowComputer()
        await second.serve(FlowComputer.overview([
            FlowComputer.flow("f4", audience: ["kind": "workspace", "id": "w1", "name": "One"]),
        ]))
        let model = menuModel(first, second)
        await model.refresh()
        #expect(model.workspaces == [.init(id: "w1", name: "One"), .init(id: "w2", name: "Two")])

        model.setFilter(.workspace(id: "w2"))
        await first.serve(FlowComputer.overview([
            FlowComputer.flow("f2", audience: ["kind": "workspace", "id": "w2", "name": "Two"]),
        ]))
        await second.serve(FlowComputer.overview([]))
        await model.refresh()
        #expect(model.workspaces.map(\.id) == ["w1", "w2"], "a workspace filter narrowed the choices")
    }

    /// Another computer's flows can't reach an agent, so a filter that names
    /// the agent's computer reads only that one.
    @Test func anAgentFilterReadsOnlyTheAgentsComputer() async {
        let first = FlowComputer()
        let second = FlowComputer()
        await first.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        await second.serve(FlowComputer.overview([FlowComputer.flow("f2")]))
        let model = menuModel(first, second)
        model.setFilter(.agent(id: "agent_a", computerID: "c1"))
        await model.refresh()
        #expect(await first.overviewCalls.isEmpty, "a computer not running the agent was read")
        #expect(same(await second.overviewCalls.last, ["agent_id": "agent_a"]))
        #expect(model.lists.map(\.computer.id) == ["c1"])
    }

    @Test func aFlowReplyReadUnderTheOldFilterIsDropped() async {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        let model = menuModel(computer)
        await computer.hold()
        let read = Task { await model.refresh() }
        await until { await computer.overviewCalls.count == 1 }
        model.setFilter(.workspace(id: "w1"))
        await computer.release()
        await read.value
        #expect(model.lists.isEmpty, "a list read before the filter changed showed under the new one")
    }

    /// The automations the agent filter read lack those reaching the agent through
    /// its workspace when basal couldn't read its membership, and the page
    /// can say so.
    @Test func theMenuPageExposesTheMembershipHint() async throws {
        let computer = FlowComputer()
        await computer.serve(try FlowSamples.data("overview-membership-unavailable.json"))
        let model = menuModel(computer)
        model.setFilter(.agent(id: "agent_phone_owner", computerID: "c0"))
        await model.refresh()
        #expect(model.membershipUnavailable)
    }

    @Test func aFlowUninstallRefusalLeavesTheListUnchanged() async throws {
        let computer = FlowComputer()
        await computer.serve(try FlowSamples.data("overview.json"))
        let model = menuModel(computer)
        await model.refresh()
        let before = model.lists.first?.flows
        await computer.answerUninstall(with: .failure(try FlowSamples.refusal(
            "refusal-uninstall-managed-by-core.json", method: .flowUninstall)))
        let outcome = await model.uninstall(flowID: "flow-phone-owned", computerID: "c0")
        #expect(outcome == .refused(code: "managed_by_core"))
        #expect(model.lists.first?.flows == before, "a refused uninstall changed the list")
        #expect(await computer.overviewCalls.count == 1, "a refused uninstall read the list again")
        #expect(model.uninstallingFlowID == nil)
    }

    @Test func aSuccessfulFlowUninstallReadsTheListAgain() async throws {
        let computer = FlowComputer()
        await computer.serve(try FlowSamples.data("overview.json"))
        let model = menuModel(computer)
        await model.refresh()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("flow-phone-global")]))
        await computer.answerUninstall(with: .success(try FlowSamples.data("uninstall.json")))
        let outcome = await model.uninstall(flowID: "flow-phone-owned", computerID: "c0")
        #expect(outcome == .uninstalled)
        #expect(same(await computer.uninstallCalls.last, ["flow_id": "flow-phone-owned"]))
        #expect(await computer.overviewCalls.count == 2, "an uninstall didn't read the list again")
        #expect(model.lists.first?.flows.map(\.flowId) == ["flow-phone-global"])
    }

    /// A second tap while an uninstall waits for its reply sends nothing.
    @Test func oneFlowUninstallAtATime() async throws {
        let computer = FlowComputer()
        await computer.answerUninstall(with: .success(try FlowSamples.data("uninstall.json")))
        let model = menuModel(computer)
        await computer.hold()
        let first = Task { await model.uninstall(flowID: "flow-phone-owned", computerID: "c0") }
        await until { await computer.uninstallCalls.count == 1 }
        #expect(model.uninstallingFlowID == "flow-phone-owned")
        // In a task of its own, so a second call that does go out is held
        // like the first rather than holding the test.
        let second = Task { await model.uninstall(flowID: "flow-phone-other", computerID: "c0") }
        await drain()
        #expect(await computer.uninstallCalls.count == 1, "a second uninstall went out beside the first")
        await computer.release()
        #expect(await second.value == .busy)
        #expect(await first.value == .uninstalled)
        #expect(model.uninstallingFlowID == nil)
    }

    @Test func theAgentFlowsReadSendsTheAgentAndItsMembershipHint() async throws {
        let computer = FlowComputer()
        await computer.serve(try FlowSamples.data("overview-membership-unavailable.json"))
        let model = AgentFlowsModel(agentID: "agent_phone_owner", client: computer)
        await model.refresh()
        #expect(same(await computer.overviewCalls.last, ["agent_id": "agent_phone_owner"]))
        #expect(model.phase == .read)
        #expect(model.membershipUnavailable, "a list missing its workspace flows read as complete")
        // The failed run puts the owned flow first.
        #expect(model.flows.map(\.flowId) == ["flow-phone-owned", "flow-phone-global"])
        #expect(model.offersUninstall(model.flows[0]))
        #expect(model.offersUninstall(model.flows[1]), "a global flow didn't offer Uninstall")

        await computer.serve(try FlowSamples.data("overview-by-agent.json"))
        await model.refresh()
        #expect(!model.membershipUnavailable)
        #expect(model.flows.count == 3)

        await computer.setOffered([FedOperation.flowOverview.rawValue])
        await model.refresh()
        #expect(!model.offersUninstall(model.flows[0]),
                "Uninstall was offered by a computer that doesn't serve flow.uninstall")
    }

    @Test func anAgentComputerWithoutFlowsIsNeverCalled() async {
        let computer = FlowComputer()
        await computer.setOffered([])
        let model = AgentFlowsModel(agentID: "agent_a", client: computer)
        await model.refresh()
        #expect(model.phase == .unavailable)
        #expect(await computer.calls.isEmpty)
    }

    @Test func agentFlowReadsRunOnlyWhileTheTabShowsAndTheAppIsActive() async {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        let model = AgentFlowsModel(agentID: "agent_a", client: computer)
        let waits = FlowWaits()
        model.sleep = { await waits.wait($0) }
        await drain()
        #expect(await computer.overviewCalls.isEmpty, "a tab off screen read its flows")

        model.setInView(true)
        await until { await waits.durations.count == 1 }
        #expect(await computer.overviewCalls.count == 1)
        #expect(await waits.durations == [AgentFlowsModel.refreshInterval])
        #expect(AgentFlowsModel.refreshInterval == .seconds(30))

        model.setSceneActive(false)
        await waits.release()
        await drain()
        #expect(await computer.overviewCalls.count == 1, "a tab in the background kept reading")

        model.setSceneActive(true)
        await until { await waits.durations.count == 2 }
        #expect(await computer.overviewCalls.count == 2, "coming back to the app didn't read at once")
        model.setInView(false)
    }

    @Test func aFailedAgentFlowReadKeepsTheLastList() async {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("f1")]))
        let model = AgentFlowsModel(agentID: "agent_a", client: computer)
        await model.refresh()
        await computer.fail(with: ManagementCallError(message: "busy"))
        await model.refresh()
        #expect(model.phase == .read && model.lastReadFailed)
        #expect(model.flows.map(\.flowId) == ["f1"], "a failed read blanked the tab")
    }

    /// The agent moved to another computer while a read was out: the old
    /// computer's reply is dropped, and the tab starts again from the new one.
    @Test func aFlowReplyFromTheComputerTheAgentLeftIsDropped() async {
        let old = FlowComputer()
        await old.serve(FlowComputer.overview([FlowComputer.flow("old-flow")]))
        let model = AgentFlowsModel(agentID: "agent_a", client: old)
        await model.refresh()
        #expect(model.flows.map(\.flowId) == ["old-flow"])
        await old.hold()
        let read = Task { await model.refresh() }
        await until { await old.overviewCalls.count == 2 }

        let new = FlowComputer()
        await new.serve(FlowComputer.overview([FlowComputer.flow("new-flow")]))
        model.setClient(new)
        #expect(model.flows.isEmpty, "the flows of the computer the agent left stayed on the tab")
        await old.release()
        await read.value
        #expect(model.flows.isEmpty, "the computer the agent left filled the tab")
        #expect(model.phase == .unread)

        await model.refresh()
        #expect(model.flows.map(\.flowId) == ["new-flow"])
    }

    /// A lost reply proves nothing either way, so the outcome is unknown, and
    /// a second tap sends the same uninstall again, which basal answers
    /// safely.
    @Test func aLostFlowUninstallReplyIsUnknownAndASecondTapResends() async throws {
        let computer = FlowComputer()
        await computer.serve(try FlowSamples.data("overview-by-agent.json"))
        let model = AgentFlowsModel(agentID: "agent_phone_owner", client: computer)
        await model.refresh()
        await computer.answerUninstall(with: .failure(ManagementCallError(message: "the connection dropped")))
        let lost = await model.uninstall(flowID: "flow-phone-owned")
        #expect(lost == .unknown)
        #expect(await computer.overviewCalls.count == 1, "an unknown outcome read the list as changed")
        #expect(model.uninstallingFlowID == nil, "a lost reply left the uninstall waiting")

        await computer.answerUninstall(with: .success(try FlowSamples.data("uninstall-repeat.json")))
        let again = await model.uninstall(flowID: "flow-phone-owned")
        #expect(again == .alreadyUninstalled)
        let calls = await computer.uninstallCalls
        #expect(calls.count == 2, "the second tap didn't send again")
        #expect(calls.allSatisfy { same($0, ["flow_id": "flow-phone-owned"]) })
        #expect(await computer.overviewCalls.count == 2, "the settled uninstall didn't read the list again")
    }

    /// The tab, too, sends one uninstall at a time.
    @Test func oneAgentFlowUninstallAtATime() async throws {
        let computer = FlowComputer()
        await computer.answerUninstall(with: .success(try FlowSamples.data("uninstall.json")))
        let model = AgentFlowsModel(agentID: "agent_phone_owner", client: computer)
        await computer.hold()
        let first = Task { await model.uninstall(flowID: "flow-phone-owned") }
        await until { await computer.uninstallCalls.count == 1 }
        #expect(model.uninstallingFlowID == "flow-phone-owned")
        let second = Task { await model.uninstall(flowID: "flow-phone-other") }
        await drain()
        #expect(await computer.uninstallCalls.count == 1, "a second uninstall went out beside the first")
        await computer.release()
        #expect(await second.value == .busy)
        #expect(await first.value == .uninstalled)
        #expect(model.uninstallingFlowID == nil)
    }

    @Test func anUnsentFlowUninstallSaysNothingChanged() {
        let outcome = FlowUninstallOutcome(failure: UndispatchedCallError(ManagementCallError(message: "no route")))
        #expect(outcome == .notSent)
        #expect(outcome.message == "Couldn't reach the computer. Nothing was uninstalled.")
    }

    /// Details are read when a flow's page opens, with basal's twenty runs.
    @Test func aFlowDetailsReadAsksForTwentyRuns() async throws {
        let computer = FlowComputer()
        let model = AgentFlowsModel(agentID: "agent_phone_owner", client: computer)
        let details = try await model.details(flowID: "flow-phone-owned")
        #expect(same(await computer.calls.last?.params, ["flow_id": "flow-phone-owned", "runs": 20]))
        #expect(details.runs.map(\.runId) == ["run-phone-failed"])

        let menu = menuModel(computer)
        _ = try await menu.details(flowID: "flow-phone-owned", computerID: "c0")
        #expect(same(await computer.calls.last?.params, ["flow_id": "flow-phone-owned", "runs": 20]))
    }
}

/// Whether a request's params are exactly `expected`.
private func same(_ params: [String: any Sendable]?, _ expected: [String: Any]) -> Bool {
    guard let params else { return false }
    return NSDictionary(dictionary: params.mapValues { $0 as Any }) == NSDictionary(dictionary: expected)
}

/// Serves basal's flow operations from scripted replies, records each call,
/// and can fail a read, hold calls, or not offer operations at all.
actor FlowComputer: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    private(set) var calls: [Call] = []
    private var overviewReply = FlowComputer.overview([])
    private var overviewFailure: (any Error)?
    private var uninstallAnswer: Result<Data, any Error> = .failure(ManagementCallError(message: "unscripted"))
    private var offered: Set<String> = [
        FedOperation.flowOverview.rawValue, FedOperation.flowDetails.rawValue,
        FedOperation.flowDisable.rawValue, FedOperation.flowEnable.rawValue, FedOperation.flowUninstall.rawValue,
    ]
    private var watches: [Result<ScriptedWatch, ManagementWatchEnd>] = []
    private(set) var watchCalls: [[String: any Sendable]] = []
    /// Keys of a request that this computer doesn't know, as an older basal.
    private var unknownKeys: Set<String> = []
    private var switchAnswers: [String: Result<Data, any Error>] = [:]
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    var overviewCalls: [[String: any Sendable]] {
        calls.filter { $0.method == FedOperation.flowOverview.rawValue }.map(\.params)
    }

    /// The pauses and resumes that were sent.
    var switchCalls: [Call] {
        calls.filter { $0.method == FedOperation.flowDisable.rawValue || $0.method == FedOperation.flowEnable.rawValue }
    }

    var uninstallCalls: [[String: any Sendable]] {
        calls.filter { $0.method == FedOperation.flowUninstall.rawValue }.map(\.params)
    }

    func serve(_ reply: Data) {
        overviewReply = reply
        overviewFailure = nil
    }

    func fail(with error: any Error) { overviewFailure = error }
    func answerUninstall(with answer: Result<Data, any Error>) { uninstallAnswer = answer }
    func open(_ watches: Result<ScriptedWatch, ManagementWatchEnd>...) { self.watches += watches }
    func refuseKeys(_ keys: Set<String>) { unknownKeys = keys }
    func setOffered(_ offered: Set<String>) { self.offered = offered }
    func answer(_ operation: FedOperation, with answer: Result<Data, any Error>) { switchAnswers[operation.rawValue] = answer }
    func hold() { holding = true }
    /// Later calls go through, while those already held stay held.
    func holdNoMore() { holding = false }

    func release() {
        holding = false
        let waiting = held
        held.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    func isOperationAvailable(_ method: String) async -> Bool { offered.contains(method) }

    /// Without a scripted watch, this computer offers none.
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.flowOverviewWatch.rawValue, !watches.isEmpty else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
        watchCalls.append(params)
        return try watches.removeFirst().get()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        // The answer is fixed when the call arrives, so a held call answers
        // with what the computer served then.
        let answer: Result<Data, any Error>
        switch method {
        case FedOperation.flowOverview.rawValue where !unknownKeys.isDisjoint(with: params.keys):
            answer = .failure(ManagementCallError(message: "unknown field", code: "invalid_params"))
        case FedOperation.flowOverview.rawValue:
            answer = overviewFailure.map { .failure($0) } ?? .success(overviewReply)
        case FedOperation.flowDetails.rawValue:
            answer = Result { try FlowSamples.data("details.json") }
        case FedOperation.flowUninstall.rawValue:
            answer = uninstallAnswer
        case FedOperation.flowDisable.rawValue, FedOperation.flowEnable.rawValue:
            answer = switchAnswers[method] ?? .failure(ManagementCallError(message: "unscripted"))
        default:
            answer = .failure(ManagementCallError(message: "not served: \(method)"))
        }
        if holding { await withCheckedContinuation { held.append($0) } }
        return try answer.get()
    }

    static func overview(_ flows: [[String: Any]], membership: String? = nil) -> Data {
        var body: [String: Any] = ["as_of_ms": 1_000, "flows": flows]
        if let membership { body["workspace_membership"] = membership }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    static func flow(_ id: String, title: String? = nil, state: String = FlowState.enabled,
                     audience: [String: Any]? = nil, owner: String? = nil) -> [String: Any] {
        ["flow_id": id, "title": title ?? id, "purpose": NSNull(), "version": 1,
         "owner": owner ?? NSNull(), "audience": audience ?? NSNull(), "state": state,
         "disabled": NSNull(), "trigger": NSNull(), "last_run": NSNull()]
    }
}

/// Holds each wait between reads until the test releases it, and records
/// how long each asked to wait.
private actor FlowWaits {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var durations: [Duration] = []

    func wait(_ duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        let held = waiting
        waiting.removeAll()
        for continuation in held { continuation.resume() }
    }
}

/// The Flows screens' wording and order, checked without drawing them.
struct FlowPresentationTests {
    private static let now = Date(timeIntervalSince1970: 1_000_000)
    private static let nowMs: Int64 = 1_000_000_000

    @Test func offersUninstallHandlesEveryAudienceShape() {
        func offers(_ audience: FlowAudience?, owner: String? = nil, state: String = FlowState.enabled,
                    serves: Bool = true, persona: FlowPersona? = nil, managed: FlowManagedBy? = nil) -> Bool {
            FlowPresentation.offersUninstall(
                FlowSummary(flowId: "f", owner: owner, audience: audience, state: state, persona: persona,
                            managedBy: managed),
                computerServesUninstall: serves)
        }
        #expect(offers(FlowAudience(kind: "agent", id: "agent_a")))
        #expect(offers(FlowAudience(kind: "agent", id: "agent_a"), owner: "agent_b"))
        #expect(offers(nil, owner: "agent_a"), "an owned flow without an audience wasn't offered")
        #expect(!offers(nil), "a flow with neither an audience nor an owner was offered")
        #expect(offers(FlowAudience(kind: "global")), "a global flow wasn't offered")
        #expect(offers(FlowAudience(kind: "global"), owner: "agent_a"), "an owned global flow wasn't offered")
        #expect(!offers(FlowAudience(kind: "workspace", id: "w", name: "W")), "a workspace flow was offered")
        #expect(!offers(FlowAudience(kind: "workspace", id: "w"), owner: "agent_a"), "an owned workspace flow was offered")
        #expect(!offers(FlowAudience(kind: "global"), persona: .init(id: "tidy", package: "board-hygiene")),
        "a persona flow was offered")
        #expect(!offers(FlowAudience(kind: "agent", id: "agent_a"), persona: .init(id: "tidy", package: "board-hygiene")),
        "a persona flow was offered")
        #expect(!offers(FlowAudience(kind: "agent", id: "agent_a"), owner: "agent_a",
                        managed: .init(kind: "persona", personaID: "alfonso", title: "Alfonso")),
                "a persona-managed copy was offered")
        #expect(!offers(FlowAudience(kind: "agent", id: "agent_a"), owner: "agent_a",
                        managed: .init(kind: "module", module: "magic-context")),
                "a module-managed copy was offered")
        #expect(!offers(FlowAudience(kind: "agent", id: "agent_a"), owner: "agent_a",
                        managed: .init(kind: "future_kind")),
                "a copy with an unknown manager was offered")
        #expect(!offers(FlowAudience(kind: "team", id: "t"), owner: "agent_a"), "an unknown audience was offered")
        #expect(!offers(FlowAudience(kind: "agent", id: "agent_a"), state: FlowState.removed),
                "a removed flow was offered")
        #expect(!offers(FlowAudience(kind: "agent", id: "agent_a"), serves: false),
                "a computer without flow.uninstall offered it")
        #expect(offers(nil, owner: "agent_a", state: FlowState.disabled))
    }

    @Test func flowSortingPutsAttentionFirst() {
        func flow(_ id: String, _ title: String, _ state: String = FlowState.enabled,
                  lastRun: String? = nil) -> FlowSummary {
            FlowSummary(flowId: id, title: title, state: state,
                        lastRun: lastRun.map { FlowLastRun(atMs: 1, outcome: $0) })
        }
        let flows = [
            flow("a", "Alpha"),
            flow("r", "Removed", FlowState.removed, lastRun: "failed"),
            flow("b", "Bravo", lastRun: "failed"),
            flow("c", "Charlie", FlowState.disabled),
            flow("d", "Delta", FlowState.pendingApproval),
            flow("e", "Echo", FlowState.needsReconcile),
            flow("f", "alpha two"),
            flow("g", "Alpha"),
            flow("h", "Hotel", lastRun: "succeeded"),
        ]
        #expect(FlowPresentation.sorted(flows).map(\.flowId) == ["e", "d", "c", "b", "a", "g", "f", "h", "r"])
    }

    @Test func flowStatesReadInWords() {
        #expect(FlowPresentation.stateLabel("removed") == "Removed")
        #expect(FlowPresentation.stateLabel("pending_approval") == "Waiting for approval")
        #expect(FlowPresentation.stateLabel("disabled") == "Disabled")
        #expect(FlowPresentation.stateLabel("needs_reconcile") == "Needs reconciling")
        #expect(FlowPresentation.stateLabel("enabled") == "Enabled")
        #expect(FlowPresentation.tone("enabled") == .working)
        #expect(FlowPresentation.tone("pending_approval") == .attention)
        #expect(FlowPresentation.tone("needs_reconcile") == .problem)
        #expect(FlowPresentation.tone("disabled") == .paused)
        #expect(FlowPresentation.tone("removed") == .removed)
    }

    @Test func flowAudiencesReadInWords() {
        let names = ["agent_a": "Ada"]
        func label(_ audience: FlowAudience?, owner: String? = nil) -> String {
            FlowPresentation.audienceLabel(of: FlowSummary(flowId: "f", owner: owner, audience: audience)) {
                names[$0]
            }
        }
        #expect(label(FlowAudience(kind: "global")) == "Every Fonso")
        #expect(label(FlowAudience(kind: "workspace", id: "w", name: "Research")) == "Research")
        #expect(label(FlowAudience(kind: "workspace", id: "w", name: nil)) == "A workspace")
        #expect(label(FlowAudience(kind: "agent", id: "agent_a")) == "Ada")
        #expect(label(FlowAudience(kind: "agent", id: "agent_z")) == "agent_z")
        #expect(label(nil, owner: "agent_a") == "Ada")
        #expect(label(nil) == "No set audience")
    }

    @Test func lastRunsReadInOneLine() {
        #expect(FlowPresentation.lastRunLine(nil, now: Self.now) == "No runs yet")
        #expect(FlowPresentation.lastRunLine(
            FlowLastRun(atMs: Self.nowMs - 5 * 60_000, outcome: "failed"), now: Self.now) == "Failed · 5m ago")
        #expect(FlowPresentation.lastRunLine(
            FlowLastRun(atMs: Self.nowMs - 2 * 3_600_000, outcome: "succeeded"), now: Self.now)
                == "Succeeded · 2h ago")
        #expect(FlowPresentation.lastRunLine(
            FlowLastRun(atMs: Self.nowMs - 3 * 86_400_000, outcome: "cancelled"), now: Self.now)
                == "Cancelled · 3d ago")
        #expect(FlowPresentation.lastRunLine(
            FlowLastRun(atMs: Self.nowMs + 10_000, outcome: "succeeded"), now: Self.now)
                == "Succeeded · just now")
    }

    /// A run's failure shows as one line of at most 200 bytes, cut on a
    /// character boundary.
    @Test func aRunErrorIsOneShortLine() {
        #expect(FlowPresentation.runError("first line\nsecond line") == "first line")
        #expect(FlowPresentation.runError(nil) == nil)
        #expect(FlowPresentation.runError("\n") == nil)
        let long = String(repeating: "é", count: 150)
        let cut = FlowPresentation.runError(long)
        #expect(cut?.utf8.count == 200 && cut?.count == 100)
    }
}
