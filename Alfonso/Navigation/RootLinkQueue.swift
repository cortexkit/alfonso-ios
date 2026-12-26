import Foundation
import Observation
import SubcFed
import UIKit

@MainActor
@Observable
final class PendingLinkQueue<Value: Sendable> {
    private(set) var values: [Value] = []

    /// Assigning appends rather than replacing an unseen request. Clearing the
    /// value consumes only the head, so a dismissal or push cannot drop a tap.
    var value: Value? {
        get { values.first }
        set {
            if let newValue {
                values.append(newValue)
            } else if !values.isEmpty {
                values.removeFirst()
            }
        }
    }
}

/// Requests that arrive independently of the home screen's lifetime. Values are
/// held whole so a verified computer stays attached to the tap that named it.
@MainActor
final class RootLinkQueue {
    enum Action {
        case uncoverHome
        case review(String)
        case securityNotice(DeviceApprovalPush)
        case agentMessage
        case nothing
    }

    let ask = PendingLinkQueue<NotificationTapRouting>()
    let elicitation = PendingLinkQueue<NotificationTapRouting>()
    let room = PendingLinkQueue<NotificationTapRouting>()
    let agentMessage = PendingLink<AgentMessageRoute>()
    let notice = PendingLinkQueue<NoticePushTap>()
    /// The newest verified waiting-confirmation tap, for this scene's presence
    /// presenter. A newer tap replaces an older one. Owned by the root view
    /// controller, so the presenter can watch it before the router exists.
    let confirmation: PendingLink<ConfirmationTap>

    init(confirmation: PendingLink<ConfirmationTap> = PendingLink()) {
        self.confirmation = confirmation
    }

    /// Records the request before the router performs its side effect. The
    /// observation loops consume each pending value once, after home is uncovered.
    func claim(_ tap: NotificationTapRouting) -> Action {
        switch tap.claim {
        case .ask:
            ask.value = tap
            return .uncoverHome
        case .elicitation:
            elicitation.value = tap
            return .uncoverHome
        case let .review(id):
            return .review(id)
        case .room:
            room.value = tap
            return .uncoverHome
        case .agentMessage:
            agentMessage.value = tap.agentMessageRoute
            return .agentMessage
        case let .securityNotice(push):
            return .securityNotice(push)
        case let .notice(id):
            notice.value = NoticePushTap(
                noticeID: id, computerID: tap.verifiedComputerID, machineID: tap.machineID)
            return .uncoverHome
        case let .confirmation(tap):
            // Only marks the request for the presenter: no tab change, no pop,
            // and nothing is opened unless the live watch delivers it.
            confirmation.value = tap
            return .nothing
        case .nothing:
            return .nothing
        }
    }
}

/// Set while a root sheet is appearing, visible, or dismissing. A route waits
/// for the dismissal completion rather than racing the sheet's animation.
@MainActor
@Observable
final class HomeCover {
    var isCovered = false
}

/// The presence inputs owned by the root. Drawers and presentations made by a
/// chat are deliberately absent: only a pushed root route or a root sheet covers home.
struct RootPresenceCoverage: Equatable {
    var stackDepth = 1
    var connectionSettings = false
    var addComputer = false
    var securityNotice = false
    var bell = false
    var otherRootSheet = false

    var isCovered: Bool {
        stackDepth > 1 || connectionSettings || addComputer || securityNotice || bell || otherRootSheet
    }
}

/// Foreground polls formerly installed as SwiftUI modifiers on the root view.
/// Inactive and background states cancel both loops and reset the identifier
/// that joins an in-flight initial projects read, so reactivation starts fresh.
@MainActor
final class RootSurfacePolls {
    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let notices: NoticePollOwner
    private let sleep: (@MainActor (Duration) async -> Void)?
    private let activation = PollActivation()
    private var projectsTask: Task<Void, Never>?
    private var state: UIScene.ActivationState?

    init(
        environment: AppEnvironment,
        activity: UserActivityMonitor,
        attention: AttentionModel,
        sleep: (@MainActor (Duration) async -> Void)? = nil,
        noticeSleep: (@MainActor (Duration) async -> Void)? = nil
    ) {
        self.environment = environment
        self.activity = activity
        notices = NoticePollOwner(model: environment.notices, attention: attention, activity: activity, sleep: noticeSleep)
        self.sleep = sleep
    }

    func updateState(_ next: UIScene.ActivationState) {
        guard state != next else { return }
        state = next
        projectsTask?.cancel()
        projectsTask = nil
        activation.reset()
        guard next == .foregroundActive else { notices.updateState(next); return }

        activity.noteActivity()
        activity.start()
        let projects = environment.projects
        let initialReadID = activation.initialReadID(model: ObjectIdentifier(projects))
        projectsTask = Task { @MainActor [activity, sleep] in
            let poll = projects.makePollingLoop(
                initialReadID: initialReadID,
                idleSeconds: { activity.idleSeconds },
                sleep: {
                    if let sleep { await sleep($0) }
                    else { await activity.waitForPoll($0) }
                })
            await poll()
        }
        notices.updateState(next)
    }

    func cancel() {
        projectsTask?.cancel()
        notices.cancel()
        projectsTask = nil
        state = nil
        activation.reset()
    }
}
