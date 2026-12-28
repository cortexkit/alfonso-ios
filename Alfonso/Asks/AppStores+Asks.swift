import Foundation

extension AppStores {
    @MainActor var askDrafts: AskDraftStore { mainStore { AskDraftStore(directory: places.askDrafts) } }
}
