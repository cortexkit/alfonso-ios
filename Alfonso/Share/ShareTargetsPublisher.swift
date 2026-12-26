import Foundation

/// Keeps the share sheet's list of agents and rooms (`ShareTargets`) current.
///
/// The home screen hands it the agents after each agent-list update and the
/// rooms model hands it the rooms after each rooms-list update. Each half
/// replaces only itself: until a half arrives in this run of the app, the
/// file keeps what the last run wrote, so a launch never empties the share
/// sheet while the lists load. The file is written only when it would change.
@MainActor
final class ShareTargetsPublisher {
    /// The live app's publisher, writing to the App Group. Tests make their
    /// own with a folder of their own; nothing else writes the file.
    static var shared: ShareTargetsPublisher { AppStores.current.shareTargets }

    private let root: URL?
    private var caller: ShareCaller?
    /// Asks for the caller's identity again at the next write, after the app
    /// forgot the one it had.
    private var nextCaller: (@MainActor () -> ShareCaller?)?
    private var targets: ShareTargets

    /// `caller` is the identity every call from this app carries, published
    /// with the targets so the share sheet's calls carry the same.
    init(root: URL?, caller: ShareCaller? = nil) {
        self.root = root
        self.caller = caller
        targets = root.flatMap(ShareTargets.load(from:))
            ?? ShareTargets(agents: [], rooms: [], namesComputers: false)
    }

    /// The agents with a chat to share into, in the order to offer them.
    func publishAgents(_ agents: [ShareTargets.Agent], namesComputers: Bool) {
        var next = targets
        next.agents = agents
        next.namesComputers = namesComputers
        write(next)
    }

    /// The rooms the person can post in, in the order to offer them.
    func publishRooms(_ rooms: [ShareTargets.Room]) {
        var next = targets
        next.rooms = rooms
        write(next)
    }

    /// `caller` is asked only once there is something to publish again, so that
    /// forgetting doesn't itself make a new identity.
    func forgetAll(caller: @escaping @MainActor () -> ShareCaller?) {
        self.caller = nil
        nextCaller = caller
        targets = ShareTargets(agents: [], rooms: [], namesComputers: false)
        if let root { try? FileManager.default.removeItem(at: ShareTargets.file(in: root)) }
    }

    private func write(_ next: ShareTargets) {
        var next = next
        if let nextCaller {
            caller = nextCaller()
            self.nextCaller = nil
        }
        if let caller { next.caller = caller }
        guard next != targets, let root else { return }
        // Kept even when the write fails, so the next change tries again with
        // the whole current list rather than this run's first half alone.
        targets = next
        try? next.save(to: root)
    }
}
