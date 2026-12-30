import Foundation

extension AppStores {
    @MainActor var agentFleet: AgentFleetDiskCache { mainStore { AgentFleetDiskCache(file: places.agentFleet) } }
    @MainActor var failedTurnsSeen: FailedTurnsSeen { mainStore { FailedTurnsSeen(defaults: settings) } }
    @MainActor var joinedLists: JoinedListsMemory { mainStore { JoinedListsMemory(file: places.joinedLists) } }
}
