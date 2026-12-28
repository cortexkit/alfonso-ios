import Foundation

extension AppStores {
    @MainActor var agentHistory: AgentHistoryPreferences { mainStore { AgentHistoryPreferences(defaults: settings) } }
}
