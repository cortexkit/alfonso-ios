import Foundation

/// Board and Details share a greeting, even across a relaunch or an avatar change.
@MainActor
final class AgentPageGreetings {
    static var shared: AgentPageGreetings { AppStores.current.pageGreetings }
    private static let key = "avatar.pageGreetings"
    private let defaults: UserDefaults?
    private var day: String?
    private var greeted: Set<String>

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let saved = defaults?.dictionary(forKey: Self.key)
        day = saved?["day"] as? String
        greeted = Set(saved?["agents"] as? [String] ?? [])
    }

    func forgetAll() {
        day = nil
        greeted = []
        defaults?.removeObject(forKey: Self.key)
    }

    func takeGreeting(for agentID: String, now: Date = .now, timeZone: TimeZone = .current) -> Bool {
        // Compare local dates, not instants: crossing a time zone on the same
        // date must not count as another morning.
        let today = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().format(now)
        if day != today {
            day = today
            greeted.removeAll(keepingCapacity: true)
        }
        guard greeted.insert(agentID).inserted else { return false }
        defaults?.set(["day": today, "agents": Array(greeted)], forKey: Self.key)
        return true
    }
}

@MainActor
final class AgentPageRobotSettings {
    static var shared: AgentPageRobotSettings { AppStores.current.robotSettings }
    static let didChange = Notification.Name("AgentPageRobotSettingsDidChange")
    private static let key = "avatar.robotsOnAgentPages"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = AppStores.current.settings) {
        self.defaults = defaults
    }

    var isOn: Bool {
        get { defaults.bool(forKey: Self.key) }
        set {
            guard newValue != isOn else { return }
            defaults.set(newValue, forKey: Self.key)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }
}
