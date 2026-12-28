import Foundation

extension AppStores {
    @MainActor var agentFleet: AgentFleetDiskCache { mainStore { AgentFleetDiskCache(file: places.agentFleet) } }
}
