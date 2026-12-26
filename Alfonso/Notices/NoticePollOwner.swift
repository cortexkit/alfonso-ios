import UIKit

struct NoticePushTap: Equatable {
    let noticeID: Int64?
    let computerID: String?
    var machineID: String? = nil
    let claim = UUID()

    func origin(computerIDs: [String], machineIDs: [String: String]) -> String? {
        if let computerID { return computerIDs.contains(computerID) ? computerID : nil }
        if let machineID {
            let matches = computerIDs.filter { machineIDs[$0] == machineID }
            return matches.count == 1 ? matches[0] : nil
        }
        return computerIDs.count == 1 ? computerIDs[0] : nil
    }
}

/// The bell remains reachable after every notice is read. Its in-memory
/// lists follow the app's foreground lifetime, not the sheet's lifetime.
@MainActor
final class NoticePollOwner {
    private let model: NoticeStore
    private let activity: UserActivityMonitor
    private let sleep: (@MainActor (Duration) async -> Void)?
    private var task: Task<Void, Never>?

    init(model: NoticeStore, attention: AttentionModel, activity: UserActivityMonitor,
         sleep: (@MainActor (Duration) async -> Void)? = nil) {
        self.model = model
        self.activity = activity
        self.sleep = sleep
        attention.notices = model
    }

    func updateState(_ state: UIScene.ActivationState) {
        guard state == .foregroundActive else { cancel(); return }
        guard task == nil else { return }
        task = Task { [model, activity, sleep] in
            await model.run(idleSeconds: { activity.idleSeconds }, sleep: {
                if let sleep { await sleep($0) }
                else { await activity.waitForPoll($0) }
            })
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
