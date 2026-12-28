import Foundation

extension AppStores {
    @MainActor var chatLevels: ChatLevelWiring.Stores {
        mainStore {
            ChatLevelWiring.Stores(table: ChatLevelsTable.load(), defaults: settings, tuningFile: places.chatLevelTuning)
        }
    }
}
