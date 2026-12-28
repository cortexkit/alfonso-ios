import Foundation

extension AppStores {
    /// The model picker's lists and names, by the computer they came from.
    @MainActor var headModelChoices: [String: HeadModelChoicesStore] {
        get { mainStore { ByComputer<HeadModelChoicesStore>() }.values }
        set { mainStore { ByComputer<HeadModelChoicesStore>() }.values = newValue }
    }
    @MainActor var modelNames: [String: ModelNamesStore] {
        get { mainStore { ByComputer<ModelNamesStore>() }.values }
        set { mainStore { ByComputer<ModelNamesStore>() }.values = newValue }
    }
}
