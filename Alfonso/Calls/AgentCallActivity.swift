import Foundation
import Intents

enum AgentCallActivity {
    static let type = "INStartCallIntent"

    static func agentID(from activity: NSUserActivity,
                        interaction: (NSUserActivity) -> INInteraction? = { $0.interaction }) -> String? {
        guard activity.activityType == type,
              let intent = interaction(activity)?.intent as? INStartCallIntent,
              let agentID = intent.contacts?.first?.personHandle?.value, !agentID.isEmpty else { return nil }
        return agentID
    }
}
