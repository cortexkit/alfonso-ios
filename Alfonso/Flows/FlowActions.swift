import Foundation
import Observation

/// What a person can do to a flow from its page. The raw values are the words
/// of a row's `allowed_actions`.
enum FlowAction: String, CaseIterable, Sendable {
    case pause, resume, uninstall

    var operation: FedOperation {
        switch self {
        case .pause: .flowDisable
        case .resume: .flowEnable
        case .uninstall: .flowUninstall
        }
    }

    var title: String {
        switch self {
        case .pause: String(localized: .Flows.flowActionPause)
        case .resume: String(localized: .Flows.flowActionResume)
        case .uninstall: String(localized: .Flows.flowUninstall)
        }
    }

    /// What the button says between the tap and the computer's answer.
    var underwayTitle: String {
        switch self {
        case .pause: String(localized: .Flows.flowActionPausing)
        case .resume: String(localized: .Flows.flowActionResuming)
        case .uninstall: String(localized: .Flows.flowUninstalling)
        }
    }

    /// The line below the button.
    var note: String? {
        switch self {
        case .pause: String(localized: .Flows.flowActionPauseNote)
        case .resume: String(localized: .Flows.flowActionResumeNote)
        case .uninstall: nil
        }
    }

    /// Whether a flow in `state` already is what this action makes of it. A
    /// resumed flow whose last call has an unknown outcome is listed as
    /// needing reconciliation, not as enabled, but it isn't paused any more.
    func isShown(by state: String) -> Bool {
        switch self {
        case .pause: state == FlowState.disabled
        case .resume: state == FlowState.enabled || state == FlowState.needsReconcile
        case .uninstall: state == FlowState.removed
        }
    }

    /// The operations of these actions that a computer's catalog has.
    static func served(by client: any ManagementClient) async -> Set<FlowAction> {
        var served: Set<FlowAction> = []
        for action in allCases where await client.isOperationAvailable(action.operation.rawValue) {
            served.insert(action)
        }
        return served
    }
}

/// One `flow.disable` or `flow.enable` reply. `changed` is false when the flow
/// already was in `state`, because somebody was faster or an earlier reply was
/// lost. That is as good as true, so nothing here reads it.
struct FlowSwitchReply: Decodable, Equatable, Sendable {
    let flowId: String
    let state: String
    let changed: Bool

    private enum CodingKeys: String, CodingKey { case flowId = "flow_id", state, changed }
}

/// What a tap on Pause or Resume came to.
enum FlowSwitchOutcome: Equatable, Sendable {
    /// The computer says that the flow is in `state` now.
    case answered(state: String)
    case failed(FlowCallFailure)

    /// Sends one pause or resume. Both can be repeated without harm, so a lost
    /// answer never has to be looked up.
    static func sending(_ action: FlowAction, flowID: String, through client: any ManagementClient) async -> FlowSwitchOutcome {
        do {
            let data = try await client.call(method: action.operation.rawValue, params: ["flow_id": flowID])
            let reply = try JSONDecoder().decode(FlowSwitchReply.self, from: data)
            // An answer about another flow or with another state says nothing about this tap.
            guard reply.flowId == flowID, action.isShown(by: reply.state) else { return .failed(.unknown) }
            return .answered(state: reply.state)
        } catch {
            return .failed(FlowCallFailure(error))
        }
    }
}

/// What is under way for each flow, what its computer has answered, and what
/// its page has to say about it. It knows neither the connection nor the time.
///
/// An answer names a flow's new state before any list does, and a list that was
/// asked for earlier can still arrive after it. So answers and requests are
/// counted: whoever asks for a list takes `moment` along, and an answer stands
/// against every list whose moment is earlier.
struct FlowActionLedger: Equatable {
    struct Key: Hashable, Sendable {
        let computerID: String
        let flowID: String
    }

    enum Notice: Equatable, Sendable {
        case refused(code: String, causes: Trouble.Causes? = nil)
        case waitsForCard(id: String)
        case notSent
        /// The answer was lost, and no list has shown the wanted state.
        case unsure
    }

    private struct Counted<Value: Equatable>: Equatable {
        let value: Value
        let moment: Int
    }

    private(set) var underway: [Key: FlowAction] = [:]
    private(set) var notices: [Key: Notice] = [:]
    private(set) var moment = 0
    private var answers: [Key: Counted<String>] = [:]
    private var lost: [Key: Counted<FlowAction>] = [:]
    /// The moment at which a refusal has named the request that the automation waits for.
    private var filed: [Key: Int] = [:]

    /// False when something is already under way for this flow; then nothing
    /// may be sent.
    mutating func begin(_ action: FlowAction, _ key: Key) -> Bool {
        guard underway[key] == nil else { return false }
        underway[key] = action
        notices[key] = nil
        lost[key] = nil
        return true
    }

    /// Ends an action that reports its outcome elsewhere, as Uninstall does.
    mutating func end(_ key: Key) { underway[key] = nil }

    mutating func end(_ outcome: FlowSwitchOutcome, _ key: Key) {
        guard let action = underway[key] else { return }
        switch outcome {
        case let .answered(state):
            underway[key] = nil
            moment += 1
            answers[key] = Counted(value: state, moment: moment)
        case let .failed(.refused(code, causes)):
            underway[key] = nil
            notices[key] = .refused(code: code, causes: causes)
        case let .failed(.waitsForCard(id)):
            underway[key] = nil
            notices[key] = .waitsForCard(id: id)
            moment += 1
            filed[key] = moment
        case .failed(.notSent):
            underway[key] = nil
            notices[key] = .notSent
        case .failed(.unknown):
            // The next list decides, so it stays under way until then.
            moment += 1
            lost[key] = Counted(value: action, moment: moment)
        }
    }

    /// No list came that could say what became of a lost answer. A later one
    /// still can.
    mutating func leaveUndecided(_ key: Key) {
        guard lost[key] != nil, underway[key] != nil else { return }
        underway[key] = nil
        notices[key] = .unsure
    }

    mutating func forgetNotice(_ key: Key) { notices[key] = nil }

    /// Takes in rows that a computer sent, asked for at `asked`.
    mutating func listed(_ rows: [FlowSummary], computerID: String, asked: Int) {
        guard !answers.isEmpty || !lost.isEmpty || !notices.isEmpty else { return }
        for row in rows {
            let key = Key(computerID: computerID, flowID: row.flowId)
            // After a restore, all automations of a computer wait until the person has chosen whether they go on. The row has come
            // to say so and to lead to that choice, so the refusal would only say it a second time.
            if row.restore != nil, case .refused(FlowRefusal.restorePending, _)? = notices[key] { notices[key] = nil }
            // The person has answered the request since, or it has ended. The row says what the automation waits for now, if for anything.
            if case .waitsForCard? = notices[key], let since = filed[key], asked >= since, !row.waitsForApproval { notices[key] = nil }
            if let answer = answers[key], asked >= answer.moment { answers[key] = nil }
            guard let tap = lost[key], asked >= tap.moment else { continue }
            if tap.value.isShown(by: row.state) {
                lost[key] = nil
                underway[key] = nil
                if notices[key] == .unsure { notices[key] = nil }
            } else if underway[key] != nil {
                underway[key] = nil
                notices[key] = .unsure
            }
        }
    }

    /// Whether an answer is still ahead of every list.
    func isAheadOfLists(_ key: Key) -> Bool { answers[key] != nil }

    /// `row` with the state that its computer has answered since `asked`.
    /// Without `asked`, every answer that still stands counts.
    func corrected(_ row: FlowSummary, computerID: String, asked: Int? = nil) -> FlowSummary {
        guard let answer = answers[Key(computerID: computerID, flowID: row.flowId)],
              asked.map({ $0 < answer.moment }) ?? true, row.state != answer.value else { return row }
        return row.switched(to: answer.value)
    }

    func corrected(_ overview: FlowOverview, computerID: String) -> FlowOverview {
        answers.isEmpty ? overview : overview.mapRows { corrected($0, computerID: computerID) }
    }
}

extension FlowSummary {
    /// The row as its next list will show it after a pause or resume from this
    /// phone. The answer carries only the state, so what can be done next is
    /// turned around here.
    fileprivate func switched(to state: String) -> FlowSummary {
        var row = self
        row.state = state
        let paused = state == FlowState.disabled
        row.disabled = paused ? FlowDisable(by: "operator") : nil
        // They were about the state before.
        row.causes = nil
        let done: FlowAction = paused ? .pause : .resume
        if row.allowedActions?.remove(done) != nil { row.allowedActions?.insert(paused ? .resume : .pause) }
        return row
    }
}

/// The taps on Pause, Resume and Uninstall that one model of flows sends.
@MainActor @Observable
final class FlowActions {
    typealias Key = FlowActionLedger.Key

    var ledger = FlowActionLedger()

    /// The one uninstall that may be under way at a time.
    var uninstalling: Key? { ledger.underway.first { $0.value == .uninstall }?.key }

    /// Sends one pause or resume. `answered` runs once the computer has named
    /// the new state. After a lost answer, `readList` asks for the list that
    /// decides it.
    func change(_ action: FlowAction, _ key: Key, through client: any ManagementClient,
                answered: () async -> Void, readList: () async -> Void) async {
        guard ledger.begin(action, key) else { return }
        let outcome = await FlowSwitchOutcome.sending(action, flowID: key.flowID, through: client)
        ledger.end(outcome, key)
        switch outcome {
        case .answered:
            await answered()
        case .failed(.unknown):
            await readList()
            ledger.leaveUndecided(key)
        // The automation's row is older than the restore of its computer, so the list is read again.
        case .failed(.refused(FlowRefusal.restorePending, _)):
            await readList()
        case .failed: break
        }
    }

    /// Uninstalls one flow. A tap while another uninstall, or a pause of the
    /// same flow, waits for its answer sends nothing.
    func uninstall(_ key: Key, through client: any ManagementClient,
                   readList: () async -> Void) async -> FlowUninstallOutcome {
        guard uninstalling == nil, ledger.begin(.uninstall, key) else { return .busy }
        defer { ledger.end(key) }
        let outcome = await FlowUninstallOutcome.sending(key.flowID, through: client)
        if outcome.changedTheList { await readList() }
        return outcome
    }
}

/// What a flow's page needs of the model that listed it: the newest row, the
/// buttons it may show, and their taps.
@MainActor
struct FlowControls {
    let actions: FlowActions
    let key: FlowActionLedger.Key
    /// The flow's row in the newest list, or nil when no list has it.
    let row: () -> FlowSummary?
    let served: () -> Set<FlowAction>
    /// Set while a review after a restore holds the flow back.
    var held: () -> AutomationReview.Held? = { nil }
    /// Pauses or resumes the flow.
    let change: (FlowAction) async -> Void

    var underway: FlowAction? { actions.ledger.underway[key] }
    var notice: FlowActionLedger.Notice? { actions.ledger.notices[key] }
    var moment: Int { actions.ledger.moment }

    func offered(_ flow: FlowSummary) -> [FlowAction] { FlowPresentation.offered(flow, served: served()) }

    func corrected(_ flow: FlowSummary, asked: Int) -> FlowSummary {
        actions.ledger.corrected(flow, computerID: key.computerID, asked: asked)
    }

    func forgetNotice() { actions.ledger.forgetNotice(key) }
}
